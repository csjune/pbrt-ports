// zig/src/apps/imgtool_main.zig — Zero-CRT Zig 0.17.1 `imgtool` CLI (pbrt-v4 & c/src parity).
// Supports: info, diff (MAE/MSE/MRSE/RMSE/FLIP), convert/acesfilmic, makesky (Hosek-Wilkie),
//           average/avg, assemble, bloom, falsecolor (Viridis/Inferno/Plasma/Magma),
//           whitebalance (Bradford), cat, error, splitn, scalenormalmap/scalen, pad,
//           makeequiarea, makeemitters, noisybit, help.

const std = @import("std");
const pbrt = @import("pbrt");
const hosek_data = @import("imgtool_hosek_data.zig");

const types = pbrt.types;
const math = pbrt.math;
const mem = pbrt.mem;
const thread = pbrt.thread;
const fs = pbrt.fs;
const vecmath = pbrt.vecmath;
const spectrum = pbrt.spectrum;
const spec_data = pbrt.spectrum_data;
const codec = pbrt.codec;

const Float = types.Float;
const Vec2 = vecmath.Vec2;
const Vec3 = vecmath.Vec3;
const Mat3 = vecmath.Mat3;
const PbrtRNG = vecmath.PbrtRNG;
const Image = codec.Image;
const PixelFmt = codec.PixelFmt;
const ImgColorSpace = codec.ImgColorSpace;

const F32Vec3 = struct { x: f32, y: f32, z: f32 };

const pi_f: f32 = 3.14159265358979323846;
const inv_pi_f: f32 = 0.31830988618379067154;
const inv_2pi_f: f32 = 0.15915494309189533577;
const sqrt2_f: f32 = 1.41421356237309504880;
const inf_f: f32 = std.math.inf(f32);

inline fn f32Clamp(x: f32, lo: f32, hi: f32) f32 {
    return types.f32Clamp(x, lo, hi);
}
inline fn f32Min(a: f32, b: f32) f32 {
    return types.f32Min(a, b);
}
inline fn f32Max(a: f32, b: f32) f32 {
    return types.f32Max(a, b);
}
inline fn f32Lerp(t: f32, a: f32, b: f32) f32 {
    return types.f32Lerp(t, a, b);
}
inline fn i32Clamp(v: i32, lo: i32, hi: i32) i32 {
    return if (v < lo) lo else if (v > hi) hi else v;
}
inline fn toFloat(x: f32) Float {
    return @floatCast(x);
}
inline fn toF32(x: Float) f32 {
    return @floatCast(x);
}
inline fn safeAcosf(x: f32) f32 {
    return math.acosf(f32Clamp(x, -1.0, 1.0));
}

fn findIntervalF32(arr: []const f32, val: f32) usize {
    if (arr.len < 2) return 0;
    var size: usize = arr.len - 2;
    var first: usize = 1;
    while (size > 0) {
        const half = size >> 1;
        const mid = first + half;
        if (arr[mid] <= val) {
            first = mid + 1;
            size -= half + 1;
        } else {
            size = half;
        }
    }
    const res = first - 1;
    return if (res > arr.len - 2) arr.len - 2 else res;
}

// ============================================================================
// 1. Exact IEEE-754 Float Formatting (%f / %g / %12g / %.8g / %.9g / %.2f) & Buffered I/O
// ============================================================================

const StdoutBuf = struct {
    buf: [16384]u8 = undefined,
    pos: usize = 0,

    fn flush(self: *StdoutBuf) void {
        if (self.pos > 0) {
            fs.writeStdout(self.buf[0..self.pos]) catch {};
            self.pos = 0;
        }
    }

    fn writeBytes(self: *StdoutBuf, data: []const u8) void {
        if (data.len == 0) return;
        if (data.len >= self.buf.len) {
            self.flush();
            fs.writeStdout(data) catch {};
            return;
        }
        if (self.pos + data.len > self.buf.len) {
            self.flush();
        }
        @memcpy(self.buf[self.pos..][0..data.len], data);
        self.pos += data.len;
    }

    fn writeByte(self: *StdoutBuf, b: u8) void {
        if (self.pos == self.buf.len) self.flush();
        self.buf[self.pos] = b;
        self.pos += 1;
    }

    fn print(self: *StdoutBuf, comptime fmt: []const u8, args: anytype) void {
        var tmp: [2048]u8 = undefined;
        if (std.fmt.bufPrint(&tmp, fmt, args)) |s| {
            self.writeBytes(s);
        } else |_| {}
    }

    fn writeRightAligned(self: *StdoutBuf, s: []const u8, width: usize) void {
        if (s.len < width) {
            var rem = width - s.len;
            while (rem > 0) : (rem -= 1) self.writeByte(' ');
        }
        self.writeBytes(s);
    }
};

fn eprint(comptime fmt: []const u8, args: anytype) void {
    var tmp: [2048]u8 = undefined;
    if (std.fmt.bufPrint(&tmp, fmt, args)) |s| {
        fs.writeStderr(s);
    } else |_| {}
}

fn fmtRoundDigits(raw: *[864]u8, n_raw: *i32, keep: i32, exp10: *i32) void {
    const n = n_raw.*;
    if (keep >= n) return;
    if (keep < 0) {
        raw[0] = '0';
        n_raw.* = 1;
        exp10.* = 0;
        return;
    }
    if (keep == 0) {
        var tail_nz = false;
        var idx: i32 = 1;
        while (idx < n) : (idx += 1) {
            if (raw[@intCast(idx)] != '0') {
                tail_nz = true;
                break;
            }
        }
        const up = (raw[0] > '5') or (raw[0] == '5' and tail_nz);
        if (up) {
            raw[0] = '1';
            n_raw.* = 1;
            exp10.* += 1;
        } else {
            raw[0] = '0';
            n_raw.* = 1;
            exp10.* = 0;
        }
        return;
    }
    const ku: usize = @intCast(keep);
    const rd = raw[ku];
    var tail_nz = false;
    var idx: usize = ku + 1;
    const nu: usize = @intCast(n);
    while (idx < nu) : (idx += 1) {
        if (raw[idx] != '0') {
            tail_nz = true;
            break;
        }
    }
    const odd_prev = ((raw[ku - 1] - '0') & 1) != 0;
    const up = (rd > '5') or (rd == '5' and (tail_nz or odd_prev));
    n_raw.* = keep;
    if (up) {
        var j: i32 = keep - 1;
        while (j >= 0) : (j -= 1) {
            const ju: usize = @intCast(j);
            if (raw[ju] < '9') {
                raw[ju] += 1;
                return;
            }
            raw[ju] = '0';
        }
        raw[0] = '1';
        n_raw.* = 1;
        exp10.* += 1;
    }
}

/// Exact C printf-compatible IEEE-754 double formatter for spec in {'f', 'g', 'e'}.
fn fmtFloatBuf(out_buf: []u8, val: f64, spec: u8, width: i32, prec_in: i32) []const u8 {
    const base_u32: u32 = 1_000_000_000;
    const pow5 = [14]u64{
        1,        5,         25,        125,        625,        3125,       15625,
        78125,    390625,    1953125,   9765625,    48828125,   244140625,  1220703125,
    };

    var pos: usize = 0;
    const putc = struct {
        fn call(buf: []u8, p: *usize, c: u8) void {
            if (p.* < buf.len) buf[p.*] = c;
            p.* += 1;
        }
    }.call;

    const bits = types.f64ToU64(val);
    var neg = (bits >> 63) != 0;
    if (math.isnan(val) or math.isinf(val)) {
        const s = if (math.isnan(val)) "nan" else "inf";
        if (math.isnan(val)) neg = false;
        const total: i32 = 3 + @as(i32, if (neg) 1 else 0);
        const pad: i32 = if (width > total) width - total else 0;
        var k: i32 = 0;
        while (k < pad) : (k += 1) putc(out_buf, &pos, ' ');
        if (neg) putc(out_buf, &pos, '-');
        for (s) |ch| putc(out_buf, &pos, ch);
        return out_buf[0..@min(pos, out_buf.len)];
    }

    var prec: i32 = if (prec_in < 0) 6 else prec_in;
    if (prec > 64) prec = 64;

    var raw: [864]u8 = undefined;
    var n_raw: i32 = 0;
    var exp10: i32 = 0;

    const raw_exp: i32 = @intCast((bits >> 52) & 0x7FF);
    var mant: u64 = bits & 0x000F_FFFF_FFFF_FFFF;
    if (raw_exp == 0 and mant == 0) {
        raw[0] = '0';
        n_raw = 1;
        exp10 = 0;
    } else {
        var e2: i32 = undefined;
        if (raw_exp == 0) {
            e2 = -1074;
        } else {
            mant |= (@as(u64, 1) << 52);
            e2 = raw_exp - 1075;
        }
        var d: [96]u32 = undefined;
        var nlimbs: usize = 0;
        d[nlimbs] = @intCast(mant % base_u32);
        nlimbs += 1;
        mant /= base_u32;
        if (mant != 0) {
            d[nlimbs] = @intCast(mant);
            nlimbs += 1;
        }

        if (e2 > 0) {
            var rem: i32 = e2;
            while (rem > 0) {
                const chunk: u6 = @intCast(if (rem > 29) 29 else rem);
                const mul: u64 = @as(u64, 1) << chunk;
                var carry: u64 = 0;
                for (0..nlimbs) |idx| {
                    const prod = @as(u64, d[idx]) * mul + carry;
                    d[idx] = @intCast(prod % base_u32);
                    carry = prod / base_u32;
                }
                while (carry != 0) {
                    d[nlimbs] = @intCast(carry % base_u32);
                    nlimbs += 1;
                    carry /= base_u32;
                }
                rem -= @intCast(chunk);
            }
        } else if (e2 < 0) {
            var rem: i32 = -e2;
            while (rem > 0) {
                const chunk: usize = @intCast(if (rem > 13) 13 else rem);
                const mul = pow5[chunk];
                var carry: u64 = 0;
                for (0..nlimbs) |idx| {
                    const prod = @as(u64, d[idx]) * mul + carry;
                    d[idx] = @intCast(prod % base_u32);
                    carry = prod / base_u32;
                }
                while (carry != 0) {
                    d[nlimbs] = @intCast(carry % base_u32);
                    nlimbs += 1;
                    carry /= base_u32;
                }
                rem -= @intCast(chunk);
            }
        }

        var top = d[nlimbs - 1];
        var tbuf: [12]u8 = undefined;
        var tn: usize = 0;
        while (true) {
            tbuf[tn] = @as(u8, @intCast(top % 10)) + '0';
            tn += 1;
            top /= 10;
            if (top == 0) break;
        }
        var ti: usize = tn;
        while (ti > 0) {
            ti -= 1;
            raw[@intCast(n_raw)] = tbuf[ti];
            n_raw += 1;
        }
        if (nlimbs >= 2) {
            var lk: usize = nlimbs - 1;
            while (lk > 0) {
                lk -= 1;
                var v = d[lk];
                var di: usize = 9;
                while (di > 0) {
                    di -= 1;
                    tbuf[di] = @as(u8, @intCast(v % 10)) + '0';
                    v /= 10;
                }
                for (0..9) |di2| {
                    raw[@intCast(n_raw)] = tbuf[di2];
                    n_raw += 1;
                }
            }
        }
        exp10 = if (e2 < 0) (n_raw - 1 + e2) else (n_raw - 1);
    }

    var use_sci = (spec == 'e' or spec == 'E');
    const strip_zeros = (spec == 'g' or spec == 'G');
    var frac_prec: i32 = prec;
    if (strip_zeros) {
        const p: i32 = if (prec == 0) 1 else prec;
        fmtRoundDigits(&raw, &n_raw, p, &exp10);
        if (raw[0] != '0' and (exp10 < -4 or exp10 >= p)) {
            use_sci = true;
            frac_prec = p - 1;
        } else {
            use_sci = false;
            frac_prec = if (raw[0] != '0') (p - 1 - exp10) else (p - 1);
            if (frac_prec < 0) frac_prec = 0;
        }
    } else if (use_sci) {
        fmtRoundDigits(&raw, &n_raw, prec + 1, &exp10);
    } else {
        fmtRoundDigits(&raw, &n_raw, exp10 + 1 + prec, &exp10);
    }

    while (n_raw > 1 and raw[@intCast(n_raw - 1)] == '0') {
        n_raw -= 1;
    }

    var frac_len: i32 = frac_prec;
    if (strip_zeros) {
        if (raw[0] == '0') {
            frac_len = 0;
        } else if (use_sci) {
            const needed = n_raw - 1;
            frac_len = if (needed < frac_prec) needed else frac_prec;
        } else {
            var needed = n_raw - 1 - exp10;
            if (needed < 0) needed = 0;
            frac_len = if (needed < frac_prec) needed else frac_prec;
        }
    }

    var ebuf: [16]u8 = undefined;
    var elen: i32 = 0;
    var int_len: i32 = 1;
    if (use_sci) {
        ebuf[@intCast(elen)] = if (spec == 'E' or spec == 'G') 'E' else 'e';
        elen += 1;
        ebuf[@intCast(elen)] = if (exp10 < 0) '-' else '+';
        elen += 1;
        const ae: i32 = if (exp10 < 0) -exp10 else exp10;
        if (ae >= 100) {
            ebuf[@intCast(elen)] = @as(u8, @intCast(@divTrunc(ae, 100))) + '0';
            elen += 1;
            ebuf[@intCast(elen)] = @as(u8, @intCast(@rem(@divTrunc(ae, 10), 10))) + '0';
            elen += 1;
            ebuf[@intCast(elen)] = @as(u8, @intCast(@rem(ae, 10))) + '0';
            elen += 1;
        } else {
            ebuf[@intCast(elen)] = @as(u8, @intCast(@divTrunc(ae, 10))) + '0';
            elen += 1;
            ebuf[@intCast(elen)] = @as(u8, @intCast(@rem(ae, 10))) + '0';
            elen += 1;
        }
    } else {
        int_len = if (exp10 >= 0) (exp10 + 1) else 1;
    }

    const body: i32 = int_len + (if (frac_len > 0) (1 + frac_len) else 0) + elen;
    const total: i32 = body + @as(i32, if (neg) 1 else 0);
    const pad: i32 = if (width > total) width - total else 0;

    var pk: i32 = 0;
    while (pk < pad) : (pk += 1) putc(out_buf, &pos, ' ');
    if (neg) putc(out_buf, &pos, '-');

    if (use_sci) {
        putc(out_buf, &pos, raw[0]);
        if (frac_len > 0) {
            putc(out_buf, &pos, '.');
            var fi: i32 = 0;
            while (fi < frac_len) : (fi += 1) {
                const idx = fi + 1;
                putc(out_buf, &pos, if (idx < n_raw) raw[@intCast(idx)] else '0');
            }
        }
        var ei: i32 = 0;
        while (ei < elen) : (ei += 1) putc(out_buf, &pos, ebuf[@intCast(ei)]);
    } else {
        if (exp10 >= 0) {
            var ii: i32 = 0;
            while (ii < int_len) : (ii += 1) {
                putc(out_buf, &pos, if (ii < n_raw) raw[@intCast(ii)] else '0');
            }
        } else {
            putc(out_buf, &pos, '0');
        }
        if (frac_len > 0) {
            putc(out_buf, &pos, '.');
            var fj: i32 = 0;
            while (fj < frac_len) : (fj += 1) {
                const idx = exp10 + 1 + fj;
                putc(out_buf, &pos, if (idx >= 0 and idx < n_raw) raw[@intCast(idx)] else '0');
            }
        }
    }
    return out_buf[0..@min(pos, out_buf.len)];
}

// ============================================================================
// 2. String & CLI Flag Parsing Utilities
// ============================================================================

