// zig/src/apps/plytool_main.zig — Zero-CRT Zig 0.17.1 port of pbrt-v4 plytool.
// Ported from c/src/apps/plytool_main.c.
// Subcommands: help, cat, info, displace, split (including #556 mixed tri+quad & face_indices),
// plus triangulate, normals, and convert.

const std = @import("std");
const pbrt = @import("pbrt");

const types = pbrt.types;
const math = pbrt.math;
const mem = pbrt.mem;
const thread = pbrt.thread;
const fs = pbrt.fs;
const vecmath = pbrt.vecmath;
const codec = pbrt.codec;
const ply = pbrt.codec.ply;

const Float = types.Float;

// ============================================================================
// Buffered Output Helper (64 KiB staging buffer)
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

    fn pushI64(self: *OutBuf, v: i64) void {
        var tmp: [32]u8 = undefined;
        var n: usize = 0;
        var uv: u64 = undefined;
        if (v < 0) {
            self.pushChar('-');
            uv = @abs(v);
        } else {
            uv = @intCast(v);
        }
        if (uv == 0) {
            tmp[n] = '0';
            n += 1;
        } else {
            while (uv > 0) {
                tmp[n] = @as(u8, @intCast(uv % 10)) + '0';
                n += 1;
                uv /= 10;
            }
        }
        while (n > 0) {
            n -= 1;
            self.pushChar(tmp[n]);
        }
    }

    // Exact shortest round-trip float formatter (matches pbrt-v4 FloatToString)
    fn pushF32Compact(self: *OutBuf, v: f32) void {
        const bits = types.f32ToU32(v);
        const neg = (bits >> 31) != 0;
        const abs_b = bits & 0x7FFF_FFFF;
        const exp_b = abs_b >> 23;

        if (exp_b == 255) {
            if ((abs_b & 0x7F_FFFF) != 0) {
                self.pushBytes("NaN");
            } else {
                self.pushBytes(if (neg) "-Inf" else "Inf");
            }
            return;
        }
        if (abs_b == 0) {
            self.pushBytes(if (neg) "-0" else "0");
            return;
        }

        const abs_f = types.u32ToF32(abs_b);
        const d: f64 = @floatCast(abs_f);
        var e10: i32 = 0;
        const steps = [6]i32{ 32, 16, 8, 4, 2, 1 };
        if (d >= 10.0) {
            for (steps) |st| {
                const cand = e10 + st;
                if (d >= mulPow10D(1.0, cand))
                    e10 = cand;
            }
        } else if (d < 1.0) {
            for (steps) |st| {
                const cand = e10 - st;
                if (d < mulPow10D(1.0, cand + 1))
                    e10 = cand;
            }
        }
        while (d >= mulPow10D(1.0, e10 + 1))
            e10 += 1;
        while (d < mulPow10D(1.0, e10))
            e10 -= 1;

        var best_m: i64 = 0;
        var best_ep: i32 = e10;
        var found = false;
        var m0_last: i64 = 0;

        var k: usize = 1;
        while (k <= 9) : (k += 1) {
            const p: i32 = e10 - @as(i32, @intCast(k - 1));
            const scaled = mulPow10D(d, -p);
            const m0: i64 = @intFromFloat(math.floor(scaled + 0.5));
            m0_last = m0;
            const p10k = g_pow10_i[k];
            const p10km1 = g_pow10_i[k - 1];

            var best_err: f64 = std.math.floatMax(f64);
            var best_odd: i64 = 2;
            const dm = [3]i64{ 0, -1, 1 };
            for (dm) |delta| {
                const m_raw = m0 + delta;
                if (m_raw <= 0)
                    continue;
                var m_cur = m_raw;
                var ep_cur = e10;
                var peff = p;
                if (m_raw >= p10k) {
                    m_cur = @divTrunc(m_raw, 10);
                    ep_cur = e10 + 1;
                    peff = p + 1;
                } else if (m_raw < p10km1) {
                    continue;
                }
                const cand_d = mulPow10D(@floatFromInt(m_cur), peff);
                const cand_f: f32 = @floatCast(cand_d);
                if (types.f32ToU32(cand_f) != abs_b)
                    continue;
                const err = math.fabs(cand_d - d);
                const odd = m_cur & 1;
                if (!found or err < best_err or (err == best_err and odd < best_odd)) {
                    found = true;
                    best_err = err;
                    best_odd = odd;
                    best_m = m_cur;
                    best_ep = ep_cur;
                }
            }
            if (found)
                break;
        }

        var tm: i64 = if (found) best_m else m0_last;
        const ep: i32 = if (found) best_ep else e10;
        while (tm >= 10 and @rem(tm, 10) == 0)
            tm = @divTrunc(tm, 10);

        var rev: [16]u8 = undefined;
        var digs: [16]u8 = undefined;
        var nd: usize = 0;
        while (true) {
            rev[nd] = @as(u8, @intCast(@rem(tm, 10))) + '0';
            nd += 1;
            tm = @divTrunc(tm, 10);
            if (tm <= 0) break;
        }
        for (0..nd) |idx| {
            digs[idx] = rev[nd - 1 - idx];
        }

        if (neg)
            self.pushChar('-');

        if (ep >= -6 and ep <= 8) {
            const nd_i: i32 = @intCast(nd);
            if (ep >= nd_i - 1) {
                self.pushBytes(digs[0..nd]);
                const zeros: usize = @intCast(ep - (nd_i - 1));
                for (0..zeros) |_| self.pushChar('0');
            } else if (ep >= 0) {
                const n_pre: usize = @intCast(ep + 1);
                self.pushBytes(digs[0..n_pre]);
                self.pushChar('.');
                self.pushBytes(digs[n_pre..nd]);
            } else {
                self.pushBytes("0.");
                const zeros: usize = @intCast(-ep - 1);
                for (0..zeros) |_| self.pushChar('0');
                self.pushBytes(digs[0..nd]);
            }
        } else {
            self.pushChar(digs[0]);
            if (nd > 1) {
                self.pushChar('.');
                self.pushBytes(digs[1..nd]);
            }
            self.pushChar('e');
            self.pushI64(@intCast(ep));
        }
    }

    fn pushFloatCompact(self: *OutBuf, v: Float) void {
        if (Float == f64) {
            if (std.math.isNan(v)) {
                self.pushBytes("NaN");
                return;
            }
            if (std.math.isInf(v)) {
                self.pushBytes(if (v < 0.0) "-Inf" else "Inf");
                return;
            }
            var tmp: [64]u8 = undefined;
            const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch return;
            self.pushBytes(s);
        } else {
            self.pushF32Compact(v);
        }
    }
};

