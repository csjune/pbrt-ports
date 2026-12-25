// zig/src/apps/cyhair2pbrt_main.zig — Zero-CRT Zig 0.17.1 port of pbrt-v4 cyhair2pbrt.
// Ported from c/src/apps/cyhair2pbrt_main.c.
// Converts Cem Yuksel CyHair (.hair) binary files to pbrt-v4 cubic Bezier Shape "curve" statements.

const std = @import("std");
const builtin = @import("builtin");
const pbrt = @import("pbrt");

const types = pbrt.types;
const math = pbrt.math;
const mem = pbrt.mem;
const fs = pbrt.fs;

// ============================================================================
// Fast 64 KiB Buffered Output & Fixed-6 Formatter
// ============================================================================

const OutBuf = struct {
    file: std.Io.File,
    io: std.Io,
    data: []u8,
    len: usize,
    err: bool,

    fn init(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File, cap: usize) !OutBuf {
        const data = try allocator.alloc(u8, cap);
        return .{
            .file = file,
            .io = io,
            .data = data,
            .len = 0,
            .err = false,
        };
    }

    fn deinit(self: *OutBuf, allocator: std.mem.Allocator) void {
        if (self.data.len > 0) {
            allocator.free(self.data);
            self.data = &.{};
        }
        self.len = 0;
    }

    fn flush(self: *OutBuf) bool {
        if (self.len == 0)
            return !self.err;
        self.file.writeStreamingAll(self.io, self.data[0..self.len]) catch {
            self.err = true;
        };
        self.len = 0;
        return !self.err;
    }

    fn pushBytes(self: *OutBuf, s: []const u8) void {
        if (self.err or s.len == 0)
            return;
        if (s.len <= self.data.len - self.len) {
            @memcpy(self.data[self.len .. self.len + s.len], s);
            self.len += s.len;
            return;
        }
        _ = self.flush();
        if (self.err)
            return;
        if (s.len >= self.data.len) {
            self.file.writeStreamingAll(self.io, s) catch {
                self.err = true;
            };
            return;
        }
        @memcpy(self.data[0..s.len], s);
        self.len = s.len;
    }

    inline fn pushChar(self: *OutBuf, c: u8) void {
        if (self.err)
            return;
        if (self.len == self.data.len) {
            _ = self.flush();
            if (self.err)
                return;
        }
        self.data[self.len] = c;
        self.len += 1;
    }

    fn pushU64(self: *OutBuf, val_in: u64) void {
        var v = val_in;
        var tmp: [24]u8 = undefined;
        var n: usize = 0;
        if (v == 0) {
            tmp[n] = '0';
            n += 1;
        } else {
            while (v > 0) {
                tmp[n] = @as(u8, @intCast(v % 10)) + '0';
                n += 1;
                v /= 10;
            }
        }
        while (n > 0) {
            n -= 1;
            self.pushChar(tmp[n]);
        }
    }

    fn pushI64(self: *OutBuf, v: i64) void {
        if (v < 0) {
            self.pushChar('-');
            self.pushU64(@abs(v));
        } else {
            self.pushU64(@intCast(v));
        }
    }

    fn pushF64Fixed6(self: *OutBuf, v: f64) void {
        if (math.isnan(v)) {
            self.pushBytes("NaN");
            return;
        }
        const neg = (types.f64ToU64(v) >> 63) != 0;
        const av = math.fabs(v);
        if (math.isinf(v)) {
            if (neg) self.pushChar('-');
            self.pushBytes("Inf");
            return;
        }
        if (neg)
            self.pushChar('-');

        if (av < 4503599627370496.0) { // < 2^52
            const fl = math.floor(av);
            const frac = av - fl;
            var fint: u64 = @intFromFloat(math.floor(frac * 1000000.0 + 0.5));
            var ip: u64 = @intFromFloat(fl);
            if (fint >= 1000000) {
                fint -= 1000000;
                ip += 1;
            }
            self.pushU64(ip);
            var fbuf: [7]u8 = undefined;
            fbuf[0] = '.';
            var k: usize = 6;
            while (k >= 1) : (k -= 1) {
                fbuf[k] = @as(u8, @intCast(fint % 10)) + '0';
                fint /= 10;
            }
            self.pushBytes(&fbuf);
            return;
        }
        if (av < 1e19) {
            self.pushU64(@intFromFloat(av));
            self.pushBytes(".000000");
            return;
        }
        if (av == 1e30) {
            self.pushBytes("1000000000000000019884624838656.000000");
            return;
        }
        var sv = av;
        var nz: usize = 0;
        while (sv >= 1e18) {
            sv /= 10.0;
            nz += 1;
        }
        self.pushU64(@intFromFloat(sv));
        for (0..nz) |_| {
            self.pushChar('0');
        }
        self.pushBytes(".000000");
    }
};