inline fn imgLower(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn imgStreqCi(a: []const u8, b: []const u8) bool {
    return fs.asciiEqlIgnoreCase(a, b);
}

fn imgEndsWithCi(s: []const u8, suffix: []const u8) bool {
    return fs.endsWithIgnoreCase(s, suffix);
}

fn imgParseI32(s: []const u8, out: *i32) bool {
    if (s.len == 0) return false;
    const v = std.fmt.parseInt(i64, s, 10) catch return false;
    if (v < std.math.minInt(i32) or v > std.math.maxInt(i32)) return false;
    out.* = @intCast(v);
    return true;
}

fn imgParseF32(s: []const u8, out: *f32) bool {
    if (s.len == 0) return false;
    // Reject leading/trailing whitespace so it matches strict parser
    if (s[0] == ' ' or s[0] == '\t' or s[s.len - 1] == ' ' or s[s.len - 1] == '\t') return false;
    const v = std.fmt.parseFloat(f64, s) catch return false;
    out.* = @floatCast(v);
    return true;
}

fn imgParseCsvI32(s: []const u8, out: []i32) bool {
    if (s.len == 0) return false;
    var rest = s;
    for (0..out.len) |idx| {
        const comma = std.mem.indexOfScalar(u8, rest, ',');
        const tok = if (comma) |ci| rest[0..ci] else rest;
        if (tok.len == 0 or !imgParseI32(tok, &out[idx])) return false;
        if (idx + 1 < out.len) {
            if (comma == null) return false;
            rest = rest[comma.? + 1 ..];
        } else {
            if (comma != null) return false;
        }
    }
    return true;
}

fn imgParseCsvF32(s: []const u8, out: []f32) bool {
    if (s.len == 0) return false;
    var rest = s;
    for (0..out.len) |idx| {
        const comma = std.mem.indexOfScalar(u8, rest, ',');
        const tok = if (comma) |ci| rest[0..ci] else rest;
        if (tok.len == 0 or !imgParseF32(tok, &out[idx])) return false;
        if (idx + 1 < out.len) {
            if (comma == null) return false;
            rest = rest[comma.? + 1 ..];
        } else {
            if (comma != null) return false;
        }
    }
    return true;
}

/// Generic CLI flag matching: supports -name, --name, -name=val, --name=val (case-insensitive).
fn matchFlagName(arg: []const u8, name: []const u8, eq_val: *?[]const u8) bool {
    if (arg.len < 2 or arg[0] != '-') return false;
    var p = arg[1..];
    if (p.len > 0 and p[0] == '-') p = p[1..];
    if (p.len < name.len) return false;
    for (0..name.len) |idx| {
        if (imgLower(p[idx]) != imgLower(name[idx])) return false;
    }
    if (p.len == name.len) {
        eq_val.* = null;
        return true;
    }
    if (p[name.len] == '=') {
        eq_val.* = p[name.len + 1 ..];
        return true;
    }
    return false;
}

fn parseBoolFlag(idx: *usize, argv: []const []const u8, name: []const u8, out: *bool, err: *bool) bool {
    var eq: ?[]const u8 = null;
    if (!matchFlagName(argv[idx.*], name, &eq)) return false;
    if (eq == null) {
        out.* = true;
        return true;
    }
    const v = eq.?;
    if (imgStreqCi(v, "true") or std.mem.eql(u8, v, "1") or imgStreqCi(v, "yes")) {
        out.* = true;
        return true;
    }
    if (imgStreqCi(v, "false") or std.mem.eql(u8, v, "0") or imgStreqCi(v, "no")) {
        out.* = false;
        return true;
    }
    eprint("imgtool: invalid boolean value \"{s}\" for --{s}\n", .{ v, name });
    err.* = true;
    return true;
}

fn parseStrFlag(idx: *usize, argv: []const []const u8, name: []const u8, out: *?[]const u8, err: *bool) bool {
    var eq: ?[]const u8 = null;
    if (!matchFlagName(argv[idx.*], name, &eq)) return false;
    if (eq) |v| {
        out.* = v;
        return true;
    }
    if (idx.* + 1 >= argv.len) {
        eprint("imgtool: missing value after --{s}\n", .{name});
        err.* = true;
        return true;
    }
    idx.* += 1;
    out.* = argv[idx.*];
    return true;
}

fn parseI32Flag(idx: *usize, argv: []const []const u8, name: []const u8, out: *i32, err: *bool) bool {
    var val: ?[]const u8 = null;
    if (!parseStrFlag(idx, argv, name, &val, err)) return false;
    if (err.*) return true;
    if (!imgParseI32(val.?, out)) {
        eprint("imgtool: invalid integer \"{s}\" for --{s}\n", .{ val.?, name });
        err.* = true;
    }
    return true;
}

fn parseF32Flag(idx: *usize, argv: []const []const u8, name: []const u8, out: *f32, err: *bool) bool {
    var val: ?[]const u8 = null;
    if (!parseStrFlag(idx, argv, name, &val, err)) return false;
    if (err.*) return true;
    if (!imgParseF32(val.?, out)) {
        eprint("imgtool: invalid float \"{s}\" for --{s}\n", .{ val.?, name });
        err.* = true;
    }
    return true;
}

// ============================================================================
// 3. Directory Prefix Matching via std.Io.Dir (Zero-CRT cross-platform)
// ============================================================================

const StrList = struct {
    items: std.ArrayList([]u8) = .empty,

    fn deinit(self: *StrList, allocator: std.mem.Allocator) void {
        for (self.items.items) |s| allocator.free(s);
        self.items.deinit(allocator);
    }

    fn pushDupe(self: *StrList, allocator: std.mem.Allocator, s: []const u8) !void {
        const dup = try allocator.dupe(u8, s);
        errdefer allocator.free(dup);
        try self.items.append(allocator, dup);
    }

    fn sortLex(self: *StrList) void {
        const slice = self.items.items;
        const n = slice.len;
        var gap = n / 2;
        while (gap > 0) : (gap /= 2) {
            var idx = gap;
            while (idx < n) : (idx += 1) {
                const tmp = slice[idx];
                var j = idx;
                while (j >= gap and std.mem.order(u8, slice[j - gap], tmp) == .gt) {
                    slice[j] = slice[j - gap];
                    j -= gap;
                }
                slice[j] = tmp;
            }
        }
    }
};

fn imgMatchingFilenames(allocator: std.mem.Allocator, base_prefix: []const u8, out: *StrList) bool {
    out.* = .{};
    if (base_prefix.len == 0) return false;

    var slash_pos: ?usize = null;
    for (base_prefix, 0..) |ch, pos| {
        if (ch == '/' or ch == '\\') slash_pos = pos;
    }

    var dir_path: []const u8 = ".";
    var file_prefix: []const u8 = base_prefix;
    var has_dir = false;
    if (slash_pos) |sp| {
        has_dir = true;
        dir_path = if (sp == 0) "/" else base_prefix[0..sp];
        file_prefix = base_prefix[sp + 1 ..];
    }

    const io = fs.defaultIo();
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return false;
    defer dir.close(io);

    var it = dir.iterate();
    while (true) {
        const maybe_entry = it.next(io) catch {
            out.deinit(allocator);
            return false;
        };
        const entry = maybe_entry orelse break;
        if (entry.kind == .directory) continue;
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        if (!std.mem.startsWith(u8, entry.name, file_prefix)) continue;

        if (has_dir) {
            const need_slash = dir_path.len > 0 and dir_path[dir_path.len - 1] != '/' and dir_path[dir_path.len - 1] != '\\';
            const total = dir_path.len + @as(usize, if (need_slash) 1 else 0) + entry.name.len;
            const full = allocator.alloc(u8, total) catch {
                out.deinit(allocator);
                return false;
            };
            @memcpy(full[0..dir_path.len], dir_path);
            var off = dir_path.len;
            if (need_slash) {
                full[off] = '/';
                off += 1;
            }
            @memcpy(full[off..][0..entry.name.len], entry.name);
            out.items.append(allocator, full) catch {
                allocator.free(full);
                out.deinit(allocator);
                return false;
            };
        } else {
            out.pushDupe(allocator, entry.name) catch {
                out.deinit(allocator);
                return false;
            };
        }
    }

    out.sortLex();
    return true;
}

// ============================================================================
// 4. Lightweight ColorSpace Registry & Spectral Math (no 38MB rgb2spec blobs!)
// ============================================================================

const ImgCS = struct {
    id: ImgColorSpace = .srgb,
    name: []const u8 = "sRGB",
    r: Vec2 = Vec2.init(0, 0),
    g: Vec2 = Vec2.init(0, 0),
    b: Vec2 = Vec2.init(0, 0),
    w: Vec2 = Vec2.init(0, 0),
    xyz_from_rgb: Mat3 = Mat3.identity(),
    rgb_from_xyz: Mat3 = Mat3.identity(),
    illuminant_id: i32 = -1,
};

var g_img_cs_ready: bool = false;
var g_img_cs: [4]ImgCS = undefined;

fn imgCsBuildFromPrimaries(cs: *ImgCS, id: ImgColorSpace, name: []const u8, r: Vec2, g: Vec2, b: Vec2, w: Vec2) void {
    cs.id = id;
    cs.name = name;
    cs.r = r;
    cs.g = g;
    cs.b = b;
    cs.w = w;
    cs.illuminant_id = -1;

    const W = spectrum.xyToXyz(w, 1.0);
    const R = spectrum.xyToXyz(r, 1.0);
    const G = spectrum.xyToXyz(g, 1.0);
    const B = spectrum.xyToXyz(b, 1.0);

    const rgb_mat = Mat3{ .m = .{
        .{ R.x, G.x, B.x },
        .{ R.y, G.y, B.y },
        .{ R.z, G.z, B.z },
    } };
    const rgb_inv = rgb_mat.inverse() orelse {
        cs.xyz_from_rgb = Mat3.identity();
        cs.rgb_from_xyz = Mat3.identity();
        return;
    };
    const C = rgb_inv.mulVec(W);
    const diag = Mat3{ .m = .{
        .{ C.x, 0.0, 0.0 },
        .{ 0.0, C.y, 0.0 },
        .{ 0.0, 0.0, C.z },
    } };
    cs.xyz_from_rgb = Mat3.mul(rgb_mat, diag);
    cs.rgb_from_xyz = cs.xyz_from_rgb.inverse() orelse Mat3.identity();
}

fn imgCsInitNamed(cs: *ImgCS, id: ImgColorSpace, name: []const u8, r: Vec2, g: Vec2, b: Vec2, illum_name: []const u8) void {
    const iid = spec_data.findNamedSpectrumId(illum_name) orelse -1;
    var wx: f64 = 0.0;
    var wy: f64 = 0.0;
    var wz: f64 = 0.0;
    for (0..spectrum.n_cie_samples) |k| {
        const lam: Float = spectrum.lambda_min + @as(Float, @floatFromInt(k));
        const iv: f64 = @floatCast(spectrum.namedSpectrumEval(iid, lam));
        wx += iv * @as(f64, @floatCast(spec_data.spec_CIE_X[k]));
        wy += iv * @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
        wz += iv * @as(f64, @floatCast(spec_data.spec_CIE_Z[k]));
    }
    const y_int: f64 = @floatCast(spectrum.cie_y_integral);
    const W = Vec3.init(@floatCast(wx / y_int), @floatCast(wy / y_int), @floatCast(wz / y_int));
    imgCsBuildFromPrimaries(cs, id, name, r, g, b, spectrum.xyzToXy(W));
    cs.illuminant_id = iid;
}

fn imgEnsureColorSpaces() void {
    if (g_img_cs_ready) return;
    imgCsInitNamed(&g_img_cs[0], .srgb, "sRGB", Vec2.init(0.64, 0.33), Vec2.init(0.30, 0.60), Vec2.init(0.15, 0.06), "stdillum-D65");
    imgCsInitNamed(&g_img_cs[1], .dci_p3, "DCI-P3", Vec2.init(0.68, 0.32), Vec2.init(0.265, 0.690), Vec2.init(0.15, 0.06), "stdillum-D65");
    imgCsInitNamed(&g_img_cs[2], .rec2020, "rec2020", Vec2.init(0.708, 0.292), Vec2.init(0.170, 0.797), Vec2.init(0.131, 0.046), "stdillum-D65");
    imgCsInitNamed(&g_img_cs[3], .aces2065_1, "ACES", Vec2.init(0.7347, 0.2653), Vec2.init(0.0, 1.0), Vec2.init(0.0001, -0.077), "illum-acesD60");
    g_img_cs_ready = true;
}

fn imgCsGet(id: ImgColorSpace) *const ImgCS {
    imgEnsureColorSpaces();
    const idx: usize = @intFromEnum(id);
    return &g_img_cs[if (idx < 4) idx else 0];
}

fn imgCsFindStrict(name: []const u8, out_id: ?*ImgColorSpace) ?*const ImgCS {
    imgEnsureColorSpaces();
    if (imgStreqCi(name, "srgb")) {
        if (out_id) |p| p.* = .srgb;
        return &g_img_cs[0];
    }
    if (imgStreqCi(name, "dci-p3") or imgStreqCi(name, "dcip3")) {
        if (out_id) |p| p.* = .dci_p3;
        return &g_img_cs[1];
    }
    if (imgStreqCi(name, "rec2020")) {
        if (out_id) |p| p.* = .rec2020;
        return &g_img_cs[2];
    }
    if (imgStreqCi(name, "aces2065-1") or imgStreqCi(name, "aces")) {
        if (out_id) |p| p.* = .aces2065_1;
        return &g_img_cs[3];
    }
    return null;
}

fn imgCsToChroma8(cs: *const ImgCS) [8]f32 {
    return .{
        toF32(cs.r.x), toF32(cs.r.y),
        toF32(cs.g.x), toF32(cs.g.y),
        toF32(cs.b.x), toF32(cs.b.y),
        toF32(cs.w.x), toF32(cs.w.y),
    };
}

fn imgChromaNear(a: f32, b: f32) bool {
    if (a == b) return true;
    const ab = math.fabsf(b);
    if (ab < 1e-6) return math.fabsf(a - b) < 1e-3;
    return math.fabsf((a - b) / b) < 1e-3;
}

fn imgChroma8Match(a: *const [8]f32, b: *const [8]f32) bool {
    for (0..8) |idx| {
        if (!imgChromaNear(a[idx], b[idx])) return false;
    }
    return true;
}

fn imgDetectStdColorSpace(c: *const [8]f32, out_id: *ImgColorSpace) bool {
    imgEnsureColorSpaces();
    const ids = [4]ImgColorSpace{ .srgb, .dci_p3, .rec2020, .aces2065_1 };
    for (0..4) |k| {
        const ref = imgCsToChroma8(&g_img_cs[k]);
        if (imgChroma8Match(c, &ref)) {
            out_id.* = ids[k];
            return true;
        }
    }
    return false;
}

/// Exact pbrt-v4 ConvertRGBColorSpace (NO Bradford adaptation!).
fn imgConvertCsMat(from: *const ImgCS, to: *const ImgCS) Mat3 {
    if (from == to) return Mat3.identity();
    const ca = imgCsToChroma8(from);
    const cb = imgCsToChroma8(to);
    if (imgChroma8Match(&ca, &cb)) return Mat3.identity();
    return Mat3.mul(to.rgb_from_xyz, from.xyz_from_rgb);
}

fn imgFindNamedSpectrumCi(name: []const u8) i32 {
    for (spec_data.named_spectra, 0..) |entry, idx| {
        if (imgStreqCi(name, entry.name)) return @intCast(idx);
    }
    return -1;
}

fn imgNamedSpectrumToXyz(spec_id: i32) Vec3 {
    var sx: f64 = 0.0;
    var sy: f64 = 0.0;
    var sz: f64 = 0.0;
    for (0..spectrum.n_cie_samples) |k| {
        const lam: Float = spectrum.lambda_min + @as(Float, @floatFromInt(k));
        const v: f64 = @floatCast(spectrum.namedSpectrumEval(spec_id, lam));
        sx += v * @as(f64, @floatCast(spec_data.spec_CIE_X[k]));
        sy += v * @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
        sz += v * @as(f64, @floatCast(spec_data.spec_CIE_Z[k]));
    }
    const y_int: f64 = @floatCast(spectrum.cie_y_integral);
    return Vec3.init(@floatCast(sx / y_int), @floatCast(sy / y_int), @floatCast(sz / y_int));
}

fn imgDaylightDToXyz(temperature: f32) Vec3 {
    var sx: f64 = 0.0;
    var sy: f64 = 0.0;
    var sz: f64 = 0.0;
    for (0..spectrum.n_cie_samples) |k| {
        const lam: Float = spectrum.lambda_min + @as(Float, @floatFromInt(k));
        const v: f64 = @floatCast(spectrum.cieDSpectrum(toFloat(temperature), lam));
        sx += v * @as(f64, @floatCast(spec_data.spec_CIE_X[k]));
        sy += v * @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
        sz += v * @as(f64, @floatCast(spec_data.spec_CIE_Z[k]));
    }
    const y_int: f64 = @floatCast(spectrum.cie_y_integral);
    return Vec3.init(@floatCast(sx / y_int), @floatCast(sy / y_int), @floatCast(sz / y_int));
}

/// Exact pbrt-v4 PiecewiseLinearSpectrum::operator()(lambda) (returns 0 outside [lam[0], lam[n-1]]).
fn imgPwlToXyzZeroOutside(lam: []const f32, val: []const f32) Vec3 {
    var sx: f64 = 0.0;
    var sy: f64 = 0.0;
    var sz: f64 = 0.0;
    const lmin = lam[0];
    const lmax = lam[lam.len - 1];
    for (0..spectrum.n_cie_samples) |k| {
        const w: f32 = 360.0 + @as(f32, @floatFromInt(k));
        if (w < lmin or w > lmax) continue;
        const o = findIntervalF32(lam, w);
        const t = (w - lam[o]) / (lam[o + 1] - lam[o]);
        const v: f64 = @floatCast(f32Lerp(t, val[o], val[o + 1]));
        sx += v * @as(f64, @floatCast(spec_data.spec_CIE_X[k]));
        sy += v * @as(f64, @floatCast(spec_data.spec_CIE_Y[k]));
        sz += v * @as(f64, @floatCast(spec_data.spec_CIE_Z[k]));
    }
    const y_int: f64 = @floatCast(spectrum.cie_y_integral);
    return Vec3.init(@floatCast(sx / y_int), @floatCast(sy / y_int), @floatCast(sz / y_int));
}

// ============================================================================
// 5. Unified Image + Rich Metadata (ImgDoc), EXR Peek/Write & Radiance HDR Writer
// ============================================================================

const IMG_MAX_CH: usize = 64;
const IMG_MAX_STRS: usize = 32;
const IMG_MAX_SVEC: usize = 32;
const IMG_MAX_SV_ELE: usize = 16;

const FixedStr64 = struct {
    buf: [64]u8 = @splat(0),
    len: usize = 0,

    fn set(self: *FixedStr64, s: []const u8) void {
        const n = @min(s.len, self.buf.len);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = n;
    }

    fn slice(self: *const FixedStr64) []const u8 {
        return self.buf[0..self.len];
    }
};

const FixedStr128 = struct {
    buf: [128]u8 = @splat(0),
    len: usize = 0,

    fn set(self: *FixedStr128, s: []const u8) void {
        const n = @min(s.len, self.buf.len);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = n;
    }

    fn slice(self: *const FixedStr128) []const u8 {
        return self.buf[0..self.len];
    }
};

const FixedStr256 = struct {
    buf: [256]u8 = @splat(0),
    len: usize = 0,

    fn set(self: *FixedStr256, s: []const u8) void {
        const n = @min(s.len, self.buf.len);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = n;
    }

    fn slice(self: *const FixedStr256) []const u8 {
        return self.buf[0..self.len];
    }
};

const ImgStrKV = struct {
    key: FixedStr64 = .{},
    val: FixedStr256 = .{},
};

const ImgStrVecKV = struct {
    key: FixedStr64 = .{},
    vals: [IMG_MAX_SV_ELE]FixedStr128 = @splat(.{}),
    count: usize = 0,
};

const ImgMeta = struct {
    has_colorspace: bool = false,
    custom_colorspace: bool = false,
    cs_id: ImgColorSpace = .srgb,
    chroma: [8]f32 = @splat(0),
    has_full_res: bool = false,
    full_w: i32 = 0,
    full_h: i32 = 0,
    has_pixel_bounds: bool = false,
    pb_x0: i32 = 0,
    pb_y0: i32 = 0,
    pb_x1: i32 = 0,
    pb_y1: i32 = 0,
    has_render_time: bool = false,
    render_time_sec: f32 = 0.0,
    has_spp: bool = false,
    spp: i32 = 0,
    has_mse: bool = false,
    mse: f32 = 0.0,
    has_cam_from_world: bool = false,
    cam_from_world: [16]f32 = @splat(0),
    has_ndc_from_world: bool = false,
    ndc_from_world: [16]f32 = @splat(0),
    ch_names: [IMG_MAX_CH]FixedStr64 = @splat(.{}),
    n_ch_names: usize = 0,
    strings: [IMG_MAX_STRS]ImgStrKV = @splat(.{}),
    n_strings: usize = 0,
    strvecs: [IMG_MAX_SVEC]ImgStrVecKV = @splat(.{}),
    n_strvecs: usize = 0,

    fn setDefaultChannels(self: *ImgMeta, nc: i32) void {
        const ncu: usize = @intCast(@min(nc, @as(i32, @intCast(IMG_MAX_CH))));
        self.n_ch_names = ncu;
        if (nc == 1) {
            self.ch_names[0].set("Y");
        } else if (nc == 2) {
            self.ch_names[0].set("Y");
            self.ch_names[1].set("A");
        } else if (nc == 3) {
            self.ch_names[0].set("R");
            self.ch_names[1].set("G");
            self.ch_names[2].set("B");
        } else if (nc == 4) {
            self.ch_names[0].set("R");
            self.ch_names[1].set("G");
            self.ch_names[2].set("B");
            self.ch_names[3].set("A");
        } else {
            for (0..ncu) |c| {
                var tmp: [32]u8 = undefined;
                const s = std.fmt.bufPrint(&tmp, "ch{d}", .{c}) catch "ch";
                self.ch_names[c].set(s);
            }
        }
    }

    fn resolveCs(self: *const ImgMeta, out: *ImgCS) void {
        if (self.has_colorspace) {
            if (self.custom_colorspace) {
                imgCsBuildFromPrimaries(
                    out,
                    .srgb,
                    "custom",
                    Vec2.init(toFloat(self.chroma[0]), toFloat(self.chroma[1])),
                    Vec2.init(toFloat(self.chroma[2]), toFloat(self.chroma[3])),
                    Vec2.init(toFloat(self.chroma[4]), toFloat(self.chroma[5])),
                    Vec2.init(toFloat(self.chroma[6]), toFloat(self.chroma[7])),
                );
                return;
            }
            out.* = imgCsGet(self.cs_id).*;
            return;
        }
        out.* = imgCsGet(.srgb).*;
    }

    fn setStdCs(self: *ImgMeta, id: ImgColorSpace) void {
        self.has_colorspace = true;
        self.custom_colorspace = false;
        self.cs_id = id;
        self.chroma = imgCsToChroma8(imgCsGet(id));
    }

    fn addStrVec1(self: *ImgMeta, key: []const u8, val: []const u8) void {
        if (self.n_strvecs >= IMG_MAX_SVEC) return;
        var kv = &self.strvecs[self.n_strvecs];
        self.n_strvecs += 1;
        kv.key.set(key);
        kv.vals[0].set(val);
        kv.count = 1;
    }

    fn hasStdNames(self: *const ImgMeta, nc: i32) bool {
        if (self.n_ch_names != @as(usize, @intCast(nc))) return true;
        if (nc == 1) return std.mem.eql(u8, self.ch_names[0].slice(), "Y");
        if (nc == 2) return std.mem.eql(u8, self.ch_names[0].slice(), "Y") and std.mem.eql(u8, self.ch_names[1].slice(), "A");
        if (nc == 3) return std.mem.eql(u8, self.ch_names[0].slice(), "R") and std.mem.eql(u8, self.ch_names[1].slice(), "G") and std.mem.eql(u8, self.ch_names[2].slice(), "B");
        if (nc == 4) return std.mem.eql(u8, self.ch_names[0].slice(), "R") and std.mem.eql(u8, self.ch_names[1].slice(), "G") and std.mem.eql(u8, self.ch_names[2].slice(), "B") and std.mem.eql(u8, self.ch_names[3].slice(), "A");
        return false;
    }
};

const ImgDoc = struct {
    img: Image = .{},
    meta: ImgMeta = .{},

    fn deinit(self: *ImgDoc, allocator: std.mem.Allocator) void {
        self.img.deinit(allocator);
        self.meta = .{};
    }
};

inline fn rdU32(p: []const u8) u32 {
    return std.mem.readInt(u32, p[0..4], .little);
}
inline fn rdI32(p: []const u8) i32 {
    return std.mem.readInt(i32, p[0..4], .little);
}
inline fn rdF32(p: []const u8) f32 {
    return @bitCast(rdU32(p));
}

fn findNull(p: []const u8) ?usize {
    return std.mem.indexOfScalar(u8, p, 0);
}

fn imgPeekExrMeta(data: []const u8, img_nc: i32, m: *ImgMeta) void {
    if (data.len < 10) return;
    var pos: usize = 8;
    var raw_names: [IMG_MAX_CH]FixedStr64 = @splat(.{});
    var n_raw: usize = 0;

    while (pos < data.len) {
        if (data[pos] == 0) {
            pos += 1;
            break;
        }
        const nlen = findNull(data[pos..]) orelse break;
        if (nlen == 0) break;
        const aname = data[pos .. pos + nlen];
        pos += nlen + 1;
        if (pos >= data.len) break;

        const tlen = findNull(data[pos..]) orelse break;
        if (tlen == 0) break;
        const atype = data[pos .. pos + tlen];
        pos += tlen + 1;
        if (pos + 4 > data.len) break;

        const asz: usize = @intCast(rdU32(data[pos..]));
        pos += 4;
        if (asz > data.len - pos) break;
        const aval = data[pos .. pos + asz];

        if (std.mem.eql(u8, aname, "channels") and std.mem.eql(u8, atype, "chlist")) {
            var cp: usize = 0;
            while (cp < asz and aval[cp] != 0) {
                const cl = findNull(aval[cp..]) orelse break;
                if (cl == 0 or cp + cl + 1 + 16 > asz) break;
                if (n_raw < IMG_MAX_CH) {
                    raw_names[n_raw].set(aval[cp .. cp + cl]);
                    n_raw += 1;
                }
                cp += cl + 1 + 16;
            }
        } else if (std.mem.eql(u8, aname, "dataWindow") and asz == 16) {
            m.has_pixel_bounds = true;
            m.pb_x0 = rdI32(aval[0..4]);
            m.pb_y0 = rdI32(aval[4..8]);
            m.pb_x1 = rdI32(aval[8..12]) + 1;
            m.pb_y1 = rdI32(aval[12..16]) + 1;
        } else if (std.mem.eql(u8, aname, "displayWindow") and asz == 16) {
            m.has_full_res = true;
            const x0 = rdI32(aval[0..4]);
            const y0 = rdI32(aval[4..8]);
            const x1 = rdI32(aval[8..12]);
            const y1 = rdI32(aval[12..16]);
            m.full_w = x1 - x0 + 1;
            m.full_h = y1 - y0 + 1;
        } else if (std.mem.eql(u8, aname, "chromaticities") and asz == 32) {
            m.has_colorspace = true;
            for (0..8) |k| m.chroma[k] = rdF32(aval[k * 4 ..]);
            var det: ImgColorSpace = .srgb;
            if (imgDetectStdColorSpace(&m.chroma, &det)) {
                m.custom_colorspace = false;
                m.cs_id = det;
            } else {
                m.custom_colorspace = true;
                m.cs_id = .srgb;
            }
        } else if (std.mem.eql(u8, aname, "renderTimeSeconds") and asz == 4) {
            m.has_render_time = true;
            m.render_time_sec = rdF32(aval[0..4]);
        } else if (std.mem.eql(u8, aname, "samplesPerPixel") and asz == 4) {
            m.has_spp = true;
            m.spp = rdI32(aval[0..4]);
        } else if (std.mem.eql(u8, aname, "MSE") and asz == 4) {
            m.has_mse = true;
            m.mse = rdF32(aval[0..4]);
        } else if (std.mem.eql(u8, aname, "worldToCamera") and asz == 64) {
            m.has_cam_from_world = true;
            for (0..16) |k| m.cam_from_world[k] = rdF32(aval[k * 4 ..]);
        } else if (std.mem.eql(u8, aname, "worldToNDC") and asz == 64) {
            m.has_ndc_from_world = true;
            for (0..16) |k| m.ndc_from_world[k] = rdF32(aval[k * 4 ..]);
        } else if (std.mem.eql(u8, atype, "string") and m.n_strings < IMG_MAX_STRS) {
            if (!std.mem.eql(u8, aname, "name") and !std.mem.eql(u8, aname, "type")) {
                var kv = &m.strings[m.n_strings];
                m.n_strings += 1;
                kv.key.set(aname);
                kv.val.set(aval);
            }
        } else if (std.mem.eql(u8, atype, "stringvector") and m.n_strvecs < IMG_MAX_SVEC) {
            var kv = &m.strvecs[m.n_strvecs];
            m.n_strvecs += 1;
            kv.key.set(aname);
            kv.count = 0;
            var sp: usize = 0;
            while (sp + 4 <= asz and kv.count < IMG_MAX_SV_ELE) {
                const slen: usize = @intCast(rdU32(aval[sp..]));
                sp += 4;
                if (slen > asz - sp) break;
                kv.vals[kv.count].set(aval[sp .. sp + slen]);
                kv.count += 1;
                sp += slen;
            }
        }

        pos += asz;
    }

    // Reconstruct exact channel name ordering matching codec.img_exr.readMem() (case-sensitive!)
    var idx_r: ?usize = null;
    var idx_g: ?usize = null;
    var idx_b: ?usize = null;
    var idx_a: ?usize = null;
    var idx_y: ?usize = null;
    var idx_ry: ?usize = null;
    var idx_by: ?usize = null;
    for (0..n_raw) |idx| {
        const rn = raw_names[idx].slice();
        if (std.mem.eql(u8, rn, "R")) idx_r = idx else if (std.mem.eql(u8, rn, "G")) idx_g = idx else if (std.mem.eql(u8, rn, "B")) idx_b = idx else if (std.mem.eql(u8, rn, "A")) idx_a = idx else if (std.mem.eql(u8, rn, "Y")) idx_y = idx else if (std.mem.eql(u8, rn, "RY")) idx_ry = idx else if (std.mem.eql(u8, rn, "BY")) idx_by = idx;
    }

    if (idx_r != null and idx_g != null and idx_b != null) {
        var out_c: usize = 0;
        m.ch_names[out_c].set("R");
        out_c += 1;
        m.ch_names[out_c].set("G");
        out_c += 1;
        m.ch_names[out_c].set("B");
        out_c += 1;
        if (idx_a != null and out_c < IMG_MAX_CH) {
            m.ch_names[out_c].set("A");
            out_c += 1;
        }
        for (0..n_raw) |idx| {
            if (out_c >= IMG_MAX_CH) break;
            if (idx == idx_r.? or idx == idx_g.? or idx == idx_b.? or (idx_a != null and idx == idx_a.?)) continue;
            m.ch_names[out_c].set(raw_names[idx].slice());
            out_c += 1;
        }
        m.n_ch_names = out_c;
    } else if (idx_y != null and idx_ry != null and idx_by != null) {
        var out_c: usize = 0;
        m.ch_names[out_c].set("R");
        out_c += 1;
        m.ch_names[out_c].set("G");
        out_c += 1;
        m.ch_names[out_c].set("B");
        out_c += 1;
        if (idx_a != null) {
            m.ch_names[out_c].set("A");
            out_c += 1;
        }
        m.n_ch_names = out_c;
    } else if (n_raw == @as(usize, @intCast(img_nc))) {
        for (0..n_raw) |idx| m.ch_names[idx] = raw_names[idx];
        m.n_ch_names = n_raw;
    }
}

fn imgdocRead(allocator: std.mem.Allocator, path: []const u8, doc: *ImgDoc) bool {
    doc.* = .{};
    doc.img = codec.readImage(allocator, path, .auto, 1.0) catch return false;
    doc.meta.setDefaultChannels(doc.img.n_channels);

    if (fs.MappedFile.open(allocator, path)) |mf_val| {
        var mf = mf_val;
        defer mf.close();
        const data = mf.data;
        if (data.len >= 4) {
            if (data[0] == 0x76 and data[1] == 0x2F and data[2] == 0x31 and data[3] == 0x01) {
                imgPeekExrMeta(data, doc.img.n_channels, &doc.meta);
            } else if ((data.len >= 8 and data[0] == 0x89 and data[1] == 'P' and data[2] == 'N' and data[3] == 'G') or
                std.mem.eql(u8, data[0..4], "qoif") or
                imgEndsWithCi(path, ".tga"))
            {
                doc.meta.setStdCs(.srgb);
            }
        }
    } else |_| {}

    if (doc.meta.n_ch_names != @as(usize, @intCast(doc.img.n_channels))) {
        doc.meta.setDefaultChannels(doc.img.n_channels);
    }
    return true;
}

// ============================================================================
// General OpenEXR Writer (1..64 channels, arbitrary names & full metadata)
// ============================================================================

fn ebPushI32(ob: *std.ArrayList(u8), allocator: std.mem.Allocator, v: i32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(i32, &b, v, .little);
    try ob.appendSlice(allocator, &b);
}

fn ebPushU32(ob: *std.ArrayList(u8), allocator: std.mem.Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try ob.appendSlice(allocator, &b);
}

fn ebPushF32(ob: *std.ArrayList(u8), allocator: std.mem.Allocator, v: f32) !void {
    try ebPushU32(ob, allocator, @bitCast(v));
}

fn ebPushAttr(ob: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8, atype: []const u8, val: []const u8) !void {
    try ob.appendSlice(allocator, name);
    try ob.append(allocator, 0);
    try ob.appendSlice(allocator, atype);
    try ob.append(allocator, 0);
    try ebPushU32(ob, allocator, @intCast(val.len));
    if (val.len > 0) try ob.appendSlice(allocator, val);
}

fn imgExrDeinterleavePredict(src: []const u8, tmp: []u8) void {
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
    while (j > 1) {
        j -= 1;
        const diff: u32 = (@as(u32, tmp[j]) -% @as(u32, tmp[j - 1])) +% 128;
        tmp[j] = @truncate(diff);
    }
}

fn imgExrWriteFull(allocator: std.mem.Allocator, path: []const u8, img: *const Image, meta: ?*const ImgMeta, write_half: bool) bool {
    const pixels = img.pixels_f32 orelse return false;
    if (img.width <= 0 or img.height <= 0 or img.n_channels <= 0 or img.n_channels > @as(i32, @intCast(IMG_MAX_CH))) {
        return false;
    }
    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const nc: usize = @intCast(img.n_channels);

    var names: [IMG_MAX_CH]FixedStr64 = @splat(.{});
    var order: [IMG_MAX_CH]usize = @splat(0);
    var def_meta = ImgMeta{};
    def_meta.setDefaultChannels(img.n_channels);
    for (0..nc) |c| {
        if (meta != null and meta.?.n_ch_names == nc and meta.?.ch_names[c].len > 0) {
            names[c] = meta.?.ch_names[c];
        } else {
            names[c] = def_meta.ch_names[c];
        }
        order[c] = c;
    }
    for (1..nc) |idx| {
        const key = order[idx];
        var j: isize = @as(isize, @intCast(idx)) - 1;
        while (j >= 0 and std.mem.order(u8, names[order[@intCast(j)]].slice(), names[key].slice()) == .gt) {
            order[@intCast(j + 1)] = order[@intCast(j)];
            j -= 1;
        }
        order[@intCast(j + 1)] = key;
    }

    const pt: i32 = if (write_half) 1 else 2;
    const bps: usize = if (write_half) 2 else 4;

    var ob: std.ArrayList(u8) = .empty;
    defer ob.deinit(allocator);
    ob.ensureTotalCapacity(allocator, 4096) catch return false;

    ebPushU32(&ob, allocator, 0x01312F76) catch return false;
    ebPushU32(&ob, allocator, 2) catch return false;

    // channels
    {
        var chl: std.ArrayList(u8) = .empty;
        defer chl.deinit(allocator);
        for (0..nc) |c| {
            const nm = names[order[c]].slice();
            chl.appendSlice(allocator, nm) catch return false;
            chl.append(allocator, 0) catch return false;
            ebPushI32(&chl, allocator, pt) catch return false;
            chl.appendSlice(allocator, &[_]u8{ 0, 0, 0, 0 }) catch return false;
            ebPushI32(&chl, allocator, 1) catch return false;
            ebPushI32(&chl, allocator, 1) catch return false;
        }
        chl.append(allocator, 0) catch return false;
        ebPushAttr(&ob, allocator, "channels", "chlist", chl.items) catch return false;
    }

    const comp = [1]u8{3}; // ZIP
    ebPushAttr(&ob, allocator, "compression", "compression", &comp) catch return false;

    var dw = [4]i32{ 0, 0, img.width - 1, img.height - 1 };
    if (meta != null and meta.?.has_pixel_bounds and
        (meta.?.pb_x1 - meta.?.pb_x0) == img.width and (meta.?.pb_y1 - meta.?.pb_y0) == img.height)
    {
        dw[0] = meta.?.pb_x0;
        dw[1] = meta.?.pb_y0;
        dw[2] = meta.?.pb_x1 - 1;
        dw[3] = meta.?.pb_y1 - 1;
    } else if (img.data_x1 > img.data_x0 and img.data_y1 > img.data_y0 and
        (img.data_x1 - img.data_x0) == img.width and (img.data_y1 - img.data_y0) == img.height)
    {
        dw[0] = img.data_x0;
        dw[1] = img.data_y0;
        dw[2] = img.data_x1 - 1;
        dw[3] = img.data_y1 - 1;
    }
    var disp = [4]i32{ 0, 0, img.width - 1, img.height - 1 };
    if (meta != null and meta.?.has_full_res and meta.?.full_w > 0 and meta.?.full_h > 0) {
        disp[2] = meta.?.full_w - 1;
        disp[3] = meta.?.full_h - 1;
    } else if (img.full_w > 0 and img.full_h > 0) {
        disp[2] = img.full_w - 1;
        disp[3] = img.full_h - 1;
    }
    var dw_b: [16]u8 = undefined;
    var disp_b: [16]u8 = undefined;
    for (0..4) |k| {
        std.mem.writeInt(i32, dw_b[k * 4 ..][0..4], dw[k], .little);
        std.mem.writeInt(i32, disp_b[k * 4 ..][0..4], disp[k], .little);
    }
    ebPushAttr(&ob, allocator, "dataWindow", "box2i", &dw_b) catch return false;
    ebPushAttr(&ob, allocator, "displayWindow", "box2i", &disp_b) catch return false;

    const line_order = [1]u8{0};
    ebPushAttr(&ob, allocator, "lineOrder", "lineOrder", &line_order) catch return false;
    var f4: [4]u8 = undefined;
    std.mem.writeInt(u32, &f4, @bitCast(@as(f32, 1.0)), .little);
    ebPushAttr(&ob, allocator, "pixelAspectRatio", "float", &f4) catch return false;
    const swc = [8]u8{ 0, 0, 0, 0, 0, 0, 0, 0 };
    ebPushAttr(&ob, allocator, "screenWindowCenter", "v2f", &swc) catch return false;
    ebPushAttr(&ob, allocator, "screenWindowWidth", "float", &f4) catch return false;

    if (meta) |m| {
        if (m.has_colorspace) {
            const chr = if (m.custom_colorspace) m.chroma else imgCsToChroma8(imgCsGet(m.cs_id));
            var cb: [32]u8 = undefined;
            for (0..8) |k| std.mem.writeInt(u32, cb[k * 4 ..][0..4], @bitCast(chr[k]), .little);
            ebPushAttr(&ob, allocator, "chromaticities", "chromaticities", &cb) catch return false;
        }
        if (m.has_render_time) {
            std.mem.writeInt(u32, &f4, @bitCast(m.render_time_sec), .little);
            ebPushAttr(&ob, allocator, "renderTimeSeconds", "float", &f4) catch return false;
        }
        if (m.has_spp) {
            std.mem.writeInt(i32, &f4, m.spp, .little);
            ebPushAttr(&ob, allocator, "samplesPerPixel", "int", &f4) catch return false;
        }
        if (m.has_mse) {
            std.mem.writeInt(u32, &f4, @bitCast(m.mse), .little);
            ebPushAttr(&ob, allocator, "MSE", "float", &f4) catch return false;
        }
        if (m.has_cam_from_world) {
            var mb: [64]u8 = undefined;
            for (0..16) |k| std.mem.writeInt(u32, mb[k * 4 ..][0..4], @bitCast(m.cam_from_world[k]), .little);
            ebPushAttr(&ob, allocator, "worldToCamera", "m44f", &mb) catch return false;
        }
        if (m.has_ndc_from_world) {
            var mb: [64]u8 = undefined;
            for (0..16) |k| std.mem.writeInt(u32, mb[k * 4 ..][0..4], @bitCast(m.ndc_from_world[k]), .little);
            ebPushAttr(&ob, allocator, "worldToNDC", "m44f", &mb) catch return false;
        }
        for (0..m.n_strings) |idx| {
            const kv = &m.strings[idx];
            ebPushAttr(&ob, allocator, kv.key.slice(), "string", kv.val.slice()) catch return false;
        }
        for (0..m.n_strvecs) |idx| {
            const kv = &m.strvecs[idx];
            var svb: std.ArrayList(u8) = .empty;
            defer svb.deinit(allocator);
            for (0..kv.count) |j| {
                const sv = kv.vals[j].slice();
                ebPushU32(&svb, allocator, @intCast(sv.len)) catch return false;
                svb.appendSlice(allocator, sv) catch return false;
            }
            ebPushAttr(&ob, allocator, kv.key.slice(), "stringvector", svb.items) catch return false;
        }
    }

    ob.append(allocator, 0) catch return false; // end of header

    const LPB: usize = 16;
    const n_chunks: usize = (h + LPB - 1) / LPB;
    const tbl_off = ob.items.len;
    const tbl_slice = ob.addManyAsSlice(allocator, n_chunks * 8) catch return false;
    @memset(tbl_slice, 0);

    const max_raw = LPB * w * nc * bps;
    const raw_blk = allocator.alloc(u8, max_raw) catch return false;
    defer allocator.free(raw_blk);
    const tmp_blk = allocator.alloc(u8, max_raw) catch return false;
    defer allocator.free(tmp_blk);

    for (0..n_chunks) |ci| {
        const y0 = ci * LPB;
        const bh = if (y0 + LPB <= h) LPB else (h - y0);
        const raw_sz = bh * w * nc * bps;

        var rpos: usize = 0;
        for (0..bh) |ly| {
            const srow = pixels[(y0 + ly) * w * nc ..];
            for (0..nc) |c| {
                const sc = order[c];
                if (write_half) {
                    for (0..w) |x| {
                        const hv = types.f32ToHalf(srow[x * nc + sc]);
                        std.mem.writeInt(u16, raw_blk[rpos..][0..2], hv, .little);
                        rpos += 2;
                    }
                } else {
                    for (0..w) |x| {
                        const fv = srow[x * nc + sc];
                        std.mem.writeInt(u32, raw_blk[rpos..][0..4], @bitCast(fv), .little);
                        rpos += 4;
                    }
                }
            }
        }

        imgExrDeinterleavePredict(raw_blk[0..raw_sz], tmp_blk[0..raw_sz]);
        const zbuf_opt: ?[]u8 = codec.deflate.zlibCompress(allocator, tmp_blk[0..raw_sz], 6) catch null;
        defer if (zbuf_opt) |zb| allocator.free(zb);

        const chunk_off: u64 = @intCast(ob.items.len);
        std.mem.writeInt(u64, ob.items[tbl_off + ci * 8 ..][0..8], chunk_off, .little);
        ebPushI32(&ob, allocator, dw[1] + @as(i32, @intCast(y0))) catch return false;
        if (zbuf_opt != null and zbuf_opt.?.len < raw_sz) {
            const zb = zbuf_opt.?;
            ebPushI32(&ob, allocator, @intCast(zb.len)) catch return false;
            ob.appendSlice(allocator, zb) catch return false;
        } else {
            ebPushI32(&ob, allocator, @intCast(raw_sz)) catch return false;
            ob.appendSlice(allocator, raw_blk[0..raw_sz]) catch return false;
        }
    }

    fs.writeFile(path, ob.items) catch return false;
    return true;
}

/// Radiance RGBE (.hdr / .pic) writer (new-style RLE for 8<=w<=32767, raw otherwise).
fn f32RgbToRgbe(r_in: f32, g_in: f32, b_in: f32) [4]u8 {
    const r = if (r_in < 0.0 or math.isnanf(r_in)) @as(f32, 0.0) else r_in;
    const g = if (g_in < 0.0 or math.isnanf(g_in)) @as(f32, 0.0) else g_in;
    const b = if (b_in < 0.0 or math.isnanf(b_in)) @as(f32, 0.0) else b_in;
    const v = f32Max(r, f32Max(g, b));
    if (v < 1e-32) return .{ 0, 0, 0, 0 };
    const u_bits = types.f32ToU32(v);
    const e: i32 = @as(i32, @intCast((u_bits >> 23) & 0xFF)) - 126;
    if (e + 128 > 255) return .{ 255, 255, 255, 255 };
    const sc = math.ldexpf(256.0, -e);
    return .{
        @intCast(i32Clamp(@intFromFloat(r * sc), 0, 255)),
        @intCast(i32Clamp(@intFromFloat(g * sc), 0, 255)),
        @intCast(i32Clamp(@intFromFloat(b * sc), 0, 255)),
        @intCast(e + 128),
    };
}

fn imgHdrWrite(allocator: std.mem.Allocator, path: []const u8, img: *const Image) bool {
    const pixels = img.pixels_f32 orelse return false;
    if (img.width <= 0 or img.height <= 0) return false;
    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const nc: usize = @intCast(img.n_channels);

    var ob: std.ArrayList(u8) = .empty;
    defer ob.deinit(allocator);
    var hdr: [128]u8 = undefined;
    const hdr_s = std.fmt.bufPrint(&hdr, "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y {d} +X {d}\n", .{ h, w }) catch return false;
    ob.appendSlice(allocator, hdr_s) catch return false;

    const use_rle = (w >= 8 and w <= 32767);
    const planes: []u8 = if (use_rle) (allocator.alloc(u8, w * 4) catch return false) else &.{};
    defer if (use_rle) allocator.free(planes);

    for (0..h) |y| {
        const row = pixels[y * w * nc ..];
        if (!use_rle) {
            for (0..w) |x| {
                const p = row[x * nc ..];
                const r = p[0];
                const g = if (nc >= 3) p[1] else p[0];
                const b = if (nc >= 3) p[2] else p[0];
                const rgbe = f32RgbToRgbe(r, g, b);
                ob.appendSlice(allocator, &rgbe) catch return false;
            }
        } else {
            for (0..w) |x| {
                const p = row[x * nc ..];
                const r = p[0];
                const g = if (nc >= 3) p[1] else p[0];
                const b = if (nc >= 3) p[2] else p[0];
                const rgbe = f32RgbToRgbe(r, g, b);
                planes[x] = rgbe[0];
                planes[w + x] = rgbe[1];
                planes[2 * w + x] = rgbe[2];
                planes[3 * w + x] = rgbe[3];
            }
            const rle_hdr = [4]u8{ 2, 2, @truncate(w >> 8), @truncate(w & 0xFF) };
            ob.appendSlice(allocator, &rle_hdr) catch return false;
            for (0..4) |ch| {
                const src = planes[ch * w ..][0..w];
                var x: usize = 0;
                while (x < w) {
                    var run: usize = 1;
                    while (x + run < w and run < 127 and src[x + run] == src[x]) : (run += 1) {}
                    if (run >= 4) {
                        ob.append(allocator, @intCast(128 + run)) catch return false;
                        ob.append(allocator, src[x]) catch return false;
                        x += run;
                    } else {
                        var lit: usize = 1;
                        while (x + lit < w and lit < 128) : (lit += 1) {
                            if (x + lit + 3 < w and
                                src[x + lit] == src[x + lit + 1] and
                                src[x + lit] == src[x + lit + 2] and
                                src[x + lit] == src[x + lit + 3])
                            {
                                break;
                            }
                        }
                        ob.append(allocator, @intCast(lit)) catch return false;
                        ob.appendSlice(allocator, src[x .. x + lit]) catch return false;
                        x += lit;
                    }
                }
            }
        }
    }

    fs.writeFile(path, ob.items) catch return false;
    return true;
}

fn imgdocWrite(allocator: std.mem.Allocator, path: []const u8, doc: *const ImgDoc, force_half: bool) bool {
    if (doc.img.width <= 0 or doc.img.height <= 0 or doc.img.pixels_f32 == null) return false;

    if (imgEndsWithCi(path, ".exr")) {
        const write_half = force_half or (doc.img.fmt == .half);
        const need_full = (doc.img.n_channels > 4) or
            !doc.meta.hasStdNames(doc.img.n_channels) or
            (doc.meta.has_colorspace and (doc.meta.custom_colorspace or doc.meta.cs_id == .srgb)) or
            doc.meta.has_mse or doc.meta.has_cam_from_world or doc.meta.has_ndc_from_world or
            doc.meta.n_strings > 0 or doc.meta.n_strvecs > 0;
        if (!need_full) {
            var tmp = doc.img;
            if (doc.meta.has_colorspace) tmp.colorspace = doc.meta.cs_id;
            if (doc.meta.has_pixel_bounds) {
                tmp.data_x0 = doc.meta.pb_x0;
                tmp.data_y0 = doc.meta.pb_y0;
                tmp.data_x1 = doc.meta.pb_x1;
                tmp.data_y1 = doc.meta.pb_y1;
            }
            if (doc.meta.has_full_res) {
                tmp.full_w = doc.meta.full_w;
                tmp.full_h = doc.meta.full_h;
            }
            tmp.render_time_sec = if (doc.meta.has_render_time) doc.meta.render_time_sec else 0.0;
            tmp.spp = if (doc.meta.has_spp) doc.meta.spp else 0;
            codec.img_exr.writeFile(allocator, path, &tmp, write_half) catch return false;
            return true;
        }
        return imgExrWriteFull(allocator, path, &doc.img, &doc.meta, write_half);
    }

    // Non-EXR output: extract R,G,B if >4 channels, and convert actual R,G,B channels to sRGB (matches v4)
    var out_img: *const Image = &doc.img;
    var converted = Image{};
    var owns_converted = false;
    defer if (owns_converted) converted.deinit(allocator);

    var rgb_idx: [3]usize = .{ 0, 0, 0 };
    const has_rgb = imgdocFindRgb(doc, &rgb_idx);
    const need_cs_conv = has_rgb and doc.meta.has_colorspace and
        (doc.meta.custom_colorspace or doc.meta.cs_id != .srgb);

    if (doc.img.n_channels > 4) {
        if (!has_rgb) {
            eprint("imgtool: cannot write {d}-channel non-RGB image to \"{s}\".\n", .{ doc.img.n_channels, path });
            return false;
        }
        if (!imgAllocF32(allocator, &converted, doc.img.width, doc.img.height, 3, doc.img.fmt)) return false;
        owns_converted = true;
        var m = Mat3.identity();
        if (need_cs_conv) {
            var src_cs: ImgCS = undefined;
            doc.meta.resolveCs(&src_cs);
            m = imgConvertCsMat(&src_cs, imgCsGet(.srgb));
        }
        const npix: usize = @intCast(@as(i64, doc.img.width) * @as(i64, doc.img.height));
        const nc: usize = @intCast(doc.img.n_channels);
        const sp_all = doc.img.pixels_f32.?;
        const dp_all = converted.pixels_f32.?;
        for (0..npix) |idx| {
            const sp = sp_all[idx * nc ..];
            var rgb = Vec3.init(toFloat(sp[rgb_idx[0]]), toFloat(sp[rgb_idx[1]]), toFloat(sp[rgb_idx[2]]));
            if (need_cs_conv) rgb = m.mulVec(rgb);
            dp_all[idx * 3 + 0] = toF32(rgb.x);
            dp_all[idx * 3 + 1] = toF32(rgb.y);
            dp_all[idx * 3 + 2] = toF32(rgb.z);
        }
        converted.colorspace = .srgb;
        out_img = &converted;
    } else if (need_cs_conv) {
        var src_cs: ImgCS = undefined;
        doc.meta.resolveCs(&src_cs);
        const m = imgConvertCsMat(&src_cs, imgCsGet(.srgb));
        const npix: usize = @intCast(@as(i64, doc.img.width) * @as(i64, doc.img.height));
        const nc: usize = @intCast(doc.img.n_channels);
        converted = doc.img;
        converted.pixels_u8 = null;
        const cpix = allocator.alloc(f32, npix * nc) catch return false;
        @memcpy(cpix, doc.img.pixels_f32.?[0 .. npix * nc]);
        for (0..npix) |idx| {
            const p = cpix[idx * nc ..];
            const rgb = m.mulVec(Vec3.init(toFloat(p[rgb_idx[0]]), toFloat(p[rgb_idx[1]]), toFloat(p[rgb_idx[2]])));
            p[rgb_idx[0]] = toF32(rgb.x);
            p[rgb_idx[1]] = toF32(rgb.y);
            p[rgb_idx[2]] = toF32(rgb.z);
        }
        converted.pixels_f32 = cpix;
        converted.colorspace = .srgb;
        owns_converted = true;
        out_img = &converted;
    }

    if (imgEndsWithCi(path, ".png")) {
        codec.img_png.writeFile(allocator, path, out_img) catch return false;
        return true;
    }
    if (imgEndsWithCi(path, ".pfm")) {
        codec.img_pfm.writePfm(allocator, path, out_img) catch return false;
        return true;
    }
    if (imgEndsWithCi(path, ".qoi")) {
        codec.img_pfm.writeQoi(allocator, path, out_img) catch return false;
        return true;
    }
    if (imgEndsWithCi(path, ".hdr") or imgEndsWithCi(path, ".pic")) {
        return imgHdrWrite(allocator, path, out_img);
    }
    eprint("imgtool: unsupported output image format for \"{s}\"\n", .{path});
    return false;
}

// ============================================================================
// 6. Image Manipulation Primitives (Alloc, Clone, Channel Select, Crop, Filter, Bloom)
// ============================================================================

fn imgAllocF32(allocator: std.mem.Allocator, img: *Image, w: i32, h: i32, nc: i32, fmt: PixelFmt) bool {
    img.* = .{};
    if (w <= 0 or h <= 0 or nc <= 0 or nc > @as(i32, @intCast(IMG_MAX_CH))) return false;
    const npix = std.math.mul(usize, @intCast(w), @intCast(h)) catch return false;
    const n = std.math.mul(usize, npix, @intCast(nc)) catch return false;
    _ = std.math.mul(usize, n, @sizeOf(f32)) catch return false;
    const buf = allocator.alloc(f32, n) catch return false;
    @memset(buf, 0.0);
    img.pixels_f32 = buf;
    img.width = w;
    img.height = h;
    img.n_channels = nc;
    img.fmt = fmt;
    img.colorspace = .srgb;
    img.data_x0 = 0;
    img.data_y0 = 0;
    img.data_x1 = w;
    img.data_y1 = h;
    img.full_w = w;
    img.full_h = h;
    return true;
}

fn imgClone(allocator: std.mem.Allocator, src: *const Image, dst: *Image) bool {
    if (!imgAllocF32(allocator, dst, src.width, src.height, src.n_channels, src.fmt)) return false;
    const n: usize = @intCast(@as(i64, src.width) * @as(i64, src.height) * @as(i64, src.n_channels));
    @memcpy(dst.pixels_f32.?[0..n], src.pixels_f32.?[0..n]);
    dst.colorspace = src.colorspace;
    dst.has_alpha = src.has_alpha;
    dst.alpha_linear = src.alpha_linear;
    dst.data_x0 = src.data_x0;
    dst.data_y0 = src.data_y0;
    dst.data_x1 = src.data_x1;
    dst.data_y1 = src.data_y1;
    dst.full_w = src.full_w;
    dst.full_h = src.full_h;
    dst.render_time_sec = src.render_time_sec;
    dst.spp = src.spp;
    return true;
}

fn imgdocFindChannel(doc: *const ImgDoc, name: []const u8) ?usize {
    for (0..doc.meta.n_ch_names) |idx| {
        if (std.mem.eql(u8, doc.meta.ch_names[idx].slice(), name)) return idx;
    }
    return null;
}

fn imgdocFindRgb(doc: *const ImgDoc, out_idx: *[3]usize) bool {
    const r = imgdocFindChannel(doc, "R") orelse return false;
    const g = imgdocFindChannel(doc, "G") orelse return false;
    const b = imgdocFindChannel(doc, "B") orelse return false;
    out_idx.* = .{ r, g, b };
    return true;
}

fn imgdocSelectChannels(allocator: std.mem.Allocator, doc: *ImgDoc, idxs: []const usize) bool {
    if (idxs.len == 0 or idxs.len > IMG_MAX_CH) return false;
    const w = doc.img.width;
    const h = doc.img.height;
    const old_nc: usize = @intCast(doc.img.n_channels);
    const n_sel = idxs.len;
    var dst = Image{};
    if (!imgAllocF32(allocator, &dst, w, h, @intCast(n_sel), doc.img.fmt)) return false;
    dst.colorspace = doc.img.colorspace;
    dst.data_x0 = doc.img.data_x0;
    dst.data_y0 = doc.img.data_y0;
    dst.data_x1 = doc.img.data_x1;
    dst.data_y1 = doc.img.data_y1;
    dst.full_w = doc.img.full_w;
    dst.full_h = doc.img.full_h;

    const npix: usize = @intCast(@as(i64, w) * @as(i64, h));
    const src_p = doc.img.pixels_f32.?;
    const dst_p = dst.pixels_f32.?;
    for (0..npix) |idx| {
        const sp = src_p[idx * old_nc ..];
        const dp = dst_p[idx * n_sel ..];
        for (0..n_sel) |c| dp[c] = sp[idxs[c]];
    }

    var new_names: [IMG_MAX_CH]FixedStr64 = @splat(.{});
    for (0..n_sel) |c| new_names[c] = doc.meta.ch_names[idxs[c]];
    for (0..n_sel) |c| doc.meta.ch_names[c] = new_names[c];
    doc.meta.n_ch_names = n_sel;

    doc.img.deinit(allocator);
    doc.img = dst;
    return true;
}

fn imgdocSelectChannelsCsv(allocator: std.mem.Allocator, doc: *ImgDoc, csv: []const u8) bool {
    var idxs: [IMG_MAX_CH]usize = @splat(0);
    var n: usize = 0;
    var rest = csv;
    while (rest.len > 0) {
        const comma = std.mem.indexOfScalar(u8, rest, ',');
        const tok = if (comma) |ci| rest[0..ci] else rest;
        if (tok.len == 0 or n >= IMG_MAX_CH) return false;
        const ci = imgdocFindChannel(doc, tok) orelse return false;
        idxs[n] = ci;
        n += 1;
        if (comma == null) break;
        rest = rest[comma.? + 1 ..];
    }
    if (n == 0) return false;
    return imgdocSelectChannels(allocator, doc, idxs[0..n]);
}

fn imgCropInplace(allocator: std.mem.Allocator, img: *Image, x0: i32, y0: i32, x1: i32, y1: i32) bool {
    if (x0 < 0 or y0 < 0 or x1 <= x0 or y1 <= y0 or x1 > img.width or y1 > img.height) return false;
    const nw = x1 - x0;
    const nh = y1 - y0;
    const nc: usize = @intCast(img.n_channels);
    var dst = Image{};
    if (!imgAllocF32(allocator, &dst, nw, nh, img.n_channels, img.fmt)) return false;
    dst.colorspace = img.colorspace;
    const nwu: usize = @intCast(nw);
    const nhu: usize = @intCast(nh);
    const sw: usize = @intCast(img.width);
    const x0u: usize = @intCast(x0);
    const y0u: usize = @intCast(y0);
    const src_p = img.pixels_f32.?;
    const dst_p = dst.pixels_f32.?;
    for (0..nhu) |y| {
        const s_off = ((y0u + y) * sw + x0u) * nc;
        const d_off = y * nwu * nc;
        @memcpy(dst_p[d_off..][0 .. nwu * nc], src_p[s_off..][0 .. nwu * nc]);
    }
    img.deinit(allocator);
    img.* = dst;
    return true;
}

fn imgFlipYInplace(allocator: std.mem.Allocator, img: *Image) void {
    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const nc: usize = @intCast(img.n_channels);
    const row_len = w * nc;
    const tmp = allocator.alloc(f32, row_len) catch return;
    defer allocator.free(tmp);
    const pix = img.pixels_f32.?;
    for (0..h / 2) |y| {
        const r0 = pix[y * row_len ..][0..row_len];
        const r1 = pix[(h - 1 - y) * row_len ..][0..row_len];
        @memcpy(tmp, r0);
        @memcpy(r0, r1);
        @memcpy(r1, tmp);
    }
}

/// Separable Gaussian filter (exact pbrt-v4 Image::GaussianFilter, WrapMode::Clamp, parallelized).
const GaussPassCtx = struct {
    src: []const f32,
    dst: []f32,
    wts: []const f32,
    w: i32,
    h: i32,
    nc: usize,
    half_w: i32,
};

fn gaussPassX(ctx: *const GaussPassCtx, y0: usize, y1: usize) void {
    const w: usize = @intCast(ctx.w);
    const nc = ctx.nc;
    const hw = ctx.half_w;
    for (y0..y1) |y| {
        const srow = ctx.src[y * w * nc ..];
        const drow = ctx.dst[y * w * nc ..];
        for (0..w) |xu| {
            const x: i32 = @intCast(xu);
            const dp = drow[xu * nc ..][0..nc];
            for (0..nc) |c| dp[c] = 0.0;
            var r: i32 = -hw;
            while (r <= hw) : (r += 1) {
                const sx: usize = @intCast(i32Clamp(x + r, 0, ctx.w - 1));
                const wt = ctx.wts[@intCast(r + hw)];
                const sp = srow[sx * nc ..];
                for (0..nc) |c| dp[c] += wt * sp[c];
            }
        }
    }
}

fn gaussPassY(ctx: *const GaussPassCtx, y0: usize, y1: usize) void {
    const w: usize = @intCast(ctx.w);
    const nc = ctx.nc;
    const hw = ctx.half_w;
    const row_n = w * nc;
    for (y0..y1) |y| {
        const drow = ctx.dst[y * row_n ..][0..row_n];
        @memset(drow, 0.0);
        var r: i32 = -hw;
        while (r <= hw) : (r += 1) {
            const sy: usize = @intCast(i32Clamp(@as(i32, @intCast(y)) + r, 0, ctx.h - 1));
            const wt = ctx.wts[@intCast(r + hw)];
            const srow = ctx.src[sy * row_n ..][0..row_n];
            var idx: usize = 0;
            const wv: types.f32x8 = @splat(wt);
            while (idx + 8 <= row_n) : (idx += 8) {
                const sv: types.f32x8 = srow[idx..][0..8].*;
                const dv: types.f32x8 = drow[idx..][0..8].*;
                drow[idx..][0..8].* = dv + wv * sv;
            }
            while (idx < row_n) : (idx += 1) {
                drow[idx] += wt * srow[idx];
            }
        }
    }
}

fn imgGaussianFilter(allocator: std.mem.Allocator, src: *const Image, half_w: i32, sigma: f32, dst: *Image) bool {
    if (!imgAllocF32(allocator, dst, src.width, src.height, src.n_channels, .float)) return false;
    const klen: usize = @intCast(2 * half_w + 1);
    const wts = allocator.alloc(f32, klen) catch {
        dst.deinit(allocator);
        return false;
    };
    defer allocator.free(wts);

    const tot: usize = @intCast(@as(i64, src.width) * @as(i64, src.height) * @as(i64, src.n_channels));
    const tmp = allocator.alloc(f32, tot) catch {
        dst.deinit(allocator);
        return false;
    };
    defer allocator.free(tmp);

    var wsum: f32 = 0.0;
    const inv2s2: f32 = if (sigma > 0.0) (1.0 / (2.0 * sigma * sigma)) else 0.0;
    for (0..klen) |d| {
        const x: f32 = @floatFromInt(@as(i32, @intCast(d)) - half_w);
        const v: f32 = if (sigma > 0.0) math.expf(-x * x * inv2s2) else (if (@as(i32, @intCast(d)) == half_w) @as(f32, 1.0) else 0.0);
        wts[d] = v;
        wsum += v;
    }
    for (0..klen) |d| wts[d] /= wsum;

    const h_u: usize = @intCast(src.height);
    const nc: usize = @intCast(src.n_channels);
    const ctx_x = GaussPassCtx{ .src = src.pixels_f32.?, .dst = tmp, .wts = wts, .w = src.width, .h = src.height, .nc = nc, .half_w = half_w };
    const ctx_y = GaussPassCtx{ .src = tmp, .dst = dst.pixels_f32.?, .wts = wts, .w = src.width, .h = src.height, .nc = nc, .half_w = half_w };

    if (@as(i64, src.width) * @as(i64, src.height) >= 16384) {
        thread.parallelFor(h_u, 8, &ctx_x, gaussPassX);
        thread.parallelFor(h_u, 8, &ctx_y, gaussPassY);
    } else {
        gaussPassX(&ctx_x, 0, h_u);
        gaussPassY(&ctx_y, 0, h_u);
    }
    return true;
}

fn imgApplyBloom(allocator: std.mem.Allocator, image: *Image, level: f32, scale: f32, width_in: i32, iters_in: i32, out_survivors: ?*i32) bool {
    const w = image.width;
    const h = image.height;
    const nc: usize = @intCast(image.n_channels);
    var cur = Image{};
    if (!imgAllocF32(allocator, &cur, w, h, image.n_channels, .float)) return false;

    var n_surv: i32 = 0;
    const npix: usize = @intCast(@as(i64, w) * @as(i64, h));
    const img_p = image.pixels_f32.?;
    const cur_p = cur.pixels_f32.?;
    for (0..npix) |idx| {
        const sp = img_p[idx * nc ..][0..nc];
        var over = false;
        for (0..nc) |c| {
            if (sp[c] > level) {
                over = true;
                break;
            }
        }
        if (over) {
            n_surv += 1;
            @memcpy(cur_p[idx * nc ..][0..nc], sp);
        }
    }
    if (out_survivors) |os| os.* = n_surv;
    if (n_surv == 0) {
        cur.deinit(allocator);
        return false;
    }

    var width = width_in;
    if (@rem(width, 2) == 0) {
        width += 1;
        eprint("Warning: Bloom width must be an odd value. Rounding up to {d}.\n", .{width});
    }
    if (width < 1) width = 1;
    const iterations: i32 = if (iters_in < 1) 1 else iters_in;
    const radius: i32 = @divTrunc(width, 2);
    const sigma: f32 = @as(f32, @floatFromInt(radius)) * 0.5;

    const tot = npix * nc;
    const sum_blur = allocator.alloc(f32, tot) catch {
        cur.deinit(allocator);
        return false;
    };
    defer allocator.free(sum_blur);
    @memset(sum_blur, 0.0);

    var it: i32 = 0;
    while (it < iterations) : (it += 1) {
        var next = Image{};
        if (!imgGaussianFilter(allocator, &cur, radius, sigma, &next)) {
            cur.deinit(allocator);
            return false;
        }
        const np = next.pixels_f32.?;
        for (0..tot) |idx| sum_blur[idx] += np[idx];
        cur.deinit(allocator);
        cur = next;
    }
    cur.deinit(allocator);

    const factor = scale / @as(f32, @floatFromInt(iterations));
    for (0..tot) |idx| img_p[idx] += factor * sum_blur[idx];
    return true;
}

// ============================================================================
// 7. Perceptually Uniform Colormaps (Viridis, Inferno, Plasma, Magma)
// ============================================================================

fn imgColormapEval(cmap_id: i32, t_in: f32) F32Vec3 {
    const t: f32 = if (!(t_in >= 0.0)) 0.0 else if (t_in > 1.0) 1.0 else t_in;
    if (cmap_id == 0) { // Viridis (exact 256-entry v4 table)
        const idx: usize = @intCast(i32Clamp(@intFromFloat(t * 256.0), 0, 255));
        const e = hosek_data.viridis_lut[idx];
        return .{ .x = e[0], .y = e[1], .z = e[2] };
    }
    if (cmap_id == 3) { // Magma (exact 256-entry FLIP table)
        const idx: usize = @intCast(i32Clamp(@intFromFloat(t * 256.0), 0, 255));
        const e = hosek_data.magma_lut[idx];
        return .{ .x = e[0], .y = e[1], .z = e[2] };
    }
    if (cmap_id == 1) { // Inferno
        const c = [7][3]f32{
            .{ 0.0002189403691192265, 0.001651004631001012, -0.01948089843709184 },
            .{ 0.1065134194856116, 0.5639564367884091, 3.932712388889277 },
            .{ 11.60249308247187, -3.972853965665698, -15.9423941062914 },
            .{ -41.70399613139459, 17.43639888205313, 44.35414519872813 },
            .{ 77.162935699427, -33.40235894210092, -81.80730925738993 },
            .{ -71.31942824499214, 32.62606426397723, 73.20951985803202 },
            .{ 25.13112622477341, -12.24266895238567, -23.07032500287172 },
        };
        var out: [3]f32 = undefined;
        for (0..3) |k| {
            var v = c[6][k];
            var d: usize = 6;
            while (d > 0) {
                d -= 1;
                v = math.fmaf(v, t, c[d][k]);
            }
            out[k] = f32Clamp(v, 0.0, 1.0);
        }
        return .{ .x = out[0], .y = out[1], .z = out[2] };
    }
    // Plasma (cmap_id == 2)
    const c = [7][3]f32{
        .{ 0.05873234392399702, 0.02333670892565664, 0.5433401826748754 },
        .{ 2.176514634195958, 0.2383834171260182, 0.7539604599784036 },
        .{ -2.689460476458034, -7.455851135738909, 3.110799939717086 },
        .{ 6.130348345893603, 42.3461881477227, -28.51885465332158 },
        .{ -11.10743619062271, -82.66631109428045, 60.13984767418263 },
        .{ 10.02306557647065, 71.41361770095349, -54.07218655560067 },
        .{ -3.658713842777788, -22.93153465461149, 18.19190778539828 },
    };
    var out: [3]f32 = undefined;
    for (0..3) |k| {
        var v = c[6][k];
        var d: usize = 6;
        while (d > 0) {
            d -= 1;
            v = math.fmaf(v, t, c[d][k]);
        }
        out[k] = f32Clamp(v, 0.0, 1.0);
    }
    return .{ .x = out[0], .y = out[1], .z = out[2] };
}

// ============================================================================
// 8. Exact Separable Multi-Threaded SIMD FLIP Metric (Andersson et al. 2020, v4 Parity)
// ============================================================================

const FlipOptions = struct {
    ppd: f32 = 0.0,
    monitor_distance: f32 = 0.7,
    monitor_width: f32 = 0.7,
    monitor_res_x: f32 = 3840.0,
};

inline fn flipSrgbToYcxcz(c: F32Vec3) F32Vec3 {
    const r = if (c.x <= 0.04045) (c.x / 12.92) else math.powf((c.x + 0.055) / 1.055, 2.4);
    const g = if (c.y <= 0.04045) (c.y / 12.92) else math.powf((c.y + 0.055) / 1.055, 2.4);
    const b = if (c.z <= 0.04045) (c.z / 12.92) else math.powf((c.z + 0.055) / 1.055, 2.4);

    const a11: f32 = 10135552.0 / 24577794.0;
    const a12: f32 = 8788810.0 / 24577794.0;
    const a13: f32 = 4435075.0 / 24577794.0;
    const a21: f32 = 2613072.0 / 12288897.0;
    const a22: f32 = 8788810.0 / 12288897.0;
    const a23: f32 = 887015.0 / 12288897.0;
    const a31: f32 = 1425312.0 / 73733382.0;
    const a32: f32 = 8788810.0 / 73733382.0;
    const a33: f32 = 70074185.0 / 73733382.0;

    const X = (a11 * r + a12 * g + a13 * b) / 0.950428545377181;
    const Y = (a21 * r + a22 * g + a23 * b);
    const Z = (a31 * r + a32 * g + a33 * b) / 1.088900370798128;

    return .{ .x = 116.0 * Y - 16.0, .y = 500.0 * (X - Y), .z = 200.0 * (Y - Z) };
}

inline fn flipYcxczToLabHunt(Y: f32, Cx: f32, Cz: f32) F32Vec3 {
    const rx: f32 = 0.950428545377181;
    const rz: f32 = 1.088900370798128;
    const Yy = (Y + 16.0) / 116.0;
    const X = (Yy + Cx / 500.0) * rx;
    const Yv = Yy;
    const Z = (Yy - Cz / 200.0) * rz;

    const lr = f32Clamp(3.241003232976358 * X - 1.537398969488785 * Yv - 0.498615881996363 * Z, 0.0, 1.0);
    const lg = f32Clamp(-0.969224252202516 * X + 1.875929983695176 * Yv + 0.041554226340085 * Z, 0.0, 1.0);
    const lb = f32Clamp(0.055639419851975 * X - 0.204011206123910 * Yv + 1.057148977187533 * Z, 0.0, 1.0);

    const a11: f32 = 10135552.0 / 24577794.0;
    const a12: f32 = 8788810.0 / 24577794.0;
    const a13: f32 = 4435075.0 / 24577794.0;
    const a21: f32 = 2613072.0 / 12288897.0;
    const a22: f32 = 8788810.0 / 12288897.0;
    const a23: f32 = 887015.0 / 12288897.0;
    const a31: f32 = 1425312.0 / 73733382.0;
    const a32: f32 = 8788810.0 / 73733382.0;
    const a33: f32 = 70074185.0 / 73733382.0;

    var x2 = math.fabsf(a11 * lr + a12 * lg + a13 * lb) / rx;
    var y2 = math.fabsf(a21 * lr + a22 * lg + a23 * lb);
    var z2 = math.fabsf(a31 * lr + a32 * lg + a33 * lb) / rz;

    x2 = if (x2 > 0.008856) math.powf(x2, 1.0 / 3.0) else (7.787 * x2 + 16.0 / 116.0);
    y2 = if (y2 > 0.008856) math.powf(y2, 1.0 / 3.0) else (7.787 * y2 + 16.0 / 116.0);
    z2 = if (z2 > 0.008856) math.powf(z2, 1.0 / 3.0) else (7.787 * z2 + 16.0 / 116.0);

    const L = 116.0 * y2 - 16.0;
    const a = 500.0 * (x2 - y2);
    const b = 200.0 * (y2 - z2);
    return .{ .x = L, .y = 0.01 * L * a, .z = 0.01 * L * b };
}

inline fn flipHyab(a: F32Vec3, b: F32Vec3) f32 {
    const dL = math.fabsf(a.x - b.x);
    const da = a.y - b.y;
    const db = a.z - b.z;
    return dL + math.sqrtf(da * da + db * db);
}

fn flipComputeCmax() f32 {
    const a12: f32 = 8788810.0 / 24577794.0;
    const a13: f32 = 4435075.0 / 24577794.0;
    const a22: f32 = 8788810.0 / 12288897.0;
    const a23: f32 = 887015.0 / 12288897.0;
    const a32: f32 = 8788810.0 / 73733382.0;
    const a33: f32 = 70074185.0 / 73733382.0;
    const rx: f32 = 0.950428545377181;
    const rz: f32 = 1.088900370798128;

    var gx = a12 / rx;
    var gy = a22;
    var gz = a32 / rz;
    gx = if (gx > 0.008856) math.powf(gx, 1.0 / 3.0) else (7.787 * gx + 16.0 / 116.0);
    gy = if (gy > 0.008856) math.powf(gy, 1.0 / 3.0) else (7.787 * gy + 16.0 / 116.0);
    gz = if (gz > 0.008856) math.powf(gz, 1.0 / 3.0) else (7.787 * gz + 16.0 / 116.0);
    const gL = 116.0 * gy - 16.0;
    const gH = F32Vec3{ .x = gL, .y = 0.01 * gL * 500.0 * (gx - gy), .z = 0.01 * gL * 200.0 * (gy - gz) };

    var bx = a13 / rx;
    var by = a23;
    var bz = a33 / rz;
    bx = if (bx > 0.008856) math.powf(bx, 1.0 / 3.0) else (7.787 * bx + 16.0 / 116.0);
    by = if (by > 0.008856) math.powf(by, 1.0 / 3.0) else (7.787 * by + 16.0 / 116.0);
    bz = if (bz > 0.008856) math.powf(bz, 1.0 / 3.0) else (7.787 * bz + 16.0 / 116.0);
    const bL = 116.0 * by - 16.0;
    const bH = F32Vec3{ .x = bL, .y = 0.01 * bL * 500.0 * (bx - by), .z = 0.01 * bL * 200.0 * (by - bz) };

    return math.powf(flipHyab(gH, bH), 0.7);
}

const FlipConv1DCtx = struct {
    src: []const f32,
    dst: []f32,
    k: []const f32,
    w: i32,
    h: i32,
    rad: i32,
};

fn flipConv1dX(c: *const FlipConv1DCtx, y0: usize, y1: usize) void {
    const w: usize = @intCast(c.w);
    const rad = c.rad;
    const rad_u: usize = @intCast(rad);
    const klen: usize = @intCast(2 * rad + 1);
    const k = c.k;

    for (y0..y1) |y| {
        const sr = c.src[y * w ..][0..w];
        const dr = c.dst[y * w ..][0..w];
        var x: usize = 0;

        // Left border (scalar clamped)
        const left_end = @min(rad_u, w);
        while (x < left_end) : (x += 1) {
            var acc: f32 = 0.0;
            const xi: i32 = @intCast(x);
            var ki: i32 = -rad;
            while (ki <= rad) : (ki += 1) {
                const xx: usize = @intCast(i32Clamp(xi + ki, 0, c.w - 1));
                acc += k[@intCast(ki + rad)] * sr[xx];
            }
            dr[x] = acc;
        }

        // Interior (4-wide SIMD bit-identical to scalar accumulation order)
        if (w > 2 * rad_u) {
            const inner_end = w - rad_u;
            while (x + 4 <= inner_end) : (x += 4) {
                var acc4: types.f32x4 = @splat(0.0);
                const base = x - rad_u;
                for (0..klen) |ki| {
                    const kv: types.f32x4 = @splat(k[ki]);
                    const sv: types.f32x4 = sr[base + ki ..][0..4].*;
                    acc4 += kv * sv;
                }
                dr[x..][0..4].* = acc4;
            }
            while (x < inner_end) : (x += 1) {
                var acc: f32 = 0.0;
                const sp = sr[x - rad_u ..];
                for (0..klen) |ki| acc += k[ki] * sp[ki];
                dr[x] = acc;
            }
        }

        // Right border (scalar clamped)
        while (x < w) : (x += 1) {
            var acc: f32 = 0.0;
            const xi: i32 = @intCast(x);
            var ki: i32 = -rad;
            while (ki <= rad) : (ki += 1) {
                const xx: usize = @intCast(i32Clamp(xi + ki, 0, c.w - 1));
                acc += k[@intCast(ki + rad)] * sr[xx];
            }
            dr[x] = acc;
        }
    }
}

fn flipConv1dY(c: *const FlipConv1DCtx, y0: usize, y1: usize) void {
    const w: usize = @intCast(c.w);
    const rad = c.rad;
    const k = c.k;
    for (y0..y1) |y| {
        const dr = c.dst[y * w ..][0..w];
        @memset(dr, 0.0);
        const yi: i32 = @intCast(y);
        var ki: i32 = -rad;
        while (ki <= rad) : (ki += 1) {
            const yy: usize = @intCast(i32Clamp(yi + ki, 0, c.h - 1));
            const wt = k[@intCast(ki + rad)];
            const sr = c.src[yy * w ..][0..w];
            const wv: types.f32x8 = @splat(wt);
            var x: usize = 0;
            while (x + 8 <= w) : (x += 8) {
                const dv: types.f32x8 = dr[x..][0..8].*;
                const sv: types.f32x8 = sr[x..][0..8].*;
                dr[x..][0..8].* = dv + wv * sv;
            }
            while (x < w) : (x += 1) {
                dr[x] += wt * sr[x];
            }
        }
    }
}

fn flipRunRows(use_par: bool, h: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx), usize, usize) void) void {
    if (use_par) {
        thread.parallelFor(h, 8, ctx, func);
    } else {
        func(ctx, 0, h);
    }
}

