// zig/src/apps/nanovdb2pbrt_main.zig — Zero-CRT Zig 0.17.1 port of pbrt-v4 nanovdb2pbrt.
// Ported from c/src/apps/nanovdb2pbrt_main.c.
// Extracts a NanoVDB (.nvdb) grid via pbrt.codec.nanovdb and emits pbrt-v4 uniformgrid
// medium parameters ("integer nx/ny/nz", "point3 p0/p1", "float <grid>").

const std = @import("std");
const pbrt = @import("pbrt");

const types = pbrt.types;
const math = pbrt.math;
const mem = pbrt.mem;
const fs = pbrt.fs;
const nanovdb = pbrt.codec.nanovdb;

// ============================================================================
// Fast 64 KiB Buffered Output & Exact Fixed-6 Float Formatting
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

    // Fast fixed-6 formatter matching pbrt-v4 "%f" / c/apps/nanovdb2pbrt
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
// Console Formatting & CLI Option Matching (pbrt-v4 ParseArg compatible)
// ============================================================================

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

inline fn lowerAscii(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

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
        if (vp.len == 0)
            return .empty_value;
        out_val.* = vp;
        return .matched;
    }
    if (ai != body.len)
        return .no_match;
    if (idx.* + 1 >= args.len)
        return .missing_value;
    idx.* += 1;
    const nv: []const u8 = args[idx.*];
    if (nv.len == 0)
        return .empty_value;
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
    "usage: nanovdb2pbrt [<options>] <filename.nvdb>\n" ++
    "\n" ++
    "Options:\n" ++
    "  --grid <name>        Name of grid to extract. Default: \"density\"\n" ++
    "  --downsample <n>     Downsample grid by 2^n in each dimension. Default: 0\n";

fn printUsage(allocator: std.mem.Allocator, msg: ?[]const u8) u8 {
    if (msg) |m| {
        writeStderrFmt(allocator, "nanovdb2pbrt: {s}\n\n", .{m});
    }
    fs.writeStderr(g_usage);
    return if (msg != null) 1 else 0;
}