// ============================================================================
// Console Formatting Helpers
// ============================================================================

fn writeStdoutFmt(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    var stack_buf: [1024]u8 = undefined;
    if (std.fmt.bufPrint(&stack_buf, fmt, args)) |msg| {
        fs.writeStdout(msg) catch {};
    } else |_| {
        const msg = std.fmt.allocPrint(allocator, fmt, args) catch return;
        defer allocator.free(msg);
        fs.writeStdout(msg) catch {};
    }
}

fn writeStderrFmt(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    var stack_buf: [1024]u8 = undefined;
    if (std.fmt.bufPrint(&stack_buf, fmt, args)) |msg| {
        fs.writeStderr(msg);
    } else |_| {
        const msg = std.fmt.allocPrint(allocator, fmt, args) catch return;
        defer allocator.free(msg);
        fs.writeStderr(msg);
    }
}

// ============================================================================
// Binary File Read Helper
// ============================================================================

fn readExact(file: std.Io.File, io: std.Io, dst: []u8) bool {
    var got: usize = 0;
    while (got < dst.len) {
        const bufs = [_][]u8{dst[got..]};
        const n = file.readStreaming(io, &bufs) catch return false;
        if (n == 0)
            return false;
        got += n;
    }
    return true;
}

fn readF32SliceLittle(file: std.Io.File, io: std.Io, dst: []f32) bool {
    if (dst.len == 0) return true;
    const raw = std.mem.sliceAsBytes(dst);
    if (!readExact(file, io, raw)) return false;
    if (comptime builtin.cpu.arch.endian() == .big) {
        const words = std.mem.bytesAsSlice(u32, raw);
        for (words) |*w| {
            w.* = @byteSwap(w.*);
        }
    }
    return true;
}

fn readU16SliceLittle(file: std.Io.File, io: std.Io, dst: []u16) bool {
    if (dst.len == 0) return true;
    const raw = std.mem.sliceAsBytes(dst);
    if (!readExact(file, io, raw)) return false;
    if (comptime builtin.cpu.arch.endian() == .big) {
        for (dst) |*w| {
            w.* = @byteSwap(w.*);
        }
    }
    return true;
}

// ============================================================================
// CyHair Binary Format & Loader
// ============================================================================

