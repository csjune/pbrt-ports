// zig/src/codec/ply.zig — Zero-CRT PLY TriQuadMesh reader/writer, triangulation, normals & parallel Displace.
// Ported faithfully from c/src/codec/ply.c.
// Supports ASCII, fast Binary Little-Endian, Binary Big-Endian, transparent .ply.gz,
// exact #556 tri/quad face_indices splitting, BLP quad order [0,1,3,2], deterministic face-order
// vertex normals, and v4o-style level-synchronous parallel BFS Displace.
const std = @import("std");
const stypes = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const fs = @import("../sys/fs.zig");
const ctypes = @import("types.zig");
const deflate = @import("deflate.zig");

const Float = stypes.Float;

pub const PlyError = error{
    InvalidPly,
    InvalidHeader,
    IndexOutOfBounds,
    MissingUVs,
    InvalidMesh,
    OutOfMemory,
};

// ============================================================================
// PLY Header Parsing Types & Utilities
// ============================================================================

const PlyFormat = enum {
    invalid,
    ascii,
    bin_le,
    bin_be,
};

const PlyScalarType = enum {
    invalid,
    t_i8,
    t_u8,
    t_i16,
    t_u16,
    t_i32,
    t_u32,
    t_f32,
    t_f64,
};

const PlyPropRole = enum {
    none,
    x,
    y,
    z,
    nx,
    ny,
    nz,
    u,
    v,
    s,
    t,
    tu,
    tv,
    ts,
    tt,
    f_vidx,
    f_fidx,
};

const PlyProp = struct {
    is_list: bool = false,
    cnt_type: PlyScalarType = .invalid,
    val_type: PlyScalarType = .invalid,
    role: PlyPropRole = .none,
};

const PlyElem = struct {
    kind: u8 = 0, // 0=other, 1=vertex, 2=face
    count: usize = 0,
    prop_start: usize = 0,
    n_props: usize = 0,
};

fn plyParseType(s: []const u8) PlyScalarType {
    if (std.mem.eql(u8, s, "char") or std.mem.eql(u8, s, "int8")) return .t_i8;
    if (std.mem.eql(u8, s, "uchar") or std.mem.eql(u8, s, "uint8")) return .t_u8;
    if (std.mem.eql(u8, s, "short") or std.mem.eql(u8, s, "int16")) return .t_i16;
    if (std.mem.eql(u8, s, "ushort") or std.mem.eql(u8, s, "uint16")) return .t_u16;
    if (std.mem.eql(u8, s, "int") or std.mem.eql(u8, s, "int32")) return .t_i32;
    if (std.mem.eql(u8, s, "uint") or std.mem.eql(u8, s, "uint32")) return .t_u32;
    if (std.mem.eql(u8, s, "float") or std.mem.eql(u8, s, "float32")) return .t_f32;
    if (std.mem.eql(u8, s, "double") or std.mem.eql(u8, s, "float64")) return .t_f64;
    return .invalid;
}

fn plyTypeSize(tp: PlyScalarType) usize {
    return switch (tp) {
        .t_i8, .t_u8 => 1,
        .t_i16, .t_u16 => 2,
        .t_i32, .t_u32, .t_f32 => 4,
        .t_f64 => 8,
        .invalid => 0,
    };
}

fn plyVertRole(s: []const u8) PlyPropRole {
    if (std.mem.eql(u8, s, "x")) return .x;
    if (std.mem.eql(u8, s, "y")) return .y;
    if (std.mem.eql(u8, s, "z")) return .z;
    if (std.mem.eql(u8, s, "nx")) return .nx;
    if (std.mem.eql(u8, s, "ny")) return .ny;
    if (std.mem.eql(u8, s, "nz")) return .nz;
    if (std.mem.eql(u8, s, "u")) return .u;
    if (std.mem.eql(u8, s, "v")) return .v;
    if (std.mem.eql(u8, s, "s")) return .s;
    if (std.mem.eql(u8, s, "t")) return .t;
    if (std.mem.eql(u8, s, "texture_u")) return .tu;
    if (std.mem.eql(u8, s, "texture_v")) return .tv;
    if (std.mem.eql(u8, s, "texture_s")) return .ts;
    if (std.mem.eql(u8, s, "texture_t")) return .tt;
    return .none;
}

/// Read next header line token (does not cross '\n'). Returns empty slice at EOL/EOF.
fn plyHdrTok(buf: []const u8, pos_p: *usize) []const u8 {
    var p = pos_p.*;
    while (p < buf.len and (buf[p] == ' ' or buf[p] == '\t' or buf[p] == '\r')) p += 1;
    if (p >= buf.len or buf[p] == '\n') {
        pos_p.* = p;
        return &.{};
    }
    const start = p;
    while (p < buf.len and buf[p] != ' ' and buf[p] != '\t' and buf[p] != '\r' and buf[p] != '\n') p += 1;
    pos_p.* = p;
    return buf[start..p];
}

fn plySkipLine(buf: []const u8, pos_p: *usize) void {
    var p = pos_p.*;
    while (p < buf.len and buf[p] != '\n') p += 1;
    if (p < buf.len and buf[p] == '\n') p += 1;
    pos_p.* = p;
}

/// Bounds-safe ASCII token slice (safe on non-NUL mmap buffers).
fn plyAsciiTok(buf: []const u8, pos_p: *usize) ?[]const u8 {
    var p = pos_p.*;
    while (p < buf.len and (buf[p] == ' ' or buf[p] == '\t' or buf[p] == '\n' or buf[p] == '\r')) p += 1;
    if (p >= buf.len) {
        pos_p.* = p;
        return null;
    }
    const start = p;
    while (p < buf.len and buf[p] != ' ' and buf[p] != '\t' and buf[p] != '\n' and buf[p] != '\r') p += 1;
    pos_p.* = p;
    return if (p > start) buf[start..p] else null;
}

fn plyReadScalarF64(buf: []const u8, pos_p: *usize, fmt: PlyFormat, tid: PlyScalarType) ?f64 {
    if (fmt == .ascii) {
        const tok = plyAsciiTok(buf, pos_p) orelse return null;
        const v = std.fmt.parseFloat(f64, tok) catch return null;
        // ASCII float properties have the same precision as binary floats.
        if (tid == .t_f32 and @abs(v) <= std.math.floatMax(f32))
            return @as(f32, @floatCast(v));
        return v;
    }
    const p = pos_p.*;
    const rem = buf.len - p;
    const endian: std.builtin.Endian = if (fmt == .bin_be) .big else .little;
    switch (tid) {
        .t_i8 => {
            if (rem < 1) return null;
            pos_p.* = p + 1;
            return @floatFromInt(@as(i8, @bitCast(buf[p])));
        },
        .t_u8 => {
            if (rem < 1) return null;
            pos_p.* = p + 1;
            return @floatFromInt(buf[p]);
        },
        .t_i16 => {
            if (rem < 2) return null;
            pos_p.* = p + 2;
            return @floatFromInt(std.mem.readInt(i16, buf[p .. p + 2][0..2], endian));
        },
        .t_u16 => {
            if (rem < 2) return null;
            pos_p.* = p + 2;
            return @floatFromInt(std.mem.readInt(u16, buf[p .. p + 2][0..2], endian));
        },
        .t_i32 => {
            if (rem < 4) return null;
            pos_p.* = p + 4;
            return @floatFromInt(std.mem.readInt(i32, buf[p .. p + 4][0..4], endian));
        },
        .t_u32 => {
            if (rem < 4) return null;
            pos_p.* = p + 4;
            return @floatFromInt(std.mem.readInt(u32, buf[p .. p + 4][0..4], endian));
        },
        .t_f32 => {
            if (rem < 4) return null;
            pos_p.* = p + 4;
            const f: f32 = @bitCast(std.mem.readInt(u32, buf[p .. p + 4][0..4], endian));
            return @floatCast(f);
        },
        .t_f64 => {
            if (rem < 8) return null;
            pos_p.* = p + 8;
            return @bitCast(std.mem.readInt(u64, buf[p .. p + 8][0..8], endian));
        },
        .invalid => return null,
    }
}

fn plyReadScalarI64(buf: []const u8, pos_p: *usize, fmt: PlyFormat, tid: PlyScalarType) ?i64 {
    if (fmt == .ascii) {
        const tok = plyAsciiTok(buf, pos_p) orelse return null;
        if (tid == .t_f32 or tid == .t_f64) {
            const d = std.fmt.parseFloat(f64, tok) catch return null;
            if (!math.isfinite(d) or d < -2147483648.0 or d > 2147483647.0) return null;
            return @intFromFloat(d);
        }
        return std.fmt.parseInt(i64, tok, 10) catch null;
    }
    const p = pos_p.*;
    const rem = buf.len - p;
    const endian: std.builtin.Endian = if (fmt == .bin_be) .big else .little;
    switch (tid) {
        .t_i8 => {
            if (rem < 1) return null;
            pos_p.* = p + 1;
            return @as(i8, @bitCast(buf[p]));
        },
        .t_u8 => {
            if (rem < 1) return null;
            pos_p.* = p + 1;
            return buf[p];
        },
        .t_i16 => {
            if (rem < 2) return null;
            pos_p.* = p + 2;
            return std.mem.readInt(i16, buf[p .. p + 2][0..2], endian);
        },
        .t_u16 => {
            if (rem < 2) return null;
            pos_p.* = p + 2;
            return std.mem.readInt(u16, buf[p .. p + 2][0..2], endian);
        },
        .t_i32 => {
            if (rem < 4) return null;
            pos_p.* = p + 4;
            return std.mem.readInt(i32, buf[p .. p + 4][0..4], endian);
        },
        .t_u32 => {
            if (rem < 4) return null;
            pos_p.* = p + 4;
            return std.mem.readInt(u32, buf[p .. p + 4][0..4], endian);
        },
        .t_f32 => {
            if (rem < 4) return null;
            pos_p.* = p + 4;
            const f: f32 = @bitCast(std.mem.readInt(u32, buf[p .. p + 4][0..4], endian));
            const d: f64 = @floatCast(f);
            if (!math.isfinite(d) or d < -2147483648.0 or d > 2147483647.0) return null;
            return @intFromFloat(d);
        },
        .t_f64 => {
            if (rem < 8) return null;
            pos_p.* = p + 8;
            const d: f64 = @bitCast(std.mem.readInt(u64, buf[p .. p + 8][0..8], endian));
            if (!math.isfinite(d) or d < -2147483648.0 or d > 2147483647.0) return null;
            return @intFromFloat(d);
        },
        .invalid => return null,
    }
}

// ============================================================================
// Fast Binary Little-Endian Parallel Unpack Workers (matching v4o TryReadPLYBinaryLE)
// ============================================================================

inline fn loadF32LeAsFloat(p: []const u8) Float {
    const f: f32 = @bitCast(std.mem.readInt(u32, p[0..4], .little));
    return @floatCast(f);
}

const PlyUnpackVertCtx = struct {
    vp: []const u8,
    stride: usize,
    p_out: []Float,
    n_out: ?[]Float,
    uv_out: ?[]Float,
    off_x: usize,
    off_y: usize,
    off_z: usize,
    off_nx: usize,
    off_ny: usize,
    off_nz: usize,
    off_u: usize,
    off_v: usize,
};

fn plyUnpackVertsWorker(c: *const PlyUnpackVertCtx, start: usize, end: usize) void {
    for (start..end) |idx| {
        const rec = c.vp[idx * c.stride ..];
        c.p_out[idx * 3 + 0] = loadF32LeAsFloat(rec[c.off_x..]);
        c.p_out[idx * 3 + 1] = loadF32LeAsFloat(rec[c.off_y..]);
        c.p_out[idx * 3 + 2] = loadF32LeAsFloat(rec[c.off_z..]);
        if (c.n_out) |no| {
            no[idx * 3 + 0] = loadF32LeAsFloat(rec[c.off_nx..]);
            no[idx * 3 + 1] = loadF32LeAsFloat(rec[c.off_ny..]);
            no[idx * 3 + 2] = loadF32LeAsFloat(rec[c.off_nz..]);
        }
        if (c.uv_out) |uvo| {
            uvo[idx * 2 + 0] = loadF32LeAsFloat(rec[c.off_u..]);
            uvo[idx * 2 + 1] = loadF32LeAsFloat(rec[c.off_v..]);
        }
    }
}

const PlyUnpackTri13Ctx = struct {
    fp: []const u8,
    tri_out: []i32,
    all_tri: std.atomic.Value(u32) = .init(1),
};

fn plyUnpackTri13Worker(c: *PlyUnpackTri13Ctx, start: usize, end: usize) void {
    for (start..end) |idx| {
        const rec = c.fp[idx * 13 ..];
        if (rec[0] != 3) {
            c.all_tri.store(0, .monotonic);
            return;
        }
        c.tri_out[idx * 3 + 0] = std.mem.readInt(i32, rec[1..5], .little);
        c.tri_out[idx * 3 + 1] = std.mem.readInt(i32, rec[5..9], .little);
        c.tri_out[idx * 3 + 2] = std.mem.readInt(i32, rec[9..13], .little);
    }
}

const PlyValidateIdxCtx = struct {
    indices: []const i32,
    n_verts: i32,
    bad: std.atomic.Value(u32) = .init(0),
};

fn plyValidateIdxWorker(c: *PlyValidateIdxCtx, start: usize, end: usize) void {
    const nv = c.n_verts;
    for (start..end) |idx| {
        const v = c.indices[idx];
        if (v < 0 or v >= nv) {
            c.bad.store(1, .monotonic);
            return;
        }
    }
}

fn plyValidateIndices(indices: []const i32, n_verts: i32) bool {
    if (indices.len == 0) return true;
    if (indices.len >= 65536 and thread.getNumThreads() > 1) {
        var ctx = PlyValidateIdxCtx{ .indices = indices, .n_verts = n_verts };
        thread.parallelFor(indices.len, 16384, &ctx, plyValidateIdxWorker);
        if (ctx.bad.load(.monotonic) == 0) return true;
    }
    for (indices) |v| {
        if (v < 0 or v >= n_verts) {
            var msg_buf: [128]u8 = undefined;
            const msg = std.fmt.bufPrint(&msg_buf, "ply: vertex index {d} out of bounds [0..{d})\n", .{ v, n_verts }) catch "";
            fs.writeStderr(msg);
            return false;
        }
    }
    return true;
}

