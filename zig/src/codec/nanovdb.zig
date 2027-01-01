// zig/src/codec/nanovdb.zig — Zero-CRT NanoVDB 32.x (.nvdb) grid reader, trilinear sampler & MajorantGrid builder.
// Ported faithfully from c/src/codec/nanovdb.c & c/src/codec/codec.h.
// Supports uncompressed (codec 0) & ZIP-compressed (codec 1) multi-segment / multi-grid .nvdb files,
// Float, Double, Half, Fp4, Fp8, Fp16, and FpN leaf encodings, 3-level cached ReadAccessor,
// inline single-leaf SIMD trilinear interpolation, and hierarchical parallel MajorantGrid.
const std = @import("std");
const stypes = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const deflate = @import("deflate.zig");

const Float = stypes.Float;
const Float4 = stypes.Float4;

pub const NanoVdbError = error{
    InvalidNanoVdb,
    UnsupportedGridType,
    UnsupportedCodec,
    GridNotFound,
    DecompressFailed,
    OutOfMemory,
};

const NVDB_MAGIC: u64 = 0x304244566f6e614e; // "NanoVDB0"

pub const NvdbGridType = enum(u32) {
    unknown = 0,
    float = 1,
    double = 2,
    half = 9,
    fp4 = 13,
    fp8 = 14,
    fp16 = 15,
    fpn = 16,
    _,
};

const NvdbRootSlot = struct {
    key: u64 = 0,
    tile_idx: u32 = 0,
    occupied: u32 = 0,
};

pub const NanoVdbGrid = struct {
    data: []align(64) u8 = &.{},
    root_off: usize = 0,
    grid_type: u32 = 0,
    grid_class: u32 = 0,
    grid_flags: u32 = 0,
    root_table_size: u32 = 0,
    background: f32 = 0.0,
    min_val: f32 = 0.0,
    max_val: f32 = 0.0,
    inv_mat: [9]Float = @splat(0.0), // row-major 3x3 world -> index
    vec: [3]Float = @splat(0.0), // world -> index translation
    wmin: [3]Float = @splat(0.0),
    wmax: [3]Float = @splat(0.0),
    imin: [3]i32 = @splat(0),
    imax: [3]i32 = @splat(0),
    active_voxel_count: u64 = 0,
    root_hash: []NvdbRootSlot = &.{},
    hash_mask: u32 = 0,
    // Cached layout offsets (depend on Float vs Double value type in root/internal nodes)
    root_hdr_size: usize = 64,
    tile_val_off: usize = 20,
    is_double_tree: bool = false,

    pub fn load(allocator: std.mem.Allocator, path: []const u8, grid_name: ?[]const u8) !NanoVdbGrid {
        var mapped = try fs.MappedFile.open(allocator, path);
        defer mapped.close();
        return nvdbLoadMem(allocator, mapped.data, grid_name);
    }

    pub fn loadMem(allocator: std.mem.Allocator, buf: []const u8, grid_name: ?[]const u8) !NanoVdbGrid {
        return nvdbLoadMem(allocator, buf, grid_name);
    }

    pub fn deinit(self: *NanoVdbGrid, allocator: std.mem.Allocator) void {
        if (self.data.len > 0) mem.freeAligned64(allocator, self.data);
        if (self.root_hash.len > 0) allocator.free(self.root_hash);
        self.* = .{};
    }

    pub fn worldBounds(self: *const NanoVdbGrid, bmin: *[3]f32, bmax: *[3]f32) void {
        for (0..3) |i| {
            bmin[i] = @floatCast(self.wmin[i]);
            bmax[i] = @floatCast(self.wmax[i]);
        }
    }

    pub fn indexBounds(self: *const NanoVdbGrid, imin_out: *[3]i32, imax_out: *[3]i32) void {
        imin_out.* = self.imin;
        imax_out.* = self.imax;
    }

    pub inline fn worldToIndex(self: *const NanoVdbGrid, pw: [3]Float) [3]Float {
        return self.worldToIndexDir(.{ pw[0] - self.vec[0], pw[1] - self.vec[1], pw[2] - self.vec[2] });
    }

    pub inline fn worldToIndexDir(self: *const NanoVdbGrid, dw: [3]Float) [3]Float {
        const x = dw[0];
        const y = dw[1];
        const z = dw[2];
        const m = &self.inv_mat;
        return .{
            @mulAdd(Float, x, m[0], @mulAdd(Float, y, m[1], z * m[2])),
            @mulAdd(Float, x, m[3], @mulAdd(Float, y, m[4], z * m[5])),
            @mulAdd(Float, x, m[6], @mulAdd(Float, y, m[7], z * m[8])),
        };
    }

    pub inline fn initAccessor(self: *const NanoVdbGrid) NanoVdbAccessor {
        return NanoVdbAccessor.init(self);
    }

    pub inline fn maxValue(self: *const NanoVdbGrid) f32 {
        return self.max_val;
    }

    pub fn getVoxel(self: *const NanoVdbGrid, ix: i32, iy: i32, iz: i32) f32 {
        if (self.data.len == 0) return 0.0;
        var acc = self.initAccessor();
        return acc.getVoxel(ix, iy, iz);
    }

    pub fn sampleIndex(self: *const NanoVdbGrid, ix: Float, iy: Float, iz: Float) Float {
        if (self.data.len == 0) return 0.0;
        var acc = self.initAccessor();
        return nvdbSampleIndexAcc(&acc, ix, iy, iz);
    }

    pub fn sampleWorld(self: *const NanoVdbGrid, pw: [3]Float) Float {
        if (self.data.len == 0) return 0.0;
        const pi = self.worldToIndex(pw);
        var acc = self.initAccessor();
        return nvdbSampleIndexAcc(&acc, pi[0], pi[1], pi[2]);
    }

    pub fn buildMajorant(self: *const NanoVdbGrid, rx: i32, ry: i32, rz: i32, out_max: []f32) void {
        self.buildMajorantInBounds(rx, ry, rz, self.wmin, self.wmax, out_max);
    }

    pub fn buildMajorantInBounds(self: *const NanoVdbGrid, rx: i32, ry: i32, rz: i32, lo: [3]Float, hi: [3]Float, out_max: []f32) void {
        if (self.data.len == 0 or rx <= 0 or ry <= 0 or rz <= 0) return;
        const need = @as(usize, @intCast(rx)) * @as(usize, @intCast(ry)) * @as(usize, @intCast(rz));
        if (out_max.len < need) return;
        const ctx = NvdbMajorantCtx{
            .lo = lo,
            .hi = hi,
            .g = self,
            .rx = rx,
            .ry = ry,
            .rz = rz,
            .out_max = out_max,
        };
        const rzu: usize = @intCast(rz);
        if (rzu > 1 and thread.getNumThreads() > 1) {
            thread.parallelFor(rzu, 1, &ctx, nvdbMajorantZWorker);
        } else {
            nvdbMajorantZWorker(&ctx, 0, rzu);
        }
    }
};

/// Stack/thread-local 3-level ReadAccessor cache (reuse across ray-marching steps).
pub const NanoVdbAccessor = struct {
    grid: *const NanoVdbGrid,
    leaf_vals: ?[*]const f32 = null,
    leaf_kx: i32 = std.math.maxInt(i32),
    leaf_ky: i32 = std.math.maxInt(i32),
    leaf_kz: i32 = std.math.maxInt(i32),
    lower_kx: i32 = std.math.maxInt(i32),
    lower_ky: i32 = std.math.maxInt(i32),
    lower_kz: i32 = std.math.maxInt(i32),
    upper_kx: i32 = std.math.maxInt(i32),
    upper_ky: i32 = std.math.maxInt(i32),
    upper_kz: i32 = std.math.maxInt(i32),
    leaf_off: usize = 0,
    lower_off: usize = 0,
    upper_off: usize = 0,
    is_float_grid: bool = false,

    pub inline fn init(grid: *const NanoVdbGrid) NanoVdbAccessor {
        return .{
            .grid = grid,
            .is_float_grid = grid.grid_type == @backingInt(NvdbGridType.float),
        };
    }

    pub inline fn getVoxel(self: *NanoVdbAccessor, ix: i32, iy: i32, iz: i32) f32 {
        return nvdbAccGetVoxel(self, ix, iy, iz);
    }

    pub fn sampleWorld(self: *NanoVdbAccessor, pw: [3]Float) Float {
        if (self.grid.data.len == 0) return 0.0;
        const pi = self.grid.worldToIndex(pw);
        return nvdbSampleIndexAcc(self, pi[0], pi[1], pi[2]);
    }

    pub fn sampleIndex(self: *NanoVdbAccessor, ix: Float, iy: Float, iz: Float) Float {
        if (self.grid.data.len == 0) return 0.0;
        return self.sampleIndexFast(ix, iy, iz);
    }

    /// A cached leaf contains the full stencil when all three offsets are below 7.
    pub inline fn sampleIndexFast(self: *NanoVdbAccessor, ix: Float, iy: Float, iz: Float) Float {
        const fx = @floor(ix);
        const fy = @floor(iy);
        const fz = @floor(iz);
        if (self.leaf_vals) |vals| {
            if (validStencil(ix, iy, iz)) {
                const ci: i32 = @intFromFloat(fx);
                const cj: i32 = @intFromFloat(fy);
                const ck: i32 = @intFromFloat(fz);
                const lx: u32 = @as(u32, @bitCast(ci)) & 7;
                const ly: u32 = @as(u32, @bitCast(cj)) & 7;
                const lz: u32 = @as(u32, @bitCast(ck)) & 7;
                const lkx: i32 = ci & ~@as(i32, 7);
                const lky: i32 = cj & ~@as(i32, 7);
                const lkz: i32 = ck & ~@as(i32, 7);
                if ((((lx + 1) | (ly + 1) | (lz + 1)) & 8) == 0 and
                    ((lkx ^ self.leaf_kx) | (lky ^ self.leaf_ky) | (lkz ^ self.leaf_kz)) == 0)
                {
                    const vp = vals + ((@as(usize, lx) << 6) | (@as(usize, ly) << 3) | @as(usize, lz));
                    const vz0 = Float4{ vp[0], vp[8], vp[64], vp[72] };
                    const vz1 = Float4{ vp[1], vp[9], vp[65], vp[73] };
                    return nvdbTrilerpZ(vz0, vz1, ix - fx, iy - fy, iz - fz);
                }
            }
        }
        return @call(.never_inline, sampleIndexMiss, .{ self, ix, iy, iz });
    }

    pub fn sampleIndexMiss(self: *NanoVdbAccessor, ix: Float, iy: Float, iz: Float) Float {
        @branchHint(.cold);
        if (self.grid.data.len == 0) return 0.0;
        return nvdbSampleIndexAcc(self, ix, iy, iz);
    }
};