fn flipConvolveSep(
    use_par: bool,
    src: []const f32,
    tmp: []f32,
    dst: []f32,
    w: i32,
    h: i32,
    kx: []const f32,
    ky: []const f32,
    rad: i32,
) void {
    const h_u: usize = @intCast(h);
    const cx = FlipConv1DCtx{ .src = src, .dst = tmp, .k = kx, .w = w, .h = h, .rad = rad };
    flipRunRows(use_par, h_u, &cx, flipConv1dX);
    const cy = FlipConv1DCtx{ .src = tmp, .dst = dst, .k = ky, .w = w, .h = h, .rad = rad };
    flipRunRows(use_par, h_u, &cy, flipConv1dY);
}

const FlipInitCtx = struct {
    test_rgb: []const f32,
    ref_rgb: []const f32,
    tY: []f32,
    tCx: []f32,
    tCz: []f32,
    rY: []f32,
    rCx: []f32,
    rCz: []f32,
    tGray: []f32,
    rGray: []f32,
    w: usize,
};

fn flipInitRows(c: *const FlipInitCtx, y0: usize, y1: usize) void {
    const w = c.w;
    for (y0..y1) |y| {
        const base = y * w;
        for (0..w) |x| {
            const idx = base + x;
            const t = flipSrgbToYcxcz(.{ .x = c.test_rgb[3 * idx + 0], .y = c.test_rgb[3 * idx + 1], .z = c.test_rgb[3 * idx + 2] });
            const r = flipSrgbToYcxcz(.{ .x = c.ref_rgb[3 * idx + 0], .y = c.ref_rgb[3 * idx + 1], .z = c.ref_rgb[3 * idx + 2] });
            c.tY[idx] = t.x;
            c.tCx[idx] = t.y;
            c.tCz[idx] = t.z;
            c.rY[idx] = r.x;
            c.rCx[idx] = r.y;
            c.rCz[idx] = r.z;
            c.tGray[idx] = (t.x + 16.0) / 116.0;
            c.rGray[idx] = (r.x + 16.0) / 116.0;
        }
    }
}