// ============================================================================
// Unified PLY Reader (ASCII + Fast Binary-LE + Binary-BE + Gzip + #556)
// ============================================================================

fn plyParseMem(allocator: std.mem.Allocator, buf: []const u8, path_label: []const u8) !ctypes.TriQuadMesh {
    if (buf.len < 4) return error.InvalidPly;

    var pos: usize = 0;
    const magic = plyHdrTok(buf, &pos);
    if (!std.mem.eql(u8, magic, "ply")) return error.InvalidPly;
    plySkipLine(buf, &pos);

    var fmt: PlyFormat = .invalid;
    var saw_end = false;
    var elems: std.ArrayList(PlyElem) = .empty;
    defer elems.deinit(allocator);
    var props: std.ArrayList(PlyProp) = .empty;
    defer props.deinit(allocator);
    try elems.ensureTotalCapacity(allocator, 16);
    try props.ensureTotalCapacity(allocator, 64);

    var v_el_opt: ?usize = null;
    var f_el_opt: ?usize = null;

    var line_no: usize = 0;
    while (line_no < 4096 and pos < buf.len) : (line_no += 1) {
        const tok = plyHdrTok(buf, &pos);
        if (tok.len == 0) {
            plySkipLine(buf, &pos);
            continue;
        }
        if (std.mem.eql(u8, tok, "comment") or std.mem.eql(u8, tok, "obj_info")) {
            plySkipLine(buf, &pos);
            continue;
        }
        if (std.mem.eql(u8, tok, "end_header")) {
            plySkipLine(buf, &pos);
            saw_end = true;
            break;
        }
        if (std.mem.eql(u8, tok, "format")) {
            const t1 = plyHdrTok(buf, &pos);
            if (t1.len == 0) return error.InvalidHeader;
            if (std.mem.eql(u8, t1, "ascii")) {
                fmt = .ascii;
            } else if (std.mem.eql(u8, t1, "binary_little_endian")) {
                fmt = .bin_le;
            } else if (std.mem.eql(u8, t1, "binary_big_endian")) {
                fmt = .bin_be;
            } else {
                return error.InvalidHeader;
            }
            plySkipLine(buf, &pos);
            continue;
        }
        if (std.mem.eql(u8, tok, "element")) {
            const name = plyHdrTok(buf, &pos);
            const cnt_s = plyHdrTok(buf, &pos);
            if (name.len == 0 or cnt_s.len == 0) return error.InvalidHeader;
            const cnt = std.fmt.parseInt(i64, cnt_s, 10) catch return error.InvalidHeader;
            if (cnt < 0) return error.InvalidHeader;
            var kind: u8 = 0;
            if (std.mem.eql(u8, name, "vertex") and v_el_opt == null) {
                kind = 1;
                v_el_opt = elems.items.len;
            } else if (std.mem.eql(u8, name, "face") and f_el_opt == null) {
                kind = 2;
                f_el_opt = elems.items.len;
            }
            try elems.append(allocator, .{
                .kind = kind,
                .count = @intCast(cnt),
                .prop_start = props.items.len,
                .n_props = 0,
            });
            plySkipLine(buf, &pos);
            continue;
        }
        if (std.mem.eql(u8, tok, "property")) {
            if (elems.items.len == 0) return error.InvalidHeader;
            const t1 = plyHdrTok(buf, &pos);
            if (t1.len == 0) return error.InvalidHeader;
            var pr = PlyProp{};
            const cur_el = &elems.items[elems.items.len - 1];
            if (std.mem.eql(u8, t1, "list")) {
                const t2 = plyHdrTok(buf, &pos);
                const t3 = plyHdrTok(buf, &pos);
                const t4 = plyHdrTok(buf, &pos);
                if (t2.len == 0 or t3.len == 0 or t4.len == 0) return error.InvalidHeader;
                pr.is_list = true;
                pr.cnt_type = plyParseType(t2);
                pr.val_type = plyParseType(t3);
                if (pr.cnt_type == .invalid or pr.val_type == .invalid) return error.InvalidHeader;
                if (cur_el.kind == 2 and (std.mem.eql(u8, t4, "vertex_indices") or std.mem.eql(u8, t4, "vertex_index"))) {
                    pr.role = .f_vidx;
                }
            } else {
                const t2 = plyHdrTok(buf, &pos);
                if (t2.len == 0) return error.InvalidHeader;
                pr.is_list = false;
                pr.val_type = plyParseType(t1);
                if (pr.val_type == .invalid) return error.InvalidHeader;
                if (cur_el.kind == 1) {
                    pr.role = plyVertRole(t2);
                } else if (cur_el.kind == 2 and std.mem.eql(u8, t2, "face_indices")) {
                    pr.role = .f_fidx;
                }
            }
            try props.append(allocator, pr);
            cur_el.n_props += 1;
            plySkipLine(buf, &pos);
            continue;
        }
        return error.InvalidHeader;
    }

    if (!saw_end or fmt == .invalid or v_el_opt == null or f_el_opt == null) {
        return error.InvalidHeader;
    }
    const v_el = v_el_opt.?;
    const f_el = f_el_opt.?;

    const v_cnt = elems.items[v_el].count;
    const f_cnt = elems.items[f_el].count;
    if (v_cnt == 0 or v_cnt > @as(usize, std.math.maxInt(i32)) / 3 or f_cnt > @as(usize, std.math.maxInt(i32)) / 4) {
        return error.InvalidHeader;
    }

    // Inspect vertex properties (exact pbrt-v4 UV priority: u/v > s/t > texture_u/v > texture_s/t)
    var has_x = false;
    var has_y = false;
    var has_z = false;
    var has_nx = false;
    var has_ny = false;
    var has_nz = false;
    var uv_pair = [4][2]bool{ .{ false, false }, .{ false, false }, .{ false, false }, .{ false, false } };

    const v_ps = elems.items[v_el].prop_start;
    const v_np = elems.items[v_el].n_props;
    for (props.items[v_ps .. v_ps + v_np]) |pr| {
        if (pr.is_list) continue;
        switch (pr.role) {
            .x => has_x = true,
            .y => has_y = true,
            .z => has_z = true,
            .nx => has_nx = true,
            .ny => has_ny = true,
            .nz => has_nz = true,
            .u => uv_pair[0][0] = true,
            .v => uv_pair[0][1] = true,
            .s => uv_pair[1][0] = true,
            .t => uv_pair[1][1] = true,
            .tu => uv_pair[2][0] = true,
            .tv => uv_pair[2][1] = true,
            .ts => uv_pair[3][0] = true,
            .tt => uv_pair[3][1] = true,
            else => {},
        }
    }
    if (!has_x or !has_y or !has_z) return error.InvalidHeader;

    const has_n = has_nx and has_ny and has_nz;
    var u_role: PlyPropRole = .none;
    var v_role: PlyPropRole = .none;
    const uv_u_roles = [4]PlyPropRole{ .u, .s, .tu, .ts };
    const uv_v_roles = [4]PlyPropRole{ .v, .t, .tv, .tt };
    for (0..4) |k| {
        if (uv_pair[k][0] and uv_pair[k][1]) {
            u_role = uv_u_roles[k];
            v_role = uv_v_roles[k];
            break;
        }
    }
    const has_uv = u_role != .none;

    // Normalize vertex roles to x/y/z, nx/ny/nz, u/v
    for (props.items[v_ps .. v_ps + v_np]) |*pr| {
        if (pr.is_list) {
            pr.role = .none;
            continue;
        }
        switch (pr.role) {
            .x, .y, .z => {},
            .nx, .ny, .nz => {
                if (!has_n) pr.role = .none;
            },
            else => {
                if (has_uv and pr.role == u_role) {
                    pr.role = .u;
                } else if (has_uv and pr.role == v_role) {
                    pr.role = .v;
                } else {
                    pr.role = .none;
                }
            },
        }
    }

    // Check face properties
    var has_vidx = false;
    var has_fidx = false;
    const f_ps = elems.items[f_el].prop_start;
    const f_np = elems.items[f_el].n_props;
    for (props.items[f_ps .. f_ps + f_np]) |pr| {
        if (pr.role == .f_vidx) has_vidx = true;
        if (pr.role == .f_fidx) has_fidx = true;
    }
    if (!has_vidx) return error.InvalidHeader;

    var out = ctypes.TriQuadMesh{
        .n_verts = @intCast(v_cnt),
    };
    errdefer out.deinit(allocator);

    out.p = try allocator.alloc(Float, v_cnt * 3);
    if (has_n) out.n = try allocator.alloc(Float, v_cnt * 3);
    if (has_uv) out.uv = try allocator.alloc(Float, v_cnt * 2);

    // ------------------------------------------------------------------------
    // Fast Binary Little-Endian Path (v4o TryReadPLYBinaryLE equivalent)
    // ------------------------------------------------------------------------
    var try_fast_le = (fmt == .bin_le and elems.items.len == 2 and v_el == 0 and f_el == 1);
    var v_stride: usize = 0;
    var off_x: usize = 0;
    var off_y: usize = 0;
    var off_z: usize = 0;
    var off_nx: usize = 0;
    var off_ny: usize = 0;
    var off_nz: usize = 0;
    var off_u: usize = 0;
    var off_v: usize = 0;

    if (try_fast_le) {
        for (props.items[v_ps .. v_ps + v_np]) |pr| {
            if (pr.is_list) {
                try_fast_le = false;
                break;
            }
            const sz = plyTypeSize(pr.val_type);
            if (pr.role != .none and pr.val_type != .t_f32) {
                try_fast_le = false;
                break;
            }
            switch (pr.role) {
                .x => off_x = v_stride,
                .y => off_y = v_stride,
                .z => off_z = v_stride,
                .nx => off_nx = v_stride,
                .ny => off_ny = v_stride,
                .nz => off_nz = v_stride,
                .u => off_u = v_stride,
                .v => off_v = v_stride,
                else => {},
            }
            v_stride += sz;
        }
    }

    var fast_fidx_after = false;
    var fast_cnt_t: PlyScalarType = .invalid;
    if (try_fast_le) {
        const isIntCnt = struct {
            fn f(tp: PlyScalarType) bool {
                return switch (tp) {
                    .t_i8, .t_u8, .t_i16, .t_u16, .t_i32, .t_u32 => true,
                    else => false,
                };
            }
        }.f;
        if (f_np == 1 and props.items[f_ps].role == .f_vidx) {
            const vp = props.items[f_ps];
            if (isIntCnt(vp.cnt_type) and (vp.val_type == .t_i32 or vp.val_type == .t_u32)) {
                fast_cnt_t = vp.cnt_type;
            } else {
                try_fast_le = false;
            }
        } else if (f_np == 2 and props.items[f_ps].role == .f_vidx and props.items[f_ps + 1].role == .f_fidx) {
            const vp = props.items[f_ps];
            const fp = props.items[f_ps + 1];
            if (isIntCnt(vp.cnt_type) and (vp.val_type == .t_i32 or vp.val_type == .t_u32) and
                (fp.val_type == .t_i32 or fp.val_type == .t_u32))
            {
                fast_cnt_t = vp.cnt_type;
                fast_fidx_after = true;
            } else {
                try_fast_le = false;
            }
        } else {
            try_fast_le = false;
        }
    }

    if (try_fast_le) {
        const payload = buf[pos..];
        if (v_stride == 0 or v_cnt > payload.len / v_stride) return error.InvalidPly;
        const v_bytes = v_cnt * v_stride;
        const vptr = payload[0..v_bytes];
        const fptr = payload[v_bytes..];

        // Direct memcpy (FP32 little-endian) or parallel unpack vertices
        const can_direct_copy = comptime (!stypes.float_as_double and @import("builtin").cpu.arch.endian() == .little);
        if (can_direct_copy and v_stride == 12 and off_x == 0 and off_y == 4 and off_z == 8 and !has_n and !has_uv) {
            @memcpy(std.mem.sliceAsBytes(out.p), vptr);
        } else {
            const vctx = PlyUnpackVertCtx{
                .vp = vptr,
                .stride = v_stride,
                .p_out = out.p,
                .n_out = out.n,
                .uv_out = out.uv,
                .off_x = off_x,
                .off_y = off_y,
                .off_z = off_z,
                .off_nx = off_nx,
                .off_ny = off_ny,
                .off_nz = off_nz,
                .off_u = off_u,
                .off_v = off_v,
            };
            if (v_cnt >= 32768 and thread.getNumThreads() > 1) {
                thread.parallelFor(v_cnt, 8192, &vctx, plyUnpackVertsWorker);
            } else {
                plyUnpackVertsWorker(&vctx, 0, v_cnt);
            }
        }

        // Pure-triangle parallel fast path (count_type = u8/i8, no face_indices, 13B/face)
        var done_faces = false;
        if (!fast_fidx_after and (fast_cnt_t == .t_u8 or fast_cnt_t == .t_i8) and
            f_cnt > 0 and fptr.len == f_cnt * 13)
        {
            const tris = try allocator.alloc(i32, f_cnt * 3);
            var tctx = PlyUnpackTri13Ctx{ .fp = fptr, .tri_out = tris };
            if (f_cnt >= 32768 and thread.getNumThreads() > 1) {
                thread.parallelFor(f_cnt, 8192, &tctx, plyUnpackTri13Worker);
            } else {
                plyUnpackTri13Worker(&tctx, 0, f_cnt);
            }
            if (tctx.all_tri.load(.monotonic) != 0) {
                out.tri_indices = tris;
                out.n_tris = @intCast(f_cnt);
                done_faces = true;
            } else {
                allocator.free(tris);
            }
        }

        if (!done_faces) {
            var tris: std.ArrayList(i32) = .empty;
            defer tris.deinit(allocator);
            var quads: std.ArrayList(i32) = .empty;
            defer quads.deinit(allocator);
            var tfi: std.ArrayList(i32) = .empty;
            defer tfi.deinit(allocator);
            var qfi: std.ArrayList(i32) = .empty;
            defer qfi.deinit(allocator);

            if (f_cnt > 0) {
                try tris.ensureTotalCapacity(allocator, f_cnt * 3);
                if (fast_fidx_after) try tfi.ensureTotalCapacity(allocator, f_cnt);
            }

            var fpos: usize = 0;
            const csz = plyTypeSize(fast_cnt_t);
            var warned: i32 = 0;
            for (0..f_cnt) |_| {
                if (fptr.len - fpos < csz) return error.InvalidPly;
                const nfv: i64 = switch (fast_cnt_t) {
                    .t_i8 => @as(i8, @bitCast(fptr[fpos])),
                    .t_u8 => fptr[fpos],
                    .t_i16 => std.mem.readInt(i16, fptr[fpos .. fpos + 2][0..2], .little),
                    .t_u16 => std.mem.readInt(u16, fptr[fpos .. fpos + 2][0..2], .little),
                    .t_i32 => std.mem.readInt(i32, fptr[fpos .. fpos + 4][0..4], .little),
                    .t_u32 => std.mem.readInt(u32, fptr[fpos .. fpos + 4][0..4], .little),
                    else => return error.InvalidPly,
                };
                fpos += csz;
                if (nfv < 0 or @as(usize, @intCast(nfv)) > (fptr.len - fpos) / 4) return error.InvalidPly;
                if (nfv == 3) {
                    const v0 = std.mem.readInt(i32, fptr[fpos + 0 .. fpos + 4][0..4], .little);
                    const v1 = std.mem.readInt(i32, fptr[fpos + 4 .. fpos + 8][0..4], .little);
                    const v2 = std.mem.readInt(i32, fptr[fpos + 8 .. fpos + 12][0..4], .little);
                    try tris.appendSlice(allocator, &[_]i32{ v0, v1, v2 });
                } else if (nfv == 4) {
                    const v0 = std.mem.readInt(i32, fptr[fpos + 0 .. fpos + 4][0..4], .little);
                    const v1 = std.mem.readInt(i32, fptr[fpos + 4 .. fpos + 8][0..4], .little);
                    const v2 = std.mem.readInt(i32, fptr[fpos + 8 .. fpos + 12][0..4], .little);
                    const v3 = std.mem.readInt(i32, fptr[fpos + 12 .. fpos + 16][0..4], .little);
                    // BLP order: [0, 1, 3, 2] matching pbrt-v4
                    try quads.appendSlice(allocator, &[_]i32{ v0, v1, v3, v2 });
                } else {
                    if (warned < 5) {
                        var msg_buf: [256]u8 = undefined;
                        const msg = std.fmt.bufPrint(
                            &msg_buf,
                            "ply: {s}: ignoring face with {d} vertices (only tris/quads supported)\n",
                            .{ path_label, nfv },
                        ) catch "";
                        fs.writeStderr(msg);
                        warned += 1;
                    }
                }
                fpos += @as(usize, @intCast(nfv)) * 4;
                if (fast_fidx_after) {
                    if (fptr.len - fpos < 4) return error.InvalidPly;
                    const fidx = std.mem.readInt(i32, fptr[fpos .. fpos + 4][0..4], .little);
                    fpos += 4;
                    if (nfv == 3) {
                        try tfi.append(allocator, fidx);
                    } else if (nfv == 4) {
                        try qfi.append(allocator, fidx);
                    }
                }
            }

            if (tris.items.len > 0) {
                out.n_tris = @intCast(tris.items.len / 3);
                out.tri_indices = try tris.toOwnedSlice(allocator);
            }
            if (quads.items.len > 0) {
                out.n_quads = @intCast(quads.items.len / 4);
                out.quad_indices = try quads.toOwnedSlice(allocator);
            }
            if (tfi.items.len > 0) out.tri_face_indices = try tfi.toOwnedSlice(allocator);
            if (qfi.items.len > 0) out.quad_face_indices = try qfi.toOwnedSlice(allocator);
        }
    } else {
        // --------------------------------------------------------------------
        // General Path (ASCII, Binary-BE, arbitrary element order & scalar types)
        // --------------------------------------------------------------------
        var tris: std.ArrayList(i32) = .empty;
        defer tris.deinit(allocator);
        var quads: std.ArrayList(i32) = .empty;
        defer quads.deinit(allocator);
        var raw_fi: std.ArrayList(i32) = .empty;
        defer raw_fi.deinit(allocator);

        var face_kinds: []u8 = &.{};
        defer if (face_kinds.len > 0) allocator.free(face_kinds);
        if (f_cnt > 0) {
            face_kinds = try allocator.alloc(u8, f_cnt);
            @memset(face_kinds, 0);
            try tris.ensureTotalCapacity(allocator, f_cnt * 3);
            if (has_fidx) try raw_fi.ensureTotalCapacity(allocator, f_cnt);
        }

        var warned: i32 = 0;
        for (elems.items, 0..) |el, ei| {
            const ec = el.count;
            const ps = el.prop_start;
            const np = el.n_props;

            for (0..ec) |ii| {
                for (props.items[ps .. ps + np]) |pr| {
                    if (pr.is_list) {
                        const lc = plyReadScalarI64(buf, &pos, fmt, pr.cnt_type) orelse return error.InvalidPly;
                        if (lc < 0 or lc > std.math.maxInt(i32)) return error.InvalidPly;

                        if (ei == f_el and pr.role == .f_vidx) {
                            var fv: [4]i32 = @splat(0);
                            var k: i64 = 0;
                            while (k < lc) : (k += 1) {
                                const vid = plyReadScalarI64(buf, &pos, fmt, pr.val_type) orelse return error.InvalidPly;
                                if (k < 4) {
                                    if (vid < 0 or @as(usize, @intCast(vid)) >= v_cnt) return error.IndexOutOfBounds;
                                    fv[@intCast(k)] = @intCast(vid);
                                }
                            }
                            if (lc == 3) {
                                face_kinds[ii] = 3;
                                try tris.appendSlice(allocator, &[_]i32{ fv[0], fv[1], fv[2] });
                            } else if (lc == 4) {
                                face_kinds[ii] = 4;
                                // BLP order: [0, 1, 3, 2] matching pbrt-v4
                                try quads.appendSlice(allocator, &[_]i32{ fv[0], fv[1], fv[3], fv[2] });
                            } else {
                                face_kinds[ii] = 0;
                                if (warned < 5) {
                                    var msg_buf: [256]u8 = undefined;
                                    const msg = std.fmt.bufPrint(
                                        &msg_buf,
                                        "ply: {s}: ignoring face with {d} vertices (only tris/quads supported)\n",
                                        .{ path_label, lc },
                                    ) catch "";
                                    fs.writeStderr(msg);
                                    warned += 1;
                                }
                            }
                        } else {
                            var k: i64 = 0;
                            while (k < lc) : (k += 1) {
                                _ = plyReadScalarF64(buf, &pos, fmt, pr.val_type) orelse return error.InvalidPly;
                            }
                        }
                    } else {
                        if (ei == f_el and pr.role == .f_fidx) {
                            const fiv = plyReadScalarI64(buf, &pos, fmt, pr.val_type) orelse return error.InvalidPly;
                            if (fiv < std.math.minInt(i32) or fiv > std.math.maxInt(i32)) return error.InvalidPly;
                            try raw_fi.append(allocator, @intCast(fiv));
                        } else {
                            const sv = plyReadScalarF64(buf, &pos, fmt, pr.val_type) orelse return error.InvalidPly;
                            if (ei == v_el and pr.role != .none) {
                                const fv: Float = @floatCast(sv);
                                switch (pr.role) {
                                    .x => out.p[ii * 3 + 0] = fv,
                                    .y => out.p[ii * 3 + 1] = fv,
                                    .z => out.p[ii * 3 + 2] = fv,
                                    .nx => out.n.?[ii * 3 + 0] = fv,
                                    .ny => out.n.?[ii * 3 + 1] = fv,
                                    .nz => out.n.?[ii * 3 + 2] = fv,
                                    .u => out.uv.?[ii * 2 + 0] = fv,
                                    .v => out.uv.?[ii * 2 + 1] = fv,
                                    else => {},
                                }
                            }
                        }
                    }
                }
            }
        }

        if (tris.items.len > 0) {
            out.n_tris = @intCast(tris.items.len / 3);
            out.tri_indices = try tris.toOwnedSlice(allocator);
        }
        if (quads.items.len > 0) {
            out.n_quads = @intCast(quads.items.len / 4);
            out.quad_indices = try quads.toOwnedSlice(allocator);
        }

        // Exact #556 semantics: split raw_fi into tri_face_indices and quad_face_indices
        // using face_kinds in file order, dropping skipped non-3/4-gon faces.
        if (raw_fi.items.len > 0) {
            if (raw_fi.items.len != f_cnt) {
                var msg_buf: [256]u8 = undefined;
                const msg = std.fmt.bufPrint(
                    &msg_buf,
                    "ply: {s}: warning: face_indices count ({d}) != face count ({d}); discarding.\n",
                    .{ path_label, raw_fi.items.len, f_cnt },
                ) catch "";
                fs.writeStderr(msg);
            } else {
                const nt: usize = @intCast(out.n_tris);
                const nq: usize = @intCast(out.n_quads);
                const tfi: ?[]i32 = if (nt > 0) try allocator.alloc(i32, nt) else null;
                errdefer if (tfi) |a| allocator.free(a);
                const qfi: ?[]i32 = if (nq > 0) try allocator.alloc(i32, nq) else null;
                errdefer if (qfi) |a| allocator.free(a);

                var ti: usize = 0;
                var qi: usize = 0;
                for (0..f_cnt) |idx| {
                    if (face_kinds[idx] == 3 and ti < nt) {
                        tfi.?[ti] = raw_fi.items[idx];
                        ti += 1;
                    } else if (face_kinds[idx] == 4 and qi < nq) {
                        qfi.?[qi] = raw_fi.items[idx];
                        qi += 1;
                    }
                }
                out.tri_face_indices = tfi;
                out.quad_face_indices = qfi;
            }
        }
    }

    if (!plyValidateIndices(out.tri_indices, out.n_verts) or
        !plyValidateIndices(out.quad_indices, out.n_verts))
    {
        return error.IndexOutOfBounds;
    }

    return out;
}

