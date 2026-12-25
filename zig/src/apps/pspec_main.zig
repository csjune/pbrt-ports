// zig/src/apps/pspec_main.zig — Zero-CRT Zig 0.17.1 port of pbrt-v4 pspec.
// Ported from c/src/apps/pspec_main.c.
// Computes 2D Fourier power spectra (EXR/PFM + radial average TXT) of all 16 pbrt-v4
// sampler point sets, parallelized across CPU cores via pbrt.thread.parallelFor.

const std = @import("std");
const pbrt = @import("pbrt");

const types = pbrt.types;
const math = pbrt.math;
const mem = pbrt.mem;
const thread = pbrt.thread;
const fs = pbrt.fs;
const vecmath = pbrt.vecmath;
const sampling = pbrt.sampling;
const codec = pbrt.codec;

const Float = types.Float;
const Vec2 = vecmath.Vec2;
const Point2i = vecmath.Point2i;

// ============================================================================
// Sampler IDs (all 16 pbrt-v4 / c / ll samplers)
// ============================================================================

const SamplerId = enum(i32) {
    invalid = -1,
    grid = 0,
    lhs = 1,
    halton = 2,
    halton_perm = 3,
    halton_owen = 4,
    independent = 5,
    stratified = 6,
    pmj02bn = 7,
    sobol = 8,
    sobol_perm = 9,
    sobol_fastowen = 10,
    sobol_owen = 11,
    sobol_z = 12,
    stdin_binary = 13,
    stdin_dat = 14,
    cwd_pts = 15,
};