const FlipColorDiffCtx = struct {
    tY: []const f32,
    tCx: []const f32,
    tCz: []const f32,
    rY: []const f32,
    rCx: []const f32,
    rCz: []const f32,
    cdiff: []f32,
    cmax: f32,
    pccmax: f32,
    w: usize,
};

fn flipColorDiffRows(c: *const FlipColorDiffCtx, y0: usize, y1: usize) void {
    const gqc: f32 = 0.7;
    const gpt: f32 = 0.95;
    const w = c.w;
    for (y0..y1) |y| {
        const base = y * w;
        for (0..w) |x| {
            const idx = base + x;
            const tLab = flipYcxczToLabHunt(c.tY[idx], c.tCx[idx], c.tCz[idx]);
            const rLab = flipYcxczToLabHunt(c.rY[idx], c.rCx[idx], c.rCz[idx]);
            var err_v = math.powf(flipHyab(tLab, rLab), gqc);
            if (err_v < c.pccmax) {
                err_v *= gpt / c.pccmax;
            } else {
                err_v = gpt + ((err_v - c.pccmax) / (c.cmax - c.pccmax)) * (1.0 - gpt);
            }
            c.cdiff[idx] = err_v;
        }
    }
}

const FlipCombineCtx = struct {
    cdiff: []const f32,
    teX: []const f32,
    teY: []const f32,
    reX: []const f32,
    reY: []const f32,
    tpX: []const f32,
    tpY: []const f32,
    rpX: []const f32,
    rpY: []const f32,
    out: []f32,
    w: usize,
};

fn flipCombineRows(c: *const FlipCombineCtx, y0: usize, y1: usize) void {
    const inv_sqrt2: f32 = 1.0 / sqrt2_f;
    const w = c.w;
    for (y0..y1) |y| {
        const base = y * w;
        for (0..w) |x| {
            const idx = base + x;
            const e_t = math.sqrtf(c.teX[idx] * c.teX[idx] + c.teY[idx] * c.teY[idx]);
            const e_r = math.sqrtf(c.reX[idx] * c.reX[idx] + c.reY[idx] * c.reY[idx]);
            const p_t = math.sqrtf(c.tpX[idx] * c.tpX[idx] + c.tpY[idx] * c.tpY[idx]);
            const p_r = math.sqrtf(c.rpX[idx] * c.rpX[idx] + c.rpY[idx] * c.rpY[idx]);
            const ed = math.fabsf(e_t - e_r);
            const pd = math.fabsf(p_t - p_r);
            const fdiff = math.powf(inv_sqrt2 * f32Max(ed, pd), 0.5);
            c.out[idx] = math.powf(c.cdiff[idx], 1.0 - fdiff);
        }
    }
}

fn imgComputeFlip(
    allocator: std.mem.Allocator,
    test_rgb: []const f32,
    ref_rgb: []const f32,
    out_err: []f32,
    w: i32,
    h: i32,
    opt: FlipOptions,
) bool {
    if (w <= 0 or h <= 0) return false;
    const use_par = (@as(i64, w) * @as(i64, h) >= 4096);
    const ppd: f32 = if (opt.ppd > 0.0)
        opt.ppd
    else
        opt.monitor_distance * (opt.monitor_res_x / opt.monitor_width) * (pi_f / 180.0);
    if (!(ppd > 0.0) or !math.isfinitef(ppd) or ppd > 1e5) return false;

    const w_u: usize = @intCast(w);
    const h_u: usize = @intCast(h);
    const npix = w_u * h_u;

    var planes: [10][]f32 = @splat(&.{});
    var alloc_cnt: usize = 0;
    defer for (0..alloc_cnt) |idx| allocator.free(planes[idx]);
    for (0..10) |idx| {
        planes[idx] = allocator.alloc(f32, npix) catch return false;
        alloc_cnt = idx + 1;
    }

    const tY = planes[0];
    const tCx = planes[1];
    const tCz = planes[2];
    const rY = planes[3];
    const rCx = planes[4];
    const rCz = planes[5];
    const tGray = planes[6];
    const rGray = planes[7];
    const tmp0 = planes[8];
    const tmp1 = planes[9];

    // 1. Convert both images to YCxCz + normalized achromatic gray
    const ic = FlipInitCtx{
        .test_rgb = test_rgb,
        .ref_rgb = ref_rgb,
        .tY = tY,
        .tCx = tCx,
        .tCz = tCz,
        .rY = rY,
        .rCx = rCx,
        .rCz = rCz,
        .tGray = tGray,
        .rGray = rGray,
        .w = w_u,
    };
    flipRunRows(use_par, h_u, &ic, flipInitRows);

    // 2. Separable CSF spatial filters (exact algebraic decomposition of flip.cpp!)
    {
        const deltaX = 1.0 / ppd;
        const pi_sq = pi_f * pi_f;
        const csf_rad: i32 = @intFromFloat(math.ceilf(3.0 * math.sqrtf(0.04 / (2.0 * pi_sq)) * ppd));
        const csf_w: usize = @intCast(2 * csf_rad + 1);

        const k_y = allocator.alloc(f32, csf_w) catch return false;
        defer allocator.free(k_y);
        const k_cx = allocator.alloc(f32, csf_w) catch return false;
        defer allocator.free(k_cx);
        const k_cz1 = allocator.alloc(f32, csf_w) catch return false;
        defer allocator.free(k_cz1);
        const k_cz2 = allocator.alloc(f32, csf_w) catch return false;
        defer allocator.free(k_cz2);

        var sy: f32 = 0.0;
        var scx: f32 = 0.0;
        var scz1: f32 = 0.0;
        var scz2: f32 = 0.0;
        for (0..csf_w) |idx| {
            const d = @as(f32, @floatFromInt(@as(i32, @intCast(idx)) - csf_rad)) * deltaX;
            const d2 = d * d;
            k_y[idx] = math.expf(-pi_sq * d2 / 0.0047);
            sy += k_y[idx];
            k_cx[idx] = math.expf(-pi_sq * d2 / 0.0053);
            scx += k_cx[idx];
            k_cz1[idx] = math.expf(-pi_sq * d2 / 0.04);
            scz1 += k_cz1[idx];
            k_cz2[idx] = math.expf(-pi_sq * d2 / 0.025);
            scz2 += k_cz2[idx];
        }
        for (0..csf_w) |idx| {
            k_y[idx] /= sy;
            k_cx[idx] /= scx;
        }
        const c1_cz = 34.1 * math.sqrtf(pi_f / 0.04);
        const c2_cz = 13.5 * math.sqrtf(pi_f / 0.025);
        const s2d_cz = c1_cz * scz1 * scz1 + c2_cz * scz2 * scz2;
        const scale_cz1 = c1_cz / s2d_cz;
        const scale_cz2 = c2_cz / s2d_cz;

        flipConvolveSep(use_par, tY, tmp0, tY, w, h, k_y, k_y, csf_rad);
        flipConvolveSep(use_par, tCx, tmp0, tCx, w, h, k_cx, k_cx, csf_rad);
        flipConvolveSep(use_par, tCz, tmp0, tmp1, w, h, k_cz1, k_cz1, csf_rad);
        flipConvolveSep(use_par, tCz, tmp0, tCz, w, h, k_cz2, k_cz2, csf_rad);
        for (0..npix) |idx| tCz[idx] = scale_cz1 * tmp1[idx] + scale_cz2 * tCz[idx];

        flipConvolveSep(use_par, rY, tmp0, rY, w, h, k_y, k_y, csf_rad);
        flipConvolveSep(use_par, rCx, tmp0, rCx, w, h, k_cx, k_cx, csf_rad);
        flipConvolveSep(use_par, rCz, tmp0, tmp1, w, h, k_cz1, k_cz1, csf_rad);
        flipConvolveSep(use_par, rCz, tmp0, rCz, w, h, k_cz2, k_cz2, csf_rad);
        for (0..npix) |idx| rCz[idx] = scale_cz1 * tmp1[idx] + scale_cz2 * rCz[idx];
    }

    // 3. Color difference into tmp0 (cdiff), freeing tY..rCz to be reused for feature maps
    const cmax = flipComputeCmax();
    const cdc = FlipColorDiffCtx{
        .tY = tY,
        .tCx = tCx,
        .tCz = tCz,
        .rY = rY,
        .rCx = rCx,
        .rCz = rCz,
        .cdiff = tmp0,
        .cmax = cmax,
        .pccmax = 0.4 * cmax,
        .w = w_u,
    };
    flipRunRows(use_par, h_u, &cdc, flipColorDiffRows);

    // 4. Feature pipeline (exact separable edge & point filters)
    const std_dev = 0.5 * 0.082 * ppd;
    const det_rad: i32 = @intFromFloat(math.ceilf(3.0 * std_dev));
    const det_w: usize = @intCast(2 * det_rad + 1);

    const kg = allocator.alloc(f32, det_w) catch return false;
    defer allocator.free(kg);
    const ke = allocator.alloc(f32, det_w) catch return false;
    defer allocator.free(ke);
    const kp = allocator.alloc(f32, det_w) catch return false;
    defer allocator.free(kp);
    const rpX = allocator.alloc(f32, npix) catch return false;
    defer allocator.free(rpX);
    const rpY = allocator.alloc(f32, npix) catch return false;
    defer allocator.free(rpY);
    const hblur = allocator.alloc(f32, npix) catch return false;
    defer allocator.free(hblur);

    var sum_g: f32 = 0.0;
    var pos_e: f32 = 0.0;
    var neg_e: f32 = 0.0;
    var pos_p: f32 = 0.0;
    var neg_p: f32 = 0.0;
    const inv2sd2 = 1.0 / (2.0 * std_dev * std_dev);
    const inv_sd2 = 1.0 / (std_dev * std_dev);
    for (0..det_w) |idx| {
        const d: f32 = @floatFromInt(@as(i32, @intCast(idx)) - det_rad);
        const g = math.expf(-d * d * inv2sd2);
        const we = -d * g;
        const wp = (d * d * inv_sd2 - 1.0) * g;
        kg[idx] = g;
        ke[idx] = we;
        kp[idx] = wp;
        sum_g += g;
        if (we > 0.0) pos_e += we else neg_e += -we;
        if (wp > 0.0) pos_p += wp else neg_p += -wp;
    }
    for (0..det_w) |idx| {
        kg[idx] /= sum_g;
        ke[idx] /= if (ke[idx] > 0.0) pos_e else (if (neg_e > 0.0) neg_e else 1.0);
        kp[idx] /= if (kp[idx] > 0.0) pos_p else (if (neg_p > 0.0) neg_p else 1.0);
    }

    const teX = tY;
    const teY = tCx;
    const tpX = tCz;
    const tpY = rY;
    const reX = rCx;
    const reY = rCz;
    const vblur = tmp1;

    // Test image features
    {
        const c1 = FlipConv1DCtx{ .src = tGray, .dst = vblur, .k = kg, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c1, flipConv1dY);
        const c2 = FlipConv1DCtx{ .src = tGray, .dst = hblur, .k = kg, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c2, flipConv1dX);
        const c3 = FlipConv1DCtx{ .src = vblur, .dst = teX, .k = ke, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c3, flipConv1dX);
        const c4 = FlipConv1DCtx{ .src = hblur, .dst = teY, .k = ke, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c4, flipConv1dY);
        const c5 = FlipConv1DCtx{ .src = vblur, .dst = tpX, .k = kp, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c5, flipConv1dX);
        const c6 = FlipConv1DCtx{ .src = hblur, .dst = tpY, .k = kp, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c6, flipConv1dY);
    }

    // Reference image features
    {
        const c1 = FlipConv1DCtx{ .src = rGray, .dst = vblur, .k = kg, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c1, flipConv1dY);
        const c2 = FlipConv1DCtx{ .src = rGray, .dst = hblur, .k = kg, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c2, flipConv1dX);
        const c3 = FlipConv1DCtx{ .src = vblur, .dst = reX, .k = ke, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c3, flipConv1dX);
        const c4 = FlipConv1DCtx{ .src = hblur, .dst = reY, .k = ke, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c4, flipConv1dY);
        const c5 = FlipConv1DCtx{ .src = vblur, .dst = rpX, .k = kp, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c5, flipConv1dX);
        const c6 = FlipConv1DCtx{ .src = hblur, .dst = rpY, .k = kp, .w = w, .h = h, .rad = det_rad };
        flipRunRows(use_par, h_u, &c6, flipConv1dY);
    }

    // 5. Final FLIP combine
    const comb = FlipCombineCtx{
        .cdiff = tmp0,
        .teX = teX,
        .teY = teY,
        .reX = reX,
        .reY = reY,
        .tpX = tpX,
        .tpY = tpY,
        .rpX = rpX,
        .rpY = rpY,
        .out = out_err,
        .w = w_u,
    };
    flipRunRows(use_par, h_u, &comb, flipCombineRows);
    return true;
}

// ============================================================================
// 9. Hosek-Wilkie v1.4a Spectral Sky Model (Exact ArHosekSkyModel Parity)
// ============================================================================

const HosekSkyState = struct {
    configs: [11][9]f64 = undefined,
    radiances: [11]f64 = undefined,
    turbidity: f64 = 0,
    solar_radius: f64 = 0,
    emission_correction_factor_sky: [11]f64 = @splat(1.0),
    emission_correction_factor_sun: [11]f64 = @splat(1.0),
    albedo: f64 = 0,
    elevation: f64 = 0,
};

fn hosekCookConfig(dataset: *const [1080]f64, config: *[9]f64, turbidity: f64, albedo: f64, solar_elev: f64) void {
    const it: usize = @intFromFloat(turbidity);
    const tr = turbidity - @as(f64, @floatFromInt(it));
    const se = math.pow(solar_elev / (types.pi_d * 0.5), 1.0 / 3.0);
    const om = 1.0 - se;
    const b0 = om * om * om * om * om;
    const b1 = 5.0 * om * om * om * om * se;
    const b2 = 10.0 * om * om * om * se * se;
    const b3 = 10.0 * om * om * se * se * se;
    const b4 = 5.0 * om * se * se * se * se;
    const b5 = se * se * se * se * se;

    const m0 = dataset[9 * 6 * (it - 1) ..];
    const m1 = dataset[9 * 6 * 10 + 9 * 6 * (it - 1) ..];
    for (0..9) |idx| {
        const v0 = b0 * m0[idx] + b1 * m0[idx + 9] + b2 * m0[idx + 18] + b3 * m0[idx + 27] + b4 * m0[idx + 36] + b5 * m0[idx + 45];
        const v1 = b0 * m1[idx] + b1 * m1[idx + 9] + b2 * m1[idx + 18] + b3 * m1[idx + 27] + b4 * m1[idx + 36] + b5 * m1[idx + 45];
        config[idx] = (1.0 - albedo) * (1.0 - tr) * v0 + albedo * (1.0 - tr) * v1;
    }
    if (it == 10) return;

    const m2 = dataset[9 * 6 * it ..];
    const m3 = dataset[9 * 6 * 10 + 9 * 6 * it ..];
    for (0..9) |idx| {
        const v2 = b0 * m2[idx] + b1 * m2[idx + 9] + b2 * m2[idx + 18] + b3 * m2[idx + 27] + b4 * m2[idx + 36] + b5 * m2[idx + 45];
        const v3 = b0 * m3[idx] + b1 * m3[idx + 9] + b2 * m3[idx + 18] + b3 * m3[idx + 27] + b4 * m3[idx + 36] + b5 * m3[idx + 45];
        config[idx] += (1.0 - albedo) * tr * v2 + albedo * tr * v3;
    }
}

fn hosekCookRadiance(dataset: *const [120]f64, turbidity: f64, albedo: f64, solar_elev: f64) f64 {
    const it: usize = @intFromFloat(turbidity);
    const tr = turbidity - @as(f64, @floatFromInt(it));
    const se = math.pow(solar_elev / (types.pi_d * 0.5), 1.0 / 3.0);
    const om = 1.0 - se;
    const b0 = om * om * om * om * om;
    const b1 = 5.0 * om * om * om * om * se;
    const b2 = 10.0 * om * om * om * se * se;
    const b3 = 10.0 * om * om * se * se * se;
    const b4 = 5.0 * om * se * se * se * se;
    const b5 = se * se * se * se * se;

    const m0 = dataset[6 * (it - 1) ..];
    const m1 = dataset[6 * 10 + 6 * (it - 1) ..];
    const v0 = b0 * m0[0] + b1 * m0[1] + b2 * m0[2] + b3 * m0[3] + b4 * m0[4] + b5 * m0[5];
    const v1 = b0 * m1[0] + b1 * m1[1] + b2 * m1[2] + b3 * m1[3] + b4 * m1[4] + b5 * m1[5];
    var res = (1.0 - albedo) * (1.0 - tr) * v0 + albedo * (1.0 - tr) * v1;
    if (it == 10) return res;

    const m2 = dataset[6 * it ..];
    const m3 = dataset[6 * 10 + 6 * it ..];
    const v2 = b0 * m2[0] + b1 * m2[1] + b2 * m2[2] + b3 * m2[3] + b4 * m2[4] + b5 * m2[5];
    const v3 = b0 * m3[0] + b1 * m3[1] + b2 * m3[2] + b3 * m3[3] + b4 * m3[4] + b5 * m3[5];
    res += (1.0 - albedo) * tr * v2 + albedo * tr * v3;
    return res;
}

fn hosekStateInit(s: *HosekSkyState, elevation: f64, turbidity: f64, albedo: f64) void {
    s.solar_radius = (0.51 * (types.pi_d / 180.0)) * 0.5;
    s.turbidity = turbidity;
    s.albedo = albedo;
    s.elevation = elevation;
    for (0..11) |wl| {
        hosekCookConfig(&hosek_data.hosek_datasets[wl], &s.configs[wl], turbidity, albedo, elevation);
        s.radiances[wl] = hosekCookRadiance(&hosek_data.hosek_datasets_rad[wl], turbidity, albedo, elevation);
        s.emission_correction_factor_sun[wl] = 1.0;
        s.emission_correction_factor_sky[wl] = 1.0;
    }
}

fn hosekGetRadianceInternal(cfg: *const [9]f64, theta: f64, gamma_a: f64) f64 {
    const ct = math.cos(theta);
    const cg = math.cos(gamma_a);
    const expM = math.exp(cfg[4] * gamma_a);
    const rayM = cg * cg;
    const denom = 1.0 + cfg[8] * cfg[8] - 2.0 * cfg[8] * cg;
    const mieM = (1.0 + rayM) / math.pow(denom, 1.5);
    const zenith = math.sqrt(if (ct > 0.0) ct else 0.0);
    return (1.0 + cfg[0] * math.exp(cfg[1] / (ct + 0.01))) *
        (cfg[2] + cfg[3] * expM + cfg[5] * rayM + cfg[6] * mieM + cfg[7] * zenith);
}

fn hosekRadiance(s: *const HosekSkyState, theta: f64, gamma_a: f64, wavelength: f64) f64 {
    const low_wl_i: i32 = @intFromFloat((wavelength - 320.0) / 40.0);
    if (low_wl_i < 0 or low_wl_i >= 11) return 0.0;
    const low_wl: usize = @intCast(low_wl_i);
    const interp = math.fmod((wavelength - 320.0) / 40.0, 1.0);
    const val_low = hosekGetRadianceInternal(&s.configs[low_wl], theta, gamma_a) *
        s.radiances[low_wl] * s.emission_correction_factor_sky[low_wl];
    if (interp < 1e-6) return val_low;
    var result = (1.0 - interp) * val_low;
    if (low_wl + 1 < 11) {
        result += interp *
            hosekGetRadianceInternal(&s.configs[low_wl + 1], theta, gamma_a) *
            s.radiances[low_wl + 1] * s.emission_correction_factor_sky[low_wl + 1];
    }
    return result;
}

fn hosekSrInternal(s: *const HosekSkyState, turbidity: usize, wl: usize, elevation: f64) f64 {
    const pieces: usize = 45;
    const order: usize = 4;
    var pos_i: i32 = 0;
    if (elevation > 0.0) {
        const p = math.pow(2.0 * elevation / types.pi_d, 1.0 / 3.0) * @as(f64, @floatFromInt(pieces));
        pos_i = if (math.isnan(p)) 0 else @intFromFloat(p);
    }
    if (pos_i < 0) pos_i = 0;
    if (pos_i > 44) pos_i = 44;
    const pos: usize = @intCast(pos_i);
    const frac = @as(f64, @floatFromInt(pos)) / @as(f64, @floatFromInt(pieces));
    const break_x = frac * frac * frac * (types.pi_d * 0.5);
    const base_idx = order * pieces * turbidity + order * (pos + 1) - 1;
    var res: f64 = 0.0;
    const x = elevation - break_x;
    var x_exp: f64 = 1.0;
    for (0..order) |idx| {
        res += x_exp * hosek_data.hosek_solar_datasets[wl][base_idx - idx];
        x_exp *= x;
    }
    return res * s.emission_correction_factor_sun[wl];
}

fn hosekSolarRadianceDirect(s: *const HosekSkyState, wavelength: f64, elevation: f64, gamma_a: f64) f64 {
    const sol_rad_sin = math.sin(s.solar_radius);
    const ar2 = 1.0 / (sol_rad_sin * sol_rad_sin);
    const sg = math.sin(gamma_a);
    const sc2 = 1.0 - ar2 * sg * sg;
    if (sc2 <= 0.0) return 0.0;
    const sample_cos = math.sqrt(sc2);
    if (sample_cos == 0.0) return 0.0;

    var turb_low_i: i32 = @as(i32, @intFromFloat(s.turbidity)) - 1;
    var turb_frac = s.turbidity - @as(f64, @floatFromInt(turb_low_i + 1));
    if (turb_low_i >= 9) {
        turb_low_i = 8;
        turb_frac = 1.0;
    }
    if (turb_low_i < 0) {
        turb_low_i = 0;
        turb_frac = 0.0;
    }
    const turb_low: usize = @intCast(turb_low_i);

    var wl_low_i: i32 = @intFromFloat((wavelength - 320.0) / 40.0);
    var wl_frac = math.fmod(wavelength, 40.0) / 40.0;
    if (wl_low_i >= 10) {
        wl_low_i = 9;
        wl_frac = 1.0;
    }
    if (wl_low_i < 0) {
        wl_low_i = 0;
        wl_frac = 0.0;
    }
    const wl_low: usize = @intCast(wl_low_i);

    const direct =
        (1.0 - turb_frac) * ((1.0 - wl_frac) * hosekSrInternal(s, turb_low, wl_low, elevation) +
            wl_frac * hosekSrInternal(s, turb_low, wl_low + 1, elevation)) +
        turb_frac * ((1.0 - wl_frac) * hosekSrInternal(s, turb_low + 1, wl_low, elevation) +
            wl_frac * hosekSrInternal(s, turb_low + 1, wl_low + 1, elevation));

    var ld: [6]f64 = undefined;
    for (0..6) |idx| {
        ld[idx] = (1.0 - wl_frac) * hosek_data.hosek_limb_darkening[wl_low][idx] +
            wl_frac * hosek_data.hosek_limb_darkening[wl_low + 1][idx];
    }

    const c2 = sample_cos * sample_cos;
    const c3 = c2 * sample_cos;
    const c4 = c2 * c2;
    const c5 = c4 * sample_cos;
    const darkening = ld[0] + ld[1] * sample_cos + ld[2] * c2 + ld[3] * c3 + ld[4] * c4 + ld[5] * c5;
    return direct * darkening;
}

fn hosekSolarRadiance(s: *const HosekSkyState, theta: f64, gamma_a: f64, wavelength: f64) f64 {
    const direct = hosekSolarRadianceDirect(s, wavelength, (types.pi_d * 0.5) - theta, gamma_a);
    const inscatter = hosekRadiance(s, theta, gamma_a, wavelength);
    return direct + inscatter;
}