pub fn readMem(allocator: std.mem.Allocator, data: []const u8) !ctypes.TriQuadMesh {
    // Transparent .ply.gz detection via RFC 1952 magic 0x1F 0x8B
    if (data.len >= 18 and data[0] == 0x1F and data[1] == 0x8B) {
        const dec = try deflate.gzipDecompress(allocator, data);
        defer allocator.free(dec);
        return plyParseMem(allocator, dec, "<mem>");
    }
    return plyParseMem(allocator, data, "<mem>");
}

pub fn readFile(allocator: std.mem.Allocator, path: []const u8) !ctypes.TriQuadMesh {
    var mapped = try fs.MappedFile.open(allocator, path);
    if (mapped.data.len >= 18 and mapped.data[0] == 0x1F and mapped.data[1] == 0x8B) {
        const dec = deflate.gzipDecompress(allocator, mapped.data) catch |err| {
            mapped.close();
            return err;
        };
        mapped.close();
        defer allocator.free(dec);
        return plyParseMem(allocator, dec, path);
    }
    defer mapped.close();
    return plyParseMem(allocator, mapped.data, path);
}

// ============================================================================
// Binary Little-Endian PLY Writer
// ============================================================================

inline fn appendF32Le(list: *std.ArrayList(u8), allocator: std.mem.Allocator, v: Float) !void {
    var b: [4]u8 = undefined;
    const f: f32 = @floatCast(v);
    std.mem.writeInt(u32, &b, @bitCast(f), .little);
    try list.appendSlice(allocator, &b);
}

inline fn appendI32Le(list: *std.ArrayList(u8), allocator: std.mem.Allocator, v: i32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(i32, &b, v, .little);
    try list.appendSlice(allocator, &b);
}