inline fn lowerAscii(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn lookupSampler(name: []const u8) SamplerId {
    if (fs.asciiEqlIgnoreCase(name, "grid")) return .grid;
    if (fs.asciiEqlIgnoreCase(name, "lhs")) return .lhs;
    if (fs.asciiEqlIgnoreCase(name, "halton")) return .halton;
    if (fs.asciiEqlIgnoreCase(name, "halton.permutedigits")) return .halton_perm;
    if (fs.asciiEqlIgnoreCase(name, "halton.owen")) return .halton_owen;
    if (fs.asciiEqlIgnoreCase(name, "independent")) return .independent;
    if (fs.asciiEqlIgnoreCase(name, "stratified")) return .stratified;
    if (fs.asciiEqlIgnoreCase(name, "pmj02bn")) return .pmj02bn;
    if (fs.asciiEqlIgnoreCase(name, "sobol")) return .sobol;
    if (fs.asciiEqlIgnoreCase(name, "sobol.permutedigits")) return .sobol_perm;
    if (fs.asciiEqlIgnoreCase(name, "sobol.fastowen")) return .sobol_fastowen;
    if (fs.asciiEqlIgnoreCase(name, "sobol.owen")) return .sobol_owen;
    if (fs.asciiEqlIgnoreCase(name, "sobol.z") or fs.asciiEqlIgnoreCase(name, "zsobol")) return .sobol_z;
    if (fs.asciiEqlIgnoreCase(name, "stdin.binary")) return .stdin_binary;
    if (fs.asciiEqlIgnoreCase(name, "stdin.dat")) return .stdin_dat;
    if (fs.asciiEqlIgnoreCase(name, "cwd.pts")) return .cwd_pts;
    return .invalid;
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
// Growable Output Buffer & Fixed-6 Formatter (for radial average .txt)
// ============================================================================

const StrBuf = struct {
    list: std.ArrayList(u8) = .empty,
    oom: bool = false,

    fn deinit(self: *StrBuf, allocator: std.mem.Allocator) void {
        self.list.deinit(allocator);
    }

    fn pushBytes(self: *StrBuf, allocator: std.mem.Allocator, s: []const u8) void {
        if (self.oom or s.len == 0) return;
        self.list.appendSlice(allocator, s) catch {
            self.oom = true;
        };
    }

    fn pushChar(self: *StrBuf, allocator: std.mem.Allocator, c: u8) void {
        if (self.oom) return;
        self.list.append(allocator, c) catch {
            self.oom = true;
        };
    }

    fn pushU64(self: *StrBuf, allocator: std.mem.Allocator, val_in: u64) void {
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
            self.pushChar(allocator, tmp[n]);
        }
    }

    fn pushI64(self: *StrBuf, allocator: std.mem.Allocator, v: i64) void {
        if (v < 0) {
            self.pushChar(allocator, '-');
            self.pushU64(allocator, @abs(v));
        } else {
            self.pushU64(allocator, @intCast(v));
        }
    }

    fn pushF64Fixed6(self: *StrBuf, allocator: std.mem.Allocator, v: f64) void {
        if (math.isnan(v)) {
            self.pushBytes(allocator, "NaN");
            return;
        }
        const neg = (types.f64ToU64(v) >> 63) != 0;
        const av = math.fabs(v);
        if (math.isinf(v)) {
            if (neg) self.pushChar(allocator, '-');
            self.pushBytes(allocator, "Inf");
            return;
        }
        if (neg)
            self.pushChar(allocator, '-');

        if (av < 4503599627370496.0) {
            const fl = math.floor(av);
            const frac = av - fl;
            var fint: u64 = @intFromFloat(math.floor(frac * 1000000.0 + 0.5));
            var ip: u64 = @intFromFloat(fl);
            if (fint >= 1000000) {
                fint -= 1000000;
                ip += 1;
            }
            self.pushU64(allocator, ip);
            var fbuf: [7]u8 = undefined;
            fbuf[0] = '.';
            var k: usize = 6;
            while (k >= 1) : (k -= 1) {
                fbuf[k] = @as(u8, @intCast(fint % 10)) + '0';
                fint /= 10;
            }
            self.pushBytes(allocator, &fbuf);
            return;
        }
        if (av < 1e19) {
            self.pushU64(allocator, @intFromFloat(av));
            self.pushBytes(allocator, ".000000");
            return;
        }
        var sv = av;
        var nz: usize = 0;
        while (sv >= 1e18) {
            sv /= 10.0;
            nz += 1;
        }
        self.pushU64(allocator, @intFromFloat(sv));
        for (0..nz) |_| self.pushChar(allocator, '0');
        self.pushBytes(allocator, ".000000");
    }
};

// ============================================================================
// Buffered Character / Float Scanner (for stdin.dat & cwd.pts)
// ============================================================================

const CharReader = struct {
    file: std.Io.File,
    io: std.Io,
    buf: []u8,
    pos: usize,
    len: usize,
    pushback: i32,

    fn init(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File) !CharReader {
        const buf = try allocator.alloc(u8, 65536);
        return .{
            .file = file,
            .io = io,
            .buf = buf,
            .pos = 0,
            .len = 0,
            .pushback = -1,
        };
    }

    fn deinit(self: *CharReader, allocator: std.mem.Allocator) void {
        if (self.buf.len > 0) {
            allocator.free(self.buf);
            self.buf = &.{};
        }
    }

    fn get(self: *CharReader) i32 {
        if (self.pushback >= 0) {
            const c = self.pushback;
            self.pushback = -1;
            return c;
        }
        if (self.pos >= self.len) {
            const bufs = [_][]u8{self.buf};
            const got = self.file.readStreaming(self.io, &bufs) catch return -1;
            if (got == 0)
                return -1;
            self.pos = 0;
            self.len = got;
        }
        const ch = self.buf[self.pos];
        self.pos += 1;
        return @intCast(ch);
    }

    fn unget(self: *CharReader, c: i32) void {
        if (c >= 0)
            self.pushback = c;
    }

    fn scanF32(self: *CharReader, out: *f32) bool {
        var tok: [256]u8 = undefined;
        var n: usize = 0;
        var c: i32 = undefined;
        while (true) {
            c = self.get();
            if (c < 0) return false;
            if (!(c == ' ' or (c >= '\t' and c <= '\r'))) break;
        }

        var neg = false;
        if (c == '+' or c == '-') {
            neg = (c == '-');
            tok[n] = @intCast(c);
            n += 1;
            c = self.get();
            if (c < 0) return false;
        }

        if (c == 'i' or c == 'I') {
            const c1 = self.get();
            if (c1 != 'n' and c1 != 'N') {
                self.unget(c1);
                return false;
            }
            const c2 = self.get();
            if (c2 != 'f' and c2 != 'F') {
                self.unget(c2);
                return false;
            }
            const c3 = self.get();
            if (c3 == 'i' or c3 == 'I') {
                const rest = [4]u8{ 'n', 'i', 't', 'y' };
                for (rest) |expected| {
                    const ck = self.get();
                    if (ck < 0 or lowerAscii(@intCast(ck)) != expected) {
                        self.unget(ck);
                        return false;
                    }
                }
            } else {
                self.unget(c3);
            }
            out.* = if (neg) -std.math.inf(f32) else std.math.inf(f32);
            return true;
        }

        if (c == 'n' or c == 'N') {
            const c1 = self.get();
            if (c1 != 'a' and c1 != 'A') {
                self.unget(c1);
                return false;
            }
            const c2 = self.get();
            if (c2 != 'n' and c2 != 'N') {
                self.unget(c2);
                return false;
            }
            const c3 = self.get();
            if (c3 == '(') {
                while (true) {
                    const cp = self.get();
                    if (cp < 0 or cp == ')') break;
                }
            } else {
                self.unget(c3);
            }
            out.* = if (neg) -std.math.nan(f32) else std.math.nan(f32);
            return true;
        }

        var have_dig = false;
        while (c >= '0' and c <= '9') {
            have_dig = true;
            if (n < 220) {
                tok[n] = @intCast(c);
                n += 1;
            }
            c = self.get();
        }
        if (c == '.') {
            if (n < 220) {
                tok[n] = '.';
                n += 1;
            }
            c = self.get();
            while (c >= '0' and c <= '9') {
                have_dig = true;
                if (n < 220) {
                    tok[n] = @intCast(c);
                    n += 1;
                }
                c = self.get();
            }
        }
        if (!have_dig) {
            self.unget(c);
            return false;
        }
        if (c == 'e' or c == 'E') {
            if (n < 250) {
                tok[n] = 'e';
                n += 1;
            }
            c = self.get();
            if (c == '+' or c == '-') {
                if (n < 250) {
                    tok[n] = @intCast(c);
                    n += 1;
                }
                c = self.get();
            }
            var have_exp = false;
            while (c >= '0' and c <= '9') {
                have_exp = true;
                if (n < 254) {
                    tok[n] = @intCast(c);
                    n += 1;
                }
                c = self.get();
            }
            if (!have_exp) {
                self.unget(c);
                return false;
            }
        }
        self.unget(c);
        const d = std.fmt.parseFloat(f64, tok[0..n]) catch return false;
        out.* = @floatCast(d);
        return true;
    }
};

// ============================================================================
// Persistent Input State (stdin.dat & cwd.pts)
// ============================================================================

fn lessThanBytes(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

const IoState = struct {
    stdin_reader: ?CharReader = null,
    cwd_files: std.ArrayList([]u8) = .empty,
    cwd_offset: usize = 0,
    cwd_init: bool = false,

    fn deinit(self: *IoState, allocator: std.mem.Allocator) void {
        if (self.stdin_reader) |*sr| {
            sr.deinit(allocator);
            self.stdin_reader = null;
        }
        for (self.cwd_files.items) |name| {
            allocator.free(name);
        }
        self.cwd_files.deinit(allocator);
        self.cwd_offset = 0;
        self.cwd_init = false;
    }

    fn initCwdFiles(self: *IoState, allocator: std.mem.Allocator, io: std.Io) bool {
        if (self.cwd_init)
            return true;
        self.cwd_init = true;

        var dir = std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true }) catch {
            fs.writeStderr("pspec: unable to read directory\n");
            return false;
        };
        defer dir.close(io);

        var it = dir.iterateAssumeFirstIteration();
        while (true) {
            const maybe_entry = it.next(io) catch {
                fs.writeStderr("pspec: unable to read directory\n");
                return false;
            };
            const entry = maybe_entry orelse break;
            if (entry.kind == .directory) continue;
            if (!std.mem.startsWith(u8, entry.name, "pts-")) continue;

            const dup = allocator.dupe(u8, entry.name) catch {
                fs.writeStderr("pspec: out of memory\n");
                return false;
            };
            self.cwd_files.append(allocator, dup) catch {
                allocator.free(dup);
                fs.writeStderr("pspec: out of memory\n");
                return false;
            };
        }

        std.mem.sort([]u8, self.cwd_files.items, {}, lessThanBytes);
        self.cwd_offset = 0;
        return true;
    }
};