// ============================================================================
// 10. Usage & Help Text
// ============================================================================

fn printHelpAll() void {
    fs.writeStderr(
        \\usage: imgtool <command> [options]
        \\
        \\where <command> is:
        \\  assemble         Assemble cropped EXR tile images into a single composite image.
        \\  average / avg    Average multiple images matching a prefix or explicit file list.
        \\  bloom            Apply Gaussian glare/bloom to pixels brighter than --level.
        \\  cat              Print pixel values to stdout (--csv, --list, --sort).
        \\  convert          Convert format & process (EXR/PNG/PFM/QOI/HDR, --aces-filmic,
        \\                   --bloomlevel, --bloomscale, --bloomwidth, --bw, --channels, --clamp,
        \\                   --colorspace, --crop, --despike, --flipy, --fp16, --gamma,
        \\                   --maxluminance, --preservecolors, --repeatpix, --scale, --tonemap).
        \\  acesfilmic       Alias for convert --aces-filmic.
        \\  diff             Compare image vs --reference (MAE, MSE, MRSE, RMSE, FLIP).
        \\  error            Compute mean error & variance over a set of images vs --reference.
        \\  falsecolor       Viridis/Inferno/Plasma/Magma heatmap (--colormap, --maxValue, --log, --plusminus, --ramp).
        \\  info             Print resolution, format, colorspace, channel stats, luminance & DR.
        \\  makeemitters     Emit pbrt bilinear area lights for image pixels.
        \\  makeequiarea     Convert lat-long environment map to equal-area parameterization.
        \\  makesky          Generate Hosek-Wilkie spectral sky environment map (ACES2065-1 EXR).
        \\  noisybit         Generate noisy pixel neighborhood CSVs (m.csv, b.csv).
        \\  pad              Pad image border or canvas (--pad, --left/right/top/bottom, --width/height/size, --value, --wrap, --center).
        \\  scalenormalmap   Scale x/y of a normal map (alias: scalen).
        \\  splitn           Create diagonal split-screen composite (and optional --crop sheet).
        \\  whitebalance     Bradford chromatic adaptation (--illuminant, --temperature, --primaries).
        \\  help             Show this help message (or help <command>).
        \\
    );
}

fn cmdHelp(argv: []const []const u8) u8 {
    if (argv.len >= 1) {
        const c = argv[0];
        if (imgStreqCi(c, "info")) {
            fs.writeStderr("usage: imgtool info <image1> [image2 ...]\n");
            return 0;
        }
        if (imgStreqCi(c, "diff")) {
            fs.writeStderr("usage: imgtool diff --reference <ref> [--metric MAE|MSE|MRSE|RMSE|FLIP] [--outfile <out>] [--crop x0,x1,y0,y1] [--channels R,G,B] [--difftol <f>] [--print avg|max|diff|delta|%|all] [--ppd <f>] <image>\n");
            return 0;
        }
        if (imgStreqCi(c, "convert") or imgStreqCi(c, "acesfilmic") or imgStreqCi(c, "aces-filmic")) {
            fs.writeStderr("usage: imgtool convert --outfile <out> [--aces-filmic] [--bloomlevel <f>] [--bloomscale <f>] [--bloomwidth <n>] [--bloomiterations <n>] [--bw] [--channels <csv>] [--clamp <f>] [--colorspace <cs>] [--crop x0,x1,y0,y1] [--despike <f>] [--flipy] [--fp16] [--gamma <f>] [--maxluminance <f>] [--preservecolors] [--repeatpix <n>] [--scale <f>] [--tonemap] <image>\n");
            return 0;
        }
        if (imgStreqCi(c, "makesky")) {
            fs.writeStderr("usage: imgtool makesky --outfile <out.exr> [--albedo <0..1>] [--elevation <0..90>] [--turbidity <1.7..10>] [--resolution <n>]\n");
            return 0;
        }
        if (imgStreqCi(c, "average") or imgStreqCi(c, "avg")) {
            fs.writeStderr("usage: imgtool average --outfile <out> <prefix | file1 file2 ...>\n");
            return 0;
        }
        if (imgStreqCi(c, "assemble")) {
            fs.writeStderr("usage: imgtool assemble --outfile <out.exr> <tile1.exr> [tile2.exr ...]\n");
            return 0;
        }
        if (imgStreqCi(c, "bloom")) {
            fs.writeStderr("usage: imgtool bloom --outfile <out> [--level <f>] [--scale <f>] [--width <odd>] [--iterations <n>] <image>\n");
            return 0;
        }
        if (imgStreqCi(c, "falsecolor")) {
            fs.writeStderr("usage: imgtool falsecolor --outfile <out> [--colormap viridis|inferno|plasma|magma] [--maxValue <f>] [--log] [--plusminus] [--ramp] [image]\n");
            return 0;
        }
        if (imgStreqCi(c, "whitebalance")) {
            fs.writeStderr("usage: imgtool whitebalance --outfile <out> (--temperature <K> | --illuminant <name> | --primaries x,y) <image>\n");
            return 0;
        }
        if (imgStreqCi(c, "pad")) {
            fs.writeStderr("usage: imgtool pad --outfile <out> [--pad <n>] [--left <n>] [--right <n>] [--top <n>] [--bottom <n>] [--width <w>] [--height <h>] [--size w,h] [--value <f>] [--wrap black|clamp|repeat] [--center] <image>\n");
            return 0;
        }
    }
    printHelpAll();
    return 0;
}

// ============================================================================
// 11. Subcommand: info
// ============================================================================

fn fmtToStr(fmt: PixelFmt) []const u8 {
    return switch (fmt) {
        .u8 => "U256",
        .half => "Half",
        .float => "Float",
    };
}

fn printImageStats(out: *StdoutBuf, name: []const u8, doc: *const ImgDoc) void {
    const img = &doc.img;
    const m = &doc.meta;
    var fb0: [64]u8 = undefined;
    var fb1: [64]u8 = undefined;
    var fb2: [64]u8 = undefined;
    var fb3: [64]u8 = undefined;

    out.print("{s}:\n\tresolution ({d}, {d})\n", .{ name, img.width, img.height });
    out.print("\tpixel format: {s}\n", .{fmtToStr(img.fmt)});

    out.writeBytes("\tcolor space : ");
    if (m.has_colorspace) {
        if (!m.custom_colorspace) {
            out.print("{s}\n", .{imgCsGet(m.cs_id).name});
        } else {
            var cbufs: [8][64]u8 = undefined;
            var cslices: [8][]const u8 = undefined;
            for (0..8) |k| cslices[k] = fmtFloatBuf(&cbufs[k], @floatCast(m.chroma[k]), 'f', 0, 6);
            out.print(" r: {s} {s} g: {s} {s} b: {s} {s} w: {s} {s}\n", .{
                cslices[0], cslices[1], cslices[2], cslices[3],
                cslices[4], cslices[5], cslices[6], cslices[7],
            });
        }
    } else {
        out.writeBytes(" (unspecified)\n");
    }

    if (m.has_full_res) {
        out.print("\tfull resolution ({d}, {d})\n", .{ m.full_w, m.full_h });
    }
    if (m.has_pixel_bounds) {
        out.print("\tpixel bounds ({d}, {d}) - ({d}, {d})\n", .{ m.pb_x0, m.pb_y0, m.pb_x1, m.pb_y1 });
    }
    if (m.has_render_time) {
        var s = m.render_time_sec;
        if (math.isfinitef(s) and s >= 0.0 and s < 2.14e9) {
            const hr: i32 = @divTrunc(@as(i32, @intFromFloat(s)), 3600);
            s -= @as(f32, @floatFromInt(hr * 3600));
            const mn: i32 = @divTrunc(@as(i32, @intFromFloat(s)), 60);
            s -= @as(f32, @floatFromInt(mn * 60));
            const s0 = fmtFloatBuf(&fb0, @floatCast(s), 'f', 0, 2);
            const s1 = fmtFloatBuf(&fb1, @floatCast(m.render_time_sec), 'f', 0, 2);
            out.print("\trender time: {d}h {d}m {s}s (total {s}s)\n", .{ hr, mn, s0, s1 });
        } else {
            const s1 = fmtFloatBuf(&fb1, @floatCast(s), 'f', 0, 2);
            out.print("\trender time: {s}s\n", .{s1});
        }
    }
    if (m.has_cam_from_world) {
        out.writeBytes("\tcamera from world: [ ");
        for (0..4) |r| {
            const m0 = fmtFloatBuf(&fb0, @floatCast(m.cam_from_world[r * 4 + 0]), 'g', 0, 6);
            const m1 = fmtFloatBuf(&fb1, @floatCast(m.cam_from_world[r * 4 + 1]), 'g', 0, 6);
            const m2 = fmtFloatBuf(&fb2, @floatCast(m.cam_from_world[r * 4 + 2]), 'g', 0, 6);
            const m3 = fmtFloatBuf(&fb3, @floatCast(m.cam_from_world[r * 4 + 3]), 'g', 0, 6);
            out.print("[ {s}, {s}, {s}, {s} ]{s}", .{ m0, m1, m2, m3, if (r < 3) " " else " ]\n" });
        }
    }
    if (m.has_ndc_from_world) {
        out.writeBytes("\tNDC from world: [ ");
        for (0..4) |r| {
            const m0 = fmtFloatBuf(&fb0, @floatCast(m.ndc_from_world[r * 4 + 0]), 'g', 0, 6);
            const m1 = fmtFloatBuf(&fb1, @floatCast(m.ndc_from_world[r * 4 + 1]), 'g', 0, 6);
            const m2 = fmtFloatBuf(&fb2, @floatCast(m.ndc_from_world[r * 4 + 2]), 'g', 0, 6);
            const m3 = fmtFloatBuf(&fb3, @floatCast(m.ndc_from_world[r * 4 + 3]), 'g', 0, 6);
            out.print("[ {s}, {s}, {s}, {s} ]{s}", .{ m0, m1, m2, m3, if (r < 3) " " else " ]\n" });
        }
    }
    if (m.has_spp) {
        out.print("\tsamples per pixel: {d}\n", .{m.spp});
    }
    if (m.has_mse) {
        const ms = fmtFloatBuf(&fb0, @floatCast(m.mse), 'g', 0, 6);
        out.print("\tMSE vs. reference image: {s}\n", .{ms});
    }
    for (0..m.n_strings) |idx| {
        out.print("\t\"{s}\": \"{s}\"\n", .{ m.strings[idx].key.slice(), m.strings[idx].val.slice() });
    }
    for (0..m.n_strvecs) |idx| {
        out.print("\t\"{s}\": [ ", .{m.strvecs[idx].key.slice()});
        for (0..m.strvecs[idx].count) |j| {
            out.print("\"{s}\" ", .{m.strvecs[idx].vals[j].slice()});
        }
        out.writeBytes("]\n");
    }

    out.writeBytes("\tChannels:\n");
    const npix: usize = @intCast(@as(i64, img.width) * @as(i64, img.height));
    const nc: usize = @intCast(img.n_channels);
    const pix = img.pixels_f32.?;
    var total_neg: i64 = 0;
    for (0..nc) |c| {
        var vmin: f32 = inf_f;
        var vmax: f32 = -inf_f;
        var sum: f64 = 0.0;
        var n_nan: i64 = 0;
        var n_inf: i64 = 0;
        var n_valid: i64 = 0;
        var n_neg: i64 = 0;
        for (0..npix) |idx| {
            const v = pix[idx * nc + c];
            if (math.isnanf(v)) {
                n_nan += 1;
            } else if (math.isinff(v)) {
                n_inf += 1;
            } else {
                if (v < vmin) vmin = v;
                if (v > vmax) vmax = v;
                if (v < 0.0) n_neg += 1;
                sum += @floatCast(v);
                n_valid += 1;
            }
        }
        total_neg += n_neg;
        const avg: f64 = if (n_valid > 0) (sum / @as(f64, @floatFromInt(n_valid))) else 0.0;
        const s_min = fmtFloatBuf(&fb0, @floatCast(vmin), 'g', 12, 6);
        const s_max = fmtFloatBuf(&fb1, @floatCast(vmax), 'g', 12, 6);
        const s_avg = fmtFloatBuf(&fb2, avg, 'g', 12, 6);
        out.writeBytes("\t    ");
        out.writeRightAligned(m.ch_names[c].slice(), 20);
        out.print(": min {s} max {s} avg {s} ({d} infinite, {d} not-a-number)\n", .{ s_min, s_max, s_avg, n_inf, n_nan });
    }

    // Luminance, dynamic range & negative summary
    var cs: ImgCS = undefined;
    m.resolveCs(&cs);
    var rgb_idx: [3]usize = .{ 0, 0, 0 };
    const has_rgb = imgdocFindRgb(doc, &rgb_idx);
    const yr: f32 = toF32(cs.xyz_from_rgb.m[1][0]);
    const yg: f32 = toF32(cs.xyz_from_rgb.m[1][1]);
    const yb: f32 = toF32(cs.xyz_from_rgb.m[1][2]);
    var lum_min: f32 = inf_f;
    var lum_max: f32 = -inf_f;
    var lum_min_pos: f32 = inf_f;
    var lum_sum: f64 = 0.0;
    var lum_valid: i64 = 0;
    for (0..npix) |idx| {
        const p = pix[idx * nc ..];
        const Y: f32 = if (has_rgb) (yr * p[rgb_idx[0]] + yg * p[rgb_idx[1]] + yb * p[rgb_idx[2]]) else p[0];
        if (!math.isfinitef(Y)) continue;
        if (Y < lum_min) lum_min = Y;
        if (Y > lum_max) lum_max = Y;
        if (Y > 0.0 and Y < lum_min_pos) lum_min_pos = Y;
        lum_sum += @floatCast(Y);
        lum_valid += 1;
    }
    const lum_avg: f64 = if (lum_valid > 0) (lum_sum / @as(f64, @floatFromInt(lum_valid))) else 0.0;
    const dr_stops: f64 = if (lum_max > 0.0 and lum_min_pos < inf_f and lum_max >= lum_min_pos)
        math.log2(@as(f64, @floatCast(lum_max)) / @as(f64, @floatCast(lum_min_pos)))
    else
        0.0;
    const sl_min = fmtFloatBuf(&fb0, @floatCast(lum_min), 'g', 0, 6);
    const sl_max = fmtFloatBuf(&fb1, @floatCast(lum_max), 'g', 0, 6);
    const sl_avg = fmtFloatBuf(&fb2, lum_avg, 'g', 0, 6);
    const s_dr = fmtFloatBuf(&fb3, dr_stops, 'f', 0, 2);
    out.print("\tchannel count: {d}, negative values: {d}\n", .{ nc, total_neg });
    out.print("\tluminance: min {s} max {s} avg {s}, dynamic range: {s} stops\n", .{ sl_min, sl_max, sl_avg, s_dr });
}

fn cmdInfo(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    if (argv.len < 1) {
        fs.writeStderr("imgtool info: missing image filename(s).\n");
        return 1;
    }
    var out = StdoutBuf{};
    defer out.flush();
    var rc: u8 = 0;
    for (argv) |fn_arg| {
        var doc = ImgDoc{};
        if (!imgdocRead(allocator, fn_arg, &doc)) {
            eprint("imgtool info: failed to read \"{s}\".\n", .{fn_arg});
            rc = 1;
            continue;
        }
        printImageStats(&out, fn_arg, &doc);
        doc.deinit(allocator);
    }
    return rc;
}

// ============================================================================
// 12. Subcommand: diff (MAE, MSE, MRSE, RMSE, FLIP)
// ============================================================================

fn checkImageCompat(fn1: []const u8, d1: *const ImgDoc, fn2: []const u8, d2: *const ImgDoc) bool {
    if (d1.img.width != d2.img.width or d1.img.height != d2.img.height) {
        eprint("imgtool: {s} ({d},{d}) and {s} ({d},{d}) have different resolutions.\n", .{
            fn1, d1.img.width, d1.img.height, fn2, d2.img.width, d2.img.height,
        });
        return false;
    }
    if (d1.img.n_channels != d2.img.n_channels) {
        eprint("imgtool: {s} ({d} ch) and {s} ({d} ch) have different channel counts.\n", .{
            fn1, d1.img.n_channels, fn2, d2.img.n_channels,
        });
        return false;
    }
    const nc: usize = @intCast(d1.img.n_channels);
    if (d1.meta.n_ch_names == nc and d2.meta.n_ch_names == nc) {
        for (0..nc) |c| {
            if (!std.mem.eql(u8, d1.meta.ch_names[c].slice(), d2.meta.ch_names[c].slice())) {
                eprint("imgtool: {s} and {s} have different channel names (\"{s}\" vs \"{s}\").\n", .{
                    fn1, fn2, d1.meta.ch_names[c].slice(), d2.meta.ch_names[c].slice(),
                });
                return false;
            }
        }
    }
    var cs1: ImgCS = undefined;
    var cs2: ImgCS = undefined;
    d1.meta.resolveCs(&cs1);
    d2.meta.resolveCs(&cs2);
    const c1 = imgCsToChroma8(&cs1);
    const c2 = imgCsToChroma8(&cs2);
    if (!imgChroma8Match(&c1, &c2)) {
        eprint("imgtool: {s} and {s} have different color spaces ({s} vs {s}).\n", .{ fn1, fn2, cs1.name, cs2.name });
        return false;
    }
    return true;
}

fn imgComputePixelMetric(
    allocator: std.mem.Allocator,
    img: *const Image,
    ref: *const Image,
    metric_id: i32,
    err_img: ?*Image,
    out_max_err: ?*f64,
) f64 {
    // metric_id: 0=MAE, 1=MSE, 2=MRSE, 3=RMSE
    const w = img.width;
    const h = img.height;
    const nc: usize = @intCast(img.n_channels);
    const npix: usize = @intCast(@as(i64, w) * @as(i64, h));
    if (err_img) |ei| {
        _ = imgAllocF32(allocator, ei, w, h, img.n_channels, .float);
    }
    var sum_ch: [IMG_MAX_CH]f64 = @splat(0.0);
    var max_e: f64 = 0.0;
    const vpix = img.pixels_f32.?;
    const rpix = ref.pixels_f32.?;
    const epix: ?[]f32 = if (err_img) |ei| ei.pixels_f32 else null;

    for (0..npix) |idx| {
        const vp = vpix[idx * nc ..];
        const rp = rpix[idx * nc ..];
        const ep: ?[]f32 = if (epix) |e_arr| e_arr[idx * nc ..] else null;
        for (0..nc) |c| {
            const d: f64 = @as(f64, @floatCast(vp[c])) - @as(f64, @floatCast(rp[c]));
            const e: f64 = if (metric_id == 0)
                math.fabs(d)
            else if (metric_id == 2) blk: {
                const denom: f64 = @as(f64, @floatCast(rp[c])) + 0.01;
                break :blk (d * d) / (denom * denom);
            } else d * d;
            if (math.isinf(e)) continue;
            sum_ch[c] += e;
            if (e > max_e) max_e = e;
            if (ep) |ep_s| ep_s[c] = @floatCast(e);
        }
    }
    var avg: f64 = 0.0;
    for (0..nc) |c| {
        avg += if (npix > 0) (sum_ch[c] / @as(f64, @floatFromInt(npix))) else 0.0;
    }
    avg /= @as(f64, @floatFromInt(nc));
    if (metric_id == 3) {
        avg = math.safeSqrt(avg);
        max_e = math.safeSqrt(max_e);
    }
    if (out_max_err) |om| om.* = max_e;
    return avg;
}

fn imgMeanAllChannels(img: *const Image) f64 {
    const npix: usize = @intCast(@as(i64, img.width) * @as(i64, img.height));
    const nc: usize = @intCast(img.n_channels);
    if (npix == 0 or nc == 0) return 0.0;
    const tot = npix * nc;
    const pix = img.pixels_f32.?;
    var sum: f64 = 0.0;
    for (0..tot) |idx| sum += @floatCast(pix[idx]);
    return sum / @as(f64, @floatFromInt(tot));
}

fn cmdDiff(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var out_file: ?[]const u8 = null;
    var img_file: ?[]const u8 = null;
    var ref_file: ?[]const u8 = null;
    var metric_opt: ?[]const u8 = "MSE";
    var channels: ?[]const u8 = null;
    var crop_str: ?[]const u8 = null;
    var print_mode: ?[]const u8 = null;
    var difftol: f32 = 0.0;
    var fopt = FlipOptions{};
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &out_file, &err) or
            parseStrFlag(&idx, argv, "reference", &ref_file, &err) or
            parseStrFlag(&idx, argv, "metric", &metric_opt, &err) or
            parseStrFlag(&idx, argv, "channels", &channels, &err) or
            parseStrFlag(&idx, argv, "crop", &crop_str, &err) or
            parseStrFlag(&idx, argv, "print", &print_mode, &err) or
            parseF32Flag(&idx, argv, "difftol", &difftol, &err) or
            parseF32Flag(&idx, argv, "ppd", &fopt.ppd, &err) or
            parseF32Flag(&idx, argv, "monitor-distance", &fopt.monitor_distance, &err) or
            parseF32Flag(&idx, argv, "monitor-width", &fopt.monitor_width, &err) or
            parseF32Flag(&idx, argv, "monitor-resolution-x", &fopt.monitor_res_x, &err))
        {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool diff: unknown flag \"{s}\"\n", .{argv[idx]});
            return 1;
        } else if (img_file == null) {
            img_file = argv[idx];
        } else if (ref_file == null) {
            ref_file = argv[idx];
        } else {
            eprint("imgtool diff: excess argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (img_file == null) {
        fs.writeStderr("imgtool diff: must specify image filename.\n");
        return 1;
    }
    if (ref_file == null) {
        fs.writeStderr("imgtool diff: must specify --reference image.\n");
        return 1;
    }

    const metric = metric_opt orelse "MSE";
    var metric_id: i32 = -1;
    var metric_canon: []const u8 = metric;
    if (imgStreqCi(metric, "MAE")) {
        metric_id = 0;
        metric_canon = "MAE";
    } else if (imgStreqCi(metric, "MSE")) {
        metric_id = 1;
        metric_canon = "MSE";
    } else if (imgStreqCi(metric, "MRSE")) {
        metric_id = 2;
        metric_canon = "MRSE";
    } else if (imgStreqCi(metric, "RMSE")) {
        metric_id = 3;
        metric_canon = "RMSE";
    } else if (imgStreqCi(metric, "FLIP")) {
        metric_id = 4;
        metric_canon = "FLIP";
    } else {
        eprint("imgtool diff: --metric \"{s}\" must be MAE, MSE, MRSE, RMSE, or FLIP.\n", .{metric});
        return 1;
    }

    var cw = [4]i32{ -1, 0, -1, 0 };
    if (crop_str) |cs| {
        if (!imgParseCsvI32(cs, &cw)) {
            eprint("imgtool diff: invalid --crop \"{s}\" (expected x0,x1,y0,y1).\n", .{cs});
            return 1;
        }
        if (cw[1] < 0) cw[1] = cw[0] - cw[1];
        if (cw[3] < 0) cw[3] = cw[2] - cw[3];
    }

    var ref_doc = ImgDoc{};
    if (!imgdocRead(allocator, ref_file.?, &ref_doc)) {
        eprint("imgtool diff: failed to read \"{s}\".\n", .{ref_file.?});
        return 1;
    }
    defer ref_doc.deinit(allocator);

    var img_doc = ImgDoc{};
    if (!imgdocRead(allocator, img_file.?, &img_doc)) {
        eprint("imgtool diff: failed to read \"{s}\".\n", .{img_file.?});
        return 1;
    }
    defer img_doc.deinit(allocator);

    var sel_ch = channels;
    if (sel_ch == null) {
        var dummy: [3]usize = .{ 0, 0, 0 };
        if (imgdocFindRgb(&ref_doc, &dummy) and imgdocFindRgb(&img_doc, &dummy)) {
            sel_ch = "R,G,B";
        }
    }
    if (sel_ch) |sc| {
        if (!imgdocSelectChannelsCsv(allocator, &ref_doc, sc)) {
            eprint("imgtool diff: {s} does not have \"{s}\" channels.\n", .{ ref_file.?, sc });
            return 1;
        }
        if (!imgdocSelectChannelsCsv(allocator, &img_doc, sc)) {
            eprint("imgtool diff: {s} does not have \"{s}\" channels.\n", .{ img_file.?, sc });
            return 1;
        }
    }

    if (cw[0] >= 0 and cw[2] >= 0) {
        if (!imgCropInplace(allocator, &ref_doc.img, cw[0], cw[2], cw[1], cw[3]) or
            !imgCropInplace(allocator, &img_doc.img, cw[0], cw[2], cw[1], cw[3]))
        {
            eprint("imgtool diff: crop window ({d},{d})-({d},{d}) out of bounds.\n", .{ cw[0], cw[2], cw[1], cw[3] });
            return 1;
        }
    }

    if (!checkImageCompat(img_file.?, &img_doc, ref_file.?, &ref_doc)) return 1;

    // Clamp Infs to 0 (matching v4)
    const tot: usize = @intCast(@as(i64, img_doc.img.width) * @as(i64, img_doc.img.height) * @as(i64, img_doc.img.n_channels));
    const ipix = img_doc.img.pixels_f32.?;
    const rpix = ref_doc.img.pixels_f32.?;
    var n_clamped: i32 = 0;
    var n_ref_clamped: i32 = 0;
    for (0..tot) |k| {
        if (math.isinff(ipix[k])) {
            ipix[k] = 0.0;
            n_clamped += 1;
        }
        if (math.isinff(rpix[k])) {
            rpix[k] = 0.0;
            n_ref_clamped += 1;
        }
    }
    if (n_clamped > 0) eprint("Warning: {s}: clamped {d} infinite pixel values.\n", .{ img_file.?, n_clamped });
    if (n_ref_clamped > 0) eprint("Warning: {s}: clamped {d} infinite pixel values.\n", .{ ref_file.?, n_ref_clamped });

    const ref_avg = imgMeanAllChannels(&ref_doc.img);
    const img_avg = imgMeanAllChannels(&img_doc.img);

    var err_doc = ImgDoc{};
    defer err_doc.deinit(allocator);
    err_doc.meta = img_doc.meta;
    var err_val: f64 = 0.0;
    var max_err: f64 = 0.0;

    if (metric_id == 4) {
        if (ref_doc.img.n_channels != 3) {
            fs.writeStderr("imgtool diff: FLIP requires 3-channel RGB images.\n");
            return 1;
        }
        for (0..tot) |k| {
            ipix[k] = f32Clamp(ipix[k], 0.0, 1.0);
            rpix[k] = f32Clamp(rpix[k], 0.0, 1.0);
        }
        if (!imgAllocF32(allocator, &err_doc.img, img_doc.img.width, img_doc.img.height, 1, .float)) return 1;
        err_doc.meta.ch_names[0].set("Error");
        err_doc.meta.n_ch_names = 1;
        if (!imgComputeFlip(allocator, ipix, rpix, err_doc.img.pixels_f32.?, img_doc.img.width, img_doc.img.height, fopt)) {
            return 1;
        }
        const npix: usize = @intCast(@as(i64, img_doc.img.width) * @as(i64, img_doc.img.height));
        const ep = err_doc.img.pixels_f32.?;
        var sum: f64 = 0.0;
        for (0..npix) |k| {
            const v: f64 = @floatCast(ep[k]);
            sum += v;
            if (v > max_err) max_err = v;
        }
        err_val = if (npix > 0) (sum / @as(f64, @floatFromInt(npix))) else 0.0;
    } else {
        err_val = imgComputePixelMetric(
            allocator,
            &img_doc.img,
            &ref_doc.img,
            metric_id,
            if (out_file != null) &err_doc.img else null,
            &max_err,
        );
    }

    const delta: f64 = if (ref_avg != 0.0) (100.0 * (img_avg - ref_avg) / ref_avg) else 0.0;
    const same = (err_val <= @as(f64, @floatCast(difftol)) and !math.isnan(err_val) and !math.isnan(max_err));

    var out = StdoutBuf{};
    defer out.flush();
    var b0: [64]u8 = undefined;
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    var b3: [64]u8 = undefined;
    var b4: [64]u8 = undefined;

    if (print_mode) |pm| {
        if (imgStreqCi(pm, "avg")) {
            out.print("{s} / {s}\n", .{
                fmtFloatBuf(&b0, img_avg, 'g', 0, 8),
                fmtFloatBuf(&b1, ref_avg, 'g', 0, 8),
            });
        } else if (imgStreqCi(pm, "max")) {
            out.print("{s}\n", .{fmtFloatBuf(&b0, max_err, 'g', 0, 8)});
        } else if (imgStreqCi(pm, "diff")) {
            out.print("{s}\n", .{fmtFloatBuf(&b0, err_val, 'g', 0, 8)});
        } else if (imgStreqCi(pm, "%") or imgStreqCi(pm, "delta")) {
            out.print("{s}%\n", .{fmtFloatBuf(&b0, delta, 'g', 0, 8)});
        } else {
            out.print("avg = {s} / {s} ({s}% delta), {s} = {s}, max = {s}\n", .{
                fmtFloatBuf(&b0, img_avg, 'g', 0, 8),
                fmtFloatBuf(&b1, ref_avg, 'g', 0, 8),
                fmtFloatBuf(&b2, delta, 'g', 0, 8),
                metric_canon,
                fmtFloatBuf(&b3, err_val, 'g', 0, 8),
                fmtFloatBuf(&b4, max_err, 'g', 0, 8),
            });
        }
    } else if (!same) {
        out.print("Images differ:\n\t{s} {s}\n\tavg = {s} / {s} ({s}% delta), {s} = {s}\n", .{
            img_file.?,
            ref_file.?,
            fmtFloatBuf(&b0, img_avg, 'g', 0, 8),
            fmtFloatBuf(&b1, ref_avg, 'g', 0, 8),
            fmtFloatBuf(&b2, delta, 'g', 0, 8),
            metric_canon,
            fmtFloatBuf(&b3, err_val, 'g', 0, 8),
        });
    }

    var rc: u8 = if (same) 0 else 1;
    if (out_file != null and (!same or print_mode != null)) {
        if (!imgdocWrite(allocator, out_file.?, &err_doc, false)) rc = 1;
    }
    return rc;
}

// ============================================================================
// 13. Subcommand: convert (and acesfilmic / aces-filmic alias)
// ============================================================================

inline fn acesFilmicCurve(x: f32) f32 {
    if (!(x > 0.0)) return 0.0;
    if (!math.isfinitef(x) or x >= 1e9) return 1.0;
    const num = x * (2.51 * x + 0.03);
    const den = x * (2.43 * x + 0.59) + 0.14;
    return f32Clamp(num / den, 0.0, 1.0);
}