pub fn writeMem(allocator: std.mem.Allocator, mesh: *const ctypes.TriQuadMesh) ![]u8 {
    if (mesh.n_verts < 0 or mesh.n_tris < 0 or mesh.n_quads < 0) return error.InvalidMesh;
    const nv: usize = @intCast(mesh.n_verts);
    const nt: usize = @intCast(mesh.n_tris);
    const nq: usize = @intCast(mesh.n_quads);
    if (nv > 0 and mesh.p.len < nv * 3) return error.InvalidMesh;
    if (nt > 0 and mesh.tri_indices.len < nt * 3) return error.InvalidMesh;
    if (nq > 0 and mesh.quad_indices.len < nq * 4) return error.InvalidMesh;

    const has_n = mesh.n != null;
    const has_uv = mesh.uv != null;
    const has_fi = (mesh.tri_face_indices != null or mesh.quad_face_indices != null) and
        (nt == 0 or mesh.tri_face_indices != null) and
        (nq == 0 or mesh.quad_face_indices != null);

    const n_faces: i64 = @as(i64, mesh.n_tris) + @as(i64, mesh.n_quads);

    var hdr_buf: [512]u8 = undefined;
    var hlen: usize = 0;
    {
        const s = try std.fmt.bufPrint(
            hdr_buf[hlen..],
            "ply\nformat binary_little_endian 1.0\n" ++
                "element vertex {d}\n" ++
                "property float x\nproperty float y\nproperty float z\n",
            .{mesh.n_verts},
        );
        hlen += s.len;
    }
    if (has_n) {
        const s = try std.fmt.bufPrint(hdr_buf[hlen..], "property float nx\nproperty float ny\nproperty float nz\n", .{});
        hlen += s.len;
    }
    if (has_uv) {
        const s = try std.fmt.bufPrint(hdr_buf[hlen..], "property float u\nproperty float v\n", .{});
        hlen += s.len;
    }
    {
        const s = try std.fmt.bufPrint(
            hdr_buf[hlen..],
            "element face {d}\nproperty list uchar int vertex_indices\n",
            .{n_faces},
        );
        hlen += s.len;
    }
    if (has_fi) {
        const s = try std.fmt.bufPrint(hdr_buf[hlen..], "property int face_indices\n", .{});
        hlen += s.len;
    }
    {
        const s = try std.fmt.bufPrint(hdr_buf[hlen..], "end_header\n", .{});
        hlen += s.len;
    }

    const v_stride: usize = 12 + (if (has_n) @as(usize, 12) else 0) + (if (has_uv) @as(usize, 8) else 0);
    const fi_sz: usize = if (has_fi) 4 else 0;
    const total_sz = hlen + nv * v_stride + nt * (13 + fi_sz) + nq * (17 + fi_sz);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, total_sz);
    try out.appendSlice(allocator, hdr_buf[0..hlen]);

    for (0..nv) |idx| {
        try appendF32Le(&out, allocator, mesh.p[idx * 3 + 0]);
        try appendF32Le(&out, allocator, mesh.p[idx * 3 + 1]);
        try appendF32Le(&out, allocator, mesh.p[idx * 3 + 2]);
        if (mesh.n) |narr| {
            try appendF32Le(&out, allocator, narr[idx * 3 + 0]);
            try appendF32Le(&out, allocator, narr[idx * 3 + 1]);
            try appendF32Le(&out, allocator, narr[idx * 3 + 2]);
        }
        if (mesh.uv) |uvarr| {
            try appendF32Le(&out, allocator, uvarr[idx * 2 + 0]);
            try appendF32Le(&out, allocator, uvarr[idx * 2 + 1]);
        }
    }

    for (0..nt) |idx| {
        try out.append(allocator, 3);
        try appendI32Le(&out, allocator, mesh.tri_indices[idx * 3 + 0]);
        try appendI32Le(&out, allocator, mesh.tri_indices[idx * 3 + 1]);
        try appendI32Le(&out, allocator, mesh.tri_indices[idx * 3 + 2]);
        if (has_fi) try appendI32Le(&out, allocator, mesh.tri_face_indices.?[idx]);
    }

    for (0..nq) |idx| {
        // Un-swap BLP order [0, 1, 3, 2] back to cyclic PLY quad order [0, 1, 2, 3]
        const q = mesh.quad_indices[idx * 4 ..][0..4];
        try out.append(allocator, 4);
        try appendI32Le(&out, allocator, q[0]);
        try appendI32Le(&out, allocator, q[1]);
        try appendI32Le(&out, allocator, q[3]);
        try appendI32Le(&out, allocator, q[2]);
        if (has_fi) try appendI32Le(&out, allocator, mesh.quad_face_indices.?[idx]);
    }

    return out.toOwnedSlice(allocator);
}

pub fn writeFile(allocator: std.mem.Allocator, path: []const u8, mesh: *const ctypes.TriQuadMesh) !void {
    const encoded = try writeMem(allocator, mesh);
    defer allocator.free(encoded);
    try fs.writeFile(path, encoded);
}

// ============================================================================
// ConvertToOnlyTriangles (#556 face_indices duplication)
// ============================================================================

pub fn convertToOnlyTriangles(allocator: std.mem.Allocator, mesh: *ctypes.TriQuadMesh) !void {
    if (mesh.n_quads <= 0 or mesh.quad_indices.len == 0) return;

    const nq: usize = @intCast(mesh.n_quads);
    const old_nt: usize = @intCast(mesh.n_tris);
    const new_nt = old_nt + 2 * nq;

    const new_ti = try allocator.alloc(i32, new_nt * 3);
    errdefer allocator.free(new_ti);
    if (old_nt > 0) {
        @memcpy(new_ti[0 .. old_nt * 3], mesh.tri_indices[0 .. old_nt * 3]);
    }

    for (0..nq) |idx| {
        const q0 = mesh.quad_indices[4 * idx + 0];
        const q1 = mesh.quad_indices[4 * idx + 1];
        const q2 = mesh.quad_indices[4 * idx + 2];
        const q3 = mesh.quad_indices[4 * idx + 3];
        // BLP order (0, 1, 3_orig, 2_orig) -> tris (0, 1, 2_orig) and (0, 2_orig, 3_orig)
        const base = (old_nt + 2 * idx) * 3;
        new_ti[base + 0] = q0;
        new_ti[base + 1] = q1;
        new_ti[base + 2] = q3;
        new_ti[base + 3] = q0;
        new_ti[base + 4] = q3;
        new_ti[base + 5] = q2;
    }

    var new_tfi: ?[]i32 = null;
    if (mesh.quad_face_indices) |qfi| {
        if (old_nt == 0 or mesh.tri_face_indices != null) {
            const arr = try allocator.alloc(i32, new_nt);
            if (old_nt > 0) {
                @memcpy(arr[0..old_nt], mesh.tri_face_indices.?[0..old_nt]);
            }
            for (0..nq) |idx| {
                const fi = qfi[idx];
                arr[old_nt + 2 * idx + 0] = fi;
                arr[old_nt + 2 * idx + 1] = fi;
            }
            new_tfi = arr;
        }
    }

    if (mesh.tri_indices.len > 0) allocator.free(mesh.tri_indices);
    mesh.tri_indices = new_ti;

    if (new_tfi) |arr| {
        if (mesh.tri_face_indices) |old| {
            if (old.len > 0) allocator.free(old);
        }
        mesh.tri_face_indices = arr;
    }

    if (mesh.quad_indices.len > 0) allocator.free(mesh.quad_indices);
    if (mesh.quad_face_indices) |qfi| {
        if (qfi.len > 0) allocator.free(qfi);
    }
    mesh.quad_indices = &.{};
    mesh.quad_face_indices = null;
    mesh.n_quads = 0;
    mesh.n_tris = @intCast(new_nt);
}

// ============================================================================
// ComputeNormals (matching pbrt-v4 unit face normal accumulation)
// ============================================================================

inline fn diffOfProductsF(a: Float, b: Float, c: Float, d: Float) Float {
    const cd = c * d;
    const dop = math.cfFma(a, b, -cd);
    const err = math.cfFma(-c, d, cd);
    return dop + err;
}

// Divide by length directly, including for split-edge normals. Multiplying
// by a rounded reciprocal can change subsequent displacement and shading.
inline fn accumTriNormalSerial(p: []const Float, n: []Float, nv: i32, v0: i32, v1: i32, v2: i32) void {
    const nvu: u32 = @intCast(nv);
    if (@as(u32, @bitCast(v0)) >= nvu or @as(u32, @bitCast(v1)) >= nvu or @as(u32, @bitCast(v2)) >= nvu) return;
    const idx0: usize = @intCast(v0);
    const idx1: usize = @intCast(v1);
    const idx2: usize = @intCast(v2);
    const p0 = p[idx0 * 3 ..][0..3];
    const p1 = p[idx1 * 3 ..][0..3];
    const p2 = p[idx2 * 3 ..][0..3];
    const ax = p1[0] - p0[0];
    const ay = p1[1] - p0[1];
    const az = p1[2] - p0[2];
    const bx = p2[0] - p1[0];
    const by = p2[1] - p1[1];
    const bz = p2[2] - p1[2];
    const cx = diffOfProductsF(ay, bz, az, by);
    const cy = diffOfProductsF(az, bx, ax, bz);
    const cz = diffOfProductsF(ax, by, ay, bx);
    const l2 = cx * cx + cy * cy + cz * cz;
    if (l2 > 0.0) {
        const len = math.cfSqrt(l2);
        const nx = cx / len;
        const ny = cy / len;
        const nz = cz / len;
        n[idx0 * 3 + 0] += nx;
        n[idx0 * 3 + 1] += ny;
        n[idx0 * 3 + 2] += nz;
        n[idx1 * 3 + 0] += nx;
        n[idx1 * 3 + 1] += ny;
        n[idx1 * 3 + 2] += nz;
        n[idx2 * 3 + 0] += nx;
        n[idx2 * 3 + 1] += ny;
        n[idx2 * 3 + 2] += nz;
    }
}

fn normalizeVertexNormalsWorker(norms: []Float, start: usize, end: usize) void {
    for (start..end) |idx| {
        const vn = norms[idx * 3 ..][0..3];
        const l2 = vn[0] * vn[0] + vn[1] * vn[1] + vn[2] * vn[2];
        if (l2 > 0.0) {
            const len = math.cfSqrt(l2);
            vn[0] /= len;
            vn[1] /= len;
            vn[2] /= len;
        }
    }
}

pub fn computeNormals(allocator: std.mem.Allocator, mesh: *ctypes.TriQuadMesh) !void {
    if (mesh.n_verts <= 0 or mesh.p.len == 0) return;

    const nv: usize = @intCast(mesh.n_verts);
    const norms = try allocator.alloc(Float, nv * 3);
    @memset(norms, 0.0);

    // Deterministic face-order accumulation, followed by parallel per-vertex normalization.
    if (mesh.n_tris > 0 and mesh.tri_indices.len > 0) {
        const nt: usize = @intCast(mesh.n_tris);
        for (0..nt) |idx| {
            accumTriNormalSerial(
                mesh.p,
                norms,
                mesh.n_verts,
                mesh.tri_indices[3 * idx + 0],
                mesh.tri_indices[3 * idx + 1],
                mesh.tri_indices[3 * idx + 2],
            );
        }
    }
    if (mesh.n_quads > 0 and mesh.quad_indices.len > 0) {
        const nq: usize = @intCast(mesh.n_quads);
        for (0..nq) |idx| {
            const q0 = mesh.quad_indices[4 * idx + 0];
            const q1 = mesh.quad_indices[4 * idx + 1];
            const q2 = mesh.quad_indices[4 * idx + 2];
            const q3 = mesh.quad_indices[4 * idx + 3];
            accumTriNormalSerial(mesh.p, norms, mesh.n_verts, q0, q1, q3);
            accumTriNormalSerial(mesh.p, norms, mesh.n_verts, q0, q3, q2);
        }
    }

    thread.parallelFor(nv, 4096, norms, normalizeVertexNormalsWorker);

    if (mesh.n) |old| {
        if (old.len > 0) allocator.free(old);
    }
    mesh.n = norms;
}

// ============================================================================
// EdgeSplitMap (Lock-Free Open-Addressed Hash Map for Serial DFS & Parallel BFS)
// ============================================================================

const EDGE_KEY_EMPTY: u64 = std.math.maxInt(u64);

const EdgeSlot = struct {
    key: std.atomic.Value(u64) = .init(EDGE_KEY_EMPTY),
    val: i32 = 0,
};

inline fn mixBits64(v_in: u64) u64 {
    var v = v_in;
    v ^= v >> 31;
    v *%= 0x7fb5d329728ea185;
    v ^= v >> 27;
    v *%= 0x81dadef4bc2dd44d;
    v ^= v >> 33;
    return v;
}

inline fn makeEdgeKey(v0_in: i32, v1_in: i32) u64 {
    const a: u32 = @bitCast(if (v0_in <= v1_in) v0_in else v1_in);
    const b: u32 = @bitCast(if (v0_in <= v1_in) v1_in else v0_in);
    return (@as(u64, a) << 32) | @as(u64, b);
}

fn emapInitSlotsWorker(slots: []EdgeSlot, start: usize, end: usize) void {
    for (start..end) |idx| {
        slots[idx].key.store(EDGE_KEY_EMPTY, .monotonic);
        slots[idx].val = 0;
    }
}

const EmapRehashCtx = struct {
    os: []const EdgeSlot,
    ns: []EdgeSlot,
    new_mask: usize,
};

fn emapRehashWorker(c: *const EmapRehashCtx, start: usize, end: usize) void {
    for (start..end) |idx| {
        const k = c.os[idx].key.load(.monotonic);
        if (k == EDGE_KEY_EMPTY) continue;
        const v = c.os[idx].val;
        var slot: usize = @as(usize, @truncate(mixBits64(k))) & c.new_mask;
        while (true) {
            const cur = c.ns[slot].key.load(.monotonic);
            if (cur == EDGE_KEY_EMPTY and c.ns[slot].key.cmpxchgWeak(EDGE_KEY_EMPTY, k, .monotonic, .monotonic) == null) {
                c.ns[slot].val = v;
                break;
            }
            slot = (slot + 1) & c.new_mask;
        }
    }
}

const EdgeFindResult = struct {
    val: i32,
    inserted: bool,
};

const EdgeClaimResult = struct {
    slot: usize,
    claimed: bool,
};