const g_pow10_d: [23]f64 = .{
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
};

const g_pow10_i: [10]i64 = .{
    1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000,
};

fn mulPow10D(x_in: f64, p_in: i32) f64 {
    var x = x_in;
    var p = p_in;
    if (p == 0)
        return x;
    if (p > 0) {
        while (p > 22) {
            x *= 1e22;
            p -= 22;
        }
        return x * g_pow10_d[@intCast(p)];
    }
    var np = -p;
    while (np > 22) {
        x /= 1e22;
        np -= 22;
    }
    return x / g_pow10_d[@intCast(np)];
}

// ============================================================================
// Console & CLI Option Matching (exact pbrt-v4 ParseArg semantics)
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

fn matchFlag(arg: []const u8, name: []const u8) bool {
    if (arg.len == 0 or arg[0] != '-')
        return false;
    const body: []const u8 = if (arg.len >= 2 and arg[1] == '-') arg[2..] else arg[1..];
    var ai: usize = 0;
    var ni: usize = 0;
    while (true) {
        while (ai < body.len and (body[ai] == '-' or body[ai] == '_')) ai += 1;
        while (ni < name.len and (name[ni] == '-' or name[ni] == '_')) ni += 1;
        if (ni == name.len)
            return ai == body.len;
        if (ai == body.len)
            return false;
        if (lowerAscii(body[ai]) != lowerAscii(name[ni]))
            return false;
        ai += 1;
        ni += 1;
    }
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

fn parseFloatStrict(s: []const u8) ?Float {
    const trimmed = trimLeadingSpace(s);
    if (trimmed.len == 0) return null;
    if (std.mem.indexOfScalar(u8, trimmed, '_') != null) return null;
    const d = std.fmt.parseFloat(f64, trimmed) catch return null;
    if (!math.isfinite(d))
        return null;
    const f: Float = @floatCast(d);
    if (!math.cfIsfinite(f))
        return null;
    return f;
}

// ============================================================================
// Help & Usage
// ============================================================================

const g_help_main =
    "plytool provides a number of operations on PLY meshes.\n" ++
    "\n" ++
    "usage: plytool <command> [options]\n" ++
    "\n" ++
    "where <command> is:\n" ++
    "\n" ++
    "cat: Print a text representation of the mesh.\n" ++
    "\n" ++
    "displace: Apply displacement mapping to a mesh.\n" ++
    "\n" ++
    "info: Print general information about the mesh.\n" ++
    "\n" ++
    "split: Split the mesh into multiple PLY files.\n" ++
    "\n" ++
    "\"plytool help <command>\" provides detailed information about <command>.\n";

const g_help_cat = "usage: plytool cat <filename>\n";
const g_help_info = "usage: plytool info <filename...>\n";

const g_help_displace =
    "usage: plytool displace [options] <filename>\n" ++
    "\n" ++
    "options:\n" ++
    "  --scale <s>       Scale to apply to displacement value in image.\n" ++
    "                    (Default: 1)\n" ++
    "  --uvscale <s>     Scale to apply to uv texture coordinates in image.\n" ++
    "                    (Default: 1)\n" ++
    "  --edge-length <s> Maximum length of an edge in the undisplaced mesh.\n" ++
    "                    (Default: 1)\n" ++
    "  --max-levels <n>  Optional maximum subdivision depth cap.\n" ++
    "  --image <name>    Filename for image used to define displacements.\n" ++
    "  --outfile <name>  Filename name for emitted PLY file.\n";

const g_help_split =
    "usage: plytool split [options] <filename>\n" ++
    "\n" ++
    "options:\n" ++
    "  --maxfaces <n>    Maximum number of faces in an output PLY file.\n" ++
    "                    (Default: 1000000)\n" ++
    "  --by-face-index   Split mesh by distinct face_indices values.\n" ++
    "  --outbase <name>  Base name for emitted PLY files.  Consecutive numbers\n" ++
    "                    and a \".ply\" suffix will be appended to <name>.\n" ++
    "                    (Default: based on <source.ply>.)\n";

const g_help_triangulate =
    "usage: plytool triangulate [--outfile <out.ply>] <filename>\n";
const g_help_normals =
    "usage: plytool normals [--outfile <out.ply>] <filename>\n";
const g_help_convert =
    "usage: plytool convert [--triangulate] [--normals] --outfile <out.ply> <filename>\n";

fn usageErr(a: ?[]const u8, b: ?[]const u8) u8 {
    fs.writeStderr("plytool: ");
    if (a) |sa| fs.writeStderr(sa);
    if (b) |sb| fs.writeStderr(sb);
    fs.writeStderr("\n\n");
    fs.writeStdout(g_help_main) catch {};
    return 1;
}

// ============================================================================
// Subcommand: help
// ============================================================================

fn cmdHelp(args: []const [:0]const u8) u8 {
    if (args.len <= 2) {
        fs.writeStdout(g_help_main) catch {};
        return 0;
    }
    for (args[2..]) |cmd_z| {
        const cmd: []const u8 = cmd_z;
        if (std.mem.eql(u8, cmd, "cat")) {
            fs.writeStdout(g_help_cat) catch {};
        } else if (std.mem.eql(u8, cmd, "info")) {
            fs.writeStdout(g_help_info) catch {};
        } else if (std.mem.eql(u8, cmd, "displace")) {
            fs.writeStdout(g_help_displace) catch {};
        } else if (std.mem.eql(u8, cmd, "split")) {
            fs.writeStdout(g_help_split) catch {};
        } else if (std.mem.eql(u8, cmd, "triangulate")) {
            fs.writeStdout(g_help_triangulate) catch {};
        } else if (std.mem.eql(u8, cmd, "normals")) {
            fs.writeStdout(g_help_normals) catch {};
        } else if (std.mem.eql(u8, cmd, "convert")) {
            fs.writeStdout(g_help_convert) catch {};
        } else {
            return usageErr(cmd, ": command unknown");
        }
    }
    return 0;
}

// ============================================================================
// Subcommand: cat
// ============================================================================

fn cmdCat(allocator: std.mem.Allocator, io: std.Io, args: []const [:0]const u8) u8 {
    if (args.len <= 2)
        return usageErr("must specify PLY filename.", null);
    if (args.len > 3)
        return usageErr(args[3], ": unexpected argument");

    const fname: []const u8 = args[2];
    var mesh = ply.readFile(allocator, fname) catch {
        writeStderrFmt(allocator, "{s}: unable to read PLY file\n", .{fname});
        return 1;
    };
    defer mesh.deinit(allocator);

    var ob = OutBuf.init(allocator, io, std.Io.File.stdout(), 65536) catch {
        fs.writeStderr("plytool: out of memory\n");
        return 1;
    };
    defer ob.deinit(allocator);

    const n_tris: usize = @intCast(mesh.n_tris);
    const n_quads: usize = @intCast(mesh.n_quads);
    const n_verts: usize = @intCast(mesh.n_verts);

    for (0..n_tris) |idx| {
        ob.pushBytes("Triangle: ");
        ob.pushI64(mesh.tri_indices[3 * idx + 0]);
        ob.pushChar(' ');
        ob.pushI64(mesh.tri_indices[3 * idx + 1]);
        ob.pushChar(' ');
        ob.pushI64(mesh.tri_indices[3 * idx + 2]);
        ob.pushChar('\n');
    }
    for (0..n_quads) |idx| {
        ob.pushBytes("Quad: ");
        ob.pushI64(mesh.quad_indices[4 * idx + 0]);
        ob.pushChar(' ');
        ob.pushI64(mesh.quad_indices[4 * idx + 1]);
        ob.pushChar(' ');
        ob.pushI64(mesh.quad_indices[4 * idx + 2]);
        ob.pushChar(' ');
        ob.pushI64(mesh.quad_indices[4 * idx + 3]);
        ob.pushChar('\n');
    }
    for (0..n_verts) |idx| {
        ob.pushBytes("Vertex position ");
        ob.pushI64(@intCast(idx));
        ob.pushBytes(": [ ");
        ob.pushFloatCompact(mesh.p[3 * idx + 0]);
        ob.pushBytes(", ");
        ob.pushFloatCompact(mesh.p[3 * idx + 1]);
        ob.pushBytes(", ");
        ob.pushFloatCompact(mesh.p[3 * idx + 2]);
        ob.pushBytes(" ]\n");
    }
    if (mesh.n) |narr| {
        for (0..n_verts) |idx| {
            ob.pushBytes("Vertex normal ");
            ob.pushI64(@intCast(idx));
            ob.pushBytes(": [ ");
            ob.pushFloatCompact(narr[3 * idx + 0]);
            ob.pushBytes(", ");
            ob.pushFloatCompact(narr[3 * idx + 1]);
            ob.pushBytes(", ");
            ob.pushFloatCompact(narr[3 * idx + 2]);
            ob.pushBytes(" ]\n");
        }
    }
    if (mesh.uv) |uvarr| {
        for (0..n_verts) |idx| {
            ob.pushBytes("Vertex uv ");
            ob.pushI64(@intCast(idx));
            ob.pushBytes(": [ ");
            ob.pushFloatCompact(uvarr[2 * idx + 0]);
            ob.pushBytes(", ");
            ob.pushFloatCompact(uvarr[2 * idx + 1]);
            ob.pushBytes(" ]\n");
        }
    }

    const ok = ob.flush();
    return if (ok) 0 else 1;
}

// ============================================================================
// Subcommand: info
// ============================================================================

fn cmdInfo(allocator: std.mem.Allocator, io: std.Io, args: []const [:0]const u8) u8 {
    var ob = OutBuf.init(allocator, io, std.Io.File.stdout(), 65536) catch {
        fs.writeStderr("plytool: out of memory\n");
        return 1;
    };
    defer ob.deinit(allocator);

    for (args[2..]) |fname_z| {
        const fname: []const u8 = fname_z;
        var mesh = ply.readFile(allocator, fname) catch {
            _ = ob.flush();
            writeStderrFmt(allocator, "{s}: unable to read PLY file\n", .{fname});
            return 1;
        };
        defer mesh.deinit(allocator);

        const n_n: i32 = if (mesh.n != null) mesh.n_verts else 0;
        const n_uv: i32 = if (mesh.uv != null) mesh.n_verts else 0;
        const n_fi: i32 = (if (mesh.tri_face_indices != null) mesh.n_tris else 0) +
            (if (mesh.quad_face_indices != null) mesh.n_quads else 0);

        ob.pushBytes(fname);
        ob.pushBytes(":\n");
        ob.pushBytes("\tTriangles: ");
        ob.pushI64(mesh.n_tris);
        ob.pushChar('\n');
        ob.pushBytes("\tQuads: ");
        ob.pushI64(mesh.n_quads);
        ob.pushChar('\n');
        ob.pushBytes("\tVertex positions: ");
        ob.pushI64(mesh.n_verts);
        ob.pushChar('\n');
        ob.pushBytes("\tVertex normals: ");
        ob.pushI64(n_n);
        ob.pushChar('\n');
        ob.pushBytes("\tVertex uvs: ");
        ob.pushI64(n_uv);
        ob.pushChar('\n');
        ob.pushBytes("\tFace indices: ");
        ob.pushI64(n_fi);
        ob.pushChar('\n');

        const n_verts: usize = @intCast(mesh.n_verts);
        const u_sz: usize = if (n_verts > 0) n_verts else 1;
        const used = allocator.alloc(u8, u_sz) catch {
            fs.writeStderr("plytool: out of memory\n");
            return 1;
        };
        defer allocator.free(used);
        @memset(used, 0);

        const n_tris: usize = @intCast(mesh.n_tris);
        const n_quads: usize = @intCast(mesh.n_quads);
        for (0..n_tris * 3) |idx| {
            used[@intCast(mesh.tri_indices[idx])] = 1;
        }
        for (0..n_quads * 4) |idx| {
            used[@intCast(mesh.quad_indices[idx])] = 1;
        }
        for (0..n_verts) |idx| {
            if (used[idx] == 0) {
                ob.pushBytes("Notice: vertex ");
                ob.pushI64(@intCast(idx));
                ob.pushBytes(" is not used.\n");
            }
        }

        var bmin = [3]Float{ std.math.inf(Float), std.math.inf(Float), std.math.inf(Float) };
        var bmax = [3]Float{ -std.math.inf(Float), -std.math.inf(Float), -std.math.inf(Float) };
        for (0..n_verts) |idx| {
            const px = mesh.p[3 * idx + 0];
            const py = mesh.p[3 * idx + 1];
            const pz = mesh.p[3 * idx + 2];
            if (px < bmin[0]) bmin[0] = px;
            if (py < bmin[1]) bmin[1] = py;
            if (pz < bmin[2]) bmin[2] = pz;
            if (px > bmax[0]) bmax[0] = px;
            if (py > bmax[1]) bmax[1] = py;
            if (pz > bmax[2]) bmax[2] = pz;
        }

        ob.pushBytes("\tBounding box: [ [ ");
        ob.pushFloatCompact(bmin[0]);
        ob.pushBytes(", ");
        ob.pushFloatCompact(bmin[1]);
        ob.pushBytes(", ");
        ob.pushFloatCompact(bmin[2]);
        ob.pushBytes(" ] - [ ");
        ob.pushFloatCompact(bmax[0]);
        ob.pushBytes(", ");
        ob.pushFloatCompact(bmax[1]);
        ob.pushBytes(", ");
        ob.pushFloatCompact(bmax[2]);
        ob.pushBytes(" ] ]\n");

        _ = ob.flush();
    }

    return if (!ob.err) 0 else 1;
}

// ============================================================================
// Subcommand: displace
// ============================================================================

const DispImgCtx = struct {
    img: *const codec.Image,
    scale: Float,
    uv_scale: Float,
};

const DispParCtx = struct {
    p: []Float,
    n: []const Float,
    uv: []const Float,
    img: *const codec.Image,
    scale: Float,
    uv_scale: Float,
};

fn dispEvalWorker(c: *const DispParCtx, start: usize, end: usize) void {
    const img = c.img;
    const w: i32 = img.width;
    const h: i32 = img.height;
    const nch: usize = @intCast(img.n_channels);
    const inv_nch: Float = 1.0 / @as(Float, @floatFromInt(img.n_channels));
    const pix = img.pixels_f32.?;
    const scale = c.scale;
    const uv_scale = c.uv_scale;
    const w_u: usize = @intCast(w);

    for (start..end) |idx| {
        const su: Float = uv_scale * c.uv[2 * idx + 0];
        const sv: Float = 1.0 - uv_scale * c.uv[2 * idx + 1];

        const x: Float = su * @as(Float, @floatFromInt(w)) - 0.5;
        const y: Float = sv * @as(Float, @floatFromInt(h)) - 0.5;
        const fx = math.cfFloor(x);
        const fy = math.cfFloor(y);
        if (!math.cfIsfinite(fx) or !math.cfIsfinite(fy))
            continue;
        const dx = x - fx;
        const dy = y - fy;
        const x0_i: i32 = if (math.cfFabs(fx) < 1e9)
            @intFromFloat(fx)
        else
            @intFromFloat(@rem(@as(f64, @floatCast(fx)), @as(f64, @floatFromInt(w))));
        const y0_i: i32 = if (math.cfFabs(fy) < 1e9)
            @intFromFloat(fy)
        else
            @intFromFloat(@rem(@as(f64, @floatCast(fy)), @as(f64, @floatFromInt(h))));

        const rx0: usize = @intCast(vecmath.modI32(x0_i, w));
        const rx1: usize = @intCast(vecmath.modI32(x0_i + 1, w));
        const ry0: usize = @intCast(vecmath.modI32(y0_i, h));
        const ry1: usize = @intCast(vecmath.modI32(y0_i + 1, h));

        const w00 = (1.0 - dx) * (1.0 - dy);
        const w10 = dx * (1.0 - dy);
        const w01 = (1.0 - dx) * dy;
        const w11 = dx * dy;

        const off00 = (ry0 * w_u + rx0) * nch;
        const off10 = (ry0 * w_u + rx1) * nch;
        const off01 = (ry1 * w_u + rx0) * nch;
        const off11 = (ry1 * w_u + rx1) * nch;

        var acc: Float = 0.0;
        for (0..nch) |ch| {
            acc += w00 * @as(Float, @floatCast(pix[off00 + ch])) +
                w10 * @as(Float, @floatCast(pix[off10 + ch])) +
                w01 * @as(Float, @floatCast(pix[off01 + ch])) +
                w11 * @as(Float, @floatCast(pix[off11 + ch]));
        }
        const ds: Float = acc * inv_nch * scale;
        c.p[3 * idx + 0] += ds * c.n[3 * idx + 0];
        c.p[3 * idx + 1] += ds * c.n[3 * idx + 1];
        c.p[3 * idx + 2] += ds * c.n[3 * idx + 2];
    }
}

fn dispEvalCb(p: []Float, n_opt: ?[]const Float, uv_opt: ?[]const Float, n_verts: i32, raw_ctx: ?*anyopaque) void {
    if (n_verts <= 0) return;
    const n = n_opt orelse return;
    const uv = uv_opt orelse return;
    const dc: *const DispImgCtx = @ptrCast(@alignCast(raw_ctx orelse return));
    const pctx = DispParCtx{
        .p = p,
        .n = n,
        .uv = uv,
        .img = dc.img,
        .scale = dc.scale,
        .uv_scale = dc.uv_scale,
    };
    const nv: usize = @intCast(n_verts);
    if (nv >= 256 and thread.getNumThreads() > 1) {
        thread.parallelFor(nv, 64, &pctx, dispEvalWorker);
    } else {
        dispEvalWorker(&pctx, 0, nv);
    }
}

fn edgeDist3(p: []const Float, a: i32, b: i32) Float {
    const ia: usize = @intCast(a);
    const ib: usize = @intCast(b);
    const dx = p[3 * ia + 0] - p[3 * ib + 0];
    const dy = p[3 * ia + 1] - p[3 * ib + 1];
    const dz = p[3 * ia + 2] - p[3 * ib + 2];
    return math.cfSqrt(dx * dx + dy * dy + dz * dz);
}

fn cmdDisplace(allocator: std.mem.Allocator, args: []const [:0]const u8) u8 {
    var fname: ?[]const u8 = null;
    var img_fn: ?[]const u8 = null;
    var out_fn: ?[]const u8 = null;
    var scale: Float = 1.0;
    var uv_scale: Float = 1.0;
    var edge_len: Float = 1.0;
    var max_levels: i32 = -1;

    var arg_idx: usize = 2;
    while (arg_idx < args.len) : (arg_idx += 1) {
        var val: []const u8 = "";

        switch (matchOpt(args, &arg_idx, "scale", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                scale = parseFloatStrict(val) orelse return usageErr("invalid numeric parameter", null);
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "uvscale", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                uv_scale = parseFloatStrict(val) orelse return usageErr("invalid numeric parameter", null);
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "edge-length", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                edge_len = parseFloatStrict(val) orelse return usageErr("invalid numeric parameter", null);
                if (!(edge_len > 0.0 and math.cfIsfinite(edge_len)))
                    return usageErr("--edge-length must be positive", null);
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "max-levels", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                const ml = parseI32Strict(val) orelse return usageErr("invalid numeric parameter", null);
                if (ml < 0) return usageErr("invalid numeric parameter", null);
                max_levels = ml;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "image", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                img_fn = val;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outfile", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                out_fn = val;
                continue;
            },
            .no_match => {},
        }

        const cur: []const u8 = args[arg_idx];
        if (cur.len > 0 and cur[0] == '-')
            return usageErr(cur, ": unknown option");
        if (fname == null) {
            fname = cur;
        } else {
            return usageErr(cur, ": unexpected argument");
        }
    }

    const in_path = fname orelse return usageErr("must specify source PLY filename.", null);
    const out_path = out_fn orelse return usageErr("must specify output PLY filename.", null);
    const img_path = img_fn orelse return usageErr("must specify image displacement map.", null);

    var mesh = ply.readFile(allocator, in_path) catch {
        writeStderrFmt(allocator, "{s}: unable to read PLY file\n", .{in_path});
        return 1;
    };
    defer mesh.deinit(allocator);

    var img = codec.readImage(allocator, img_path, .auto, 0.0) catch {
        writeStderrFmt(allocator, "{s}: unable to read image file\n", .{img_path});
        return 1;
    };
    defer img.deinit(allocator);

    if (img.pixels_f32 == null or img.width <= 0 or img.height <= 0 or img.n_channels <= 0) {
        writeStderrFmt(allocator, "{s}: unable to read image file\n", .{img_path});
        return 1;
    }

    var eff_edge_len: Float = edge_len;
    if (max_levels == 0) {
        eff_edge_len = std.math.inf(Float);
    } else if (max_levels > 0 and max_levels < 32) {
        var max_e: Float = 0.0;
        const n_tris: usize = @intCast(mesh.n_tris);
        for (0..n_tris) |t| {
            const v0 = mesh.tri_indices[3 * t + 0];
            const v1 = mesh.tri_indices[3 * t + 1];
            const v2 = mesh.tri_indices[3 * t + 2];
            const d01 = edgeDist3(mesh.p, v0, v1);
            const d12 = edgeDist3(mesh.p, v1, v2);
            const d20 = edgeDist3(mesh.p, v2, v0);
            if (d01 > max_e) max_e = d01;
            if (d12 > max_e) max_e = d12;
            if (d20 > max_e) max_e = d20;
        }
        const n_quads: usize = @intCast(mesh.n_quads);
        for (0..n_quads) |q| {
            const q0 = mesh.quad_indices[4 * q + 0];
            const q1 = mesh.quad_indices[4 * q + 1];
            const q2 = mesh.quad_indices[4 * q + 2];
            const q3 = mesh.quad_indices[4 * q + 3];
            const e01 = edgeDist3(mesh.p, q0, q1);
            const e13 = edgeDist3(mesh.p, q1, q3);
            const e32 = edgeDist3(mesh.p, q3, q2);
            const e20 = edgeDist3(mesh.p, q2, q0);
            const e03 = edgeDist3(mesh.p, q0, q3);
            if (e01 > max_e) max_e = e01;
            if (e13 > max_e) max_e = e13;
            if (e32 > max_e) max_e = e32;
            if (e20 > max_e) max_e = e20;
            if (e03 > max_e) max_e = e03;
        }
        const floor_len = max_e * math.cfPow(0.5, 0.5 * @as(Float, @floatFromInt(max_levels)));
        if (floor_len > eff_edge_len)
            eff_edge_len = floor_len;
    }

    var dctx = DispImgCtx{ .img = &img, .scale = scale, .uv_scale = uv_scale };
    var out_mesh = ply.displace(allocator, &mesh, null, eff_edge_len, dispEvalCb, @ptrCast(&dctx)) catch {
        return 1;
    };
    defer out_mesh.deinit(allocator);

    ply.writeFile(allocator, out_path, &out_mesh) catch {
        writeStderrFmt(allocator, "{s}: unable to write PLY file\n", .{out_path});
        return 1;
    };
    return 0;
}

// ============================================================================
// Subcommand: split (supports triangle, quad, mixed tri+quad & #556 face_indices)
// ============================================================================

fn stripExtension(path: []const u8) []const u8 {
    var cut = path.len;
    var idx = path.len;
    while (idx > 0) {
        idx -= 1;
        if (path[idx] == '.') {
            cut = idx;
            break;
        }
        if (path[idx] == '/' or path[idx] == '\\')
            break;
    }
    return path[0..cut];
}

fn writeSubmesh(
    allocator: std.mem.Allocator,
    src: *const codec.TriQuadMesh,
    remap: []i32,
    tri_ids: []const i32,
    quad_ids: []const i32,
    out_path: []const u8,
) bool {
    const nv_src: usize = @intCast(src.n_verts);
    if (nv_src > 0)
        @memset(remap[0..nv_src], -1);

    const n_sub_tris = tri_ids.len;
    const n_sub_quads = quad_ids.len;
    const max_refs = n_sub_tris * 3 + n_sub_quads * 4;
    const max_sv = @max(@as(usize, 1), @min(nv_src, max_refs));

    var sub = codec.TriQuadMesh{};
    defer sub.deinit(allocator);

    sub.p = allocator.alloc(Float, max_sv * 3) catch {
        fs.writeStderr("plytool: out of memory\n");
        return false;
    };
    if (src.n != null) {
        sub.n = allocator.alloc(Float, max_sv * 3) catch {
            fs.writeStderr("plytool: out of memory\n");
            return false;
        };
    }
    if (src.uv != null) {
        sub.uv = allocator.alloc(Float, max_sv * 2) catch {
            fs.writeStderr("plytool: out of memory\n");
            return false;
        };
    }
    if (n_sub_tris > 0) {
        sub.tri_indices = allocator.alloc(i32, n_sub_tris * 3) catch {
            fs.writeStderr("plytool: out of memory\n");
            return false;
        };
        if (src.tri_face_indices != null) {
            sub.tri_face_indices = allocator.alloc(i32, n_sub_tris) catch {
                fs.writeStderr("plytool: out of memory\n");
                return false;
            };
        }
    }
    if (n_sub_quads > 0) {
        sub.quad_indices = allocator.alloc(i32, n_sub_quads * 4) catch {
            fs.writeStderr("plytool: out of memory\n");
            return false;
        };
        if (src.quad_face_indices != null) {
            sub.quad_face_indices = allocator.alloc(i32, n_sub_quads) catch {
                fs.writeStderr("plytool: out of memory\n");
                return false;
            };
        }
    }

    var sub_nv: i32 = 0;
    for (0..n_sub_tris) |ti| {
        const orig_t: usize = @intCast(tri_ids[ti]);
        for (0..3) |k| {
            const ov: usize = @intCast(src.tri_indices[3 * orig_t + k]);
            var mv = remap[ov];
            if (mv < 0) {
                mv = sub_nv;
                sub_nv += 1;
                remap[ov] = mv;
                const mvu: usize = @intCast(mv);
                @memcpy(sub.p[mvu * 3 .. mvu * 3 + 3], src.p[ov * 3 .. ov * 3 + 3]);
                if (sub.n) |sn| @memcpy(sn[mvu * 3 .. mvu * 3 + 3], src.n.?[ov * 3 .. ov * 3 + 3]);
                if (sub.uv) |suv| @memcpy(suv[mvu * 2 .. mvu * 2 + 2], src.uv.?[ov * 2 .. ov * 2 + 2]);
            }
            sub.tri_indices[3 * ti + k] = mv;
        }
        if (sub.tri_face_indices) |stfi| {
            stfi[ti] = src.tri_face_indices.?[orig_t];
        }
    }

    for (0..n_sub_quads) |qi| {
        const orig_q: usize = @intCast(quad_ids[qi]);
        for (0..4) |k| {
            const ov: usize = @intCast(src.quad_indices[4 * orig_q + k]);
            var mv = remap[ov];
            if (mv < 0) {
                mv = sub_nv;
                sub_nv += 1;
                remap[ov] = mv;
                const mvu: usize = @intCast(mv);
                @memcpy(sub.p[mvu * 3 .. mvu * 3 + 3], src.p[ov * 3 .. ov * 3 + 3]);
                if (sub.n) |sn| @memcpy(sn[mvu * 3 .. mvu * 3 + 3], src.n.?[ov * 3 .. ov * 3 + 3]);
                if (sub.uv) |suv| @memcpy(suv[mvu * 2 .. mvu * 2 + 2], src.uv.?[ov * 2 .. ov * 2 + 2]);
            }
            sub.quad_indices[4 * qi + k] = mv;
        }
        if (sub.quad_face_indices) |sqfi| {
            sqfi[qi] = src.quad_face_indices.?[orig_q];
        }
    }

    sub.n_verts = sub_nv;
    sub.n_tris = @intCast(n_sub_tris);
    sub.n_quads = @intCast(n_sub_quads);

    ply.writeFile(allocator, out_path, &sub) catch {
        writeStderrFmt(allocator, "{s}: unable to write PLY file\n", .{out_path});
        return false;
    };
    return true;
}

fn cmdSplit(allocator: std.mem.Allocator, args: []const [:0]const u8) u8 {
    var in_ply: ?[]const u8 = null;
    var out_base: ?[]const u8 = null;
    var max_faces: i32 = 1000000;
    var maxfaces_set = false;
    var by_face_index = false;

    var arg_idx: usize = 2;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const cur: []const u8 = args[arg_idx];
        var val: []const u8 = "";

        if (matchFlag(cur, "by-face-index") or matchFlag(cur, "by-face-indices") or matchFlag(cur, "face-indices")) {
            by_face_index = true;
            continue;
        }

        switch (matchOpt(args, &arg_idx, "maxfaces", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                max_faces = parseI32Strict(val) orelse return usageErr("invalid numeric parameter", null);
                maxfaces_set = true;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outbase", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                out_base = val;
                continue;
            },
            .no_match => {},
        }

        switch (matchOpt(args, &arg_idx, "outfile", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                out_base = val;
                continue;
            },
            .no_match => {},
        }

        if (cur.len > 0 and cur[0] == '-')
            return usageErr(cur, ": unknown option");
        if (in_ply == null) {
            in_ply = cur;
        } else {
            return usageErr(cur, ": unexpected argument");
        }
    }

    const in_path = in_ply orelse return usageErr("must specify source PLY filename.", null);
    if (max_faces <= 0)
        return usageErr("--maxfaces must be positive", null);

    const base_str: []const u8 = if (out_base) |ob_in|
        (if (std.mem.endsWith(u8, ob_in, ".ply")) ob_in[0 .. ob_in.len - 4] else ob_in)
    else
        stripExtension(in_path);

    var mesh = ply.readFile(allocator, in_path) catch {
        writeStderrFmt(allocator, "{s}: unable to read PLY file\n", .{in_path});
        return 1;
    };
    defer mesh.deinit(allocator);

    const has_fi = (mesh.tri_face_indices != null or mesh.quad_face_indices != null);
    const n_faces: i32 = mesh.n_tris + mesh.n_quads;

    const remap_len: usize = if (mesh.n_verts > 0) @intCast(mesh.n_verts) else 1;
    const remap = allocator.alloc(i32, remap_len) catch {
        fs.writeStderr("plytool: out of memory\n");
        return 1;
    };
    defer allocator.free(remap);

    const path_buf = allocator.alloc(u8, base_str.len + 32) catch {
        fs.writeStderr("plytool: out of memory\n");
        return 1;
    };
    defer allocator.free(path_buf);

    const n_tris: usize = @intCast(mesh.n_tris);
    const n_quads: usize = @intCast(mesh.n_quads);

    // Mode 1: Split by distinct #556 face_indices (explicit --by-face-index, or auto when
    // mesh has face_indices and --maxfaces was not explicitly specified)
    if (by_face_index or (has_fi and !maxfaces_set)) {
        if (!has_fi) {
            writeStderrFmt(allocator, "{s}: mesh has no face_indices to split by.\n", .{in_path});
            return 1;
        }
        const total_fi: usize = (if (mesh.tri_face_indices != null) n_tris else 0) +
            (if (mesh.quad_face_indices != null) n_quads else 0);
        const all_fi = allocator.alloc(i32, @max(@as(usize, 1), total_fi)) catch {
            fs.writeStderr("plytool: out of memory\n");
            return 1;
        };
        defer allocator.free(all_fi);

        var k: usize = 0;
        if (mesh.tri_face_indices) |tfi| {
            for (0..n_tris) |idx| {
                all_fi[k] = tfi[idx];
                k += 1;
            }
        }
        if (mesh.quad_face_indices) |qfi| {
            for (0..n_quads) |idx| {
                all_fi[k] = qfi[idx];
                k += 1;
            }
        }
        std.mem.sort(i32, all_fi[0..k], {}, std.sort.asc(i32));
        var n_groups: usize = 0;
        for (0..k) |idx| {
            if (n_groups == 0 or all_fi[idx] != all_fi[n_groups - 1]) {
                all_fi[n_groups] = all_fi[idx];
                n_groups += 1;
            }
        }

        if (n_groups > 1 or by_face_index) {
            writeStderrFmt(
                allocator,
                "{s}: mesh has {d} faces across {d} face_indices groups and will be split into {d} meshes.\n",
                .{ in_path, n_faces, n_groups, n_groups },
            );
            const tri_ids: []i32 = if (n_tris > 0) (allocator.alloc(i32, n_tris) catch {
                fs.writeStderr("plytool: out of memory\n");
                return 1;
            }) else &.{};
            defer if (tri_ids.len > 0) allocator.free(tri_ids);

            const quad_ids: []i32 = if (n_quads > 0) (allocator.alloc(i32, n_quads) catch {
                fs.writeStderr("plytool: out of memory\n");
                return 1;
            }) else &.{};
            defer if (quad_ids.len > 0) allocator.free(quad_ids);

            for (0..n_groups) |g| {
                const target = all_fi[g];
                var nt: usize = 0;
                var nq: usize = 0;
                if (mesh.tri_face_indices) |tfi| {
                    for (0..n_tris) |idx| {
                        if (tfi[idx] == target) {
                            tri_ids[nt] = @intCast(idx);
                            nt += 1;
                        }
                    }
                }
                if (mesh.quad_face_indices) |qfi| {
                    for (0..n_quads) |idx| {
                        if (qfi[idx] == target) {
                            quad_ids[nq] = @intCast(idx);
                            nq += 1;
                        }
                    }
                }
                const out_path = std.fmt.bufPrint(path_buf, "{s}-{d:0>3}.ply", .{ base_str, g }) catch {
                    fs.writeStderr("plytool: out of memory\n");
                    return 1;
                };
                if (!writeSubmesh(allocator, &mesh, remap, tri_ids[0..nt], quad_ids[0..nq], out_path))
                    return 1;
            }
            return 0;
        }
    }

    // Mode 2: Standard --maxfaces chunk split (supports tris, quads, mixed tri+quad, and #556 face_indices)
    if (n_faces <= max_faces) {
        writeStderrFmt(allocator, "{s}: mesh has {d} faces and so has not been split up.\n", .{ in_path, n_faces });
        return 0;
    }

    const n_meshes: i32 = @intCast(@divTrunc(@as(i64, n_faces) + @as(i64, max_faces) - 1, @as(i64, max_faces)));
    writeStderrFmt(allocator, "{s}: mesh has {d} faces and will be split into {d} meshes.\n", .{ in_path, n_faces, n_meshes });

    const base_f: i32 = @divTrunc(n_faces, n_meshes);
    const rem_f: i32 = @rem(n_faces, n_meshes);
    const tri_ids: []i32 = if (n_tris > 0) (allocator.alloc(i32, n_tris) catch {
        fs.writeStderr("plytool: out of memory\n");
        return 1;
    }) else &.{};
    defer if (tri_ids.len > 0) allocator.free(tri_ids);

    const quad_ids: []i32 = if (n_quads > 0) (allocator.alloc(i32, n_quads) catch {
        fs.writeStderr("plytool: out of memory\n");
        return 1;
    }) else &.{};
    defer if (quad_ids.len > 0) allocator.free(quad_ids);

    const n_meshes_u: usize = @intCast(n_meshes);
    for (0..n_meshes_u) |mi_u| {
        const mi: i32 = @intCast(mi_u);
        const first_f = mi * base_f + @min(mi, rem_f);
        const last_f = first_f + base_f + @as(i32, if (mi < rem_f) 1 else 0);
        var nt: usize = 0;
        var nq: usize = 0;
        var f = first_f;
        while (f < last_f) : (f += 1) {
            if (f < mesh.n_tris) {
                tri_ids[nt] = f;
                nt += 1;
            } else {
                quad_ids[nq] = f - mesh.n_tris;
                nq += 1;
            }
        }
        const out_path = std.fmt.bufPrint(path_buf, "{s}-{d:0>3}.ply", .{ base_str, mi_u }) catch {
            fs.writeStderr("plytool: out of memory\n");
            return 1;
        };
        if (!writeSubmesh(allocator, &mesh, remap, tri_ids[0..nt], quad_ids[0..nq], out_path))
            return 1;
    }

    return 0;
}