fn cmdConvert(allocator: std.mem.Allocator, argv: []const []const u8, force_aces: bool) u8 {
    var aces_filmic = force_aces;
    var scale: f32 = 1.0;
    var gamma_val: f32 = 1.0;
    var repeat: i32 = 1;
    var flipy = false;
    var tonemap = false;
    var preserve_colors = false;
    var bw = false;
    var fp16 = false;
    var max_y: f32 = 1.0;
    var despike_limit: f32 = inf_f;
    var clamp_val: f32 = inf_f;
    var bloom_level: f32 = inf_f;
    var bloom_scale: f32 = 0.3;
    var bloom_width: i32 = 15;
    var bloom_iters: i32 = 5;
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var cs_name: ?[]const u8 = null;
    var ch_names: ?[]const u8 = null;
    var crop_str: ?[]const u8 = null;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseBoolFlag(&idx, argv, "acesfilmic", &aces_filmic, &err) or
            parseBoolFlag(&idx, argv, "aces-filmic", &aces_filmic, &err) or
            parseF32Flag(&idx, argv, "bloomlevel", &bloom_level, &err) or
            parseF32Flag(&idx, argv, "bloomscale", &bloom_scale, &err) or
            parseI32Flag(&idx, argv, "bloomwidth", &bloom_width, &err) or
            parseI32Flag(&idx, argv, "bloomiterations", &bloom_iters, &err) or
            parseBoolFlag(&idx, argv, "bw", &bw, &err) or
            parseStrFlag(&idx, argv, "channels", &ch_names, &err) or
            parseF32Flag(&idx, argv, "clamp", &clamp_val, &err) or
            parseStrFlag(&idx, argv, "colorspace", &cs_name, &err) or
            parseStrFlag(&idx, argv, "crop", &crop_str, &err) or
            parseF32Flag(&idx, argv, "despike", &despike_limit, &err) or
            parseBoolFlag(&idx, argv, "fp16", &fp16, &err) or
            parseBoolFlag(&idx, argv, "flipy", &flipy, &err) or
            parseF32Flag(&idx, argv, "gamma", &gamma_val, &err) or
            parseF32Flag(&idx, argv, "maxluminance", &max_y, &err) or
            parseStrFlag(&idx, argv, "outfile", &out_file, &err) or
            parseBoolFlag(&idx, argv, "preservecolors", &preserve_colors, &err) or
            parseI32Flag(&idx, argv, "repeatpix", &repeat, &err) or
            parseF32Flag(&idx, argv, "scale", &scale, &err) or
            parseBoolFlag(&idx, argv, "tonemap", &tonemap, &err))
        {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] != '-' and in_file == null) {
            in_file = argv[idx];
        } else {
            eprint("imgtool convert: unknown argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (max_y <= 0.0) {
        fs.writeStderr("imgtool convert: --maxluminance must be > 0\n");
        return 1;
    }
    if (repeat <= 0) {
        fs.writeStderr("imgtool convert: --repeatpix must be > 0\n");
        return 1;
    }
    if (scale == 0.0) {
        fs.writeStderr("imgtool convert: --scale must be non-zero\n");
        return 1;
    }
    if (out_file == null) {
        fs.writeStderr("imgtool convert: --outfile must be specified\n");
        return 1;
    }
    if (in_file == null) {
        fs.writeStderr("imgtool convert: input filename not specified\n");
        return 1;
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool convert: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    // Drop AOV channels automatically when converting to non-EXR format (matches v4)
    if (ch_names == null and !imgEndsWithCi(out_file.?, ".exr")) {
        var has_aovs = false;
        for (0..doc.meta.n_ch_names) |c| {
            const cn = doc.meta.ch_names[c].slice();
            if (!std.mem.eql(u8, cn, "R") and !std.mem.eql(u8, cn, "G") and
                !std.mem.eql(u8, cn, "B") and !std.mem.eql(u8, cn, "A") and !std.mem.eql(u8, cn, "Y"))
            {
                has_aovs = true;
                break;
            }
        }
        if (has_aovs) {
            eprint("Warning: {s} has non-RGBA channels; converting RGB only.\n", .{in_file.?});
            ch_names = "R,G,B";
        }
    }
    if (ch_names) |cn| {
        if (!imgdocSelectChannelsCsv(allocator, &doc, cn)) {
            eprint("imgtool convert: {s} doesn't have channels \"{s}\".\n", .{ in_file.?, cn });
            return 1;
        }
    }

    // Crop
    if (crop_str) |cs| {
        var cw: [4]i32 = undefined;
        if (!imgParseCsvI32(cs, &cw)) {
            eprint("imgtool convert: invalid --crop \"{s}\".\n", .{cs});
            return 1;
        }
        if (cw[1] < 0) cw[1] = cw[0] - cw[1];
        if (cw[3] < 0) cw[3] = cw[2] - cw[3];
        if (cw[0] >= 0 and cw[2] >= 0) {
            const fw = if (doc.meta.has_full_res) doc.meta.full_w else doc.img.width;
            const fh = if (doc.meta.has_full_res) doc.meta.full_h else doc.img.height;
            const ox = if (doc.meta.has_pixel_bounds) doc.meta.pb_x0 else 0;
            const oy = if (doc.meta.has_pixel_bounds) doc.meta.pb_y0 else 0;
            if (!imgCropInplace(allocator, &doc.img, cw[0] - ox, cw[2] - oy, cw[1] - ox, cw[3] - oy)) {
                eprint("imgtool convert: crop bounds ({d},{d})-({d},{d}) out of range.\n", .{ cw[0], cw[2], cw[1], cw[3] });
                return 1;
            }
            doc.meta.has_full_res = true;
            doc.meta.full_w = fw;
            doc.meta.full_h = fh;
            doc.meta.has_pixel_bounds = true;
            doc.meta.pb_x0 = cw[0];
            doc.meta.pb_y0 = cw[2];
            doc.meta.pb_x1 = cw[1];
            doc.meta.pb_y1 = cw[3];
        }
    }

    const n_mod: i32 = @as(i32, if (cs_name != null) 1 else 0) +
        @as(i32, if (scale != 1.0) 1 else 0) +
        @as(i32, if (gamma_val != 1.0) 1 else 0) +
        @as(i32, if (tonemap) 1 else 0) +
        @as(i32, if (preserve_colors) 1 else 0) +
        @as(i32, if (aces_filmic) 1 else 0) +
        @as(i32, if (bloom_level < inf_f) 1 else 0);
    if (n_mod > 1 and doc.img.fmt != .float) doc.img.fmt = .float;

    const w = doc.img.width;
    const h = doc.img.height;
    const nc: usize = @intCast(doc.img.n_channels);
    const npix: usize = @intCast(@as(i64, w) * @as(i64, h));

    if (clamp_val < inf_f) {
        const pix = doc.img.pixels_f32.?;
        for (0..npix) |pidx| {
            const p = pix[pidx * nc ..][0..nc];
            var mx: f32 = 0.0;
            for (0..nc) |c| if (math.isfinitef(p[c]) and p[c] > mx) {
                mx = p[c];
            };
            if (mx > clamp_val) {
                const s = clamp_val / mx;
                for (0..nc) |c| p[c] *= s;
            }
        }
    }

    if (cs_name) |csn| {
        var dst_id: ImgColorSpace = .srgb;
        const dst_cs = imgCsFindStrict(csn, &dst_id) orelse {
            eprint("imgtool convert: unknown color space \"{s}\".\n", .{csn});
            return 1;
        };
        var rgb_idx: [3]usize = .{ 0, 0, 0 };
        if (!imgdocFindRgb(&doc, &rgb_idx)) {
            eprint("imgtool convert: {s} doesn't have R, G, B channels.\n", .{in_file.?});
            return 1;
        }
        var src_cs: ImgCS = undefined;
        doc.meta.resolveCs(&src_cs);
        const m = imgConvertCsMat(&src_cs, dst_cs);
        const pix = doc.img.pixels_f32.?;
        for (0..npix) |pidx| {
            const p = pix[pidx * nc ..];
            const rgb = m.mulVec(Vec3.init(toFloat(p[rgb_idx[0]]), toFloat(p[rgb_idx[1]]), toFloat(p[rgb_idx[2]])));
            p[rgb_idx[0]] = toF32(rgb.x);
            p[rgb_idx[1]] = toF32(rgb.y);
            p[rgb_idx[2]] = toF32(rgb.z);
        }
        doc.meta.setStdCs(dst_id);
        doc.img.colorspace = dst_id;
    }

    if (bw) {
        const pix = doc.img.pixels_f32.?;
        const inv_nc: f32 = 1.0 / @as(f32, @floatFromInt(nc));
        for (0..npix) |pidx| {
            const p = pix[pidx * nc ..][0..nc];
            var sum: f32 = 0.0;
            for (0..nc) |c| sum += p[c];
            const avg = sum * inv_nc;
            for (0..nc) |c| p[c] = avg;
        }
    }

    if (despike_limit < inf_f) {
        var filtered = Image{};
        if (!imgClone(allocator, &doc.img, &filtered)) return 1;
        const src_p = doc.img.pixels_f32.?;
        const dst_p = filtered.pixels_f32.?;
        var despiked: i32 = 0;
        var nb_vals: [9][IMG_MAX_CH]f32 = undefined;
        var nb_avg: [9]f32 = undefined;
        const wu: usize = @intCast(w);
        const hu: usize = @intCast(h);
        const inv_nc: f32 = 1.0 / @as(f32, @floatFromInt(nc));

        for (0..hu) |yu| {
            const y: i32 = @intCast(yu);
            for (0..wu) |xu| {
                const x: i32 = @intCast(xu);
                const cp = src_p[(yu * wu + xu) * nc ..];
                var avg: f32 = 0.0;
                for (0..nc) |c| avg += cp[c];
                avg *= inv_nc;
                if (avg < despike_limit) continue;

                despiked += 1;
                var nv: usize = 0;
                var dy: i32 = -1;
                while (dy <= 1) : (dy += 1) {
                    if (y + dy < 0 or y + dy >= h) continue;
                    var dx: i32 = -1;
                    while (dx <= 1) : (dx += 1) {
                        if (x + dx < 0 or x + dx >= w) continue;
                        const ny: usize = @intCast(y + dy);
                        const nx: usize = @intCast(x + dx);
                        const np = src_p[(ny * wu + nx) * nc ..];
                        var s: f32 = 0.0;
                        for (0..nc) |c| {
                            nb_vals[nv][c] = np[c];
                            s += np[c];
                        }
                        nb_avg[nv] = s * inv_nc;
                        nv += 1;
                    }
                }
                var ord: [9]usize = undefined;
                for (0..nv) |k| ord[k] = k;
                for (1..nv) |a| {
                    const key = ord[a];
                    var b: isize = @as(isize, @intCast(a)) - 1;
                    while (b >= 0 and nb_avg[ord[@intCast(b)]] > nb_avg[key]) {
                        ord[@intCast(b + 1)] = ord[@intCast(b)];
                        b -= 1;
                    }
                    ord[@intCast(b + 1)] = key;
                }
                const mid = ord[nv / 2];
                const dp = dst_p[(yu * wu + xu) * nc ..];
                for (0..nc) |c| dp[c] = nb_vals[mid][c];
            }
        }
        doc.img.deinit(allocator);
        doc.img = filtered;
        eprint("{s}: despiked {d} pixels\n", .{ in_file.?, despiked });
    }

    if (bloom_level < inf_f) {
        var surv: i32 = 0;
        if (!imgApplyBloom(allocator, &doc.img, bloom_level, bloom_scale, bloom_width, bloom_iters, &surv)) {
            if (surv == 0) {
                var fb: [64]u8 = undefined;
                eprint("Warning: No pixels were above bloom threshold {s}\n", .{fmtFloatBuf(&fb, @floatCast(bloom_level), 'f', 0, 6)});
            }
        }
    }

    if (scale != 1.0) {
        const pix = doc.img.pixels_f32.?;
        const tot = npix * nc;
        for (0..tot) |k| pix[k] *= scale;
    }

    if (gamma_val != 1.0) {
        const pix = doc.img.pixels_f32.?;
        const tot = npix * nc;
        for (0..tot) |k| pix[k] = math.powf(f32Max(0.0, pix[k]), gamma_val);
    }

    if (tonemap) {
        const pix = doc.img.pixels_f32.?;
        const inv_my2 = 1.0 / (max_y * max_y);
        const inv_nc: f32 = 1.0 / @as(f32, @floatFromInt(nc));
        for (0..npix) |pidx| {
            const p = pix[pidx * nc ..][0..nc];
            var lum: f32 = 0.0;
            for (0..nc) |c| lum += p[c];
            lum *= inv_nc;
            const s = (1.0 + lum * inv_my2) / (1.0 + lum);
            for (0..nc) |c| p[c] *= s;
        }
    }

    if (preserve_colors) {
        const pix = doc.img.pixels_f32.?;
        for (0..npix) |pidx| {
            const p = pix[pidx * nc ..][0..nc];
            var mx: f32 = 0.0;
            for (0..nc) |c| if (math.isfinitef(p[c]) and p[c] > mx) {
                mx = p[c];
            };
            if (mx > 1.0) {
                const inv = 1.0 / mx;
                for (0..nc) |c| p[c] *= inv;
            }
        }
    }

    if (aces_filmic) {
        const pix = doc.img.pixels_f32.?;
        const tot = npix * nc;
        for (0..tot) |k| pix[k] = acesFilmicCurve(pix[k]);
    }

    if (repeat > 1) {
        const nw64 = @as(i64, w) * @as(i64, repeat);
        const nh64 = @as(i64, h) * @as(i64, repeat);
        if (nw64 > std.math.maxInt(i32) or nh64 > std.math.maxInt(i32)) {
            eprint("imgtool convert: --repeatpix {d} overflows image dimensions.\n", .{repeat});
            return 1;
        }
        const nw: i32 = @intCast(nw64);
        const nh: i32 = @intCast(nh64);
        var scaled = Image{};
        if (!imgAllocF32(allocator, &scaled, nw, nh, doc.img.n_channels, doc.img.fmt)) return 1;
        scaled.colorspace = doc.img.colorspace;
        const nwu: usize = @intCast(nw);
        const nhu: usize = @intCast(nh);
        const wu: usize = @intCast(w);
        const repu: usize = @intCast(repeat);
        const src_p = doc.img.pixels_f32.?;
        const dst_p = scaled.pixels_f32.?;
        for (0..nhu) |y| {
            const yy = y / repu;
            for (0..nwu) |x| {
                const xx = x / repu;
                const sp = src_p[(yy * wu + xx) * nc ..][0..nc];
                const dp = dst_p[(y * nwu + x) * nc ..][0..nc];
                @memcpy(dp, sp);
            }
        }
        doc.img.deinit(allocator);
        doc.img = scaled;
        if (doc.meta.has_full_res) {
            const fw64 = @as(i64, doc.meta.full_w) * @as(i64, repeat);
            const fh64 = @as(i64, doc.meta.full_h) * @as(i64, repeat);
            if (fw64 <= std.math.maxInt(i32) and fh64 <= std.math.maxInt(i32)) {
                doc.meta.full_w = @intCast(fw64);
                doc.meta.full_h = @intCast(fh64);
            } else {
                doc.meta.has_full_res = false;
            }
        }
        if (doc.meta.has_pixel_bounds) {
            const bx0 = @as(i64, doc.meta.pb_x0) * @as(i64, repeat);
            const by0 = @as(i64, doc.meta.pb_y0) * @as(i64, repeat);
            const bx1 = @as(i64, doc.meta.pb_x1) * @as(i64, repeat);
            const by1 = @as(i64, doc.meta.pb_y1) * @as(i64, repeat);
            if (bx0 >= std.math.minInt(i32) and bx1 <= std.math.maxInt(i32) and
                by0 >= std.math.minInt(i32) and by1 <= std.math.maxInt(i32))
            {
                doc.meta.pb_x0 = @intCast(bx0);
                doc.meta.pb_y0 = @intCast(by0);
                doc.meta.pb_x1 = @intCast(bx1);
                doc.meta.pb_y1 = @intCast(by1);
            } else {
                doc.meta.has_pixel_bounds = false;
            }
        }
    }

    if (flipy) {
        imgFlipYInplace(allocator, &doc.img);
        if (doc.meta.has_pixel_bounds and doc.meta.has_full_res) {
            const by0 = doc.meta.full_h - doc.meta.pb_y1;
            const by1 = doc.meta.full_h - doc.meta.pb_y0;
            doc.meta.pb_y0 = by0;
            doc.meta.pb_y1 = by1;
        }
    }

    if (fp16) doc.img.fmt = .half;

    // Strip renderTime / spp / MSE metadata on convert (matching v4 outMetadata)
    doc.meta.has_render_time = false;
    doc.meta.has_spp = false;
    doc.meta.has_mse = false;

    return if (imgdocWrite(allocator, out_file.?, &doc, fp16)) 0 else 1;
}

// ============================================================================
// 14. Subcommand: makesky (Hosek-Wilkie Spectral Sky -> Equal-Area ACES EXR)
// ============================================================================

const MakeSkyCtx = struct {
    state: *const HosekSkyState,
    cs: *const ImgCS,
    sun_dir: Vec3,
    res: usize,
    lambda: [13]f32,
    pixels: []f32,
};

fn makeskyRows(ctx: *const MakeSkyCtx, y0: usize, y1: usize) void {
    const res = ctx.res;
    const inv_res: f32 = 1.0 / @as(f32, @floatFromInt(res));
    var skyv: [13]f32 = undefined;

    for (y0..y1) |iy| {
        const y: f32 = (@as(f32, @floatFromInt(iy)) + 0.5) * inv_res;
        const row = ctx.pixels[iy * res * 3 ..];
        for (0..res) |ix| {
            const x: f32 = (@as(f32, @floatFromInt(ix)) + 0.5) * inv_res;
            const v = vecmath.equalAreaSquareToSphere(Vec2.init(toFloat(x), toFloat(y)));
            if (v.z <= 0.0) continue;

            const theta: f64 = @floatCast(vecmath.sphericalTheta(v));
            const gamma_a: f64 = @floatCast(math.cfSafeAcos(v.dot(ctx.sun_dir)));
            for (0..13) |k| {
                skyv[k] = @floatCast(hosekSolarRadiance(ctx.state, theta, gamma_a, @floatCast(ctx.lambda[k])));
            }

            const xyz = imgPwlToXyzZeroOutside(&ctx.lambda, &skyv);
            const rgb = ctx.cs.rgb_from_xyz.mulVec(xyz);
            row[ix * 3 + 0] = toF32(rgb.x);
            row[ix * 3 + 1] = toF32(rgb.y);
            row[ix * 3 + 2] = toF32(rgb.z);
        }
    }
}

fn cmdMakesky(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var outfile: ?[]const u8 = null;
    var albedo: f32 = 0.5;
    var turbidity: f32 = 3.0;
    var elevation_deg: f32 = 10.0;
    var resolution: i32 = 2048;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &outfile, &err) or
            parseF32Flag(&idx, argv, "albedo", &albedo, &err) or
            parseF32Flag(&idx, argv, "turbidity", &turbidity, &err) or
            parseF32Flag(&idx, argv, "elevation", &elevation_deg, &err) or
            parseI32Flag(&idx, argv, "resolution", &resolution, &err))
        {
            if (err) return 1;
        } else {
            eprint("imgtool makesky: invalid argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (outfile == null) {
        fs.writeStderr("imgtool makesky: --outfile must be specified.\n");
        return 1;
    }
    if (!(albedo >= 0.0 and albedo <= 1.0)) {
        fs.writeStderr("imgtool makesky: --albedo must be in [0, 1].\n");
        return 1;
    }
    if (!(turbidity >= 1.7 and turbidity <= 10.0)) {
        fs.writeStderr("imgtool makesky: --turbidity must be in [1.7, 10].\n");
        return 1;
    }
    if (!(elevation_deg >= 0.0 and elevation_deg <= 90.0)) {
        fs.writeStderr("imgtool makesky: --elevation must be in [0, 90].\n");
        return 1;
    }
    if (resolution < 1) {
        fs.writeStderr("imgtool makesky: --resolution must be >= 1.\n");
        return 1;
    }

    const elevation: Float = vecmath.radians(toFloat(elevation_deg));
    const sun_dir = Vec3.init(0.0, math.cfCos(elevation), math.cfSin(elevation));

    var doc = ImgDoc{};
    if (!imgAllocF32(allocator, &doc.img, resolution, resolution, 3, .float)) return 1;
    defer doc.deinit(allocator);
    doc.meta.setDefaultChannels(3);
    doc.meta.setStdCs(.aces2065_1);
    doc.img.colorspace = .aces2065_1;

    var state = HosekSkyState{};
    hosekStateInit(&state, @floatCast(elevation), @floatCast(turbidity), @floatCast(albedo));

    var ctx = MakeSkyCtx{
        .state = &state,
        .cs = imgCsGet(.aces2065_1),
        .sun_dir = sun_dir,
        .res = @intCast(resolution),
        .lambda = undefined,
        .pixels = doc.img.pixels_f32.?,
    };
    for (0..13) |k| {
        ctx.lambda[k] = f32Lerp(@as(f32, @floatFromInt(k)) / 12.0, 320.0, 720.0);
    }

    const res_u: usize = @intCast(resolution);
    if (resolution >= 64) {
        thread.parallelFor(res_u, 4, &ctx, makeskyRows);
    } else {
        makeskyRows(&ctx, 0, res_u);
    }

    var fb: [64]u8 = undefined;
    doc.meta.addStrVec1("makesky.albedo", fmtFloatBuf(&fb, @floatCast(albedo), 'f', 0, 6));
    doc.meta.addStrVec1("makesky.elevation", fmtFloatBuf(&fb, @floatCast(elevation), 'f', 0, 6));
    doc.meta.addStrVec1("makesky.turbidity", fmtFloatBuf(&fb, @floatCast(turbidity), 'f', 0, 6));

    return if (imgdocWrite(allocator, outfile.?, &doc, false)) 0 else 1;
}

// ============================================================================
// 15. Subcommand: average / avg
// ============================================================================

fn cmdAverage(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var outfile: ?[]const u8 = null;
    var pos_args = StrList{};
    defer pos_args.deinit(allocator);
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &outfile, &err)) {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool average: unknown argument \"{s}\"\n", .{argv[idx]});
            return 1;
        } else {
            pos_args.pushDupe(allocator, argv[idx]) catch return 1;
        }
    }

    if (pos_args.items.items.len == 0) {
        fs.writeStderr("imgtool average: must provide base filename prefix or image files.\n");
        return 1;
    }
    if (outfile == null) {
        fs.writeStderr("imgtool average: must provide --outfile.\n");
        return 1;
    }

    var files = StrList{};
    defer files.deinit(allocator);
    if (pos_args.items.items.len == 1) {
        _ = imgMatchingFilenames(allocator, pos_args.items.items[0], &files);
        if (files.items.items.len == 0 and fs.fileExists(pos_args.items.items[0])) {
            files.pushDupe(allocator, pos_args.items.items[0]) catch return 1;
        }
        if (files.items.items.len == 0) {
            eprint("imgtool average: {s}: no matching filenames!\n", .{pos_args.items.items[0]});
            return 1;
        }
    } else {
        files = pos_args;
        pos_args = .{};
    }

    var avg_doc = ImgDoc{};
    defer avg_doc.deinit(allocator);
    var acc: []f64 = &.{};
    defer if (acc.len > 0) allocator.free(acc);
    var tot: usize = 0;

    for (files.items.items, 0..) |fname, fi| {
        var cur = ImgDoc{};
        if (!imgdocRead(allocator, fname, &cur)) {
            eprint("imgtool average: failed to read \"{s}\".\n", .{fname});
            return 1;
        }
        defer cur.deinit(allocator);

        if (fi == 0) {
            if (!imgAllocF32(allocator, &avg_doc.img, cur.img.width, cur.img.height, cur.img.n_channels, .float)) {
                return 1;
            }
            avg_doc.meta = cur.meta;
            avg_doc.meta.has_render_time = false;
            avg_doc.meta.has_spp = false;
            avg_doc.meta.has_mse = false;
            tot = @intCast(@as(i64, cur.img.width) * @as(i64, cur.img.height) * @as(i64, cur.img.n_channels));
            acc = allocator.alloc(f64, tot) catch return 1;
            @memset(acc, 0.0);
        } else if (!checkImageCompat(fname, &cur, files.items.items[0], &avg_doc)) {
            return 1;
        }

        const cpix = cur.img.pixels_f32.?;
        for (0..tot) |k| {
            const v = cpix[k];
            if (math.isnanf(v)) {
                eprint("imgtool average: NaN pixel in \"{s}\".\n", .{fname});
                return 1;
            }
            if (!math.isinff(v)) acc[k] += @floatCast(v);
        }
    }

    const inv_n = 1.0 / @as(f64, @floatFromInt(files.items.items.len));
    const apix = avg_doc.img.pixels_f32.?;
    for (0..tot) |k| apix[k] = @floatCast(acc[k] * inv_n);

    return if (imgdocWrite(allocator, outfile.?, &avg_doc, false)) 0 else 1;
}

// ============================================================================
// 16. Subcommand: assemble
// ============================================================================

fn cmdAssemble(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var outfile: ?[]const u8 = null;
    var infiles = StrList{};
    defer infiles.deinit(allocator);
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &outfile, &err)) {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool assemble: unknown flag \"{s}\"\n", .{argv[idx]});
            return 1;
        } else {
            infiles.pushDupe(allocator, argv[idx]) catch return 1;
        }
    }

    if (infiles.items.items.len == 0) {
        fs.writeStderr("imgtool assemble: no input filenames provided.\n");
        return 1;
    }
    if (outfile == null) {
        fs.writeStderr("imgtool assemble: --outfile not provided.\n");
        return 1;
    }

    var full_doc = ImgDoc{};
    defer full_doc.deinit(allocator);
    var seen: []u8 = &.{};
    defer if (seen.len > 0) allocator.free(seen);
    var seen_mult: i64 = 0;

    for (infiles.items.items) |fn_arg| {
        if (!imgEndsWithCi(fn_arg, ".exr")) {
            eprint("imgtool assemble: only EXR images include bounding boxes needed for assemble ({s}).\n", .{fn_arg});
            return 1;
        }
        var tile = ImgDoc{};
        if (!imgdocRead(allocator, fn_arg, &tile)) {
            eprint("imgtool assemble: failed to read \"{s}\".\n", .{fn_arg});
            continue;
        }
        defer tile.deinit(allocator);

        if (!tile.meta.has_full_res or !tile.meta.has_pixel_bounds) {
            eprint("imgtool assemble: {s} missing full resolution or pixel bounds; skipping.\n", .{fn_arg});
            continue;
        }
        if (full_doc.img.width == 0) {
            if (tile.meta.pb_x0 < 0 or tile.meta.pb_y0 < 0 or
                tile.meta.pb_x1 > tile.meta.full_w or tile.meta.pb_y1 > tile.meta.full_h or
                @as(i64, tile.meta.pb_x0) + @as(i64, tile.img.width) > @as(i64, tile.meta.full_w) or
                @as(i64, tile.meta.pb_y0) + @as(i64, tile.img.height) > @as(i64, tile.meta.full_h))
            {
                eprint("Warning: {s} pixel bounds ({d},{d})-({d},{d}) outside full image ({d},{d}); ignoring.\n", .{
                    fn_arg, tile.meta.pb_x0, tile.meta.pb_y0, tile.meta.pb_x1, tile.meta.pb_y1, tile.meta.full_w, tile.meta.full_h,
                });
                continue;
            }
            if (!imgAllocF32(allocator, &full_doc.img, tile.meta.full_w, tile.meta.full_h, tile.img.n_channels, tile.img.fmt)) {
                return 1;
            }
            full_doc.meta = tile.meta;
            full_doc.meta.has_pixel_bounds = false;
            full_doc.meta.has_full_res = false;
            full_doc.meta.has_render_time = false;
            full_doc.meta.has_spp = false;
            full_doc.meta.has_mse = false;
            const npix: usize = @intCast(@as(i64, full_doc.img.width) * @as(i64, full_doc.img.height));
            seen = allocator.alloc(u8, npix) catch return 1;
            @memset(seen, 0);
        } else {
            if (tile.meta.full_w != full_doc.img.width or tile.meta.full_h != full_doc.img.height) {
                eprint("Warning: {s} full resolution ({d},{d}) != ({d},{d}); ignoring.\n", .{
                    fn_arg, tile.meta.full_w, tile.meta.full_h, full_doc.img.width, full_doc.img.height,
                });
                continue;
            }
            if (tile.meta.pb_x0 < 0 or tile.meta.pb_y0 < 0 or
                tile.meta.pb_x1 > full_doc.img.width or tile.meta.pb_y1 > full_doc.img.height or
                @as(i64, tile.meta.pb_x0) + @as(i64, tile.img.width) > @as(i64, full_doc.img.width) or
                @as(i64, tile.meta.pb_y0) + @as(i64, tile.img.height) > @as(i64, full_doc.img.height))
            {
                eprint("Warning: {s} pixel bounds ({d},{d})-({d},{d}) outside full image; ignoring.\n", .{
                    fn_arg, tile.meta.pb_x0, tile.meta.pb_y0, tile.meta.pb_x1, tile.meta.pb_y1,
                });
                continue;
            }
            if (tile.img.n_channels != full_doc.img.n_channels) {
                eprint("Warning: {s} has {d} channels, expected {d}; ignoring.\n", .{
                    fn_arg, tile.img.n_channels, full_doc.img.n_channels,
                });
                continue;
            }
            var cs0: ImgCS = undefined;
            var cs1: ImgCS = undefined;
            full_doc.meta.resolveCs(&cs0);
            tile.meta.resolveCs(&cs1);
            const c0 = imgCsToChroma8(&cs0);
            const c1 = imgCsToChroma8(&cs1);
            if (!imgChroma8Match(&c0, &c1)) {
                eprint("Warning: {s} color space ({s}) doesn't match first tile ({s}); ignoring.\n", .{
                    fn_arg, cs1.name, cs0.name,
                });
                continue;
            }
        }

        const nc: usize = @intCast(full_doc.img.n_channels);
        const fw: usize = @intCast(full_doc.img.width);
        const tw: usize = @intCast(tile.img.width);
        const th: usize = @intCast(tile.img.height);
        const x0: usize = @intCast(tile.meta.pb_x0);
        const y0: usize = @intCast(tile.meta.pb_y0);
        const src_p = tile.img.pixels_f32.?;
        const dst_p = full_doc.img.pixels_f32.?;

        for (0..th) |y| {
            const fy = y + y0;
            for (0..tw) |x| {
                const fx = x + x0;
                const foff = fy * fw + fx;
                if (seen[foff] != 0) seen_mult += 1;
                seen[foff] = 1;
                @memcpy(dst_p[foff * nc ..][0..nc], src_p[(y * tw + x) * nc ..][0..nc]);
            }
        }
    }

    if (full_doc.img.width == 0) {
        fs.writeStderr("imgtool assemble: no valid EXR tiles read.\n");
        return 1;
    }

    var unseen: i64 = 0;
    for (seen) |s| {
        if (s == 0) unseen += 1;
    }
    if (seen_mult > 0) eprint("Warning: {s}: {d} pixels present in multiple images.\n", .{ outfile.?, seen_mult });
    if (unseen > 0) eprint("Warning: {s}: {d} pixels not present in any images.\n", .{ outfile.?, unseen });

    return if (imgdocWrite(allocator, outfile.?, &full_doc, false)) 0 else 1;
}