const EdgeSplitMap = struct {
    slots: []EdgeSlot = &.{},
    mask: usize = 0,
    count: usize = 0,

    fn init(allocator: std.mem.Allocator, initial_cap: usize) !EdgeSplitMap {
        var c: usize = 64;
        while (c < initial_cap) c <<= 1;
        const s = try allocator.alloc(EdgeSlot, c);
        if (c >= 65536 and thread.getNumThreads() > 1) {
            thread.parallelFor(c, 16384, s, emapInitSlotsWorker);
        } else {
            emapInitSlotsWorker(s, 0, c);
        }
        return .{ .slots = s, .mask = c - 1, .count = 0 };
    }

    fn deinit(self: *EdgeSplitMap, allocator: std.mem.Allocator) void {
        if (self.slots.len > 0) allocator.free(self.slots);
        self.* = .{};
    }

    fn growTo(self: *EdgeSplitMap, allocator: std.mem.Allocator, new_cap: usize) !void {
        const ns = try allocator.alloc(EdgeSlot, new_cap);
        const new_mask = new_cap - 1;
        if (new_cap >= 65536 and thread.getNumThreads() > 1) {
            thread.parallelFor(new_cap, 16384, ns, emapInitSlotsWorker);
            const rctx = EmapRehashCtx{ .os = self.slots, .ns = ns, .new_mask = new_mask };
            thread.parallelFor(self.slots.len, 16384, &rctx, emapRehashWorker);
        } else {
            emapInitSlotsWorker(ns, 0, new_cap);
            for (self.slots) |*sl| {
                const k = sl.key.load(.monotonic);
                if (k != EDGE_KEY_EMPTY) {
                    var idx: usize = @as(usize, @truncate(mixBits64(k))) & new_mask;
                    while (ns[idx].key.load(.monotonic) != EDGE_KEY_EMPTY) {
                        idx = (idx + 1) & new_mask;
                    }
                    ns[idx].key.store(k, .monotonic);
                    ns[idx].val = sl.val;
                }
            }
        }
        allocator.free(self.slots);
        self.slots = ns;
        self.mask = new_mask;
    }

    fn ensureCapacity(self: *EdgeSplitMap, allocator: std.mem.Allocator, extra: usize) !void {
        var nc = self.slots.len;
        while ((self.count + extra + 1) * 10 >= nc * 7) nc <<= 1;
        if (nc > self.slots.len) try self.growTo(allocator, nc);
    }

    fn findOrInsert(self: *EdgeSplitMap, allocator: std.mem.Allocator, v0: i32, v1: i32, new_val: i32) !EdgeFindResult {
        if ((self.count + 1) * 10 >= self.slots.len * 7) {
            try self.growTo(allocator, self.slots.len * 2);
        }
        const key = makeEdgeKey(v0, v1);
        var idx: usize = @as(usize, @truncate(mixBits64(key))) & self.mask;
        while (true) {
            const k = self.slots[idx].key.load(.monotonic);
            if (k == key) {
                return .{ .val = self.slots[idx].val, .inserted = false };
            }
            if (k == EDGE_KEY_EMPTY) {
                self.slots[idx].key.store(key, .monotonic);
                self.slots[idx].val = new_val;
                self.count += 1;
                return .{ .val = new_val, .inserted = true };
            }
            idx = (idx + 1) & self.mask;
        }
    }

    inline fn claimEdge(self: *EdgeSplitMap, v0: i32, v1: i32) EdgeClaimResult {
        const key = makeEdgeKey(v0, v1);
        var idx: usize = @as(usize, @truncate(mixBits64(key))) & self.mask;
        while (true) {
            const cur = self.slots[idx].key.load(.monotonic);
            if (cur == key) return .{ .slot = idx, .claimed = false };
            if (cur == EDGE_KEY_EMPTY) {
                if (self.slots[idx].key.cmpxchgStrong(EDGE_KEY_EMPTY, key, .monotonic, .monotonic)) |actual| {
                    if (actual == key) return .{ .slot = idx, .claimed = false };
                } else {
                    return .{ .slot = idx, .claimed = true };
                }
            }
            idx = (idx + 1) & self.mask;
        }
    }
};

// ============================================================================
// Displace (Serial DFS + v4o-Style Level-Synchronous Parallel BFS Refinement)
// ============================================================================

fn defaultDistFn(p0: *const [3]Float, p1: *const [3]Float, ctx: ?*anyopaque) Float {
    _ = ctx;
    const dx = p1[0] - p0[0];
    const dy = p1[1] - p0[1];
    const dz = p1[2] - p0[2];
    const m = @max(math.cfFabs(dx), @max(math.cfFabs(dy), math.cfFabs(dz)));
    if (m == 0.0 or !math.cfIsfinite(m)) return m;
    if (comptime stypes.float_as_double) {
        if (m >= 1e-150 and m <= 1e150) return math.cfSqrt(dx * dx + dy * dy + dz * dz);
    } else {
        if (m >= 1e-18 and m <= 1e18) return math.cfSqrt(dx * dx + dy * dy + dz * dz);
    }
    const sx = dx / m;
    const sy = dy / m;
    const sz = dz / m;
    return m * math.cfSqrt(sx * sx + sy * sy + sz * sz);
}

const DispBuildMesh = struct {
    allocator: std.mem.Allocator,
    p: std.ArrayList(Float) = .empty,
    n: std.ArrayList(Float) = .empty,
    uv: std.ArrayList(Float) = .empty,
    v_len: usize = 0,
    tris: std.ArrayList(i32) = .empty,
    tfi: std.ArrayList(i32) = .empty,
    has_fi: bool = false,

    fn deinit(self: *DispBuildMesh) void {
        self.p.deinit(self.allocator);
        self.n.deinit(self.allocator);
        self.uv.deinit(self.allocator);
        self.tris.deinit(self.allocator);
        self.tfi.deinit(self.allocator);
    }

    fn reserveVerts(self: *DispBuildMesh, count: usize) !void {
        try self.p.ensureTotalCapacity(self.allocator, count * 3);
        try self.n.ensureTotalCapacity(self.allocator, count * 3);
        try self.uv.ensureTotalCapacity(self.allocator, count * 2);
    }

    fn addMidpoint(self: *DispBuildMesh, e0: i32, e1: i32) !i32 {
        const idx0: usize = @intCast(e0);
        const idx1: usize = @intCast(e1);
        const p0 = self.p.items[idx0 * 3 ..][0..3];
        const p1 = self.p.items[idx1 * 3 ..][0..3];
        const mp = [3]Float{
            0.5 * (p0[0] + p1[0]),
            0.5 * (p0[1] + p1[1]),
            0.5 * (p0[2] + p1[2]),
        };

        const n0 = self.n.items[idx0 * 3 ..][0..3];
        const n1 = self.n.items[idx1 * 3 ..][0..3];
        var nx = n0[0] + n1[0];
        var ny = n0[1] + n1[1];
        var nz = n0[2] + n1[2];
        const l2 = nx * nx + ny * ny + nz * nz;
        if (l2 > 0.0) {
            const len = math.cfSqrt(l2);
            nx /= len;
            ny /= len;
            nz /= len;
        }
        const mn = [3]Float{ nx, ny, nz };

        const uv0 = self.uv.items[idx0 * 2 ..][0..2];
        const uv1 = self.uv.items[idx1 * 2 ..][0..2];
        const muv = [2]Float{
            0.5 * (uv0[0] + uv1[0]),
            0.5 * (uv0[1] + uv1[1]),
        };

        try self.p.appendSlice(self.allocator, &mp);
        try self.n.appendSlice(self.allocator, &mn);
        try self.uv.appendSlice(self.allocator, &muv);
        const vmid: i32 = @intCast(self.v_len);
        self.v_len += 1;
        return vmid;
    }
};

// A transformed midpoint may round to an endpoint even when the object
// coordinates differ. Test it before allocating or caching a vertex.
fn dispShortens(pe0: *const [3]Float, pe1: *const [3]Float, dmax: Float, dist_fn: ctypes.DisplaceDistFn, ctx: ?*anyopaque) bool {
    const mid = [3]Float{
        0.5 * (pe0[0] + pe1[0]),
        0.5 * (pe0[1] + pe1[1]),
        0.5 * (pe0[2] + pe1[2]),
    };
    return dist_fn(pe0, &mid, ctx) < dmax and dist_fn(&mid, pe1, ctx) < dmax;
}

const max_displacement_depth = 32;

fn dispRefineDfs(
    bm: *DispBuildMesh,
    emap: *EdgeSplitMap,
    dist_fn: ctypes.DisplaceDistFn,
    ctx: ?*anyopaque,
    max_dist: Float,
    v0_in: i32,
    v1_in: i32,
    v2_in: i32,
    depth_in: i32,
) !void {
    var v0 = v0_in;
    var v1 = v1_in;
    var v2 = v2_in;
    var depth = depth_in;
    while (true) {
        const d01 = dist_fn(bm.p.items[@as(usize, @intCast(v0)) * 3 ..][0..3], bm.p.items[@as(usize, @intCast(v1)) * 3 ..][0..3], ctx);
        const d12 = dist_fn(bm.p.items[@as(usize, @intCast(v1)) * 3 ..][0..3], bm.p.items[@as(usize, @intCast(v2)) * 3 ..][0..3], ctx);
        const d20 = dist_fn(bm.p.items[@as(usize, @intCast(v2)) * 3 ..][0..3], bm.p.items[@as(usize, @intCast(v0)) * 3 ..][0..3], ctx);

        if (depth >= max_displacement_depth or max_dist <= 0.0 or !math.cfIsfinite(max_dist) or
            !math.cfIsfinite(d01) or !math.cfIsfinite(d12) or !math.cfIsfinite(d20) or
            (d01 < max_dist and d12 < max_dist and d20 < max_dist))
        {
            try bm.tris.appendSlice(bm.allocator, &[_]i32{ v0, v1, v2 });
            return;
        }

        var e0: i32 = undefined;
        var e1: i32 = undefined;
        var e2: i32 = undefined;
        var dmax: Float = undefined;
        if (d01 > d12) {
            if (d01 > d20) {
                e0 = v0;
                e1 = v1;
                e2 = v2;
                dmax = d01;
            } else {
                e0 = v2;
                e1 = v0;
                e2 = v1;
                dmax = d20;
            }
        } else {
            if (d12 > d20) {
                e0 = v1;
                e1 = v2;
                e2 = v0;
                dmax = d12;
            } else {
                e0 = v2;
                e1 = v0;
                e2 = v1;
                dmax = d20;
            }
        }

        const pe0 = bm.p.items[@as(usize, @intCast(e0)) * 3 ..][0..3];
        const pe1 = bm.p.items[@as(usize, @intCast(e1)) * 3 ..][0..3];
        if (!dispShortens(pe0, pe1, dmax, dist_fn, ctx)) {
            try bm.tris.appendSlice(bm.allocator, &[_]i32{ v0, v1, v2 });
            return;
        }

        const res = try emap.findOrInsert(bm.allocator, e0, e1, @intCast(bm.v_len));
        const vmid = if (res.inserted) try bm.addMidpoint(e0, e1) else res.val;

        try dispRefineDfs(bm, emap, dist_fn, ctx, max_dist, e0, vmid, e2, depth + 1);
        v0 = vmid;
        v1 = e1;
        v2 = e2;
        depth += 1;
    }
}

// Each level is in recursive order. Interleave leaves from different
// levels before the final sum of adjacent face normals.
const BfsOrder = struct {
    split: []bool = &.{},
    next_node: usize = 0,
    next_face: usize = 0,

    fn emit(levels: []BfsOrder, bm: *const DispBuildMesh, tris: []i32, faces: []i32, dst: usize) usize {
        const level = &levels[0];
        const node = level.next_node;
        level.next_node += 1;
        if (level.split[node]) {
            const next = emit(levels[1..], bm, tris, faces, dst);
            return emit(levels[1..], bm, tris, faces, next);
        }
        const src = level.next_face;
        level.next_face += 1;
        @memcpy(tris[3 * dst ..][0..3], bm.tris.items[3 * src ..][0..3]);
        if (bm.has_fi) faces[dst] = bm.tfi.items[src];
        return dst + 1;
    }

    fn orderLeaves(levels: []BfsOrder, bm: *DispBuildMesh, roots: usize) !void {
        const allocator = bm.allocator;
        const tris = try allocator.alloc(i32, bm.tris.items.len);
        errdefer allocator.free(tris);
        const faces = try allocator.alloc(i32, bm.tfi.items.len);
        var dst: usize = 0;
        for (0..roots) |_| dst = emit(levels, bm, tris, faces, dst);
        bm.tris.deinit(allocator);
        bm.tfi.deinit(allocator);
        bm.tris = .fromOwnedSlice(tris);
        bm.tfi = .fromOwnedSlice(faces);
    }
};

// Parallel BFS data structures (matching v4o/src/pbrt/util/mesh.h)
const BfsSplitTri = struct {
    e0: i32,
    e1: i32,
    e2: i32,
};

const BfsNewEdge = struct {
    e0: i32,
    e1: i32,
    slot_idx: usize,
};

const BfsLevelCtx = struct {
    allocator: std.mem.Allocator,
    chunk_start: []const usize,
    cur_tris: []const i32,
    cur_fi: ?[]const i32,
    pts: []const Float,
    split_flags: []bool,
    splits: []BfsSplitTri,
    chunk_done: []usize,
    chunk_split: []usize,
    dist_fn: ctypes.DisplaceDistFn,
    user_ctx: ?*anyopaque,
    max_dist: Float,
    force_stop: bool,
    // Emit finished
    out_tris: []i32 = &.{},
    out_fi: ?[]i32 = null,
    done_off: []const usize = &.{},
    // Claim edges
    emap: *EdgeSplitMap,
    split_slots: []usize = &.{},
    chunk_new_edges: []std.ArrayList(BfsNewEdge),
    oom: std.atomic.Value(u32) = .init(0),
    // Midpoints
    p_data: []Float = &.{},
    n_data: []Float = &.{},
    uv_data: []Float = &.{},
    base_vert: usize = 0,
    new_vert_off: []const usize = &.{},
    // Emit children
    next_tris: []i32 = &.{},
    next_fi: ?[]i32 = null,
    split_off: []const usize = &.{},
};

fn bfsClassifyWorker(c: *BfsLevelCtx, cs: usize, ce: usize) void {
    for (cs..ce) |ch| {
        const s = c.chunk_start[ch];
        const e = c.chunk_start[ch + 1];
        var nd: usize = 0;
        var ns: usize = 0;
        for (s..e) |idx| {
            const v0 = c.cur_tris[3 * idx + 0];
            const v1 = c.cur_tris[3 * idx + 1];
            const v2 = c.cur_tris[3 * idx + 2];
            c.split_flags[idx] = false;
            if (c.force_stop) {
                c.splits[idx] = .{ .e0 = -1, .e1 = 0, .e2 = 0 };
                nd += 1;
                continue;
            }
            const p0 = c.pts[@as(usize, @intCast(v0)) * 3 ..][0..3];
            const p1 = c.pts[@as(usize, @intCast(v1)) * 3 ..][0..3];
            const p2 = c.pts[@as(usize, @intCast(v2)) * 3 ..][0..3];
            const d01 = c.dist_fn(p0, p1, c.user_ctx);
            const d12 = c.dist_fn(p1, p2, c.user_ctx);
            const d20 = c.dist_fn(p2, p0, c.user_ctx);
            if (!math.cfIsfinite(d01) or !math.cfIsfinite(d12) or !math.cfIsfinite(d20) or
                (d01 < c.max_dist and d12 < c.max_dist and d20 < c.max_dist))
            {
                c.splits[idx] = .{ .e0 = -1, .e1 = 0, .e2 = 0 };
                nd += 1;
            } else {
                var e0: i32 = undefined;
                var e1: i32 = undefined;
                var e2: i32 = undefined;
                var dmax: Float = undefined;
                if (d01 > d12) {
                    if (d01 > d20) {
                        e0 = v0;
                        e1 = v1;
                        e2 = v2;
                        dmax = d01;
                    } else {
                        e0 = v2;
                        e1 = v0;
                        e2 = v1;
                        dmax = d20;
                    }
                } else {
                    if (d12 > d20) {
                        e0 = v1;
                        e1 = v2;
                        e2 = v0;
                        dmax = d12;
                    } else {
                        e0 = v2;
                        e1 = v0;
                        e2 = v1;
                        dmax = d20;
                    }
                }
                const pe0 = c.pts[@as(usize, @intCast(e0)) * 3 ..][0..3];
                const pe1 = c.pts[@as(usize, @intCast(e1)) * 3 ..][0..3];
                if (!dispShortens(pe0, pe1, dmax, c.dist_fn, c.user_ctx)) {
                    c.splits[idx] = .{ .e0 = -1, .e1 = 0, .e2 = 0 };
                    nd += 1;
                } else {
                    c.split_flags[idx] = true;
                    c.splits[idx] = .{ .e0 = e0, .e1 = e1, .e2 = e2 };
                    ns += 1;
                }
            }
        }
        c.chunk_done[ch] = nd;
        c.chunk_split[ch] = ns;
    }
}