// Module-level aliases matching c/src/codec/codec.h naming
pub const load = NanoVdbGrid.load;
pub const loadMem = NanoVdbGrid.loadMem;
pub const deinit = NanoVdbGrid.deinit;
pub const worldBounds = NanoVdbGrid.worldBounds;
pub const indexBounds = NanoVdbGrid.indexBounds;
pub const worldToIndex = NanoVdbGrid.worldToIndex;
pub const worldToIndexDir = NanoVdbGrid.worldToIndexDir;
pub const initAccessor = NanoVdbGrid.initAccessor;
pub const sampleWorld = NanoVdbGrid.sampleWorld;
pub const sampleWorldAcc = NanoVdbAccessor.sampleWorld;
pub const sampleIndex = NanoVdbGrid.sampleIndex;
pub const sampleIndexAcc = NanoVdbAccessor.sampleIndex;
pub const sampleIndexAccFast = NanoVdbAccessor.sampleIndexFast;
pub const sampleIndexAccMiss = NanoVdbAccessor.sampleIndexMiss;
pub const getVoxel = NanoVdbGrid.getVoxel;
pub const maxValue = NanoVdbGrid.maxValue;
pub const buildMajorant = NanoVdbGrid.buildMajorant;

// ============================================================================
// Little-Endian Readers & Hashing Helpers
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
inline fn rdF64(p: []const u8) f64 {
    return @bitCast(rdU64(p));
}

inline fn nvdbStringHash(s: []const u8) u64 {
    var h: u64 = 0;
    for (s) |ch| {
        h = h *% 67 +% @as(u64, ch) +% (h >> 56);
    }
    return h;
}

fn nvdbNameEq(raw: []const u8, want: []const u8) bool {
    var k: usize = 0;
    while (k < raw.len and raw[k] != 0) k += 1;
    return std.mem.eql(u8, raw[0..k], want);
}

inline fn nvdbHashKey(key_in: u64) u64 {
    var key = key_in;
    key ^= key >> 33;
    key *%= 0xff51afd7ed558ccd;
    key ^= key >> 33;
    return key;
}

inline fn nvdbCoordToRootKey(ci: i32, cj: i32, ck: i32) u64 {
    const ku: u64 = @as(u32, @bitCast(ck)) >> 12;
    const ju: u64 = @as(u32, @bitCast(cj)) >> 12;
    const iu: u64 = @as(u32, @bitCast(ci)) >> 12;
    return ku | (ju << 21) | (iu << 42);
}

fn nvdbGridTypeSupported(gt: u32) bool {
    return switch (@as(NvdbGridType, @fromBackingInt(@intCast(gt)))) {
        .float, .double, .half, .fp4, .fp8, .fp16, .fpn => true,
        else => false,
    };
}

inline fn nvdbLeafMinBytes(gt: u32) usize {
    return switch (@as(NvdbGridType, @fromBackingInt(@intCast(gt)))) {
        .float => 2144, // 96 + 512*4
        .double => 4224, // 128 + 512*8
        .half => 1120, // 96 + 512*2
        .fp4 => 352, // 96 + 256
        .fp8 => 608, // 96 + 512
        .fp16 => 1120, // 96 + 1024
        .fpn => 96, // variable: 96 + bitWidth*64
        else => 2144,
    };
}

inline fn nvdbLeafInBounds(g: *const NanoVdbGrid, lf_off: usize) bool {
    if (lf_off < 672 or lf_off >= g.data.len) return false;
    const rem = g.data.len - lf_off;
    if (g.grid_type == @backingInt(NvdbGridType.fpn)) {
        if (rem < 96) return false;
        const flags = g.data[lf_off + 15];
        const b: u32 = @min(@as(u32, flags >> 5), 4);
        const need = 96 + (@as(usize, 1) << @as(u5, @intCast(b))) * 64;
        return rem >= need;
    }
    return rem >= nvdbLeafMinBytes(g.grid_type);
}

inline fn nvdbLeafDecodeVoxel(g: *const NanoVdbGrid, lf_off: usize, vidx: u32) f32 {
    const leaf = g.data[lf_off..];
    return switch (@as(NvdbGridType, @fromBackingInt(@intCast(g.grid_type)))) {
        .float => rdF32(leaf[96 + @as(usize, vidx) * 4 ..]),
        .double => @floatCast(rdF64(leaf[128 + @as(usize, vidx) * 8 ..])),
        .half => stypes.halfToF32(rdU16(leaf[96 + @as(usize, vidx) * 2 ..])),
        .fp4 => blk: {
            const mn = rdF32(leaf[80..]);
            const q = rdF32(leaf[84..]);
            const b = leaf[96 + (vidx >> 1)];
            const shift: u3 = @intCast((vidx & 1) << 2);
            const c: u32 = (b >> shift) & 15;
            break :blk math.fmaf(@floatFromInt(c), q, mn);
        },
        .fp8 => blk: {
            const mn = rdF32(leaf[80..]);
            const q = rdF32(leaf[84..]);
            const c: u32 = leaf[96 + vidx];
            break :blk math.fmaf(@floatFromInt(c), q, mn);
        },
        .fp16 => blk: {
            const mn = rdF32(leaf[80..]);
            const q = rdF32(leaf[84..]);
            const c: u32 = rdU16(leaf[96 + @as(usize, vidx) * 2 ..]);
            break :blk math.fmaf(@floatFromInt(c), q, mn);
        },
        .fpn => blk: {
            const mn = rdF32(leaf[80..]);
            const q = rdF32(leaf[84..]);
            const b: u32 = leaf[15] >> 5;
            const codes = leaf[96..];
            const c: u32 = switch (b) {
                0 => (codes[vidx >> 3] >> @as(u3, @intCast(vidx & 7))) & 1,
                1 => (codes[vidx >> 2] >> @as(u3, @intCast((vidx & 3) << 1))) & 3,
                2 => (codes[vidx >> 1] >> @as(u3, @intCast((vidx & 1) << 2))) & 15,
                3 => codes[vidx],
                else => rdU16(codes[@as(usize, vidx) * 2 ..]),
            };
            break :blk math.fmaf(@floatFromInt(c), q, mn);
        },
        else => 0.0,
    };
}

inline fn nvdbReadTreeVal(g: *const NanoVdbGrid, p: []const u8) f32 {
    return if (g.is_double_tree) @floatCast(rdF64(p)) else rdF32(p);
}

// ============================================================================
// ReadAccessor & 3-Level Tree Traversal
// ============================================================================

const NvdbLeafProbe = struct {
    leaf_off: usize, // != 0 => LeafData byte offset; == 0 => constant tile/background value
    const_val: f32,
};