// ============================================================================
// 17. Subcommand: bloom
// ============================================================================

fn cmdBloom(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var level: f32 = inf_f;
    var scale: f32 = 0.3;
    var width: i32 = 15;
    var iterations: i32 = 5;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &out_file, &err) or
            parseF32Flag(&idx, argv, "level", &level, &err) or
            parseF32Flag(&idx, argv, "scale", &scale, &err) or
            parseI32Flag(&idx, argv, "width", &width, &err) or
            parseI32Flag(&idx, argv, "iterations", &iterations, &err))
        {
            if (err) return 1;
        } else if (in_file == null and argv[idx].len > 0 and argv[idx][0] != '-') {
            in_file = argv[idx];
        } else {
            eprint("imgtool bloom: invalid argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (out_file == null) {
        fs.writeStderr("imgtool bloom: --outfile must be specified.\n");
        return 1;
    }
    if (in_file == null) {
        fs.writeStderr("imgtool bloom: input filename must be specified.\n");
        return 1;
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool bloom: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    var surv: i32 = 0;
    if (!imgApplyBloom(allocator, &doc.img, level, scale, width, iterations, &surv)) {
        if (surv == 0) {
            var fb: [64]u8 = undefined;
            eprint("Warning: No pixels were above bloom threshold {s}\n", .{fmtFloatBuf(&fb, @floatCast(level), 'f', 0, 6)});
        }
        return 1;
    }

    return if (imgdocWrite(allocator, out_file.?, &doc, false)) 0 else 1;
}

// ============================================================================
// 18. Subcommand: falsecolor (Viridis, Inferno, Plasma, Magma, --log, --plusminus, --ramp)
// ============================================================================

fn cmdFalsecolor(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var cmap_opt: ?[]const u8 = "viridis";
    var max_val: f32 = -inf_f;
    var plus_minus = false;
    var ramp = false;
    var log_scale = false;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &out_file, &err) or
            parseStrFlag(&idx, argv, "colormap", &cmap_opt, &err) or
            parseF32Flag(&idx, argv, "maxvalue", &max_val, &err) or
            parseBoolFlag(&idx, argv, "plusminus", &plus_minus, &err) or
            parseBoolFlag(&idx, argv, "log", &log_scale, &err) or
            parseBoolFlag(&idx, argv, "ramp", &ramp, &err))
        {
            if (err) return 1;
        } else if (in_file == null and argv[idx].len > 0 and argv[idx][0] != '-') {
            in_file = argv[idx];
        } else {
            eprint("imgtool falsecolor: unknown argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (!ramp and in_file == null) {
        fs.writeStderr("imgtool falsecolor: expecting input image filename.\n");
        return 1;
    }
    if (out_file == null) {
        fs.writeStderr("imgtool falsecolor: expecting --outfile filename.\n");
        return 1;
    }

    const cmap_name = cmap_opt orelse "viridis";
    var cmap_id: i32 = 0;
    if (imgStreqCi(cmap_name, "viridis")) {
        cmap_id = 0;
    } else if (imgStreqCi(cmap_name, "inferno")) {
        cmap_id = 1;
    } else if (imgStreqCi(cmap_name, "plasma")) {
        cmap_id = 2;
    } else if (imgStreqCi(cmap_name, "magma")) {
        cmap_id = 3;
    } else {
        eprint("imgtool falsecolor: unknown --colormap \"{s}\" (use viridis, inferno, plasma, magma).\n", .{cmap_name});
        return 1;
    }

    var in_doc = ImgDoc{};
    defer in_doc.deinit(allocator);
    if (ramp) {
        if (!imgAllocF32(allocator, &in_doc.img, 10, 300, 1, .float)) return 1;
        in_doc.meta.setDefaultChannels(1);
        const rp = in_doc.img.pixels_f32.?;
        for (0..300) |y| {
            const v: f32 = @as(f32, @floatFromInt(299 - y)) / 299.0;
            for (0..10) |x| rp[y * 10 + x] = v;
        }
    } else {
        if (!imgdocRead(allocator, in_file.?, &in_doc)) {
            eprint("imgtool falsecolor: failed to read \"{s}\".\n", .{in_file.?});
            return 1;
        }
    }

    const w = in_doc.img.width;
    const h = in_doc.img.height;
    const nc: usize = @intCast(in_doc.img.n_channels);
    const npix: usize = @intCast(@as(i64, w) * @as(i64, h));
    const in_pix = in_doc.img.pixels_f32.?;
    const inv_nc: f32 = 1.0 / @as(f32, @floatFromInt(nc));

    if (max_val == -inf_f) {
        for (0..npix) |pidx| {
            const p = in_pix[pidx * nc ..];
            var avg: f32 = 0.0;
            for (0..nc) |c| avg += p[c];
            avg *= inv_nc;
            const a = math.fabsf(avg);
            if (math.isfinitef(a) and a > max_val) max_val = a;
        }
    }
    if (!(max_val > 0.0) or !math.isfinitef(max_val)) max_val = 1.0;

    var out_doc = ImgDoc{};
    if (!imgAllocF32(allocator, &out_doc.img, w, h, 3, .half)) return 1;
    defer out_doc.deinit(allocator);
    out_doc.meta.setDefaultChannels(3);

    var log_denom: f32 = if (log_scale) math.logf(1.0 + max_val) else 1.0;
    if (log_denom <= 0.0) log_denom = 1.0;

    const out_pix = out_doc.img.pixels_f32.?;
    for (0..npix) |pidx| {
        const p = in_pix[pidx * nc ..];
        var avg: f32 = 0.0;
        for (0..nc) |c| avg += p[c];
        avg *= inv_nc;

        var rel: f32 = undefined;
        if (log_scale) {
            const mag = math.logf(1.0 + math.fabsf(avg)) / log_denom;
            rel = if (avg < 0.0) -mag else mag;
        } else {
            rel = avg / max_val;
        }

        const rgb: F32Vec3 = if (plus_minus)
            (if (!math.isfinitef(rel)) .{ .x = 0.0, .y = 0.0, .z = 0.0 } else if (rel > 0.0) .{ .x = 0.0, .y = rel, .z = 0.0 } else .{ .x = math.fabsf(rel), .y = 0.0, .z = 0.0 })
        else
            imgColormapEval(cmap_id, rel);

        const dp = out_pix[pidx * 3 ..];
        dp[0] = toF32(spectrum.srgbToLinear(toFloat(rgb.x)));
        dp[1] = toF32(spectrum.srgbToLinear(toFloat(rgb.y)));
        dp[2] = toF32(spectrum.srgbToLinear(toFloat(rgb.z)));
    }

    return if (imgdocWrite(allocator, out_file.?, &out_doc, true)) 0 else 1;
}

// ============================================================================
// 19. Subcommand: whitebalance (Bradford Chromatic Adaptation)
// ============================================================================

fn cmdWhitebalance(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var illum: ?[]const u8 = null;
    var prim_str: ?[]const u8 = null;
    var temperature: f32 = 0.0;
    var xy = [2]f32{ 0.0, 0.0 };
    var has_prim = false;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        var cur_prim: ?[]const u8 = null;
        if (parseStrFlag(&idx, argv, "outfile", &out_file, &err) or
            parseStrFlag(&idx, argv, "primaries", &cur_prim, &err) or
            parseStrFlag(&idx, argv, "illuminant", &illum, &err) or
            parseF32Flag(&idx, argv, "temperature", &temperature, &err))
        {
            if (err) return 1;
            if (cur_prim) |ps| {
                if (!imgParseCsvF32(ps, &xy)) {
                    eprint("imgtool whitebalance: invalid --primaries \"{s}\" (expected x,y).\n", .{ps});
                    return 1;
                }
                prim_str = ps;
                has_prim = true;
            }
        } else if (in_file == null and argv[idx].len > 0 and argv[idx][0] != '-') {
            in_file = argv[idx];
        } else {
            eprint("imgtool whitebalance: invalid argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (out_file == null) {
        fs.writeStderr("imgtool whitebalance: --outfile must be specified.\n");
        return 1;
    }
    if (in_file == null) {
        fs.writeStderr("imgtool whitebalance: input filename must be specified.\n");
        return 1;
    }
    if (temperature < 0.0 or !math.isfinitef(temperature)) {
        fs.writeStderr("imgtool whitebalance: --temperature must be positive.\n");
        return 1;
    }

    const n_spec: i32 = @as(i32, if (illum != null) 1 else 0) +
        @as(i32, if (temperature > 0.0) 1 else 0) +
        @as(i32, if (has_prim) 1 else 0);
    if (n_spec > 1) {
        fs.writeStderr("imgtool whitebalance: provide only one of --illuminant, --primaries, --temperature.\n");
        return 1;
    }
    if (n_spec == 0) {
        fs.writeStderr("imgtool whitebalance: must provide --illuminant, --primaries, or --temperature.\n");
        return 1;
    }
    if (has_prim and (!(xy[1] > 0.0) or !math.isfinitef(xy[0]) or !math.isfinitef(xy[1]))) {
        fs.writeStderr("imgtool whitebalance: --primaries y must be positive and finite.\n");
        return 1;
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool whitebalance: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    var rgb_idx: [3]usize = .{ 0, 0, 0 };
    if (!imgdocFindRgb(&doc, &rgb_idx)) {
        eprint("imgtool whitebalance: {s} doesn't have R, G, B channels.\n", .{in_file.?});
        return 1;
    }

    var cs: ImgCS = undefined;
    doc.meta.resolveCs(&cs);
    var src_white: Vec2 = undefined;
    if (illum) |il| {
        var sname_buf: [128]u8 = undefined;
        const sname = std.fmt.bufPrint(&sname_buf, "stdillum-{s}", .{il}) catch il;
        var sid = imgFindNamedSpectrumCi(sname);
        if (sid < 0) sid = imgFindNamedSpectrumCi(il);
        if (sid < 0) {
            eprint("imgtool whitebalance: illuminant \"{s}\" unknown.\n", .{sname});
            return 1;
        }
        src_white = spectrum.xyzToXy(imgNamedSpectrumToXyz(sid));
    } else if (temperature > 0.0) {
        src_white = spectrum.xyzToXy(imgDaylightDToXyz(temperature));
    } else {
        src_white = Vec2.init(toFloat(xy[0]), toFloat(xy[1]));
    }

    const wb = spectrum.whiteBalanceMat(src_white, cs.w);
    const cc = Mat3.mul(cs.rgb_from_xyz, Mat3.mul(wb, cs.xyz_from_rgb));

    const npix: usize = @intCast(@as(i64, doc.img.width) * @as(i64, doc.img.height));
    const nc: usize = @intCast(doc.img.n_channels);
    const pix = doc.img.pixels_f32.?;
    for (0..npix) |pidx| {
        const p = pix[pidx * nc ..];
        const rgb = cc.mulVec(Vec3.init(toFloat(p[rgb_idx[0]]), toFloat(p[rgb_idx[1]]), toFloat(p[rgb_idx[2]])));
        p[rgb_idx[0]] = toF32(rgb.x);
        p[rgb_idx[1]] = toF32(rgb.y);
        p[rgb_idx[2]] = toF32(rgb.z);
    }

    return if (imgdocWrite(allocator, out_file.?, &doc, false)) 0 else 1;
}

// ============================================================================
// 20. Subcommand: cat
// ============================================================================

const CatSortItem = struct {
    x: i32,
    y: i32,
    idx: usize,
    avg: f32,
};

fn catShellSort(arr: []CatSortItem) void {
    const n = arr.len;
    var gap = n / 2;
    while (gap > 0) : (gap /= 2) {
        var idx = gap;
        while (idx < n) : (idx += 1) {
            const tmp = arr[idx];
            var j = idx;
            while (j >= gap and arr[j - gap].avg > tmp.avg) {
                arr[j] = arr[j - gap];
                j -= gap;
            }
            arr[j] = tmp;
        }
    }
}

fn cmdCat(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    if (argv.len < 1) {
        fs.writeStderr("imgtool cat: no filenames provided.\n");
        return 1;
    }
    var sort = false;
    var csv = false;
    var list = false;
    var out = StdoutBuf{};
    defer out.flush();
    var fb: [64]u8 = undefined;

    for (argv) |arg| {
        if (imgStreqCi(arg, "--sort") or imgStreqCi(arg, "-sort")) {
            sort = !sort;
            continue;
        }
        if (imgStreqCi(arg, "--csv") or imgStreqCi(arg, "-csv")) {
            csv = !csv;
            continue;
        }
        if (imgStreqCi(arg, "--list") or imgStreqCi(arg, "-list")) {
            list = !list;
            continue;
        }

        if (sort and csv) {
            fs.writeStderr("imgtool cat: --sort and --csv cannot be used together.\n");
            return 1;
        }
        if (sort and list) {
            fs.writeStderr("imgtool cat: --sort and --list cannot be used together.\n");
            return 1;
        }

        var doc = ImgDoc{};
        if (!imgdocRead(allocator, arg, &doc)) {
            eprint("imgtool cat: failed to read \"{s}\".\n", .{arg});
            return 1;
        }
        defer doc.deinit(allocator);

        const w: usize = @intCast(doc.img.width);
        const h: usize = @intCast(doc.img.height);
        const nc: usize = @intCast(doc.img.n_channels);
        const x0 = if (doc.meta.has_pixel_bounds) doc.meta.pb_x0 else 0;
        const y0 = if (doc.meta.has_pixel_bounds) doc.meta.pb_y0 else 0;
        const npix = w * h;
        const pix = doc.img.pixels_f32.?;

        if (sort) {
            const items = allocator.alloc(CatSortItem, npix) catch return 1;
            defer allocator.free(items);
            const inv_nc: f32 = 1.0 / @as(f32, @floatFromInt(nc));
            for (0..h) |y| {
                for (0..w) |x| {
                    const k = y * w + x;
                    const p = pix[k * nc ..];
                    var s: f32 = 0.0;
                    for (0..nc) |c| s += p[c];
                    items[k] = .{
                        .x = x0 + @as(i32, @intCast(x)),
                        .y = y0 + @as(i32, @intCast(y)),
                        .idx = k,
                        .avg = s * inv_nc,
                    };
                }
            }
            catShellSort(items);
            for (items) |it| {
                const p = pix[it.idx * nc ..];
                out.print("({d}, {d}): ", .{ it.x, it.y });
                for (0..nc) |c| {
                    out.writeBytes(fmtFloatBuf(&fb, @floatCast(p[c]), 'f', 0, 6));
                    out.writeByte(if (c + 1 == nc) '\n' else ',');
                }
            }
        } else if (list) {
            if (nc != 1) {
                eprint("imgtool cat: --list requires a 1-channel image (got {d}).\n", .{nc});
                return 1;
            }
            for (0..h) |y| {
                for (0..w) |x| {
                    out.writeBytes(fmtFloatBuf(&fb, @floatCast(pix[y * w + x]), 'f', 0, 6));
                    out.writeByte(' ');
                }
                out.writeByte('\n');
            }
        } else {
            for (0..h) |y| {
                for (0..w) |x| {
                    const p = pix[(y * w + x) * nc ..];
                    if (!csv) out.print("({d}, {d}): ", .{ x0 + @as(i32, @intCast(x)), y0 + @as(i32, @intCast(y)) });
                    for (0..nc) |c| {
                        out.writeBytes(fmtFloatBuf(&fb, @floatCast(p[c]), 'f', 0, 6));
                        out.writeByte(if (c + 1 == nc) '\n' else ',');
                    }
                }
            }
        }
    }
    return 0;
}

// ============================================================================
// 21. Subcommand: error (Multi-image Mean Error & Welford Variance Map)
// ============================================================================

const VarEst = struct {
    mean: f64 = 0.0,
    S: f64 = 0.0,
    n: i64 = 0,

    inline fn add(self: *VarEst, x: f64) void {
        self.n += 1;
        const delta = x - self.mean;
        self.mean += delta / @as(f64, @floatFromInt(self.n));
        const delta2 = x - self.mean;
        self.S += delta * delta2;
    }

    inline fn variance(self: *const VarEst) f64 {
        return if (self.n > 1) (self.S / @as(f64, @floatFromInt(self.n - 1))) else 0.0;
    }
};

fn cmdError(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var ref_file: ?[]const u8 = null;
    var err_file: ?[]const u8 = null;
    var metric_opt: ?[]const u8 = "MSE";
    var crop_str: ?[]const u8 = null;
    var pos_args = StrList{};
    defer pos_args.deinit(allocator);
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "reference", &ref_file, &err) or
            parseStrFlag(&idx, argv, "errorfile", &err_file, &err) or
            parseStrFlag(&idx, argv, "metric", &metric_opt, &err) or
            parseStrFlag(&idx, argv, "crop", &crop_str, &err))
        {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool error: unknown flag \"{s}\"\n", .{argv[idx]});
            return 1;
        } else {
            pos_args.pushDupe(allocator, argv[idx]) catch return 1;
        }
    }

    if (pos_args.items.items.len == 0) {
        fs.writeStderr("imgtool error: must provide base filename.\n");
        return 1;
    }
    if (ref_file == null) {
        fs.writeStderr("imgtool error: must provide --reference.\n");
        return 1;
    }

    const metric = metric_opt orelse "MSE";
    var metric_id: i32 = -1;
    var metric_canon: []const u8 = metric;
    if (imgStreqCi(metric, "MAE")) {
        metric_id = 0;
        metric_canon = "MAE";
    } else if (imgStreqCi(metric, "MSE")) {
        metric_id = 1;
        metric_canon = "MSE";
    } else if (imgStreqCi(metric, "MRSE")) {
        metric_id = 2;
        metric_canon = "MRSE";
    } else {
        eprint("imgtool error: --metric \"{s}\" must be MAE, MSE, or MRSE.\n", .{metric});
        return 1;
    }

    var files = StrList{};
    defer files.deinit(allocator);
    if (pos_args.items.items.len == 1) {
        _ = imgMatchingFilenames(allocator, pos_args.items.items[0], &files);
        if (files.items.items.len == 0 and fs.fileExists(pos_args.items.items[0])) {
            files.pushDupe(allocator, pos_args.items.items[0]) catch return 1;
        }
        if (files.items.items.len == 0) {
            eprint("imgtool error: {s}: no matching filenames!\n", .{pos_args.items.items[0]});
            return 1;
        }
    } else {
        files = pos_args;
        pos_args = .{};
    }

    var cw = [4]i32{ -1, 0, -1, 0 };
    if (crop_str) |cs| {
        if (!imgParseCsvI32(cs, &cw)) {
            eprint("imgtool error: invalid --crop \"{s}\".\n", .{cs});
            return 1;
        }
        if (cw[1] < 0) cw[1] = cw[0] - cw[1];
        if (cw[3] < 0) cw[3] = cw[2] - cw[3];
    }

    var ref_doc = ImgDoc{};
    if (!imgdocRead(allocator, ref_file.?, &ref_doc)) {
        eprint("imgtool error: failed to read \"{s}\".\n", .{ref_file.?});
        return 1;
    }
    defer ref_doc.deinit(allocator);

    if (cw[0] >= 0 and cw[2] >= 0) {
        if (!imgCropInplace(allocator, &ref_doc.img, cw[0], cw[2], cw[1], cw[3])) {
            fs.writeStderr("imgtool error: crop window out of bounds.\n");
            return 1;
        }
    }

    const w = ref_doc.img.width;
    const h = ref_doc.img.height;
    const nc: usize = @intCast(ref_doc.img.n_channels);
    const npix: usize = @intCast(@as(i64, w) * @as(i64, h));
    const pvars = allocator.alloc(VarEst, npix * nc) catch return 1;
    defer allocator.free(pvars);
    @memset(pvars, VarEst{});

    var sum_err: f64 = 0.0;
    var have_spp0 = false;
    var spp0: i32 = 0;
    const rpix = ref_doc.img.pixels_f32.?;

    for (files.items.items) |fname| {
        var cur = ImgDoc{};
        if (!imgdocRead(allocator, fname, &cur)) {
            eprint("imgtool error: failed to read \"{s}\".\n", .{fname});
            return 1;
        }
        defer cur.deinit(allocator);

        if (cw[0] >= 0 and cw[2] >= 0) {
            if (!imgCropInplace(allocator, &cur.img, cw[0], cw[2], cw[1], cw[3])) {
                eprint("imgtool error: crop failed on \"{s}\".\n", .{fname});
                return 1;
            }
        }
        if (!checkImageCompat(ref_file.?, &ref_doc, fname, &cur)) {
            return 1;
        }
        if (cur.meta.has_spp) {
            if (!have_spp0) {
                have_spp0 = true;
                spp0 = cur.meta.spp;
            } else if (cur.meta.spp != spp0) {
                eprint("imgtool error: {s}: spp {d} mismatch ({s} has {d}).\n", .{
                    fname, cur.meta.spp, files.items.items[0], spp0,
                });
                return 1;
            }
        }

        sum_err += imgComputePixelMetric(allocator, &cur.img, &ref_doc.img, metric_id, null, null);
        const vpix = cur.img.pixels_f32.?;
        for (0..npix) |pidx| {
            const vp = vpix[pidx * nc ..];
            const rp = rpix[pidx * nc ..];
            for (0..nc) |c| {
                const val: f64 = if (metric_id == 2)
                    (@as(f64, @floatCast(vp[c])) / (0.01 + @as(f64, @floatCast(rp[c]))))
                else
                    @floatCast(vp[c]);
                pvars[pidx * nc + c].add(val);
            }
        }
    }

    const denom: f64 = @floatFromInt(files.items.items.len);
    var out = StdoutBuf{};
    defer out.flush();
    var fb: [64]u8 = undefined;
    out.print("{s} estimate = {s}\n", .{ metric_canon, fmtFloatBuf(&fb, sum_err / denom, 'g', 0, 9) });

    var rc: u8 = 0;
    if (err_file) |ef| {
        var err_doc = ImgDoc{};
        defer err_doc.deinit(allocator);
        if (!imgAllocF32(allocator, &err_doc.img, w, h, 1, .float)) {
            rc = 1;
        } else {
            err_doc.meta.ch_names[0].set(metric_canon);
            err_doc.meta.n_ch_names = 1;
            const ep = err_doc.img.pixels_f32.?;
            const inv_nc: f64 = 1.0 / @as(f64, @floatFromInt(nc));
            for (0..npix) |pidx| {
                var vs: f64 = 0.0;
                for (0..nc) |c| vs += pvars[pidx * nc + c].variance();
                ep[pidx] = @floatCast(vs * inv_nc);
            }
            if (!imgdocWrite(allocator, ef, &err_doc, false)) rc = 1;
        }
    }
    return rc;
}

// ============================================================================
// 22. Subcommand: splitn
// ============================================================================

fn splitnDrawBox(img: *Image, x0: i32, y0: i32, x1: i32, y1: i32, bw: i32, rgb: F32Vec3, rgb_idx: *const [3]usize) void {
    const w = img.width;
    const h = img.height;
    const wu: usize = @intCast(w);
    const nc: usize = @intCast(img.n_channels);
    const pix = img.pixels_f32.?;
    var y: i32 = y0 - bw;
    while (y < y1 + bw) : (y += 1) {
        if (y < 0 or y >= h) continue;
        var x: i32 = x0 - bw;
        while (x < x1 + bw) : (x += 1) {
            if (x < 0 or x >= w) continue;
            if (x >= x0 and x < x1 and y >= y0 and y < y1) continue;
            const p = pix[(@as(usize, @intCast(y)) * wu + @as(usize, @intCast(x))) * nc ..];
            p[rgb_idx[0]] = rgb.x;
            p[rgb_idx[1]] = rgb.y;
            p[rgb_idx[2]] = rgb.z;
        }
    }
}

fn cmdSplitn(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var outfile: ?[]const u8 = null;
    var crop_size: i32 = 96;
    var infiles = StrList{};
    defer infiles.deinit(allocator);
    var crop_pts: [16][2]i32 = @splat(.{ 0, 0 });
    var n_crops: usize = 0;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        var crop_str: ?[]const u8 = null;
        if (parseStrFlag(&idx, argv, "outfile", &outfile, &err) or
            parseI32Flag(&idx, argv, "cropsize", &crop_size, &err))
        {
            if (err) return 1;
        } else if (parseStrFlag(&idx, argv, "crop", &crop_str, &err)) {
            if (err) return 1;
            if (n_crops >= 16 or !imgParseCsvI32(crop_str.?, &crop_pts[n_crops])) {
                eprint("imgtool splitn: invalid --crop \"{s}\" (expected x,y).\n", .{crop_str.?});
                return 1;
            }
            n_crops += 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool splitn: unknown flag \"{s}\"\n", .{argv[idx]});
            return 1;
        } else {
            infiles.pushDupe(allocator, argv[idx]) catch return 1;
        }
    }

    const n_in = infiles.items.items.len;
    if (n_in == 0) {
        fs.writeStderr("imgtool splitn: no input filenames provided.\n");
        return 1;
    }
    if (outfile == null) {
        fs.writeStderr("imgtool splitn: --outfile not provided.\n");
        return 1;
    }
    if (crop_size <= 0) {
        fs.writeStderr("imgtool splitn: --cropsize must be positive.\n");
        return 1;
    }

    const docs = allocator.alloc(ImgDoc, n_in) catch return 1;
    var loaded: usize = 0;
    defer {
        for (0..loaded) |j| docs[j].deinit(allocator);
        allocator.free(docs);
    }

    for (0..n_in) |k| {
        docs[k] = .{};
        if (!imgdocRead(allocator, infiles.items.items[k], &docs[k])) {
            eprint("imgtool splitn: failed to read \"{s}\".\n", .{infiles.items.items[k]});
            return 1;
        }
        loaded = k + 1;
        if (k > 0 and !checkImageCompat(infiles.items.items[0], &docs[0], infiles.items.items[k], &docs[k])) {
            return 1;
        }
    }

    const w = docs[0].img.width;
    const h = docs[0].img.height;
    const wu: usize = @intCast(w);
    const hu: usize = @intCast(h);
    const nc: usize = @intCast(docs[0].img.n_channels);

    var res = ImgDoc{};
    if (!imgAllocF32(allocator, &res.img, w, h, docs[0].img.n_channels, docs[0].img.fmt)) return 1;
    defer res.deinit(allocator);
    res.meta = docs[0].meta;

    const slope: f32 = 15.0;
    const pad: i32 = 6;
    const res_p = res.img.pixels_f32.?;

    for (0..hu) |yu| {
        var x: i32 = 0;
        const y_f: f32 = @floatFromInt(yu);
        const h_f: f32 = @floatFromInt(h);
        const w_f: f32 = @floatFromInt(w);
        for (0..n_in) |im| {
            const sp_all = docs[im].img.pixels_f32.?;
            if (im + 1 == n_in) {
                while (x < w) : (x += 1) {
                    const xu: usize = @intCast(x);
                    @memcpy(res_p[(yu * wu + xu) * nc ..][0..nc], sp_all[(yu * wu + xu) * nc ..][0..nc]);
                }
            } else {
                const x1_f = @as(f32, @floatFromInt(im + 1)) / @as(f32, @floatFromInt(n_in)) * w_f +
                    (2.0 * (y_f / h_f) - 1.0) * w_f / -slope;
                const x1: i32 = @intFromFloat(x1_f);
                const stop0 = i32Clamp(x1 - @divTrunc(pad, 2), 0, w);
                const stop1 = i32Clamp(x1 + @divTrunc(pad, 2), 0, w);
                while (x < stop0) : (x += 1) {
                    const xu: usize = @intCast(x);
                    @memcpy(res_p[(yu * wu + xu) * nc ..][0..nc], sp_all[(yu * wu + xu) * nc ..][0..nc]);
                }
                while (x < stop1) : (x += 1) {
                    const xu: usize = @intCast(x);
                    @memset(res_p[(yu * wu + xu) * nc ..][0..nc], 0.0);
                }
            }
        }
    }

    var rc: u8 = 0;
    if (n_crops > 0) {
        const edges = [3]F32Vec3{
            .{ .x = 0.8, .y = 0.15, .z = 0.15 },
            .{ .x = 0.15, .y = 0.8, .z = 0.15 },
            .{ .x = 0.15, .y = 0.15, .z = 0.8 },
        };
        const bw: i32 = 5;
        const xc_res64 = (@as(i64, crop_size) + 2 * @as(i64, bw)) * @as(i64, @intCast(n_in)) + @as(i64, pad) * (@as(i64, @intCast(n_in)) - 1);
        const yc_res64 = (@as(i64, crop_size) + 2 * @as(i64, bw)) * @as(i64, @intCast(n_crops)) + @as(i64, pad) * (@as(i64, @intCast(n_crops)) - 1);
        if (xc_res64 <= 0 or xc_res64 > std.math.maxInt(i32) or yc_res64 <= 0 or yc_res64 > std.math.maxInt(i32)) {
            fs.writeStderr("imgtool splitn: crop output dimensions overflow 32-bit integer.\n");
            return 1;
        }
        const xc_res: i32 = @intCast(xc_res64);
        const yc_res: i32 = @intCast(yc_res64);

        var cdoc = ImgDoc{};
        defer cdoc.deinit(allocator);
        if (imgAllocF32(allocator, &cdoc.img, xc_res, yc_res, 3, .float)) {
            cdoc.meta.setDefaultChannels(3);
            if (res.meta.has_colorspace) {
                cdoc.meta.has_colorspace = true;
                cdoc.meta.custom_colorspace = res.meta.custom_colorspace;
                cdoc.meta.cs_id = res.meta.cs_id;
                cdoc.meta.chroma = res.meta.chroma;
            }
            const cpix = cdoc.img.pixels_f32.?;
            @memset(cpix, 1.0);

            var rgb_res: [3]usize = .{ 0, 0, 0 };
            const has_rgb = imgdocFindRgb(&res, &rgb_res);
            const rgb_crop = [3]usize{ 0, 1, 2 };
            const xcu: usize = @intCast(xc_res);

            for (0..n_crops) |ci| {
                const col = edges[ci % 3];
                const cx0 = crop_pts[ci][0];
                const cy0 = crop_pts[ci][1];
                if (has_rgb) splitnDrawBox(&res.img, cx0, cy0, cx0 + crop_size, cy0 + crop_size, bw, col, &rgb_res);
                for (0..n_in) |im| {
                    const oy: i32 = @as(i32, @intCast(ci)) * (crop_size + 2 * bw + pad);
                    const ox: i32 = @as(i32, @intCast(im)) * (crop_size + 2 * bw + pad);
                    splitnDrawBox(&cdoc.img, ox + bw, oy + bw, ox + bw + crop_size, oy + bw + crop_size, bw, col, &rgb_crop);
                    var im_rgb: [3]usize = .{ 0, 0, 0 };
                    if (imgdocFindRgb(&docs[im], &im_rgb)) {
                        const sp_all = docs[im].img.pixels_f32.?;
                        var dy: i32 = 0;
                        while (dy < crop_size) : (dy += 1) {
                            const sy = cy0 + dy;
                            if (sy < 0 or sy >= h) continue;
                            var dx: i32 = 0;
                            while (dx < crop_size) : (dx += 1) {
                                const sx = cx0 + dx;
                                if (sx < 0 or sx >= w) continue;
                                const sp = sp_all[(@as(usize, @intCast(sy)) * wu + @as(usize, @intCast(sx))) * nc ..];
                                const dp = cpix[(@as(usize, @intCast(oy + bw + dy)) * xcu + @as(usize, @intCast(ox + bw + dx))) * 3 ..];
                                dp[0] = sp[im_rgb[0]];
                                dp[1] = sp[im_rgb[1]];
                                dp[2] = sp[im_rgb[2]];
                            }
                        }
                    }
                }
            }

            const of = outfile.?;
            const cout = blk: {
                if (std.mem.lastIndexOfAny(u8, of, "/\\")) |sl| {
                    break :blk std.fmt.allocPrint(allocator, "{s}crops-{s}", .{ of[0 .. sl + 1], of[sl + 1 ..] }) catch null;
                } else {
                    break :blk std.fmt.allocPrint(allocator, "crops-{s}", .{of}) catch null;
                }
            };
            if (cout) |cp| {
                defer allocator.free(cp);
                if (!imgdocWrite(allocator, cp, &cdoc, false)) rc = 1;
            }
        }
    }

    if (!imgdocWrite(allocator, outfile.?, &res, false)) rc = 1;
    return rc;
}