fn bfsEmitDoneWorker(c: *BfsLevelCtx, cs: usize, ce: usize) void {
    for (cs..ce) |ch| {
        if (c.chunk_done[ch] == 0) continue;
        const s = c.chunk_start[ch];
        const e = c.chunk_start[ch + 1];
        var dpos = 3 * c.done_off[ch];
        var fpos = c.done_off[ch];
        for (s..e) |idx| {
            if (c.splits[idx].e0 < 0) {
                c.out_tris[dpos + 0] = c.cur_tris[3 * idx + 0];
                c.out_tris[dpos + 1] = c.cur_tris[3 * idx + 1];
                c.out_tris[dpos + 2] = c.cur_tris[3 * idx + 2];
                dpos += 3;
                if (c.out_fi) |ofi| {
                    ofi[fpos] = c.cur_fi.?[idx];
                    fpos += 1;
                }
            }
        }
    }
}

fn bfsClaimWorker(c: *BfsLevelCtx, cs: usize, ce: usize) void {
    for (cs..ce) |ch| {
        if (c.chunk_split[ch] == 0) continue;
        const s = c.chunk_start[ch];
        const e = c.chunk_start[ch + 1];
        const local = &c.chunk_new_edges[ch];
        for (s..e) |idx| {
            const st = c.splits[idx];
            if (st.e0 < 0) continue;
            const cr = c.emap.claimEdge(st.e0, st.e1);
            if (cr.claimed) {
                local.append(c.allocator, .{ .e0 = st.e0, .e1 = st.e1, .slot_idx = cr.slot }) catch {
                    c.oom.store(1, .monotonic);
                    return;
                };
            }
            c.split_slots[idx] = cr.slot;
        }
    }
}

fn bfsMidpointWorker(c: *BfsLevelCtx, cs: usize, ce: usize) void {
    const slots = c.emap.slots;
    for (cs..ce) |ch| {
        const local = c.chunk_new_edges[ch].items;
        const vbase = c.base_vert + c.new_vert_off[ch];
        for (local, 0..) |ne, k| {
            const vmid = vbase + k;
            slots[ne.slot_idx].val = @intCast(vmid);
            const idx0: usize = @intCast(ne.e0);
            const idx1: usize = @intCast(ne.e1);
            const p0 = c.p_data[idx0 * 3 ..][0..3];
            const p1 = c.p_data[idx1 * 3 ..][0..3];
            c.p_data[vmid * 3 + 0] = 0.5 * (p0[0] + p1[0]);
            c.p_data[vmid * 3 + 1] = 0.5 * (p0[1] + p1[1]);
            c.p_data[vmid * 3 + 2] = 0.5 * (p0[2] + p1[2]);

            const n0 = c.n_data[idx0 * 3 ..][0..3];
            const n1 = c.n_data[idx1 * 3 ..][0..3];
            var nx = n0[0] + n1[0];
            var ny = n0[1] + n1[1];
            var nz = n0[2] + n1[2];
            const l2 = nx * nx + ny * ny + nz * nz;
            if (l2 > 0.0) {
                const len = math.cfSqrt(l2);
                nx /= len;
                ny /= len;
                nz /= len;
            }
            c.n_data[vmid * 3 + 0] = nx;
            c.n_data[vmid * 3 + 1] = ny;
            c.n_data[vmid * 3 + 2] = nz;

            const uv0 = c.uv_data[idx0 * 2 ..][0..2];
            const uv1 = c.uv_data[idx1 * 2 ..][0..2];
            c.uv_data[vmid * 2 + 0] = 0.5 * (uv0[0] + uv1[0]);
            c.uv_data[vmid * 2 + 1] = 0.5 * (uv0[1] + uv1[1]);
        }
    }
}

fn bfsEmitChildrenWorker(c: *BfsLevelCtx, cs: usize, ce: usize) void {
    const slots = c.emap.slots;
    for (cs..ce) |ch| {
        if (c.chunk_split[ch] == 0) continue;
        const s = c.chunk_start[ch];
        const e = c.chunk_start[ch + 1];
        var dpos = 6 * c.split_off[ch];
        var fpos = 2 * c.split_off[ch];
        for (s..e) |idx| {
            const st = c.splits[idx];
            if (st.e0 < 0) continue;
            const vmid = slots[c.split_slots[idx]].val;
            c.next_tris[dpos + 0] = st.e0;
            c.next_tris[dpos + 1] = vmid;
            c.next_tris[dpos + 2] = st.e2;
            c.next_tris[dpos + 3] = vmid;
            c.next_tris[dpos + 4] = st.e1;
            c.next_tris[dpos + 5] = st.e2;
            dpos += 6;
            if (c.next_fi) |nfi| {
                const fi = c.cur_fi.?[idx];
                nfi[fpos + 0] = fi;
                nfi[fpos + 1] = fi;
                fpos += 2;
            }
        }
    }
}