// ============================================================================
// All 16 Point-Set Generators (matching pbrt-v4 & c/apps/pspec_main.c)
// ============================================================================

const GenStatus = enum {
    ok,
    eof,
    fatal,
};

fn generateSamples(
    allocator: std.mem.Allocator,
    io: std.Io,
    io_state: *IoState,
    sid: SamplerId,
    npoints: i32,
    iter: i32,
    seed: i32,
    out_pts: []Vec2,
    out_cnt: *usize,
) GenStatus {
    const npts_u: usize = @intCast(npoints);

    switch (sid) {
        .grid => {
            const sq: usize = @intFromFloat(math.sqrt(@as(f64, @floatFromInt(npoints))));
            const sq_f: Float = @floatFromInt(sq);
            var k: usize = 0;
            for (0..sq) |row| {
                for (0..sq) |col| {
                    out_pts[k] = .{
                        .x = @as(Float, @floatFromInt(row)) / sq_f,
                        .y = @as(Float, @floatFromInt(col)) / sq_f,
                    };
                    k += 1;
                }
            }
            out_cnt.* = k;
            return .ok;
        },

        .lhs => {
            var rng = vecmath.PbrtRNG.init(@bitCast(@as(i64, seed)), @bitCast(@as(i64, iter)));
            const np_f: Float = @floatFromInt(npoints);
            for (0..npts_u) |idx| {
                // Sequence RNG draws explicitly left-to-right (x then y).
                const ux = rng.nextFloat();
                const uy = rng.nextFloat();
                const fi: Float = @floatFromInt(idx);
                out_pts[idx] = .{
                    .x = (fi + ux) / np_f,
                    .y = (fi + uy) / np_f,
                };
            }
            for (0..npts_u) |idx| {
                const other: usize = idx + @as(usize, rng.nextU32Bounded(@intCast(npts_u - idx)));
                const tmp = out_pts[idx].x;
                out_pts[idx].x = out_pts[other].x;
                out_pts[other].x = tmp;
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .halton => {
            for (0..npts_u) |idx| {
                out_pts[idx] = .{
                    .x = sampling.radicalInverse(0, @intCast(idx)),
                    .y = sampling.radicalInverse(1, @intCast(idx)),
                };
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .halton_perm => {
            var rng = vecmath.PbrtRNG.init(@bitCast(@as(i64, seed)), @bitCast(@as(i64, iter)));
            const pseed2: i32 = @bitCast(rng.nextU32());
            const pseed3: i32 = @bitCast(rng.nextU32());

            const max_d2: usize = if (types.float_as_double) 54 else 25;
            const max_d3: usize = if (types.float_as_double) 35 else 17;

            var perm2: [max_d2][2]u16 = undefined;
            for (0..max_d2) |d| {
                const ds: u32 = @truncate(vecmath.hashI32_3(2, @intCast(d), pseed2));
                perm2[d][0] = @intCast(vecmath.permutationElement(0, 2, ds));
                perm2[d][1] = @intCast(vecmath.permutationElement(1, 2, ds));
            }
            var perm3: [max_d3][3]u16 = undefined;
            for (0..max_d3) |d| {
                const ds: u32 = @truncate(vecmath.hashI32_3(3, @intCast(d), pseed3));
                perm3[d][0] = @intCast(vecmath.permutationElement(0, 3, ds));
                perm3[d][1] = @intCast(vecmath.permutationElement(1, 3, ds));
                perm3[d][2] = @intCast(vecmath.permutationElement(2, 3, ds));
            }

            const inv3: Float = @as(Float, 1.0) / @as(Float, 3.0);
            for (0..npts_u) |idx| {
                var a2: u64 = @intCast(idx);
                var r2: u64 = 0;
                var im2: Float = 1.0;
                var d2: usize = 0;
                while (d2 < max_d2 and (@as(Float, 1.0) - im2) < @as(Float, 1.0)) : (d2 += 1) {
                    const dig: usize = @intCast(a2 & 1);
                    a2 >>= 1;
                    r2 = (r2 << 1) | @as(u64, perm2[d2][dig]);
                    im2 *= 0.5;
                }
                const x = types.fmin(im2 * @as(Float, @floatFromInt(r2)), types.one_minus_eps);

                var a3: u64 = @intCast(idx);
                var r3: u64 = 0;
                var im3: Float = 1.0;
                var d3: usize = 0;
                while (d3 < max_d3 and (@as(Float, 1.0) - @as(Float, 2.0) * im3) < @as(Float, 1.0)) : (d3 += 1) {
                    const nxt = a3 / 3;
                    const dig: usize = @intCast(a3 - nxt * 3);
                    a3 = nxt;
                    r3 = r3 * 3 + @as(u64, perm3[d3][dig]);
                    im3 *= inv3;
                }
                const y = types.fmin(im3 * @as(Float, @floatFromInt(r3)), types.one_minus_eps);
                out_pts[idx] = .{ .x = x, .y = y };
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .halton_owen => {
            var rng = vecmath.PbrtRNG.init(@bitCast(@as(i64, seed)), @bitCast(@as(i64, iter)));
            const r0 = rng.nextU32();
            const r1 = rng.nextU32();
            for (0..npts_u) |idx| {
                out_pts[idx] = .{
                    .x = sampling.sobolSample(@intCast(idx), 0, .owen, r0),
                    .y = sampling.owenScrambledRadicalInverse(1, @intCast(idx), r1),
                };
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .independent => {
            const h = vecmath.hashI32_3(0, 0, seed);
            const m = vecmath.mixBits(h);
            var rng = vecmath.PbrtRNG.default();
            for (0..npts_u) |idx| {
                rng.setSequence(h, m);
                rng.advance(@as(i64, @intCast(idx)) * 65536);
                const ux = rng.nextFloat();
                const uy = rng.nextFloat();
                out_pts[idx] = .{ .x = ux, .y = uy };
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .stratified => {
            const sq: i32 = @intFromFloat(math.sqrt(@as(f64, @floatFromInt(npoints))));
            const spp: i32 = sq * sq;
            const sq_f: Float = @floatFromInt(sq);
            const h3 = vecmath.hashI32_3(0, 0, seed);
            const m3 = vecmath.mixBits(h3);
            const h4: u32 = @truncate(vecmath.hashI32_4(0, 0, 0, seed));
            var rng = vecmath.PbrtRNG.default();
            const spp_u: usize = @intCast(spp);
            for (0..spp_u) |idx| {
                rng.setSequence(h3, m3);
                rng.advance(@as(i64, @intCast(idx)) * 65536);
                const stratum = vecmath.permutationElement(@intCast(idx), @intCast(spp), h4);
                const sx = @rem(stratum, sq);
                const sy = @divTrunc(stratum, sq);
                const dx = rng.nextFloat();
                const dy = rng.nextFloat();
                out_pts[idx] = .{
                    .x = (@as(Float, @floatFromInt(sx)) + dx) / sq_f,
                    .y = (@as(Float, @floatFromInt(sy)) + dy) / sq_f,
                };
            }
            out_cnt.* = spp_u;
            return .ok;
        },

        .pmj02bn => {
            if (npts_u > sampling.pmj02bn_samples) {
                fs.writeStderr("pspec: PMJ02BNSampler only supports up to 65536 sample pts.\n");
                return .fatal;
            }
            // StartPixelSample({0,0}, i, 0) sets dimension=2 -> set 1 + BlueNoise(2/3, {0,0})
            const bn_x = sampling.blueNoise(2, .{ .x = 0, .y = 0 });
            const bn_y = sampling.blueNoise(3, .{ .x = 0, .y = 0 });
            for (0..npts_u) |idx| {
                var uv = sampling.getPmj02bnSample(1, @intCast(idx));
                uv.x += bn_x;
                uv.y += bn_y;
                if (uv.x >= 1.0) uv.x -= 1.0;
                if (uv.y >= 1.0) uv.y -= 1.0;
                out_pts[idx] = .{
                    .x = types.fmin(uv.x, types.one_minus_eps),
                    .y = types.fmin(uv.y, types.one_minus_eps),
                };
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .sobol, .sobol_perm, .sobol_fastowen, .sobol_owen => {
            const strat: sampling.RandomizeStrategy = switch (sid) {
                .sobol => .none,
                .sobol_perm => .permute_digits,
                .sobol_fastowen => .fast_owen,
                else => .owen,
            };
            var sampler = sampling.Sampler.init(allocator, .padded_sobol, npoints, .{ .x = 1, .y = 1 }, strat, seed) catch {
                fs.writeStderr("pspec: out of memory\n");
                return .fatal;
            };
            defer sampler.deinit(allocator);
            for (0..npts_u) |idx| {
                sampler.startPixel(.{ .x = 0, .y = 0 }, @intCast(idx), 0);
                out_pts[idx] = sampler.get2D();
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .sobol_z => {
            if (!vecmath.isPow2(@intCast(npoints))) {
                fs.writeStderr("pspec: Must use power of 2 points for \"sobol.z\".\n");
                return .fatal;
            }
            const half_log: u5 = @intCast(@divTrunc(vecmath.log2Int(@intCast(npoints)), 2));
            const n: i32 = @as(i32, 1) << half_log;
            const spp: i32 = @divTrunc(npoints, n * n);
            const nf: Float = @floatFromInt(n);

            var sampler = sampling.Sampler.init(allocator, .zsobol, spp, .{ .x = n, .y = n }, .owen, seed) catch {
                fs.writeStderr("pspec: out of memory\n");
                return .fatal;
            };
            defer sampler.deinit(allocator);

            const n_u: usize = @intCast(n);
            const spp_u: usize = @intCast(spp);
            var k: usize = 0;
            for (0..n_u) |py| {
                for (0..n_u) |px| {
                    for (0..spp_u) |sp| {
                        sampler.startPixel(.{ .x = @intCast(px), .y = @intCast(py) }, @intCast(sp), 0);
                        const uv = sampler.get2D();
                        out_pts[k] = .{
                            .x = (@as(Float, @floatFromInt(px)) + uv.x) / nf,
                            .y = (@as(Float, @floatFromInt(py)) + uv.y) / nf,
                        };
                        k += 1;
                    }
                }
            }
            out_cnt.* = k;
            return .ok;
        },

        .stdin_binary => {
            const stdin_file = std.Io.File.stdin();
            for (0..npts_u) |idx| {
                var raw: [8]u8 = undefined;
                var got: usize = 0;
                while (got < 8) {
                    const bufs = [_][]u8{raw[got..]};
                    const r = stdin_file.readStreaming(io, &bufs) catch 0;
                    if (r == 0) {
                        if (idx > 0) {
                            writeStderrFmt(
                                allocator,
                                "pspec: Partial point set provided in standard input: have {d} points at EOF.\n",
                                .{idx},
                            );
                            return .fatal;
                        }
                        out_cnt.* = 0;
                        return .eof;
                    }
                    got += r;
                }
                const px: f32 = @bitCast(raw[0..4].*);
                const py: f32 = @bitCast(raw[4..8].*);
                out_pts[idx] = .{ .x = @floatCast(px), .y = @floatCast(py) };
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .stdin_dat => {
            if (io_state.stdin_reader == null) {
                io_state.stdin_reader = CharReader.init(allocator, io, std.Io.File.stdin()) catch {
                    fs.writeStderr("pspec: out of memory\n");
                    return .fatal;
                };
            }
            const reader = &io_state.stdin_reader.?;
            for (0..npts_u) |idx| {
                var px: f32 = 0.0;
                var py: f32 = 0.0;
                if (!reader.scanF32(&px) or !reader.scanF32(&py)) {
                    if (idx > 0) {
                        writeStderrFmt(
                            allocator,
                            "pspec: Partial point set provided in standard input: have {d} points at EOF.\n",
                            .{idx},
                        );
                        return .fatal;
                    }
                    out_cnt.* = 0;
                    return .eof;
                }
                out_pts[idx] = .{ .x = @floatCast(px), .y = @floatCast(py) };
            }
            // Skip until '#' or EOF
            while (true) {
                const ch = reader.get();
                if (ch < 0 or ch == '#') break;
            }
            out_cnt.* = npts_u;
            return .ok;
        },

        .cwd_pts => {
            if (!io_state.initCwdFiles(allocator, io))
                return .fatal;
            if (io_state.cwd_files.items.len == 0) {
                fs.writeStderr("pspec: No *.dat files found in current directory.\n");
                return .fatal;
            }
            while (io_state.cwd_offset < io_state.cwd_files.items.len) {
                const fn_name = io_state.cwd_files.items[io_state.cwd_offset];
                const file = std.Io.Dir.cwd().openFile(io, fn_name, .{ .allow_directory = false }) catch {
                    writeStderrFmt(allocator, "pspec: {s}: unable to open file\n", .{fn_name});
                    return .fatal;
                };
                defer file.close(io);

                var fcr = CharReader.init(allocator, io, file) catch {
                    fs.writeStderr("pspec: out of memory\n");
                    return .fatal;
                };
                defer fcr.deinit(allocator);

                var complete = true;
                var idx: usize = 0;
                while (idx < npts_u) : (idx += 1) {
                    var px: f32 = 0.0;
                    var py: f32 = 0.0;
                    if (!fcr.scanF32(&px) or !fcr.scanF32(&py)) {
                        complete = false;
                        break;
                    }
                    out_pts[idx] = .{ .x = @floatCast(px), .y = @floatCast(py) };
                }
                io_state.cwd_offset += 1;
                if (!complete) {
                    writeStderrFmt(
                        allocator,
                        "Warning: {s}: premature EOF. Read {d} / {d} points. Ignoring file.\n",
                        .{ fn_name, idx, npoints },
                    );
                    continue;
                }
                out_cnt.* = npts_u;
                return .ok;
            }
            out_cnt.* = 0;
            return .eof;
        },

        .invalid => {
            out_cnt.* = 0;
            return .eof;
        },
    }
}

// ============================================================================
// Parallel 2D Fourier Transform & Normalization Workers
// ============================================================================

const DftCtx = struct {
    pspec: []f32,
    pts: []const Vec2,
    res: i32,
    n_pts: usize,
};

fn dftWorker(c: *const DftCtx, y_start: usize, y_end: usize) void {
    const res = c.res;
    const res_u: usize = @intCast(res);
    const half: i32 = @divTrunc(res, 2);
    const neg_2pi: Float = @floatCast(-2.0 * types.pi_d);
    const pts = c.pts[0..c.n_pts];

    for (y_start..y_end) |y| {
        const wy: Float = @floatFromInt(@as(i32, @intCast(y)) - half);
        const row = c.pspec[y * res_u .. (y + 1) * res_u];
        for (0..res_u) |x| {
            const wx: Float = @floatFromInt(@as(i32, @intCast(x)) - half);
            var usum: Float = 0.0;
            var vsum: Float = 0.0;
            for (pts) |pt| {
                const ang: Float = neg_2pi * (wx * pt.x + wy * pt.y);
                const sc = math.cfSincos(ang);
                usum += sc.c;
                vsum += sc.s;
            }
            row[x] = @floatCast(@as(Float, @floatCast(row[x])) + (usum * usum + vsum * vsum));
        }
    }
}

const NormCtx = struct {
    pspec: []f32,
    denom: Float,
    res: i32,
};

fn normWorker(c: *const NormCtx, y_start: usize, y_end: usize) void {
    const denom = c.denom;
    const res_u: usize = @intCast(c.res);
    for (y_start..y_end) |y| {
        const row = c.pspec[y * res_u .. (y + 1) * res_u];
        for (0..res_u) |x| {
            row[x] = @floatCast(@as(Float, @floatCast(row[x])) / denom);
        }
    }
}

// ============================================================================
// CLI Option Matching & Usage
// ============================================================================

const OptMatch = enum {
    no_match,
    matched,
    missing_value,
    empty_value,
};

fn matchOpt(args: []const [:0]const u8, idx: *usize, name: []const u8, out_val: *[]const u8) OptMatch {
    const arg: []const u8 = args[idx.*];
    if (arg.len == 0 or arg[0] != '-')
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

const g_usage =
    "usage: pspec <sampler> [<options...>]\n" ++
    "\n" ++
    "Where <sampler> is one of:\n" ++
    "    cwd.pts:         Each file named \"pts-*\" in the current directory is read to\n" ++
    "                     find the sample values for a single point set. Files are\n" ++
    "                     plain text and should just be whitespace-separated sample\n" ++
    "                     values between 0 and 1.\n" ++
    "    grid:            A regular grid of sample points, with floor(sqrt(npoints))\n" ++
    "                     samples.\n" ++
    "    halton:          The first two dimensions of the Halton sequence.\n" ++
    "    halton.owen:     The first two dimensions of the Halton sequence, randomized\n" ++
    "                     with Owen scrambling.\n" ++
    "    halton.permutedigits:\n" ++
    "                     The first two dimensions of the Halton sequence, randomized\n" ++
    "                     using random digit permutations.\n" ++
    "    independent:     Independent uniform random samples.\n" ++
    "    lhs:             Latin hypercube sampling.\n" ++
    "    pmj02bn:         Progressive multi-jittered (0,2) blue noise points.\n" ++
    "    sobol:           The first two dimensions of the Sobol' sequence.\n" ++
    "    sobol.fastowen:  The first two dimensions of the Sobol' sequence, randomized\n" ++
    "                     using a fast hashing approach.\n" ++
    "    sobol.owen:      The first two dimensions of the Sobol' sequence, randomized\n" ++
    "                     using Owen scrambling.\n" ++
    "    sobol.permutedigits:\n" ++
    "                     The first two dimensions of the Sobol' sequence, randomized\n" ++
    "                     with bitwise permutations.\n" ++
    "    sobol.z:         Randomized Morton z-curve Sobol' (ZSobolSampler).\n" ++
    "    stdin.binary:    Sample values read from stdin as binary 32-bit floats.\n" ++
    "    stdin.dat:       Sample values read from stdin as plain text numbers.\n" ++
    "    stratified:      A grid of stratified sample points.\n" ++
    "\n" ++
    "Options:\n" ++
    "  --npoints <n>        Number of sample points per set. (Default: 1024).\n" ++
    "  --nsets <n>          Number of independent sets. (Default: 4).\n" ++
    "  --outbase <name>     Base filename for saving output (.exr and .txt).\n" ++
    "  --resolution <res>   Resolution of power spectrum image. (Default: 1500).\n" ++
    "\n";

fn printUsage(allocator: std.mem.Allocator, msg0: ?[]const u8, msg1: ?[]const u8) void {
    fs.writeStderr("\n");
    if (msg0) |m0| {
        writeStderrFmt(allocator, "pspec: {s}{s}\n\n", .{ m0, msg1 orelse "" });
    }
    fs.writeStderr(g_usage);
}

// ============================================================================
// Entrypoint
// ============================================================================

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const allocator = mem.gpa;
    const io = init.io;

    if (args.len < 2) {
        printUsage(allocator, null, null);
        return 1;
    }

    var sname: ?[]const u8 = null;
    var outbase: ?[]const u8 = null;
    var outfile: ?[]const u8 = null;
    var npts: i32 = 1024;
    var nsets: i32 = 0;
    var nsets_set = false;
    var res: i32 = 1500;

    var arg_idx: usize = 1;
    while (arg_idx < args.len) : (arg_idx += 1) {
        var val: []const u8 = "";

        var m = matchOpt(args, &arg_idx, "npoints", &val);
        if (m == .no_match) m = matchOpt(args, &arg_idx, "spp", &val);
        switch (m) {
            .empty_value => {
                printUsage(allocator, "invalid value for option", null);
                return 1;
            },
            .missing_value => {
                printUsage(allocator, "missing value for option", null);
                return 1;
            },
            .matched => {
                npts = parseI32Strict(val) orelse {
                    printUsage(allocator, "invalid integer parameter", null);
                    return 1;
                };
                continue;
            },
            .no_match => {},
        }

        m = matchOpt(args, &arg_idx, "resolution", &val);
        if (m == .no_match) m = matchOpt(args, &arg_idx, "res", &val);
        switch (m) {
            .empty_value => {
                printUsage(allocator, "invalid value for option", null);
                return 1;
            },
            .missing_value => {
                printUsage(allocator, "missing value for option", null);
                return 1;
            },
            .matched => {
                res = parseI32Strict(val) orelse {
                    printUsage(allocator, "invalid integer parameter", null);
                    return 1;
                };
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outbase", &val)) {
            .empty_value => {
                printUsage(allocator, "invalid value for option", null);
                return 1;
            },
            .missing_value => {
                printUsage(allocator, "missing value for option", null);
                return 1;
            },
            .matched => {
                outbase = val;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outfile", &val)) {
            .empty_value => {
                printUsage(allocator, "invalid value for option", null);
                return 1;
            },
            .missing_value => {
                printUsage(allocator, "missing value for option", null);
                return 1;
            },
            .matched => {
                outfile = val;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "nsets", &val)) {
            .empty_value => {
                printUsage(allocator, "invalid value for option", null);
                return 1;
            },
            .missing_value => {
                printUsage(allocator, "missing value for option", null);
                return 1;
            },
            .matched => {
                nsets = parseI32Strict(val) orelse {
                    printUsage(allocator, "invalid integer parameter", null);
                    return 1;
                };
                nsets_set = true;
                continue;
            },
            .no_match => {},
        }

        const cur: []const u8 = args[arg_idx];
        if (sname == null) {
            if (cur.len > 0 and cur[0] == '-') {
                printUsage(allocator, null, null);
                return 0;
            }
            sname = cur;
        } else {
            printUsage(allocator, "unknown argument ", cur);
            return 1;
        }
    }

    const sampler_name = sname orelse {
        printUsage(allocator, "Must specify name of sampler.\n", null);
        return 1;
    };
    if (res <= 0 or res > std.math.maxInt(i32) - 1) {
        printUsage(allocator, "resolution must be positive", null);
        return 1;
    }
    if (npts <= 0) {
        printUsage(allocator, "npoints must be positive", null);
        return 1;
    }
    if (nsets_set and nsets < 0) {
        printUsage(allocator, "nsets must be non-negative", null);
        return 1;
    }

    const sid = lookupSampler(sampler_name);
    if (sid == .invalid) {
        printUsage(allocator, sampler_name, ": sampler unknown");
        return 1;
    }

    const is_io_sm = (@intFromEnum(sid) >= @intFromEnum(SamplerId.stdin_binary));
    if (nsets_set and !is_io_sm and nsets <= 0) {
        printUsage(allocator, "nsets must be positive", null);
        return 1;
    }

    // Odd resolution (central DC spike at res/2)
    if ((res & 1) == 0)
        res += 1;

    const nsets_use: i32 = if (nsets_set) nsets else (if (is_io_sm) 0 else 4);

    const res_u: usize = @intCast(res);
    const npix = std.math.mul(usize, res_u, res_u) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    _ = std.math.mul(usize, npix, @sizeOf(f32)) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };

    const pspec = allocator.alloc(f32, npix) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    defer allocator.free(pspec);
    @memset(pspec, 0.0);

    const pts = allocator.alloc(Vec2, @intCast(npts)) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    defer allocator.free(pts);
    @memset(pts, .{});

    var io_state = IoState{};
    defer io_state.deinit(allocator);

    var actual_nsets: i32 = 0;
    var total_pts: i64 = 0;
    while (true) {
        const mixed = vecmath.mixBits(@bitCast(@as(i64, actual_nsets)));
        const seed: i32 = @bitCast(@as(u32, @truncate(mixed)));
        var gen_n: usize = 0;
        switch (generateSamples(allocator, io, &io_state, sid, npts, actual_nsets, seed, pts, &gen_n)) {
            .ok => {},
            .eof => break,
            .fatal => return 1,
        }
        actual_nsets += 1;
        total_pts += @intCast(gen_n);

        const dctx = DftCtx{
            .pspec = pspec,
            .pts = pts,
            .res = res,
            .n_pts = gen_n,
        };
        thread.parallelFor(res_u, 1, &dctx, dftWorker);

        if (nsets_use != 0 and actual_nsets == nsets_use)
            break;
    }

    if (total_pts > 0) {
        const nctx = NormCtx{
            .pspec = pspec,
            .denom = @floatFromInt(total_pts),
            .res = res,
        };
        thread.parallelFor(res_u, 16, &nctx, normWorker);
    }

    // Determine output image path & base name (supports --outbase and --outfile *.exr/*.pfm)
    var write_pfm = false;
    var base_owned: ?[]u8 = null;
    defer if (base_owned) |b| allocator.free(b);

    const base_str: []const u8 = if (outfile) |of| blk: {
        if (fs.endsWithIgnoreCase(of, ".pfm")) {
            write_pfm = true;
            break :blk of[0 .. of.len - 4];
        } else if (fs.endsWithIgnoreCase(of, ".exr")) {
            break :blk of[0 .. of.len - 4];
        } else {
            break :blk of;
        }
    } else if (outbase) |ob_in|
        ob_in
    else blk: {
        const s = std.fmt.allocPrint(allocator, "{s}-{d}pts-{d}sets", .{ sampler_name, npts, actual_nsets }) catch {
            fs.writeStderr("pspec: out of memory\n");
            return 1;
        };
        base_owned = s;
        break :blk s;
    };

    const img_path = std.fmt.allocPrint(allocator, "{s}{s}", .{ base_str, if (write_pfm) ".pfm" else ".exr" }) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    defer allocator.free(img_path);

    const txt_path = std.fmt.allocPrint(allocator, "{s}.txt", .{base_str}) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    defer allocator.free(txt_path);

    const img = codec.Image{
        .width = res,
        .height = res,
        .n_channels = 1,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = pspec,
        .data_x0 = 0,
        .data_y0 = 0,
        .data_x1 = res,
        .data_y1 = res,
        .full_w = res,
        .full_h = res,
    };

    const img_write_res = if (write_pfm)
        codec.img_pfm.writePfm(allocator, img_path, &img)
    else
        codec.img_exr.writeFile(allocator, img_path, &img, false);
    img_write_res catch {
        writeStderrFmt(allocator, "pspec: could not write {s} output\n", .{if (write_pfm) "PFM" else "EXR"});
        return 1;
    };

    // Compute radial average power spectrum
    const half: i32 = @divTrunc(res, 2);
    const hcnt: usize = if (half > 0) @intCast(half) else 1;

    const sum_p = allocator.alloc(Float, hcnt) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    defer allocator.free(sum_p);
    @memset(sum_p, 0.0);

    const cnt_p = allocator.alloc(i32, hcnt) catch {
        fs.writeStderr("pspec: out of memory\n");
        return 1;
    };
    defer allocator.free(cnt_p);
    @memset(cnt_p, 0);

    for (0..res_u) |y| {
        var dy: i32 = @as(i32, @intCast(y)) - half;
        if (dy < 0) dy = -dy;
        const row = y * res_u;
        for (0..res_u) |x| {
            var dx: i32 = @as(i32, @intCast(x)) - half;
            if (dx < 0) dx = -dx;
            if (dx == 0 and dy == 0)
                continue;
            const d2: i64 = @as(i64, dx) * @as(i64, dx) + @as(i64, dy) * @as(i64, dy);
            const bkt: i32 = @intFromFloat(math.sqrt(@as(f64, @floatFromInt(d2))));
            if (bkt >= half)
                continue;
            const bkt_u: usize = @intCast(bkt);
            sum_p[bkt_u] += @floatCast(pspec[row + x]);
            cnt_p[bkt_u] += 1;
        }
    }

    var txt = StrBuf{};
    defer txt.deinit(allocator);
    if (half > 1) {
        const half_u: usize = @intCast(half);
        for (1..half_u) |idx| {
            const avg: Float = sum_p[idx] / @as(Float, @floatFromInt(cnt_p[idx]));
            txt.pushI64(allocator, @intCast(idx));
            txt.pushChar(allocator, ' ');
            txt.pushF64Fixed6(allocator, @floatCast(avg));
            txt.pushChar(allocator, '\n');
        }
    }

    if (txt.oom) {
        fs.writeStderr("pspec: could not write .txt output\n");
        return 1;
    }
    fs.writeFile(txt_path, txt.list.items) catch {
        fs.writeStderr("pspec: could not write .txt output\n");
        return 1;
    };
    return 0;
}