// ============================================================================
// 23. Subcommand: scalenormalmap / scalen
// ============================================================================

fn cmdScalenormalmap(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var scale: f32 = 1.0;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseF32Flag(&idx, argv, "scale", &scale, &err) or
            parseStrFlag(&idx, argv, "outfile", &out_file, &err))
        {
            if (err) return 1;
        } else if (in_file == null and argv[idx].len > 0 and argv[idx][0] != '-') {
            in_file = argv[idx];
        } else {
            eprint("imgtool scalenormalmap: unknown argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (in_file == null) {
        fs.writeStderr("imgtool scalenormalmap: must provide input filename.\n");
        return 1;
    }
    if (out_file == null) {
        fs.writeStderr("imgtool scalenormalmap: must provide --outfile.\n");
        return 1;
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool scalenormalmap: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    var rgb_idx: [3]usize = .{ 0, 0, 0 };
    if (!imgdocFindRgb(&doc, &rgb_idx)) {
        eprint("imgtool scalenormalmap: {s} doesn't have R, G, B channels.\n", .{in_file.?});
        return 1;
    }

    const npix: usize = @intCast(@as(i64, doc.img.width) * @as(i64, doc.img.height));
    const nc: usize = @intCast(doc.img.n_channels);
    const pix = doc.img.pixels_f32.?;
    for (0..npix) |pidx| {
        const p = pix[pidx * nc ..];
        const nx = (2.0 * p[rgb_idx[0]] - 1.0) * scale;
        const ny = (2.0 * p[rgb_idx[1]] - 1.0) * scale;
        const nz = math.safeSqrtf(1.0 - nx * nx - ny * ny);
        p[rgb_idx[0]] = 0.5 * (nx + 1.0);
        p[rgb_idx[1]] = 0.5 * (ny + 1.0);
        p[rgb_idx[2]] = 0.5 * (nz + 1.0);
    }

    return if (imgdocWrite(allocator, out_file.?, &doc, false)) 0 else 1;
}

// ============================================================================
// 24. Subcommand: pad
// ============================================================================

fn cmdPad(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var size_str: ?[]const u8 = null;
    var wrap_opt: ?[]const u8 = "black";
    var pad_all: i32 = 0;
    var pad_l: i32 = -1;
    var pad_r: i32 = -1;
    var pad_t: i32 = -1;
    var pad_b: i32 = -1;
    var target_w: i32 = 0;
    var target_h: i32 = 0;
    var fill_val: f32 = 0.0;
    var center = false;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "outfile", &out_file, &err) or
            parseI32Flag(&idx, argv, "pad", &pad_all, &err) or
            parseI32Flag(&idx, argv, "left", &pad_l, &err) or
            parseI32Flag(&idx, argv, "right", &pad_r, &err) or
            parseI32Flag(&idx, argv, "top", &pad_t, &err) or
            parseI32Flag(&idx, argv, "bottom", &pad_b, &err) or
            parseI32Flag(&idx, argv, "width", &target_w, &err) or
            parseI32Flag(&idx, argv, "height", &target_h, &err) or
            parseStrFlag(&idx, argv, "size", &size_str, &err) or
            parseF32Flag(&idx, argv, "value", &fill_val, &err) or
            parseStrFlag(&idx, argv, "wrap", &wrap_opt, &err) or
            parseBoolFlag(&idx, argv, "center", &center, &err))
        {
            if (err) return 1;
        } else if (in_file == null and argv[idx].len > 0 and argv[idx][0] != '-') {
            in_file = argv[idx];
        } else {
            eprint("imgtool pad: unknown argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }

    if (in_file == null) {
        fs.writeStderr("imgtool pad: input filename must be specified.\n");
        return 1;
    }
    if (out_file == null) {
        fs.writeStderr("imgtool pad: --outfile must be specified.\n");
        return 1;
    }
    if (pad_all < 0) {
        fs.writeStderr("imgtool pad: --pad must be non-negative.\n");
        return 1;
    }
    if (size_str) |ss| {
        var sz: [2]i32 = undefined;
        if (!imgParseCsvI32(ss, &sz) or sz[0] <= 0 or sz[1] <= 0) {
            eprint("imgtool pad: invalid --size \"{s}\" (expected w,h).\n", .{ss});
            return 1;
        }
        target_w = sz[0];
        target_h = sz[1];
    }

    const wrap_str = wrap_opt orelse "black";
    var wrap_mode: i32 = 0; // 0=black/value, 1=clamp, 2=repeat
    if (imgStreqCi(wrap_str, "black") or imgStreqCi(wrap_str, "constant")) {
        wrap_mode = 0;
    } else if (imgStreqCi(wrap_str, "clamp")) {
        wrap_mode = 1;
    } else if (imgStreqCi(wrap_str, "repeat")) {
        wrap_mode = 2;
    } else {
        eprint("imgtool pad: invalid --wrap \"{s}\" (use black, clamp, repeat).\n", .{wrap_str});
        return 1;
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool pad: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    const sw = doc.img.width;
    const sh = doc.img.height;
    const nc: usize = @intCast(doc.img.n_channels);

    var pl = if (pad_l >= 0) pad_l else pad_all;
    const pr = if (pad_r >= 0) pad_r else pad_all;
    var pt = if (pad_t >= 0) pad_t else pad_all;
    const pb = if (pad_b >= 0) pad_b else pad_all;

    const dw64: i64 = if (target_w > 0) @as(i64, target_w) else (@as(i64, sw) + @as(i64, pl) + @as(i64, pr));
    const dh64: i64 = if (target_h > 0) @as(i64, target_h) else (@as(i64, sh) + @as(i64, pt) + @as(i64, pb));
    if (dw64 <= 0 or dh64 <= 0 or dw64 > std.math.maxInt(i32) or dh64 > std.math.maxInt(i32)) {
        eprint("imgtool pad: resulting dimensions ({d}, {d}) invalid.\n", .{ dw64, dh64 });
        return 1;
    }
    const dw: i32 = @intCast(dw64);
    const dh: i32 = @intCast(dh64);
    if (center and target_w > 0) pl = @divTrunc(dw - sw, 2);
    if (center and target_h > 0) pt = @divTrunc(dh - sh, 2);

    var out_doc = ImgDoc{};
    if (!imgAllocF32(allocator, &out_doc.img, dw, dh, doc.img.n_channels, doc.img.fmt)) return 1;
    defer out_doc.deinit(allocator);
    out_doc.meta = doc.meta;
    out_doc.meta.has_pixel_bounds = false;
    out_doc.meta.has_full_res = false;

    const swu: usize = @intCast(sw);
    const dwu: usize = @intCast(dw);
    const dhu: usize = @intCast(dh);
    const src_p = doc.img.pixels_f32.?;
    const dst_p = out_doc.img.pixels_f32.?;

    for (0..dhu) |yu| {
        const sy: i32 = @as(i32, @intCast(yu)) - pt;
        for (0..dwu) |xu| {
            const sx: i32 = @as(i32, @intCast(xu)) - pl;
            const dp = dst_p[(yu * dwu + xu) * nc ..][0..nc];
            if (sx >= 0 and sx < sw and sy >= 0 and sy < sh) {
                const sp = src_p[(@as(usize, @intCast(sy)) * swu + @as(usize, @intCast(sx))) * nc ..][0..nc];
                @memcpy(dp, sp);
            } else if (wrap_mode == 0) {
                @memset(dp, fill_val);
            } else {
                const rx: usize = @intCast(if (wrap_mode == 1) i32Clamp(sx, 0, sw - 1) else vecmath.modI32(sx, sw));
                const ry: usize = @intCast(if (wrap_mode == 1) i32Clamp(sy, 0, sh - 1) else vecmath.modI32(sy, sh));
                const sp = src_p[(ry * swu + rx) * nc ..][0..nc];
                @memcpy(dp, sp);
            }
        }
    }

    return if (imgdocWrite(allocator, out_file.?, &out_doc, false)) 0 else 1;
}

// ============================================================================
// 25. Subcommand: makeequiarea (Lat-Long -> Octahedral Equal-Area)
// ============================================================================

const EquiAreaCtx = struct {
    src: *const Image,
    dst: *Image,
    cdf_y: [33]f32 = @splat(0.0),
    cdf_x: [32][33]f32 = @splat(@splat(0.0)),
    f_vals: [32][32]f32 = @splat(@splat(0.0)),
    f_int: f32 = 1.0,
    rad: f32 = 1.5,
};

fn equiaBilerpLatlong(img: *const Image, px: f32, py: f32, out: []f32) void {
    const w = img.width;
    const h = img.height;
    const wu: usize = @intCast(w);
    const nc: usize = @intCast(img.n_channels);
    const x = px * @as(f32, @floatFromInt(w)) - 0.5;
    const y = py * @as(f32, @floatFromInt(h)) - 0.5;
    const x0: i32 = @intFromFloat(math.floorf(x));
    const y0: i32 = @intFromFloat(math.floorf(y));
    const dx = x - @as(f32, @floatFromInt(x0));
    const dy = y - @as(f32, @floatFromInt(y0));
    const ix0: usize = @intCast(vecmath.modI32(x0, w));
    const ix1: usize = @intCast(vecmath.modI32(x0 + 1, w));
    const iy0: usize = @intCast(i32Clamp(y0, 0, h - 1));
    const iy1: usize = @intCast(i32Clamp(y0 + 1, 0, h - 1));

    const pix = img.pixels_f32.?;
    const p00 = pix[(iy0 * wu + ix0) * nc ..];
    const p10 = pix[(iy0 * wu + ix1) * nc ..];
    const p01 = pix[(iy1 * wu + ix0) * nc ..];
    const p11 = pix[(iy1 * wu + ix1) * nc ..];

    for (0..nc) |c| {
        const v0 = f32Lerp(dx, p00[c], p10[c]);
        const v1 = f32Lerp(dx, p01[c], p11[c]);
        out[c] = f32Lerp(dy, v0, v1);
    }
}

fn equiaRows(ctx: *const EquiAreaCtx, v0: usize, v1: usize) void {
    const res: usize = @intCast(ctx.dst.width);
    const nc: usize = @intCast(ctx.src.n_channels);
    const inv_res: f32 = 1.0 / @as(f32, @floatFromInt(res));
    var rng = PbrtRNG.init(@intCast(v0), 0xda3e39cb94b95bdb);
    const sqrt_s: usize = 6;
    const sqrt_s_f: f32 = 6.0;
    var sum_s: [IMG_MAX_CH]f32 = undefined;
    var cur_v: [IMG_MAX_CH]f32 = undefined;
    const dst_p = ctx.dst.pixels_f32.?;

    for (v0..v1) |v| {
        const vf: f32 = @floatFromInt(v);
        for (0..res) |u_idx| {
            const uf: f32 = @floatFromInt(u_idx);
            var sum_w: f32 = 0.0;
            for (0..nc) |c| sum_s[c] = 0.0;

            for (0..sqrt_s) |dv| {
                for (0..sqrt_s) |du| {
                    const s0 = (@as(f32, @floatFromInt(du)) + rng.nextF32()) / sqrt_s_f;
                    const s1 = (@as(f32, @floatFromInt(dv)) + rng.nextF32()) / sqrt_s_f;

                    const iy = findIntervalF32(&ctx.cdf_y, s1);
                    const dy_d = ctx.cdf_y[iy + 1] - ctx.cdf_y[iy];
                    const ty = if (dy_d > 0.0) (s1 - ctx.cdf_y[iy]) / dy_d else 0.0;

                    const ix = findIntervalF32(&ctx.cdf_x[iy], s0);
                    const dx_d = ctx.cdf_x[iy][ix + 1] - ctx.cdf_x[iy][ix];
                    const tx = if (dx_d > 0.0) (s0 - ctx.cdf_x[iy][ix]) / dx_d else 0.0;

                    const fx = f32Lerp((@as(f32, @floatFromInt(ix)) + tx) / 32.0, -ctx.rad, ctx.rad);
                    const fy = f32Lerp((@as(f32, @floatFromInt(iy)) + ty) / 32.0, -ctx.rad, ctx.rad);
                    const fw = ctx.f_int;

                    const p_sq = vecmath.wrapEqualAreaSquare(Vec2.init(
                        toFloat((uf + 0.5 + fx) * inv_res),
                        toFloat((vf + 0.5 + fy) * inv_res),
                    ));
                    const dir = vecmath.equalAreaSquareToSphere(p_sq);
                    const theta = toF32(vecmath.sphericalTheta(dir));
                    const phi = toF32(vecmath.sphericalPhi(dir));
                    equiaBilerpLatlong(ctx.src, phi * inv_2pi_f, theta * inv_pi_f, cur_v[0..nc]);
                    for (0..nc) |c| sum_s[c] += fw * cur_v[c];
                    sum_w += fw;
                }
            }
            const dp = dst_p[(v * res + u_idx) * nc ..];
            for (0..nc) |c| dp[c] = f32Max(0.0, sum_s[c] / sum_w);
        }
    }
}

fn cmdMakeequiarea(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var out_file: ?[]const u8 = null;
    var resolution: i32 = 0;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseI32Flag(&idx, argv, "resolution", &resolution, &err) or
            parseStrFlag(&idx, argv, "outfile", &out_file, &err))
        {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool makeequiarea: unknown flag \"{s}\"\n", .{argv[idx]});
            return 1;
        } else if (in_file == null) {
            in_file = argv[idx];
        } else {
            fs.writeStderr("imgtool makeequiarea: multiple input filenames provided.\n");
            return 1;
        }
    }
    if (in_file == null) {
        fs.writeStderr("imgtool makeequiarea: input filename must be provided.\n");
        return 1;
    }
    if (out_file == null) {
        fs.writeStderr("imgtool makeequiarea: --outfile must be provided.\n");
        return 1;
    }

    var latlong = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &latlong)) {
        eprint("imgtool makeequiarea: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer latlong.deinit(allocator);

    if (2 * latlong.img.height != latlong.img.width) {
        eprint("Warning: {s} resolution ({d}, {d}) does not have 2:1 aspect ratio.\n", .{
            in_file.?, latlong.img.width, latlong.img.height,
        });
    }
    if (resolution <= 0) resolution = latlong.img.width;

    var eq = ImgDoc{};
    if (!imgAllocF32(allocator, &eq.img, resolution, resolution, latlong.img.n_channels, latlong.img.fmt)) return 1;
    defer eq.deinit(allocator);
    eq.meta = latlong.meta;
    eq.meta.has_pixel_bounds = false;
    eq.meta.has_full_res = false;

    // Build 32x32 GaussianFilter(radius=1.5, sigma=2.0) CDF table
    var ctx = EquiAreaCtx{
        .src = &latlong.img,
        .dst = &eq.img,
        .rad = 1.5,
        .f_int = 1.0,
    };
    const sigma: f32 = 2.0;
    const exp_r = math.expf(-(ctx.rad * ctx.rad) / (2.0 * sigma * sigma));
    var row_sums: [32]f32 = @splat(0.0);
    var total: f32 = 0.0;
    for (0..32) |iy| {
        const py = f32Lerp((@as(f32, @floatFromInt(iy)) + 0.5) / 32.0, -ctx.rad, ctx.rad);
        const gy = f32Max(0.0, math.expf(-(py * py) / (2.0 * sigma * sigma)) - exp_r);
        var rs: f32 = 0.0;
        ctx.cdf_x[iy][0] = 0.0;
        for (0..32) |ix| {
            const px = f32Lerp((@as(f32, @floatFromInt(ix)) + 0.5) / 32.0, -ctx.rad, ctx.rad);
            const gx = f32Max(0.0, math.expf(-(px * px) / (2.0 * sigma * sigma)) - exp_r);
            const fv = gx * gy;
            ctx.f_vals[iy][ix] = fv;
            rs += fv;
            ctx.cdf_x[iy][ix + 1] = rs;
        }
        if (rs > 0.0) {
            for (0..33) |ix| ctx.cdf_x[iy][ix] /= rs;
            ctx.cdf_x[iy][32] = 1.0;
        }
        row_sums[iy] = rs;
        total += rs;
    }
    ctx.cdf_y[0] = 0.0;
    var acc_y: f32 = 0.0;
    for (0..32) |iy| {
        acc_y += row_sums[iy];
        ctx.cdf_y[iy + 1] = if (total > 0.0) (acc_y / total) else (@as(f32, @floatFromInt(iy + 1)) / 32.0);
    }
    ctx.cdf_y[32] = 1.0;

    const res_u: usize = @intCast(resolution);
    if (resolution >= 32) {
        thread.parallelFor(res_u, 4, &ctx, equiaRows);
    } else {
        equiaRows(&ctx, 0, res_u);
    }

    return if (imgdocWrite(allocator, out_file.?, &eq, false)) 0 else 1;
}

// ============================================================================
// 26. Subcommands: makeemitters & noisybit
// ============================================================================

fn cmdMakeemitters(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var ds: i32 = 1;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseI32Flag(&idx, argv, "downsample", &ds, &err)) {
            if (err) return 1;
        } else if (argv[idx].len > 0 and argv[idx][0] == '-') {
            eprint("imgtool makeemitters: unknown flag \"{s}\"\n", .{argv[idx]});
            return 1;
        } else if (in_file == null) {
            in_file = argv[idx];
        } else {
            fs.writeStderr("imgtool makeemitters: multiple input filenames provided.\n");
            return 1;
        }
    }
    if (in_file == null) {
        fs.writeStderr("imgtool makeemitters: missing image filename.\n");
        return 1;
    }
    if (ds <= 0) {
        fs.writeStderr("imgtool makeemitters: --downsample must be positive.\n");
        return 1;
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool makeemitters: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    var rgb_idx: [3]usize = .{ 0, 0, 0 };
    if (!imgdocFindRgb(&doc, &rgb_idx)) {
        eprint("imgtool makeemitters: {s} doesn't have R, G, B channels.\n", .{in_file.?});
        return 1;
    }

    const w = doc.img.width;
    const h = doc.img.height;
    const wu: usize = @intCast(w);
    const nc: usize = @intCast(doc.img.n_channels);
    const pix = doc.img.pixels_f32.?;
    const aspect: f32 = @as(f32, @floatFromInt(w)) / @as(f32, @floatFromInt(h));

    var out = StdoutBuf{};
    defer out.flush();
    var b0: [64]u8 = undefined;
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    var b3: [64]u8 = undefined;

    out.writeBytes("AttributeBegin\n");
    out.writeBytes("Material \"matte\" \"rgb Kd\" [0 0 0]\n");
    var y: i32 = 0;
    while (y < h) : (y += ds) {
        const y_end = @min(y + ds, h);
        var x: i32 = 0;
        while (x < w) : (x += ds) {
            const x_end = @min(x + ds, w);
            var sum = [3]f32{ 0.0, 0.0, 0.0 };
            var py: i32 = y;
            while (py < y_end) : (py += 1) {
                var px: i32 = x;
                while (px < x_end) : (px += 1) {
                    const p = pix[(@as(usize, @intCast(py)) * wu + @as(usize, @intCast(px))) * nc ..];
                    sum[0] += p[rgb_idx[0]];
                    sum[1] += p[rgb_idx[1]];
                    sum[2] += p[rgb_idx[2]];
                }
            }
            const n_px: f32 = @floatFromInt(@as(i64, x_end - x) * @as(i64, y_end - y));
            out.print("AreaLightSource \"diffuse\" \"rgb L\" [ {s} {s} {s} ]\n", .{
                fmtFloatBuf(&b0, @floatCast(sum[0] / n_px), 'f', 0, 6),
                fmtFloatBuf(&b1, @floatCast(sum[1] / n_px), 'f', 0, 6),
                fmtFloatBuf(&b2, @floatCast(sum[2] / n_px), 'f', 0, 6),
            });
            const x0 = aspect * (1.0 - @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w))) - aspect * 0.5;
            const x1 = aspect * (1.0 - @as(f32, @floatFromInt(x_end)) / @as(f32, @floatFromInt(w))) - aspect * 0.5;
            const y0 = 1.0 - @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(h));
            const y1 = 1.0 - @as(f32, @floatFromInt(y_end)) / @as(f32, @floatFromInt(h));
            const sx0 = fmtFloatBuf(&b0, @floatCast(x0), 'f', 0, 6);
            const sx1 = fmtFloatBuf(&b1, @floatCast(x1), 'f', 0, 6);
            const sy0 = fmtFloatBuf(&b2, @floatCast(y0), 'f', 0, 6);
            const sy1 = fmtFloatBuf(&b3, @floatCast(y1), 'f', 0, 6);
            out.print("Shape \"bilinear\" \"point3 P\" [ {s} {s} 0 {s} {s} 0 {s} {s} 0 {s} {s} 0 ]\n", .{
                sx0, sy0, sx1, sy0, sx0, sy1, sx1, sy1,
            });
        }
    }
    out.writeBytes("AttributeEnd\n");
    return 0;
}

fn cmdNoisybit(allocator: std.mem.Allocator, argv: []const []const u8) u8 {
    var in_file: ?[]const u8 = null;
    var pixel_str: ?[]const u8 = null;
    var pixel = [2]i32{ 0, 0 };
    var width: i32 = 10;
    var n_inst: i32 = 100;
    var sigma: f32 = 0.1;
    var err = false;

    var idx: usize = 0;
    while (idx < argv.len) : (idx += 1) {
        if (parseStrFlag(&idx, argv, "pixel", &pixel_str, &err) or
            parseI32Flag(&idx, argv, "width", &width, &err) or
            parseF32Flag(&idx, argv, "sigma", &sigma, &err) or
            parseI32Flag(&idx, argv, "n", &n_inst, &err))
        {
            if (err) return 1;
        } else if (in_file == null and argv[idx].len > 0 and argv[idx][0] != '-') {
            in_file = argv[idx];
        } else {
            eprint("imgtool noisybit: unexpected argument \"{s}\"\n", .{argv[idx]});
            return 1;
        }
    }
    if (in_file == null) {
        fs.writeStderr("imgtool noisybit: missing input filename.\n");
        return 1;
    }
    if (pixel_str) |ps| {
        if (!imgParseCsvI32(ps, &pixel)) {
            eprint("imgtool noisybit: invalid --pixel \"{s}\".\n", .{ps});
            return 1;
        }
    }

    var doc = ImgDoc{};
    if (!imgdocRead(allocator, in_file.?, &doc)) {
        eprint("imgtool noisybit: failed to read \"{s}\".\n", .{in_file.?});
        return 1;
    }
    defer doc.deinit(allocator);

    var rgb_idx: [3]usize = .{ 0, 0, 0 };
    if (!imgdocFindRgb(&doc, &rgb_idx)) {
        eprint("imgtool noisybit: {s} doesn't have R, G, B channels.\n", .{in_file.?});
        return 1;
    }

    const w = doc.img.width;
    const h = doc.img.height;
    const wu: usize = @intCast(w);
    const nc: usize = @intCast(doc.img.n_channels);
    if (width < 0 or @as(i64, pixel[0]) - width < 0 or @as(i64, pixel[0]) + width >= w or
        @as(i64, pixel[1]) - width < 0 or @as(i64, pixel[1]) + width >= h)
    {
        eprint("imgtool noisybit: pixel ({d},{d}) with width {d} out of bounds ({d},{d}).\n", .{
            pixel[0], pixel[1], width, w, h,
        });
        return 1;
    }

    var rng = PbrtRNG.default();
    var mbuf: std.ArrayList(u8) = .empty;
    defer mbuf.deinit(allocator);
    var bbuf: std.ArrayList(u8) = .empty;
    defer bbuf.deinit(allocator);
    var fb: [64]u8 = undefined;
    const pix = doc.img.pixels_f32.?;

    var inst: i32 = 0;
    while (inst < n_inst) : (inst += 1) {
        for (0..3) |c| {
            var first = true;
            var dx: i32 = -width;
            while (dx <= width) : (dx += 1) {
                var dy: i32 = -width;
                while (dy <= width) : (dy += 1) {
                    const u_val = f32Clamp(rng.nextF32(), 1e-7, 1.0 - 1e-7);
                    const noise = sqrt2_f * sigma * math.erfinvf(2.0 * u_val - 1.0);
                    const p = pix[(@as(usize, @intCast(pixel[1] + dy)) * wu + @as(usize, @intCast(pixel[0] + dx))) * nc ..];
                    mbuf.append(allocator, if (first) ' ' else ',') catch return 1;
                    mbuf.appendSlice(allocator, fmtFloatBuf(&fb, @floatCast(p[rgb_idx[c]] + noise), 'f', 0, 6)) catch return 1;
                    mbuf.append(allocator, ' ') catch return 1;
                    first = false;
                }
            }
            mbuf.append(allocator, '\n') catch return 1;

            const cp = pix[(@as(usize, @intCast(pixel[1])) * wu + @as(usize, @intCast(pixel[0]))) * nc ..];
            bbuf.appendSlice(allocator, fmtFloatBuf(&fb, @floatCast(cp[rgb_idx[c]]), 'f', 0, 6)) catch return 1;
            bbuf.append(allocator, '\n') catch return 1;
        }
    }

    fs.writeFile("m.csv", mbuf.items) catch return 1;
    fs.writeFile("b.csv", bbuf.items) catch return 1;
    return 0;
}

// ============================================================================
// 27. Top-Level Dispatcher & Entrypoint
// ============================================================================

pub fn imgtoolRun(allocator: std.mem.Allocator, args: []const []const u8) u8 {
    if (args.len < 2) {
        printHelpAll();
        return 0;
    }

    const cmd = args[1];
    const sub_argv = args[2..];

    if (imgStreqCi(cmd, "info")) return cmdInfo(allocator, sub_argv);
    if (imgStreqCi(cmd, "diff")) return cmdDiff(allocator, sub_argv);
    if (imgStreqCi(cmd, "convert")) return cmdConvert(allocator, sub_argv, false);
    if (imgStreqCi(cmd, "acesfilmic") or imgStreqCi(cmd, "aces-filmic")) return cmdConvert(allocator, sub_argv, true);
    if (imgStreqCi(cmd, "makesky")) return cmdMakesky(allocator, sub_argv);
    if (imgStreqCi(cmd, "average") or imgStreqCi(cmd, "avg")) return cmdAverage(allocator, sub_argv);
    if (imgStreqCi(cmd, "assemble")) return cmdAssemble(allocator, sub_argv);
    if (imgStreqCi(cmd, "bloom")) return cmdBloom(allocator, sub_argv);
    if (imgStreqCi(cmd, "falsecolor")) return cmdFalsecolor(allocator, sub_argv);
    if (imgStreqCi(cmd, "whitebalance")) return cmdWhitebalance(allocator, sub_argv);
    if (imgStreqCi(cmd, "cat")) return cmdCat(allocator, sub_argv);
    if (imgStreqCi(cmd, "error")) return cmdError(allocator, sub_argv);
    if (imgStreqCi(cmd, "splitn")) return cmdSplitn(allocator, sub_argv);
    if (imgStreqCi(cmd, "scalenormalmap") or imgStreqCi(cmd, "scalen")) return cmdScalenormalmap(allocator, sub_argv);
    if (imgStreqCi(cmd, "pad")) return cmdPad(allocator, sub_argv);
    if (imgStreqCi(cmd, "makeequiarea")) return cmdMakeequiarea(allocator, sub_argv);
    if (imgStreqCi(cmd, "makeemitters")) return cmdMakeemitters(allocator, sub_argv);
    if (imgStreqCi(cmd, "noisybit")) return cmdNoisybit(allocator, sub_argv);
    if (imgStreqCi(cmd, "help") or imgStreqCi(cmd, "-help") or
        imgStreqCi(cmd, "--help") or imgStreqCi(cmd, "-h"))
    {
        return cmdHelp(sub_argv);
    }

    eprint("imgtool: unknown command \"{s}\".\n", .{cmd});
    printHelpAll();
    return 1;
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const allocator = mem.gpa;
    return imgtoolRun(allocator, args);
}