// ============================================================================
// Entrypoint
// ============================================================================

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const allocator = mem.gpa;
    const io = init.io;

    var fname: ?[]const u8 = null;
    var gname: []const u8 = "density";
    var outfile: ?[]const u8 = null;
    var downsample: i32 = 0;

    var arg_idx: usize = 1;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const arg: []const u8 = args[arg_idx];
        if (arg.len == 0 or arg[0] != '-') {
            if (fname == null) {
                fname = arg;
            } else {
                return printUsage(allocator, "unexpected argument");
            }
            continue;
        }

        const obody: []const u8 = if (arg.len >= 2 and arg[1] == '-') arg[2..] else arg[1..];
        if (std.mem.eql(u8, obody, "help") or std.mem.eql(u8, obody, "h"))
            return printUsage(allocator, null);

        var val: []const u8 = "";

        switch (matchOpt(args, &arg_idx, "grid", &val)) {
            .empty_value => return printUsage(allocator, "invalid value for option"),
            .missing_value => return printUsage(allocator, "missing value for option"),
            .matched => {
                gname = val;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "downsample", &val)) {
            .empty_value => return printUsage(allocator, "invalid value for option"),
            .missing_value => return printUsage(allocator, "missing value for option"),
            .matched => {
                downsample = parseI32Strict(val) orelse
                    return printUsage(allocator, "invalid integer parameter");
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outfile", &val)) {
            .empty_value => return printUsage(allocator, "invalid value for option"),
            .missing_value => return printUsage(allocator, "missing value for option"),
            .matched => {
                outfile = val;
                continue;
            },
            .no_match => {},
        }

        return printUsage(allocator, "unknown option");
    }

    const in_path = fname orelse return printUsage(allocator, "must specify a nanovdb filename");
    if (downsample < 0)
        return printUsage(allocator, "--downsample must be non-negative");

    if (!fs.fileExists(in_path)) {
        writeStderrFmt(allocator, "nanovdb: {s}: Unable to open input file\n", .{in_path});
        return 1;
    }

    var grid = nanovdb.load(allocator, in_path, gname) catch {
        writeStderrFmt(allocator, "{s}: didn't find \"{s}\" grid.\n", .{ in_path, gname });
        return 1;
    };
    defer grid.deinit(allocator);

    var wmin: [3]f32 = undefined;
    var wmax: [3]f32 = undefined;
    var imin: [3]i32 = undefined;
    var imax: [3]i32 = undefined;
    grid.worldBounds(&wmin, &wmax);
    grid.indexBounds(&imin, &imax);

    if (imin[0] > imax[0] or imin[1] > imax[1] or imin[2] > imax[2]) {
        writeStderrFmt(allocator, "nanovdb: {s}: Failed to read Tree from file\n", .{in_path});
        return 1;
    }

    var out_file: std.Io.File = std.Io.File.stdout();
    var close_out = false;
    if (outfile) |op| {
        if (!std.mem.eql(u8, op, "-")) {
            out_file = std.Io.Dir.cwd().createFile(io, op, .{}) catch {
                writeStderrFmt(allocator, "nanovdb2pbrt: unable to open output file \"{s}\"\n", .{op});
                return 1;
            };
            close_out = true;
        }
    }
    defer if (close_out) out_file.close(io);

    var ob = OutBuf.init(allocator, io, out_file, 65536) catch {
        fs.writeStderr("nanovdb2pbrt: out of memory\n");
        return 1;
    };
    defer ob.deinit(allocator);

    const x0: i64 = @intCast(imin[0]);
    const x1: i64 = @as(i64, imax[0]) + 1;
    const y0: i64 = @intCast(imin[1]);
    const y1: i64 = @as(i64, imax[1]) + 1;
    const z0: i64 = @intCast(imin[2]);
    const z1: i64 = @as(i64, imax[2]) + 1;

    var step: i64 = 1;
    if (downsample > 0) {
        const ds: u6 = @intCast(@min(downsample, 30));
        step = @as(i64, 1) << ds;
    }

    const nx: i64 = @divTrunc(1 + x1 - x0 + step - 1, step);
    const ny: i64 = @divTrunc(1 + y1 - y0 + step - 1, step);
    const nz: i64 = @divTrunc(1 + z1 - z0 + step - 1, step);

    // Exact pbrt-v4 & c/apps/nanovdb2pbrt header formatting (note double space before nz)
    ob.pushBytes("\"integer nx\" ");
    ob.pushI64(nx);
    ob.pushBytes(" \"integer ny\" ");
    ob.pushI64(ny);
    ob.pushBytes("  \"integer nz\" ");
    ob.pushI64(nz);
    ob.pushBytes("\n\t\"point3 p0\" [ ");
    ob.pushF64Fixed6(@floatCast(wmin[0]));
    ob.pushChar(' ');
    ob.pushF64Fixed6(@floatCast(wmin[1]));
    ob.pushChar(' ');
    ob.pushF64Fixed6(@floatCast(wmin[2]));
    ob.pushBytes(" ] \"point3 p1\" [ ");
    ob.pushF64Fixed6(@floatCast(wmax[0]));
    ob.pushChar(' ');
    ob.pushF64Fixed6(@floatCast(wmax[1]));
    ob.pushChar(' ');
    ob.pushF64Fixed6(@floatCast(wmax[2]));
    ob.pushBytes(" ]\n\t\"float ");
    ob.pushBytes(gname);
    ob.pushBytes("\" [\n");

    var acc = grid.initAccessor();
    var cnt: i64 = 0;

    if (step == 1) {
        var z = z0;
        while (z <= z1 and !ob.err) : (z += 1) {
            var y = y0;
            while (y <= y1 and !ob.err) : (y += 1) {
                var x = x0;
                while (x <= x1) : (x += 1) {
                    const d = acc.getVoxel(@intCast(x), @intCast(y), @intCast(z));
                    if (d == 0.0) {
                        ob.pushBytes("0 ");
                    } else {
                        ob.pushF64Fixed6(@floatCast(d));
                        ob.pushChar(' ');
                    }
                    if (@rem(cnt, 20) == 19)
                        ob.pushChar('\n');
                    cnt += 1;
                }
            }
        }
    } else {
        var z = z0;
        while (z <= z1 and !ob.err) : (z += step) {
            const ze = @min(z + step - 1, z1);
            var y = y0;
            while (y <= y1 and !ob.err) : (y += step) {
                const ye = @min(y + step - 1, y1);
                var x = x0;
                while (x <= x1) : (x += step) {
                    const xe = @min(x + step - 1, x1);
                    var sum: f64 = 0.0;
                    var n_box: i64 = 0;
                    var zz = z;
                    while (zz <= ze) : (zz += 1) {
                        var yy = y;
                        while (yy <= ye) : (yy += 1) {
                            var xx = x;
                            while (xx <= xe) : (xx += 1) {
                                sum += @floatCast(acc.getVoxel(@intCast(xx), @intCast(yy), @intCast(zz)));
                                n_box += 1;
                            }
                        }
                    }
                    const d: f32 = if (n_box > 0) @floatCast(sum / @as(f64, @floatFromInt(n_box))) else 0.0;
                    if (d == 0.0) {
                        ob.pushBytes("0 ");
                    } else {
                        ob.pushF64Fixed6(@floatCast(d));
                        ob.pushChar(' ');
                    }
                    if (@rem(cnt, 20) == 19)
                        ob.pushChar('\n');
                    cnt += 1;
                }
            }
        }
    }

    ob.pushBytes("]\n");
    const ok = ob.flush();
    if (!ok) {
        fs.writeStderr("nanovdb2pbrt: write output failed\n");
        return 1;
    }
    return 0;
}