fn nvdbProbeLeafSlow(
    acc: *NanoVdbAccessor,
    g: *const NanoVdbGrid,
    ci: i32,
    cj: i32,
    ck: i32,
    lkx: i32,
    lky: i32,
    lkz: i32,
) NvdbLeafProbe {
    @branchHint(.cold);
    const data = g.data;
    const dsz = data.len;

    const mkx: i32 = ci & ~@as(i32, 127);
    const mky: i32 = cj & ~@as(i32, 127);
    const mkz: i32 = ck & ~@as(i32, 127);
    var l_node: usize = 0;

    if (((mkx ^ acc.lower_kx) | (mky ^ acc.lower_ky) | (mkz ^ acc.lower_kz)) == 0) {
        l_node = acc.lower_off;
    } else {
        const ukx: i32 = ci & ~@as(i32, 4095);
        const uky: i32 = cj & ~@as(i32, 4095);
        const ukz: i32 = ck & ~@as(i32, 4095);
        var u_node: usize = 0;

        if (((ukx ^ acc.upper_kx) | (uky ^ acc.upper_ky) | (ukz ^ acc.upper_kz)) == 0) {
            u_node = acc.upper_off;
        } else {
            if (g.root_hash.len == 0) return .{ .leaf_off = 0, .const_val = g.background };
            const rkey = nvdbCoordToRootKey(ci, cj, ck);
            const mask = g.hash_mask;
            var sl: u32 = @as(u32, @truncate(nvdbHashKey(rkey))) & mask;
            var tidx: u32 = 0;
            var hit = false;
            while (true) {
                const s = &g.root_hash[sl];
                if (s.occupied == 0) break;
                if (s.key == rkey) {
                    tidx = s.tile_idx;
                    hit = true;
                    break;
                }
                sl = (sl + 1) & mask;
            }
            if (!hit) return .{ .leaf_off = 0, .const_val = g.background };

            const t_off = g.root_off + g.root_hdr_size + @as(usize, tidx) * 32;
            const child = rdI64(data[t_off + 8 ..]);
            if (child == 0) {
                return .{ .leaf_off = 0, .const_val = nvdbReadTreeVal(g, data[t_off + g.tile_val_off ..]) };
            }

            const u_signed = @as(i128, @intCast(g.root_off)) + @as(i128, child);
            if (u_signed < 672 or dsz < 270400 or u_signed > @as(i128, @intCast(dsz - 270400))) {
                return .{ .leaf_off = 0, .const_val = g.background };
            }
            u_node = @intCast(u_signed);
            acc.upper_off = u_node;
            acc.upper_kx = ukx;
            acc.upper_ky = uky;
            acc.upper_kz = ukz;
        }

        const un: u32 = ((@as(u32, @bitCast(ci & 4095)) >> 7) << 10) |
            ((@as(u32, @bitCast(cj & 4095)) >> 7) << 5) |
            (@as(u32, @bitCast(ck & 4095)) >> 7);
        const cm_word = rdU64(data[u_node + 4128 + (@as(usize, un) >> 6) * 8 ..]);
        const ut_p = data[u_node + 8256 + @as(usize, un) * 8 ..];
        if (((cm_word >> @as(u6, @intCast(un & 63))) & 1) == 0) {
            return .{ .leaf_off = 0, .const_val = nvdbReadTreeVal(g, ut_p) };
        }

        const l_rel = rdI64(ut_p);
        const l_signed = @as(i128, @intCast(u_node)) + @as(i128, l_rel);
        if (l_signed < 672 or dsz < 33856 or l_signed > @as(i128, @intCast(dsz - 33856))) {
            return .{ .leaf_off = 0, .const_val = g.background };
        }
        l_node = @intCast(l_signed);
        acc.lower_off = l_node;
        acc.lower_kx = mkx;
        acc.lower_ky = mky;
        acc.lower_kz = mkz;
    }

    const ln: u32 = ((@as(u32, @bitCast(ci & 127)) >> 3) << 8) |
        ((@as(u32, @bitCast(cj & 127)) >> 3) << 4) |
        (@as(u32, @bitCast(ck & 127)) >> 3);
    const lm_word = rdU64(data[l_node + 544 + (@as(usize, ln) >> 6) * 8 ..]);
    const lt_p = data[l_node + 1088 + @as(usize, ln) * 8 ..];
    if (((lm_word >> @as(u6, @intCast(ln & 63))) & 1) == 0) {
        return .{ .leaf_off = 0, .const_val = nvdbReadTreeVal(g, lt_p) };
    }

    const lf_rel = rdI64(lt_p);
    const lf_signed = @as(i128, @intCast(l_node)) + @as(i128, lf_rel);
    if (lf_signed < 672 or lf_signed >= @as(i128, @intCast(dsz))) {
        return .{ .leaf_off = 0, .const_val = g.background };
    }
    const lf_off: usize = @intCast(lf_signed);
    if (!nvdbLeafInBounds(g, lf_off)) {
        return .{ .leaf_off = 0, .const_val = g.background };
    }

    acc.leaf_off = lf_off;
    acc.leaf_vals = if (g.grid_type == @backingInt(NvdbGridType.float) and (lf_off & 3) == 0)
        @ptrCast(@alignCast(data.ptr + lf_off + 96))
    else
        null;
    acc.leaf_kx = lkx;
    acc.leaf_ky = lky;
    acc.leaf_kz = lkz;
    return .{ .leaf_off = lf_off, .const_val = 0.0 };
}

inline fn nvdbProbeLeaf(acc: *NanoVdbAccessor, g: *const NanoVdbGrid, ci: i32, cj: i32, ck: i32) NvdbLeafProbe {
    const lkx: i32 = ci & ~@as(i32, 7);
    const lky: i32 = cj & ~@as(i32, 7);
    const lkz: i32 = ck & ~@as(i32, 7);
    if (((lkx ^ acc.leaf_kx) | (lky ^ acc.leaf_ky) | (lkz ^ acc.leaf_kz)) == 0) {
        return .{ .leaf_off = acc.leaf_off, .const_val = 0.0 };
    }
    return @call(.never_inline, nvdbProbeLeafSlow, .{ acc, g, ci, cj, ck, lkx, lky, lkz });
}

inline fn nvdbAccGetVoxel(acc: *NanoVdbAccessor, ci: i32, cj: i32, ck: i32) f32 {
    const g = acc.grid;
    const pr = nvdbProbeLeaf(acc, g, ci, cj, ck);
    if (pr.leaf_off == 0) return pr.const_val;
    const vidx: u32 = ((@as(u32, @bitCast(ci)) & 7) << 6) |
        ((@as(u32, @bitCast(cj)) & 7) << 3) |
        (@as(u32, @bitCast(ck)) & 7);
    return nvdbLeafDecodeVoxel(g, pr.leaf_off, vidx);
}

// ============================================================================
// Hierarchical Index-Space BBox Max (for Fast MajorantGrid & Extrema Fallback)
// ============================================================================

// Stored values and constant tiles can be nonzero even when inactive.
// Active-only extrema would underestimate the density seen by the sampler.
fn nvdbLeafBoxMax(
    g: *const NanoVdbGrid,
    lf_off: usize,
    vx0: i64,
    vx1: i64,
    vy0: i64,
    vy1: i64,
    vz0: i64,
    vz1: i64,
    cur_max: f32,
) f32 {
    var mx = cur_max;
    if (g.grid_type == @backingInt(NvdbGridType.float)) {
        const vbase = g.data[lf_off + 96 ..];
        var vx = vx0;
        while (vx <= vx1) : (vx += 1) {
            const ox: usize = @as(usize, @intCast(vx)) << 6;
            var vy = vy0;
            while (vy <= vy1) : (vy += 1) {
                const oxy = ox | (@as(usize, @intCast(vy)) << 3);
                var vz = vz0;
                while (vz <= vz1) : (vz += 1) {
                    const v = rdF32(vbase[(oxy | @as(usize, @intCast(vz))) * 4 ..]);
                    if (v > mx) mx = v;
                }
            }
        }
    } else {
        var vx = vx0;
        while (vx <= vx1) : (vx += 1) {
            const ox: u32 = @as(u32, @intCast(vx)) << 6;
            var vy = vy0;
            while (vy <= vy1) : (vy += 1) {
                const oxy = ox | (@as(u32, @intCast(vy)) << 3);
                var vz = vz0;
                while (vz <= vz1) : (vz += 1) {
                    const v = nvdbLeafDecodeVoxel(g, lf_off, oxy | @as(u32, @intCast(vz)));
                    if (v > mx) mx = v;
                }
            }
        }
    }
    return mx;
}

fn nvdbLowerBoxMax(
    g: *const NanoVdbGrid,
    l_node: usize,
    lx_base: i64,
    ly_base: i64,
    lz_base: i64,
    bx0: i64,
    by0: i64,
    bz0: i64,
    bx1: i64,
    by1: i64,
    bz1: i64,
    bg_pos: f32,
    cur_max: f32,
) f32 {
    const lx_hi = lx_base + 127;
    const ly_hi = ly_base + 127;
    const lz_hi = lz_base + 127;
    const dx0 = @max(bx0, lx_base);
    const dx1 = @min(bx1, lx_hi);
    const dy0 = @max(by0, ly_base);
    const dy1 = @min(by1, ly_hi);
    const dz0 = @max(bz0, lz_base);
    const dz1 = @min(bz1, lz_hi);

    const data = g.data;
    const li0 = (dx0 - lx_base) >> 3;
    const li1 = (dx1 - lx_base) >> 3;
    const lj0 = (dy0 - ly_base) >> 3;
    const lj1 = (dy1 - ly_base) >> 3;
    const lk0 = (dz0 - lz_base) >> 3;
    const lk1 = (dz1 - lz_base) >> 3;
    const cm_base = l_node + 544;
    const tb_base = l_node + 1088;

    var mx = cur_max;
    var li = li0;
    while (li <= li1) : (li += 1) {
        const fx_base = lx_base + (li << 3);
        const vx0 = @max(bx0, fx_base) - fx_base;
        const vx1 = @min(bx1, fx_base + 7) - fx_base;
        var lj = lj0;
        while (lj <= lj1) : (lj += 1) {
            const fy_base = ly_base + (lj << 3);
            const vy0 = @max(by0, fy_base) - fy_base;
            const vy1 = @min(by1, fy_base + 7) - fy_base;
            const lij: u32 = (@as(u32, @intCast(li)) << 8) | (@as(u32, @intCast(lj)) << 4);
            var lk = lk0;
            while (lk <= lk1) : (lk += 1) {
                const ln: u32 = lij | @as(u32, @intCast(lk));
                const cm = rdU64(data[cm_base + (@as(usize, ln) >> 6) * 8 ..]);
                const lt_p = data[tb_base + @as(usize, ln) * 8 ..];
                if (((cm >> @as(u6, @intCast(ln & 63))) & 1) == 0) {
                    const lv = nvdbReadTreeVal(g, lt_p);
                    if (lv > mx) mx = lv;
                } else {
                    const lf_rel = rdI64(lt_p);
                    const lf_signed = @as(i128, @intCast(l_node)) + @as(i128, lf_rel);
                    if (lf_signed >= 672 and lf_signed < @as(i128, @intCast(data.len)) and
                        nvdbLeafInBounds(g, @intCast(lf_signed)))
                    {
                        const fz_base = lz_base + (lk << 3);
                        const vz0 = @max(bz0, fz_base) - fz_base;
                        const vz1 = @min(bz1, fz_base + 7) - fz_base;
                        mx = nvdbLeafBoxMax(g, @intCast(lf_signed), vx0, vx1, vy0, vy1, vz0, vz1, mx);
                    } else if (bg_pos > mx) {
                        mx = bg_pos;
                    }
                }
            }
        }
    }
    return mx;
}