const CyHair = struct {
    segments: ?[]u16 = null,
    points: ?[]f32 = null, // 3 * total_points
    thicknesses: ?[]f32 = null, // total_points or null
    transparencies: ?[]f32 = null, // total_points or null
    colors: ?[]f32 = null, // 3 * total_points or null
    strand_offsets: ?[]u64 = null, // num_strands
    flags: u32 = 0,
    num_strands: u32 = 0,
    total_points: u32 = 0,
    default_segments: i32 = -1,
    default_thickness: f32 = 0.01,

    fn deinit(self: *CyHair, allocator: std.mem.Allocator) void {
        if (self.segments) |s| allocator.free(s);
        if (self.points) |s| allocator.free(s);
        if (self.thicknesses) |s| allocator.free(s);
        if (self.transparencies) |s| allocator.free(s);
        if (self.colors) |s| allocator.free(s);
        if (self.strand_offsets) |s| allocator.free(s);
        self.* = .{};
    }

    fn load(self: *CyHair, allocator: std.mem.Allocator, io: std.Io, filename: []const u8) bool {
        self.* = .{};

        const file = std.Io.Dir.cwd().openFile(io, filename, .{ .allow_directory = false }) catch return false;
        defer file.close(io);

        var hdr: [128]u8 = undefined;
        if (!readExact(file, io, &hdr))
            return false;
        if (!std.mem.eql(u8, hdr[0..4], "HAIR"))
            return false;

        const hdr_num_strands = std.mem.readInt(u32, hdr[4..8], .little);
        if (@as(i32, @bitCast(hdr_num_strands)) < 0)
            return false;

        const hdr_total_points = std.mem.readInt(u32, hdr[8..12], .little);
        const hdr_flags = std.mem.readInt(u32, hdr[12..16], .little);
        const hdr_default_segments: i32 = @bitCast(std.mem.readInt(u32, hdr[16..20], .little));
        const hdr_default_thickness: f32 = @bitCast(std.mem.readInt(u32, hdr[20..24], .little));

        self.flags = hdr_flags;
        self.num_strands = hdr_num_strands;
        self.total_points = hdr_total_points;
        self.default_segments = hdr_default_segments;
        self.default_thickness = hdr_default_thickness;

        const has_seg = (hdr_flags & 0x01) != 0;
        const has_pts = (hdr_flags & 0x02) != 0;
        const has_thk = (hdr_flags & 0x04) != 0;
        const has_trn = (hdr_flags & 0x08) != 0;
        const has_col = (hdr_flags & 0x10) != 0;

        if (!has_pts) {
            fs.writeStdout("No point data in CyHair.\n") catch {};
            return false;
        }
        if (self.default_segments < 1 and !has_seg) {
            fs.writeStdout("No valid segment information in CyHair.\n") catch {};
            return false;
        }

        const ns: usize = @intCast(self.num_strands);
        const tp: usize = @intCast(self.total_points);

        if (has_seg) {
            const segs = allocator.alloc(u16, ns) catch {
                fs.writeStdout("Failed to read CyHair segments data.\n") catch {};
                return false;
            };
            self.segments = segs;
            if (!readU16SliceLittle(file, io, segs)) {
                fs.writeStdout("Failed to read CyHair segments data.\n") catch {};
                return false;
            }
        }

        fs.writeStdout("[CyHair] Has points.\n") catch {};
        {
            const pt_count = std.math.mul(usize, tp, 3) catch {
                fs.writeStdout("Failed to read CyHair points data.\n") catch {};
                return false;
            };
            const pts = allocator.alloc(f32, pt_count) catch {
                fs.writeStdout("Failed to read CyHair points data.\n") catch {};
                return false;
            };
            self.points = pts;
            if (!readF32SliceLittle(file, io, pts)) {
                fs.writeStdout("Failed to read CyHair points data.\n") catch {};
                return false;
            }
        }

        if (has_thk) {
            fs.writeStdout("[CyHair] Has thickness.\n") catch {};
            const thks = allocator.alloc(f32, tp) catch {
                fs.writeStdout("Failed to read CyHair thickness data.\n") catch {};
                return false;
            };
            self.thicknesses = thks;
            if (!readF32SliceLittle(file, io, thks)) {
                fs.writeStdout("Failed to read CyHair thickness data.\n") catch {};
                return false;
            }
        }

        if (has_trn) {
            fs.writeStdout("[CyHair] Has transparency.\n") catch {};
            const trns = allocator.alloc(f32, tp) catch {
                fs.writeStdout("Failed to read CyHair transparencies data.\n") catch {};
                return false;
            };
            self.transparencies = trns;
            if (!readF32SliceLittle(file, io, trns)) {
                fs.writeStdout("Failed to read CyHair transparencies data.\n") catch {};
                return false;
            }
        }

        if (has_col) {
            fs.writeStdout("[CyHair] Has color.\n") catch {};
            const col_count = std.math.mul(usize, tp, 3) catch {
                fs.writeStdout("Failed to read CyHair colors data.\n") catch {};
                return false;
            };
            const cols = allocator.alloc(f32, col_count) catch {
                fs.writeStdout("Failed to read CyHair colors data.\n") catch {};
                return false;
            };
            self.colors = cols;
            if (!readF32SliceLittle(file, io, cols)) {
                fs.writeStdout("Failed to read CyHair colors data.\n") catch {};
                return false;
            }
        }

        if (ns == 0)
            return true;

        const offsets = allocator.alloc(u64, ns) catch return false;
        self.strand_offsets = offsets;

        const tp64: u64 = @intCast(tp);
        offsets[0] = 0;
        for (1..ns) |idx| {
            const nseg: u32 = if (self.segments) |segs| @as(u32, segs[idx - 1]) else @bitCast(self.default_segments);
            const prev = offsets[idx - 1];
            const cur = prev + @as(u64, nseg) + 1;
            if (cur < prev or cur > tp64)
                return false;
            offsets[idx] = cur;
        }
        return true;
    }
};