pub fn displace(
    allocator: std.mem.Allocator,
    in: *const ctypes.TriQuadMesh,
    dist_fn_opt: ?ctypes.DisplaceDistFn,
    max_dist: Float,
    disp_fn: ?ctypes.DisplaceEvalFn,
    ctx: ?*anyopaque,
) !ctypes.TriQuadMesh {
    if (in.uv == null) {
        fs.writeStderr("Vertex uvs are currently required by Displace(). Sorry.\n");
        return error.MissingUVs;
    }
    if (in.n_verts <= 0 or in.p.len == 0) return error.InvalidMesh;
    const dist_fn = dist_fn_opt orelse defaultDistFn;

    // Deep-copy input mesh into temporary TriQuadMesh, triangulate, and ensure normals
    const nv_in: usize = @intCast(in.n_verts);
    var base = ctypes.TriQuadMesh{ .n_verts = in.n_verts };
    defer base.deinit(allocator);

    base.p = try allocator.dupe(Float, in.p[0 .. nv_in * 3]);
    base.uv = try allocator.dupe(Float, in.uv.?[0 .. nv_in * 2]);
    if (in.n) |narr| base.n = try allocator.dupe(Float, narr[0 .. nv_in * 3]);
    if (in.n_tris > 0 and in.tri_indices.len > 0) {
        const nt: usize = @intCast(in.n_tris);
        base.n_tris = in.n_tris;
        base.tri_indices = try allocator.dupe(i32, in.tri_indices[0 .. nt * 3]);
    }
    if (in.n_quads > 0 and in.quad_indices.len > 0) {
        const nq: usize = @intCast(in.n_quads);
        base.n_quads = in.n_quads;
        base.quad_indices = try allocator.dupe(i32, in.quad_indices[0 .. nq * 4]);
    }
    if (in.n_tris > 0) {
        if (in.tri_face_indices) |tfi| {
            base.tri_face_indices = try allocator.dupe(i32, tfi[0..@intCast(in.n_tris)]);
        }
    }
    if (in.n_quads > 0) {
        if (in.quad_face_indices) |qfi| {
            base.quad_face_indices = try allocator.dupe(i32, qfi[0..@intCast(in.n_quads)]);
        }
    }

    try convertToOnlyTriangles(allocator, &base);
    if (base.n == null) try computeNormals(allocator, &base);

    const n_old_tris: usize = @intCast(base.n_tris);
    var old_tris = base.tri_indices;
    var old_fi = base.tri_face_indices;
    const has_fi = (old_fi != null and n_old_tris > 0);
    base.tri_indices = &.{};
    base.tri_face_indices = null;
    base.n_tris = 0;
    defer if (old_tris.len > 0) allocator.free(old_tris);
    defer if (old_fi) |arr| if (arr.len > 0) allocator.free(arr);

    // Estimate final triangle & edge counts to pre-size buffers (matching v4o)
    var est_tris: f64 = 0.0;
    if (max_dist > 0.0 and math.cfIsfinite(max_dist)) {
        const inv_lim: f64 = 1.0 / @as(f64, @floatCast(max_dist));
        for (0..n_old_tris) |idx| {
            const p0 = base.p[@as(usize, @intCast(old_tris[3 * idx + 0])) * 3 ..][0..3];
            const p1 = base.p[@as(usize, @intCast(old_tris[3 * idx + 1])) * 3 ..][0..3];
            const p2 = base.p[@as(usize, @intCast(old_tris[3 * idx + 2])) * 3 ..][0..3];
            const d01 = dist_fn(p0, p1, ctx);
            const d12 = dist_fn(p1, p2, ctx);
            const d20 = dist_fn(p2, p0, ctx);
            const dmax = @max(d01, @max(d12, d20));
            if (math.cfIsfinite(dmax) and dmax >= max_dist) {
                const ratio = @as(f64, @floatCast(dmax)) * inv_lim;
                est_tris += ratio * ratio;
            } else {
                est_tris += 1.0;
            }
        }
    } else {
        est_tris = @floatFromInt(n_old_tris);
    }

    const est_edges: usize = @max(@as(usize, 1024), @as(usize, @intFromFloat(@min(est_tris * 0.65, @as(f64, @floatFromInt(@as(usize, 40) << 20))))));
    const reserve_tris: usize = @intFromFloat(@min(@as(f64, @floatFromInt(@as(usize, 60) << 20)), @max(@as(f64, @floatFromInt(n_old_tris)), est_tris * 0.85)));
    const reserve_verts: usize = nv_in + @as(usize, @intFromFloat(@min(@as(f64, @floatFromInt(@as(usize, 30) << 20)), est_tris * 0.55)));

    var bm = DispBuildMesh{
        .allocator = allocator,
        .v_len = nv_in,
        .has_fi = has_fi,
    };
    defer bm.deinit();

    // Transfer initial p/n/uv into bm ArrayLists
    try bm.reserveVerts(reserve_verts);
    try bm.p.appendSlice(allocator, base.p);
    try bm.n.appendSlice(allocator, base.n.?);
    try bm.uv.appendSlice(allocator, base.uv.?);

    var emap = try EdgeSplitMap.init(allocator, est_edges);
    defer emap.deinit(allocator);

    try bm.tris.ensureTotalCapacity(allocator, reserve_tris * 3);
    if (has_fi) try bm.tfi.ensureTotalCapacity(allocator, reserve_tris);

    var levels: [max_displacement_depth + 1]BfsOrder = @splat(.{});
    defer for (&levels) |*level| allocator.free(level.split);
    var mixed_depths = false;
    if (est_tris < 8192.0 or max_dist <= 0.0 or !math.cfIsfinite(max_dist) or thread.getNumThreads() <= 1) {
        for (0..n_old_tris) |idx| {
            try dispRefineDfs(
                &bm,
                &emap,
                dist_fn,
                ctx,
                max_dist,
                old_tris[3 * idx + 0],
                old_tris[3 * idx + 1],
                old_tris[3 * idx + 2],
                0,
            );
            if (has_fi) {
                const target = bm.tris.items.len / 3;
                try bm.tfi.ensureTotalCapacity(allocator, target);
                const fi = old_fi.?[idx];
                while (bm.tfi.items.len < target) {
                    bm.tfi.appendAssumeCapacity(fi);
                }
            }
        }
    } else {
        // Level-synchronous parallel BFS refinement (matching v4o/src/pbrt/util/mesh.h)
        var cur_tris: std.ArrayList(i32) = .empty;
        defer cur_tris.deinit(allocator);
        var cur_fi: std.ArrayList(i32) = .empty;
        defer cur_fi.deinit(allocator);
        try cur_tris.appendSlice(allocator, old_tris);
        if (has_fi) try cur_fi.appendSlice(allocator, old_fi.?);
        if (old_tris.len > 0) {
            allocator.free(old_tris);
            old_tris = &.{};
        }
        if (old_fi) |arr| {
            if (arr.len > 0) allocator.free(arr);
            old_fi = null;
        }

        var next_tris: std.ArrayList(i32) = .empty;
        defer next_tris.deinit(allocator);
        var next_fi: std.ArrayList(i32) = .empty;
        defer next_fi.deinit(allocator);

        var splits: []BfsSplitTri = &.{};
        defer if (splits.len > 0) allocator.free(splits);
        var split_slots: []usize = &.{};
        defer if (split_slots.len > 0) allocator.free(split_slots);

        var level: usize = 0;
        while (cur_tris.items.len > 0) {
            const n_cur = cur_tris.items.len / 3;
            const order = &levels[level];
            order.split = try allocator.alloc(bool, n_cur);
            order.next_face = bm.tris.items.len / 3;
            mixed_depths = order.next_face != 0;
            const force_stop = level >= max_displacement_depth;

            if (n_cur < 4096) {
                // Advance small ramp-up levels serially so tiny meshes quickly reach parallel width
                next_tris.clearRetainingCapacity();
                next_fi.clearRetainingCapacity();
                const ct = cur_tris.items;
                for (0..n_cur) |idx| {
                    const v0 = ct[3 * idx + 0];
                    const v1 = ct[3 * idx + 1];
                    const v2 = ct[3 * idx + 2];
                    var d01: Float = 0.0;
                    var d12: Float = 0.0;
                    var d20: Float = 0.0;
                    order.split[idx] = false;
                    var done_tri = force_stop;
                    if (!done_tri) {
                        d01 = dist_fn(bm.p.items[@as(usize, @intCast(v0)) * 3 ..][0..3], bm.p.items[@as(usize, @intCast(v1)) * 3 ..][0..3], ctx);
                        d12 = dist_fn(bm.p.items[@as(usize, @intCast(v1)) * 3 ..][0..3], bm.p.items[@as(usize, @intCast(v2)) * 3 ..][0..3], ctx);
                        d20 = dist_fn(bm.p.items[@as(usize, @intCast(v2)) * 3 ..][0..3], bm.p.items[@as(usize, @intCast(v0)) * 3 ..][0..3], ctx);
                        done_tri = (!math.cfIsfinite(d01) or !math.cfIsfinite(d12) or !math.cfIsfinite(d20) or
                            (d01 < max_dist and d12 < max_dist and d20 < max_dist));
                    }
                    if (done_tri) {
                        try bm.tris.appendSlice(allocator, &[_]i32{ v0, v1, v2 });
                        if (has_fi) try bm.tfi.append(allocator, cur_fi.items[idx]);
                        continue;
                    }
                    var e0: i32 = undefined;
                    var e1: i32 = undefined;
                    var e2: i32 = undefined;
                    var dmax: Float = undefined;
                    if (d01 > d12) {
                        if (d01 > d20) {
                            e0 = v0;
                            e1 = v1;
                            e2 = v2;
                            dmax = d01;
                        } else {
                            e0 = v2;
                            e1 = v0;
                            e2 = v1;
                            dmax = d20;
                        }
                    } else {
                        if (d12 > d20) {
                            e0 = v1;
                            e1 = v2;
                            e2 = v0;
                            dmax = d12;
                        } else {
                            e0 = v2;
                            e1 = v0;
                            e2 = v1;
                            dmax = d20;
                        }
                    }
                    const pe0 = bm.p.items[@as(usize, @intCast(e0)) * 3 ..][0..3];
                    const pe1 = bm.p.items[@as(usize, @intCast(e1)) * 3 ..][0..3];
                    if (!dispShortens(pe0, pe1, dmax, dist_fn, ctx)) {
                        try bm.tris.appendSlice(allocator, &[_]i32{ v0, v1, v2 });
                        if (has_fi) try bm.tfi.append(allocator, cur_fi.items[idx]);
                        continue;
                    }
                    order.split[idx] = true;
                    const res = try emap.findOrInsert(allocator, e0, e1, @intCast(bm.v_len));
                    const vmid = if (res.inserted) try bm.addMidpoint(e0, e1) else res.val;
                    try next_tris.appendSlice(allocator, &[_]i32{ e0, vmid, e2, vmid, e1, e2 });
                    if (has_fi) {
                        const fi = cur_fi.items[idx];
                        try next_fi.appendSlice(allocator, &[_]i32{ fi, fi });
                    }
                }
                std.mem.swap(std.ArrayList(i32), &cur_tris, &next_tris);
                if (has_fi) std.mem.swap(std.ArrayList(i32), &cur_fi, &next_fi);
                level += 1;
                continue;
            }

            // Parallel BFS level step
            const n_chunks: usize = @min(@as(usize, 256), @max(thread.getNumThreads() * 4, n_cur / 4096));
            var chunk_start: [257]usize = undefined;
            var chunk_done: [256]usize = @splat(0);
            var chunk_split: [256]usize = @splat(0);
            var done_off: [256]usize = @splat(0);
            var split_off: [256]usize = @splat(0);
            var new_vert_off: [256]usize = @splat(0);
            var chunk_new_edges: [256]std.ArrayList(BfsNewEdge) = @splat(.empty);
            defer for (0..n_chunks) |ch| chunk_new_edges[ch].deinit(allocator);

            for (0..n_chunks + 1) |ch| {
                chunk_start[ch] = (n_cur * ch) / n_chunks;
            }

            if (n_cur > splits.len) {
                if (splits.len > 0) allocator.free(splits);
                splits = &.{};
                splits = try allocator.alloc(BfsSplitTri, n_cur);
            }

            var lctx = BfsLevelCtx{
                .allocator = allocator,
                .chunk_start = chunk_start[0 .. n_chunks + 1],
                .cur_tris = cur_tris.items,
                .cur_fi = if (has_fi) cur_fi.items else null,
                .pts = bm.p.items,
                .split_flags = order.split,
                .splits = splits[0..n_cur],
                .chunk_done = chunk_done[0..n_chunks],
                .chunk_split = chunk_split[0..n_chunks],
                .dist_fn = dist_fn,
                .user_ctx = ctx,
                .max_dist = max_dist,
                .force_stop = force_stop,
                .done_off = done_off[0..n_chunks],
                .emap = &emap,
                .chunk_new_edges = chunk_new_edges[0..n_chunks],
                .new_vert_off = new_vert_off[0..n_chunks],
                .split_off = split_off[0..n_chunks],
            };

            // Step 1: Parallel classify & longest-edge selection
            thread.parallelFor(n_chunks, 1, &lctx, bfsClassifyWorker);

            var total_done: usize = 0;
            var total_split: usize = 0;
            for (0..n_chunks) |ch| {
                done_off[ch] = total_done;
                split_off[ch] = total_split;
                total_done += chunk_done[ch];
                total_split += chunk_split[ch];
            }

            // Step 2: Parallel emit finished triangles
            if (total_done > 0) {
                const base_out = bm.tris.items.len;
                try bm.tris.resize(allocator, base_out + 3 * total_done);
                lctx.out_tris = bm.tris.items[base_out..];
                if (has_fi) {
                    const base_fi = bm.tfi.items.len;
                    try bm.tfi.resize(allocator, base_fi + total_done);
                    lctx.out_fi = bm.tfi.items[base_fi..];
                }
                thread.parallelFor(n_chunks, 1, &lctx, bfsEmitDoneWorker);
            }

            if (total_split == 0) break;

            // Step 3a: Lock-free parallel edge claim
            try emap.ensureCapacity(allocator, total_split);
            if (n_cur > split_slots.len) {
                if (split_slots.len > 0) allocator.free(split_slots);
                split_slots = &.{};
                split_slots = try allocator.alloc(usize, n_cur);
            }
            lctx.split_slots = split_slots[0..n_cur];
            lctx.oom.store(0, .monotonic);
            thread.parallelFor(n_chunks, 1, &lctx, bfsClaimWorker);
            if (lctx.oom.load(.monotonic) != 0) return error.OutOfMemory;

            // Step 3b: Prefix sum new vertices & compute midpoints in parallel
            var total_new_verts: usize = 0;
            for (0..n_chunks) |ch| {
                new_vert_off[ch] = total_new_verts;
                total_new_verts += chunk_new_edges[ch].items.len;
            }
            emap.count += total_new_verts;
            const base_vert = bm.v_len;
            bm.v_len = base_vert + total_new_verts;
            try bm.p.resize(allocator, bm.v_len * 3);
            try bm.n.resize(allocator, bm.v_len * 3);
            try bm.uv.resize(allocator, bm.v_len * 2);
            lctx.base_vert = base_vert;
            lctx.p_data = bm.p.items;
            lctx.n_data = bm.n.items;
            lctx.uv_data = bm.uv.items;
            if (total_new_verts > 0) {
                thread.parallelFor(n_chunks, 1, &lctx, bfsMidpointWorker);
            }

            // Step 4: Parallel emit child triangles into next_tris
            try next_tris.resize(allocator, 6 * total_split);
            lctx.next_tris = next_tris.items;
            if (has_fi) {
                try next_fi.resize(allocator, 2 * total_split);
                lctx.next_fi = next_fi.items;
            } else {
                lctx.next_fi = null;
            }
            thread.parallelFor(n_chunks, 1, &lctx, bfsEmitChildrenWorker);

            std.mem.swap(std.ArrayList(i32), &cur_tris, &next_tris);
            if (has_fi) std.mem.swap(std.ArrayList(i32), &cur_fi, &next_fi);
            level += 1;
        }
    }

    // Release the edge map before allocating the reordered leaves.
    emap.deinit(allocator);
    if (mixed_depths) try BfsOrder.orderLeaves(&levels, &bm, n_old_tris);

    var out = ctypes.TriQuadMesh{
        .n_verts = @intCast(bm.v_len),
        .n_tris = @intCast(bm.tris.items.len / 3),
    };
    errdefer out.deinit(allocator);

    out.p = try bm.p.toOwnedSlice(allocator);
    out.n = try bm.n.toOwnedSlice(allocator);
    out.uv = try bm.uv.toOwnedSlice(allocator);
    if (bm.tris.items.len > 0) {
        out.tri_indices = try bm.tris.toOwnedSlice(allocator);
    }
    if (has_fi and bm.tfi.items.len > 0) {
        out.tri_face_indices = try bm.tfi.toOwnedSlice(allocator);
    }

    // Apply user displacement callback
    if (disp_fn) |fn_ptr| {
        fn_ptr(out.p, out.n, out.uv, out.n_verts, ctx);
    }

    // Recompute smooth vertex normals on displaced surface
    try computeNormals(allocator, &out);
    return out;
}

// ============================================================================
// Unit Tests
// ============================================================================

test "PLY divides face and vertex normals component by component" {
    const alloc = std.testing.allocator;
    var points = [_]Float{ 0, 0, 0, 1, 0, 0, 0, 7, 1 };
    var tris = [_]i32{ 0, 1, 2 };
    var mesh = ctypes.TriQuadMesh{ .p = &points, .n_verts = 3, .tri_indices = &tris, .n_tris = 1 };
    try computeNormals(alloc, &mesh);
    defer alloc.free(mesh.n.?);
    const y = -1 / math.cfSqrt(50);
    const z = 7 / math.cfSqrt(50);
    const len = math.cfSqrt(y * y + z * z);
    try std.testing.expectEqual(y / len, mesh.n.?[1]);
    try std.testing.expectEqual(z / len, mesh.n.?[2]);
}

test "PLY write/read round-trip with tris, BLP quads, face_indices (#556), triangulation & computeNormals" {
    const t = std.testing;
    const alloc = t.allocator;

    const verts = try alloc.dupe(Float, &[_]Float{
        0.0, 0.0, 0.0,
        1.0, 0.0, 0.0,
        1.0, 1.0, 0.0,
        0.0, 1.0, 0.0,
        2.0, 0.0, 0.0,
    });
    const uvs = try alloc.dupe(Float, &[_]Float{
        0.0, 0.0,
        1.0, 0.0,
        1.0, 1.0,
        0.0, 1.0,
        2.0, 0.0,
    });
    const tris = try alloc.dupe(i32, &[_]i32{ 1, 4, 2 });
    // Quad in BLP order [0, 1, 3, 2] for cyclic quad (0, 1, 2, 3)
    const quads = try alloc.dupe(i32, &[_]i32{ 0, 1, 3, 2 });
    const tfi = try alloc.dupe(i32, &[_]i32{10});
    const qfi = try alloc.dupe(i32, &[_]i32{20});

    var mesh = ctypes.TriQuadMesh{
        .p = verts,
        .uv = uvs,
        .n_verts = 5,
        .tri_indices = tris,
        .n_tris = 1,
        .quad_indices = quads,
        .n_quads = 1,
        .tri_face_indices = tfi,
        .quad_face_indices = qfi,
    };
    defer mesh.deinit(alloc);

    const bytes = try writeMem(alloc, &mesh);
    defer alloc.free(bytes);

    var dec = try readMem(alloc, bytes);
    defer dec.deinit(alloc);

    try t.expectEqual(@as(i32, 5), dec.n_verts);
    try t.expectEqual(@as(i32, 1), dec.n_tris);
    try t.expectEqual(@as(i32, 1), dec.n_quads);
    try t.expectEqualSlices(i32, &[_]i32{ 1, 4, 2 }, dec.tri_indices);
    try t.expectEqualSlices(i32, &[_]i32{ 0, 1, 3, 2 }, dec.quad_indices);
    try t.expectEqualSlices(i32, &[_]i32{10}, dec.tri_face_indices.?);
    try t.expectEqualSlices(i32, &[_]i32{20}, dec.quad_face_indices.?);

    try computeNormals(alloc, &dec);
    try t.expect(dec.n != null);
    for (0..5) |v| {
        try t.expectApproxEqAbs(@as(Float, 0.0), dec.n.?[v * 3 + 0], 1e-5);
        try t.expectApproxEqAbs(@as(Float, 0.0), dec.n.?[v * 3 + 1], 1e-5);
        try t.expectApproxEqAbs(@as(Float, 1.0), dec.n.?[v * 3 + 2], 1e-5);
    }

    try convertToOnlyTriangles(alloc, &dec);
    try t.expectEqual(@as(i32, 0), dec.n_quads);
    try t.expectEqual(@as(i32, 3), dec.n_tris);
    try t.expectEqualSlices(i32, &[_]i32{ 10, 20, 20 }, dec.tri_face_indices.?);
}

test "PLY ASCII vertex precision follows the declared property type" {
    const t = std.testing;
    const ply =
        \\ply
        \\format ascii 1.0
        \\element vertex 3
        \\property float x
        \\property float32 y
        \\property double z
        \\element face 1
        \\property list uchar int vertex_indices
        \\end_header
        \\2.6 0.3 2.6
        \\0 1 0
        \\1 0 0
        \\3 0 1 2
        \\
    ;
    var m = try readMem(t.allocator, ply);
    defer m.deinit(t.allocator);
    try t.expectEqual(@as(Float, @as(f32, 2.6)), m.p[0]);
    try t.expectEqual(@as(Float, @as(f32, 0.3)), m.p[1]);
    try t.expectEqual(@as(Float, 2.6), m.p[2]);
}