fn nvdbUpperBoxMax(
    g: *const NanoVdbGrid,
    u_node: usize,
    ux: i64,
    uy: i64,
    uz: i64,
    bx0: i64,
    by0: i64,
    bz0: i64,
    bx1: i64,
    by1: i64,
    bz1: i64,
    bg_pos: f32,
    cur_max: f32,
) f32 {
    const ux_hi = ux + 4095;
    const uy_hi = uy + 4095;
    const uz_hi = uz + 4095;
    const cx0 = @max(bx0, ux);
    const cx1 = @min(bx1, ux_hi);
    const cy0 = @max(by0, uy);
    const cy1 = @min(by1, uy_hi);
    const cz0 = @max(bz0, uz);
    const cz1 = @min(bz1, uz_hi);

    const data = g.data;
    const dsz = data.len;
    const ui0 = (cx0 - ux) >> 7;
    const ui1 = (cx1 - ux) >> 7;
    const uj0 = (cy0 - uy) >> 7;
    const uj1 = (cy1 - uy) >> 7;
    const uk0 = (cz0 - uz) >> 7;
    const uk1 = (cz1 - uz) >> 7;
    const cm_base = u_node + 4128;
    const tb_base = u_node + 8256;

    var mx = cur_max;
    var ui = ui0;
    while (ui <= ui1) : (ui += 1) {
        const lx_base = ux + (ui << 7);
        var uj = uj0;
        while (uj <= uj1) : (uj += 1) {
            const ly_base = uy + (uj << 7);
            const uij: u32 = (@as(u32, @intCast(ui)) << 10) | (@as(u32, @intCast(uj)) << 5);
            var uk = uk0;
            while (uk <= uk1) : (uk += 1) {
                const un: u32 = uij | @as(u32, @intCast(uk));
                const cm = rdU64(data[cm_base + (@as(usize, un) >> 6) * 8 ..]);
                const ut_p = data[tb_base + @as(usize, un) * 8 ..];
                if (((cm >> @as(u6, @intCast(un & 63))) & 1) == 0) {
                    const uv = nvdbReadTreeVal(g, ut_p);
                    if (uv > mx) mx = uv;
                } else {
                    const l_rel = rdI64(ut_p);
                    const l_signed = @as(i128, @intCast(u_node)) + @as(i128, l_rel);
                    if (l_signed >= 672 and dsz >= 33856 and l_signed <= @as(i128, @intCast(dsz - 33856))) {
                        const lz_base = uz + (uk << 7);
                        mx = nvdbLowerBoxMax(g, @intCast(l_signed), lx_base, ly_base, lz_base, bx0, by0, bz0, bx1, by1, bz1, bg_pos, mx);
                    } else if (bg_pos > mx) {
                        mx = bg_pos;
                    }
                }
            }
        }
    }
    return mx;
}

fn nvdbBboxMax(
    g: *const NanoVdbGrid,
    acc_opt: ?*NanoVdbAccessor,
    x0: i32,
    y0: i32,
    z0: i32,
    x1: i32,
    y1: i32,
    z1: i32,
) f32 {
    if (g.data.len == 0 or x0 > x1 or y0 > y1 or z0 > z1) return 0.0;
    const bg_pos = stypes.f32Max(0.0, g.background);
    if (g.root_hash.len == 0) return bg_pos;

    const bx0: i64 = x0;
    const by0: i64 = y0;
    const bz0: i64 = z0;
    const bx1: i64 = x1;
    const by1: i64 = y1;
    const bz1: i64 = z1;
    const ux0: i64 = bx0 & ~@as(i64, 4095);
    const ux1: i64 = bx1 & ~@as(i64, 4095);
    const uy0: i64 = by0 & ~@as(i64, 4095);
    const uy1: i64 = by1 & ~@as(i64, 4095);
    const uz0: i64 = bz0 & ~@as(i64, 4095);
    const uz1: i64 = bz1 & ~@as(i64, 4095);
    const data = g.data;
    const dsz = data.len;
    const hmask = g.hash_mask;

    var mx: f32 = 0.0;
    var ux = ux0;
    while (ux <= ux1) : (ux += 4096) {
        const ux32: i32 = @intCast(ux);
        var uy = uy0;
        while (uy <= uy1) : (uy += 4096) {
            const uy32: i32 = @intCast(uy);
            var uz = uz0;
            while (uz <= uz1) : (uz += 4096) {
                const uz32: i32 = @intCast(uz);
                var u_node: usize = 0;
                const hit_cache = if (acc_opt) |acc|
                    (((ux32 ^ acc.upper_kx) | (uy32 ^ acc.upper_ky) | (uz32 ^ acc.upper_kz)) == 0)
                else
                    false;

                if (hit_cache) {
                    u_node = acc_opt.?.upper_off;
                } else {
                    const rkey = nvdbCoordToRootKey(ux32, uy32, uz32);
                    var sl: u32 = @as(u32, @truncate(nvdbHashKey(rkey))) & hmask;
                    var hit = false;
                    var tidx: u32 = 0;
                    while (true) {
                        const s = &g.root_hash[sl];
                        if (s.occupied == 0) break;
                        if (s.key == rkey) {
                            tidx = s.tile_idx;
                            hit = true;
                            break;
                        }
                        sl = (sl + 1) & hmask;
                    }
                    if (!hit) {
                        if (bg_pos > mx) mx = bg_pos;
                        continue;
                    }
                    const t_off = g.root_off + g.root_hdr_size + @as(usize, tidx) * 32;
                    const child = rdI64(data[t_off + 8 ..]);
                    if (child == 0) {
                        const tv = nvdbReadTreeVal(g, data[t_off + g.tile_val_off ..]);
                        if (tv > mx) mx = tv;
                        continue;
                    }
                    const u_signed = @as(i128, @intCast(g.root_off)) + @as(i128, child);
                    if (u_signed < 672 or dsz < 270400 or u_signed > @as(i128, @intCast(dsz - 270400))) {
                        if (bg_pos > mx) mx = bg_pos;
                        continue;
                    }
                    u_node = @intCast(u_signed);
                    if (acc_opt) |acc| {
                        acc.upper_off = u_node;
                        acc.upper_kx = ux32;
                        acc.upper_ky = uy32;
                        acc.upper_kz = uz32;
                    }
                }
                mx = nvdbUpperBoxMax(g, u_node, ux, uy, uz, bx0, by0, bz0, bx1, by1, bz1, bg_pos, mx);
            }
        }
    }
    return mx;
}

// ============================================================================
// Grid Initialization & Loading
// ============================================================================

fn nvdbInitFromBuffer(allocator: std.mem.Allocator, data: []align(64) u8) !NanoVdbGrid {
    const data_size = data.len;
    if (data_size < 736) return error.InvalidNanoVdb; // GridData(672) + TreeData(64)
    if (rdU64(data[0..8]) != NVDB_MAGIC) return error.InvalidNanoVdb;

    const gflags = rdU32(data[20..24]);
    const gclass = rdU32(data[632..636]);
    const gtype = rdU32(data[636..640]);
    if (!nvdbGridTypeSupported(gtype)) return error.UnsupportedGridType;

    const rrel = rdU64(data[696..704]); // TreeData::mNodeOffset[3]
    const avc = rdU64(data[728..736]); // TreeData::mVoxelCount
    if (rrel < 64 or rrel > data_size - 672) return error.InvalidNanoVdb;
    const root_off: usize = 672 + @as(usize, @intCast(rrel));

    const is_dbl = (gtype == @backingInt(NvdbGridType.double));
    const rhdr: usize = if (is_dbl) 96 else 64;
    if (data_size - root_off < rhdr) return error.InvalidNanoVdb;

    const ts32 = rdU32(data[root_off + 24 ..]);
    const rem_tiles = data_size - (root_off + rhdr);
    if (@as(usize, ts32) > rem_tiles / 32 or ts32 > 536870911) return error.InvalidNanoVdb;

    var g = NanoVdbGrid{
        .data = data,
        .root_off = root_off,
        .grid_type = gtype,
        .grid_class = gclass,
        .grid_flags = gflags,
        .root_table_size = ts32,
        .active_voxel_count = avc,
        .is_double_tree = is_dbl,
        .root_hdr_size = rhdr,
        .tile_val_off = if (is_dbl) 24 else 20,
    };

    if (is_dbl) {
        g.background = @floatCast(rdF64(data[root_off + 32 ..]));
        g.min_val = @floatCast(rdF64(data[root_off + 40 ..]));
        g.max_val = @floatCast(rdF64(data[root_off + 48 ..]));
    } else {
        g.background = rdF32(data[root_off + 28 ..]);
        g.min_val = rdF32(data[root_off + 32 ..]);
        g.max_val = rdF32(data[root_off + 36 ..]);
    }

    // GridData::mMap carries separate float and double inverse maps.
    if (Float == f64) {
        for (0..9) |idx| g.inv_mat[idx] = rdF64(data[456 + idx * 8 ..]);
        for (0..3) |idx| g.vec[idx] = rdF64(data[528 + idx * 8 ..]);
    } else {
        for (0..9) |idx| g.inv_mat[idx] = rdF32(data[332 + idx * 4 ..]);
        for (0..3) |idx| g.vec[idx] = rdF32(data[368 + idx * 4 ..]);
    }

    // World bounds (GridData::mWorldBBox at +560: 6 doubles)
    for (0..3) |c| {
        g.wmin[c] = @floatCast(rdF64(data[560 + c * 8 ..]));
        g.wmax[c] = @floatCast(rdF64(data[584 + c * 8 ..]));
    }
    // Index bounds (RootData::mBBox at root_off + 0: 6 i32)
    for (0..3) |c| {
        g.imin[c] = rdI32(data[root_off + c * 4 ..]);
        g.imax[c] = rdI32(data[root_off + 12 + c * 4 ..]);
    }

    // Build open-addressing root-tile hash table
    const need: usize = @max(@as(usize, 16), @as(usize, ts32) * 2);
    var cap: usize = 16;
    while (cap < need) cap <<= 1;

    const htbl = try allocator.alloc(NvdbRootSlot, cap);
    @memset(htbl, NvdbRootSlot{});
    const mask: u32 = @intCast(cap - 1);
    const tiles_base = root_off + rhdr;
    var ti: u32 = 0;
    while (ti < ts32) : (ti += 1) {
        const tkey = rdU64(data[tiles_base + @as(usize, ti) * 32 ..]);
        var sl: u32 = @as(u32, @truncate(nvdbHashKey(tkey))) & mask;
        while (true) {
            if (htbl[sl].occupied == 0) {
                htbl[sl] = .{ .key = tkey, .tile_idx = ti, .occupied = 1 };
                break;
            }
            if (htbl[sl].key == tkey) break;
            sl = (sl + 1) & mask;
        }
    }
    g.root_hash = htbl;
    g.hash_mask = mask;

    // Fallback max_val calculation if GridFlags::HasMinMax is not set
    if ((gflags & 4) == 0 and g.imin[0] <= g.imax[0] and
        g.imin[1] <= g.imax[1] and g.imin[2] <= g.imax[2])
    {
        g.max_val = nvdbBboxMax(&g, null, g.imin[0], g.imin[1], g.imin[2], g.imax[0], g.imax[1], g.imax[2]);
    }
    return g;
}