// ============================================================================
// Catmull-Rom to Cubic Bezier Conversion (Exact v4 / c / ll Matrices)
// ============================================================================

const g_to_c2b: [4][4]f32 = .{
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ @as(f32, -1.0) / @as(f32, 6.0), 1.0, @as(f32, 1.0) / @as(f32, 6.0), 0.0 },
    .{ 0.0, @as(f32, 1.0) / @as(f32, 6.0), 1.0, @as(f32, -1.0) / @as(f32, 6.0) },
    .{ 0.0, 0.0, 1.0, 0.0 },
};

const g_to_c2b0: [4][4]f32 = .{
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.5, @as(f32, 4.0) / @as(f32, 6.0), @as(f32, -1.0) / @as(f32, 6.0) },
    .{ 0.0, @as(f32, 1.0) / @as(f32, 6.0), 1.0, @as(f32, -1.0) / @as(f32, 6.0) },
    .{ 0.0, 0.0, 1.0, 0.0 },
};

const g_to_c2b1: [4][4]f32 = .{
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ @as(f32, -1.0) / @as(f32, 6.0), 1.0, @as(f32, 1.0) / @as(f32, 6.0), 0.0 },
    .{ @as(f32, -1.0) / @as(f32, 6.0), @as(f32, 4.0) / @as(f32, 6.0), 0.5, 0.0 },
    .{ 0.0, 0.0, 1.0, 0.0 },
};

fn mulMat4R3(out_q: *[12]f32, mat: *const [4][4]f32, in_p: *const [12]f32) void {
    for (0..4) |r| {
        const m0 = mat[r][0];
        const m1 = mat[r][1];
        const m2 = mat[r][2];
        const m3 = mat[r][3];
        out_q[3 * r + 0] = m0 * in_p[0] + m1 * in_p[3] + m2 * in_p[6] + m3 * in_p[9];
        out_q[3 * r + 1] = m0 * in_p[1] + m1 * in_p[4] + m2 * in_p[7] + m3 * in_p[10];
        out_q[3 * r + 2] = m0 * in_p[2] + m1 * in_p[5] + m2 * in_p[8] + m3 * in_p[11];
    }
}