test "PLY ASCII reader with texture_s/texture_t and face_indices" {
    const t = std.testing;
    const alloc = t.allocator;

    const ascii_ply =
        \\ply
        \\format ascii 1.0
        \\element vertex 4
        \\property float x
        \\property float y
        \\property float z
        \\property float texture_s
        \\property float texture_t
        \\element face 1
        \\property list uchar int vertex_indices
        \\property int face_indices
        \\end_header
        \\0 0 0 0 0
        \\1 0 0 1 0
        \\1 1 0 1 1
        \\0 1 0 0 1
        \\4 0 1 2 3 77
        \\
    ;

    var m = try readMem(alloc, ascii_ply);
    defer m.deinit(alloc);
    try t.expectEqual(@as(i32, 4), m.n_verts);
    try t.expectEqual(@as(i32, 0), m.n_tris);
    try t.expectEqual(@as(i32, 1), m.n_quads);
    try t.expectEqualSlices(i32, &[_]i32{ 0, 1, 3, 2 }, m.quad_indices);
    try t.expectEqualSlices(i32, &[_]i32{77}, m.quad_face_indices.?);
}

test "PLY displacement preserves recursive face and normal order" {
    const t = std.testing;
    const alloc = t.allocator;
    var p = [_]Float{ 0, 0, 0, 10, 0, 0, 10, 10, 0, 0, 1, 0 };
    var uv = [_]Float{ 0, 0, 1, 0, 1, 1, 0, 0.1 };
    var tris = [_]i32{ 0, 1, 2, 0, 2, 3 };
    var faces = [_]i32{ 7, 42 };
    const base = ctypes.TriQuadMesh{
        .p = &p,
        .uv = &uv,
        .n_verts = 4,
        .n_tris = 2,
        .tri_indices = &tris,
        .tri_face_indices = &faces,
    };
    const bump = struct {
        fn eval(pts: []Float, _: ?[]const Float, uvs: ?[]const Float, n: i32, _: ?*anyopaque) void {
            for (0..@intCast(n)) |i| pts[3 * i + 2] += 0.5 * uvs.?[2 * i] * uvs.?[2 * i + 1];
        }
    }.eval;
    const saved = thread.getNumThreads();
    defer thread.setNumThreads(saved);
    defer thread.deinitPool();
    thread.setNumThreads(1);
    var a = try displace(alloc, &base, null, 0.12, bump, null);
    defer a.deinit(alloc);
    thread.setNumThreads(4);
    var b = try displace(alloc, &base, null, 0.12, bump, null);
    defer b.deinit(alloc);
    try t.expect(a.n_tris > 8192);
    try t.expectEqual(a.n_tris, b.n_tris);
    try t.expectEqual(a.n_verts, b.n_verts);
    const ids = a.tri_face_indices.?;
    try t.expectEqualSlices(i32, ids, b.tri_face_indices.?);
    try t.expect(ids[0] == 7 and ids[ids.len - 1] == 42);
    for (1..ids.len) |i| try t.expect(ids[i - 1] <= ids[i]);
    // The same midpoint can receive different vertex indices in parallel.
    for (a.tri_indices, b.tri_indices) |ai, bi| {
        const i: usize = @intCast(ai);
        const j: usize = @intCast(bi);
        try t.expectEqualSlices(Float, a.p[3 * i ..][0..3], b.p[3 * j ..][0..3]);
        try t.expectEqualSlices(Float, a.n.?[3 * i ..][0..3], b.n.?[3 * j ..][0..3]);
        try t.expectEqualSlices(Float, a.uv.?[2 * i ..][0..2], b.uv.?[2 * j ..][0..2]);
    }
}

test "PLY displace serial DFS and parallel BFS refinement with face_indices" {
    const t = std.testing;
    const alloc = t.allocator;

    const verts = try alloc.dupe(Float, &[_]Float{
        0.0, 0.0, 0.0,
        1.0, 0.0, 0.0,
        1.0, 1.0, 0.0,
        0.0, 1.0, 0.0,
    });
    const uvs = try alloc.dupe(Float, &[_]Float{
        0.0, 0.0,
        1.0, 0.0,
        1.0, 1.0,
        0.0, 1.0,
    });
    const quads = try alloc.dupe(i32, &[_]i32{ 0, 1, 3, 2 });
    const qfi = try alloc.dupe(i32, &[_]i32{42});

    var base = ctypes.TriQuadMesh{
        .p = verts,
        .uv = uvs,
        .n_verts = 4,
        .quad_indices = quads,
        .n_quads = 1,
        .quad_face_indices = qfi,
    };
    defer base.deinit(alloc);

    const bumpEval = struct {
        fn eval(p: []Float, n: ?[]const Float, uv: ?[]const Float, n_verts: i32, _: ?*anyopaque) void {
            const nv: usize = @intCast(n_verts);
            const narr = n.?;
            const uvarr = uv.?;
            for (0..nv) |idx| {
                const disp: Float = 0.1 * uvarr[idx * 2 + 0] * uvarr[idx * 2 + 1];
                p[idx * 3 + 0] += narr[idx * 3 + 0] * disp;
                p[idx * 3 + 1] += narr[idx * 3 + 1] * disp;
                p[idx * 3 + 2] += narr[idx * 3 + 2] * disp;
            }
        }
    }.eval;

    // 1. Small refinement (DFS path: est_tris < 8192)
    var dfs_mesh = try displace(alloc, &base, null, 0.25, bumpEval, null);
    defer dfs_mesh.deinit(alloc);
    try t.expect(dfs_mesh.n_tris > 16);
    try t.expectEqual(@as(i32, 0), dfs_mesh.n_quads);
    try t.expect(dfs_mesh.n != null);
    try t.expect(dfs_mesh.tri_face_indices != null);
    for (dfs_mesh.tri_face_indices.?) |fi| try t.expectEqual(@as(i32, 42), fi);

    // 2. Large refinement (Parallel BFS path: est_tris >= 8192)
    var bfs_mesh = try displace(alloc, &base, null, 0.015, bumpEval, null);
    defer bfs_mesh.deinit(alloc);
    try t.expect(bfs_mesh.n_tris > 8000);
    try t.expectEqual(@as(i32, 0), bfs_mesh.n_quads);
    try t.expect(bfs_mesh.n != null);
    try t.expect(bfs_mesh.tri_face_indices != null);
    for (bfs_mesh.tri_face_indices.?) |fi| try t.expectEqual(@as(i32, 42), fi);
}

test "PLY parallel triangle unpacking preserves face order and validates the partial last chunk" {
    const t = std.testing;
    const alloc = t.allocator;
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(alloc);
    try b.appendSlice(alloc,
        \\ply
        \\format binary_little_endian 1.0
        \\element vertex 32771
        \\property float x
        \\property float y
        \\property float z
        \\element face 32769
        \\property list uchar int vertex_indices
        \\end_header
        \\
    );
    for (0..32771) |i| {
        try appendF32Le(&b, alloc, @floatFromInt(i));
        try appendF32Le(&b, alloc, @floatFromInt(i & 1));
        try appendF32Le(&b, alloc, -0.25);
    }
    for (0..32769) |i| {
        try b.append(alloc, 3);
        for (0..3) |j| try appendI32Le(&b, alloc, @intCast(i + j));
    }
    const saved = thread.getNumThreads();
    defer thread.setNumThreads(saved);
    thread.setNumThreads(2);
    var mesh = try readMem(alloc, b.items);
    defer mesh.deinit(alloc);
    try t.expectEqual(32771, mesh.n_verts);
    try t.expectEqual(32769, mesh.n_tris);
    try t.expectEqual(0, mesh.n_quads);
    try t.expectEqual(32769 * 3, mesh.tri_indices.len);
    for (mesh.tri_indices, 0..) |idx, i| try t.expectEqual(@as(i32, @intCast(i / 3 + i % 3)), idx);
    for (0..32771) |i| {
        try t.expectEqual(@as(Float, @floatFromInt(i)), mesh.p[i * 3]);
        try t.expectEqual(@as(Float, @floatFromInt(i & 1)), mesh.p[i * 3 + 1]);
        try t.expectEqual(@as(Float, -0.25), mesh.p[i * 3 + 2]);
    }
    std.mem.writeInt(i32, b.items[b.items.len - 4 ..][0..4], 32771, .little);
    try t.expectError(error.IndexOutOfBounds, readMem(alloc, b.items));
}

test "PLY big endian doubles, UV aliases and leading face IDs survive a skipped two-vertex face" {
    const t = std.testing;
    const alloc = t.allocator;
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(alloc);
    try b.appendSlice(alloc,
        \\ply
        \\format binary_big_endian 1.0
        \\element vertex 4
        \\property double x
        \\property double y
        \\property double z
        \\property double texture_u
        \\property double texture_v
        \\element face 3
        \\property int face_indices
        \\property list uchar ushort vertex_index
        \\end_header
        \\
    );
    const pts = [_][5]f64{
        .{ 0, 0, 1.5, 0, 0 }, .{ 2, 0, 1.5, 1, 0 },
        .{ 2, 2, 1.5, 1, 1 }, .{ 0, 2, 1.5, 0, 1 },
    };
    for (pts) |point| {
        for (point) |v| {
            var bytes: [8]u8 = undefined;
            std.mem.writeInt(u64, &bytes, @bitCast(v), .big);
            try b.appendSlice(alloc, &bytes);
        }
    }
    const faces = [_]struct { i32, []const u16 }{
        .{ 77, &.{ 0, 1, 2, 3 } }, .{ 88, &.{ 0, 1 } }, .{ 99, &.{ 0, 2, 3 } },
    };
    for (faces) |face| {
        var id: [4]u8 = undefined;
        std.mem.writeInt(i32, &id, face[0], .big);
        try b.appendSlice(alloc, &id);
        try b.append(alloc, @intCast(face[1].len));
        for (face[1]) |v| {
            var bytes: [2]u8 = undefined;
            std.mem.writeInt(u16, &bytes, v, .big);
            try b.appendSlice(alloc, &bytes);
        }
    }
    var mesh = try readMem(alloc, b.items);
    defer mesh.deinit(alloc);
    try t.expectEqual(4, mesh.n_verts);
    try t.expectEqual(1, mesh.n_tris);
    try t.expectEqual(1, mesh.n_quads);
    try t.expectEqualSlices(Float, &.{ 0, 0, 1.5, 2, 0, 1.5, 2, 2, 1.5, 0, 2, 1.5 }, mesh.p);
    try t.expectEqualSlices(Float, &.{ 0, 0, 1, 0, 1, 1, 0, 1 }, mesh.uv.?);
    try t.expectEqualSlices(i32, &.{ 0, 1, 3, 2 }, mesh.quad_indices);
    try t.expectEqualSlices(i32, &.{ 0, 2, 3 }, mesh.tri_indices);
    try t.expectEqualSlices(i32, &.{77}, mesh.quad_face_indices.?);
    try t.expectEqualSlices(i32, &.{99}, mesh.tri_face_indices.?);
    try t.expectError(error.InvalidPly, readMem(alloc, b.items[0 .. b.items.len - 1]));
}

test "PLY mixed faces averaging thirteen bytes fall back to the variable length decoder" {
    const t = std.testing;
    const alloc = t.allocator;
    var b: std.ArrayList(u8) = .empty;
    defer b.deinit(alloc);
    try b.appendSlice(alloc,
        \\ply
        \\format binary_little_endian 1.0
        \\element vertex 4
        \\property float x
        \\property float y
        \\property float z
        \\element face 3
        \\property list uchar int vertex_indices
        \\end_header
        \\
    );
    for ([_]f32{ 0, 0, 0, 2, 0, 0, 2, 2, 0, 0, 2, 0 }) |v| try appendF32Le(&b, alloc, v);
    // 13 + 9 + 17 bytes look like three triangles until the second count is inspected.
    const faces = [_][]const i32{ &.{ 1, 2, 3 }, &.{ 0, 1 }, &.{ 0, 1, 2, 3 } };
    for (faces) |face| {
        try b.append(alloc, @intCast(face.len));
        for (face) |i| try appendI32Le(&b, alloc, i);
    }
    var mesh = try readMem(alloc, b.items);
    defer mesh.deinit(alloc);
    try t.expectEqual(1, mesh.n_tris);
    try t.expectEqual(1, mesh.n_quads);
    try t.expectEqualSlices(i32, &.{ 1, 2, 3 }, mesh.tri_indices);
    try t.expectEqualSlices(i32, &.{ 0, 1, 3, 2 }, mesh.quad_indices);
    try t.expect(mesh.tri_face_indices == null and mesh.quad_face_indices == null);
    try t.expectError(error.InvalidPly, readMem(alloc, b.items[0 .. b.items.len - 1]));
}

test "gzip PLY members join a split property name and reject a corrupt empty member after the mesh" {
    const t = std.testing;
    const alloc = t.allocator;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(fs.defaultIo(), &dir_buf);
    const path = try std.fs.path.join(alloc, &.{ dir_buf[0..len], "members.ply.gz" });
    defer alloc.free(path);

    const header = "ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\n" ++
        "property float z\nelement face 1\nproperty list uchar int vertex_ind";
    const body = "ices\nend_header\n0 0 0\n2 0 0\n0 3 0\n3 0 1 2\n";
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    for ([_][]const u8{ header, "", body, "" }, [_]i32{ 6, 6, 0, 6 }) |part, level| {
        const gz = try deflate.gzipCompress(alloc, part, level);
        defer alloc.free(gz);
        try buf.appendSlice(alloc, gz);
    }
    try fs.writeFile(path, buf.items);
    var mesh = try readFile(alloc, path);
    defer mesh.deinit(alloc);
    try t.expect(mesh.n_verts == 3 and mesh.n_tris == 1 and mesh.n_quads == 0);
    try t.expect(mesh.p[3] == 2 and mesh.p[7] == 3);
    try t.expectEqualSlices(i32, &.{ 0, 1, 2 }, mesh.tri_indices);

    // Even the empty member after a complete mesh must have a valid trailer.
    buf.items[buf.items.len - 4] ^= 1;
    try fs.writeFile(path, buf.items);
    try t.expectError(error.ChecksumMismatch, readFile(alloc, path));
    try t.expectError(error.ChecksumMismatch, readMem(alloc, buf.items));
}