fn nvdbLoadMem(allocator: std.mem.Allocator, buf: []const u8, grid_name_opt: ?[]const u8) !NanoVdbGrid {
    if (buf.len < 16) return error.InvalidNanoVdb;

    const want_name = grid_name_opt orelse "";
    const want_any = want_name.len == 0;
    const want_key = if (want_any) 0 else nvdbStringHash(want_name);

    // Check if this is a raw single-grid buffer (no io::Header):
    // GridData has magic at +0 and Version(major=32) at +16, whereas io::Header has Version at +8.
    if (rdU64(buf[0..8]) == NVDB_MAGIC and ((rdU32(buf[8..12]) >> 21) & 0x7FF) != 32 and
        buf.len >= 736 and ((rdU32(buf[16..20]) >> 21) & 0x7FF) == 32)
    {
        if (!want_any and !nvdbNameEq(buf[40 .. 40 + 256], want_name)) return error.GridNotFound;
        const gbuf = try mem.allocAligned64(u8, allocator, buf.len);
        errdefer mem.freeAligned64(allocator, gbuf);
        @memcpy(gbuf, buf);
        return nvdbInitFromBuffer(allocator, gbuf);
    }

    // Standard multi-segment NanoVDB file (nanovdb::io::Header + FileMetaData[] + payloads[])
    var pos: usize = 0;
    while (pos < buf.len) {
        if (buf.len - pos < 16) return error.InvalidNanoVdb;
        const magic = rdU64(buf[pos..]);
        const ver = rdU32(buf[pos + 8 ..]);
        const gcnt = rdU16(buf[pos + 12 ..]);
        const codec = rdU16(buf[pos + 14 ..]);
        if (magic != NVDB_MAGIC or ((ver >> 21) & 0x7FF) != 32) return error.InvalidNanoVdb;

        var mpos = pos + 16;
        var tot_pay: usize = 0;
        var found = false;
        var f_gsz: usize = 0;
        var f_fsz: usize = 0;
        var f_rel: usize = 0;

        var gi: u32 = 0;
        while (gi < gcnt) : (gi += 1) {
            if (buf.len - mpos < 176) return error.InvalidNanoVdb;
            const gsz = rdU64(buf[mpos + 0 ..]);
            const fsz = rdU64(buf[mpos + 8 ..]);
            const nkey = rdU64(buf[mpos + 16 ..]);
            const nsz: usize = rdU32(buf[mpos + 136 ..]);
            const md_end = mpos + 176;
            if (nsz > buf.len - md_end) return error.InvalidNanoVdb;
            if (fsz > buf.len - tot_pay) return error.InvalidNanoVdb;

            if (!found) {
                const matched = want_any or (nkey == want_key and nvdbNameEq(buf[md_end .. md_end + nsz], want_name));
                if (matched) {
                    found = true;
                    f_gsz = @intCast(gsz);
                    f_fsz = @intCast(fsz);
                    f_rel = tot_pay;
                }
            }
            tot_pay += @intCast(fsz);
            mpos = md_end + nsz;
        }

        if (tot_pay > buf.len - mpos) return error.InvalidNanoVdb;

        if (found) {
            // Only codec 0 (NONE) and 1 (ZIP) are supported (reject BLOSC=2)
            if (codec > 1) return error.UnsupportedCodec;
            if (f_gsz < 672 or f_gsz > 2147483648) return error.InvalidNanoVdb;
            const pay_off = mpos + f_rel;
            if (f_fsz > buf.len - pay_off) return error.InvalidNanoVdb;
            const pay = buf[pay_off .. pay_off + f_fsz];

            var zsz: usize = 0;
            if (codec == 0) {
                if (f_fsz < f_gsz) return error.InvalidNanoVdb;
            } else {
                if (f_fsz < 8) return error.InvalidNanoVdb;
                const z64 = rdU64(pay[0..8]);
                if (z64 > f_fsz - 8) return error.InvalidNanoVdb;
                zsz = @intCast(z64);
            }

            const gbuf = try mem.allocAligned64(u8, allocator, f_gsz);
            errdefer mem.freeAligned64(allocator, gbuf);

            if (codec == 0) {
                @memcpy(gbuf, pay[0..f_gsz]);
            } else {
                const dec = deflate.zlibDecompressInto(pay[8 .. 8 + zsz], gbuf) catch return error.DecompressFailed;
                if (dec != f_gsz) return error.DecompressFailed;
            }

            return nvdbInitFromBuffer(allocator, gbuf);
        }

        pos = mpos + tot_pay;
    }

    return error.GridNotFound;
}

// ============================================================================
// Trilinear Sampling (SIMD4 Single-Leaf + Single-Axis Boundary + General Slow)
// ============================================================================

// Floor and its positive neighbor must be representable before conversion.
inline fn validStencil(x: Float, y: Float, z: Float) bool {
    const lo: Float = @floatFromInt(std.math.minInt(i32));
    const hi: Float = @floatFromInt(std.math.maxInt(i32));
    return x >= lo and x < hi and y >= lo and y < hi and z >= lo and z < hi;
}

inline fn nvdbLerp(a: Float, b: Float, w: Float) Float {
    return a + w * (b - a);
}

// SampleFromVoxels rounds every product before the addition, in Z, Y, X order.
// Promote the stored float voxels before subtraction, including in the cached path.
inline fn nvdbTrilerpZ(z0: Float4, z1: Float4, ux: Float, uy: Float, uz: Float) Float {
    const v = z0 + @as(Float4, @splat(uz)) * (z1 - z0);
    return nvdbLerp(nvdbLerp(v[0], v[1], uy), nvdbLerp(v[2], v[3], uy), ux);
}

fn nvdbSampleIndexSlow(acc: *NanoVdbAccessor, ci: i32, cj: i32, ck: i32, ux: Float, uy: Float, uz: Float) Float {
    @branchHint(.cold);
    const v000 = nvdbAccGetVoxel(acc, ci, cj, ck);
    const v001 = nvdbAccGetVoxel(acc, ci, cj, ck + 1);
    const vy0 = nvdbLerp(v000, v001, uz);

    const v011 = nvdbAccGetVoxel(acc, ci, cj + 1, ck + 1);
    const v010 = nvdbAccGetVoxel(acc, ci, cj + 1, ck);
    const vy1 = nvdbLerp(v010, v011, uz);
    const vx0 = nvdbLerp(vy0, vy1, uy);

    const v110 = nvdbAccGetVoxel(acc, ci + 1, cj + 1, ck);
    const v111 = nvdbAccGetVoxel(acc, ci + 1, cj + 1, ck + 1);
    const vy1b = nvdbLerp(v110, v111, uz);

    const v101 = nvdbAccGetVoxel(acc, ci + 1, cj, ck + 1);
    const v100 = nvdbAccGetVoxel(acc, ci + 1, cj, ck);
    const vy0b = nvdbLerp(v100, v101, uz);
    const vx1 = nvdbLerp(vy0b, vy1b, uy);

    return nvdbLerp(vx0, vx1, ux);
}

inline fn nvdbTrilerp4(v0: Float4, v1: Float4, ux: Float, uy: Float, uz: Float) Float {
    // NanoVDB SampleFromVoxels<FloatTree, 1, false> order: Z -> Y -> X.
    const vz0 = Float4{ v0[0], v0[2], v1[0], v1[2] };
    const vz1 = Float4{ v0[1], v0[3], v1[1], v1[3] };
    return nvdbTrilerpZ(vz0, vz1, ux, uy, uz);
}

inline fn loadLeafF32(data: []const u8, lf_off: usize, voxel_idx: usize) f32 {
    return rdF32(data[lf_off + 96 + voxel_idx * 4 ..]);
}