// ============================================================================
// Subcommands: triangulate, normals, convert
// ============================================================================

fn cmdTransformMesh(
    allocator: std.mem.Allocator,
    args: []const [:0]const u8,
    do_tri_init: bool,
    do_norm_init: bool,
    suffix: []const u8,
) u8 {
    var do_tri = do_tri_init;
    var do_norm = do_norm_init;
    var in_ply: ?[]const u8 = null;
    var out_ply: ?[]const u8 = null;

    var arg_idx: usize = 2;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const cur: []const u8 = args[arg_idx];
        var val: []const u8 = "";

        if (matchFlag(cur, "triangulate")) {
            do_tri = true;
            continue;
        }
        if (matchFlag(cur, "normals") or matchFlag(cur, "compute-normals")) {
            do_norm = true;
            continue;
        }
        switch (matchOpt(args, &arg_idx, "outfile", &val)) {
            .empty_value => return usageErr("invalid value for option", null),
            .missing_value => return usageErr("missing value for option", null),
            .matched => {
                out_ply = val;
                continue;
            },
            .no_match => {},
        }

        if (cur.len > 0 and cur[0] == '-')
            return usageErr(cur, ": unknown option");
        if (in_ply == null) {
            in_ply = cur;
        } else if (out_ply == null) {
            out_ply = cur;
        } else {
            return usageErr(cur, ": unexpected argument");
        }
    }

    const in_path = in_ply orelse return usageErr("must specify source PLY filename.", null);

    var out_owned: ?[]u8 = null;
    defer if (out_owned) |o| allocator.free(o);

    const out_path: []const u8 = if (out_ply) |op| op else blk: {
        const base = stripExtension(in_path);
        const s = std.fmt.allocPrint(allocator, "{s}{s}.ply", .{ base, suffix }) catch {
            fs.writeStderr("plytool: out of memory\n");
            return 1;
        };
        out_owned = s;
        break :blk s;
    };

    var mesh = ply.readFile(allocator, in_path) catch {
        writeStderrFmt(allocator, "{s}: unable to read PLY file\n", .{in_path});
        return 1;
    };
    defer mesh.deinit(allocator);

    if (do_tri) {
        ply.convertToOnlyTriangles(allocator, &mesh) catch {
            fs.writeStderr("plytool: out of memory\n");
            return 1;
        };
    }
    if (do_norm) {
        ply.computeNormals(allocator, &mesh) catch {
            fs.writeStderr("plytool: out of memory\n");
            return 1;
        };
    }

    ply.writeFile(allocator, out_path, &mesh) catch {
        writeStderrFmt(allocator, "{s}: unable to write PLY file\n", .{out_path});
        return 1;
    };
    return 0;
}

// ============================================================================
// Entrypoint
// ============================================================================

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const allocator = mem.gpa;
    const io = init.io;

    if (args.len < 2) {
        fs.writeStdout(g_help_main) catch {};
        return 0;
    }

    const cmd: []const u8 = args[1];
    if (std.mem.eql(u8, cmd, "help")) return cmdHelp(args);
    if (std.mem.eql(u8, cmd, "cat")) return cmdCat(allocator, io, args);
    if (std.mem.eql(u8, cmd, "info")) return cmdInfo(allocator, io, args);
    if (std.mem.eql(u8, cmd, "displace")) return cmdDisplace(allocator, args);
    if (std.mem.eql(u8, cmd, "split")) return cmdSplit(allocator, args);
    if (std.mem.eql(u8, cmd, "triangulate")) return cmdTransformMesh(allocator, args, true, false, "-tri");
    if (std.mem.eql(u8, cmd, "normals")) return cmdTransformMesh(allocator, args, false, true, "-normals");
    if (std.mem.eql(u8, cmd, "convert")) return cmdTransformMesh(allocator, args, false, false, "-out");

    return usageErr(cmd, ": command unknown");
}