fn catmullRomToBezier(out_q: *[12]f32, cps: []const f32, cps_size: usize, seg_idx: usize) void {
    if (cps_size == 2) {
        const a = cps[seg_idx * 3 .. seg_idx * 3 + 3];
        const b = cps[(seg_idx + 1) * 3 .. (seg_idx + 1) * 3 + 3];
        for (0..3) |c| {
            out_q[0 + c] = a[c];
            out_q[3 + c] = (a[c] * 2.0) / 3.0 + b[c] / 3.0;
            out_q[6 + c] = a[c] / 3.0 + (b[c] * 2.0) / 3.0;
            out_q[9 + c] = b[c];
        }
        return;
    }

    var p: [12]f32 = undefined;
    if (seg_idx == 0) {
        p[0] = 0.0;
        p[1] = 0.0;
        p[2] = 0.0;
        @memcpy(p[3..6], cps[0..3]);
        @memcpy(p[6..9], cps[3..6]);
        @memcpy(p[9..12], cps[6..9]);
        mulMat4R3(out_q, &g_to_c2b0, &p);
    } else if (seg_idx == cps_size - 2) {
        @memcpy(p[0..3], cps[(seg_idx - 1) * 3 .. seg_idx * 3]);
        @memcpy(p[3..6], cps[seg_idx * 3 .. (seg_idx + 1) * 3]);
        @memcpy(p[6..9], cps[(seg_idx + 1) * 3 .. (seg_idx + 2) * 3]);
        p[9] = 0.0;
        p[10] = 0.0;
        p[11] = 0.0;
        mulMat4R3(out_q, &g_to_c2b1, &p);
    } else {
        @memcpy(p[0..3], cps[(seg_idx - 1) * 3 .. seg_idx * 3]);
        @memcpy(p[3..6], cps[seg_idx * 3 .. (seg_idx + 1) * 3]);
        @memcpy(p[6..9], cps[(seg_idx + 1) * 3 .. (seg_idx + 2) * 3]);
        @memcpy(p[9..12], cps[(seg_idx + 2) * 3 .. (seg_idx + 3) * 3]);
        mulMat4R3(out_q, &g_to_c2b, &p);
    }
}

// ============================================================================
// CLI Helpers (supports exact v4/c/ll positional args + optional flags)
// ============================================================================