fn nvdbSampleIndexAcc(acc: *NanoVdbAccessor, ix: Float, iy: Float, iz: Float) Float {
    const g = acc.grid;
    const fx = @floor(ix);
    const fy = @floor(iy);
    const fz = @floor(iz);
    if (!validStencil(ix, iy, iz)) return g.background;

    const ux = ix - fx;
    const uy = iy - fy;
    const uz = iz - fz;
    const ci: i32 = @intFromFloat(fx);
    const cj: i32 = @intFromFloat(fy);
    const ck: i32 = @intFromFloat(fz);
    const lx: u32 = @as(u32, @bitCast(ci)) & 7;
    const ly: u32 = @as(u32, @bitCast(cj)) & 7;
    const lz: u32 = @as(u32, @bitCast(ck)) & 7;

    if (g.grid_type == @backingInt(NvdbGridType.float)) {
        const bx: u32 = @intFromBool(lx == 7);
        const by: u32 = @intFromBool(ly == 7);
        const bz: u32 = @intFromBool(lz == 7);
        const bsum = bx + by + bz;
        if (bsum == 0) {
            const pr = nvdbProbeLeaf(acc, g, ci, cj, ck);
            if (pr.leaf_off == 0) return pr.const_val;
            const base = (@as(usize, lx) << 6) | (@as(usize, ly) << 3) | @as(usize, lz);
            const v0 = Float4{
                loadLeafF32(g.data, pr.leaf_off, base + 0),
                loadLeafF32(g.data, pr.leaf_off, base + 1),
                loadLeafF32(g.data, pr.leaf_off, base + 8),
                loadLeafF32(g.data, pr.leaf_off, base + 9),
            };
            const v1 = Float4{
                loadLeafF32(g.data, pr.leaf_off, base + 64),
                loadLeafF32(g.data, pr.leaf_off, base + 65),
                loadLeafF32(g.data, pr.leaf_off, base + 72),
                loadLeafF32(g.data, pr.leaf_off, base + 73),
            };
            return nvdbTrilerp4(v0, v1, ux, uy, uz);
        }
        // Single-axis boundary fast path (~28.7% of samples): only 2 leaf probes instead of 8!
        if (bsum == 1) {
            const p0 = nvdbProbeLeaf(acc, g, ci, cj, ck);
            if (bx != 0) {
                const v0: Float4 = if (p0.leaf_off != 0) blk: {
                    const base = (@as(usize, 7) << 6) | (@as(usize, ly) << 3) | @as(usize, lz);
                    break :blk .{
                        loadLeafF32(g.data, p0.leaf_off, base + 0),
                        loadLeafF32(g.data, p0.leaf_off, base + 1),
                        loadLeafF32(g.data, p0.leaf_off, base + 8),
                        loadLeafF32(g.data, p0.leaf_off, base + 9),
                    };
                } else @splat(p0.const_val);

                const p1 = nvdbProbeLeaf(acc, g, ci + 1, cj, ck);
                const v1: Float4 = if (p1.leaf_off != 0) blk: {
                    const base = (@as(usize, ly) << 3) | @as(usize, lz);
                    break :blk .{
                        loadLeafF32(g.data, p1.leaf_off, base + 0),
                        loadLeafF32(g.data, p1.leaf_off, base + 1),
                        loadLeafF32(g.data, p1.leaf_off, base + 8),
                        loadLeafF32(g.data, p1.leaf_off, base + 9),
                    };
                } else @splat(p1.const_val);

                return nvdbTrilerp4(v0, v1, ux, uy, uz);
            } else if (by != 0) {
                const a0: Float4 = if (p0.leaf_off != 0) blk: {
                    const base = (@as(usize, lx) << 6) | (@as(usize, 7) << 3) | @as(usize, lz);
                    break :blk .{
                        loadLeafF32(g.data, p0.leaf_off, base + 0),
                        loadLeafF32(g.data, p0.leaf_off, base + 1),
                        loadLeafF32(g.data, p0.leaf_off, base + 64),
                        loadLeafF32(g.data, p0.leaf_off, base + 65),
                    };
                } else @splat(p0.const_val);

                const p1 = nvdbProbeLeaf(acc, g, ci, cj + 1, ck);
                const a1: Float4 = if (p1.leaf_off != 0) blk: {
                    const base = (@as(usize, lx) << 6) | @as(usize, lz);
                    break :blk .{
                        loadLeafF32(g.data, p1.leaf_off, base + 0),
                        loadLeafF32(g.data, p1.leaf_off, base + 1),
                        loadLeafF32(g.data, p1.leaf_off, base + 64),
                        loadLeafF32(g.data, p1.leaf_off, base + 65),
                    };
                } else @splat(p1.const_val);

                const vz0 = Float4{ a0[0], a1[0], a0[2], a1[2] };
                const vz1 = Float4{ a0[1], a1[1], a0[3], a1[3] };
                return nvdbTrilerpZ(vz0, vz1, ux, uy, uz);
            } else {
                // bz == 1: [v000, v010, v100, v110] and [v001, v011, v101, v111]
                const a0: Float4 = if (p0.leaf_off != 0) blk: {
                    const base = (@as(usize, lx) << 6) | (@as(usize, ly) << 3) | 7;
                    break :blk .{
                        loadLeafF32(g.data, p0.leaf_off, base + 0),
                        loadLeafF32(g.data, p0.leaf_off, base + 8),
                        loadLeafF32(g.data, p0.leaf_off, base + 64),
                        loadLeafF32(g.data, p0.leaf_off, base + 72),
                    };
                } else @splat(p0.const_val);

                const p1 = nvdbProbeLeaf(acc, g, ci, cj, ck + 1);
                const a1: Float4 = if (p1.leaf_off != 0) blk: {
                    const base = (@as(usize, lx) << 6) | (@as(usize, ly) << 3);
                    break :blk .{
                        loadLeafF32(g.data, p1.leaf_off, base + 0),
                        loadLeafF32(g.data, p1.leaf_off, base + 8),
                        loadLeafF32(g.data, p1.leaf_off, base + 64),
                        loadLeafF32(g.data, p1.leaf_off, base + 72),
                    };
                } else @splat(p1.const_val);

                return nvdbTrilerpZ(a0, a1, ux, uy, uz);
            }
        }
    }

    return @call(.never_inline, nvdbSampleIndexSlow, .{ acc, ci, cj, ck, ux, uy, uz });
}

// ============================================================================
// Parallel Hierarchical MajorantGrid Construction
// ============================================================================

const NvdbMajorantCtx = struct {
    lo: [3]Float,
    hi: [3]Float,
    g: *const NanoVdbGrid,
    rx: i32,
    ry: i32,
    rz: i32,
    out_max: []f32,
};

inline fn safeTruncF64ToI32(v: f64) i32 {
    if (!(v > -2147483648.0)) return std.math.minInt(i32);
    if (!(v < 2147483647.0)) return std.math.maxInt(i32);
    return @intFromFloat(v);
}

/// Majorant corners are Vec3R even in FP32, so the subtraction and the
/// z product use doubles before rounding to the map precision for FMA.
inline fn nvdbWorldToIndexVec3r(g: *const NanoVdbGrid, px: Float, py: Float, pz: Float) [3]f64 {
    const dx: Float = @floatCast(@as(f64, px) - g.vec[0]);
    const dy: Float = @floatCast(@as(f64, py) - g.vec[1]);
    const dz = @as(f64, pz) - g.vec[2];
    const m = &g.inv_mat;
    var out: [3]f64 = undefined;
    inline for (0..3) |i| {
        const z: Float = @floatCast(dz * m[3 * i + 2]);
        out[i] = @mulAdd(Float, dx, m[3 * i], @mulAdd(Float, dy, m[3 * i + 1], z));
    }
    return out;
}

inline fn nvdbBoundsLerp(t: Float, a: Float, b: Float) Float {
    return (1.0 - t) * a + t * b;
}

fn nvdbMajorantZWorker(c: *const NvdbMajorantCtx, z_start: usize, z_end: usize) void {
    const g = c.g;
    const rx = c.rx;
    const ry = c.ry;
    const rz = c.rz;
    const rxu: usize = @intCast(rx);
    const ryu: usize = @intCast(ry);

    var acc = g.initAccessor();

    for (z_start..z_end) |zu| {
        const z: i32 = @intCast(zu);
        const wz0 = nvdbBoundsLerp(@as(Float, @floatFromInt(z)) / @as(Float, @floatFromInt(rz)), c.lo[2], c.hi[2]);
        const wz1 = nvdbBoundsLerp(@as(Float, @floatFromInt(z + 1)) / @as(Float, @floatFromInt(rz)), c.lo[2], c.hi[2]);
        for (0..ryu) |yu| {
            const y: i32 = @intCast(yu);
            const wy0 = nvdbBoundsLerp(@as(Float, @floatFromInt(y)) / @as(Float, @floatFromInt(ry)), c.lo[1], c.hi[1]);
            const wy1 = nvdbBoundsLerp(@as(Float, @floatFromInt(y + 1)) / @as(Float, @floatFromInt(ry)), c.lo[1], c.hi[1]);
            const zy_base = rxu * (yu + ryu * zu);
            for (0..rxu) |xu| {
                const x: i32 = @intCast(xu);
                const wx0 = nvdbBoundsLerp(@as(Float, @floatFromInt(x)) / @as(Float, @floatFromInt(rx)), c.lo[0], c.hi[0]);
                const wx1 = nvdbBoundsLerp(@as(Float, @floatFromInt(x + 1)) / @as(Float, @floatFromInt(rx)), c.lo[0], c.hi[0]);

                const bx = [2]Float{ wx0, wx1 };
                const by = [2]Float{ wy0, wy1 };
                const bz = [2]Float{ wz0, wz1 };

                var imin = [3]f64{ 1e300, 1e300, 1e300 };
                var imax = [3]f64{ -1e300, -1e300, -1e300 };
                for (0..8) |corner| {
                    const ic = nvdbWorldToIndexVec3r(g, bx[corner & 1], by[(corner >> 1) & 1], bz[(corner >> 2) & 1]);
                    if (ic[0] < imin[0]) imin[0] = ic[0];
                    if (ic[0] > imax[0]) imax[0] = ic[0];
                    if (ic[1] < imin[1]) imin[1] = ic[1];
                    if (ic[1] > imax[1]) imax[1] = ic[1];
                    if (ic[2] < imin[2]) imin[2] = ic[2];
                    if (ic[2] > imax[2]) imax[2] = ic[2];
                }

                const ix0 = @max(safeTruncF64ToI32(@floor(imin[0] - 1.0)), g.imin[0]);
                const ix1 = @min(safeTruncF64ToI32(@ceil(imax[0] + 1.0)), g.imax[0]);
                const iy0 = @max(safeTruncF64ToI32(@floor(imin[1] - 1.0)), g.imin[1]);
                const iy1 = @min(safeTruncF64ToI32(@ceil(imax[1] + 1.0)), g.imax[1]);
                const iz0 = @max(safeTruncF64ToI32(@floor(imin[2] - 1.0)), g.imin[2]);
                const iz1 = @min(safeTruncF64ToI32(@ceil(imax[2] + 1.0)), g.imax[2]);

                var cell_max: f32 = 0.0;
                if (ix0 <= ix1 and iy0 <= iy1 and iz0 <= iz1) {
                    cell_max = nvdbBboxMax(g, &acc, ix0, iy0, iz0, ix1, iy1, iz1);
                }
                c.out_max[zy_base + xu] = cell_max;
            }
        }
    }
}

// ============================================================================
// Unit Tests
// ============================================================================

const test_upper = 736 + 64 + 32;
const test_lower = test_upper + 270400;
const test_values = test_lower + 33856 + 96;

fn syntheticGridBytes(alloc: std.mem.Allocator) ![]u8 {
    // Layout: GridData(672) + TreeData(64) + RootData(64) + 1 RootTile(32)
    //       + Upper(270400) + Lower(33856) + Leaf(2144)
    const root_off: usize = 672 + 64;
    const upper_off: usize = test_upper;
    const lower_off: usize = test_lower;
    const leaf_off: usize = lower_off + 33856;
    const total_sz: usize = leaf_off + 2144;

    const raw = try alloc.alloc(u8, total_sz);
    errdefer alloc.free(raw);
    @memset(raw, 0);

    // GridData header
    std.mem.writeInt(u64, raw[0..8], NVDB_MAGIC, .little);
    // Version major=32 at +16 (raw single-grid buffer without io::Header)
    std.mem.writeInt(u32, raw[16..20], @as(u32, 32) << 21, .little);
    // GridFlags: HasMinMax (bit 2) = 4
    std.mem.writeInt(u32, raw[20..24], 4, .little);
    @memcpy(raw[40 .. 40 + 7], "density");
    // Both inverse maps are identity.
    for (0..3) |i| std.mem.writeInt(u64, raw[456 + i * 32 ..][0..8], @bitCast(@as(f64, 1.0)), .little);
    std.mem.writeInt(u32, raw[332 + 0 * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    std.mem.writeInt(u32, raw[332 + 4 * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    std.mem.writeInt(u32, raw[332 + 8 * 4 ..][0..4], @bitCast(@as(f32, 1.0)), .little);
    // World bbox [0, 0, 0] .. [7, 7, 7] at +560
    for (0..3) |c| {
        std.mem.writeInt(u64, raw[560 + c * 8 ..][0..8], @bitCast(@as(f64, 0.0)), .little);
        std.mem.writeInt(u64, raw[584 + c * 8 ..][0..8], @bitCast(@as(f64, 7.0)), .little);
    }
    // GridType = FLOAT (1) at +636
    std.mem.writeInt(u32, raw[636..640], @backingInt(NvdbGridType.float), .little);
    // TreeData::mNodeOffset[3] at +696 = 64 (relative to TreeData at 672)
    std.mem.writeInt(u64, raw[696..704], 64, .little);

    // RootData at root_off: mBBox [0..7]^3, table_size=1, bg=0, min=0, max=21
    for (0..3) |c| {
        std.mem.writeInt(i32, raw[root_off + c * 4 ..][0..4], 0, .little);
        std.mem.writeInt(i32, raw[root_off + 12 + c * 4 ..][0..4], 7, .little);
    }
    std.mem.writeInt(u32, raw[root_off + 24 ..][0..4], 1, .little);
    std.mem.writeInt(u32, raw[root_off + 28 ..][0..4], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, raw[root_off + 32 ..][0..4], @bitCast(@as(f32, 0.0)), .little);
    std.mem.writeInt(u32, raw[root_off + 36 ..][0..4], @bitCast(@as(f32, 21.0)), .little);

    // RootTile 0: key=0, child = upper_off - root_off
    const tile_off = root_off + 64;
    std.mem.writeInt(u64, raw[tile_off..][0..8], 0, .little);
    std.mem.writeInt(i64, raw[tile_off + 8 ..][0..8], @intCast(upper_off - root_off), .little);

    // UpperInternal node at upper_off: child mask bit 0 set, table[0] = lower_off - upper_off
    std.mem.writeInt(u64, raw[upper_off + 4128 ..][0..8], 1, .little);
    std.mem.writeInt(i64, raw[upper_off + 8256 ..][0..8], @intCast(lower_off - upper_off), .little);

    // LowerInternal node at lower_off: child mask bit 0 set, table[0] = leaf_off - lower_off
    std.mem.writeInt(u64, raw[lower_off + 544 ..][0..8], 1, .little);
    std.mem.writeInt(i64, raw[lower_off + 1088 ..][0..8], @intCast(leaf_off - lower_off), .little);

    // LeafData at leaf_off: linear field f(x, y, z) = x + 2*y + 3*z (max at (7,7,7) = 42 -> set max_meta = 42)
    raw[leaf_off + 15] = 2; // has minmax
    std.mem.writeInt(u32, raw[leaf_off + 84 ..][0..4], @bitCast(@as(f32, 42.0)), .little);
    for (0..8) |x| {
        for (0..8) |y| {
            for (0..8) |z| {
                const vidx = (x << 6) | (y << 3) | z;
                const val: f32 = @floatFromInt(x + 2 * y + 3 * z);
                std.mem.writeInt(u32, raw[leaf_off + 96 + vidx * 4 ..][0..4], @bitCast(val), .little);
            }
        }
    }

    return raw;
}

test "NanoVDB synthetic 3-level Float grid: bounds, transforms, trilinear SIMD4 fast path & majorant" {
    const t = std.testing;
    const alloc = t.allocator;

    const raw = try syntheticGridBytes(alloc);
    defer alloc.free(raw);
    const total_sz = raw.len;
    var grid = try NanoVdbGrid.loadMem(alloc, raw, "density");
    defer grid.deinit(alloc);

    var wmin: [3]f32 = undefined;
    var wmax: [3]f32 = undefined;
    grid.worldBounds(&wmin, &wmax);
    try t.expectEqual([3]f32{ 0, 0, 0 }, wmin);
    try t.expectEqual([3]f32{ 7, 7, 7 }, wmax);

    var imin: [3]i32 = undefined;
    var imax: [3]i32 = undefined;
    grid.indexBounds(&imin, &imax);
    try t.expectEqual([3]i32{ 0, 0, 0 }, imin);
    try t.expectEqual([3]i32{ 7, 7, 7 }, imax);

    try t.expectApproxEqAbs(@as(f32, 1.0 + 4.0 + 9.0), grid.getVoxel(1, 2, 3), 1e-6);

    var acc = grid.initAccessor();
    // First call misses leaf cache and populates acc.leaf_vals; second hits ultra-hot SIMD4 fast path!
    const s1 = acc.sampleIndexFast(1.5, 2.25, 3.75);
    const s2 = acc.sampleIndexFast(2.5, 3.25, 4.75);
    try t.expect(acc.leaf_vals != null);
    try t.expectApproxEqAbs(@as(Float, 1.5 + 2.0 * 2.25 + 3.0 * 3.75), s1, 1e-5);
    try t.expectApproxEqAbs(@as(Float, 2.5 + 2.0 * 3.25 + 3.0 * 4.75), s2, 1e-5);

    // Single-axis boundary fast paths (lx==7, ly==7, lz==7) + multi-axis corner fallback
    const s_bx = acc.sampleIndexFast(7.5, 2.0, 3.0);
    const s_by = acc.sampleIndexFast(1.0, 7.5, 3.0);
    const s_bz = acc.sampleIndexFast(1.0, 2.0, 7.5);
    const s_corner = acc.sampleIndexFast(7.5, 7.5, 7.5);
    // Outside [0..7]^3 is background 0.0: at (7.5, 2, 3), half of f(7,2,3)=20 -> 10
    try t.expectApproxEqAbs(@as(Float, 0.5 * (7.0 + 4.0 + 9.0)), s_bx, 1e-5);
    try t.expectApproxEqAbs(@as(Float, 0.5 * (1.0 + 14.0 + 9.0)), s_by, 1e-5);
    try t.expectApproxEqAbs(@as(Float, 0.5 * (1.0 + 4.0 + 21.0)), s_bz, 1e-5);
    try t.expectApproxEqAbs(@as(Float, 0.125 * 42.0), s_corner, 1e-5);

    // Majorant grid 2x2x2
    var maj: [8]f32 = @splat(0.0);
    grid.buildMajorant(2, 2, 2, &maj);
    try t.expect(maj[0] > 0.0 and maj[7] >= 42.0);

    // Wrap raw grid inside a ZIP-compressed NanoVDB io::Header segment (codec = 1)
    const zpay = try deflate.zlibCompress(alloc, raw, 6);
    defer alloc.free(zpay);

    const gname = "density";
    const fsz: u64 = 8 + zpay.len;
    const seg_len = 16 + 176 + gname.len + @as(usize, @intCast(fsz));
    const seg = try alloc.alloc(u8, seg_len);
    defer alloc.free(seg);
    @memset(seg, 0);

    std.mem.writeInt(u64, seg[0..8], NVDB_MAGIC, .little);
    std.mem.writeInt(u32, seg[8..12], @as(u32, 32) << 21, .little);
    std.mem.writeInt(u16, seg[12..14], 1, .little); // grid count
    std.mem.writeInt(u16, seg[14..16], 1, .little); // codec = ZIP
    const md = seg[16..];
    std.mem.writeInt(u64, md[0..8], total_sz, .little);
    std.mem.writeInt(u64, md[8..16], fsz, .little);
    std.mem.writeInt(u64, md[16..24], nvdbStringHash(gname), .little);
    std.mem.writeInt(u32, md[136..140], @intCast(gname.len), .little);
    @memcpy(md[176 .. 176 + gname.len], gname);
    const pstart = 16 + 176 + gname.len;
    std.mem.writeInt(u64, seg[pstart .. pstart + 8], zpay.len, .little);
    @memcpy(seg[pstart + 8 .. pstart + 8 + zpay.len], zpay);

    var zgrid = try NanoVdbGrid.loadMem(alloc, seg, "density");
    defer zgrid.deinit(alloc);
    try t.expectApproxEqAbs(@as(Float, 1.5 + 2.0 * 2.25 + 3.0 * 3.75), zgrid.sampleWorld(.{ 1.5, 2.25, 3.75 }), 1e-5);
}

test "NanoVDB signed stencil limits reject only missing neighbors and nonfinite inputs" {
    const t = std.testing;
    const raw = try syntheticGridBytes(t.allocator);
    defer t.allocator.free(raw);
    std.mem.writeInt(u32, raw[764..768], @bitCast(@as(f32, 0.25)), .little);
    std.mem.writeInt(i64, raw[808..816], 0, .little);
    std.mem.writeInt(u32, raw[820..824], @bitCast(@as(f32, 0.75)), .little);
    for (0..3) |axis| {
        for ([_]i32{ std.math.minInt(i32), std.math.maxInt(i32) }) |endpoint| {
            const high = endpoint > 0;
            var key = [_]i32{ 0, 0, 0 };
            key[axis] = endpoint;
            std.mem.writeInt(u64, raw[800..808], nvdbCoordToRootKey(key[0], key[1], key[2]), .little);
            var grid = try NanoVdbGrid.loadMem(t.allocator, raw, "density");
            defer grid.deinit(t.allocator);
            var acc = grid.initAccessor();
            const limit: Float = @floatFromInt(endpoint);
            const bits = stypes.floatToBits(limit);
            const below = stypes.bitsToFloat(if (high) bits - 1 else bits + 1);
            const probes = [_]Float{ if (high) below else limit, if (high) limit else below, stypes.inf, -stypes.inf, stypes.nan };
            for (probes, 0..) |v, i| {
                var p: [3]Float = @splat(0);
                p[axis] = v;
                const want: Float = if (i == 0) 0.75 else 0.25;
                try t.expectEqual(want, grid.sampleIndex(p[0], p[1], p[2]));
                try t.expectEqual(want, acc.sampleIndexFast(p[0], p[1], p[2]));
            }
        }
    }
}

test "NanoVDB trilinear precision in the cached leaf, on faces, edges and corners" {
    const t = std.testing;
    const raw = try syntheticGridBytes(t.allocator);
    defer t.allocator.free(raw);
    for (0..512) |i| {
        const value = @as(f32, @floatFromInt((37 * i + 19) % 113)) / 13;
        std.mem.writeInt(u32, raw[test_values + 4 * i ..][0..4], @bitCast(value), .little);
    }
    var grid = try NanoVdbGrid.loadMem(t.allocator, raw, "density");
    defer grid.deinit(t.allocator);
    var acc = grid.initAccessor();
    for ([_]i32{ -1, 7 }) |edge| {
        for (0..8) |mask| {
            const x: i32 = if (mask & 1 != 0) edge else 2;
            const y: i32 = if (mask & 2 != 0) edge else 3;
            const z: i32 = if (mask & 4 != 0) edge else 4;
            const fx: Float = @floatFromInt(x);
            const fy: Float = @floatFromInt(y);
            const fz: Float = @floatFromInt(z);
            const px = fx + 0.3187;
            const py = fy + 0.4639;
            const pz = fz + 0.6191;
            var row: [2]Float = undefined;
            for (0..2) |dx| {
                var col: [2]Float = undefined;
                for (0..2) |dy| {
                    const ix = x + @as(i32, @intCast(dx));
                    const iy = y + @as(i32, @intCast(dy));
                    const a: Float = grid.getVoxel(ix, iy, z);
                    const b: Float = grid.getVoxel(ix, iy, z + 1);
                    col[dy] = a + (pz - fz) * (b - a);
                }
                row[dx] = col[0] + (py - fy) * (col[1] - col[0]);
            }
            const want = row[0] + (px - fx) * (row[1] - row[0]);
            try t.expectEqual(want, grid.sampleIndex(px, py, pz));
            try t.expectEqual(want, acc.sampleIndex(px, py, pz));
            try t.expectEqual(want, acc.sampleIndexFast(px, py, pz));
        }
    }
}

test "NanoVDB majorants include inactive leaf and tile values, and background only for missing roots" {
    const t = std.testing;
    const raw = try syntheticGridBytes(t.allocator);
    defer t.allocator.free(raw);
    @memset(raw[test_values..], 0);
    for (0..3) |a| std.mem.writeInt(i32, raw[748 + 4 * a ..][0..4], 4096, .little);
    // Stored statistics describe only the active value.
    std.mem.writeInt(u64, raw[test_upper + 24 ..][0..8], 2, .little);
    std.mem.writeInt(u64, raw[test_lower + 24 ..][0..8], 2, .little);
    for ([_]usize{ 772, test_upper + 8228, test_lower + 1060, test_values - 12, test_values }) |pos|
        std.mem.writeInt(u32, raw[pos..][0..4], @bitCast(@as(f32, 1)), .little);
    std.mem.writeInt(u32, raw[test_values + 4 * (4 << 6) ..][0..4], @bitCast(@as(f32, 7)), .little);
    std.mem.writeInt(u32, raw[test_lower + 1096 ..][0..4], @bitCast(@as(f32, 8)), .little);
    std.mem.writeInt(u32, raw[test_upper + 8264 ..][0..4], @bitCast(@as(f32, 9)), .little);
    std.mem.writeInt(u32, raw[764..768], @bitCast(@as(f32, 10)), .little);
    var grid = try NanoVdbGrid.loadMem(t.allocator, raw, "density");
    defer grid.deinit(t.allocator);
    for ([_]Float{ 6, 126, 4094, 4095 }, 0..) |e, i| {
        var value = [_]f32{0};
        grid.buildMajorantInBounds(1, 1, 1, @splat(0), @splat(e), &value);
        try t.expectEqual(@as(f32, @floatFromInt(7 + i)), value[0]);
    }
}

test "scene shares a density grid across media and clips the majorant walk to its bounds" {
    const t = std.testing;
    const scene_mod = @import("../scene/scene.zig");
    const raw = try syntheticGridBytes(t.allocator);
    defer t.allocator.free(raw);
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = fs.defaultIo();
    try tmp.dir.writeFile(io, .{ .sub_path = "fog.nvdb", .data = raw });
    var path: [4096]u8 = undefined;
    const n = try tmp.dir.realPath(io, &path);
    const name = try std.fs.path.join(t.allocator, &.{ path[0..n], "grids.pbrt" });
    defer t.allocator.free(name);
    const src =
        \\Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        \\WorldBegin
        \\MakeNamedMedium "a" "string type" "nanovdb" "string filename" "fog.nvdb"
        \\MakeNamedMedium "b" "string type" "nanovdb" "string filename" "fog.nvdb" "float scale" 2
    ;
    var scene = try scene_mod.loadSceneString(t.allocator, src, name, .{ .quiet = true }, null);
    defer scene.deinit();
    try t.expectEqual(1, scene.owned_nvdb_grids.len);
    try t.expectEqual(2, scene.media.items.items.len);
    const swl = scene_mod.SampledWavelengths{ .lambda = .{ 410, 510, 610, 710 } };
    const point = scene_mod.Vec3.init(1, 2, 3);
    const ray = scene_mod.Ray.init(scene_mod.Vec3.init(-1, 2, 3), scene_mod.Vec3.init(1, 0, 0), 0, -1);
    for (scene.media.items.items, 1..) |*medium, i| {
        try t.expect(medium.* == .nanovdb and !medium.isEmissive());
        const props = medium.samplePoint(point, &swl);
        // The fixture's field is x + 2y + 3z, scaled independently for each medium.
        const density: Float = @floatFromInt(14 * i);
        inline for (0..4) |lane| {
            try t.expectApproxEqAbs(density, props.sigma_a[lane], 1e-6);
            try t.expectApproxEqAbs(density, props.sigma_s[lane], 1e-6);
        }
        var it = medium.sampleRay(ray, 5, &swl);
        var end: Float = 1;
        var checked = false;
        while (it.next()) |seg| {
            try t.expectApproxEqAbs(end, seg.t_min, 2e-6);
            try t.expect(seg.t_max >= seg.t_min and seg.t_max <= 5);
            if (seg.t_min <= 2 and 2 < seg.t_max) {
                try t.expect(seg.sigma_maj[0] >= 2 * density);
                checked = true;
            }
            end = seg.t_max;
        }
        try t.expect(checked);
        try t.expectApproxEqAbs(@as(Float, 5), end, 2e-6);
        var clipped = medium.sampleRay(ray, 0.5, &swl);
        try t.expect(clipped.next() == null);
    }
}