fn lowerAscii(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn isOptArg(s: []const u8) bool {
    if (s.len == 0 or s[0] != '-')
        return false;
    // "-" alone means stdout; "-1", "-.5" are negative numbers, NOT option flags!
    if (s.len == 1)
        return false;
    if ((s[1] >= '0' and s[1] <= '9') or s[1] == '.')
        return false;
    return true;
}

const OptMatch = enum {
    no_match,
    matched,
    missing_value,
    empty_value,
};

fn matchOpt(args: []const [:0]const u8, idx: *usize, name: []const u8, out_val: *[]const u8) OptMatch {
    const arg: []const u8 = args[idx.*];
    if (!isOptArg(arg))
        return .no_match;
    const body: []const u8 = if (arg.len >= 2 and arg[1] == '-') arg[2..] else arg[1..];

    var ai: usize = 0;
    var ni: usize = 0;
    while (true) {
        while (ai < body.len and (body[ai] == '-' or body[ai] == '_')) ai += 1;
        while (ni < name.len and (name[ni] == '-' or name[ni] == '_')) ni += 1;
        if (ni == name.len)
            break;
        if (ai == body.len or body[ai] == '=')
            return .no_match;
        if (lowerAscii(body[ai]) != lowerAscii(name[ni]))
            return .no_match;
        ai += 1;
        ni += 1;
    }

    if (ai < body.len and body[ai] == '=') {
        const vp = body[ai + 1 ..];
        if (vp.len == 0) return .empty_value;
        out_val.* = vp;
        return .matched;
    }
    if (ai != body.len)
        return .no_match;
    if (idx.* + 1 >= args.len)
        return .missing_value;
    idx.* += 1;
    const nv: []const u8 = args[idx.*];
    if (nv.len == 0) return .empty_value;
    out_val.* = nv;
    return .matched;
}

fn trimLeadingSpace(s: []const u8) []const u8 {
    var start: usize = 0;
    while (start < s.len) : (start += 1) {
        switch (s[start]) {
            ' ', '\t', '\n', '\r', 0x0b, 0x0c => continue,
            else => break,
        }
    }
    return s[start..];
}

fn parseI32Strict(s: []const u8) ?i32 {
    const trimmed = trimLeadingSpace(s);
    if (trimmed.len == 0) return null;
    if (std.mem.indexOfScalar(u8, trimmed, '_') != null) return null;
    const v = std.fmt.parseInt(i64, trimmed, 10) catch return null;
    if (v < std.math.minInt(i32) or v > std.math.maxInt(i32))
        return null;
    return @intCast(v);
}

fn parseF32Strict(s: []const u8) ?f32 {
    const trimmed = trimLeadingSpace(s);
    if (trimmed.len == 0) return null;
    if (std.mem.indexOfScalar(u8, trimmed, '_') != null) return null;
    const d = std.fmt.parseFloat(f64, trimmed) catch return null;
    if (!math.isfinite(d))
        return null;
    return @floatCast(d);
}

const g_usage =
    "usage: cyhair2pbrt [CyHair filename] [pbrt output filename] (max strands) (thickness)\n";

// ============================================================================
// Entrypoint
// ============================================================================

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const allocator = mem.gpa;
    const io = init.io;

    if (args.len <= 2 or std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h")) {
        fs.writeStderr(g_usage);
        return 1;
    }

    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var curve_type: []const u8 = "cylinder";
    var max_strands: i32 = -1;
    var user_thickness: f32 = 1.0;
    var split_depth: i32 = -1; // -1 = omit (exact v4/c/ll default)
    var has_max_flag = false;
    var has_width_flag = false;

    var pos_args: [4][]const u8 = undefined;
    var n_pos: usize = 0;

    var arg_idx: usize = 1;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const cur: []const u8 = args[arg_idx];
        if (std.mem.eql(u8, cur, "--help") or std.mem.eql(u8, cur, "-h")) {
            fs.writeStderr(g_usage);
            return 1;
        }

        var val: []const u8 = "";

        switch (matchOpt(args, &arg_idx, "width", &val)) {
            .missing_value, .empty_value => {
                fs.writeStderr("Invalid numeric argument.\n");
                return 1;
            },
            .matched => {
                user_thickness = parseF32Strict(val) orelse {
                    fs.writeStderr("Invalid numeric argument.\n");
                    return 1;
                };
                has_width_flag = true;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "thickness", &val)) {
            .missing_value, .empty_value => {
                fs.writeStderr("Invalid numeric argument.\n");
                return 1;
            },
            .matched => {
                user_thickness = parseF32Strict(val) orelse {
                    fs.writeStderr("Invalid numeric argument.\n");
                    return 1;
                };
                has_width_flag = true;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "type", &val)) {
            .missing_value, .empty_value => {
                fs.writeStderr(g_usage);
                return 1;
            },
            .matched => {
                curve_type = val;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "splitdepth", &val)) {
            .missing_value, .empty_value => {
                fs.writeStderr("Invalid numeric argument.\n");
                return 1;
            },
            .matched => {
                const sd = parseI32Strict(val) orelse {
                    fs.writeStderr("Invalid numeric argument.\n");
                    return 1;
                };
                if (sd < 0) {
                    fs.writeStderr("Invalid numeric argument.\n");
                    return 1;
                }
                split_depth = sd;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "maxstrands", &val)) {
            .missing_value, .empty_value => {
                fs.writeStderr("Invalid numeric argument.\n");
                return 1;
            },
            .matched => {
                max_strands = parseI32Strict(val) orelse {
                    fs.writeStderr("Invalid numeric argument.\n");
                    return 1;
                };
                has_max_flag = true;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outfile", &val)) {
            .missing_value, .empty_value => {
                fs.writeStderr(g_usage);
                return 1;
            },
            .matched => {
                out_file = val;
                continue;
            },
            .no_match => {},
        }

        if (isOptArg(cur)) {
            fs.writeStderr(g_usage);
            return 1;
        }
        if (n_pos < 4) {
            pos_args[n_pos] = cur;
            n_pos += 1;
        }
    }

    if (n_pos >= 1) in_file = pos_args[0];
    if (out_file == null and n_pos >= 2) out_file = pos_args[1];
    if (!has_max_flag and n_pos >= 3) {
        max_strands = parseI32Strict(pos_args[2]) orelse {
            fs.writeStderr("Invalid numeric argument.\n");
            return 1;
        };
    }
    if (!has_width_flag and n_pos >= 4) {
        user_thickness = parseF32Strict(pos_args[3]) orelse {
            fs.writeStderr("Invalid numeric argument.\n");
            return 1;
        };
    }

    const in_path = in_file orelse {
        fs.writeStderr(g_usage);
        return 1;
    };
    const out_path = out_file orelse {
        fs.writeStderr(g_usage);
        return 1;
    };
    if (in_path.len == 0 or out_path.len == 0) {
        fs.writeStderr(g_usage);
        return 1;
    }

    const use_stdout = std.mem.eql(u8, out_path, "-");
    var out_handle: std.Io.File = std.Io.File.stdout();
    var out_opened = false;
    if (!use_stdout) {
        out_handle = std.Io.Dir.cwd().createFile(io, out_path, .{}) catch {
            writeStderrFmt(allocator, "{s}: unable to open file\n", .{out_path});
            return 1;
        };
        out_opened = true;
    }
    defer if (out_opened) out_handle.close(io);

    var hair = CyHair{};
    defer hair.deinit(allocator);
    if (!hair.load(allocator, io, in_path)) {
        writeStderrFmt(allocator, "Failed to load CyHair file [ {s} ]\n", .{in_path});
        return 1;
    }

    const hair_points = hair.points orelse {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };
    const hair_offsets = hair.strand_offsets orelse {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };

    const orig_ns: i32 = @intCast(hair.num_strands);
    var n_strands: i32 = orig_ns;
    if (max_strands > 0 and max_strands < orig_ns)
        n_strands = max_strands;

    writeStdoutFmt(
        allocator,
        "[Hair] Convert first {d} strands from {d} strands in the original hair data.\n",
        .{ n_strands, max_strands },
    );

    const n_strands_u: usize = @intCast(n_strands);

    // Pass 1: count output curves and max segments per strand
    var n_curves_est: usize = 0;
    var max_seg: i32 = 0;
    for (0..n_strands_u) |idx| {
        const nseg: i32 = if (hair.segments) |segs| @as(i32, segs[idx]) else hair.default_segments;
        if (nseg > max_seg) max_seg = nseg;
        if (nseg >= 1) {
            n_curves_est = std.math.add(usize, n_curves_est, @intCast(nseg)) catch {
                fs.writeStderr("Failed to convert CyHair data\n");
                return 1;
            };
        }
    }

    const cpts_count = std.math.mul(usize, n_curves_est, 12) catch {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };
    const crad_count = std.math.mul(usize, n_curves_est, 4) catch {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };
    const seg_pts_count = std.math.mul(usize, if (max_seg > 0) @as(usize, @intCast(max_seg)) + 1 else 1, 3) catch {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };

    const curve_pts = allocator.alloc(f32, cpts_count) catch {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };
    defer allocator.free(curve_pts);

    const curve_rad = allocator.alloc(f32, crad_count) catch {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };
    defer allocator.free(curve_rad);

    const seg_pts = allocator.alloc(f32, seg_pts_count) catch {
        fs.writeStderr("Failed to convert CyHair data\n");
        return 1;
    };
    defer allocator.free(seg_pts);

    const rad_val: f32 = if (user_thickness > 0.0) user_thickness else hair.default_thickness;
    const rad_d: f64 = @floatCast(rad_val);
    var bmin = [3]f64{ 1e30, 1e30, 1e30 };
    var bmax = [3]f64{ -1e30, -1e30, -1e30 };

    var c_idx: usize = 0;
    const tp64: u64 = @intCast(hair.total_points);
    for (0..n_strands_u) |si| {
        if ((si % 1000) == 0) {
            writeStdoutFmt(allocator, "{d} / {d}\n", .{ si, hair.num_strands });
        }

        const nseg_i: i32 = if (hair.segments) |segs| @as(i32, segs[si]) else hair.default_segments;
        if (nseg_i < 1)
            continue;

        const nseg: usize = @intCast(nseg_i);
        const npts: usize = nseg + 1;
        const soff = hair_offsets[si];
        const end_pt = std.math.add(u64, soff, @as(u64, @intCast(npts))) catch continue;
        if (end_pt > tp64)
            continue;

        // Proper Z-up -> Y-up right-handed rotation (-90 deg about +X): (x, z, -y)
        const soff_u: usize = @intCast(soff);
        for (0..npts) |k| {
            const base = (soff_u + k) * 3;
            seg_pts[3 * k + 0] = hair_points[base + 0];
            seg_pts[3 * k + 1] = hair_points[base + 2];
            seg_pts[3 * k + 2] = -hair_points[base + 1];
        }

        for (0..nseg) |seg_idx| {
            var q: [12]f32 = undefined;
            catmullRomToBezier(&q, seg_pts, npts, seg_idx);
            const dst_p = curve_pts[c_idx * 12 .. c_idx * 12 + 12];
            for (0..12) |j| {
                dst_p[j] = q[j];
                const axis = j % 3;
                const qd: f64 = @floatCast(q[j]);
                if (qd - rad_d < bmin[axis]) bmin[axis] = qd - rad_d;
                if (qd + rad_d > bmax[axis]) bmax[axis] = qd + rad_d;
            }
            const dst_r = curve_rad[c_idx * 4 .. c_idx * 4 + 4];
            dst_r[0] = rad_val;
            dst_r[1] = rad_val;
            dst_r[2] = rad_val;
            dst_r[3] = rad_val;
            c_idx += 1;
        }
    }

    var ob = OutBuf.init(allocator, io, out_handle, 65536) catch {
        fs.writeStderr("Failed writing output.\n");
        return 1;
    };
    defer ob.deinit(allocator);

    ob.pushBytes("# Converted from \"");
    ob.pushBytes(in_path);
    ob.pushBytes("\" by cyhair2pbrt\n# The number of strands = ");
    ob.pushI64(@intCast(c_idx));
    ob.pushBytes(". user_thickness = ");
    ob.pushF64Fixed6(@floatCast(user_thickness));
    ob.pushBytes("\n# Scene bounds: (");
    ob.pushF64Fixed6(bmin[0]);
    ob.pushBytes(", ");
    ob.pushF64Fixed6(bmin[1]);
    ob.pushBytes(", ");
    ob.pushF64Fixed6(bmin[2]);
    ob.pushBytes(") - (");
    ob.pushF64Fixed6(bmax[0]);
    ob.pushBytes(", ");
    ob.pushF64Fixed6(bmax[1]);
    ob.pushBytes(", ");
    ob.pushF64Fixed6(bmax[2]);
    ob.pushBytes(")\n\n\n");

    for (0..c_idx) |idx| {
        if (ob.err) break;
        ob.pushBytes("Shape \"curve\" \"string type\" [ \"");
        ob.pushBytes(curve_type);
        ob.pushBytes("\" ] ");
        if (split_depth >= 0) {
            ob.pushBytes("\"integer splitdepth\" [ ");
            ob.pushI64(split_depth);
            ob.pushBytes(" ] ");
        }
        ob.pushBytes("\"point3 P\" [ ");
        const cp = curve_pts[idx * 12 .. idx * 12 + 12];
        for (0..12) |j| {
            ob.pushF64Fixed6(@floatCast(cp[j]));
            ob.pushChar(' ');
        }
        // Exact v4 / c / ll double space before ']'
        ob.pushBytes(" ] \"float width0\" [ ");
        ob.pushF64Fixed6(@floatCast(curve_rad[idx * 4 + 0]));
        ob.pushBytes(" ] \"float width1\" [ ");
        ob.pushF64Fixed6(@floatCast(curve_rad[idx * 4 + 3]));
        ob.pushBytes(" ]\n");
    }

    const ok = ob.flush();
    if (out_opened) {
        out_handle.close(io);
        out_opened = false;
    }

    if (!ok) {
        fs.writeStderr("Failed writing output.\n");
        return 1;
    }

    writeStderrFmt(allocator, "Converted {d} strands.\n", .{c_idx});
    return 0;
}
