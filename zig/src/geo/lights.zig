// zig/src/geo/lights.zig — Self-Contained Light Shapes, All 9 pbrt-v4 Light Types
// (Point, Distant, Spot, Projection, Goniometric, UniformInfinite, ImageInfinite with
// Compensated Distribution, PortalImageInfinite with FP64 SummedAreaTable WindowedPC2D,
// DiffuseArea with Spherical-Triangle/Rectangle/Cone & Textured Image sampling),
// LightBounds, CompactLightBounds, and All 4 Light Samplers (Uniform, Power AliasTable,
// 2-wide SIMD SoA LightBVH with Bit-Trail PMF, and Exhaustive).
//
// Zero-CRT pure Zig 0.17.1 matching c/src/geo/lights.{h,c} & pbrt-v4 parity (FP32 & FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const mem = @import("../sys/mem.zig");
const thread = @import("../sys/thread.zig");
const codec = @import("../codec/codec.zig");
const vm = @import("../core/vecmath.zig");
const xform = @import("../core/transform.zig");
const spec = @import("../core/spectrum.zig");
const samp = @import("../core/sampling.zig");
const media = @import("media.zig");
const shapes = @import("shapes.zig");

pub const Float = types.Float;
pub const Float4 = types.Float4;
pub const Vec2 = vm.Vec2;
pub const Vec3 = vm.Vec3;
pub const Point2i = vm.Point2i;
pub const Bounds2 = vm.Bounds2;
pub const Bounds3 = vm.Bounds3;
pub const Frame = vm.Frame;
pub const Ray = vm.Ray;
pub const PbrtRNG = vm.PbrtRNG;
pub const SurfaceInteraction = vm.SurfaceInteraction;
pub const Transform = xform.Transform;
pub const SampledSpectrum = spec.SampledSpectrum;
pub const SampledWavelengths = spec.SampledWavelengths;
pub const RGBColorSpace = spec.RGBColorSpace;
pub const PiecewiseConstant2D = samp.PiecewiseConstant2D;
pub const AliasTable = samp.AliasTable;
pub const SpecParam = media.SpecParam;
pub const Image = codec.Image;
pub const DirectionCone = shapes.DirectionCone;
pub const AlphaEvalFn = shapes.AlphaEvalFn;

pub const Error = error{
    InvalidImage,
    OutOfMemory,
};

// ============================================================================
// 1. Spherical Geometry, OctahedralVector, SmoothStep & WindowedPiecewiseConstant2D
// ============================================================================

pub const BoundingSphere = struct {
    center: Vec3 = Vec3.zero(),
    radius: Float = 0.0,
};

pub inline fn bounds3BoundingSphere(b: Bounds3) BoundingSphere {
    if (b.pmin.x > b.pmax.x or b.pmin.y > b.pmax.y or b.pmin.z > b.pmax.z or
        !m.cfIsfinite(b.pmin.x) or !m.cfIsfinite(b.pmax.x))
    {
        return .{ .center = Vec3.zero(), .radius = 0.0 };
    }
    const sphere = b.boundingSphere();
    return .{ .center = sphere.center, .radius = sphere.radius };
}

pub fn boundSubtendedDirections(b: Bounds3, p: Vec3) DirectionCone {
    const bs = bounds3BoundingSphere(b);
    const d2 = Vec3.distSq(p, bs.center);
    if (d2 < bs.radius * bs.radius) return DirectionCone.entireSphere();
    if (d2 == 0.0) return .{ .w = Vec3.init(0.0, 0.0, 1.0), .cos_theta = 1.0 };
    const w = bs.center.sub(p).norm();
    const sin2_theta_max = (bs.radius * bs.radius) / d2;
    const cos_theta_max = m.cfSafeSqrt(1.0 - sin2_theta_max);
    return .{ .w = w, .cos_theta = cos_theta_max };
}

// CPU v4 decodes these coordinates with 65535.f, including in FP64 builds.
inline fn decodeBoundCoord(q: u16) f32 {
    return @as(f32, @floatFromInt(q)) / 65535.0;
}

inline fn octEncodeComp(f: Float) u16 {
    const v = types.fclamp((f + 1.0) * 0.5, 0.0, 1.0) * 65535.0;
    // v4 uses std::round (half away from zero), not ties-to-even.
    return @intFromFloat(m.cfFloor(v + 0.5));
}

pub const OctahedralVector = extern struct {
    x: u16 = 32768,
    y: u16 = 32768,

    pub fn encode(v_in: Vec3) OctahedralVector {
        const l1 = m.cfFabs(v_in.x) + m.cfFabs(v_in.y) + m.cfFabs(v_in.z);
        if (l1 == 0.0) return .{ .x = 32768, .y = 32768 };
        const v = Vec3.init(v_in.x / l1, v_in.y / l1, v_in.z / l1);
        if (v.z >= 0.0) {
            return .{ .x = octEncodeComp(v.x), .y = octEncodeComp(v.y) };
        }
        const ox = (1.0 - m.cfFabs(v.y)) * m.cfCopysign(1.0, v.x);
        const oy = (1.0 - m.cfFabs(v.x)) * m.cfCopysign(1.0, v.y);
        return .{ .x = octEncodeComp(ox), .y = octEncodeComp(oy) };
    }

    pub fn decode(ov: OctahedralVector) Vec3 {
        var v = Vec3{
            .x = -1.0 + 2.0 * decodeBoundCoord(ov.x),
            .y = -1.0 + 2.0 * decodeBoundCoord(ov.y),
            .z = 0.0,
        };
        v.z = 1.0 - (m.cfFabs(v.x) + m.cfFabs(v.y));
        if (v.z < 0.0) {
            const xo = v.x;
            v.x = (1.0 - m.cfFabs(v.y)) * m.cfCopysign(1.0, xo);
            v.y = (1.0 - m.cfFabs(xo)) * m.cfCopysign(1.0, v.y);
        }
        return v.norm();
    }
};

pub fn smoothStep(x: Float, a: Float, b: Float) Float {
    if (a == b) return if (x < a) 0.0 else 1.0;
    const t = types.fclamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

pub fn smoothStepPdf(x: Float, a: Float, b: Float) Float {
    if (x < a or x > b or a >= b) return 0.0;
    return (2.0 / (b - a)) * smoothStep(x, a, b);
}

pub fn sampleSmoothStep(u: Float, a: Float, b: Float) Float {
    if (!(a < b)) return a;
    const tol: Float = @as(f32, 1e-6);
    var x0 = a;
    var x1 = b;
    const fx0 = -u;
    const fx1 = 1.0 - u;
    if (m.cfFabs(fx0) < tol) return x0;
    if (m.cfFabs(fx1) < tol) return x1;
    const start_neg = fx0 < 0.0;
    var x_mid = x0 + (x1 - x0) * -fx0 / (fx1 - fx0);
    for (0..64) |_| {
        if (!(x0 < x_mid and x_mid < x1)) {
            x_mid = 0.5 * (x0 + x1);
        }
        const t = (x_mid - a) / (b - a);
        const t2 = t * t;
        const t3 = t2 * t;
        const fx = (2.0 * t3 - t2 * t2) - u;
        const dfx = smoothStepPdf(x_mid, a, b);
        if (start_neg == (fx < 0.0)) {
            x0 = x_mid;
        } else {
            x1 = x_mid;
        }
        if ((x1 - x0) < tol or m.cfFabs(fx) < tol) {
            return x_mid;
        }
        x_mid = if (dfx != 0.0) (x_mid - fx / dfx) else (0.5 * (x0 + x1));
    }
    return 0.5 * (x0 + x1);
}

/// Exact pbrt-v4 FP64 SummedAreaTable (for PortalImageInfiniteLight).
pub const SummedAreaTable = struct {
    sum: []f64 = &.{},
    nx: i32 = 0,
    ny: i32 = 0,

    pub fn init(allocator: std.mem.Allocator, values: []const Float, nx: i32, ny: i32) !SummedAreaTable {
        if (nx <= 0 or ny <= 0 or values.len == 0) {
            return .{ .sum = &.{}, .nx = nx, .ny = ny };
        }
        const unx: usize = @intCast(nx);
        const uny: usize = @intCast(ny);
        const sum = try allocator.alloc(f64, unx * uny);
        sum[0] = @floatCast(values[0]);
        for (1..unx) |x| {
            sum[x] = @as(f64, @floatCast(values[x])) + sum[x - 1];
        }
        for (1..uny) |y| {
            sum[y * unx] = @as(f64, @floatCast(values[y * unx])) + sum[(y - 1) * unx];
        }
        for (1..uny) |y| {
            const row = y * unx;
            const prev = (y - 1) * unx;
            for (1..unx) |x| {
                sum[row + x] = @as(f64, @floatCast(values[row + x])) +
                    sum[row + (x - 1)] +
                    sum[prev + x] -
                    sum[prev + (x - 1)];
            }
        }
        return .{ .sum = sum, .nx = nx, .ny = ny };
    }

    pub fn deinit(self: *SummedAreaTable, allocator: std.mem.Allocator) void {
        if (self.sum.len > 0) allocator.free(self.sum);
        self.* = .{};
    }

    inline fn lookupInt(self: *const SummedAreaTable, x_in: i32, y_in: i32) f64 {
        if (x_in <= 0 or y_in <= 0) return 0.0;
        const x: usize = @intCast(@min(x_in - 1, self.nx - 1));
        const y: usize = @intCast(@min(y_in - 1, self.ny - 1));
        return self.sum[y * @as(usize, @intCast(self.nx)) + x];
    }

    // A normalized k/n can sit a fraction of a texel across the boundary
    // when promoted to double. Snap only exact Float encodings of k/n.
    fn gridCoordinate(p: Float, n: i32) f64 {
        const q = @as(f64, p) * @as(f64, @floatFromInt(n));
        if ((n & (n - 1)) != 0) {
            const k: i32 = @intFromFloat(q + 0.5);
            if (p == @as(Float, @floatFromInt(k)) / @as(Float, @floatFromInt(n)))
                return @floatFromInt(k);
        }
        return q;
    }

    fn lookup(self: *const SummedAreaTable, sx: f64, sy: f64) f64 {
        const x0: i32 = @intFromFloat(sx);
        const y0: i32 = @intFromFloat(sy);
        const v00 = self.lookupInt(x0, y0);
        const v10 = self.lookupInt(x0 + 1, y0);
        const v01 = self.lookupInt(x0, y0 + 1);
        const v11 = self.lookupInt(x0 + 1, y0 + 1);
        const dx = sx - @as(f64, @floatFromInt(x0));
        const dy = sy - @as(f64, @floatFromInt(y0));
        return (1.0 - dx) * (1.0 - dy) * v00 + (1.0 - dx) * dy * v01 +
            dx * (1.0 - dy) * v10 + dx * dy * v11;
    }

    // Occupied cell indices and fractional coverage at the two ends of an axis.
    const Span = struct { a: i32, b: i32, first: f64, last: f64 };

    fn boundary(i: i32, n: i32) Float {
        return @as(Float, @floatFromInt(i)) / @as(Float, @floatFromInt(n));
    }

    fn isThin(lo: Float, hi: Float, n: i32, a: f64, b: f64) bool {
        if (b - a > 2) return false;
        // The first boundary at or above lo starts a full cell only if it fits.
        var k: i32 = @intFromFloat(a);
        if (lo > boundary(k, n)) k += 1;
        return k >= n or hi < boundary(k + 1, n);
    }

    fn span(lo: Float, hi: Float, n: i32, a: f64, b: f64) Span {
        // Multiplication by n may collapse both endpoints onto a grid line.
        // Resolve the side and the clipped width in the original coordinates.
        var i = @min(@as(i32, @intFromFloat(a)), n - 1);
        var j = @min(@as(i32, @intFromFloat(b)), n - 1);
        if (i > 0 and lo < boundary(i, n)) {
            i -= 1;
        } else if (i < n - 1 and lo >= boundary(i + 1, n)) {
            i += 1;
        }
        if (j > 0 and hi <= boundary(j, n)) {
            j -= 1;
        } else if (j < n - 1 and hi > boundary(j + 1, n)) {
            j += 1;
        }

        const cut_left = lo > boundary(i, n);
        const cut_right = hi < boundary(j + 1, n);
        const nf: f64 = @floatFromInt(n);
        if (i == j) {
            const thin = cut_left or cut_right;
            const width = if (thin) (@as(f64, hi) - lo) * nf else 1;
            return .{ .a = i, .b = j, .first = width, .last = 0 };
        }
        const first = if (cut_left) (@as(f64, boundary(i + 1, n)) - lo) * nf else 1;
        const last = if (cut_right) (@as(f64, hi) - boundary(j, n)) * nf else 1;
        return .{ .a = i, .b = j, .first = first, .last = last };
    }

    inline fn prefix(self: *const SummedAreaTable, x0: i32, x1: i32, y: i32) f64 {
        return self.lookupInt(x1, y) - self.lookupInt(x0, y);
    }

    // Subtract integer prefixes before weighting narrow strips. Interpolating
    // the large cumulative sums first can erase an entire fractional texel.
    fn strip(self: *const SummedAreaTable, x0: i32, x1: i32, y: Span) f64 {
        const a = self.prefix(x0, x1, y.a);
        const b = self.prefix(x0, x1, y.a + 1);
        var s = y.first * (b - a);
        if (y.b > y.a) {
            var c = b;
            if (y.b > y.a + 1) {
                c = self.prefix(x0, x1, y.b);
                s += c - b;
            }
            s += y.last * (self.prefix(x0, x1, y.b + 1) - c);
        }
        return s;
    }

    pub fn integral(self: *const SummedAreaTable, extent: Bounds2) Float {
        if (self.sum.len == 0 or self.nx <= 0 or self.ny <= 0) return 0;
        const lx = types.fclamp(extent.pmin.x, 0, 1);
        const hx = types.fclamp(extent.pmax.x, 0, 1);
        const ly = types.fclamp(extent.pmin.y, 0, 1);
        const hy = types.fclamp(extent.pmax.y, 0, 1);
        if (!(lx < hx and ly < hy)) return 0;
        const x0 = gridCoordinate(lx, self.nx);
        const x1 = gridCoordinate(hx, self.nx);
        const y0 = gridCoordinate(ly, self.ny);
        const y1 = gridCoordinate(hy, self.ny);
        const area: f64 = @floatFromInt(@as(i64, self.nx) * self.ny);
        if (isThin(lx, hx, self.nx, x0, x1) or isThin(ly, hy, self.ny, y0, y1)) {
            const x = span(lx, hx, self.nx, x0, x1);
            const y = span(ly, hy, self.ny, y0, y1);
            var s = x.first * self.strip(x.a, x.a + 1, y);
            if (x.b > x.a + 1) s += self.strip(x.a + 1, x.b, y);
            if (x.b > x.a) s += x.last * self.strip(x.b, x.b + 1, y);
            return @floatCast(types.f64Max(s / area, 0));
        }
        const s = (self.lookup(x1, y1) - self.lookup(x0, y1)) +
            (self.lookup(x0, y0) - self.lookup(x1, y0));
        return @floatCast(types.f64Max(s / area, 0));
    }

    // Cache the lower endpoint for all the conditional CDF queries.
    const Column = struct { x: i32, lo: Float, y0: f64, bottom: f64 };

    fn columnPrefix(self: *const SummedAreaTable, x: i32, sy: f64) f64 {
        const j: i32 = @intFromFloat(sy);
        const t = sy - @as(f64, @floatFromInt(j));
        const a = self.prefix(x, x + 1, j);
        const b = self.prefix(x, x + 1, j + 1);
        return (1 - t) * a + t * b;
    }

    fn columnIntegral(self: *const SummedAreaTable, col: Column, ymax: Float) Float {
        const hi = types.fclamp(ymax, 0, 1);
        if (!(col.lo < hi)) return 0;
        const y1 = gridCoordinate(hi, self.ny);
        const area: f64 = @floatFromInt(@as(i64, self.nx) * self.ny);
        if (isThin(col.lo, hi, self.ny, col.y0, y1)) {
            const y = span(col.lo, hi, self.ny, col.y0, y1);
            return @floatCast(types.f64Max(self.strip(col.x, col.x + 1, y) / area, 0));
        }
        const s = self.columnPrefix(col.x, y1) - col.bottom;
        return @floatCast(types.f64Max(s / area, 0));
    }
};

pub const WindowedPC2DSample = struct {
    p: Vec2,
    pdf: Float,
};

/// Exact pbrt-v4 WindowedPiecewiseConstant2D backed by an FP64 SummedAreaTable.
pub const WindowedPiecewiseConstant2D = struct {
    sat: SummedAreaTable = .{},
    func: []Float = &.{},
    nx: i32 = 0,
    ny: i32 = 0,

    pub fn init(allocator: std.mem.Allocator, func_in: []const Float, nx: i32, ny: i32) !WindowedPiecewiseConstant2D {
        if (nx <= 0 or ny <= 0 or func_in.len == 0) {
            return .{ .sat = .{}, .func = &.{}, .nx = nx, .ny = ny };
        }
        const n: usize = @as(usize, @intCast(nx)) * @as(usize, @intCast(ny));
        const func = try allocator.alloc(Float, n);
        errdefer allocator.free(func);
        @memcpy(func, func_in[0..n]);
        const sat = try SummedAreaTable.init(allocator, func, nx, ny);
        return .{ .sat = sat, .func = func, .nx = nx, .ny = ny };
    }

    pub fn deinit(self: *WindowedPiecewiseConstant2D, allocator: std.mem.Allocator) void {
        self.sat.deinit(allocator);
        if (self.func.len > 0) allocator.free(self.func);
        self.* = .{};
    }

    pub inline fn eval(self: *const WindowedPiecewiseConstant2D, p: Vec2) Float {
        const ix: usize = @intCast(std.math.clamp(@as(i32, @intFromFloat(p.x * @as(Float, @floatFromInt(self.nx)))), 0, self.nx - 1));
        const iy: usize = @intCast(std.math.clamp(@as(i32, @intFromFloat(p.y * @as(Float, @floatFromInt(self.ny)))), 0, self.ny - 1));
        return self.func[iy * @as(usize, @intCast(self.nx)) + ix];
    }

    // A null column selects the x marginal. Otherwise sample y in that column.
    inline fn sampleBisect(sat: *const SummedAreaTable, b: Bounds2, u: Float, integral: Float, column: ?SummedAreaTable.Column) ?Float {
        const n = if (column == null) sat.nx else sat.ny;
        const nf: Float = @floatFromInt(n);
        var lo = if (column == null) b.pmin.x else b.pmin.y;
        var hi = if (column == null) b.pmax.x else b.pmax.y;
        var plo: Float = 0;
        var phi: Float = 1;

        // Split at grid lines so a CDF plateau cannot lead to a dark neighbor.
        var first: i32 = 0;
        var end = n;
        while (end - first > 1) {
            const mid = first + @divTrunc(end - first, 2);
            const edge = @as(Float, @floatFromInt(mid)) / nf;
            if (edge <= lo) {
                first = mid;
                continue;
            }
            if (edge >= hi) {
                end = mid;
                continue;
            }
            const f = if (column) |col| sat.columnIntegral(col, edge) / integral else blk: {
                var bx = b;
                bx.pmax.x = edge;
                break :blk sat.integral(bx) / integral;
            };
            if (if (u == 1) f < 1 else f <= u) {
                first = mid;
                lo = edge;
                plo = f;
            } else {
                end = mid;
                hi = edge;
                phi = f;
            }
        }

        // A rounded endpoint may land in another cell. Stay inside the clipped
        // interval and fail if none of its representable coordinates map to first.
        const t = (u - plo) / (phi - plo);
        var p = types.fclamp(types.flerp(t, lo, hi), lo, hi);
        while (p > lo and first < n - 1 and @as(i32, @intFromFloat(p * nf)) > first) p = vm.nextFloatDown(p);
        while (p < hi and @as(i32, @intFromFloat(p * nf)) < first) p = vm.nextFloatUp(p);
        if (std.math.clamp(@as(i32, @intFromFloat(p * nf)), 0, n - 1) != first) return null;
        return p;
    }

    pub fn sample(self: *const WindowedPiecewiseConstant2D, u: Vec2, b: Bounds2) ?WindowedPC2DSample {
        if (self.func.len == 0) return null;
        const b_int = self.sat.integral(b);
        if (!(b_int > 0.0)) return null;

        var p: Vec2 = .{};
        p.x = sampleBisect(&self.sat, b, u.x, b_int, null) orelse return null;

        const nxf: Float = @floatFromInt(self.nx);
        const x = std.math.clamp(@as(i32, @intFromFloat(p.x * nxf)), 0, self.nx - 1);
        const lo = types.fclamp(b.pmin.y, 0, 1);
        const y0 = SummedAreaTable.gridCoordinate(lo, self.ny);
        const column = SummedAreaTable.Column{ .x = x, .lo = lo, .y0 = y0, .bottom = self.sat.columnPrefix(x, y0) };
        const cond_int = self.sat.columnIntegral(column, b.pmax.y);
        if (!(cond_int > 0.0)) return null;

        p.y = sampleBisect(&self.sat, b, u.y, cond_int, column) orelse return null;
        return .{ .p = p, .pdf = self.eval(p) / b_int };
    }

    /// Evaluate the raw image density normalized by the integral of b.
    /// Use pdf() for a proposal restricted to the support of b.
    pub fn windowDensity(self: *const WindowedPiecewiseConstant2D, p: Vec2, b: Bounds2) Float {
        if (self.func.len == 0) return 0.0;
        const func_int = self.sat.integral(b);
        if (!(func_int > 0.0)) return 0.0;
        return self.eval(p) / func_int;
    }

    pub fn pdf(self: *const WindowedPiecewiseConstant2D, p: Vec2, b: Bounds2) Float {
        if (p.x < b.pmin.x or p.x > b.pmax.x or p.y < b.pmin.y or p.y > b.pmax.y) return 0.0;
        return self.windowDensity(p, b);
    }
};

// ============================================================================
// 2. Image Lookup & Wrapping Helpers (Clamp, Repeat, OctahedralSphere)
// ============================================================================

const ImgWrapMode = enum(u8) {
    clamp = 0,
    repeat,
    octahedral,
};

inline fn imgRemapCoords(px: *i32, py: *i32, w: i32, h: i32, wrap: ImgWrapMode) void {
    var x = px.*;
    var y = py.*;
    switch (wrap) {
        .octahedral => {
            if (x < 0) {
                x = -x;
                y = h - 1 - y;
            } else if (x >= w) {
                x = 2 * w - 1 - x;
                y = h - 1 - y;
            }
            if (y < 0) {
                x = w - 1 - x;
                y = -y;
            } else if (y >= h) {
                x = w - 1 - x;
                y = 2 * h - 1 - y;
            }
            if (w == 1) x = 0;
            if (h == 1) y = 0;
            px.* = std.math.clamp(x, 0, w - 1);
            py.* = std.math.clamp(y, 0, h - 1);
        },
        .repeat => {
            px.* = vm.modI32(x, w);
            py.* = vm.modI32(y, h);
        },
        .clamp => {
            px.* = std.math.clamp(x, 0, w - 1);
            py.* = std.math.clamp(y, 0, h - 1);
        },
    }
}

// Keep U8 samples encoded up to the point of use. In FP64 the decoded
// sRGB table and linear values cannot be stored in float pixels losslessly.
inline fn lightImageChannel(img: *const Image, pixel: usize, c: usize) Float {
    const nc: usize = @intCast(img.n_channels);
    const idx = pixel * nc + c;
    if (img.pixels_f32) |pix| return pix[idx];
    const pixels = img.pixels_u8 orelse return 0;
    const value = pixels[idx];
    if (img.u8_encoding == .linear or (img.alpha_linear and c + 1 == nc))
        return @as(Float, @floatFromInt(value)) / 255.0;
    if (img.u8_encoding == .gamma and img.u8_gamma > 0)
        return m.cfPow(@as(Float, @floatFromInt(value)) / 255.0, img.u8_gamma);
    return spec.srgb8ToLinear(value);
}

inline fn imgGetChannel(img: *const Image, x_in: i32, y_in: i32, c_in: i32, wrap: ImgWrapMode) Float {
    if (img.width <= 0 or img.height <= 0 or img.n_channels <= 0) return 0.0;
    var c = c_in;
    if (c < 0) c = 0;
    if (c >= img.n_channels) c = img.n_channels - 1;
    var x = x_in;
    var y = y_in;
    imgRemapCoords(&x, &y, img.width, img.height, wrap);
    const pixel = @as(usize, @intCast(y)) * @as(usize, @intCast(img.width)) + @as(usize, @intCast(x));
    return lightImageChannel(img, pixel, @intCast(c));
}

fn imgLookupNearestRgb(img: *const Image, uv: Vec2, wrap: ImgWrapMode) Vec3 {
    if (img.width <= 0 or img.height <= 0) return Vec3.zero();
    const xi: i32 = @intFromFloat(m.cfFloor(uv.x * @as(Float, @floatFromInt(img.width))));
    const yi: i32 = @intFromFloat(m.cfFloor(uv.y * @as(Float, @floatFromInt(img.height))));
    if (img.n_channels == 1) {
        const v = imgGetChannel(img, xi, yi, 0, wrap);
        return Vec3.init(v, v, v);
    }
    return Vec3.init(
        imgGetChannel(img, xi, yi, 0, wrap),
        imgGetChannel(img, xi, yi, 1, wrap),
        imgGetChannel(img, xi, yi, 2, wrap),
    );
}

fn imgLookupNearestCh0(img: *const Image, uv: Vec2, wrap: ImgWrapMode) Float {
    if (img.width <= 0 or img.height <= 0) return 0.0;
    const xi: i32 = @intFromFloat(m.cfFloor(uv.x * @as(Float, @floatFromInt(img.width))));
    const yi: i32 = @intFromFloat(m.cfFloor(uv.y * @as(Float, @floatFromInt(img.height))));
    return imgGetChannel(img, xi, yi, 0, wrap);
}

fn imgBilerpRgb(img: *const Image, uv: Vec2, wrap: ImgWrapMode) Vec3 {
    if (img.width <= 0 or img.height <= 0) return Vec3.zero();
    const x = uv.x * @as(Float, @floatFromInt(img.width)) - 0.5;
    const y = uv.y * @as(Float, @floatFromInt(img.height)) - 0.5;
    const xi: i32 = @intFromFloat(m.cfFloor(x));
    const yi: i32 = @intFromFloat(m.cfFloor(y));
    const dx = x - @as(Float, @floatFromInt(xi));
    const dy = y - @as(Float, @floatFromInt(yi));
    const omx = 1.0 - dx;
    const omy = 1.0 - dy;
    const w00 = omx * omy;
    const w10 = dx * omy;
    const w01 = omx * dy;
    const w11 = dx * dy;
    var out: [3]Float = undefined;
    for (0..3) |c| {
        const ch: i32 = if (img.n_channels == 1) 0 else @intCast(c);
        const v0 = imgGetChannel(img, xi, yi, ch, wrap);
        const v1 = imgGetChannel(img, xi + 1, yi, ch, wrap);
        const v2 = imgGetChannel(img, xi, yi + 1, ch, wrap);
        const v3 = imgGetChannel(img, xi + 1, yi + 1, ch, wrap);
        out[c] = w00 * v0 + w10 * v1 + w01 * v2 + w11 * v3;
    }
    return Vec3.init(out[0], out[1], out[2]);
}

pub fn lightImageAverage(img: *const Image, pixel: usize) Float {
    const r = lightImageChannel(img, pixel, 0);
    if (img.n_channels < 3) return r;
    return (r + lightImageChannel(img, pixel, 1) + lightImageChannel(img, pixel, 2)) / 3.0;
}

pub fn lightImageMeanLuminance(img: *const Image, cs: *const RGBColorSpace) Float {
    const n = @as(usize, @intCast(img.width)) * @as(usize, @intCast(img.height));
    var sum: Float = 0;
    // Accumulate one channel at a time, in Image::GetChannel order.
    for (0..n) |p| {
        if (img.n_channels < 3) {
            sum += lightImageChannel(img, p, 0);
        } else {
            for (0..3) |c| sum += lightImageChannel(img, p, c) * cs.xyz_from_rgb.m[1][c];
        }
    }
    return if (n == 0) 0 else sum / @as(Float, @floatFromInt(n));
}

pub fn lightImageIlluminance(img: *const Image, cs: *const RGBColorSpace) Float {
    if (img.width <= 0 or img.height <= 0) return 0;
    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    var sum: f64 = 0;
    for (0..h) |y| {
        const v = (@as(f32, @floatFromInt(y)) + 0.5) / @as(Float, @floatFromInt(h));
        for (0..w) |x| {
            const u = (@as(f32, @floatFromInt(x)) + 0.5) / @as(Float, @floatFromInt(w));
            const z = vm.equalAreaSquareToSphere(Vec2.init(u, v)).z;
            if (z <= 0) continue;
            const p = y * w + x;
            if (img.n_channels < 3) {
                sum += @as(f64, lightImageChannel(img, p, 0)) * z;
            } else {
                for (0..3) |c| sum += @as(f64, lightImageChannel(img, p, c)) * cs.xyz_from_rgb.m[1][c] * z;
            }
        }
    }
    return @floatCast(sum * (4 * types.pi / (@as(f64, @floatFromInt(w)) * @as(f64, @floatFromInt(h)))));
}

pub fn lightGoniometricImage(allocator: std.mem.Allocator, src: *const Image, sum_y: *Float) Error!Image {
    // Store the RGB average in the source format before computing power.
    if (src.width <= 0 or src.height <= 0 or src.n_channels <= 0) return error.InvalidImage;
    const n = @as(usize, @intCast(src.width)) * @as(usize, @intCast(src.height));
    const bytes = src.pixels_u8 != null and src.pixels_f32 == null;
    var dst = Image{
        .width = src.width,
        .height = src.height,
        .n_channels = 1,
        .fmt = if (bytes) .u8 else src.fmt,
        .colorspace = src.colorspace,
        .u8_encoding = src.u8_encoding,
        .u8_gamma = src.u8_gamma,
    };
    if (bytes) dst.pixels_u8 = try allocator.alloc(u8, n) else dst.pixels_f32 = try allocator.alloc(f32, n);
    sum_y.* = 0;
    for (0..n) |p| {
        var y = lightImageAverage(src, p);
        if (dst.pixels_f32) |pix| {
            pix[p] = if (src.fmt == .half) types.halfToF32(types.f32ToHalf(@floatCast(y))) else @floatCast(y);
        } else if (src.n_channels < 3) {
            dst.pixels_u8.?[p] = src.pixels_u8.?[p * @as(usize, @intCast(src.n_channels))];
        } else if (src.u8_encoding == .linear or src.u8_encoding == .gamma) {
            if (src.u8_encoding == .gamma and src.u8_gamma > 0) y = m.cfPow(y, 1.0 / @as(Float, src.u8_gamma));
            dst.pixels_u8.?[p] = @intFromFloat(types.fclamp(255 * y + 0.5, 0, 255));
        } else {
            dst.pixels_u8.?[p] = spec.linearToSrgb8(y);
        }
        sum_y.* += lightImageChannel(&dst, p, 0);
    }
    return dst;
}

inline fn imgPixelAvg(img: *const Image, x: i32, y: i32) Float {
    if (img.n_channels == 1) {
        return types.fmax(0.0, imgGetChannel(img, x, y, 0, .clamp));
    }
    const r = types.fmax(0.0, imgGetChannel(img, x, y, 0, .clamp));
    const g = types.fmax(0.0, imgGetChannel(img, x, y, 1, .clamp));
    const b = types.fmax(0.0, imgGetChannel(img, x, y, 2, .clamp));
    return (r + g + b) / 3.0;
}

// ============================================================================
// 3. Self-Contained LightShape (Triangle, BilinearPatch, Sphere, Disk, Cylinder)
// ============================================================================

const tri_min_sph_area: Float = 3e-4;
const tri_max_sph_area: Float = 6.22;
const blp_min_sph_area: Float = 1e-4;

pub const LightShapeKind = enum(u8) {
    none = 0,
    triangle,
    blp,
    sphere,
    disk,
    cylinder,
};

pub const LightShapeSample = struct {
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    n: Vec3 = .{},
    uv: Vec2 = .{},
    pdf: Float = 0.0,
    valid: bool = false,

    fn fromShape(s: shapes.ShapeSample) LightShapeSample {
        return .{ .p = s.p, .p_err = s.p_err, .n = s.n, .uv = s.uv, .pdf = s.pdf, .valid = s.valid };
    }
};

const LightShapeHit = struct {
    p: Vec3 = .{},
    n: Vec3 = .{},
    uv: Vec2 = .{},
    t: Float = 0.0,
    hit: bool = false,
};

pub const LightShapeTriangle = struct {
    p0: Vec3 = .{},
    p1: Vec3 = .{},
    p2: Vec3 = .{},
    uv0: Vec2 = .{},
    uv1: Vec2 = .{},
    uv2: Vec2 = .{},
    n0: Vec3 = .{},
    n1: Vec3 = .{},
    n2: Vec3 = .{},
    has_n: bool = false,
    has_uv: bool = false,
};

pub fn blpEmissionDistribution(allocator: std.mem.Allocator, img: *const Image) !?*PiecewiseConstant2D {
    if (img.width <= 0 or img.height <= 0 or img.n_channels <= 0) return null;
    if (img.pixels_f32 == null and img.pixels_u8 == null) return null;
    const w: usize = @intCast(img.width);
    const h: usize = @intCast(img.height);
    const nc: usize = @intCast(img.n_channels - @as(i32, @intFromBool(img.texture_only_alpha)));
    if (nc == 0) return null;
    const vals = try allocator.alloc(Float, w * h);
    defer allocator.free(vals);
    // Match Image::FlipY and GetSamplingDistribution. PiecewiseConstant1D
    // takes the absolute value after averaging all image channels.
    for (0..h) |y| {
        const iy = h - 1 - y;
        for (0..w) |x| {
            var sum: Float = 0;
            for (0..nc) |c| sum += lightImageChannel(img, iy * w + x, c);
            vals[y * w + x] = sum / @as(Float, @floatFromInt(nc));
        }
    }
    const pc = try allocator.create(PiecewiseConstant2D);
    errdefer allocator.destroy(pc);
    pc.* = try PiecewiseConstant2D.init(allocator, vals, w, h, .{ .pmin = Vec2.init(0, 0), .pmax = Vec2.init(1, 1) });
    return pc;
}

pub const LightShapeBlp = struct {
    p00: Vec3 = .{},
    p10: Vec3 = .{},
    p01: Vec3 = .{},
    p11: Vec3 = .{},
    uv: [4]Vec2 = .{ .{}, .{}, .{}, .{} }, // uv00, uv10, uv01, uv11
    n: [4]Vec3 = .{ .{}, .{}, .{}, .{} }, // n00,  n10,  n01,  n11
    has_n: bool = false,
    has_uv: bool = false,
    is_rectangle: bool = false,
    // Borrowed from the mesh. Only Shape's emissionfilename sets this.
    emission_distrib: ?*const PiecewiseConstant2D = null,
};

pub const LightShapeSphere = struct {
    render_from_obj: Transform = Transform.identity(),
    radius: Float = 1.0,
    zmin: Float = -1.0,
    zmax: Float = 1.0,
    phimax: Float = 2.0 * types.pi, // radians
    theta_zmin: Float = types.pi,
    theta_zmax: Float = 0.0,
};

pub const LightShapeDisk = struct {
    render_from_obj: Transform = Transform.identity(),
    height: Float = 0.0,
    radius: Float = 1.0,
    inner_radius: Float = 0.0,
    phimax: Float = 2.0 * types.pi, // radians
};

pub const LightShapeCylinder = struct {
    render_from_obj: Transform = Transform.identity(),
    radius: Float = 1.0,
    zmin: Float = -1.0,
    zmax: Float = 1.0,
    phimax: Float = 2.0 * types.pi, // radians
};

fn blpIsRectangle(p00: Vec3, p10: Vec3, p01: Vec3, p11: Vec3) bool {
    if (Vec3.distSq(p00, p01) == 0.0 or Vec3.distSq(p01, p11) == 0.0 or
        Vec3.distSq(p11, p10) == 0.0 or Vec3.distSq(p10, p00) == 0.0)
    {
        return false;
    }
    const cr = Vec3.cross(p10.sub(p00), p01.sub(p00));
    if (cr.lenSq() == 0.0) return false;
    const n = cr.norm();
    if (Vec3.absDot(p11.sub(p00).norm(), n) > 1e-5) return false;
    const pc = p00.add(p01).add(p10.add(p11)).scale(0.25);
    const d2 = [4]Float{
        Vec3.distSq(p00, pc),
        Vec3.distSq(p01, pc),
        Vec3.distSq(p10, pc),
        Vec3.distSq(p11, pc),
    };
    if (d2[0] <= 0.0) return false;
    for (1..4) |idx| {
        if (m.cfFabs(d2[idx] - d2[0]) / d2[0] > 1e-4) return false;
    }
    return true;
}

fn invertBilinear2d(p: Vec2, vert: [4]Vec2) Vec2 {
    // vert in parametric layout: 0=uv00, 1=uv10, 2=uv01, 3=uv11
    const a = vert[0];
    const b = vert[1];
    const c = vert[3];
    const d = vert[2];
    const e = b.sub(a);
    const f = d.sub(a);
    const g = a.sub(b).add(c.sub(d));
    const h = p.sub(a);

    const k2 = vm.diffOfProducts(g.x, f.y, g.y, f.x);
    const k1 = vm.diffOfProducts(e.x, f.y, e.y, f.x) + vm.diffOfProducts(h.x, g.y, h.y, g.x);
    const k0 = vm.diffOfProducts(h.x, e.y, h.y, e.x);

    if (m.cfFabs(k2) < 0.001) {
        if (k1 == 0.0) return Vec2.init(0.0, 0.0);
        if (m.cfFabs(e.x * k1 - g.x * k0) < 1e-5) {
            const den = e.y * k1 - g.y * k0;
            return Vec2.init(if (den != 0.0) ((h.y * k1 + f.y * k0) / den) else 0.0, -k0 / k1);
        }
        return Vec2.init((h.x * k1 + f.x * k0) / (e.x * k1 - g.x * k0), -k0 / k1);
    }

    const roots = vm.quadratic(k2, k1, k0) orelse return Vec2.init(0.0, 0.0);
    const v0 = roots.t0;
    const v1 = roots.t1;
    const den0 = e.x + g.x * v0;
    const param_u: Float = if (den0 != 0.0) ((h.x - f.x * v0) / den0) else -1.0;
    if (param_u < 0.0 or param_u > 1.0 or v0 < 0.0 or v0 > 1.0) {
        const den1 = e.x + g.x * v1;
        return Vec2.init(if (den1 != 0.0) ((h.x - f.x * v1) / den1) else 0.0, v1);
    }
    return Vec2.init(param_u, v0);
}

pub const LightShape = struct {
    reverse_orientation: bool = false,
    face_index: i32 = 0,
    area: Float = 0.0,
    data: Data = .none,

    pub const Data = union(LightShapeKind) {
        none: void,
        triangle: LightShapeTriangle,
        blp: LightShapeBlp,
        sphere: LightShapeSphere,
        disk: LightShapeDisk,
        cylinder: LightShapeCylinder,
    };

    pub inline fn kind(self: *const LightShape) LightShapeKind {
        return std.meta.activeTag(self.data);
    }

    pub fn triangle(
        p0: Vec3,
        p1: Vec3,
        p2: Vec3,
        uv3: ?[3]Vec2,
        n3: ?[3]Vec3,
        face_index: i32,
        reverse_orientation: bool,
    ) LightShape {
        var tri = LightShapeTriangle{
            .p0 = p0,
            .p1 = p1,
            .p2 = p2,
        };
        if (uv3) |uvs| {
            tri.uv0 = uvs[0];
            tri.uv1 = uvs[1];
            tri.uv2 = uvs[2];
            tri.has_uv = true;
        } else {
            tri.uv0 = Vec2.init(0.0, 0.0);
            tri.uv1 = Vec2.init(1.0, 0.0);
            tri.uv2 = Vec2.init(1.0, 1.0);
            tri.has_uv = false;
        }
        if (n3) |ns| {
            tri.n0 = ns[0];
            tri.n1 = ns[1];
            tri.n2 = ns[2];
            tri.has_n = true;
        }
        return .{
            .reverse_orientation = reverse_orientation,
            .face_index = face_index,
            .area = shapes.triangleAreaFromVertices(p0, p1, p2),
            .data = .{ .triangle = tri },
        };
    }

    pub fn blp(
        p00: Vec3,
        p10: Vec3,
        p01: Vec3,
        p11: Vec3,
        uv4: ?[4]Vec2,
        n4: ?[4]Vec3,
        face_index: i32,
        reverse_orientation: bool,
    ) LightShape {
        const is_rect = blpIsRectangle(p00, p10, p01, p11);
        var area_val: Float = 0.0;
        if (is_rect) {
            area_val = Vec3.dist(p00, p01) * Vec3.dist(p00, p10);
        } else {
            var pts: [4][4]Vec3 = undefined;
            for (0..4) |row_i| {
                const uu = @as(Float, @floatFromInt(row_i)) / 3.0;
                for (0..4) |col_j| {
                    const vv = @as(Float, @floatFromInt(col_j)) / 3.0;
                    pts[row_i][col_j] = Vec3.lerp(uu, Vec3.lerp(vv, p00, p01), Vec3.lerp(vv, p10, p11));
                }
            }
            for (0..3) |row_i| {
                for (0..3) |col_j| {
                    area_val += 0.5 * Vec3.cross(
                        pts[row_i + 1][col_j + 1].sub(pts[row_i][col_j]),
                        pts[row_i + 1][col_j].sub(pts[row_i][col_j + 1]),
                    ).len();
                }
            }
        }
        var b = LightShapeBlp{
            .p00 = p00,
            .p10 = p10,
            .p01 = p01,
            .p11 = p11,
            .is_rectangle = is_rect,
        };
        if (uv4) |uvs| {
            b.uv = uvs;
            b.has_uv = true;
        } else {
            b.uv = .{
                Vec2.init(0.0, 0.0),
                Vec2.init(1.0, 0.0),
                Vec2.init(0.0, 1.0),
                Vec2.init(1.0, 1.0),
            };
            b.has_uv = false;
        }
        if (n4) |ns| {
            b.n = ns;
            b.has_n = true;
        }
        return .{
            .reverse_orientation = reverse_orientation,
            .face_index = face_index,
            .area = area_val,
            .data = .{ .blp = b },
        };
    }

    pub fn sphere(
        render_from_obj: Transform,
        radius: Float,
        zmin: Float,
        zmax: Float,
        phimax_deg: Float,
        reverse_orientation: bool,
    ) LightShape {
        const zlo = types.fclamp(types.fmin(zmin, zmax), -radius, radius);
        const zhi = types.fclamp(types.fmax(zmin, zmax), -radius, radius);
        const phimax = vm.radians(types.fclamp(phimax_deg, 0.0, 360.0));
        return .{
            .reverse_orientation = reverse_orientation,
            .face_index = 0,
            .area = phimax * radius * (zhi - zlo),
            .data = .{ .sphere = .{
                .render_from_obj = render_from_obj,
                .radius = radius,
                .zmin = zlo,
                .zmax = zhi,
                .phimax = phimax,
                .theta_zmin = m.cfSafeAcos(types.fclamp(zlo / radius, -1.0, 1.0)),
                .theta_zmax = m.cfSafeAcos(types.fclamp(zhi / radius, -1.0, 1.0)),
            } },
        };
    }

    pub fn disk(
        render_from_obj: Transform,
        height: Float,
        radius: Float,
        inner_radius: Float,
        phimax_deg: Float,
        reverse_orientation: bool,
    ) LightShape {
        const ir = types.fclamp(inner_radius, 0.0, radius);
        const phimax = vm.radians(types.fclamp(phimax_deg, 0.0, 360.0));
        return .{
            .reverse_orientation = reverse_orientation,
            .face_index = 0,
            .area = phimax * 0.5 * (radius * radius - ir * ir),
            .data = .{ .disk = .{
                .render_from_obj = render_from_obj,
                .height = height,
                .radius = radius,
                .inner_radius = ir,
                .phimax = phimax,
            } },
        };
    }

    pub fn cylinder(
        render_from_obj: Transform,
        radius: Float,
        zmin: Float,
        zmax: Float,
        phimax_deg: Float,
        reverse_orientation: bool,
    ) LightShape {
        const zlo = types.fmin(zmin, zmax);
        const zhi = types.fmax(zmin, zmax);
        const phimax = vm.radians(types.fclamp(phimax_deg, 0.0, 360.0));
        return .{
            .reverse_orientation = reverse_orientation,
            .face_index = 0,
            .area = (zhi - zlo) * radius * phimax,
            .data = .{ .cylinder = .{
                .render_from_obj = render_from_obj,
                .radius = radius,
                .zmin = zlo,
                .zmax = zhi,
                .phimax = phimax,
            } },
        };
    }

    pub fn bounds(self: *const LightShape) Bounds3 {
        return switch (self.data) {
            .triangle => |t| Bounds3.init(t.p0, t.p1).unionPt(t.p2),
            .blp => |b| Bounds3.init(b.p00, b.p01).unionBox(Bounds3.init(b.p10, b.p11)),
            .sphere => |s| s.render_from_obj.applyBounds(Bounds3{
                .pmin = Vec3.init(-s.radius, -s.radius, s.zmin),
                .pmax = Vec3.init(s.radius, s.radius, s.zmax),
            }),
            .disk => |d| d.render_from_obj.applyBounds(Bounds3{
                .pmin = Vec3.init(-d.radius, -d.radius, d.height),
                .pmax = Vec3.init(d.radius, d.radius, d.height),
            }),
            .cylinder => |c| c.render_from_obj.applyBounds(Bounds3{
                .pmin = Vec3.init(-c.radius, -c.radius, c.zmin),
                .pmax = Vec3.init(c.radius, c.radius, c.zmax),
            }),
            .none => Bounds3.empty(),
        };
    }

    pub fn normalBounds(self: *const LightShape) DirectionCone {
        return switch (self.data) {
            .triangle => |t| blk: {
                var n = Vec3.cross(t.p1.sub(t.p0), t.p2.sub(t.p0)).norm();
                if (t.has_n) {
                    const ns = t.n0.add(t.n1).add(t.n2);
                    n = n.faceForward(ns);
                } else if (self.reverse_orientation) {
                    n = n.neg();
                }
                break :blk DirectionCone.init(n, 1.0);
            },
            .blp => |b| shapes.blpNormalCone(b.p00, b.p10, b.p01, b.p11, if (b.has_n) b.n else null, self.reverse_orientation),
            .disk => |*d| self.diskShape(d).normalBounds(),
            .sphere, .cylinder, .none => DirectionCone.entireSphere(),
        };
    }

    fn intersectTri(self: *const LightShape, t: *const LightShapeTriangle, ray: Ray) LightShapeHit {
        var out = LightShapeHit{};
        const p0 = t.p0;
        const p1 = t.p1;
        const p2 = t.p2;
        const hit = shapes.intersectTriangleRaw(ray, types.inf, p0, p1, p2) orelse return out;
        const b0 = hit.b0;
        const b1 = hit.b1;
        const b2 = hit.b2;
        const t_hit = hit.t;
        if (!(t_hit > 0.0) or !m.cfIsfinite(t_hit)) return out;

        var n = Vec3.directionCross(p1.sub(p0), p2.sub(p0)).norm();
        if (t.has_n) {
            const ns = t.n0.scale(b0).add(t.n1.scale(b1)).add(t.n2.scale(b2));
            n = n.faceForward(ns);
        } else if (self.reverse_orientation) {
            n = n.neg();
        }
        out.p = p0.scale(b0).add(p1.scale(b1)).add(p2.scale(b2));
        out.n = n;
        out.uv = t.uv0.scale(b0).add(t.uv1.scale(b1)).add(t.uv2.scale(b2));
        out.t = t_hit;
        out.hit = true;
        return out;
    }

    fn intersectBlp(self: *const LightShape, b: *const LightShapeBlp, ray: Ray) LightShapeHit {
        var out = LightShapeHit{};
        const hit = shapes.intersectBlpRaw(ray, types.inf, b.p00, b.p10, b.p01, b.p11) orelse return out;
        const best_t = hit.t;
        const best_u = hit.uv.x;
        const best_v = hit.uv.y;

        const pu0 = Vec3.lerp(best_v, b.p00, b.p01);
        const pu1 = Vec3.lerp(best_v, b.p10, b.p11);
        const p = Vec3.lerp(best_u, pu0, pu1);
        const dpdu = pu1.sub(pu0);
        const dpdv = Vec3.lerp(best_u, b.p01, b.p11).sub(Vec3.lerp(best_u, b.p00, b.p10));
        var n = Vec3.cross(dpdu, dpdv).norm();
        if (b.has_n) {
            const ns = Vec3.lerp(best_u, Vec3.lerp(best_v, b.n[0], b.n[2]), Vec3.lerp(best_v, b.n[1], b.n[3]));
            n = n.faceForward(ns);
        } else if (self.reverse_orientation) {
            n = n.neg();
        }
        var st = Vec2.init(best_u, best_v);
        if (b.has_uv) {
            st = Vec2.lerp(best_u, Vec2.lerp(best_v, b.uv[0], b.uv[2]), Vec2.lerp(best_v, b.uv[1], b.uv[3]));
        }
        out.p = p;
        _ = shapes.blpRoundPoint(b.p00, b.p10, b.p01, b.p11, &out.p);
        out.n = n;
        out.uv = st;
        out.t = best_t;
        out.hit = true;
        return out;
    }

    fn intersectSphere(self: *const LightShape, s: *const LightShapeSphere, ray: Ray) LightShapeHit {
        var out = LightShapeHit{};
        const ro = s.render_from_obj.applyInvRay(ray);
        const ox: f64 = @floatCast(ro.o.x);
        const oy: f64 = @floatCast(ro.o.y);
        const oz: f64 = @floatCast(ro.o.z);
        const dx: f64 = @floatCast(ro.d.x);
        const dy: f64 = @floatCast(ro.d.y);
        const dz: f64 = @floatCast(ro.d.z);
        const r: f64 = @floatCast(s.radius);

        const a = dx * dx + dy * dy + dz * dz;
        const b = 2.0 * (dx * ox + dy * oy + dz * oz);
        const c = ox * ox + oy * oy + oz * oz - r * r;
        const disc = b * b - 4.0 * a * c;
        if (disc < 0.0 or a == 0.0) return out;
        const root = m.sqrt(disc);
        const q = if (b < 0.0) (-0.5 * (b - root)) else (-0.5 * (b + root));
        var t0 = q / a;
        var t1 = if (q != 0.0) (c / q) else t0;
        if (t0 > t1) {
            const tmp = t0;
            t0 = t1;
            t1 = tmp;
        }
        if (t1 <= 0.0) return out;

        const cands = [2]f64{ t0, t1 };
        for (cands) |tc| {
            if (tc <= 0.0) continue;
            var ph = Vec3.init(
                @floatCast(ox + tc * dx),
                @floatCast(oy + tc * dy),
                @floatCast(oz + tc * dz),
            );
            const plen = ph.len();
            if (plen > 0.0) ph = ph.scale(s.radius / plen);
            if (ph.x == 0.0 and ph.y == 0.0) ph.x = 1e-5 * s.radius;
            var phi = m.cfAtan2(ph.y, ph.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
            if ((s.zmin > -s.radius and ph.z < s.zmin) or
                (s.zmax < s.radius and ph.z > s.zmax) or
                phi > s.phimax)
            {
                continue;
            }
            var n = s.render_from_obj.applyNormal(ph).norm();
            if (self.reverse_orientation) n = n.neg();
            const theta = m.cfSafeAcos(ph.z / s.radius);
            const v_span = s.theta_zmax - s.theta_zmin;
            out.p = s.render_from_obj.applyPoint(ph);
            out.n = n;
            out.uv = Vec2.init(
                if (s.phimax > 0.0) (phi / s.phimax) else 0.0,
                if (v_span != 0.0) ((theta - s.theta_zmin) / v_span) else 0.0,
            );
            out.t = @floatCast(tc);
            out.hit = true;
            return out;
        }
        return out;
    }

    fn sphereShape(self: *const LightShape, s: *const LightShapeSphere) shapes.Sphere {
        return .{
            .render_from_obj = s.render_from_obj,
            .radius = s.radius,
            .inv_radius = if (s.radius != 0.0) (1.0 / s.radius) else 0.0,
            .z_min = s.zmin,
            .z_max = s.zmax,
            .theta_z_min = s.theta_zmin,
            .theta_z_max = s.theta_zmax,
            .phi_max = s.phimax,
            .reverse_orientation = self.reverse_orientation,
            .is_full_sphere = s.zmin <= -s.radius and s.zmax >= s.radius and s.phimax == 2.0 * types.pi,
        };
    }

    fn diskShape(self: *const LightShape, d: *const LightShapeDisk) shapes.Disk {
        return .{
            .render_from_obj = d.render_from_obj,
            .height = d.height,
            .radius = d.radius,
            .inner_radius = d.inner_radius,
            .phi_max = d.phimax,
            .reverse_orientation = self.reverse_orientation,
        };
    }

    fn intersectDisk(self: *const LightShape, d: *const LightShapeDisk, ray: Ray) LightShapeHit {
        const dsk = self.diskShape(d);
        const h = dsk.intersect(ray, types.inf, null, null, -1, 0) orelse return .{};
        return .{ .p = h.intr.p, .n = h.intr.n, .uv = h.intr.uv, .t = h.t_hit, .hit = true };
    }

    fn intersectCylinder(self: *const LightShape, cyl: *const LightShapeCylinder, ray: Ray) LightShapeHit {
        var out = LightShapeHit{};
        const ro = cyl.render_from_obj.applyInvRay(ray);
        const ox: f64 = @floatCast(ro.o.x);
        const oy: f64 = @floatCast(ro.o.y);
        const oz: f64 = @floatCast(ro.o.z);
        const dx: f64 = @floatCast(ro.d.x);
        const dy: f64 = @floatCast(ro.d.y);
        const dz: f64 = @floatCast(ro.d.z);
        const r: f64 = @floatCast(cyl.radius);

        const a = dx * dx + dy * dy;
        const b = 2.0 * (dx * ox + dy * oy);
        const c = ox * ox + oy * oy - r * r;
        const disc = b * b - 4.0 * a * c;
        if (disc < 0.0 or a == 0.0) return out;
        const root = m.sqrt(disc);
        const q = if (b < 0.0) (-0.5 * (b - root)) else (-0.5 * (b + root));
        var t0 = q / a;
        var t1 = if (q != 0.0) (c / q) else t0;
        if (t0 > t1) {
            const tmp = t0;
            t0 = t1;
            t1 = tmp;
        }
        if (t1 <= 0.0) return out;

        const cands = [2]f64{ t0, t1 };
        for (cands) |tc| {
            if (tc <= 0.0) continue;
            var ph = Vec3.init(
                @floatCast(ox + tc * dx),
                @floatCast(oy + tc * dy),
                @floatCast(oz + tc * dz),
            );
            const hr = m.cfSqrt(ph.x * ph.x + ph.y * ph.y);
            if (hr > 0.0) {
                ph.x *= cyl.radius / hr;
                ph.y *= cyl.radius / hr;
            }
            var phi = m.cfAtan2(ph.y, ph.x);
            if (phi < 0.0) phi += 2.0 * types.pi;
            if (ph.z < cyl.zmin or ph.z > cyl.zmax or phi > cyl.phimax) continue;
            var n = cyl.render_from_obj.applyNormal(Vec3.init(ph.x, ph.y, 0.0)).norm();
            if (self.reverse_orientation) n = n.neg();
            const z_span = cyl.zmax - cyl.zmin;
            out.p = cyl.render_from_obj.applyPoint(ph);
            out.n = n;
            out.uv = Vec2.init(
                if (cyl.phimax > 0.0) (phi / cyl.phimax) else 0.0,
                if (z_span > 0.0) ((ph.z - cyl.zmin) / z_span) else 0.0,
            );
            out.t = @floatCast(tc);
            out.hit = true;
            return out;
        }
        return out;
    }

    fn intersect(self: *const LightShape, ray: Ray) LightShapeHit {
        return switch (self.data) {
            .triangle => |*t| self.intersectTri(t, ray),
            .blp => |*b| self.intersectBlp(b, ray),
            .sphere => |*s| self.intersectSphere(s, ray),
            .disk => |*d| self.intersectDisk(d, ray),
            .cylinder => |*c| self.intersectCylinder(c, ray),
            .none => .{},
        };
    }

    pub fn sampleArea(self: *const LightShape, u: Vec2) LightShapeSample {
        var ss = LightShapeSample{};
        if (self.area <= 0.0) return ss;

        switch (self.data) {
            .triangle => |*t| {
                const bary = samp.sampleUniformTriangle(u);
                shapes.triangleSamplePoint(t.p0, t.p1, t.p2, bary, &ss.p, &ss.p_err);
                var n = Vec3.cross(t.p1.sub(t.p0), t.p2.sub(t.p0)).norm();
                if (t.has_n) {
                    const ns = t.n0.scale(bary.x).add(t.n1.scale(bary.y)).add(t.n2.scale(bary.z));
                    n = n.faceForward(ns);
                } else if (self.reverse_orientation) {
                    n = n.neg();
                }
                ss.n = n;
                ss.uv = t.uv0.scale(bary.x).add(t.uv1.scale(bary.y)).add(t.uv2.scale(bary.z));
                ss.pdf = 1.0 / self.area;
                ss.valid = true;
                return ss;
            },
            .blp => |*b| {
                const p00 = b.p00;
                const p10 = b.p10;
                const p01 = b.p01;
                const p11 = b.p11;
                var pdf_uv: Float = 1.0;
                var uv: Vec2 = undefined;
                if (b.emission_distrib) |dist| {
                    uv = dist.sample(u, &pdf_uv, null);
                } else if (!b.is_rectangle) {
                    const w = [4]Float{
                        Vec3.cross(p10.sub(p00), p01.sub(p00)).len(),
                        Vec3.cross(p10.sub(p00), p11.sub(p10)).len(),
                        Vec3.cross(p01.sub(p00), p11.sub(p01)).len(),
                        Vec3.cross(p11.sub(p10), p11.sub(p01)).len(),
                    };
                    uv = samp.sampleBilinear(u, w);
                    pdf_uv = samp.bilinearPdf(uv, w);
                } else {
                    uv = u;
                }
                const pu0 = Vec3.lerp(uv.y, p00, p01);
                const pu1 = Vec3.lerp(uv.y, p10, p11);
                const p = Vec3.lerp(uv.x, pu0, pu1);
                const dpdu = pu1.sub(pu0);
                const dpdv = Vec3.lerp(uv.x, p01, p11).sub(Vec3.lerp(uv.x, p00, p10));
                const cr = Vec3.cross(dpdu, dpdv);
                const cr_len = cr.len();
                if (cr_len <= 0.0) return ss;

                var n = cr.div(cr_len);
                if (b.has_n) {
                    const ns = Vec3.lerp(uv.x, Vec3.lerp(uv.y, b.n[0], b.n[2]), Vec3.lerp(uv.y, b.n[1], b.n[3]));
                    n = n.faceForward(ns);
                } else if (self.reverse_orientation) {
                    n = n.neg();
                }
                var st = uv;
                if (b.has_uv) {
                    st = Vec2.lerp(uv.x, Vec2.lerp(uv.y, b.uv[0], b.uv[2]), Vec2.lerp(uv.y, b.uv[1], b.uv[3]));
                }
                ss.p = p;
                ss.p_err = shapes.blpRoundPoint(p00, p10, p01, p11, &ss.p);
                ss.n = n;
                ss.uv = st;
                ss.pdf = pdf_uv / cr_len;
                ss.valid = true;
                return ss;
            },
            .sphere => |*s| {
                const sph = self.sphereShape(s);
                return LightShapeSample.fromShape(sph.sample(u));
            },
            .disk => |*d| {
                const dsk = self.diskShape(d);
                return LightShapeSample.fromShape(dsk.sample(u));
            },
            .cylinder => |*c| {
                const cyl = shapes.Cylinder{
                    .render_from_obj = c.render_from_obj,
                    .radius = c.radius,
                    .z_min = c.zmin,
                    .z_max = c.zmax,
                    .phi_max = c.phimax,
                    .reverse_orientation = self.reverse_orientation,
                };
                return LightShapeSample.fromShape(cyl.sample(u));
            },
            .none => return ss,
        }
    }

    pub fn pdfArea(self: *const LightShape, uv_in: Vec2) Float {
        if (self.area <= 0.0) return 0.0;
        if (self.data == .blp) {
            const b = &self.data.blp;
            const p00 = b.p00;
            const p10 = b.p10;
            const p01 = b.p01;
            const p11 = b.p11;
            const uv = if (b.has_uv) invertBilinear2d(uv_in, b.uv) else uv_in;
            const pdf_uv: Float = if (b.emission_distrib) |dist|
                dist.pdf(uv)
            else if (!b.is_rectangle) blk: {
                const w = [4]Float{
                    Vec3.cross(p10.sub(p00), p01.sub(p00)).len(),
                    Vec3.cross(p10.sub(p00), p11.sub(p10)).len(),
                    Vec3.cross(p01.sub(p00), p11.sub(p01)).len(),
                    Vec3.cross(p11.sub(p10), p11.sub(p01)).len(),
                };
                break :blk samp.bilinearPdf(uv, w);
            } else 1.0;
            const pu0 = Vec3.lerp(uv.y, p00, p01);
            const pu1 = Vec3.lerp(uv.y, p10, p11);
            const dpdu = pu1.sub(pu0);
            const dpdv = Vec3.lerp(uv.x, p01, p11).sub(Vec3.lerp(uv.x, p00, p10));
            const cr_len = Vec3.cross(dpdu, dpdv).len();
            return if (cr_len > 0.0) (pdf_uv / cr_len) else 0.0;
        }
        return 1.0 / self.area;
    }

    fn sampleAreaToSolidAngle(self: *const LightShape, ctx: LightSampleContext, u: Vec2) LightShapeSample {
        var ss = self.sampleArea(u);
        if (!ss.valid) return ss;
        var wi = ss.p.sub(ctx.p);
        const d2 = wi.lenSq();
        if (d2 == 0.0) {
            ss.valid = false;
            return ss;
        }
        wi = wi.div(m.cfSqrt(d2));
        ss.pdf = shapes.areaToSolidAnglePdf(ss.pdf, ss.n, wi, d2);
        ss.valid = ss.pdf > 0;
        return ss;
    }

    pub fn sampleFromCtx(self: *const LightShape, ctx: LightSampleContext, u_in: Vec2) LightShapeSample {
        var ss = LightShapeSample{};
        if (self.area <= 0.0) return ss;

        switch (self.data) {
            .triangle => |*t| {
                const p0 = t.p0;
                const p1 = t.p1;
                const p2 = t.p2;
                const d0 = p0.sub(ctx.p);
                const d1 = p1.sub(ctx.p);
                const d2 = p2.sub(ctx.p);
                if (d0.lenSq() == 0.0 or d1.lenSq() == 0.0 or d2.lenSq() == 0.0) {
                    return self.sampleAreaToSolidAngle(ctx, u_in);
                }
                const wi0 = d0.norm();
                const wi1 = d1.norm();
                const wi2 = d2.norm();
                const sa = shapes.sphericalTriangleArea(wi0, wi1, wi2);
                if (sa < tri_min_sph_area or sa > tri_max_sph_area) {
                    return self.sampleAreaToSolidAngle(ctx, u_in);
                }

                const verts = [3]Vec3{ p0, p1, p2 };
                var u = u_in;
                var pdf_val: Float = 1.0;
                if (ctx.ns.lenSq() > 0.0) {
                    pdf_val = shapes.triangleCosineWarp(verts, ctx.p, ctx.ns, &u, true);
                }
                var tri_pdf: Float = 0.0;
                const bary = shapes.sampleSphericalTriangle(verts, ctx.p, u, &tri_pdf);
                if (!(tri_pdf > 0.0)) return ss;
                pdf_val *= tri_pdf;

                shapes.triangleSamplePoint(p0, p1, p2, bary, &ss.p, &ss.p_err);
                var n = Vec3.directionCross(p1.sub(p0), p2.sub(p0)).norm();
                if (t.has_n) {
                    const ns = t.n0.scale(bary.x).add(t.n1.scale(bary.y)).add(t.n2.scale(bary.z));
                    n = n.faceForward(ns);
                } else if (self.reverse_orientation) {
                    n = n.neg();
                }
                ss.n = n;
                ss.uv = t.uv0.scale(bary.x).add(t.uv1.scale(bary.y)).add(t.uv2.scale(bary.z));
                ss.pdf = pdf_val;
                ss.valid = true;
                return ss;
            },
            .blp => |*b| {
                const p00 = b.p00;
                const p10 = b.p10;
                const p01 = b.p01;
                const p11 = b.p11;
                const v00 = p00.sub(ctx.p).norm();
                const v10 = p10.sub(ctx.p).norm();
                const v01 = p01.sub(ctx.p).norm();
                const v11 = p11.sub(ctx.p).norm();
                if (!b.is_rectangle or b.emission_distrib != null or
                    shapes.sphericalQuadArea(v00, v10, v11, v01) <= blp_min_sph_area)
                {
                    return self.sampleAreaToSolidAngle(ctx, u_in);
                }
                var u = u_in;
                var pdf_val: Float = 1.0;
                if (ctx.ns.lenSq() > 0.0) {
                    const w = [4]Float{
                        types.fmax(0.01, Vec3.absDotNormal(v00, ctx.ns)),
                        types.fmax(0.01, Vec3.absDotNormal(v10, ctx.ns)),
                        types.fmax(0.01, Vec3.absDotNormal(v01, ctx.ns)),
                        types.fmax(0.01, Vec3.absDotNormal(v11, ctx.ns)),
                    };
                    u = samp.sampleBilinear(u, w);
                    pdf_val *= samp.bilinearPdf(u, w);
                }
                const eu = p10.sub(p00);
                const ev = p01.sub(p00);
                var quad_pdf: Float = 0.0;
                const p = shapes.sampleSphericalRectangle(ctx.p, p00, eu, ev, u, &quad_pdf);
                pdf_val *= quad_pdf;
                if (!(pdf_val > 0.0) or !m.cfIsfinite(pdf_val)) return ss;

                const uv = Vec2.init(
                    Vec3.dot(p.sub(p00), eu) / eu.lenSq(),
                    Vec3.dot(p.sub(p00), ev) / ev.lenSq(),
                );
                var n = Vec3.cross(eu, ev).norm();
                if (b.has_n) {
                    const ns = Vec3.lerp(uv.x, Vec3.lerp(uv.y, b.n[0], b.n[2]), Vec3.lerp(uv.y, b.n[1], b.n[3]));
                    n = n.faceForward(ns);
                } else if (self.reverse_orientation) {
                    n = n.neg();
                }
                var st = uv;
                if (b.has_uv) {
                    st = Vec2.lerp(uv.x, Vec2.lerp(uv.y, b.uv[0], b.uv[2]), Vec2.lerp(uv.y, b.uv[1], b.uv[3]));
                }
                // v4's spherical rectangle sample has no position interval.
                ss.p = p;
                ss.p_err = Vec3.zero();
                ss.n = n;
                ss.uv = st;
                ss.pdf = pdf_val;
                ss.valid = true;
                return ss;
            },
            .sphere => |*s| {
                const sph = self.sphereShape(s);
                const sc = shapes.ShapeSampleContext{
                    .p = ctx.p,
                    .p_err = ctx.p_err,
                    .n = ctx.n,
                    .ns = ctx.ns,
                    .time = ctx.time,
                };
                return LightShapeSample.fromShape(sph.sampleFromCtx(&sc, u_in));
            },
            .disk, .cylinder => return self.sampleAreaToSolidAngle(ctx, u_in),
            .none => return ss,
        }
    }

    pub fn pdfFromCtx(self: *const LightShape, ctx: LightSampleContext, wi: Vec3) Float {
        if (self.area <= 0.0) return 0.0;

        switch (self.data) {
            .triangle => |*t| {
                const p0 = t.p0;
                const p1 = t.p1;
                const p2 = t.p2;
                const wi0 = p0.sub(ctx.p).norm();
                const wi1 = p1.sub(ctx.p).norm();
                const wi2 = p2.sub(ctx.p).norm();
                const sa = shapes.sphericalTriangleArea(wi0, wi1, wi2);
                if (sa < tri_min_sph_area or sa > tri_max_sph_area) {
                    const hit = self.intersectTri(t, ctx.spawnRay(wi));
                    if (!hit.hit) return 0.0;
                    return shapes.areaToSolidAnglePdf(1.0 / self.area, hit.n, wi, Vec3.distSq(ctx.p, hit.p));
                }
                var pdf_val = 1.0 / sa;
                if (ctx.ns.lenSq() > 0.0) {
                    const verts = [3]Vec3{ p0, p1, p2 };
                    var u = shapes.invertSphericalTriangleSample(verts, ctx.p, wi);
                    pdf_val *= shapes.triangleCosineWarp(verts, ctx.p, ctx.ns, &u, false);
                }
                return if (m.cfIsfinite(pdf_val)) pdf_val else 0.0;
            },
            .blp => |*b| {
                const hit = self.intersectBlp(b, ctx.spawnRay(wi));
                if (!hit.hit) return 0.0;
                const p00 = b.p00;
                const p10 = b.p10;
                const p01 = b.p01;
                const p11 = b.p11;
                const v00 = p00.sub(ctx.p).norm();
                const v10 = p10.sub(ctx.p).norm();
                const v01 = p01.sub(ctx.p).norm();
                const v11 = p11.sub(ctx.p).norm();
                const sa = shapes.sphericalQuadArea(v00, v10, v11, v01);
                if (!b.is_rectangle or b.emission_distrib != null or sa <= blp_min_sph_area) {
                    const cos_l = Vec3.absDotNormal(wi, hit.n);
                    if (cos_l == 0.0) return 0.0;
                    const pdf_val = self.pdfArea(hit.uv) * (Vec3.distSq(ctx.p, hit.p) / cos_l);
                    return if (m.cfIsfinite(pdf_val)) pdf_val else 0.0;
                }
                var pdf_val = 1.0 / sa;
                if (ctx.ns.lenSq() > 0.0) {
                    const w = [4]Float{
                        types.fmax(0.01, Vec3.absDotNormal(v00, ctx.ns)),
                        types.fmax(0.01, Vec3.absDotNormal(v10, ctx.ns)),
                        types.fmax(0.01, Vec3.absDotNormal(v01, ctx.ns)),
                        types.fmax(0.01, Vec3.absDotNormal(v11, ctx.ns)),
                    };
                    const u = shapes.invertSphericalRectangleSample(ctx.p, p00, p10.sub(p00), p01.sub(p00), hit.p);
                    pdf_val *= samp.bilinearPdf(u, w);
                }
                return if (m.cfIsfinite(pdf_val)) pdf_val else 0.0;
            },
            .sphere => |*s| {
                const sph = self.sphereShape(s);
                if (!sph.is_full_sphere) {
                    const sc = shapes.ShapeSampleContext{
                        .p = ctx.p,
                        .p_err = ctx.p_err,
                        .n = ctx.n,
                        .ns = ctx.ns,
                        .time = ctx.time,
                    };
                    return sph.pdfFromCtx(&sc, wi);
                }
                const r = s.radius;
                const pc = s.render_from_obj.applyPoint(Vec3.zero());
                const p_org = if (ctx.n.lenSq() > 0.0)
                    vm.offsetRayOrigin(ctx.p, ctx.p_err, ctx.n, pc.sub(ctx.p))
                else
                    ctx.p;
                if (Vec3.distSq(p_org, pc) <= r * r) {
                    const hit = self.intersectSphere(s, ctx.spawnRay(wi));
                    if (!hit.hit) return 0.0;
                    return shapes.areaToSolidAnglePdf(1.0 / self.area, hit.n, wi, Vec3.distSq(ctx.p, hit.p));
                }
                // Outside sphere: general cone solid-angle PDF (matches v4 Sphere::PDF).
                const sin2_theta_max = (r * r) / Vec3.distSq(ctx.p, pc);
                const cos_theta_max = m.cfSafeSqrt(1.0 - sin2_theta_max);
                var one_minus_cos = 1.0 - cos_theta_max;
                if (sin2_theta_max < 0.00068523) one_minus_cos = sin2_theta_max * 0.5;
                return if (one_minus_cos > 0.0) (1.0 / (2.0 * types.pi * one_minus_cos)) else 0.0;
            },
            .disk, .cylinder => {
                const hit = self.intersect(ctx.spawnRay(wi));
                if (!hit.hit) return 0.0;
                return shapes.areaToSolidAnglePdf(1.0 / self.area, hit.n, wi, Vec3.distSq(ctx.p, hit.p));
            },
            .none => return 0.0,
        }
    }
};

// ============================================================================
// 4. Unified Light Context, Samples, Bounds & CompactLightBounds
// ============================================================================

pub const LightType = enum(u8) {
    delta_position = 0,
    delta_direction,
    area,
    infinite,

    pub inline fn isDelta(self: LightType) bool {
        return self == .delta_position or self == .delta_direction;
    }
};

pub const LightKind = enum(u8) {
    point = 0,
    distant,
    spot,
    projection,
    goniometric,
    uniform_infinite,
    image_infinite,
    portal_image_infinite,
    diffuse_area,
};

pub const LightSampleContext = struct {
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    n: Vec3 = .{},
    ns: Vec3 = .{},
    time: Float = 0.0,

    // OffsetRayOrigin returns a point, not the original surface interval.
    pub inline fn offset(self: *LightSampleContext, w: Vec3) void {
        self.p = vm.offsetRayOrigin(self.p, self.p_err, self.n, w);
        self.p_err = Vec3.zero();
    }

    pub inline fn fromSi(si: *const SurfaceInteraction) LightSampleContext {
        return .{ .p = si.p, .p_err = si.p_err, .n = si.n, .ns = si.shading.n, .time = si.time };
    }

    pub inline fn point(p: Vec3, time: Float) LightSampleContext {
        return .{ .p = p, .time = time };
    }

    pub inline fn surface(p: Vec3, p_err: Vec3, n: Vec3, ns: Vec3, time: Float) LightSampleContext {
        return .{ .p = p, .p_err = p_err, .n = n, .ns = ns, .time = time };
    }

    pub inline fn spawnRay(self: LightSampleContext, wi: Vec3) Ray {
        const o = if (self.n.lenSq() > 0.0)
            vm.offsetRayOrigin(self.p, self.p_err, self.n, wi)
        else
            self.p;
        return Ray.init(o, wi, self.time, -1);
    }
};

pub const LightLiSample = struct {
    L: SampledSpectrum = spec.specZero(),
    wi: Vec3 = .{},
    pdf: Float = 0.0,
    p_light: Vec3 = .{},
    p_light_err: Vec3 = .{},
    n_light: Vec3 = .{},
    uv_light: Vec2 = .{},
    medium_id: i32 = -1,
    is_delta: bool = false,
    valid: bool = false,
};

pub const LightLeSample = struct {
    L: SampledSpectrum = spec.specZero(),
    ray: Ray = .{},
    p_light: Vec3 = .{},
    p_light_err: Vec3 = .{},
    n_light: Vec3 = .{},
    uv_light: Vec2 = .{},
    has_surface_normal: bool = false,
    pdf_pos: Float = 0.0,
    pdf_dir: Float = 0.0,
    valid: bool = false,
};

pub const LightPdfLe = struct {
    pdf_pos: Float = 0.0,
    pdf_dir: Float = 0.0,
};

pub const SampledLight = struct {
    light_idx: i32 = -1,
    pmf: Float = 0.0,
};

inline fn cosSubClamped(sin_a: Float, cos_a: Float, sin_b: Float, cos_b: Float) Float {
    if (cos_a > cos_b) return 1.0;
    return cos_a * cos_b + sin_a * sin_b;
}

inline fn sinSubClamped(sin_a: Float, cos_a: Float, sin_b: Float, cos_b: Float) Float {
    if (cos_a > cos_b) return 0.0;
    return sin_a * cos_b - cos_a * sin_b;
}

// A medium has no normal. Squaring a small nonzero normal can underflow.
inline fn lightHasReceiverNormal(n: Vec3) bool {
    return n.x != 0 or n.y != 0 or n.z != 0;
}

fn evalLightBoundsImportance(
    b: Bounds3,
    w: Vec3,
    phi: Float,
    cos_theta_o: Float,
    cos_theta_e: Float,
    two_sided: bool,
    p: Vec3,
    n: Vec3,
) Float {
    if (!(phi > 0.0)) return 0.0;
    const pc = b.pmin.add(b.pmax).scale(0.5);
    const diff = p.sub(pc);
    const raw_d2 = diff.lenSq();
    var d2 = types.fmax(raw_d2, b.diagonal().len() * 0.5);
    if (d2 == 0.0) d2 = 1e-12;

    const wi = if (raw_d2 > 0.0) diff.div(m.cfSqrt(raw_d2)) else Vec3.zero();
    var cos_theta_w = Vec3.dot(w, wi);
    if (two_sided) cos_theta_w = m.cfFabs(cos_theta_w);
    const sin_theta_w = m.cfSafeSqrt(1.0 - cos_theta_w * cos_theta_w);

    const cos_theta_b = boundSubtendedDirections(b, p).cos_theta;
    const sin_theta_b = m.cfSafeSqrt(1.0 - cos_theta_b * cos_theta_b);

    const sin_theta_o = m.cfSafeSqrt(1.0 - cos_theta_o * cos_theta_o);
    const cos_theta_x = cosSubClamped(sin_theta_w, cos_theta_w, sin_theta_o, cos_theta_o);
    const sin_theta_x = sinSubClamped(sin_theta_w, cos_theta_w, sin_theta_o, cos_theta_o);
    const cos_thetap = cosSubClamped(sin_theta_x, cos_theta_x, sin_theta_b, cos_theta_b);
    if (cos_thetap <= cos_theta_e) return 0.0;

    var imp = types.fmin(phi * cos_thetap / d2, types.float_max);
    if (lightHasReceiverNormal(n)) {
        const cos_theta_i = Vec3.absDotNormal(wi, n);
        const sin_theta_i = m.cfSafeSqrt(1.0 - cos_theta_i * cos_theta_i);
        const cos_thetap_i = cosSubClamped(sin_theta_i, cos_theta_i, sin_theta_b, cos_theta_b);
        imp *= cos_thetap_i;
    }
    return types.fmax(imp, 0.0);
}

pub const LightBounds = struct {
    bounds: Bounds3 = Bounds3.empty(),
    w: Vec3 = .{ .x = 0.0, .y = 0.0, .z = 1.0 },
    phi: Float = 0.0,
    cos_theta_o: Float = 1.0,
    cos_theta_e: Float = 0.0,
    two_sided: bool = false,

    pub inline fn empty() LightBounds {
        return .{};
    }

    pub inline fn init(
        b: Bounds3,
        w: Vec3,
        phi: Float,
        cos_theta_o: Float,
        cos_theta_e: Float,
        two_sided: bool,
    ) LightBounds {
        return .{
            .bounds = b,
            .w = w.norm(),
            .phi = phi,
            .cos_theta_o = cos_theta_o,
            .cos_theta_e = cos_theta_e,
            .two_sided = two_sided,
        };
    }

    pub fn unionBounds(a: LightBounds, b: LightBounds) LightBounds {
        if (a.phi == 0.0) return b;
        if (b.phi == 0.0) return a;
        const cone = DirectionCone.unionCone(
            DirectionCone.init(a.w, a.cos_theta_o),
            DirectionCone.init(b.w, b.cos_theta_o),
        );
        return LightBounds.init(
            Bounds3.unionBox(a.bounds, b.bounds),
            cone.w,
            a.phi + b.phi,
            cone.cos_theta,
            types.fmin(a.cos_theta_e, b.cos_theta_e),
            a.two_sided or b.two_sided,
        );
    }

    pub inline fn centroid(self: *const LightBounds) Vec3 {
        return self.bounds.pmin.add(self.bounds.pmax).scale(0.5);
    }

    pub fn importance(self: *const LightBounds, p: Vec3, n: Vec3) Float {
        return evalLightBoundsImportance(
            self.bounds,
            self.w,
            self.phi,
            self.cos_theta_o,
            self.cos_theta_e,
            self.two_sided,
            p,
            n,
        );
    }
};

pub const CompactLightBoundsFlags = packed struct(u32) {
    q_cos_theta_o: u15 = 0,
    q_cos_theta_e: u15 = 0,
    two_sided: u1 = 0,
    _pad: u1 = 0,
};

inline fn clbDecodeCos(q: u15) Float {
    return 2.0 * (@as(f32, @floatFromInt(q)) / 32767.0) - 1.0;
}

inline fn clbQuantizeCos(c_in: Float) u15 {
    const c = types.fclamp(c_in, -1.0, 1.0);
    const q = m.cfFloor(32767.0 * ((c + 1.0) * 0.5));
    return @intCast(std.math.clamp(@as(i32, @intFromFloat(q)), 0, 32767));
}

inline fn clbQuantizeBound(c: Float, mn: Float, mx: Float) Float {
    if (mn == mx) return 0.0;
    return 65535.0 * types.fclamp((c - mn) / (mx - mn), 0.0, 1.0);
}

/// Exact pbrt-v4 24-byte (in FP32) CompactLightBounds (quantized box, direction, cosines).
pub const CompactLightBounds = extern struct {
    w: OctahedralVector = .{},
    phi: Float = 0.0,
    flags: CompactLightBoundsFlags = .{},
    qb: [2][3]u16 = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 } },

    pub fn init(lb: *const LightBounds, allb: Bounds3) CompactLightBounds {
        var cb = CompactLightBounds{
            .w = OctahedralVector.encode(lb.w.norm()),
            .phi = lb.phi,
            .flags = .{
                .q_cos_theta_o = clbQuantizeCos(lb.cos_theta_o),
                .q_cos_theta_e = clbQuantizeCos(lb.cos_theta_e),
                .two_sided = if (lb.two_sided) 1 else 0,
            },
        };
        const lo = [3]Float{ lb.bounds.pmin.x, lb.bounds.pmin.y, lb.bounds.pmin.z };
        const hi = [3]Float{ lb.bounds.pmax.x, lb.bounds.pmax.y, lb.bounds.pmax.z };
        const alo = [3]Float{ allb.pmin.x, allb.pmin.y, allb.pmin.z };
        const ahi = [3]Float{ allb.pmax.x, allb.pmax.y, allb.pmax.z };
        for (0..3) |c| {
            cb.qb[0][c] = @intCast(std.math.clamp(@as(i32, @intFromFloat(m.cfFloor(clbQuantizeBound(lo[c], alo[c], ahi[c])))), 0, 65535));
            cb.qb[1][c] = @intCast(std.math.clamp(@as(i32, @intFromFloat(m.cfCeil(clbQuantizeBound(hi[c], alo[c], ahi[c])))), 0, 65535));
        }
        return cb;
    }

    /// v4 decodes both endpoints in world space, then averages. A center in
    /// half-grid units is not equivalent after Float rounding at large offsets.
    pub inline fn bounds(cb: *const CompactLightBounds, allb: Bounds3) Bounds3 {
        return .{
            .pmin = Vec3.init(
                types.flerp(decodeBoundCoord(cb.qb[0][0]), allb.pmin.x, allb.pmax.x),
                types.flerp(decodeBoundCoord(cb.qb[0][1]), allb.pmin.y, allb.pmax.y),
                types.flerp(decodeBoundCoord(cb.qb[0][2]), allb.pmin.z, allb.pmax.z),
            ),
            .pmax = Vec3.init(
                types.flerp(decodeBoundCoord(cb.qb[1][0]), allb.pmin.x, allb.pmax.x),
                types.flerp(decodeBoundCoord(cb.qb[1][1]), allb.pmin.y, allb.pmax.y),
                types.flerp(decodeBoundCoord(cb.qb[1][2]), allb.pmin.z, allb.pmax.z),
            ),
        };
    }

    pub inline fn importance(cb: *const CompactLightBounds, p: Vec3, n: Vec3, allb: Bounds3) Float {
        const b = cb.bounds(allb);
        const cos_o = clbDecodeCos(cb.flags.q_cos_theta_o);
        const cos_e = clbDecodeCos(cb.flags.q_cos_theta_e);
        const w = cb.w.decode();
        return evalLightBoundsImportance(b, w, cb.phi, cos_o, cos_e, cb.flags.two_sided != 0, p, n);
    }
};

pub const LightBVHNodeFlags = packed struct(u32) {
    child_or_light_index: u31 = 0,
    is_leaf: u1 = 0,
};

pub const LightBVHNode = extern struct {
    light_bounds: CompactLightBounds align(32) = .{},
    node_flags: LightBVHNodeFlags = .{},
    sibling_index: u32 = 0,
};

comptime {
    if (!types.float_as_double) {
        if (@sizeOf(CompactLightBounds) != 24) @compileError("CompactLightBounds must be 24 bytes in FP32");
        if (@sizeOf(LightBVHNode) != 32) @compileError("LightBVHNode must be 32 bytes in FP32");
    }
}

pub const LightPair = @Vector(2, Float);

pub const LightSiblingPair = struct {
    cx: LightPair = @splat(0.0),
    cy: LightPair = @splat(0.0),
    cz: LightPair = @splat(0.0),
    rad2: LightPair = @splat(0.0),
    radius: LightPair = @splat(0.0),
    wx: LightPair = @splat(0.0),
    wy: LightPair = @splat(0.0),
    wz: LightPair = @splat(0.0),
    cos_o: LightPair = @splat(0.0),
    sin_o: LightPair = @splat(0.0),
    cos_e: LightPair = @splat(0.0),
    phi: LightPair = @splat(0.0),
    two_sided: LightPair = @splat(0.0),
};

/// 2-wide SIMD sibling importance evaluation shared by LightBVH Sample and PMF,
/// including emission cone, subtended angle, two-sided emission, inside-sphere,
/// and receiving-normal tests.
inline fn clbImportance2(s: *const LightSiblingPair, p: Vec3, n: Vec3, has_normal: bool) LightPair {
    const zero: LightPair = @splat(0.0);
    const one: LightPair = @splat(1.0);
    var x = @as(LightPair, @splat(p.x)) - s.cx;
    var y = @as(LightPair, @splat(p.y)) - s.cy;
    var z = @as(LightPair, @splat(p.z)) - s.cz;
    const d2 = x * x + y * y + z * z;
    const safe = @select(Float, d2 > zero, d2, one);
    const dist = @sqrt(safe);
    x /= dist;
    y /= dist;
    z /= dist;
    var cw = s.wx * x + s.wy * y + s.wz * z;
    cw = @select(Float, s.two_sided > zero, @abs(cw), cw);
    const sin2 = s.rad2 / safe;
    const sw2 = one - cw * cw;
    const sq = Float4{ sw2[0], sw2[1], 1.0 - sin2[0], 1.0 - sin2[1] };
    const rt = @sqrt(@max(sq, @as(Float4, @splat(0.0))));
    const sw = LightPair{ rt[0], rt[1] };
    const rt_zw = LightPair{ rt[2], rt[3] };
    const cb = @select(Float, d2 < s.rad2, -one, rt_zw);
    const sb = @sqrt(@max(one - cb * cb, zero));
    const cx = @select(Float, cw > s.cos_o, one, cw * s.cos_o + sw * s.sin_o);
    const sx = @select(Float, cw > s.cos_o, zero, sw * s.cos_o - cw * s.sin_o);
    const cp = @select(Float, cx > cb, one, cx * cb + sx * sb);
    var cpi = one;
    if (has_normal) {
        // Receiver normals use the compensated dot product, unlike vector axes.
        const ci = LightPair{
            Vec3.init(x[0], y[0], z[0]).absDotNormal(n),
            Vec3.init(x[1], y[1], z[1]).absDotNormal(n),
        };
        const si = @sqrt(@max(one - ci * ci, zero));
        cpi = @select(Float, ci > cb, one, ci * cb + si * sb);
    }
    const emit_mask = (s.phi > zero) & (cp > s.cos_e) & (cp > zero);
    const num = @select(Float, emit_mask, s.phi * cp, zero);
    var denom = @max(d2, s.radius);
    // Only the singular zero-extent, coincident case lacks a direction.
    denom = @select(Float, denom > zero, denom, @as(LightPair, @splat(1e-12)));
    const quotient = @min(num / denom, @as(LightPair, @splat(types.float_max)));
    const imp = quotient * cpi;
    return @select(Float, imp > zero, imp, zero);
}

// ============================================================================
// 5. Common Light Helpers
// ============================================================================

/// CPU v4 rounds wi * (2 * sceneRadius) before adding the reference.
inline fn infiniteLightPoint(ref: Vec3, wi: Vec3, scene_radius: Float) Vec3 {
    const r2 = 2.0 * scene_radius;
    return ref.add(wi.scale(r2));
}

/// LightBase::LookupSpectrum samples fixed emitters at every integer nm.
/// MaxValue on the source spectrum can overestimate that maximum (e.g. a
/// blackbody peaking outside the visible range, or separated RGB/D65 peaks).
fn lightEmissionPeak(sp: *const SpecParam) Float {
    if (sp.kind == .constant or sp.kind == .dense) return sp.maxValue();
    var peak: Float = 0.0;
    for (0..spec.n_cie_samples) |k| {
        peak = types.fmax(peak, sp.eval(spec.lambda_min + @as(Float, @floatFromInt(k))));
    }
    return peak;
}

inline fn computeSceneSphere(scene_bounds: Bounds3) BoundingSphere {
    const bs = bounds3BoundingSphere(scene_bounds);
    if (!(bs.radius > 0.0) or !m.cfIsfinite(bs.radius)) {
        return .{ .center = Vec3.zero(), .radius = 1.0 };
    }
    return bs;
}

// ============================================================================
// 6. All 9 pbrt-v4 Light Types
// ============================================================================

pub const PointLight = struct {
    render_from_light: Transform = Transform.identity(),
    I: SpecParam = SpecParam.constant(1.0),
    scale: Float = 1.0,
    medium_id: i32 = -1,

    pub fn init(render_from_light: Transform, I_in: SpecParam, scale: Float, medium_id: i32) PointLight {
        var I = I_in;
        I.bake();
        return .{
            .render_from_light = render_from_light,
            .I = I,
            .scale = scale,
            .medium_id = medium_id,
        };
    }

    pub fn deinit(self: *PointLight, allocator: std.mem.Allocator) void {
        self.I.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const PointLight) LightType {
        return .delta_position;
    }

    pub fn sampleLi(self: *const PointLight, ctx: LightSampleContext, swl: *const SampledWavelengths) LightLiSample {
        var out = LightLiSample{ .medium_id = self.medium_id, .is_delta = true };
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const d = p.sub(ctx.p);
        const d2 = d.lenSq();
        if (d2 == 0.0) return out;
        out.wi = d.div(m.cfSqrt(d2));
        out.L = spec.specSplat(self.scale) * self.I.sampleTabulated(swl) / spec.specSplat(d2);
        out.pdf = 1.0;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    pub fn sampleLe(self: *const PointLight, u_pos: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const w = samp.sampleUniformSphere(u_pos);
        return .{
            .L = spec.specSplat(self.scale) * self.I.sampleTabulated(swl),
            .ray = Ray.init(p, w, time, self.medium_id),
            .p_light = p,
            .pdf_pos = 1.0,
            .pdf_dir = samp.uniformSpherePdf(),
            .valid = true,
        };
    }

    pub inline fn pdfLeInf(_: *const PointLight) LightPdfLe {
        return .{ .pdf_pos = 0.0, .pdf_dir = samp.uniformSpherePdf() };
    }

    pub fn phi(self: *const PointLight, swl: *const SampledWavelengths) SampledSpectrum {
        return spec.specSplat(4.0 * types.pi * self.scale) * self.I.sampleTabulated(swl);
    }

    pub fn bounds(self: *const PointLight) LightBounds {
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const p_phi = 4.0 * types.pi * self.scale * lightEmissionPeak(&self.I);
        return LightBounds.init(Bounds3{ .pmin = p, .pmax = p }, Vec3.init(0.0, 0.0, 1.0), p_phi, -1.0, m.cfCos(types.pi_over_2), false);
    }
};

pub const DistantLight = struct {
    render_from_light: Transform = Transform.identity(),
    L_emit: SpecParam = SpecParam.constant(1.0),
    scale: Float = 1.0,
    scene_center: Vec3 = Vec3.zero(),
    scene_radius: Float = 1.0,

    pub fn init(render_from_light: Transform, L_in: SpecParam, scale: Float) DistantLight {
        var L_emit = L_in;
        L_emit.bake();
        return .{
            .render_from_light = render_from_light,
            .L_emit = L_emit,
            .scale = scale,
            .scene_center = Vec3.zero(),
            .scene_radius = 1.0,
        };
    }

    pub fn deinit(self: *DistantLight, allocator: std.mem.Allocator) void {
        self.L_emit.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const DistantLight) LightType {
        return .delta_direction;
    }

    pub fn preprocess(self: *DistantLight, scene_bounds: Bounds3) void {
        const bs = computeSceneSphere(scene_bounds);
        self.scene_center = bs.center;
        self.scene_radius = bs.radius;
    }

    pub fn sampleLi(self: *const DistantLight, ctx: LightSampleContext, swl: *const SampledWavelengths) LightLiSample {
        const wi = self.render_from_light.applyVec(Vec3.init(0.0, 0.0, 1.0)).norm();
        return .{
            .L = spec.specSplat(self.scale) * self.L_emit.sampleTabulated(swl),
            .wi = wi,
            .pdf = 1.0,
            .p_light = infiniteLightPoint(ctx.p, wi, self.scene_radius),
            .medium_id = -1,
            .is_delta = true,
            .valid = true,
        };
    }

    pub fn sampleLe(self: *const DistantLight, u_pos: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        const w = self.render_from_light.applyVec(Vec3.init(0.0, 0.0, 1.0)).norm();
        const wf = Frame.fromZ(w);
        const cd = samp.sampleUniformDiskConcentric(u_pos);
        const p_disk = self.scene_center.add(wf.fromLocal(Vec3.init(cd.x, cd.y, 0.0)).scale(self.scene_radius));
        const ro = p_disk.add(w.scale(self.scene_radius));
        return .{
            .L = spec.specSplat(self.scale) * self.L_emit.sampleTabulated(swl),
            .ray = Ray.init(ro, w.neg(), time, -1),
            .p_light = ro,
            .pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius)),
            .pdf_dir = 1.0,
            .valid = true,
        };
    }

    pub inline fn pdfLeInf(self: *const DistantLight) LightPdfLe {
        // CPU DistantLight::PDF_Le multiplies left to right even though SampleLe squares the radius first.
        return .{
            .pdf_pos = 1.0 / (types.pi * self.scene_radius * self.scene_radius),
            .pdf_dir = 0.0,
        };
    }

    pub fn phi(self: *const DistantLight, swl: *const SampledWavelengths) SampledSpectrum {
        return self.L_emit.sampleTabulated(swl) * spec.specSplat(self.scale) *
            spec.specSplat(types.pi) * spec.specSplat(self.scene_radius * self.scene_radius);
    }
};

pub const SpotLight = struct {
    render_from_light: Transform = Transform.identity(),
    I: SpecParam = SpecParam.constant(1.0),
    scale: Float = 1.0,
    cos_total_width: Float = 0.8660254,
    cos_falloff_start: Float = 0.9063078,
    medium_id: i32 = -1,

    pub fn init(
        render_from_light: Transform,
        I_in: SpecParam,
        scale: Float,
        total_width_deg: Float,
        falloff_start_deg_in: Float,
        medium_id: i32,
    ) SpotLight {
        var I = I_in;
        I.bake();
        const falloff_start_deg = if (falloff_start_deg_in > total_width_deg) total_width_deg else falloff_start_deg_in;
        return .{
            .render_from_light = render_from_light,
            .I = I,
            .scale = scale,
            .cos_total_width = m.cfCos(vm.radians(total_width_deg)),
            .cos_falloff_start = m.cfCos(vm.radians(falloff_start_deg)),
            .medium_id = medium_id,
        };
    }

    pub fn deinit(self: *SpotLight, allocator: std.mem.Allocator) void {
        self.I.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const SpotLight) LightType {
        return .delta_position;
    }

    pub fn evalI(self: *const SpotLight, w: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
        const falloff = smoothStep(w.z, self.cos_total_width, self.cos_falloff_start);
        if (falloff <= 0.0) return spec.specZero();
        return spec.specSplat(falloff * self.scale) * self.I.sampleTabulated(swl);
    }

    pub fn sampleLi(self: *const SpotLight, ctx: LightSampleContext, swl: *const SampledWavelengths) LightLiSample {
        var out = LightLiSample{ .medium_id = self.medium_id, .is_delta = true };
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const d = p.sub(ctx.p);
        const d2 = d.lenSq();
        if (d2 == 0.0) return out;
        const wi = d.div(m.cfSqrt(d2));
        const wl = self.render_from_light.applyInvVec(wi.neg()).norm();
        const Li = self.evalI(wl, swl) / spec.specSplat(d2);
        if (spec.specIsZero(Li)) return out;
        out.L = Li;
        out.wi = wi;
        out.pdf = 1.0;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    pub fn sampleLe(self: *const SpotLight, u_pos: Vec2, u_dir: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        var out = LightLeSample{};
        const p_sec = [2]Float{
            1.0 - self.cos_falloff_start,
            (self.cos_falloff_start - self.cos_total_width) * 0.5,
        };
        var sec_pdf: Float = 0.0;
        const sec = samp.sampleDiscrete(&p_sec, u_dir.x, &sec_pdf, null) orelse return out;
        if (sec_pdf <= 0.0) return out;

        var wl: Vec3 = undefined;
        var pdf_dir: Float = 0.0;
        if (sec == 0) {
            wl = samp.sampleUniformCone(u_pos, self.cos_falloff_start);
            pdf_dir = samp.uniformConePdf(self.cos_falloff_start) * sec_pdf;
        } else {
            const ct = sampleSmoothStep(u_pos.x, self.cos_total_width, self.cos_falloff_start);
            const st = m.cfSafeSqrt(1.0 - ct * ct);
            const phi_a = u_pos.y * 2.0 * types.pi;
            wl = vm.sphericalDirection(st, ct, phi_a);
            pdf_dir = smoothStepPdf(ct, self.cos_total_width, self.cos_falloff_start) *
                sec_pdf / (2.0 * types.pi);
        }
        if (!(pdf_dir > 0.0)) return out;
        const r_local = Ray.init(Vec3.zero(), wl, time, self.medium_id);
        const r_world = self.render_from_light.applyRay(r_local);
        out.L = self.evalI(wl, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = 1.0;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    pub fn pdfLeInf(self: *const SpotLight, ray: Ray) LightPdfLe {
        const p = [2]Float{
            1.0 - self.cos_falloff_start,
            (self.cos_falloff_start - self.cos_total_width) * 0.5,
        };
        const psum = p[0] + p[1];
        const ct = self.render_from_light.applyInvVec(ray.d).z;
        var pdir: Float = 0.0;
        if (psum > 0.0) {
            if (ct >= self.cos_falloff_start) {
                pdir = samp.uniformConePdf(self.cos_falloff_start) * p[0] / psum;
            } else {
                pdir = smoothStepPdf(ct, self.cos_total_width, self.cos_falloff_start) *
                    p[1] / (psum * (2.0 * types.pi));
            }
        }
        return .{ .pdf_pos = 0.0, .pdf_dir = pdir };
    }

    pub fn phi(self: *const SpotLight, swl: *const SampledWavelengths) SampledSpectrum {
        const k = (1.0 - self.cos_falloff_start) + (self.cos_falloff_start - self.cos_total_width) * 0.5;
        return self.I.sampleTabulated(swl) * spec.specSplat(self.scale) *
            spec.specSplat(2.0) * spec.specSplat(types.pi) * spec.specSplat(k);
    }

    pub fn bounds(self: *const SpotLight) LightBounds {
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const w = self.render_from_light.applyVec(Vec3.init(0.0, 0.0, 1.0)).norm();
        const p_phi = self.scale * lightEmissionPeak(&self.I) * 4.0 * types.pi;
        var cos_e = m.cfCos(m.cfSafeAcos(self.cos_total_width) - m.cfSafeAcos(self.cos_falloff_start));
        if (cos_e == 1.0 and self.cos_total_width != self.cos_falloff_start) {
            cos_e = 0.999;
        }
        return LightBounds.init(Bounds3{ .pmin = p, .pmax = p }, w, p_phi, self.cos_falloff_start, cos_e, false);
    }
};

pub const ProjectionLight = struct {
    render_from_light: Transform = Transform.identity(),
    image: Image = .{},
    owns_image: bool = false,
    image_cs: *const RGBColorSpace = undefined,
    scale: Float = 1.0,
    medium_id: i32 = -1,
    fov: Float = 90.0,
    hither: Float = @as(f32, 1e-3),
    area: Float = 0.0,
    screen_bounds: Bounds2 = Bounds2.empty(),
    screen_from_light: Transform = Transform.identity(),
    light_from_screen: Transform = Transform.identity(),
    distrib: PiecewiseConstant2D = .{},

    inline fn jacobian(sb: Bounds2, lfs: *const Transform, x: usize, y: usize, w: usize, h: usize) Float {
        // The reference forms these raster fractions in float, even in FP64.
        const ps = sb.lerp(Vec2.init(
            (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(w)),
            (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(h)),
        ));
        const wl = lfs.applyPoint(Vec3.init(ps.x, ps.y, 0)).norm();
        return wl.z * wl.z * wl.z;
    }

    pub fn power(self: *const ProjectionLight) Float {
        const w: usize = @intCast(self.image.width);
        const h: usize = @intCast(self.image.height);
        var sum: Float = 0;
        for (0..h) |y| {
            for (0..w) |x| {
                const p = y * w + x;
                const dwdA = jacobian(self.screen_bounds, &self.light_from_screen, x, y, w, h);
                if (self.image.n_channels < 3) {
                    sum += lightImageChannel(&self.image, p, 0) * dwdA;
                } else {
                    for (0..3) |c| sum += lightImageChannel(&self.image, p, c) * self.image_cs.xyz_from_rgb.m[1][c] * dwdA;
                }
            }
        }
        return self.area * sum / @as(Float, @floatFromInt(w * h));
    }

    pub fn init(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        image: Image,
        owns_image: bool,
        cs: ?*const RGBColorSpace,
        scale: Float,
        fov_deg: Float,
        medium_id: i32,
    ) Error!ProjectionLight {
        if (image.width <= 0 or image.height <= 0 or (image.pixels_f32 == null and image.pixels_u8 == null)) {
            return error.InvalidImage;
        }
        const image_cs = cs orelse spec.getColorSpace(.srgb);
        const hither: Float = @as(f32, 1e-3);
        const aspect: Float = @as(Float, @floatFromInt(image.width)) / @as(Float, @floatFromInt(image.height));
        const screen_bounds: Bounds2 = if (aspect > 1.0)
            .{ .pmin = Vec2.init(-aspect, -1.0), .pmax = Vec2.init(aspect, 1.0) }
        else
            .{ .pmin = Vec2.init(-1.0, -1.0 / aspect), .pmax = Vec2.init(1.0, 1.0 / aspect) };
        const screen_from_light = Transform.perspective(fov_deg, hither, @as(f32, 1e30));
        const light_from_screen = screen_from_light.invert();
        const opposite = m.cfTan(vm.radians(fov_deg) * 0.5);
        const proj_area = 4.0 * (opposite * opposite) * (if (aspect > 1.0) aspect else (1.0 / aspect));

        const w: usize = @intCast(image.width);
        const h: usize = @intCast(image.height);
        const d = try allocator.alloc(Float, w * h);
        defer allocator.free(d);
        for (0..h) |y| {
            for (0..w) |x| {
                const dwdA = jacobian(screen_bounds, &light_from_screen, x, y, w, h);
                d[y * w + x] = imgPixelAvg(&image, @intCast(x), @intCast(y)) * dwdA;
            }
        }
        const distrib = try PiecewiseConstant2D.init(allocator, d, w, h, screen_bounds);
        return .{
            .render_from_light = render_from_light,
            .image = image,
            .owns_image = owns_image,
            .image_cs = image_cs,
            .scale = scale,
            .medium_id = medium_id,
            .fov = fov_deg,
            .hither = hither,
            .area = proj_area,
            .screen_bounds = screen_bounds,
            .screen_from_light = screen_from_light,
            .light_from_screen = light_from_screen,
            .distrib = distrib,
        };
    }

    pub fn deinit(self: *ProjectionLight, allocator: std.mem.Allocator) void {
        if (self.owns_image) self.image.deinit(allocator);
        self.distrib.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const ProjectionLight) LightType {
        return .delta_position;
    }

    pub fn evalI(self: *const ProjectionLight, w: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
        if (w.z < self.hither) return spec.specZero();
        const ps = self.screen_from_light.applyPoint(w);
        if (ps.x < self.screen_bounds.pmin.x or ps.x > self.screen_bounds.pmax.x or
            ps.y < self.screen_bounds.pmin.y or ps.y > self.screen_bounds.pmax.y)
        {
            return spec.specZero();
        }
        const uv = self.screen_bounds.offset(Vec2.init(ps.x, ps.y));
        const rgb = Vec3.max(imgLookupNearestRgb(&self.image, uv, .clamp), Vec3.splat(0.0));
        return spec.specSplat(self.scale) * spec.rgbIlluminantSample(self.image_cs, rgb, swl);
    }

    pub fn sampleLi(self: *const ProjectionLight, ctx: LightSampleContext, swl: *const SampledWavelengths) LightLiSample {
        var out = LightLiSample{ .medium_id = self.medium_id, .is_delta = true };
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const d = p.sub(ctx.p);
        const d2 = d.lenSq();
        if (d2 == 0.0) return out;
        const wi = d.div(m.cfSqrt(d2));
        const wl = self.render_from_light.applyInvVec(wi.neg()).norm();
        const Li = self.evalI(wl, swl) / spec.specSplat(d2);
        if (spec.specIsZero(Li)) return out;
        out.L = Li;
        out.wi = wi;
        out.pdf = 1.0;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    pub fn sampleLe(self: *const ProjectionLight, u_pos: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        var out = LightLeSample{};
        var pdf_val: Float = 0.0;
        const ps = self.distrib.sample(u_pos, &pdf_val, null);
        if (!(pdf_val > 0.0)) return out;
        const w = self.light_from_screen.applyPoint(Vec3.init(ps.x, ps.y, 0.0)).norm();
        const ct = w.z;
        if (!(ct > 0.0)) return out;
        const pdf_dir = pdf_val * self.screen_bounds.area() / (self.area * (ct * ct * ct));
        const uv = self.screen_bounds.offset(ps);
        const rgb = Vec3.max(imgLookupNearestRgb(&self.image, uv, .clamp), Vec3.splat(0.0));
        const r_world = self.render_from_light.applyRay(Ray.init(Vec3.zero(), w, time, self.medium_id));
        out.L = spec.specSplat(self.scale) * spec.rgbIlluminantSample(self.image_cs, rgb, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = 1.0;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    pub fn pdfLeInf(self: *const ProjectionLight, ray: Ray) LightPdfLe {
        const wl = self.render_from_light.applyInvVec(ray.d).norm();
        var pdir: Float = 0.0;
        if (wl.z >= self.hither) {
            const ps = self.screen_from_light.applyPoint(wl);
            if (ps.x >= self.screen_bounds.pmin.x and ps.x <= self.screen_bounds.pmax.x and
                ps.y >= self.screen_bounds.pmin.y and ps.y <= self.screen_bounds.pmax.y)
            {
                const ct = wl.z;
                pdir = self.distrib.pdf(Vec2.init(ps.x, ps.y)) *
                    self.screen_bounds.area() / (self.area * (ct * ct * ct));
            }
        }
        return .{ .pdf_pos = 0.0, .pdf_dir = pdir };
    }

    pub fn phi(self: *const ProjectionLight, swl: *const SampledWavelengths) SampledSpectrum {
        const w = self.image.width;
        const h = self.image.height;
        var sum = spec.specZero();
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                const dwdA = jacobian(self.screen_bounds, &self.light_from_screen, @intCast(x), @intCast(y), @intCast(w), @intCast(h));
                const rgb = Vec3.init(
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 0, .clamp)),
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 1, .clamp)),
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 2, .clamp)),
                );
                sum += spec.rgbIlluminantSample(self.image_cs, rgb, swl) * spec.specSplat(dwdA);
            }
        }
        return sum * spec.specSplat(self.scale * self.area) /
            spec.specSplat(@as(Float, @floatFromInt(@as(i64, w) * @as(i64, h))));
    }

    pub fn bounds(self: *const ProjectionLight) LightBounds {
        const w = self.image.width;
        const h = self.image.height;
        var sum: Float = 0.0;
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                const r = imgGetChannel(&self.image, x, y, 0, .clamp);
                const g = imgGetChannel(&self.image, x, y, 1, .clamp);
                const b = imgGetChannel(&self.image, x, y, 2, .clamp);
                sum += types.fmax(r, types.fmax(g, b));
            }
        }
        const p_phi = self.scale * sum / @as(Float, @floatFromInt(@as(i64, w) * @as(i64, h)));
        const p_corner = Vec3.init(self.screen_bounds.pmax.x, self.screen_bounds.pmax.y, 0.0);
        const w_corner = self.light_from_screen.applyPoint(p_corner).norm();
        const cos_tw = w_corner.z;
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const wd = self.render_from_light.applyVec(Vec3.init(0.0, 0.0, 1.0)).norm();
        return LightBounds.init(Bounds3{ .pmin = p, .pmax = p }, wd, p_phi, 1.0, cos_tw, false);
    }
};

pub const GoniometricLight = struct {
    render_from_light: Transform = Transform.identity(),
    I: SpecParam = SpecParam.constant(1.0),
    scale: Float = 1.0,
    medium_id: i32 = -1,
    image: Image = .{},
    owns_image: bool = false,
    distrib: PiecewiseConstant2D = .{},

    pub fn init(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        I_in: SpecParam,
        scale: Float,
        image: Image,
        owns_image: bool,
        medium_id: i32,
    ) Error!GoniometricLight {
        if (image.width <= 0 or image.height <= 0 or (image.pixels_f32 == null and image.pixels_u8 == null)) {
            return error.InvalidImage;
        }
        var I = I_in;
        I.bake();
        const w: usize = @intCast(image.width);
        const h: usize = @intCast(image.height);
        const d = try allocator.alloc(Float, w * h);
        defer allocator.free(d);
        for (0..h) |y| {
            for (0..w) |x| {
                d[y * w + x] = types.fmax(0.0, imgGetChannel(&image, @intCast(x), @intCast(y), 0, .clamp));
            }
        }
        const distrib = try PiecewiseConstant2D.init(
            allocator,
            d,
            w,
            h,
            Bounds2{ .pmin = Vec2.init(0.0, 0.0), .pmax = Vec2.init(1.0, 1.0) },
        );
        return .{
            .render_from_light = render_from_light,
            .I = I,
            .scale = scale,
            .medium_id = medium_id,
            .image = image,
            .owns_image = owns_image,
            .distrib = distrib,
        };
    }

    pub fn deinit(self: *GoniometricLight, allocator: std.mem.Allocator) void {
        self.I.deinit(allocator);
        if (self.owns_image) self.image.deinit(allocator);
        self.distrib.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const GoniometricLight) LightType {
        return .delta_position;
    }

    pub fn evalI(self: *const GoniometricLight, w: Vec3, swl: *const SampledWavelengths) SampledSpectrum {
        const uv = vm.equalAreaSphereToSquare(w);
        const v = types.fmax(0.0, imgLookupNearestCh0(&self.image, uv, .octahedral));
        return spec.specSplat(self.scale) * self.I.sampleTabulated(swl) * spec.specSplat(v);
    }

    pub fn sampleLi(self: *const GoniometricLight, ctx: LightSampleContext, swl: *const SampledWavelengths) LightLiSample {
        var out = LightLiSample{ .medium_id = self.medium_id, .is_delta = true };
        const p = self.render_from_light.applyPoint(Vec3.zero());
        const d = p.sub(ctx.p);
        const d2 = d.lenSq();
        if (d2 == 0.0) return out;
        const wi = d.div(m.cfSqrt(d2));
        const wl = self.render_from_light.applyInvVec(wi.neg()).norm();
        out.L = self.evalI(wl, swl) / spec.specSplat(d2);
        out.wi = wi;
        out.pdf = 1.0;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    pub fn sampleLe(self: *const GoniometricLight, u_pos: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        var out = LightLeSample{};
        var pdf_val: Float = 0.0;
        const uv = self.distrib.sample(u_pos, &pdf_val, null);
        if (!(pdf_val > 0.0)) return out;
        const wl = vm.equalAreaSquareToSphere(uv);
        const pdf_dir = pdf_val / (4.0 * types.pi);
        const r_world = self.render_from_light.applyRay(Ray.init(Vec3.zero(), wl, time, self.medium_id));
        out.L = self.evalI(wl, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = 1.0;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    pub fn pdfLeInf(self: *const GoniometricLight, ray: Ray) LightPdfLe {
        const wl = self.render_from_light.applyInvVec(ray.d).norm();
        return .{
            .pdf_pos = 0.0,
            .pdf_dir = self.distrib.pdf(vm.equalAreaSphereToSquare(wl)) / (4.0 * types.pi),
        };
    }

    pub fn phi(self: *const GoniometricLight, swl: *const SampledWavelengths) SampledSpectrum {
        const w = self.image.width;
        const h = self.image.height;
        var sum_y: Float = 0.0;
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                sum_y += imgGetChannel(&self.image, x, y, 0, .clamp);
            }
        }
        return self.I.sampleTabulated(swl) * spec.specSplat(self.scale) *
            spec.specSplat(4.0) * spec.specSplat(types.pi) * spec.specSplat(sum_y) /
            spec.specSplat(@as(Float, @floatFromInt(@as(i64, w) * @as(i64, h))));
    }

    pub fn bounds(self: *const GoniometricLight) LightBounds {
        const w = self.image.width;
        const h = self.image.height;
        var sum_y: Float = 0.0;
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                sum_y += imgGetChannel(&self.image, x, y, 0, .clamp);
            }
        }
        const p_phi = self.scale * lightEmissionPeak(&self.I) * 4.0 * types.pi * sum_y /
            @as(Float, @floatFromInt(@as(i64, w) * @as(i64, h)));
        const p = self.render_from_light.applyPoint(Vec3.zero());
        return LightBounds.init(Bounds3{ .pmin = p, .pmax = p }, Vec3.init(0.0, 0.0, 1.0), p_phi, -1.0, m.cfCos(types.pi_over_2), false);
    }
};

pub const UniformInfiniteLight = struct {
    render_from_light: Transform = Transform.identity(),
    L_emit: SpecParam = SpecParam.constant(1.0),
    scale: Float = 1.0,
    scene_center: Vec3 = Vec3.zero(),
    scene_radius: Float = 1.0,

    pub fn init(render_from_light: Transform, L_in: SpecParam, scale: Float) UniformInfiniteLight {
        var L_emit = L_in;
        L_emit.bake();
        return .{
            .render_from_light = render_from_light,
            .L_emit = L_emit,
            .scale = scale,
            .scene_center = Vec3.zero(),
            .scene_radius = 1.0,
        };
    }

    pub fn deinit(self: *UniformInfiniteLight, allocator: std.mem.Allocator) void {
        self.L_emit.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const UniformInfiniteLight) LightType {
        return .infinite;
    }

    pub fn preprocess(self: *UniformInfiniteLight, scene_bounds: Bounds3) void {
        const bs = computeSceneSphere(scene_bounds);
        self.scene_center = bs.center;
        self.scene_radius = bs.radius;
    }

    pub fn le(self: *const UniformInfiniteLight, swl: *const SampledWavelengths) SampledSpectrum {
        return spec.specSplat(self.scale) * self.L_emit.sampleTabulated(swl);
    }

    pub fn sampleLi(
        self: *const UniformInfiniteLight,
        ctx: LightSampleContext,
        u: Vec2,
        swl: *const SampledWavelengths,
        allow_incomplete_pdf: bool,
    ) LightLiSample {
        var out = LightLiSample{};
        if (allow_incomplete_pdf) return out;
        const wi = samp.sampleUniformSphere(u);
        out.L = spec.specSplat(self.scale) * self.L_emit.sampleTabulated(swl);
        out.wi = wi;
        out.pdf = samp.uniformSpherePdf();
        out.p_light = infiniteLightPoint(ctx.p, wi, self.scene_radius);
        out.valid = true;
        return out;
    }

    pub inline fn pdfLi(_: *const UniformInfiniteLight, allow_incomplete_pdf: bool) Float {
        return if (allow_incomplete_pdf) 0.0 else samp.uniformSpherePdf();
    }

    pub fn sampleLe(self: *const UniformInfiniteLight, u_pos: Vec2, u_dir: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        const w = samp.sampleUniformSphere(u_pos);
        const wf = Frame.fromZ(w.neg());
        const cd = samp.sampleUniformDiskConcentric(u_dir);
        const p_disk = self.scene_center.add(wf.fromLocal(Vec3.init(cd.x, cd.y, 0.0)).scale(self.scene_radius));
        const ro = p_disk.add(w.neg().scale(self.scene_radius));
        return .{
            .L = spec.specSplat(self.scale) * self.L_emit.sampleTabulated(swl),
            .ray = Ray.init(ro, w, time, -1),
            .p_light = ro,
            .pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius)),
            .pdf_dir = samp.uniformSpherePdf(),
            .valid = true,
        };
    }

    pub inline fn pdfLeInf(self: *const UniformInfiniteLight) LightPdfLe {
        return .{
            .pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius)),
            .pdf_dir = samp.uniformSpherePdf(),
        };
    }

    pub fn phi(self: *const UniformInfiniteLight, swl: *const SampledWavelengths) SampledSpectrum {
        // Exact pbrt-v4/ll power: 4 * pi^2 * R^2 * L
        return spec.specSplat(4.0 * types.pi * types.pi * (self.scene_radius * self.scene_radius) * self.scale) *
            self.L_emit.sampleTabulated(swl);
    }
};

pub const ImageInfiniteLight = struct {
    render_from_light: Transform = Transform.identity(),
    image: Image = .{},
    owns_image: bool = false,
    image_cs: *const RGBColorSpace = undefined,
    scale: Float = 1.0,
    scene_center: Vec3 = Vec3.zero(),
    scene_radius: Float = 1.0,
    distrib: PiecewiseConstant2D = .{},
    compensated_distrib: PiecewiseConstant2D = .{},

    pub fn init(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        image: Image,
        owns_image: bool,
        cs: ?*const RGBColorSpace,
        scale: Float,
    ) Error!ImageInfiniteLight {
        if (image.width <= 0 or image.height <= 0 or (image.pixels_f32 == null and image.pixels_u8 == null)) {
            return error.InvalidImage;
        }
        const image_cs = cs orelse spec.getColorSpace(.srgb);
        const w: usize = @intCast(image.width);
        const h: usize = @intCast(image.height);
        const npix = w * h;
        const d = try allocator.alloc(Float, npix);
        defer allocator.free(d);
        var sum: f64 = 0.0;
        for (0..h) |y| {
            for (0..w) |x| {
                const v = imgPixelAvg(&image, @intCast(x), @intCast(y));
                d[y * w + x] = v;
                sum += @floatCast(v);
            }
        }
        const dom = Bounds2{ .pmin = Vec2.init(0.0, 0.0), .pmax = Vec2.init(1.0, 1.0) };
        var distrib = try PiecewiseConstant2D.init(allocator, d, w, h, dom);
        errdefer distrib.deinit(allocator);

        // Compensated distribution max(0, L(u, v) - avg_L) matching pbrt-v4.
        const avg: Float = @floatCast(sum / @as(f64, @floatFromInt(npix)));
        var any_pos = false;
        for (0..npix) |idx| {
            const cv = d[idx] - avg;
            if (cv > 0.0) {
                d[idx] = cv;
                any_pos = true;
            } else {
                d[idx] = 0.0;
            }
        }
        if (!any_pos) {
            @memset(d, 1.0);
        }
        const comp_distrib = try PiecewiseConstant2D.init(allocator, d, w, h, dom);
        return .{
            .render_from_light = render_from_light,
            .image = image,
            .owns_image = owns_image,
            .image_cs = image_cs,
            .scale = scale,
            .scene_center = Vec3.zero(),
            .scene_radius = 1.0,
            .distrib = distrib,
            .compensated_distrib = comp_distrib,
        };
    }

    pub fn deinit(self: *ImageInfiniteLight, allocator: std.mem.Allocator) void {
        if (self.owns_image) self.image.deinit(allocator);
        self.distrib.deinit(allocator);
        self.compensated_distrib.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const ImageInfiniteLight) LightType {
        return .infinite;
    }

    pub fn preprocess(self: *ImageInfiniteLight, scene_bounds: Bounds3) void {
        const bs = computeSceneSphere(scene_bounds);
        self.scene_center = bs.center;
        self.scene_radius = bs.radius;
    }

    fn evalUv(self: *const ImageInfiniteLight, uv: Vec2, swl: *const SampledWavelengths) SampledSpectrum {
        const rgb = Vec3.max(imgLookupNearestRgb(&self.image, uv, .octahedral), Vec3.splat(0.0));
        return spec.specSplat(self.scale) * spec.rgbIlluminantSample(self.image_cs, rgb, swl);
    }

    fn evalSampledUv(self: *const ImageInfiniteLight, uv: Vec2, cell: Point2i, swl: *const SampledWavelengths) SampledSpectrum {
        const im = &self.image;
        // Inversion can round onto the next texel or an octahedral seam.
        const pf = im.pixels_f32 orelse return self.evalUv(uv, swl);
        if (im.n_channels < 3 or
            @as(i32, @intFromFloat(m.cfFloor(uv.x * @as(Float, @floatFromInt(im.width))))) != cell.x or
            @as(i32, @intFromFloat(m.cfFloor(uv.y * @as(Float, @floatFromInt(im.height))))) != cell.y)
        {
            return self.evalUv(uv, swl);
        }
        const off: usize = (@as(usize, @intCast(cell.y)) * @as(usize, @intCast(im.width)) + @as(usize, @intCast(cell.x))) *
            @as(usize, @intCast(im.n_channels));
        const rgb = Vec3.max(
            Vec3.init(@floatCast(pf[off]), @floatCast(pf[off + 1]), @floatCast(pf[off + 2])),
            Vec3.splat(0.0),
        );
        return spec.specSplat(self.scale) * spec.rgbIlluminantSample(self.image_cs, rgb, swl);
    }

    pub fn le(self: *const ImageInfiniteLight, ray: Ray, swl: *const SampledWavelengths) SampledSpectrum {
        const wl = self.render_from_light.applyInvVec(ray.d).norm();
        const uv = vm.equalAreaSphereToSquare(wl);
        return self.evalUv(uv, swl);
    }

    pub fn sampleLi(
        self: *const ImageInfiniteLight,
        ctx: LightSampleContext,
        u: Vec2,
        swl: *const SampledWavelengths,
        allow_incomplete_pdf: bool,
    ) LightLiSample {
        var out = LightLiSample{};
        const dist = if (allow_incomplete_pdf) &self.compensated_distrib else &self.distrib;
        var map_pdf: Float = 0.0;
        var cell = Point2i{};
        const uv = dist.sample(u, &map_pdf, &cell);
        if (!(map_pdf > 0.0)) return out;
        const wl = vm.equalAreaSquareToSphere(uv);
        const wi = self.render_from_light.applyVec(wl);
        out.L = self.evalSampledUv(uv, cell, swl);
        out.wi = wi;
        out.pdf = map_pdf / (4.0 * types.pi);
        out.p_light = infiniteLightPoint(ctx.p, wi, self.scene_radius);
        out.valid = true;
        return out;
    }

    pub fn pdfLi(self: *const ImageInfiniteLight, wi: Vec3, allow_incomplete_pdf: bool) Float {
        // As in v4, avoid shifting the PDF lookup into an adjacent texel.
        const wl = self.render_from_light.applyInvVec(wi);
        const uv = vm.equalAreaSphereToSquare(wl);
        const dist = if (allow_incomplete_pdf) &self.compensated_distrib else &self.distrib;
        return dist.pdf(uv) / (4.0 * types.pi);
    }

    pub fn sampleLe(self: *const ImageInfiniteLight, u_pos: Vec2, u_dir: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        var out = LightLeSample{};
        var map_pdf: Float = 0.0;
        var cell = Point2i{};
        const uv = self.distrib.sample(u_pos, &map_pdf, &cell);
        if (!(map_pdf > 0.0)) return out;
        const wl = vm.equalAreaSquareToSphere(uv);
        const w = self.render_from_light.applyVec(wl).neg();
        const wf = Frame.fromZ(w.neg());
        const cd = samp.sampleUniformDiskConcentric(u_dir);
        const p_disk = self.scene_center.add(wf.fromLocal(Vec3.init(cd.x, cd.y, 0.0)).scale(self.scene_radius));
        const ro = p_disk.add(w.neg().scale(self.scene_radius));
        out.L = self.evalSampledUv(uv, cell, swl);
        out.ray = Ray.init(ro, w, time, -1);
        out.p_light = ro;
        out.pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius));
        out.pdf_dir = map_pdf / (4.0 * types.pi);
        out.valid = true;
        return out;
    }

    pub fn pdfLeInf(self: *const ImageInfiniteLight, ray: Ray) LightPdfLe {
        const wl = self.render_from_light.applyInvVec(ray.d).neg();
        return .{
            .pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius)),
            .pdf_dir = self.distrib.pdf(vm.equalAreaSphereToSquare(wl)) / (4.0 * types.pi),
        };
    }

    pub fn phi(self: *const ImageInfiniteLight, swl: *const SampledWavelengths) SampledSpectrum {
        // Exact pbrt-v4/ll power: 4 * pi^2 * R^2 * scale * mean(L)
        const w = self.image.width;
        const h = self.image.height;
        var sum = spec.specZero();
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                const rgb = Vec3.init(
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 0, .octahedral)),
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 1, .octahedral)),
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 2, .octahedral)),
                );
                sum += spec.rgbIlluminantSample(self.image_cs, rgb, swl);
            }
        }
        return sum * spec.specSplat(4.0 * types.pi * types.pi * (self.scene_radius * self.scene_radius) * self.scale) /
            spec.specSplat(@as(Float, @floatFromInt(@as(i64, w) * @as(i64, h))));
    }
};

pub const PortalImageInfiniteLight = struct {
    render_from_light: Transform = Transform.identity(),
    image: Image = .{},
    image_cs: *const RGBColorSpace = undefined,
    scale: Float = 1.0,
    scene_center: Vec3 = Vec3.zero(),
    scene_radius: Float = 1.0,
    portal: [4]Vec3 = .{ .{}, .{}, .{}, .{} },
    portal_frame: Frame = Frame.identity(),
    portal_distrib: WindowedPiecewiseConstant2D = .{},

    pub const PortalImageMap = struct {
        uv: Vec2,
        duv_dw: Float,
    };

    pub const PortalRenderDir = struct {
        w: Vec3,
        duv_dw: Float,
    };

    const ResampleCtx = struct {
        light: *PortalImageInfiniteLight,
        eq_img: *const Image,
        dist_vals: []Float,
        w: i32,
        h: i32,
    };

    fn resampleRows(c: *const ResampleCtx, y0: usize, y1: usize) void {
        const l = c.light;
        const eq = c.eq_img;
        const w: usize = @intCast(c.w);
        const wf: f32 = @floatFromInt(c.w);
        const hf: f32 = @floatFromInt(c.h);
        const dst = l.image.pixels_f32.?;

        for (y0..y1) |y| {
            const v = (@as(f32, @floatFromInt(y)) + 0.5) / hf;
            for (0..w) |x| {
                const u = (@as(f32, @floatFromInt(x)) + 0.5) / wf;
                const rd = l.renderFromImage(Vec2.init(u, v));
                const wl = l.render_from_light.applyInvVec(rd.w).norm();
                const uv_eq = vm.equalAreaSphereToSquare(wl);
                const rgb = imgBilerpRgb(eq, uv_eq, .octahedral);
                const p_idx = y * w + x;
                dst[p_idx * 3 + 0] = @floatCast(rgb.x);
                dst[p_idx * 3 + 1] = @floatCast(rgb.y);
                dst[p_idx * 3 + 2] = @floatCast(rgb.z);
                c.dist_vals[p_idx] = lightImageAverage(&l.image, p_idx) * rd.duv_dw;
            }
        }
    }

    pub fn init(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        equal_area_image: *const Image,
        cs: ?*const RGBColorSpace,
        scale: Float,
        portal: [4]Vec3,
    ) Error!PortalImageInfiniteLight {
        if (equal_area_image.width <= 0 or equal_area_image.height <= 0 or
            (equal_area_image.pixels_f32 == null and equal_area_image.pixels_u8 == null))
        {
            return error.InvalidImage;
        }
        const image_cs = cs orelse spec.getColorSpace(.srgb);
        const p01 = portal[1].sub(portal[0]).norm();
        const p03 = portal[3].sub(portal[0]).norm();
        const portal_frame = Frame.fromXY(p03, p01);

        const w = equal_area_image.width;
        const h = equal_area_image.height;
        const npix: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
        const pixels = try allocator.alloc(f32, npix * 3);
        errdefer allocator.free(pixels);

        var light = PortalImageInfiniteLight{
            .render_from_light = render_from_light,
            .image = .{
                .width = w,
                .height = h,
                .n_channels = 3,
                .fmt = .float,
                .colorspace = @fromBackingInt(@intCast(@backingInt(image_cs.id))),
                .pixels_f32 = pixels,
            },
            .image_cs = image_cs,
            .scale = scale,
            .scene_center = Vec3.zero(),
            .scene_radius = 1.0,
            .portal = portal,
            .portal_frame = portal_frame,
        };

        const d = try allocator.alloc(Float, npix);
        defer allocator.free(d);
        const rctx = ResampleCtx{
            .light = &light,
            .eq_img = equal_area_image,
            .dist_vals = d,
            .w = w,
            .h = h,
        };
        if (h > 16 and thread.getNumThreads() > 1) {
            thread.parallelFor(@intCast(h), 4, &rctx, resampleRows);
        } else {
            resampleRows(&rctx, 0, @intCast(h));
        }

        light.portal_distrib = try WindowedPiecewiseConstant2D.init(allocator, d, w, h);
        return light;
    }

    pub fn deinit(self: *PortalImageInfiniteLight, allocator: std.mem.Allocator) void {
        self.image.deinit(allocator);
        self.portal_distrib.deinit(allocator);
        self.* = .{};
    }

    pub inline fn lightType(_: *const PortalImageInfiniteLight) LightType {
        return .infinite;
    }

    pub fn preprocess(self: *PortalImageInfiniteLight, scene_bounds: Bounds3) void {
        const bs = computeSceneSphere(scene_bounds);
        self.scene_center = bs.center;
        self.scene_radius = bs.radius;
    }

    // For a unit w this avoids cancellation in (1 - x²)(1 - y²) / z.
    fn jacobian(w: Vec3) Float {
        const xy = w.x * w.y;
        return (types.pi * types.pi) * (w.z + xy * xy / w.z);
    }

    pub fn imageFromRender(self: *const PortalImageInfiniteLight, w_render: Vec3) ?PortalImageMap {
        const w = self.portal_frame.toLocal(w_render);
        if (w.z <= 0.0) return null;
        const duv_dw = jacobian(w);
        const alpha = m.cfAtan2(w.x, w.z);
        const beta = m.cfAtan2(w.y, w.z);
        return .{
            .uv = Vec2.init(
                types.fclamp((alpha + types.pi_over_2) / types.pi, 0.0, 1.0),
                types.fclamp((beta + types.pi_over_2) / types.pi, 0.0, 1.0),
            ),
            .duv_dw = duv_dw,
        };
    }

    pub fn renderFromImage(self: *const PortalImageInfiniteLight, uv: Vec2) PortalRenderDir {
        const alpha = -types.pi_over_2 + uv.x * types.pi;
        const beta = -types.pi_over_2 + uv.y * types.pi;
        // The FP32 half-pi constant rounds above the pole, FP64 just below.
        const end = if (Float == f32) vm.nextFloatDown(types.pi_over_2) else types.pi_over_2;
        const x = m.cfTan(types.fclamp(alpha, -end, end));
        const y = m.cfTan(types.fclamp(beta, -end, end));
        const w = Vec3.init(x, y, 1.0).norm();
        const duv_dw = if (w.z > 0.0) jacobian(w) else 0.0;
        return .{
            .w = self.portal_frame.fromLocal(w),
            .duv_dw = duv_dw,
        };
    }

    // A sampled direction must project back into the window and the same texel.
    // PDF_Li uses wi directly, while Le and PDF_Le normalize their ray.
    fn nearEdge(p: Float, lo: Float, hi: Float, n: Float, err: Float) bool {
        const t = p * n;
        const f = t - m.cfFloor(t);
        return @min(p - lo, hi - p) <= err or @min(f, 1 - f) <= err * n;
    }

    fn axisMiss(p: Float, a: Float, b: Float, lo: Float, hi: Float, n: Float) i32 {
        const cell = @min(m.cfFloor(p * n), n - 1);
        const q = @min(a, b);
        const r = @max(a, b);
        if (q < lo or q * n < cell) return -1;
        if (r > hi or (cell < n - 1 and r * n >= cell + 1)) return 1;
        return 0;
    }

    fn retryAxis(p: Float, a: Float, b: Float, lo: Float, hi: Float, n: Float, miss: i32, pole: Float, k: usize) Float {
        const cell = @min(m.cfFloor(p * n), n - 1);
        var center = 0.5 * (@max(lo, cell / n) + @min(hi, (cell + 1) / n));
        // The midpoint of a one-ULP overlap can round into the adjacent texel.
        while (center > p and m.cfFloor(center * n) > cell) center = vm.nextFloatDown(center);
        while (center < p and m.cfFloor(center * n) < cell) center = vm.nextFloatUp(center);
        // At a pole, rounding the dominant component of a rotated direction can
        // erase the other coordinate. Move inward only after a failed projection.
        if (p < pole and p < center) return @min(center, pole);
        if (p > 1 - pole and p > center) return @max(center, 1 - pole);
        if (miss == 0) return p;
        if (k == 6) {
            const mid = 0.5 * (lo + hi);
            return if (m.cfFloor(mid * n) == cell) mid else center;
        }
        if (k >= 7) {
            var neighbor = if (k == 7) lo else hi;
            if (m.cfFloor(neighbor * n) != cell)
                neighbor = if (k == 7) vm.nextFloatDown(center) else vm.nextFloatUp(center);
            return if (neighbor >= lo and neighbor <= hi and m.cfFloor(neighbor * n) == cell) neighbor else center;
        }
        const q = if (miss < 0) @min(a, b) else @max(a, b);
        const corrected = p + (p - q);
        return if (miss < 0) @min(center, vm.nextFloatUp(corrected)) else @max(center, vm.nextFloatDown(corrected));
    }

    fn reproject(self: *const PortalImageInfiniteLight, b: Bounds2, sampled: *WindowedPC2DSample, rd: *PortalRenderDir, emitted: bool) bool {
        const nx: Float = @floatFromInt(self.image.width);
        const ny: Float = @floatFromInt(self.image.height);
        const err = vm.gamma(8) + Vec3.absDot(self.portal_frame.x, self.portal_frame.y);
        const z = Vec3.dot(self.portal_frame.z, rd.w);
        const uv = &sampled.p;
        if (z > 0 and !nearEdge(uv.x, b.pmin.x, b.pmax.x, nx, err / z) and
            !nearEdge(uv.y, b.pmin.y, b.pmax.y, ny, err / z)) return true;

        // After six residual steps, try the midpoint and both ends of a narrow
        // overlap, without changing the selected texel or its probability.
        var k: usize = 0;
        while (k <= 9) : (k += 1) {
            const direct = self.imageFromRender(rd.w);
            const len = rd.w.len();
            const ray = if (len == 1) direct else self.imageFromRender(rd.w.div(len));
            const valid = direct != null and ray != null;
            const a = if (direct) |d| d.uv else uv.*;
            const r = if (ray) |d| d.uv else uv.*;
            const mx = axisMiss(uv.x, a.x, r.x, b.pmin.x, b.pmax.x, nx);
            const my = axisMiss(uv.y, a.y, r.y, b.pmin.y, b.pmax.y, ny);
            if (valid and mx == 0 and my == 0) {
                if (k != 0) rd.duv_dw = if (emitted) ray.?.duv_dw else direct.?.duv_dw;
                return true;
            }
            if (k == 9) break;
            const px = if (valid and my == 0) 0 else err * ny;
            const py = if (valid and mx == 0) 0 else err * nx;
            const next = Vec2.init(
                retryAxis(uv.x, a.x, r.x, b.pmin.x, b.pmax.x, nx, mx, px, k),
                retryAxis(uv.y, a.y, r.y, b.pmin.y, b.pmax.y, ny, my, py, k),
            );
            if (next.x == uv.x and next.y == uv.y) {
                if (k < 6) k = 5;
                continue;
            }
            uv.* = next;
            rd.* = self.renderFromImage(next);
        }
        return false;
    }

    // TwoSum for p + (-o), component by component. Keep the residual when
    // two distinct corners round to the same offset from a distant disk.
    fn offsetCross(ray: Ray, p: Vec3) Vec3 {
        const offset = p.sub(ray.o);
        const delta = offset.sub(p);
        const residual = p.sub(offset.sub(delta)).add(ray.o.neg().sub(delta));
        const w = ray.d.neg();
        return w.cross(offset).add(w.cross(residual));
    }

    // The disk may be inside the portal. Test the entire line, including
    // negative t, without dividing by a grazing direction.
    fn containsEmissionLine(self: *const PortalImageInfiniteLight, ray: Ray) bool {
        const d = self.portal_frame.toLocal(ray.d.neg());
        if (!(d.z > 0.0)) return false;
        const a = self.portal_frame.toLocal(self.portal[0].sub(ray.o));
        const b = self.portal_frame.toLocal(self.portal[2].sub(ray.o));
        const width = types.fmin(m.cfFabs(a.x - b.x), m.cfFabs(a.y - b.y));
        const extent = a.abs().maxComp() + b.abs().maxComp();
        if (width <= m.cfSqrt(vm.gamma(8)) * extent) {
            // Form the edge determinants before projection loses precision.
            const ca = offsetCross(ray, self.portal[0]);
            const cb = offsetCross(ray, self.portal[2]);
            inline for (0..2) |i| {
                const axis = if (i == 0) self.portal_frame.x else self.portal_frame.y;
                const n = axis.cross(self.portal_frame.z);
                const v0 = ca.dot(n);
                const v1 = cb.dot(n);
                if (!((v0 <= 0 and v1 >= 0) or (v1 <= 0 and v0 >= 0))) return false;
            }
            return true;
        }
        inline for (0..2) |i| {
            const v0 = vm.diffOfProducts(d.comp(i), a.z, a.comp(i), d.z);
            const v1 = vm.diffOfProducts(d.comp(i), b.z, b.comp(i), d.z);
            if (!((v0 <= 0 and v1 >= 0) or (v1 <= 0 and v0 >= 0))) return false;
        }
        return true;
    }

    pub fn imageBounds(self: *const PortalImageInfiniteLight, p: Vec3) ?Bounds2 {
        const m0 = self.imageFromRender(self.portal[0].sub(p).norm()) orelse return null;
        const m1 = self.imageFromRender(self.portal[2].sub(p).norm()) orelse return null;
        return Bounds2.init(m0.uv, m1.uv);
    }

    pub fn portalArea(self: *const PortalImageInfiniteLight) Float {
        return self.portal[1].sub(self.portal[0]).len() * self.portal[3].sub(self.portal[0]).len();
    }

    fn imageLookup(self: *const PortalImageInfiniteLight, uv: Vec2, swl: *const SampledWavelengths) SampledSpectrum {
        const rgb = Vec3.max(imgLookupNearestRgb(&self.image, uv, .clamp), Vec3.splat(0.0));
        return spec.specSplat(self.scale) * spec.rgbIlluminantSample(self.image_cs, rgb, swl);
    }

    pub fn le(self: *const PortalImageInfiniteLight, ray: Ray, swl: *const SampledWavelengths) SampledSpectrum {
        const mapped = self.imageFromRender(ray.d.norm()) orelse return spec.specZero();
        const b = self.imageBounds(ray.o) orelse return spec.specZero();
        if (mapped.uv.x < b.pmin.x or mapped.uv.x > b.pmax.x or
            mapped.uv.y < b.pmin.y or mapped.uv.y > b.pmax.y)
        {
            return spec.specZero();
        }
        return self.imageLookup(mapped.uv, swl);
    }

    pub fn sampleLi(
        self: *const PortalImageInfiniteLight,
        ctx: LightSampleContext,
        u: Vec2,
        swl: *const SampledWavelengths,
    ) LightLiSample {
        var out = LightLiSample{};
        const b = self.imageBounds(ctx.p) orelse return out;
        var sampled = self.portal_distrib.sample(u, b) orelse return out;
        var rd = self.renderFromImage(sampled.p);
        if (!self.reproject(b, &sampled, &rd, false)) return out;
        if (!(rd.duv_dw > 0.0)) return out;
        const pdf_val = sampled.pdf / rd.duv_dw;
        if (!(pdf_val > 0.0) or !m.cfIsfinite(pdf_val)) return out;
        out.L = self.imageLookup(sampled.p, swl);
        out.wi = rd.w;
        out.pdf = pdf_val;
        out.p_light = infiniteLightPoint(ctx.p, rd.w, self.scene_radius);
        out.valid = true;
        return out;
    }

    pub fn pdfLi(self: *const PortalImageInfiniteLight, ctx: LightSampleContext, wi: Vec3) Float {
        // PDF_Li receives a unit vector. Preserve it for the projected Jacobian.
        const mapped = self.imageFromRender(wi) orelse return 0.0;
        if (!(mapped.duv_dw > 0.0)) return 0.0;
        const b = self.imageBounds(ctx.p) orelse return 0.0;
        return self.portal_distrib.pdf(mapped.uv, b) / mapped.duv_dw;
    }

    /// A portal emits from the full map. The emitted ray points into
    /// the scene, opposite to the direction towards the light.
    pub fn infiniteOriginPdf(self: *const PortalImageInfiniteLight, _: Vec3, wi: Vec3) Float {
        return self.pdfLeInf(Ray.init(Vec3.zero(), wi.neg(), 0, -1)).pdf_dir;
    }

    pub fn sampleLe(self: *const PortalImageInfiniteLight, u_pos: Vec2, u_dir: Vec2, swl: *const SampledWavelengths, time: Float) LightLeSample {
        var out = LightLeSample{};
        const full = Bounds2{ .pmin = Vec2.init(0.0, 0.0), .pmax = Vec2.init(1.0, 1.0) };
        var sampled = self.portal_distrib.sample(u_pos, full) orelse return out;
        var rd = self.renderFromImage(sampled.p);
        if (!self.reproject(full, &sampled, &rd, true)) return out;
        if (!(rd.duv_dw > 0.0)) return out;
        const w = rd.w.neg();
        const wf = Frame.fromZ(w.neg());
        const cd = samp.sampleUniformDiskConcentric(u_dir);
        const p_disk = self.scene_center.add(wf.fromLocal(Vec3.init(cd.x, cd.y, 0.0)).scale(self.scene_radius));
        const ro = p_disk.add(w.neg().scale(self.scene_radius));
        out.ray = Ray.init(ro, w, time, -1);
        out.L = if (self.containsEmissionLine(out.ray)) self.imageLookup(sampled.p, swl) else spec.specZero();
        out.p_light = ro;
        out.pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius));
        out.pdf_dir = sampled.pdf / rd.duv_dw;
        out.valid = true;
        return out;
    }

    pub fn pdfLeInf(self: *const PortalImageInfiniteLight, ray: Ray) LightPdfLe {
        const w = ray.d.norm().neg();
        const mapped = self.imageFromRender(w) orelse return .{};
        if (!(mapped.duv_dw > 0.0)) return .{};
        const full = Bounds2{ .pmin = Vec2.init(0.0, 0.0), .pmax = Vec2.init(1.0, 1.0) };
        return .{
            .pdf_pos = 1.0 / (types.pi * (self.scene_radius * self.scene_radius)),
            .pdf_dir = self.portal_distrib.pdf(mapped.uv, full) / mapped.duv_dw,
        };
    }

    pub fn phi(self: *const PortalImageInfiniteLight, swl: *const SampledWavelengths) SampledSpectrum {
        const w = self.image.width;
        const h = self.image.height;
        const wf: f32 = @floatFromInt(w);
        const hf: f32 = @floatFromInt(h);
        var sum = spec.specZero();
        var y: i32 = 0;
        while (y < h) : (y += 1) {
            var x: i32 = 0;
            while (x < w) : (x += 1) {
                const st = Vec2.init(
                    (@as(f32, @floatFromInt(x)) + 0.5) / wf,
                    (@as(f32, @floatFromInt(y)) + 0.5) / hf,
                );
                const rd = self.renderFromImage(st);
                if (!(rd.duv_dw > 0.0)) continue;
                const rgb = Vec3.init(
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 0, .clamp)),
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 1, .clamp)),
                    types.fmax(0.0, imgGetChannel(&self.image, x, y, 2, .clamp)),
                );
                sum += spec.rgbIlluminantSample(self.image_cs, rgb, swl) / spec.specSplat(rd.duv_dw);
            }
        }
        return sum * spec.specSplat(self.scale * self.portalArea()) /
            spec.specSplat(@as(Float, @floatFromInt(@as(i64, w) * @as(i64, h))));
    }
};

pub const DiffuseAreaLight = struct {
    render_from_light: Transform = Transform.identity(),
    shape: LightShape = .{},
    L_emit: SpecParam = SpecParam.constant(1.0),
    image: ?Image = null,
    owns_image: bool = false,
    image_cs: *const RGBColorSpace = undefined,
    scale: Float = 1.0,
    two_sided: bool = false,
    alpha_tex_id: i32 = -1,
    alpha_const_zero: bool = false,
    medium_id: i32 = -1,

    pub fn init(
        _: std.mem.Allocator,
        render_from_light: Transform,
        shape: LightShape,
        L_in: SpecParam,
        opt_image: ?*const Image,
        take_image_ownership: bool,
        image_cs: ?*const RGBColorSpace,
        scale: Float,
        two_sided: bool,
        alpha_tex_id: i32,
        alpha_const_zero: bool,
        medium_id: i32,
    ) !DiffuseAreaLight {
        var L_emit = L_in;
        L_emit.bake();
        var img_opt: ?Image = null;
        var owns_img = false;
        const resolved_cs = image_cs orelse spec.getColorSpace(.srgb);

        if (opt_image) |img| {
            if (img.width > 0 and img.height > 0) {
                img_opt = img.*;
                owns_img = take_image_ownership;
            }
        }
        return .{
            .render_from_light = render_from_light,
            .shape = shape,
            .L_emit = L_emit,
            .image = img_opt,
            .owns_image = owns_img,
            .image_cs = resolved_cs,
            .scale = scale,
            .two_sided = two_sided,
            .alpha_tex_id = if (alpha_const_zero) -1 else alpha_tex_id,
            .alpha_const_zero = alpha_const_zero,
            .medium_id = medium_id,
        };
    }

    pub fn deinit(self: *DiffuseAreaLight, allocator: std.mem.Allocator) void {
        self.L_emit.deinit(allocator);
        if (self.owns_image) {
            if (self.image) |*im| im.deinit(allocator);
        }
        self.* = .{};
    }

    /// Match pbrt-v4: constant zero-alpha invisible area light -> delta_position so MIS is disabled.
    pub inline fn lightType(self: *const DiffuseAreaLight) LightType {
        return if (self.alpha_const_zero) .delta_position else .area;
    }

    fn alphaMasked(self: *const DiffuseAreaLight, p: Vec3, uv: Vec2, alpha_fn: ?AlphaEvalFn, alpha_ctx: ?*anyopaque) bool {
        if (self.alpha_tex_id < 0) return false;
        const eval = alpha_fn orelse return false;
        const a = eval(alpha_ctx, self.alpha_tex_id, uv, self.shape.face_index);
        if (a >= 1.0) return false;
        if (a <= 0.0) return true;
        // HashFloat(intr.p()) uses the low 32 bits and preserves signed zero.
        const pos = [3]Float{ p.x, p.y, p.z };
        const h = vm.murmurHash64A(std.mem.asBytes(&pos), 0);
        const u = @as(Float, @floatFromInt(@as(u32, @truncate(h)))) * 0x1p-32;
        return u > a;
    }

    pub fn lArea(
        self: *const DiffuseAreaLight,
        p: Vec3,
        n: Vec3,
        uv: Vec2,
        w: Vec3,
        swl: *const SampledWavelengths,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
    ) SampledSpectrum {
        if (!self.two_sided and Vec3.dotNormal(w, n) < 0.0) return spec.specZero();
        if (self.alphaMasked(p, uv, alpha_fn, alpha_ctx)) return spec.specZero();
        if (self.image) |*im| {
            const uv_flip = Vec2.init(uv.x, 1.0 - uv.y);
            const rgb = Vec3.max(imgBilerpRgb(im, uv_flip, .clamp), Vec3.splat(0.0));
            return spec.specSplat(self.scale) * spec.rgbIlluminantSample(self.image_cs, rgb, swl);
        }
        return spec.specSplat(self.scale) * self.L_emit.sampleTabulated(swl);
    }

    pub fn sampleLi(
        self: *const DiffuseAreaLight,
        ctx: LightSampleContext,
        u: Vec2,
        swl: *const SampledWavelengths,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
    ) LightLiSample {
        var out = LightLiSample{
            .medium_id = self.medium_id,
            .is_delta = self.lightType().isDelta(),
        };
        const ss = self.shape.sampleFromCtx(ctx, u);
        if (!ss.valid or !(ss.pdf > 0.0)) return out;
        const d = ss.p.sub(ctx.p);
        const d2 = d.lenSq();
        if (d2 == 0.0) return out;
        if (self.alphaMasked(ss.p, ss.uv, alpha_fn, alpha_ctx)) return out;
        const wi = d.div(m.cfSqrt(d2));
        const Le = self.lArea(ss.p, ss.n, ss.uv, wi.neg(), swl, null, null);
        if (spec.specIsZero(Le)) return out;
        out.L = Le;
        out.wi = wi;
        out.pdf = ss.pdf;
        out.p_light = ss.p;
        out.p_light_err = ss.p_err;
        out.n_light = ss.n;
        out.uv_light = ss.uv;
        out.valid = true;
        return out;
    }

    pub fn pdfLi(self: *const DiffuseAreaLight, ctx: LightSampleContext, wi: Vec3) Float {
        return self.shape.pdfFromCtx(ctx, wi);
    }

    pub fn sampleLe(
        self: *const DiffuseAreaLight,
        u_pos: Vec2,
        u_dir_in: Vec2,
        swl: *const SampledWavelengths,
        time: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
    ) LightLeSample {
        var out = LightLeSample{};
        const ss = self.shape.sampleArea(u_pos);
        if (!ss.valid) return out;
        if (self.alphaMasked(ss.p, ss.uv, alpha_fn, alpha_ctx)) return out;

        var u_dir = u_dir_in;
        var w_loc: Vec3 = undefined;
        var pdf_dir: Float = 0.0;
        if (self.two_sided) {
            if (u_dir.x < 0.5) {
                u_dir.x = types.fmin(u_dir.x * 2.0, types.one_minus_eps);
                w_loc = samp.sampleCosineHemisphere(u_dir);
            } else {
                u_dir.x = types.fmin((u_dir.x - 0.5) * 2.0, types.one_minus_eps);
                w_loc = samp.sampleCosineHemisphere(u_dir);
                w_loc.z = -w_loc.z;
            }
            pdf_dir = samp.cosineHemispherePdf(m.cfFabs(w_loc.z)) * 0.5;
        } else {
            w_loc = samp.sampleCosineHemisphere(u_dir);
            pdf_dir = samp.cosineHemispherePdf(w_loc.z);
        }
        if (!(pdf_dir > 0.0)) return out;

        const nf = Frame.fromZ(ss.n);
        const w = nf.fromLocal(w_loc);
        const Le = self.lArea(ss.p, ss.n, ss.uv, w, swl, null, null);
        out.L = Le;
        out.ray = vm.spawnRay(ss.p, ss.p_err, ss.n, time, w, self.medium_id);
        out.p_light = ss.p;
        out.p_light_err = ss.p_err;
        out.n_light = ss.n;
        out.uv_light = ss.uv;
        out.has_surface_normal = true;
        out.pdf_pos = ss.pdf;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    pub fn pdfLePos(self: *const DiffuseAreaLight, n: Vec3, uv: Vec2, w: Vec3) LightPdfLe {
        const ppos = self.shape.pdfArea(uv);
        const pdir = if (self.two_sided)
            (samp.cosineHemispherePdf(Vec3.absDotNormal(w, n)) * 0.5)
        else
            samp.cosineHemispherePdf(types.fmax(0.0, Vec3.dotNormal(w, n)));
        return .{ .pdf_pos = ppos, .pdf_dir = pdir };
    }

    pub fn phi(self: *const DiffuseAreaLight, swl: *const SampledWavelengths) SampledSpectrum {
        const L_avg: SampledSpectrum = if (self.image) |*im| blk: {
            const w = im.width;
            const h = im.height;
            var sum = spec.specZero();
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                var x: i32 = 0;
                while (x < w) : (x += 1) {
                    const rgb = Vec3.init(
                        types.fmax(0.0, imgGetChannel(im, x, y, 0, .clamp)),
                        types.fmax(0.0, imgGetChannel(im, x, y, 1, .clamp)),
                        types.fmax(0.0, imgGetChannel(im, x, y, 2, .clamp)),
                    );
                    sum += spec.rgbIlluminantSample(self.image_cs, rgb, swl);
                }
            }
            break :blk sum * spec.specSplat(self.scale / @as(Float, @floatFromInt(@as(i64, w) * @as(i64, h))));
        } else self.L_emit.sampleTabulated(swl) * spec.specSplat(self.scale);

        const mult = types.pi * (if (self.two_sided) @as(Float, 2.0) else @as(Float, 1.0)) * self.shape.area;
        return L_avg * spec.specSplat(mult);
    }

    pub fn bounds(self: *const DiffuseAreaLight) LightBounds {
        var p_phi: Float = 0.0;
        if (self.image) |*im| {
            const w = im.width;
            const h = im.height;
            // DiffuseAreaLight::Bounds adds channels individually, not per-texel averages.
            // Single-channel inputs replicate gray.
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                var x: i32 = 0;
                while (x < w) : (x += 1) {
                    var c: i32 = 0;
                    while (c < 3) : (c += 1) {
                        p_phi += imgGetChannel(im, x, y, if (im.n_channels == 1) 0 else c, .clamp);
                    }
                }
            }
            p_phi /= @as(Float, @floatFromInt(3 * @as(i64, w) * @as(i64, h)));
        } else {
            p_phi = lightEmissionPeak(&self.L_emit);
        }
        p_phi *= self.scale * self.shape.area * types.pi;
        const nb = self.shape.normalBounds();
        return LightBounds.init(self.shape.bounds(), nb.w, p_phi, nb.cos_theta, m.cfCos(types.pi_over_2), self.two_sided);
    }
};

// ============================================================================
// 7. Unified Light Tagged Union & LightStore
// ============================================================================

pub const Light = union(LightKind) {
    point: PointLight,
    distant: DistantLight,
    spot: SpotLight,
    projection: ProjectionLight,
    goniometric: GoniometricLight,
    uniform_infinite: UniformInfiniteLight,
    image_infinite: ImageInfiniteLight,
    portal_image_infinite: PortalImageInfiniteLight,
    diffuse_area: DiffuseAreaLight,

    pub fn initPoint(render_from_light: Transform, I: SpecParam, scale: Float, medium_id: i32) Light {
        return .{ .point = PointLight.init(render_from_light, I, scale, medium_id) };
    }

    pub fn initDistant(render_from_light: Transform, L_emit: SpecParam, scale: Float) Light {
        return .{ .distant = DistantLight.init(render_from_light, L_emit, scale) };
    }

    pub fn initSpot(
        render_from_light: Transform,
        I: SpecParam,
        scale: Float,
        total_width_deg: Float,
        falloff_start_deg: Float,
        medium_id: i32,
    ) Light {
        return .{ .spot = SpotLight.init(render_from_light, I, scale, total_width_deg, falloff_start_deg, medium_id) };
    }

    pub fn initProjection(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        image: Image,
        owns_image: bool,
        cs: ?*const RGBColorSpace,
        scale: Float,
        fov_deg: Float,
        medium_id: i32,
    ) Error!Light {
        return .{ .projection = try ProjectionLight.init(allocator, render_from_light, image, owns_image, cs, scale, fov_deg, medium_id) };
    }

    pub fn initGoniometric(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        I: SpecParam,
        scale: Float,
        image: Image,
        owns_image: bool,
        medium_id: i32,
    ) Error!Light {
        return .{ .goniometric = try GoniometricLight.init(allocator, render_from_light, I, scale, image, owns_image, medium_id) };
    }

    pub fn initUniformInfinite(render_from_light: Transform, L_emit: SpecParam, scale: Float) Light {
        return .{ .uniform_infinite = UniformInfiniteLight.init(render_from_light, L_emit, scale) };
    }

    pub fn initImageInfinite(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        image: Image,
        owns_image: bool,
        cs: ?*const RGBColorSpace,
        scale: Float,
    ) Error!Light {
        return .{ .image_infinite = try ImageInfiniteLight.init(allocator, render_from_light, image, owns_image, cs, scale) };
    }

    pub fn initPortalImageInfinite(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        equal_area_image: *const Image,
        cs: ?*const RGBColorSpace,
        scale: Float,
        portal: [4]Vec3,
    ) Error!Light {
        return .{ .portal_image_infinite = try PortalImageInfiniteLight.init(allocator, render_from_light, equal_area_image, cs, scale, portal) };
    }

    pub fn initDiffuseArea(
        allocator: std.mem.Allocator,
        render_from_light: Transform,
        shape: LightShape,
        L_emit: SpecParam,
        opt_image: ?*const Image,
        take_image_ownership: bool,
        image_cs: ?*const RGBColorSpace,
        scale: Float,
        two_sided: bool,
        alpha_tex_id: i32,
        alpha_const_zero: bool,
        medium_id: i32,
    ) !Light {
        return .{ .diffuse_area = try DiffuseAreaLight.init(
            allocator,
            render_from_light,
            shape,
            L_emit,
            opt_image,
            take_image_ownership,
            image_cs,
            scale,
            two_sided,
            alpha_tex_id,
            alpha_const_zero,
            medium_id,
        ) };
    }

    pub fn deinit(self: *Light, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .point => |*l| l.deinit(allocator),
            .distant => |*l| l.deinit(allocator),
            .spot => |*l| l.deinit(allocator),
            .projection => |*l| l.deinit(allocator),
            .goniometric => |*l| l.deinit(allocator),
            .uniform_infinite => |*l| l.deinit(allocator),
            .image_infinite => |*l| l.deinit(allocator),
            .portal_image_infinite => |*l| l.deinit(allocator),
            .diffuse_area => |*l| l.deinit(allocator),
        }
    }

    pub inline fn kind(self: *const Light) LightKind {
        return std.meta.activeTag(self.*);
    }

    pub inline fn lightType(self: *const Light) LightType {
        return switch (self.*) {
            .point => |*l| l.lightType(),
            .distant => |*l| l.lightType(),
            .spot => |*l| l.lightType(),
            .projection => |*l| l.lightType(),
            .goniometric => |*l| l.lightType(),
            .uniform_infinite => |*l| l.lightType(),
            .image_infinite => |*l| l.lightType(),
            .portal_image_infinite => |*l| l.lightType(),
            .diffuse_area => |*l| l.lightType(),
        };
    }

    pub inline fn isDelta(self: *const Light) bool {
        return self.lightType().isDelta();
    }

    pub inline fn mediumId(self: *const Light) i32 {
        return switch (self.*) {
            .point => |*l| l.medium_id,
            .spot => |*l| l.medium_id,
            .projection => |*l| l.medium_id,
            .goniometric => |*l| l.medium_id,
            .diffuse_area => |*l| l.medium_id,
            .distant, .uniform_infinite, .image_infinite, .portal_image_infinite => -1,
        };
    }

    pub fn preprocess(self: *Light, scene_bounds: Bounds3) void {
        switch (self.*) {
            .distant => |*l| l.preprocess(scene_bounds),
            .uniform_infinite => |*l| l.preprocess(scene_bounds),
            .image_infinite => |*l| l.preprocess(scene_bounds),
            .portal_image_infinite => |*l| l.preprocess(scene_bounds),
            else => {},
        }
    }

    // SampleLe checks the line. The first actual interaction determines
    // whether the light reached the interior before scattering.
    pub inline fn acceptsFirstScatter(self: *const Light, p: Vec3) bool {
        return switch (self.*) {
            .portal_image_infinite => |*l| Vec3.dot(l.portal[0].sub(p), l.portal_frame.z) > 0 and
                Vec3.dot(l.portal[2].sub(p), l.portal_frame.z) > 0,
            else => true,
        };
    }

    pub fn le(self: *const Light, ray: Ray, swl: *const SampledWavelengths) SampledSpectrum {
        return switch (self.*) {
            .uniform_infinite => |*l| l.le(swl),
            .image_infinite => |*l| l.le(ray, swl),
            .portal_image_infinite => |*l| l.le(ray, swl),
            else => spec.specZero(),
        };
    }

    pub fn lArea(
        self: *const Light,
        p: Vec3,
        n: Vec3,
        uv: Vec2,
        w: Vec3,
        swl: *const SampledWavelengths,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
    ) SampledSpectrum {
        return switch (self.*) {
            .diffuse_area => |*l| l.lArea(p, n, uv, w, swl, alpha_fn, alpha_ctx),
            else => spec.specZero(),
        };
    }

    pub fn sampleLi(
        self: *const Light,
        ctx: LightSampleContext,
        u: Vec2,
        swl: *const SampledWavelengths,
        allow_incomplete_pdf: bool,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
    ) LightLiSample {
        return switch (self.*) {
            .point => |*l| l.sampleLi(ctx, swl),
            .distant => |*l| l.sampleLi(ctx, swl),
            .spot => |*l| l.sampleLi(ctx, swl),
            .projection => |*l| l.sampleLi(ctx, swl),
            .goniometric => |*l| l.sampleLi(ctx, swl),
            .uniform_infinite => |*l| l.sampleLi(ctx, u, swl, allow_incomplete_pdf),
            .image_infinite => |*l| l.sampleLi(ctx, u, swl, allow_incomplete_pdf),
            .portal_image_infinite => |*l| l.sampleLi(ctx, u, swl),
            .diffuse_area => |*l| l.sampleLi(ctx, u, swl, alpha_fn, alpha_ctx),
        };
    }

    pub fn pdfLi(self: *const Light, ctx: LightSampleContext, wi: Vec3, allow_incomplete_pdf: bool) Float {
        return switch (self.*) {
            .point, .distant, .spot, .projection, .goniometric => 0.0,
            .uniform_infinite => |*l| l.pdfLi(allow_incomplete_pdf),
            .image_infinite => |*l| l.pdfLi(wi, allow_incomplete_pdf),
            .portal_image_infinite => |*l| l.pdfLi(ctx, wi),
            .diffuse_area => |*l| l.pdfLi(ctx, wi),
        };
    }

    /// BDPT/MLT emission density. wi points towards the light.
    pub fn infiniteOriginPdf(self: *const Light, origin: Vec3, wi: Vec3) Float {
        return switch (self.*) {
            .uniform_infinite, .image_infinite, .portal_image_infinite => self.pdfLeInf(Ray.init(Vec3.zero(), wi.neg(), 0, -1)).pdf_dir,
            else => self.pdfLi(LightSampleContext.point(origin, 0.0), wi, false),
        };
    }

    pub fn sampleLe(
        self: *const Light,
        u_pos: Vec2,
        u_dir: Vec2,
        swl: *const SampledWavelengths,
        time: Float,
        alpha_fn: ?AlphaEvalFn,
        alpha_ctx: ?*anyopaque,
    ) LightLeSample {
        return switch (self.*) {
            .point => |*l| l.sampleLe(u_pos, swl, time),
            .distant => |*l| l.sampleLe(u_pos, swl, time),
            .spot => |*l| l.sampleLe(u_pos, u_dir, swl, time),
            .projection => |*l| l.sampleLe(u_pos, swl, time),
            .goniometric => |*l| l.sampleLe(u_pos, swl, time),
            .uniform_infinite => |*l| l.sampleLe(u_pos, u_dir, swl, time),
            .image_infinite => |*l| l.sampleLe(u_pos, u_dir, swl, time),
            .portal_image_infinite => |*l| l.sampleLe(u_pos, u_dir, swl, time),
            .diffuse_area => |*l| l.sampleLe(u_pos, u_dir, swl, time, alpha_fn, alpha_ctx),
        };
    }

    pub fn pdfLePos(self: *const Light, p: Vec3, n: Vec3, uv: Vec2, w: Vec3) LightPdfLe {
        return switch (self.*) {
            .diffuse_area => |*l| l.pdfLePos(n, uv, w),
            else => self.pdfLeInf(Ray.init(p, w, 0.0, self.mediumId())),
        };
    }

    pub fn pdfLeInf(self: *const Light, ray: Ray) LightPdfLe {
        return switch (self.*) {
            .point => |*l| l.pdfLeInf(),
            .distant => |*l| l.pdfLeInf(),
            .spot => |*l| l.pdfLeInf(ray),
            .projection => |*l| l.pdfLeInf(ray),
            .goniometric => |*l| l.pdfLeInf(ray),
            .uniform_infinite => |*l| l.pdfLeInf(),
            .image_infinite => |*l| l.pdfLeInf(ray),
            .portal_image_infinite => |*l| l.pdfLeInf(ray),
            .diffuse_area => .{},
        };
    }

    pub fn phi(self: *const Light, swl: *const SampledWavelengths) SampledSpectrum {
        return switch (self.*) {
            .point => |*l| l.phi(swl),
            .distant => |*l| l.phi(swl),
            .spot => |*l| l.phi(swl),
            .projection => |*l| l.phi(swl),
            .goniometric => |*l| l.phi(swl),
            .uniform_infinite => |*l| l.phi(swl),
            .image_infinite => |*l| l.phi(swl),
            .portal_image_infinite => |*l| l.phi(swl),
            .diffuse_area => |*l| l.phi(swl),
        };
    }

    /// Returns LightBounds for finite lights, or null for infinite/distant lights.
    pub fn bounds(self: *const Light) ?LightBounds {
        return switch (self.*) {
            .distant, .uniform_infinite, .image_infinite, .portal_image_infinite => null,
            .point => |*l| l.bounds(),
            .spot => |*l| l.bounds(),
            .projection => |*l| l.bounds(),
            .goniometric => |*l| l.bounds(),
            .diffuse_area => |*l| l.bounds(),
        };
    }
};

pub const LightStore = struct {
    lights: std.ArrayList(Light) = .empty,
    infinite_light_indices: std.ArrayList(i32) = .empty,

    pub fn init() LightStore {
        return .{};
    }

    pub fn deinit(self: *LightStore, allocator: std.mem.Allocator) void {
        for (self.lights.items) |*l| l.deinit(allocator);
        self.lights.deinit(allocator);
        self.infinite_light_indices.deinit(allocator);
    }

    pub fn add(self: *LightStore, allocator: std.mem.Allocator, light: Light) !i32 {
        const idx: i32 = @intCast(self.lights.items.len);
        try self.lights.append(allocator, light);
        if (light.lightType() == .infinite) {
            try self.infinite_light_indices.append(allocator, idx);
        }
        return idx;
    }

    pub fn preprocessAll(self: *LightStore, scene_bounds: Bounds3) void {
        for (self.lights.items) |*l| l.preprocess(scene_bounds);
    }

    pub inline fn slice(self: *const LightStore) []const Light {
        return self.lights.items;
    }

    pub inline fn count(self: *const LightStore) usize {
        return self.lights.items.len;
    }

    pub inline fn get(self: *const LightStore, idx: i32) *const Light {
        return &self.lights.items[@intCast(idx)];
    }
};

// ============================================================================
// 8. All 4 Light Samplers (Uniform, Power AliasTable, 2-wide SIMD LightBVH, Exhaustive)
// ============================================================================

pub const LightSamplerKind = enum(u8) {
    uniform = 0,
    power,
    bvh,
    exhaustive,
};

pub const BVHBuildLight = struct {
    light_idx: i32 = -1,
    lb: LightBounds = LightBounds.empty(),
};

// v4 computes 1.f / count before promotion to Float.
pub inline fn uniformLightPmf(count: i32) Float {
    return @as(f32, 1.0) / @as(f32, @floatFromInt(count));
}

pub const UniformLightSampler = struct {
    n_lights: i32 = 0,

    pub fn init(n_lights: i32) UniformLightSampler {
        return .{ .n_lights = n_lights };
    }

    pub fn deinit(self: *UniformLightSampler, _: std.mem.Allocator) void {
        self.* = .{};
    }

    pub fn sampleNoCtx(self: *const UniformLightSampler, u_in: Float) ?SampledLight {
        if (self.n_lights <= 0) return null;
        const u = types.fclamp(u_in, 0.0, types.one_minus_eps);
        const idx = @min(@as(i32, @intFromFloat(u * @as(Float, @floatFromInt(self.n_lights)))), self.n_lights - 1);
        return .{ .light_idx = idx, .pmf = uniformLightPmf(self.n_lights) };
    }

    pub fn pmfNoCtx(self: *const UniformLightSampler, light_idx: i32) Float {
        if (self.n_lights <= 0 or light_idx < 0 or light_idx >= self.n_lights) return 0.0;
        return uniformLightPmf(self.n_lights);
    }

    pub inline fn sample(self: *const UniformLightSampler, _: LightSampleContext, u: Float) ?SampledLight {
        return self.sampleNoCtx(u);
    }

    pub inline fn pmf(self: *const UniformLightSampler, _: LightSampleContext, light_idx: i32) Float {
        return self.pmfNoCtx(light_idx);
    }
};

pub const PowerLightSampler = struct {
    n_lights: i32 = 0,
    alias: AliasTable = .{},

    pub fn init(allocator: std.mem.Allocator, lights: []const Light) !PowerLightSampler {
        const n = lights.len;
        if (n == 0) return .{ .n_lights = 0, .alias = .{} };

        const weights = try allocator.alloc(Float, n);
        defer allocator.free(weights);
        const swl = spec.sampleVisibleWavelengths(0.5);
        var sum: Float = 0.0;
        for (0..n) |idx| {
            const p_phi = spec.specSafeDiv(lights[idx].phi(&swl), swl.pdf);
            const w = types.fmax(0.0, spec.specAvg(p_phi));
            weights[idx] = w;
            sum += w;
        }
        if (sum == 0.0) {
            @memset(weights, 1.0);
        }
        const alias = try AliasTable.init(allocator, weights);
        return .{ .n_lights = @intCast(n), .alias = alias };
    }

    pub fn deinit(self: *PowerLightSampler, allocator: std.mem.Allocator) void {
        self.alias.deinit(allocator);
        self.* = .{};
    }

    pub fn sampleNoCtx(self: *const PowerLightSampler, u_in: Float) ?SampledLight {
        if (self.n_lights <= 0) return null;
        const u = types.fclamp(u_in, 0.0, types.one_minus_eps);
        if (self.alias.bins.len > 0) {
            var pmf_val: Float = 0.0;
            const idx = self.alias.sample(u, &pmf_val, null);
            return .{ .light_idx = @intCast(idx), .pmf = pmf_val };
        }
        const idx = @min(@as(i32, @intFromFloat(u * @as(Float, @floatFromInt(self.n_lights)))), self.n_lights - 1);
        return .{ .light_idx = idx, .pmf = uniformLightPmf(self.n_lights) };
    }

    pub fn pmfNoCtx(self: *const PowerLightSampler, light_idx: i32) Float {
        if (self.n_lights <= 0 or light_idx < 0 or light_idx >= self.n_lights) return 0.0;
        if (self.alias.bins.len > 0) return self.alias.pmf(@intCast(light_idx));
        return uniformLightPmf(self.n_lights);
    }

    pub inline fn sample(self: *const PowerLightSampler, _: LightSampleContext, u: Float) ?SampledLight {
        return self.sampleNoCtx(u);
    }

    pub inline fn pmf(self: *const PowerLightSampler, _: LightSampleContext, light_idx: i32) Float {
        return self.pmfNoCtx(light_idx);
    }
};

const light_buckets: usize = 12;

fn bvhEvaluateCost(b: LightBounds, bounds: Bounds3, dim: i32) Float {
    if (b.phi <= 0.0) return 0.0;
    const theta_o = m.cfSafeAcos(b.cos_theta_o);
    const theta_e = m.cfSafeAcos(b.cos_theta_e);
    const theta_w = types.fmin(theta_o + theta_e, types.pi);
    const sin_theta_o = m.cfSafeSqrt(1.0 - b.cos_theta_o * b.cos_theta_o);
    const M_omega = 2.0 * types.pi * (1.0 - b.cos_theta_o) +
        types.pi_over_2 * (2.0 * theta_w * sin_theta_o -
            m.cfCos(theta_o - 2.0 * theta_w) -
            2.0 * theta_o * sin_theta_o + b.cos_theta_o);
    const diag = bounds.diagonal();
    const dd = diag.comp(dim);
    const Kr = if (dd > 0.0) (diag.maxComp() / dd) else 1.0;
    return b.phi * M_omega * Kr * b.bounds.surfaceArea();
}

/// Use the same Float offset for both the histogram and partition.
inline fn lightBucket(centroids: Bounds3, item: *const BVHBuildLight, dim: i32) usize {
    const offset = centroids.offset(item.lb.centroid());
    const idx = @as(i32, @intFromFloat(@as(Float, @floatFromInt(light_buckets)) * offset.comp(dim)));
    return @intCast(std.math.clamp(idx, 0, @as(i32, light_buckets) - 1));
}

pub const BVHLightSampler = struct {
    n_lights: i32 = 0,
    all_light_bounds: Bounds3 = Bounds3.empty(),
    nodes: []LightBVHNode = &.{},
    siblings: []align(64) LightSiblingPair = &.{},
    infinite_lights: []i32 = &.{},
    light_bit_trails: []u64 = &.{},
    light_bvh_state: []u8 = &.{}, // 0 = zero-power/absent, 1 = in BVH, 2 = infinite

    const BuildRes = struct {
        node_idx: usize,
        lb: LightBounds,
    };

    const BuildCtx = struct {
        all_light_bounds: Bounds3,
        nodes: []LightBVHNode,
        next_node: usize,
        light_bit_trails: []u64,
        light_bvh_state: []u8,
    };

    fn buildRec(ctx: *BuildCtx, items: []BVHBuildLight, start: usize, end: usize, bit_trail: u64, depth: u32) BuildRes {
        if (end - start == 1) {
            const cb = CompactLightBounds.init(&items[start].lb, ctx.all_light_bounds);
            const lidx: usize = @intCast(items[start].light_idx);
            const nidx = ctx.next_node;
            ctx.next_node += 1;
            ctx.nodes[nidx] = .{
                .light_bounds = cb,
                .node_flags = .{ .child_or_light_index = @intCast(lidx), .is_leaf = 1 },
                .sibling_index = 0,
            };
            ctx.light_bit_trails[lidx] = bit_trail;
            ctx.light_bvh_state[lidx] = 1;
            return .{ .node_idx = nidx, .lb = items[start].lb };
        }

        var bounds = Bounds3.empty();
        var centroid_bounds = Bounds3.empty();
        for (start..end) |idx| {
            bounds = bounds.unionBox(items[idx].lb.bounds);
            centroid_bounds = centroid_bounds.unionPt(items[idx].lb.centroid());
        }

        var min_cost = types.inf;
        var min_split_bucket: usize = 0;
        var min_split_dim: i32 = -1;

        // At depth 30, balancing i32 light counts needs at most 31 more bits.
        if (depth < 30) {
            var dim: i32 = 0;
            while (dim < 3) : (dim += 1) {
                if (centroid_bounds.pmax.comp(dim) == centroid_bounds.pmin.comp(dim)) continue;
                var bucket_lb: [light_buckets]LightBounds = @splat(LightBounds.empty());
                for (start..end) |idx| {
                    const b = lightBucket(centroid_bounds, &items[idx], dim);
                    bucket_lb[b] = LightBounds.unionBounds(bucket_lb[b], items[idx].lb);
                }

                // v4 accumulates bucket 0, but compares splits only at 1..10.
                for (1..light_buckets - 1) |split_i| {
                    var b0 = LightBounds.empty();
                    var b1 = LightBounds.empty();
                    for (0..split_i + 1) |j| {
                        b0 = LightBounds.unionBounds(b0, bucket_lb[j]);
                    }
                    for (split_i + 1..light_buckets) |j| {
                        b1 = LightBounds.unionBounds(b1, bucket_lb[j]);
                    }
                    const cost = bvhEvaluateCost(b0, bounds, dim) + bvhEvaluateCost(b1, bounds, dim);
                    if (cost > 0.0 and cost < min_cost) {
                        min_cost = cost;
                        min_split_bucket = split_i;
                        min_split_dim = dim;
                    }
                }
            }
        }

        var mid: usize = undefined;
        if (min_split_dim == -1) {
            mid = start + (end - start) / 2;
        } else {
            // Match the two-ended std::partition used for v4. Moving an item
            // already on its correct side changes subsequent equal splits.
            var lo = start;
            var hi = end;
            while (lo < hi) {
                while (lo < hi and lightBucket(centroid_bounds, &items[lo], min_split_dim) <= min_split_bucket) {
                    lo += 1;
                }
                while (lo < hi and lightBucket(centroid_bounds, &items[hi - 1], min_split_dim) > min_split_bucket) {
                    hi -= 1;
                }
                if (lo == hi) break;
                hi -= 1;
                const tmp = items[lo];
                items[lo] = items[hi];
                items[hi] = tmp;
                lo += 1;
            }
            mid = lo;
            if (mid == start or mid == end) {
                mid = start + (end - start) / 2;
            }
        }

        const node_idx = ctx.next_node;
        ctx.next_node += 1;
        const c0 = buildRec(ctx, items, start, mid, bit_trail, depth + 1);
        const bit_shift: u6 = @intCast(depth);
        const c1 = buildRec(ctx, items, mid, end, bit_trail | (@as(u64, 1) << bit_shift), depth + 1);

        const lb = LightBounds.unionBounds(c0.lb, c1.lb);
        const cb = CompactLightBounds.init(&lb, ctx.all_light_bounds);
        ctx.nodes[node_idx] = .{
            .light_bounds = cb,
            .node_flags = .{ .child_or_light_index = @intCast(c1.node_idx), .is_leaf = 0 },
            .sibling_index = 0,
        };
        return .{ .node_idx = node_idx, .lb = lb };
    }

    fn prepareSiblings(self: *BVHLightSampler, allocator: std.mem.Allocator, n_pairs: usize) !void {
        if (n_pairs == 0) return;
        const sibs = try mem.allocAligned64(LightSiblingPair, allocator, n_pairs);
        var idx: u32 = 0;
        for (self.nodes, 0..) |*node, ni| {
            if (node.node_flags.is_leaf != 0) continue;
            node.sibling_index = idx;
            const s = &sibs[idx];
            idx += 1;
            inline for (0..2) |k| {
                const child_idx: usize = if (k == 1)
                    @intCast(node.node_flags.child_or_light_index)
                else
                    (ni + 1);
                const b = &self.nodes[child_idx].light_bounds;
                const b_world = b.bounds(self.all_light_bounds);
                const bs = bounds3BoundingSphere(b_world);
                s.cx[k] = bs.center.x;
                s.cy[k] = bs.center.y;
                s.cz[k] = bs.center.z;
                // BoundSubtendedDirections and the distance clamp use different
                // radii once the center has been rounded to Float.
                s.rad2[k] = bs.radius * bs.radius;
                s.radius[k] = b_world.diagonal().len() * 0.5;
                const w = b.w.decode();
                s.wx[k] = w.x;
                s.wy[k] = w.y;
                s.wz[k] = w.z;
                s.cos_o[k] = clbDecodeCos(b.flags.q_cos_theta_o);
                s.cos_e[k] = clbDecodeCos(b.flags.q_cos_theta_e);
                s.phi[k] = b.phi;
                s.two_sided[k] = @floatFromInt(b.flags.two_sided);
            }
            const sin2 = @as(LightPair, @splat(1.0)) - s.cos_o * s.cos_o;
            s.sin_o = @sqrt(@max(sin2, @as(LightPair, @splat(0.0))));
        }
        self.siblings = sibs;
    }

    pub fn init(allocator: std.mem.Allocator, lights: []const Light) !BVHLightSampler {
        var ls = BVHLightSampler{ .n_lights = @intCast(lights.len) };
        if (lights.len == 0) return ls;
        errdefer ls.deinit(allocator);

        ls.light_bit_trails = try allocator.alloc(u64, lights.len);
        @memset(ls.light_bit_trails, 0);
        ls.light_bvh_state = try allocator.alloc(u8, lights.len);
        @memset(ls.light_bvh_state, 0);

        const inf_tmp = try allocator.alloc(i32, lights.len);
        defer allocator.free(inf_tmp);
        const bvh_lights = try allocator.alloc(BVHBuildLight, lights.len);
        defer allocator.free(bvh_lights);

        var n_inf: usize = 0;
        var n_bvh: usize = 0;
        for (lights, 0..) |*l, idx| {
            if (l.bounds()) |lb| {
                if (lb.phi > 0.0) {
                    bvh_lights[n_bvh] = .{ .light_idx = @intCast(idx), .lb = lb };
                    n_bvh += 1;
                    ls.all_light_bounds = ls.all_light_bounds.unionBox(lb.bounds);
                }
            } else {
                inf_tmp[n_inf] = @intCast(idx);
                n_inf += 1;
                ls.light_bvh_state[idx] = 2;
            }
        }

        if (n_inf > 0) {
            ls.infinite_lights = try allocator.dupe(i32, inf_tmp[0..n_inf]);
        }

        if (n_bvh > 0) {
            const total_nodes = 2 * n_bvh - 1;
            ls.nodes = try allocator.alloc(LightBVHNode, total_nodes);
            var bctx = BuildCtx{
                .all_light_bounds = ls.all_light_bounds,
                .nodes = ls.nodes,
                .next_node = 0,
                .light_bit_trails = ls.light_bit_trails,
                .light_bvh_state = ls.light_bvh_state,
            };
            _ = buildRec(&bctx, bvh_lights, 0, n_bvh, 0, 0);
            std.debug.assert(bctx.next_node == total_nodes);
            try ls.prepareSiblings(allocator, n_bvh - 1);
        }

        return ls;
    }

    pub fn deinit(self: *BVHLightSampler, allocator: std.mem.Allocator) void {
        if (self.nodes.len > 0) allocator.free(self.nodes);
        if (self.siblings.len > 0) mem.freeAligned64(allocator, self.siblings);
        if (self.infinite_lights.len > 0) allocator.free(self.infinite_lights);
        if (self.light_bit_trails.len > 0) allocator.free(self.light_bit_trails);
        if (self.light_bvh_state.len > 0) allocator.free(self.light_bvh_state);
        self.* = .{};
    }

    pub fn sampleNoCtx(self: *const BVHLightSampler, u_in: Float) ?SampledLight {
        if (self.n_lights <= 0) return null;
        const u = types.fclamp(u_in, 0.0, types.one_minus_eps);
        const idx = @min(@as(i32, @intFromFloat(u * @as(Float, @floatFromInt(self.n_lights)))), self.n_lights - 1);
        return .{ .light_idx = idx, .pmf = uniformLightPmf(self.n_lights) };
    }

    pub fn pmfNoCtx(self: *const BVHLightSampler, light_idx: i32) Float {
        if (self.n_lights <= 0 or light_idx < 0 or light_idx >= self.n_lights) return 0.0;
        return uniformLightPmf(self.n_lights);
    }

    pub fn sample(self: *const BVHLightSampler, ctx: LightSampleContext, u_in: Float) ?SampledLight {
        if (self.n_lights <= 0) return null;
        var u = types.fclamp(u_in, 0.0, types.one_minus_eps);
        const n_inf = self.infinite_lights.len;
        const has_bvh = self.nodes.len > 0;
        const denom: Float = @floatFromInt(n_inf + @as(usize, if (has_bvh) 1 else 0));
        if (denom <= 0.0) return null;
        const p_inf: Float = @as(Float, @floatFromInt(n_inf)) / denom;

        if (u < p_inf) {
            const u_inf = types.fmin(u / p_inf, types.one_minus_eps);
            const idx: usize = @min(@as(usize, @intFromFloat(u_inf * @as(Float, @floatFromInt(n_inf)))), n_inf - 1);
            return .{
                .light_idx = self.infinite_lights[idx],
                .pmf = p_inf / @as(Float, @floatFromInt(n_inf)),
            };
        }

        if (!has_bvh) return null;
        u = types.fmin((u - p_inf) / (1.0 - p_inf), types.one_minus_eps);
        var node_idx: usize = 0;
        var pmf_val: Float = 1.0 - p_inf;
        const has_normal = lightHasReceiverNormal(ctx.ns);

        while (true) {
            const node = &self.nodes[node_idx];
            if (node.node_flags.is_leaf == 0) {
                const ci = clbImportance2(&self.siblings[node.sibling_index], ctx.p, ctx.ns, has_normal);
                var ci0 = ci[0];
                var ci1 = ci[1];
                var sum_w = ci0 + ci1;
                if (m.cfIsinf(sum_w)) {
                    ci0 *= 0.5;
                    ci1 *= 0.5;
                    sum_w = ci0 + ci1;
                }
                if (!(sum_w > 0.0)) return null;
                // Bit-identical inline 2-element sampleDiscrete
                var up = u * sum_w;
                if (up == sum_w) up = vm.nextFloatDown(up);
                if (ci0 > up) {
                    const node_pmf = ci0 / sum_w;
                    if (!(node_pmf > 0.0)) return null;
                    pmf_val *= node_pmf;
                    u = types.fmin(up / ci0, types.one_minus_eps);
                    node_idx = node_idx + 1;
                } else {
                    const node_pmf = ci1 / sum_w;
                    if (!(node_pmf > 0.0)) return null;
                    pmf_val *= node_pmf;
                    u = types.fmin((up - ci0) / ci1, types.one_minus_eps);
                    node_idx = @intCast(node.node_flags.child_or_light_index);
                }
            } else {
                if (node_idx == 0 and
                    !(node.light_bounds.importance(ctx.p, ctx.ns, self.all_light_bounds) > 0.0))
                {
                    return null;
                }
                return .{
                    .light_idx = @intCast(node.node_flags.child_or_light_index),
                    .pmf = pmf_val,
                };
            }
        }
    }

    pub fn pmf(self: *const BVHLightSampler, ctx: LightSampleContext, light_idx: i32) Float {
        if (self.n_lights <= 0 or light_idx < 0 or light_idx >= self.n_lights) return 0.0;
        const uidx: usize = @intCast(light_idx);
        const state = self.light_bvh_state[uidx];
        if (state == 0) return 0.0;
        const n_inf = self.infinite_lights.len;
        const has_bvh = self.nodes.len > 0;
        const denom: Float = @floatFromInt(n_inf + @as(usize, if (has_bvh) 1 else 0));
        if (denom <= 0.0) return 0.0;
        const n_inf_f: Float = @floatFromInt(n_inf);
        const p_inf = n_inf_f / denom;
        if (state == 2) return p_inf / n_inf_f;

        var bit_trail = self.light_bit_trails[uidx];
        var pmf_val: Float = 1.0 - p_inf;
        var node_idx: usize = 0;
        const has_normal = lightHasReceiverNormal(ctx.ns);

        while (true) {
            const node = &self.nodes[node_idx];
            if (node.node_flags.is_leaf != 0) {
                if (node_idx == 0 and
                    !(node.light_bounds.importance(ctx.p, ctx.ns, self.all_light_bounds) > 0.0))
                {
                    return 0.0;
                }
                return pmf_val;
            }
            const ci = clbImportance2(&self.siblings[node.sibling_index], ctx.p, ctx.ns, has_normal);
            const bit = bit_trail & 1;
            var ci0 = ci[0];
            var ci1 = ci[1];
            var sum = ci0 + ci1;
            if (m.cfIsinf(sum)) {
                ci0 *= 0.5;
                ci1 *= 0.5;
                sum = ci0 + ci1;
            }
            const cib = if (bit != 0) ci1 else ci0;
            if (!(sum > 0.0) or !(cib > 0.0)) return 0.0;
            pmf_val *= cib / sum;
            node_idx = if (bit != 0) @intCast(node.node_flags.child_or_light_index) else (node_idx + 1);
            bit_trail >>= 1;
        }
    }
};

pub const ExhaustiveLightSampler = struct {
    n_lights: i32 = 0,
    bounded: []BVHBuildLight = &.{},
    infinite_lights: []i32 = &.{},
    light_state: []u8 = &.{}, // 0 = bounded, 2 = infinite

    pub fn init(allocator: std.mem.Allocator, lights: []const Light) !ExhaustiveLightSampler {
        var ls = ExhaustiveLightSampler{ .n_lights = @intCast(lights.len) };
        if (lights.len == 0) return ls;
        errdefer ls.deinit(allocator);

        ls.light_state = try allocator.alloc(u8, lights.len);
        @memset(ls.light_state, 0);

        const inf_tmp = try allocator.alloc(i32, lights.len);
        defer allocator.free(inf_tmp);
        const bnd_tmp = try allocator.alloc(BVHBuildLight, lights.len);
        defer allocator.free(bnd_tmp);

        var n_inf: usize = 0;
        var n_bnd: usize = 0;
        for (lights, 0..) |*l, idx| {
            if (l.bounds()) |lb| {
                // Exhaustive retains uncompressed bounds in scene order, even for black lights.
                bnd_tmp[n_bnd] = .{ .light_idx = @intCast(idx), .lb = lb };
                n_bnd += 1;
            } else {
                inf_tmp[n_inf] = @intCast(idx);
                n_inf += 1;
                ls.light_state[idx] = 2;
            }
        }

        if (n_inf > 0) {
            ls.infinite_lights = try allocator.dupe(i32, inf_tmp[0..n_inf]);
        }
        if (n_bnd > 0) {
            ls.bounded = try allocator.dupe(BVHBuildLight, bnd_tmp[0..n_bnd]);
        }
        return ls;
    }

    pub fn deinit(self: *ExhaustiveLightSampler, allocator: std.mem.Allocator) void {
        if (self.bounded.len > 0) allocator.free(self.bounded);
        if (self.infinite_lights.len > 0) allocator.free(self.infinite_lights);
        if (self.light_state.len > 0) allocator.free(self.light_state);
        self.* = .{};
    }

    pub fn sampleNoCtx(self: *const ExhaustiveLightSampler, u_in: Float) ?SampledLight {
        if (self.n_lights <= 0) return null;
        const u = types.fclamp(u_in, 0.0, types.one_minus_eps);
        const idx = @min(@as(i32, @intFromFloat(u * @as(Float, @floatFromInt(self.n_lights)))), self.n_lights - 1);
        return .{ .light_idx = idx, .pmf = uniformLightPmf(self.n_lights) };
    }

    pub fn pmfNoCtx(self: *const ExhaustiveLightSampler, light_idx: i32) Float {
        if (self.n_lights <= 0 or light_idx < 0 or light_idx >= self.n_lights) return 0.0;
        return uniformLightPmf(self.n_lights);
    }

    /// WeightedReservoirSampler in v4. A black light still consumes a draw.
    /// For a PMF lookup, sum exactly the same weights without advancing any RNG.
    fn exhaustiveProbability(
        self: *const ExhaustiveLightSampler,
        ctx: LightSampleContext,
        index: *i32,
        rng: ?*PbrtRNG,
    ) Float {
        var sum: Float = 0.0;
        var selected: Float = 0.0;
        for (self.bounded) |*item| {
            const w = item.lb.importance(ctx.p, ctx.n);
            sum += w;
            if (rng) |r| {
                const u = r.nextFloat();
                if (sum > 0.0 and u < w / sum) {
                    index.* = item.light_idx;
                    selected = w;
                }
            } else if (item.light_idx == index.*) {
                selected = w;
            }
        }
        return if (sum > 0.0) (selected / sum) else 0.0;
    }

    pub fn sample(self: *const ExhaustiveLightSampler, ctx: LightSampleContext, u_in: Float) ?SampledLight {
        if (self.n_lights <= 0) return null;
        var u = types.fclamp(u_in, 0.0, types.one_minus_eps);
        const n_inf = self.infinite_lights.len;
        const has_bounded = self.bounded.len > 0;
        const denom: Float = @floatFromInt(n_inf + @as(usize, if (has_bounded) 1 else 0));
        if (denom <= 0.0) return null;
        const p_inf: Float = @as(Float, @floatFromInt(n_inf)) / denom;

        if (u < p_inf) {
            const u_inf = types.fmin(u / p_inf, types.one_minus_eps);
            const idx: usize = @min(@as(usize, @intFromFloat(u_inf * @as(Float, @floatFromInt(n_inf)))), n_inf - 1);
            return .{
                .light_idx = self.infinite_lights[idx],
                .pmf = p_inf / @as(Float, @floatFromInt(n_inf)),
            };
        }

        if (!has_bounded) return null;
        u = types.fmin((u - p_inf) / (1.0 - p_inf), types.one_minus_eps);
        const seed = vm.mixBits(@as(u64, types.floatToBits(u)));
        var rng = PbrtRNG.init(seed, vm.mixBits(seed));
        var id: i32 = -1;
        const q = self.exhaustiveProbability(ctx, &id, &rng);
        if (id < 0) return null;
        return .{ .light_idx = id, .pmf = (1.0 - p_inf) * q };
    }

    pub fn pmf(self: *const ExhaustiveLightSampler, ctx: LightSampleContext, light_idx: i32) Float {
        if (self.n_lights <= 0 or light_idx < 0 or light_idx >= self.n_lights) return 0.0;
        const ni = self.infinite_lights.len;
        const denom: Float = @floatFromInt(ni + @as(usize, if (self.bounded.len > 0) 1 else 0));
        if (denom <= 0.0) return 0.0;
        const ni_f: Float = @floatFromInt(ni);
        const p_inf = ni_f / denom;
        if (self.light_state[@intCast(light_idx)] == 2) return p_inf / ni_f;
        var idx_mut = light_idx;
        const q = self.exhaustiveProbability(ctx, &idx_mut, null);
        // v4 uses a double literal in the PMF (but not in Sample).
        return @floatCast(@as(f64, @floatCast(q)) * (1.0 - @as(f64, @floatCast(p_inf))));
    }
};

pub const LightSampler = union(LightSamplerKind) {
    uniform: UniformLightSampler,
    power: PowerLightSampler,
    bvh: BVHLightSampler,
    exhaustive: ExhaustiveLightSampler,

    pub fn init(allocator: std.mem.Allocator, kind: LightSamplerKind, lights: []const Light) !LightSampler {
        return switch (kind) {
            .uniform => .{ .uniform = UniformLightSampler.init(@intCast(lights.len)) },
            .power => .{ .power = try PowerLightSampler.init(allocator, lights) },
            .bvh => .{ .bvh = try BVHLightSampler.init(allocator, lights) },
            .exhaustive => .{ .exhaustive = try ExhaustiveLightSampler.init(allocator, lights) },
        };
    }

    pub fn deinit(self: *LightSampler, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .uniform => |*ls| ls.deinit(allocator),
            .power => |*ls| ls.deinit(allocator),
            .bvh => |*ls| ls.deinit(allocator),
            .exhaustive => |*ls| ls.deinit(allocator),
        }
    }

    pub inline fn sample(self: *const LightSampler, ctx: LightSampleContext, u: Float) ?SampledLight {
        return switch (self.*) {
            .uniform => |*ls| ls.sample(ctx, u),
            .power => |*ls| ls.sample(ctx, u),
            .bvh => |*ls| ls.sample(ctx, u),
            .exhaustive => |*ls| ls.sample(ctx, u),
        };
    }

    pub inline fn pmf(self: *const LightSampler, ctx: LightSampleContext, light_idx: i32) Float {
        return switch (self.*) {
            .uniform => |*ls| ls.pmf(ctx, light_idx),
            .power => |*ls| ls.pmf(ctx, light_idx),
            .bvh => |*ls| ls.pmf(ctx, light_idx),
            .exhaustive => |*ls| ls.pmf(ctx, light_idx),
        };
    }

    pub inline fn sampleNoCtx(self: *const LightSampler, u: Float) ?SampledLight {
        return switch (self.*) {
            .uniform => |*ls| ls.sampleNoCtx(u),
            .power => |*ls| ls.sampleNoCtx(u),
            .bvh => |*ls| ls.sampleNoCtx(u),
            .exhaustive => |*ls| ls.sampleNoCtx(u),
        };
    }

    pub inline fn pmfNoCtx(self: *const LightSampler, light_idx: i32) Float {
        return switch (self.*) {
            .uniform => |*ls| ls.pmfNoCtx(light_idx),
            .power => |*ls| ls.pmfNoCtx(light_idx),
            .bvh => |*ls| ls.pmfNoCtx(light_idx),
            .exhaustive => |*ls| ls.pmfNoCtx(light_idx),
        };
    }
};

// ============================================================================
// Unit Tests (FP32 & FP64)
// ============================================================================

test "disk and patch light normal cones match v4" {
    const t = std.testing;
    // DirectionCone and LightBounds each normalize the sheared normal once.
    var shear = Transform.identity();
    shear.m.m[2] = .{ -26, -45, 1, 0 };
    shear.m_inv.m[2] = .{ 26, 45, 1, 0 };
    const annulus = LightShape.disk(shear, 0, 1, 0, 360, true);
    const cone = annulus.normalBounds();
    const bounds = LightBounds.init(annulus.bounds(), cone.w, 1, cone.cos_theta, 0, false);
    try t.expectEqual(@as(Float, if (Float == f64) -0x1.0018400925effp-1 else -0x1.001840p-1), cone.w.x);
    try t.expectEqual(@as(Float, if (Float == f64) -0x1.0018400925f00p-1 else -0x1.001842p-1), bounds.w.x);

    const patch = LightShape.blp(Vec3.zero(), Vec3.init(2, 0, 0), Vec3.init(0, 2, 0), Vec3.init(2.6875, 2, -1.5), null, null, 0, false);
    const nb = patch.normalBounds();
    try t.expectEqual(@as(Float, if (Float == f64) 0x1.fc81ce7648c0ap-3 else 0x1.fc81ccp-3), nb.w.x);
    try t.expectEqual(@as(Float, if (Float == f64) 0x1.d19432d132978p-1 else 0x1.d19434p-1), nb.cos_theta);
    try t.expectEqual(@as(Float, if (Float == f64) 0x1.500747ce0cc98p+2 else 0x1.500746p+2), patch.area);
}

test "OctahedralVector, SmoothStep, SummedAreaTable & WindowedPC2D" {
    const t = std.testing;
    const alloc = t.allocator;

    // OctahedralVector round-trip across all 8 octants
    const dirs = [_]Vec3{
        Vec3.init(1, 0, 0),
        Vec3.init(-1, 0, 0),
        Vec3.init(0, 1, 0),
        Vec3.init(0, -1, 0),
        Vec3.init(0, 0, 1),
        Vec3.init(0, 0, -1),
        Vec3.init(1, 2, 3).norm(),
        Vec3.init(-3, 2, -1).norm(),
        Vec3.init(-1, -4, -2).norm(),
    };
    for (dirs) |d| {
        const dec = OctahedralVector.encode(d).decode();
        try t.expectApproxEqAbs(d.x, dec.x, 1e-4);
        try t.expectApproxEqAbs(d.y, dec.y, 1e-4);
        try t.expectApproxEqAbs(d.z, dec.z, 1e-4);
    }

    // SmoothStep & sampleSmoothStep / smoothStepPdf
    try t.expectEqual(@as(Float, 0.0), smoothStep(0.1, 0.2, 0.8));
    try t.expectEqual(@as(Float, 1.0), smoothStep(0.9, 0.2, 0.8));
    try t.expectApproxEqAbs(@as(Float, 0.5), smoothStep(0.5, 0.2, 0.8), 1e-6);
    var sum_pdf: Float = 0.0;
    const n_bins: usize = 200;
    for (0..n_bins) |k| {
        const uu = (@as(Float, @floatFromInt(k)) + 0.5) / @as(Float, @floatFromInt(n_bins));
        const x = sampleSmoothStep(uu, 0.2, 0.8);
        try t.expect(x >= 0.2 and x <= 0.8);
        const px = smoothStepPdf(x, 0.2, 0.8);
        try t.expect(px > 0.0);
        // Also check PDF integrates to 1 via midpoint rule on [0.2, 0.8]
        const xm = types.flerp(uu, 0.2, 0.8);
        sum_pdf += smoothStepPdf(xm, 0.2, 0.8) * (0.6 / @as(Float, @floatFromInt(n_bins)));
    }
    try t.expectApproxEqAbs(@as(Float, 1.0), sum_pdf, 1e-3);

    // SummedAreaTable & WindowedPiecewiseConstant2D
    const vals = [_]Float{
        1.0, 2.0, 3.0, 4.0,
        2.0, 4.0, 6.0, 8.0,
        0.5, 1.0, 1.5, 2.0,
        3.0, 6.0, 9.0, 12.0,
    };
    var wpc = try WindowedPiecewiseConstant2D.init(alloc, &vals, 4, 4);
    defer wpc.deinit(alloc);

    const full = Bounds2{ .pmin = Vec2.init(0, 0), .pmax = Vec2.init(1, 1) };
    // Mean of vals = (10 + 20 + 5 + 30) / 16 = 65 / 16 = 4.0625
    try t.expectApproxEqAbs(@as(Float, 4.0625), wpc.sat.integral(full), 1e-5);

    const win = Bounds2{ .pmin = Vec2.init(0.25, 0.25), .pmax = Vec2.init(0.75, 0.75) };
    // Inner 2x2: (4 + 6 + 1 + 1.5) / 16 = 12.5 / 16 = 0.78125
    try t.expectApproxEqAbs(@as(Float, 0.78125), wpc.sat.integral(win), 1e-5);

    var rng = PbrtRNG.init(42, 7);
    for (0..64) |_| {
        const s = wpc.sample(Vec2.init(rng.nextFloat(), rng.nextFloat()), win) orelse unreachable;
        try t.expect(s.p.x >= win.pmin.x - 1e-6 and s.p.x <= win.pmax.x + 1e-6);
        try t.expect(s.p.y >= win.pmin.y - 1e-6 and s.p.y <= win.pmax.y + 1e-6);
        try t.expectApproxEqRel(s.pdf, wpc.pdf(s.p, win), 1e-5);
    }
    try t.expectEqual(@as(Float, 0.0), wpc.pdf(Vec2.init(0.05, 0.05), win));
    try t.expect(wpc.windowDensity(Vec2.init(0.05, 0.05), win) > 0.0);
}

test "curved area light rounding before and after a transform" {
    // v4 SampleLe and SampleLi on a rotated, translated emitter.
    const t = Transform.translate(Vec3.init(0.375, 1.4, -3.25)).compose(Transform.rotateY(23));
    const u = Vec2.init(39.5 / 64.0, 6.5 / 64.0);
    const emitters = [_]LightShape{
        LightShape.sphere(t, 0.7, -0.7, 0.7, 360, false),
        LightShape.cylinder(t, 0.7, -2, 2, 300, false),
    };
    const unit: Float = if (Float == f64) 0x1p-50 else 0x1p-21;
    const v: Float = if (Float == f64) 0x1.5269312fca13cp-1 else 0x1.52692ap-1;
    for (emitters, 0..) |shape, i| {
        const s = shape.sampleArea(u);
        try std.testing.expect(s.valid);
        try std.testing.expectEqual(unit, s.p_err.x);
        try std.testing.expectEqual(if (i == 0) 1.25 * unit else unit, s.p_err.y);
        try std.testing.expectEqual(2 * unit, s.p_err.z);
    }
    const li = emitters[0].sampleFromCtx(LightSampleContext.point(Vec3.init(0.25, 0.5, 0.75), 0), u);
    try std.testing.expect(li.valid);
    try std.testing.expectEqual(v, li.uv.y);
    try std.testing.expectEqual(unit / 32, li.p_err.x);
    try std.testing.expectEqual(1.25 * unit, li.p_err.y);
    try std.testing.expectEqual(2 * unit, li.p_err.z);

    // The sphere side test must not apply the old interval a second time.
    const n = Vec3.init(0, 0, 1);
    var ctx = LightSampleContext.surface(n, Vec3.init(unit, unit, unit), n, n, 0);
    ctx.offset(n);
    try std.testing.expect(ctx.p.z > 1 and ctx.p_err.lenSq() == 0);
    try std.testing.expect(ctx.n.z == 1 and ctx.ns.z == 1);
}

test "patch light rounding for rectangular and warped emitters" {
    // v4 PDF_Li, sampled normal.x and endpoint error.y. Only the area
    // sampler constructs a Point3fi from all four control points.
    const expected: [3][3]Float = if (Float == f64) .{
        .{ 0x1.051a470f191a0p+2, 0, 0 },
        .{ 0x1.86e84529dffbfp+2, 0x1.38255b9fe8b4p-11, 0x1.cp-47 },
        .{ 0x1.dad2064bd8cfep+2, 0x1.0eb03cc4450dp-2, 0x1.cp-47 },
    } else .{
        .{ 0x1.051a7ap+2, 0, 0 },
        .{ 0x1.86e846p+2, 0x1.382aa0p-11, 0x1.bp-18 },
        .{ 0x1.dad1fcp+2, 0x1.0eb044p-2, 0x1.cp-18 },
    };
    const p = [_]Vec3{ Vec3.init(-3.625, 0, -2), Vec3.init(-4, 0, -4), Vec3.init(-3.875, 0, -0.625) };
    const u = [_]Vec2{ Vec2.init(219.5, 194.5), Vec2.init(0.5, 0.5), Vec2.init(73.5, 236.5) };
    const swl = spec.sampleVisibleWavelengths(0.5);
    for (expected, 0..) |row, i| {
        const shape = LightShape.blp(Vec3.init(-2, 4, -1), Vec3.init(1, 4, -1), Vec3.init(-2, 4, 1), Vec3.init(1, if (i == 0) 4 else 4.9, 1), null, null, 0, false);
        var light = try Light.initDiffuseArea(std.testing.allocator, Transform.identity(), shape, SpecParam.constant(1), null, false, null, 1, true, -1, false, -1);
        defer light.deinit(std.testing.allocator);
        const n = Vec3.init(if (i == 2) 0 else -1, 2, -1).norm();
        const ctx = LightSampleContext.surface(p[i], Vec3.zero(), n, n, 0);
        const s = light.sampleLi(ctx, Vec2.init(u[i].x / 257, u[i].y / 257), &swl, false, null, null);
        try std.testing.expect(s.valid);
        try std.testing.expectEqual(row[0], light.pdfLi(ctx, s.wi, false));
        try std.testing.expectEqual(row[1], s.n_light.x);
        try std.testing.expectEqual(row[2], s.p_light_err.y);
    }
}

test "triangle fallback divides by the rounded solid angle Jacobian" {
    var positions = [_]Vec3{ Vec3.init(-1, -1, 223), Vec3.init(1, -1, 223), Vec3.init(0, 1, 223) };
    var indices = [_]i32{ 0, 1, 2 };
    const mesh = shapes.TriangleMesh{ .p = &positions, .indices = &indices, .n_verts = 3, .n_tris = 1 };
    const ctx = shapes.ShapeSampleContext{};
    const u = Vec2.init(0.5, 0.5);
    const wi = Vec3.init(0, 0, 1);
    const jacobian: Float = 1.0 / (223.0 * 223.0);
    const expected: Float = 0.5 / jacobian;
    const sample = shapes.triangleSampleFromCtx(&mesh, 0, &ctx, u);
    try std.testing.expect(sample.valid);
    try std.testing.expectEqual(expected, sample.pdf);
    try std.testing.expectEqual(expected, shapes.trianglePdfFromCtx(&mesh, 0, &ctx, wi));

    const tri = LightShape.triangle(positions[0], positions[1], positions[2], null, null, 0, false);
    var light = try Light.initDiffuseArea(std.testing.allocator, Transform.identity(), tri, SpecParam.constant(1), null, false, null, 1, true, -1, false, -1);
    defer light.deinit(std.testing.allocator);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const ref = LightSampleContext.point(ctx.p, 0);
    const li = light.sampleLi(ref, u, &swl, false, null, null);
    try std.testing.expect(li.valid);
    try std.testing.expectEqual(expected, li.pdf);
    try std.testing.expectEqual(expected, light.pdfLi(ref, wi, false));

    // The 0.1-degree guard is a float literal even in the double renderer.
    const octant = [3]Vec3{ Vec3.init(1, 0, 0), Vec3.init(0, 1, 0), Vec3.init(0, 0, 1) };
    const edge = Vec3.init(1, 0, 0.00175).norm();
    try std.testing.expectEqual(@as(Float, 0), shapes.invertSphericalTriangleSample(octant, ctx.p, edge).x);
}

test "light disk position PDF uses the exact scene radius" {
    const swl = spec.sampleVisibleWavelengths(0.51);
    // This radius distinguishes Pi * (r * r) from (Pi * r) * r in FP32 and FP64.
    const r: Float = 0x1.04p-15;
    const pdf = 1.0 / (types.pi * (r * r));
    const bounds = Bounds3.init(Vec3.init(-r, 0, 0), Vec3.init(r, 0, 0));
    const white = SpecParam.constant(1);
    for ([_]bool{ false, true }) |distant| {
        var light = if (distant) Light.initDistant(Transform.identity(), white, 1) else Light.initUniformInfinite(Transform.identity(), white, 1);
        defer light.deinit(std.testing.allocator);
        light.preprocess(bounds);
        const le = light.sampleLe(Vec2.init(0.25, 0.75), Vec2.init(0.5, 0.5), &swl, 0, null, null);
        try std.testing.expect(le.valid);
        try std.testing.expectEqual(pdf, le.pdf_pos);
        try std.testing.expectEqual(if (distant) 1.0 / (types.pi * r * r) else pdf, light.pdfLeInf(le.ray).pdf_pos);
        // The radius is representable at both scales even though its square is not.
        const large: Float = if (types.float_as_double) 0x1p560 else 0x1p80;
        for ([_]Float{ 1 / large, large }) |d| {
            const diagonal = Vec3.init(0, 3 * d, 4 * d);
            light.preprocess(Bounds3.init(diagonal.neg(), diagonal));
            const radius = if (distant) light.distant.scene_radius else light.uniform_infinite.scene_radius;
            try std.testing.expectEqual(5 * d, radius);
        }
    }
}

test "image emission directions and reverse PDFs" {
    const t = std.testing;
    var pixels: [105]f32 = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = @as(f32, @floatFromInt((i * 7) % 23 + 1)) / 32.0;
    var im = Image{
        .width = 7,
        .height = 5,
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = &pixels,
    };
    var proj = try Light.initProjection(t.allocator, Transform.rotateX(21), im, false, null, 23, 73, -1);
    defer proj.deinit(t.allocator);
    im.width = 5;
    im.n_channels = 1;
    im.pixels_f32 = pixels[0..25];
    var gonio = try Light.initGoniometric(t.allocator, Transform.rotateY(37), SpecParam.constant(1), 23, im, false, -1);
    defer gonio.deinit(t.allocator);

    // v4 transforms the already unit-length local direction exactly once.
    const expected: [2][3]Float = if (Float == f64) .{
        .{ -0x1.2eb06c8b32b83p-1, 0x1.c048f18f9ab56p-2, 0x1.c048f18f9ab54p-2 },
        .{ 0x1.2ad3d02a3674ep-2, 0x1.015412e40fc9dp-3, 0x1.015412e40fc9dp-3 },
    } else .{
        .{ -0x1.2eb06cp-1, 0x1.c048fep-2, 0x1.c048f4p-2 },
        .{ 0x1.2ad3c8p-2, 0x1.015414p-3, 0x1.015414p-3 },
    };
    const swl = spec.sampleVisibleWavelengths(0.25);
    const points = [_]Vec2{ Vec2.init(3.5 / 128.0, 0.5 / 128.0), Vec2.init(95.5 / 128.0, 23.5 / 128.0) };
    for ([_]*Light{ &proj, &gonio }, points, expected) |l, u, want| {
        const le = l.sampleLe(u, Vec2.init(0, 0), &swl, 0, null, null);
        try t.expect(le.valid);
        try t.expectEqual(want[0], le.ray.d.x);
        try t.expectEqual(want[1], le.pdf_dir);
        const pdf = l.pdfLeInf(le.ray);
        try t.expectEqual(@as(Float, 0), pdf.pdf_pos);
        try t.expectEqual(want[2], pdf.pdf_dir);
    }
}

test "Point, Distant, Spot, Projection, Goniometric lights" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.42);
    const white = SpecParam.constant(1.0);
    const ctx = LightSampleContext.point(Vec3.init(0, 0, 0), 0.0);

    // 1. PointLight
    var pt = Light.initPoint(Transform.translate(Vec3.init(0, 0, 2)), white, 3.0, -1);
    defer pt.deinit(alloc);
    try t.expectEqual(LightType.delta_position, pt.lightType());
    const pt_li = pt.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, null, null);
    try t.expect(pt_li.valid and pt_li.is_delta);
    try t.expectApproxEqAbs(@as(Float, 0.75), pt_li.L[0], 1e-5);
    try t.expectEqual(@as(Float, 0.0), pt.pdfLi(ctx, pt_li.wi, false));
    const pt_le = pt.sampleLe(Vec2.init(0.3, 0.7), Vec2.init(0.1, 0.2), &swl, 0.0, null, null);
    try t.expect(pt_le.valid);
    const pt_pdf_le = pt.pdfLeInf(pt_le.ray);
    try t.expectEqual(@as(Float, 0.0), pt_pdf_le.pdf_pos);
    try t.expectApproxEqAbs(pt_le.pdf_dir, pt_pdf_le.pdf_dir, 1e-6);
    try t.expectApproxEqRel(@as(Float, 4.0 * types.pi * 3.0), pt.phi(&swl)[0], 1e-5);
    try t.expect(pt.bounds() != null);

    // 2. DistantLight
    var dist = Light.initDistant(Transform.identity(), white, 2.0);
    defer dist.deinit(alloc);
    dist.preprocess(Bounds3.init(Vec3.init(-3, -4, 0), Vec3.init(3, 4, 0)));
    try t.expect(dist.bounds() == null);
    const dist_li = dist.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, null, null);
    try t.expect(dist_li.valid and dist_li.is_delta);
    try t.expectApproxEqAbs(@as(Float, 2.0), dist_li.L[0], 1e-5);
    try t.expectApproxEqAbs(@as(Float, 10.0), dist_li.p_light.z, 1e-4); // 2 * R where R=5
    const dist_le = dist.sampleLe(Vec2.init(0.25, 0.75), Vec2.init(0.5, 0.5), &swl, 0.0, null, null);
    try t.expect(dist_le.valid);
    const dist_pdf_le = dist.pdfLeInf(dist_le.ray);
    try t.expectApproxEqAbs(dist_le.pdf_pos, dist_pdf_le.pdf_pos, 1e-6);
    try t.expectApproxEqRel(@as(Float, 2.0 * types.pi * 25.0), dist.phi(&swl)[0], 1e-5);

    // 3. SpotLight
    var spot = Light.initSpot(Transform.translate(Vec3.init(0, 0, -2)), white, 4.0, 45.0, 30.0, -1);
    defer spot.deinit(alloc);
    const spot_li_on = spot.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, null, null);
    try t.expect(spot_li_on.valid);
    try t.expectApproxEqAbs(@as(Float, 1.0), spot_li_on.L[0], 1e-5); // 4 / 2^2
    // Outside cone (behind spotlight)
    const spot_li_off = spot.sampleLi(LightSampleContext.point(Vec3.init(0, 0, -4), 0.0), Vec2.init(0.5, 0.5), &swl, false, null, null);
    try t.expect(!spot_li_off.valid);
    for ([_]Vec2{ Vec2.init(0.2, 0.3), Vec2.init(0.7, 0.8) }) |u_dir| {
        const spot_le = spot.sampleLe(Vec2.init(0.4, 0.6), u_dir, &swl, 0.0, null, null);
        try t.expect(spot_le.valid);
        const spot_pdf = spot.pdfLeInf(spot_le.ray);
        try t.expectApproxEqRel(spot_le.pdf_dir, spot_pdf.pdf_dir, 1e-4);
    }

    // 4. ProjectionLight
    var proj_pix = [_]f32{
        1,   0.5, 0.25, 0.2, 0.8, 0.4,
        0.5, 0.5, 1.0,  0.9, 0.9, 0.9,
    };
    const proj_img = Image{
        .width = 2,
        .height = 2,
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = &proj_pix,
    };
    var proj = try Light.initProjection(alloc, Transform.translate(Vec3.init(0, 0, -2)), proj_img, false, null, 1.0, 90.0, -1);
    defer proj.deinit(alloc);
    const proj_li = proj.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, null, null);
    try t.expect(proj_li.valid and spec.specAnyNonzero(proj_li.L));
    const proj_le = proj.sampleLe(Vec2.init(0.35, 0.65), Vec2.init(0.5, 0.5), &swl, 0.0, null, null);
    try t.expect(proj_le.valid);
    const proj_pdf = proj.pdfLeInf(proj_le.ray);
    try t.expectApproxEqRel(proj_le.pdf_dir, proj_pdf.pdf_dir, 1e-4);
    try t.expect(proj.phi(&swl)[0] > 0.0);
    try t.expect(proj.bounds() != null);

    // 5. GoniometricLight
    var gonio_pix = [_]f32{ 0.5, 1.5, 2.0, 1.0 };
    const gonio_img = Image{
        .width = 2,
        .height = 2,
        .n_channels = 1,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = &gonio_pix,
    };
    var gonio = try Light.initGoniometric(alloc, Transform.translate(Vec3.init(0, 2, 0)), white, 2.0, gonio_img, false, -1);
    defer gonio.deinit(alloc);
    const gonio_li = gonio.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, null, null);
    try t.expect(gonio_li.valid and spec.specAnyNonzero(gonio_li.L));
    const gonio_le = gonio.sampleLe(Vec2.init(0.25, 0.75), Vec2.init(0.5, 0.5), &swl, 0.0, null, null);
    try t.expect(gonio_le.valid);
    const gonio_pdf = gonio.pdfLeInf(gonio_le.ray);
    try t.expectApproxEqRel(gonio_le.pdf_dir, gonio_pdf.pdf_dir, 1e-4);
    try t.expectApproxEqRel(@as(Float, 2.0 * 4.0 * types.pi * 1.25), gonio.phi(&swl)[0], 1e-5);
    try t.expect(gonio.bounds() != null);
}

test "Portal window keeps dim columns and evaluates the incident Jacobian" {
    const t = std.testing;
    const alloc = t.allocator;
    const values = [_]Float{ 0x1p26, 1, 0x1p26, 1 };
    var dist = try WindowedPiecewiseConstant2D.init(alloc, &values, 2, 2);
    defer dist.deinit(alloc);
    const right = Bounds2{ .pmin = Vec2.init(0.5, 0), .pmax = Vec2.init(1, 1) };
    const inner = Bounds2{ .pmin = Vec2.init(0.625, 0.25), .pmax = Vec2.init(0.875, 0.75) };
    try t.expectEqual(@as(Float, 0.5), dist.sat.integral(right));
    try t.expectEqual(@as(Float, 0.125), dist.sat.integral(inner));
    const sampled = dist.sample(Vec2.init(0.25, 0.25), right).?;
    try t.expectEqual(Vec2.init(0.625, 0.25), sampled.p);
    try t.expectEqual(@as(Float, 2), sampled.pdf);
    try t.expectEqual(sampled.pdf, dist.pdf(sampled.p, right));

    // The central half of each axis has a uniform image-space density of 4.
    var texel = [_]f32{ 1, 1, 1 };
    const image = Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &texel };
    const corners = [4]Vec3{ Vec3.init(-1, -1, -1), Vec3.init(1, -1, -1), Vec3.init(1, 1, -1), Vec3.init(-1, 1, -1) };
    var light = try PortalImageInfiniteLight.init(alloc, Transform.identity(), &image, null, 1.0, corners);
    defer light.deinit(alloc);
    const ctx = LightSampleContext.point(Vec3.init(0, 0, 0), 0);
    const window = Bounds2{ .pmin = Vec2.init(0.25, 0.25), .pmax = Vec2.init(0.75, 0.75) };
    const density = light.portal_distrib.pdf(Vec2.init(0.5, 0.5), window);
    try t.expectApproxEqAbs(@as(Float, 4), density, 1e-6);
    for (1..17) |i| {
        const wi = Vec3.init(@as(Float, @floatFromInt(i)) / 32, 0.25, -1).norm();
        const xy = wi.x * wi.y;
        const jac = (types.pi * types.pi) * (-wi.z + xy * xy / -wi.z);
        try t.expectEqual(density / jac, light.pdfLi(ctx, wi));
    }
}

test "portal grid coordinates exclude the bright neighbor" {
    // The window ends exactly on a texel boundary in renderer precision.
    // The bright neighbor contributes neither to the PDF nor to the CDF.
    for ([_]i32{ 3, 25 }) |n| {
        const nf: Float = @floatFromInt(n);
        const k: usize = if (n == 3) 1 else 7;
        var values: [25]Float = @splat(0);
        values[k - 1] = 1;
        values[k] = if (n == 3) 0x1p26 else 0x1p52;
        const lo = @as(Float, @floatFromInt(k - 1)) / nf;
        const hi = @as(Float, @floatFromInt(k)) / nf;
        for ([_]bool{ false, true }) |y| {
            var d = try WindowedPiecewiseConstant2D.init(std.testing.allocator, &values, if (y) 1 else n, if (y) n else 1);
            defer d.deinit(std.testing.allocator);
            const b = if (y) Bounds2.init(Vec2.init(0, lo), Vec2.init(1, hi)) else Bounds2.init(Vec2.init(lo, 0), Vec2.init(hi, 1));
            try std.testing.expectEqual(1 / nf, d.sat.integral(b));
            const s = d.sample(Vec2.init(0.5, 0.5), b).?;
            try std.testing.expectEqual(nf, s.pdf);
            try std.testing.expectEqual(s.pdf, d.pdf(s.p, b));
            try std.testing.expectApproxEqAbs((lo + hi) / 2, if (y) s.p.y else s.p.x, vm.gamma(8));
        }
    }
}

test "portal conditional sampling stays in the selected column" {
    // The selected column emits only in the first row. Its bright neighbor
    // emits only in the second, so even a rounded sliver changes the median.
    const cases = [_]struct { n: i32, x: usize, bright: Float, u: Float }{
        .{ .n = 3, .x = 0, .bright = 0x1p26, .u = 0 },
        .{ .n = 3, .x = 0, .bright = 0x1p26, .u = 0x1p-28 },
        .{ .n = 25, .x = 6, .bright = 0x1p52, .u = 0x1p-54 },
    };
    for (cases) |case| {
        var values: [50]Float = @splat(0);
        const width: usize = @intCast(case.n);
        values[case.x] = 1;
        values[width + case.x + 1] = case.bright;
        var dist = try WindowedPiecewiseConstant2D.init(std.testing.allocator, &values, case.n, 2);
        defer dist.deinit(std.testing.allocator);
        for ([_]Float{ 0, 0.125 }) |inset| {
            const b = Bounds2.init(Vec2.init(0, inset), Vec2.init(1, 1 - inset));
            const sample = dist.sample(Vec2.init(case.u, 0.5), b).?;
            const column: usize = @intFromFloat(sample.p.x * @as(Float, @floatFromInt(case.n)));
            try std.testing.expectEqual(case.x, column);
            try std.testing.expectEqual((inset + 0.5) / 2, sample.p.y);
            try std.testing.expect(sample.pdf > 0);
            try std.testing.expectEqual(sample.pdf, dist.pdf(sample.p, b));
        }
    }
}

test "portal thin integral retains one ULP of positive support" {
    const t = std.testing;
    // The last texel has unit density. Interpolated prefixes on opposite
    // edges of a one-ULP window may round to the same double.
    for (1..4) |axes| {
        const nx: i32 = if (axes & 1 != 0) 2 else 1;
        const ny: i32 = if (axes & 2 != 0) 2 else 1;
        var values: [4]Float = @splat(2);
        values[@intCast(nx * ny - 1)] = 1;
        var d = try WindowedPiecewiseConstant2D.init(t.allocator, &values, nx, ny);
        defer d.deinit(t.allocator);
        for ([_]Float{ 0.5, vm.nextFloatDown(1) }) |lo| {
            const hi = vm.nextFloatUp(lo);
            const a = Vec2.init(if (nx == 2) lo else 0, if (ny == 2) lo else 0);
            const b = Vec2.init(if (nx == 2) hi else 1, if (ny == 2) hi else 1);
            const window = Bounds2.init(a, b);
            const area = if (axes == 3) (hi - lo) * (hi - lo) else hi - lo;
            try t.expectEqual(area, d.sat.integral(window));
            const s = d.sample(Vec2.init(0.5, 0.5), window) orelse return error.MissingSample;
            try t.expectEqual(1 / area, s.pdf);
            try t.expectEqual(s.pdf, d.pdf(s.p, window));
            const empty = Bounds2.init(b, b);
            try t.expectEqual(@as(Float, 0), d.sat.integral(empty));
            try t.expect(d.sample(Vec2.init(0.5, 0.5), empty) == null);
        }
    }

    // Multiplying by 3 can map both edges to 1. At 9/10 the two
    // sides have equal mass despite a 1:2 ratio of covered widths.
    for ([_]bool{ false, true }) |split| {
        const n: i32 = if (split) 10 else 3;
        const k: usize = if (split) 9 else 1;
        const edge = @as(Float, @floatFromInt(k)) / @as(Float, @floatFromInt(n));
        const left = if (split) vm.nextFloatDown(edge) else edge;
        const right = if (split) vm.nextFloatUp(vm.nextFloatUp(edge)) else vm.nextFloatUp(edge);
        var values: [10]Float = @splat(0);
        values[k - 1] = 2;
        values[k] = 1;
        const mass = 2 * (edge - left) + (right - edge);
        for ([_]bool{ false, true }) |y| {
            var d = try WindowedPiecewiseConstant2D.init(t.allocator, &values, if (y) 1 else n, if (y) n else 1);
            defer d.deinit(t.allocator);
            const win = if (y) Bounds2.init(Vec2.init(0, left), Vec2.init(1, right)) else Bounds2.init(Vec2.init(left, 0), Vec2.init(right, 1));
            try t.expectEqual(mass, d.sat.integral(win));
            const sample = d.sample(Vec2.init(0.5, 0.5), win) orelse return error.MissingSample;
            try t.expect((if (y) sample.p.y else sample.p.x) >= edge);
            try t.expectEqual(1 / mass, sample.pdf);
            try t.expectEqual(sample.pdf, d.pdf(sample.p, win));
        }
    }

    // Three columns of coverage straddle a row boundary. The weighted
    // row sums are 15 and 12, respectively.
    const cells = [_]Float{ 2, 4, 6, 8, 1, 3, 5, 7 };
    const lo = vm.nextFloatDown(0.5);
    const hi = vm.nextFloatUp(0.5);
    const b = Bounds2.init(Vec2.init(0.125, lo), Vec2.init(0.875, hi));
    var sat = try SummedAreaTable.init(t.allocator, &cells, 4, 2);
    defer sat.deinit(t.allocator);
    try t.expectEqual((15 * (0.5 - lo) + 12 * (hi - 0.5)) / 4, sat.integral(b));
}

test "portal sparse CDF endpoints select a representable lit texel" {
    const t = std.testing;
    const full = Bounds2.init(Vec2.init(0, 0), Vec2.init(1, 1));
    for ([_]bool{ false, true }) |y| {
        for ([_]i32{ 3, 6, 11, 22 }) |n| {
            const nf: Float = @floatFromInt(n);
            for (0..@intCast(n)) |k| {
                var values: [22]Float = @splat(0);
                values[k] = 1;
                var d = try WindowedPiecewiseConstant2D.init(t.allocator, &values, if (y) 1 else n, if (y) n else 1);
                defer d.deinit(t.allocator);
                for ([_]Float{ 0, 0.5, types.one_minus_eps, 1 }) |u| {
                    const s = d.sample(Vec2.init(u, u), full) orelse return error.MissingSample;
                    const cell: i32 = @intFromFloat((if (y) s.p.y else s.p.x) * nf);
                    try t.expectEqual(@as(i32, @intCast(k)), @min(cell, n - 1));
                    try t.expect(s.pdf > 0 and s.pdf == d.pdf(s.p, full));
                }
            }
        }

        // In FP32 both endpoints of the one-ULP window round to cell 5.
        // Widening it by one more ULP makes cell 4 representable again.
        var values: [11]Float = @splat(0);
        values[4] = 1;
        var d = try WindowedPiecewiseConstant2D.init(t.allocator, &values, if (y) 1 else 11, if (y) 11 else 1);
        defer d.deinit(t.allocator);
        const hi = @as(Float, 5) / 11;
        var lo = hi;
        for (0..2) |_| {
            lo = vm.nextFloatDown(lo);
            const b = if (y) Bounds2.init(Vec2.init(0, lo), Vec2.init(1, hi)) else Bounds2.init(Vec2.init(lo, 0), Vec2.init(hi, 1));
            const result = d.sample(Vec2.init(1, 1), b);
            try t.expectEqual(lo * 11 < 5, result != null);
            if (result) |s| {
                const v = if (y) s.p.y else s.p.x;
                try t.expect(v >= lo and v <= hi and @as(i32, @intFromFloat(v * 11)) == 4);
                try t.expect(s.pdf > 0 and s.pdf == d.pdf(s.p, b));
            }
        }
    }
}

test "portal window endpoints stay in the selected texel" {
    // A rounded k/n can index a black cell just outside either end of the window.
    const cases = [_][2]i32{ .{ 11, 5 }, .{ 11, 9 }, .{ 23, 7 }, .{ 23, 15 }, .{ 47, 24 } };
    for (cases) |pair| {
        const n = pair[0];
        const k = pair[1];
        const nf: Float = @floatFromInt(n);
        const kf: Float = @floatFromInt(k);
        for ([_]bool{ false, true }) |lower| {
            var values: [47]Float = undefined;
            const row = values[0..@intCast(n)];
            for (row, 0..) |*v, i| v.* = if ((i >= @as(usize, @intCast(k))) == lower) 1 else 0;
            const lo = (if (lower) kf else kf - 0.25) / nf;
            const hi = (if (lower) kf + 0.25 else kf) / nf;
            const u: Float = if (lower) 0 else types.one_minus_eps;
            for ([_]bool{ false, true }) |y| {
                var dist = try WindowedPiecewiseConstant2D.init(std.testing.allocator, row, if (y) 1 else n, if (y) n else 1);
                defer dist.deinit(std.testing.allocator);
                const b = if (y) Bounds2.init(Vec2.init(0, lo), Vec2.init(1, hi)) else Bounds2.init(Vec2.init(lo, 0), Vec2.init(hi, 1));
                const sample = dist.sample(if (y) Vec2.init(0.5, u) else Vec2.init(u, 0.5), b).?;
                const cell: i32 = @intFromFloat((if (y) sample.p.y else sample.p.x) * nf);
                try std.testing.expectEqual(if (lower) k else k - 1, cell);
                try std.testing.expect(sample.pdf > 0);
                try std.testing.expectEqual(sample.pdf, dist.pdf(sample.p, b));
            }
        }
    }
}

test "portal samples reproject inside their window and keep positive grazing PDFs" {
    const t = std.testing;
    var texel = [_]f32{ 1, 1, 1 };
    const image = Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &texel };
    const corners = [4]Vec3{ Vec3.init(-1, -1, 1), Vec3.init(-1, 1, 1), Vec3.init(1, 1, 1), Vec3.init(1, -1, 1) };
    var light = try PortalImageInfiniteLight.init(t.allocator, Transform.identity(), &image, null, 1, corners);
    defer light.deinit(t.allocator);
    light.preprocess(Bounds3.init(Vec3.init(-2, -2, -2), Vec3.init(2, 2, 2)));
    const swl = spec.sampleVisibleWavelengths(0.25);
    const ctx = LightSampleContext.point(Vec3.init(0, -1, -0.5), 0);
    const li = light.sampleLi(ctx, Vec2.init(0, 5.0 / 16.0), &swl);
    try t.expect(li.valid and li.pdf > 0 and li.L[0] > 0);
    try t.expectEqual(li.pdf, light.pdfLi(ctx, li.wi));
    try t.expectEqual(li.L[0], light.le(Ray.init(ctx.p, li.wi, 0, -1), &swl)[0]);
    const outside = Vec3.init(-2, 1, 1).norm();
    try t.expectEqual(@as(Float, 0), light.pdfLi(ctx, outside));
    try t.expectEqual(spec.specZero(), light.le(Ray.init(ctx.p, outside, 0, -1), &swl));

    // At grazing angles the unit x component can round to exactly one.
    const grazing = Vec3.init(1, 0, if (Float == f32) 0x1p-15 else 0x1p-30).norm();
    const dir = light.pdfLeInf(Ray.init(Vec3.zero(), grazing.neg(), 0, -1)).pdf_dir;
    try t.expectApproxEqAbs(@as(Float, 1), dir * (types.pi * types.pi) * grazing.z, vm.gamma(8));

    for ([_]Vec2{ Vec2.init(0, 0), Vec2.init(0, 0.5), Vec2.init(types.one_minus_eps, 0.5), Vec2.init(0, 1), Vec2.init(1, 0) }) |u| {
        const emitted = light.sampleLe(u, Vec2.init(0.5, 0.5), &swl, 0);
        try t.expect(emitted.valid and emitted.pdf_dir > 0);
        try t.expect(if (u.x == 0) emitted.ray.d.x > 0 else emitted.ray.d.x < 0);
        if (u.x == 1 or u.y == 1) try t.expectEqual(emitted.ray.d.x, -emitted.ray.d.y);
        try t.expectApproxEqAbs(emitted.pdf_dir, light.pdfLeInf(emitted.ray).pdf_dir, vm.gamma(16) * emitted.pdf_dir);
    }
}

test "portal narrow window keeps the sampled column" {
    // A rounded midpoint at u=1/4 is in the next column. A valid sample
    // from the narrow overlap must retain the first column's probability.
    var pixels: [4 * 4 * 3]f32 = @splat(1);
    const image = Image{ .width = 4, .height = 4, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &pixels };
    const lo = if (Float == f32) vm.nextFloatDown(vm.nextFloatDown(-1)) else vm.nextFloatDown(-1);
    const hi = if (Float == f32) -1 else vm.nextFloatUp(-1);
    const corners = [4]Vec3{ Vec3.init(lo, -1, 1), Vec3.init(lo, 1, 1), Vec3.init(hi, 1, 1), Vec3.init(hi, -1, 1) };
    var light = try PortalImageInfiniteLight.init(std.testing.allocator, Transform.identity(), &image, null, 1, corners);
    defer light.deinit(std.testing.allocator);
    const ctx = LightSampleContext.point(Vec3.zero(), 0);
    const swl = spec.sampleVisibleWavelengths(0.25);
    var valid: usize = 0;
    for (0..128) |i| {
        const u = Vec2.init(0, @as(Float, @floatFromInt(i)) / 128);
        const li = light.sampleLi(ctx, u, &swl);
        if (!li.valid) continue;
        valid += 1;
        const mapped = light.imageFromRender(li.wi).?;
        try std.testing.expect(mapped.uv.x < 0.25);
        try std.testing.expect(li.pdf > 0);
        try std.testing.expectEqual(li.pdf, light.pdfLi(ctx, li.wi));
    }
    try std.testing.expect(valid > 0);
}

test "portal emission clips radiance while preserving the proposal" {
    const t = std.testing;
    var texel = [_]f32{ 1, 1, 1 };
    const image = Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &texel };
    const swl = spec.sampleVisibleWavelengths(0.25);
    const half = Vec2.init(0.5, 0.5);
    const corners = [4]Vec3{ Vec3.init(-0.5, -2, -3), Vec3.init(0.5, -2, -3), Vec3.init(0.5, -1, -3), Vec3.init(-0.5, -1, -3) };
    var light = try Light.initPortalImageInfinite(t.allocator, Transform.identity(), &image, null, 1, corners);
    defer light.deinit(t.allocator);
    light.preprocess(Bounds3.init(Vec3.init(-1, -1, -1), Vec3.init(1, 1, 1)));
    // A hit behind the disk (negative ray parameter) is valid. The opposite
    // direction misses the aperture but has the same proposal.
    for ([_]bool{ false, true }) |miss| {
        const uv = Vec2.init(if (miss) 0.625 else 0.375, 0.5);
        const s = light.sampleLe(uv, half, &swl, 0.25, null, null);
        try t.expect(s.valid and s.pdf_pos > 0 and s.pdf_dir > 0);
        try t.expect(s.ray.time == 0.25 and s.ray.o.z > -3 and s.ray.d.z > 0);
        try t.expectEqual(miss, s.ray.d.y < 0);
        try t.expectEqual(miss, spec.specIsZero(s.L));
        const to_light = Ray.init(Vec3.zero(), s.ray.d.neg(), s.ray.time, -1);
        try t.expectEqual(light.le(to_light, &swl)[0], s.L[0]);
        const pdf = light.pdfLeInf(s.ray);
        try t.expectEqual(pdf.pdf_pos, s.pdf_pos);
        try t.expectApproxEqAbs(pdf.pdf_dir, s.pdf_dir, vm.gamma(16) * s.pdf_dir);
    }
    const square = [4]Vec3{ Vec3.init(-1, -1, 1), Vec3.init(-1, 1, 1), Vec3.init(1, 1, 1), Vec3.init(1, -1, 1) };
    var gate = try Light.initPortalImageInfinite(t.allocator, Transform.identity(), &image, null, 1, square);
    defer gate.deinit(t.allocator);
    // Test all four edges at a corner, and one representable step outside.
    for (0..4) |i| {
        for ([_]bool{ false, true }) |miss| {
            const hi: Float = if (miss) vm.nextFloatUp(1) else 1;
            const x: Float = if (i == 0) -hi else if (i == 1) hi else 1;
            const y: Float = if (i == 2) -hi else if (i == 3) hi else 1;
            gate.preprocess(Bounds3.init(Vec3.init(x, y, -2), Vec3.init(x, y, 2)));
            const s = gate.sampleLe(half, half, &swl, 0, null, null);
            try t.expect(s.valid and s.pdf_pos > 0 and s.pdf_dir > 0);
            try t.expectEqual(miss, spec.specIsZero(s.L));
            try t.expectEqual(Vec3.init(x, y, 2), s.ray.o);
            try t.expect(!gate.acceptsFirstScatter(s.ray.o));
        }
    }
    try t.expect(!gate.acceptsFirstScatter(Vec3.init(0, 0, 1)));
    try t.expect(gate.acceptsFirstScatter(Vec3.init(0, 0, vm.nextFloatDown(1))));
}

test "portal emission resolves distant aperture edges" {
    // A power-of-two disk radius gives a line through the origin exactly.
    // Rounding both corner offsets to -o must not admit a miss.
    const t = std.testing;
    const large: Float = if (Float == f32) 0x1p30 else 0x1p59;
    var texel = [_]f32{ 1, 1, 1 };
    const image = Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &texel };
    const swl = spec.sampleUniformWavelengths(0.25, spec.lambda_min, spec.lambda_max);
    const corner = struct {
        fn point(x: Float, y: Float, rotated: bool) Vec3 {
            return if (rotated) Vec3.init(3 * x, 4 * x, y) else Vec3.init(x, y, 0);
        }
    }.point;
    for ([_]Float{ 1, large }) |radius| {
        const h = radius / large;
        for ([_]bool{ false, true }) |rotated| {
            for ([_]i32{ -2, -1, 0, 1 }) |side| {
                const lo = @as(Float, @floatFromInt(side)) * h;
                const hi = @as(Float, @floatFromInt(side + 1)) * h;
                const corners = [4]Vec3{
                    corner(lo, -h, rotated), corner(lo, h, rotated),
                    corner(hi, h, rotated),  corner(hi, -h, rotated),
                };
                var light = try Light.initPortalImageInfinite(t.allocator, Transform.identity(), &image, null, 1, corners);
                defer light.deinit(t.allocator);
                light.preprocess(Bounds3.init(Vec3.init(0, 0, -radius), Vec3.init(0, 0, radius)));
                const s = light.sampleLe(Vec2.init(0.625, 0.5), Vec2.init(0.5, 0.5), &swl, 0, null, null);
                try t.expect(s.valid and s.pdf_pos > 0 and s.pdf_dir > 0);
                try t.expectEqual(Vec3.zero(), s.ray.at(radius));
                try t.expectEqual(lo <= 0 and hi >= 0, s.L[0] > 0);
            }
        }
    }
}

test "portal emission density is independent of the direct sampling window" {
    const t = std.testing;
    var texel = [_]f32{ 1, 1, 1 };
    const image = Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &texel };
    const center = Vec3.init(0, 0, 1);
    const miss = Vec3.init(2, 0, 1).norm();
    const zero = Vec3.zero();
    for ([_]Float{ 0, 8 }) |x| {
        const corners = [4]Vec3{
            Vec3.init(x - 1, -1, 1), Vec3.init(x - 1, 1, 1),
            Vec3.init(x + 1, 1, 1),  Vec3.init(x + 1, -1, 1),
        };
        var light = try Light.initPortalImageInfinite(t.allocator, Transform.identity(), &image, null, 1, corners);
        defer light.deinit(t.allocator);
        light.preprocess(Bounds3.init(Vec3.init(-1, -1, -1), Vec3.init(1, 1, 1)));
        const ctx = LightSampleContext.point(Vec3.init(x, 0, 0), 0);

        // SampleLi covers one quarter of the unit square. SampleLe uses all
        // of it, even when translating the portal hides it from the origin.
        const pi2: Float = types.pi * types.pi;
        const direct = 4 / pi2;
        try t.expectEqual(direct, light.pdfLi(ctx, center, false));
        try t.expectEqual(@as(Float, 0), light.pdfLi(ctx, miss, false));
        if (x != 0) try t.expectEqual(@as(Float, 0), light.pdfLi(LightSampleContext.point(zero, 0), center, false));
        const emitted = light.pdfLeInf(Ray.init(zero, miss.neg(), 0, -1)).pdf_dir;
        try t.expect(emitted > 0);
        try t.expectEqual(1 / pi2, light.infiniteOriginPdf(zero, center));
        try t.expectEqual(emitted, light.infiniteOriginPdf(zero, miss));
        try t.expectEqual(emitted, light.infiniteOriginPdf(ctx.p, miss));
    }
}

test "image infinite PDFs use the transformed direction without renormalizing" {
    // At the north pole both coordinates round to 0.5. Normalizing again
    // would move the lookup into the black texel to its left.
    var pixels: [2 * 2 * 3]f32 = @splat(0);
    @memset(pixels[9..12], 1);
    const img = Image{
        .width = 2,
        .height = 2,
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = &pixels,
    };
    var light = try Light.initImageInfinite(std.testing.allocator, Transform.identity(), img, false, null, 1);
    defer light.deinit(std.testing.allocator);
    light.preprocess(Bounds3.init(Vec3.init(-1, -1, -1), Vec3.init(1, 1, 1)));
    const ctx = LightSampleContext.point(Vec3.zero(), 0);
    const wi = Vec3.init(-0x1p-11, 0, 1);
    const expected: Float = 1.0 / types.pi;
    try std.testing.expectEqual(expected, light.pdfLi(ctx, wi, false));
    try std.testing.expectEqual(expected, light.pdfLi(ctx, wi, true));
    const emitted = Ray.init(Vec3.zero(), wi.neg(), 0, -1);
    try std.testing.expectEqual(expected, light.pdfLeInf(emitted).pdf_dir);
    try std.testing.expectEqual(expected, light.infiniteOriginPdf(Vec3.zero(), wi));
}

test "UniformInfinite, ImageInfinite (rounded UV + compensated) & PortalImageInfinite lights" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.42);
    const ctx = LightSampleContext.point(Vec3.init(0, 0, 0), 0.0);
    const scene_b = Bounds3.init(Vec3.init(-2, -2, -2), Vec3.init(2, 2, 2));

    // 6. UniformInfiniteLight
    var uinf = Light.initUniformInfinite(Transform.identity(), SpecParam.constant(1.5), 2.0);
    defer uinf.deinit(alloc);
    uinf.preprocess(scene_b);
    try t.expect(!uinf.sampleLi(ctx, Vec2.init(0.3, 0.7), &swl, true, null, null).valid);
    try t.expectEqual(@as(Float, 0.0), uinf.pdfLi(ctx, Vec3.init(0, 0, 1), true));
    const uinf_li = uinf.sampleLi(ctx, Vec2.init(0.3, 0.7), &swl, false, null, null);
    try t.expect(uinf_li.valid);
    try t.expectApproxEqAbs(@as(Float, 3.0), uinf_li.L[0], 1e-5);
    try t.expectApproxEqAbs(samp.uniformSpherePdf(), uinf.pdfLi(ctx, uinf_li.wi, false), 1e-6);
    try t.expectEqual(uinf_li.pdf, uinf.infiniteOriginPdf(ctx.p, uinf_li.wi));
    try t.expectApproxEqAbs(@as(Float, 3.0), uinf.le(Ray.init(Vec3.zero(), Vec3.init(0, 1, 0), 0.0, -1), &swl)[0], 1e-5);
    // 4 * pi^2 * R^2 * 3, where R^2 = 12
    try t.expectApproxEqRel(@as(Float, 4.0 * types.pi * types.pi * 12.0 * 3.0), uinf.phi(&swl)[0], 1e-4);

    // 7. ImageInfiniteLight — rounded UV octahedral seam parity test (matches c/tests/test_media_lights.c)
    for ([_]usize{ 1, 3 }) |x_idx| {
        var pix: [4 * 4 * 3]f32 = @splat(0.0);
        pix[3 * x_idx + 0] = 1.0;
        pix[3 * x_idx + 1] = 1.0;
        pix[3 * x_idx + 2] = 1.0;
        const img = Image{
            .width = 4,
            .height = 4,
            .n_channels = 3,
            .fmt = .float,
            .colorspace = .srgb,
            .pixels_f32 = &pix,
        };
        var iinf = try Light.initImageInfinite(alloc, Transform.identity(), img, false, null, 1.0);
        defer iinf.deinit(alloc);
        const u_edge = Vec2.init(types.one_minus_eps, 0.5);
        for ([_]bool{ false, true }) |comp| {
            const mid = iinf.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, comp, null, null);
            const li = iinf.sampleLi(ctx, u_edge, &swl, comp, null, null);
            try t.expect(mid.valid and mid.L[0] > 0.0);
            try t.expect(li.valid and li.L[0] == 0.0);
            try t.expectApproxEqAbs(@as(Float, 16.0 * types.inv_4pi), li.pdf, 1e-5);
            try t.expectApproxEqRel(mid.pdf, iinf.pdfLi(ctx, mid.wi, comp), 1e-4);
        }
        const le_s = iinf.sampleLe(u_edge, Vec2.init(0.5, 0.5), &swl, 0.0, null, null);
        try t.expect(le_s.valid and le_s.L[0] == 0.0);
        try t.expectApproxEqAbs(@as(Float, 16.0 * types.inv_4pi), le_s.pdf_dir, 1e-5);
    }

    // 8. PortalImageInfiniteLight (FP64 SAT + BDPT infiniteOriginPdf separation)
    var eq_pix: [8 * 8 * 3]f32 = undefined;
    for (0..8) |y| {
        for (0..8) |x| {
            const val: f32 = @floatFromInt(1 + x + 2 * y);
            const idx = (y * 8 + x) * 3;
            eq_pix[idx + 0] = val;
            eq_pix[idx + 1] = val * 0.8;
            eq_pix[idx + 2] = val * 0.5;
        }
    }
    const eq_img = Image{
        .width = 8,
        .height = 8,
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = &eq_pix,
    };
    const portal = [4]Vec3{
        Vec3.init(-1, -1, 2),
        Vec3.init(1, -1, 2),
        Vec3.init(1, 1, 2),
        Vec3.init(-1, 1, 2),
    };
    var pinf = try Light.initPortalImageInfinite(alloc, Transform.identity(), &eq_img, null, 1.0, portal);
    defer pinf.deinit(alloc);
    pinf.preprocess(scene_b);

    // Portal frame z = Cross(p03, p01) = -z, so front side (room interior) is at z = +4 looking in -z.
    const ctx_front = LightSampleContext.point(Vec3.init(0, 0, 4), 0.0);
    // Back side (z = 0) cannot see through the portal
    try t.expect(!pinf.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, null, null).valid);

    var rng = PbrtRNG.init(99, 1);
    for (0..32) |_| {
        const li = pinf.sampleLi(ctx_front, Vec2.init(rng.nextFloat(), rng.nextFloat()), &swl, false, null, null);
        try t.expect(li.valid and spec.specAnyNonzero(li.L));
        const pdf_li = pinf.pdfLi(ctx_front, li.wi, false);
        try t.expectApproxEqRel(li.pdf, pdf_li, 1e-4);
        const le_ray = pinf.le(Ray.init(ctx_front.p, li.wi, 0.0, -1), &swl);
        try t.expectApproxEqRel(li.L[0], le_ray[0], 1e-4);
    }
    // Only the full-map emission proposal can choose this direction.
    const center_dir = Vec3.init(0.0, 0.0, -1.0);
    const outside_dir = Vec3.init(0.95, 0.0, -0.3122499).norm();
    const inside_pdf = pinf.pdfLi(ctx_front, center_dir, false);
    const outside_orig = pinf.infiniteOriginPdf(ctx_front.p, outside_dir);
    try t.expect(inside_pdf > 0.0 and outside_orig > 0.0);
    try t.expectEqual(@as(Float, 0.0), pinf.pdfLi(ctx_front, outside_dir, false));
    try t.expect(spec.specIsZero(pinf.le(Ray.init(ctx_front.p, outside_dir, 0.0, -1), &swl)));
    try t.expectEqual(@as(Float, 0.0), pinf.infiniteOriginPdf(ctx_front.p, Vec3.init(0, 0, 1)));
    const full_in = pinf.pdfLeInf(Ray.init(ctx_front.p, center_dir.neg(), 0.0, -1)).pdf_dir;
    const full_out = pinf.pdfLeInf(Ray.init(ctx_front.p, outside_dir.neg(), 0.0, -1)).pdf_dir;
    try t.expect(full_in > 0.0 and full_in < inside_pdf and full_out > 0.0);
    try t.expectEqual(full_in, pinf.infiniteOriginPdf(ctx_front.p, center_dir));
    try t.expectEqual(full_in, pinf.infiniteOriginPdf(ctx.p, center_dir));
    try t.expectEqual(full_out, outside_orig);

    const p_le = pinf.sampleLe(Vec2.init(0.3, 0.7), Vec2.init(0.4, 0.6), &swl, 0.0, null, null);
    try t.expect(p_le.valid);
    const p_pdf_le = pinf.pdfLeInf(p_le.ray);
    try t.expectApproxEqRel(p_le.pdf_pos, p_pdf_le.pdf_pos, 1e-4);
    try t.expectApproxEqRel(p_le.pdf_dir, p_pdf_le.pdf_dir, 1e-4);
    try t.expect(pinf.phi(&swl)[0] > 0.0);
}

test "bilinear sampling averages only the channels returned by Image::Read" {
    const t = std.testing;
    var pixels = [_]u8{ 85, 85, 85, 255, 85, 85, 85, 0 };
    var img = Image{
        .width = 2,
        .height = 1,
        .n_channels = 4,
        .fmt = .u8,
        .has_alpha = true,
        .alpha_linear = true,
        .u8_encoding = .linear,
        .pixels_u8 = &pixels,
    };
    for ([_]bool{ false, true }) |texture_only| {
        img.texture_only_alpha = texture_only;
        const d = (try blpEmissionDistribution(t.allocator, &img)).?;
        defer {
            d.deinit(t.allocator);
            t.allocator.destroy(d);
        }
        try t.expectApproxEqAbs(@as(Float, if (texture_only) 1 else 4.0 / 3.0), d.pdf(Vec2.init(0.25, 0.5)), 1e-6);
        try t.expectApproxEqAbs(@as(Float, if (texture_only) 1 else 2.0 / 3.0), d.pdf(Vec2.init(0.75, 0.5)), 1e-6);
    }
}

test "DiffuseAreaLight PDF_Le keeps position density on the back side" {
    const alloc = std.testing.allocator;
    const shape = LightShape.triangle(Vec3.zero(), Vec3.init(2, 0, 0), Vec3.init(0, 2, 0), null, null, 0, false);
    const n = Vec3.init(0, 0, 1);
    const dirs = [_]Vec3{ n, Vec3.init(1, 0, 0), n.neg() };
    for ([_]bool{ false, true }) |two_sided| {
        var light = try Light.initDiffuseArea(alloc, Transform.identity(), shape, SpecParam.constant(1), null, false, null, 1, two_sided, -1, false, -1);
        defer light.deinit(alloc);
        const half = types.inv_pi * 0.5;
        const expected = if (two_sided) [_]Float{ half, 0, half } else [_]Float{ types.inv_pi, 0, 0 };
        for (dirs, expected) |w, density| {
            const pdf = light.pdfLePos(Vec3.init(0.5, 0.5, 0), n, Vec2.init(0.25, 0.25), w);
            try std.testing.expectEqual(@as(Float, 0.5), pdf.pdf_pos);
            try std.testing.expectEqual(density, pdf.pdf_dir);
        }
    }
}

test "DiffuseAreaLight: Triangle, Textured BLP, Sphere, Disk, Cylinder, alpha & two_sided" {
    const t = std.testing;
    const alloc = t.allocator;
    const swl = spec.sampleVisibleWavelengths(0.37);
    const white = SpecParam.constant(2.0);
    const ctx = LightSampleContext.surface(Vec3.init(0, 0, 0), Vec3.zero(), Vec3.init(0, 0, 1), Vec3.init(0, 0, 1), 0.0);

    // 1. Triangle area light (spherical triangle + cosine warp + alpha mask + two_sided)
    const tri_sh = LightShape.triangle(
        Vec3.init(-1, -1, 2),
        Vec3.init(1, -1, 2),
        Vec3.init(0, 1, 2),
        null,
        null,
        0,
        true, // normal points toward -z (toward origin)
    );
    var tri_light = try Light.initDiffuseArea(alloc, Transform.identity(), tri_sh, white, null, false, null, 1.0, false, 0, false, -1);
    defer tri_light.deinit(alloc);

    const half_alpha = struct {
        fn eval(_: ?*anyopaque, _: i32, _: Vec2, _: i32) Float {
            return 0.5;
        }
    }.eval;
    const zero_alpha = struct {
        fn eval(_: ?*anyopaque, _: i32, _: Vec2, _: i32) Float {
            return 0.0;
        }
    }.eval;

    // With alpha=0 callback, sampleLi is rejected
    try t.expect(!tri_light.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, zero_alpha, null).valid);

    var rng = PbrtRNG.init(7, 13);
    var accepted: usize = 0;
    for (0..64) |_| {
        const u = Vec2.init(rng.nextFloat(), rng.nextFloat());
        const li = tri_light.sampleLi(ctx, u, &swl, false, null, null);
        try t.expect(li.valid and li.pdf > 0.0);
        const pdf_check = tri_light.pdfLi(ctx, li.wi, false);
        try t.expectApproxEqRel(li.pdf, pdf_check, 1e-3);
        const le_s = tri_light.sampleLe(u, Vec2.init(rng.nextFloat(), rng.nextFloat()), &swl, 0.0, null, null);
        try t.expect(le_s.valid and le_s.has_surface_normal);
        const pdf_le = tri_light.pdfLePos(le_s.p_light, le_s.n_light, le_s.uv_light, le_s.ray.d);
        try t.expectApproxEqRel(le_s.pdf_pos, pdf_le.pdf_pos, 1e-5);
        try t.expectApproxEqRel(le_s.pdf_dir, pdf_le.pdf_dir, 1e-5);
        if (tri_light.sampleLi(ctx, u, &swl, false, half_alpha, null).valid) accepted += 1;
    }
    try t.expect(accepted > 10 and accepted < 54);

    // Constant zero-alpha area light becomes delta_position
    const tri_sh2 = LightShape.triangle(Vec3.init(-1, -1, 2), Vec3.init(1, -1, 2), Vec3.init(0, 1, 2), null, null, 0, true);
    var invis_light = try Light.initDiffuseArea(alloc, Transform.identity(), tri_sh2, white, null, false, null, 1.0, false, 0, true, -1);
    defer invis_light.deinit(alloc);
    try t.expectEqual(LightType.delta_position, invis_light.lightType());
    try t.expect(invis_light.sampleLi(ctx, Vec2.init(0.5, 0.5), &swl, false, zero_alpha, null).valid);

    // 2. Textured BilinearPatch area light (PiecewiseConstant2D emission_distrib + bilerp)
    var blp_pix = [_]f32{
        0.1, 0.2, 0.3, 4.0, 2.0, 1.0,
        0.5, 3.0, 0.5, 0.2, 0.2, 0.8,
    };
    const blp_img = Image{
        .width = 2,
        .height = 2,
        .n_channels = 3,
        .fmt = .float,
        .colorspace = .srgb,
        .pixels_f32 = &blp_pix,
    };
    var blp_sh = LightShape.blp(
        Vec3.init(-1, -1, 3),
        Vec3.init(1, -1, 3),
        Vec3.init(-1, 1, 3),
        Vec3.init(1, 1, 3),
        null,
        null,
        0,
        true,
    );
    const dist = (try blpEmissionDistribution(alloc, &blp_img)).?;
    defer {
        dist.deinit(alloc);
        alloc.destroy(dist);
    }
    blp_sh.data.blp.emission_distrib = dist;
    var blp_light = try Light.initDiffuseArea(alloc, Transform.identity(), blp_sh, SpecParam.constant(1.0), &blp_img, false, null, 1.0, true, -1, false, -1);
    defer blp_light.deinit(alloc);
    for (0..32) |_| {
        const u = Vec2.init(rng.nextFloat(), rng.nextFloat());
        const li = blp_light.sampleLi(ctx, u, &swl, false, null, null);
        try t.expect(li.valid and spec.specAnyNonzero(li.L));
        const pdf_check = blp_light.pdfLi(ctx, li.wi, false);
        try t.expectApproxEqRel(li.pdf, pdf_check, 1e-4);
    }
    try t.expect(blp_light.phi(&swl)[0] > 0.0);
    try t.expect(blp_light.bounds() != null);

    // 3. Untextured rectangular BLP (spherical rectangle path)
    const rect_sh = LightShape.blp(
        Vec3.init(-1, -1, 2),
        Vec3.init(1, -1, 2),
        Vec3.init(-1, 1, 2),
        Vec3.init(1, 1, 2),
        null,
        null,
        0,
        true,
    );
    var rect_light = try Light.initDiffuseArea(alloc, Transform.identity(), rect_sh, white, null, false, null, 1.0, false, -1, false, -1);
    defer rect_light.deinit(alloc);
    for (0..32) |_| {
        const u = Vec2.init(rng.nextFloat(), rng.nextFloat());
        const li = rect_light.sampleLi(ctx, u, &swl, false, null, null);
        try t.expect(li.valid);
        try t.expectApproxEqRel(li.pdf, rect_light.pdfLi(ctx, li.wi, false), 1e-3);
    }

    // 4. Sphere, Disk, Cylinder area lights
    const sph_sh = LightShape.sphere(Transform.translate(Vec3.init(0, 0, 4)), 1.0, -1.0, 1.0, 360.0, false);
    var sph_light = try Light.initDiffuseArea(alloc, Transform.identity(), sph_sh, white, null, false, null, 1.0, false, -1, false, -1);
    defer sph_light.deinit(alloc);
    const sph_li = sph_light.sampleLi(ctx, Vec2.init(0.4, 0.6), &swl, false, null, null);
    try t.expect(sph_li.valid);
    try t.expectApproxEqRel(sph_li.pdf, sph_light.pdfLi(ctx, sph_li.wi, false), 1e-5);

    const disk_sh = LightShape.disk(Transform.translate(Vec3.init(0, 0, 3)), 0.0, 1.0, 0.0, 360.0, true);
    var disk_light = try Light.initDiffuseArea(alloc, Transform.identity(), disk_sh, white, null, false, null, 1.0, false, -1, false, -1);
    defer disk_light.deinit(alloc);
    const disk_li = disk_light.sampleLi(ctx, Vec2.init(0.3, 0.7), &swl, false, null, null);
    try t.expect(disk_li.valid);
    try t.expectApproxEqRel(disk_li.pdf, disk_light.pdfLi(ctx, disk_li.wi, false), 1e-4);

    const cyl_sh = LightShape.cylinder(Transform.translate(Vec3.init(0, 0, 4)), 0.5, -1.0, 1.0, 360.0, false);
    var cyl_light = try Light.initDiffuseArea(alloc, Transform.identity(), cyl_sh, white, null, false, null, 1.0, true, -1, false, -1);
    defer cyl_light.deinit(alloc);
    const cyl_li = cyl_light.sampleLi(ctx, Vec2.init(0.5, 0.75), &swl, false, null, null);
    try t.expect(cyl_li.valid);
    try t.expectApproxEqRel(cyl_li.pdf, cyl_light.pdfLi(ctx, cyl_li.wi, false), 1e-4);
}

test "Light tree uses v4 quantization and a compensated receiver normal" {
    const alloc = std.testing.allocator;
    var store = LightStore.init();
    defer store.deinit(alloc);
    for ([_]Vec3{ Vec3.init(0, 2, 0), Vec3.init(1, 3, -2), Vec3.init(-1, 3, -1) }) |p| {
        _ = try store.add(alloc, Light.initPoint(Transform.translate(p), SpecParam.constant(1), 1, -1));
    }
    var ls = try LightSampler.init(alloc, .bvh, store.slice());
    defer ls.deinit(alloc);
    // Preserve the normal even when its squared length rounds to zero.
    const tiny: Float = if (types.float_as_double) 0x1p-600 else 0x1p-80;
    const normals = [_]Vec3{ Vec3.init(3, -4, 12).norm(), Vec3.init(0.25, -0.75, 0.5), Vec3.zero(), Vec3.init(0, tiny, 0) };
    const expected = if (types.float_as_double)
        [_]Float{ 0x1.d544f161961aap-3, 0x1.7d0d6c99e4ae2p-3, 0x1.0fd742ec6081ap-1, 0x1.fffcf418083bep-1 }
    else
        [_]Float{ 0x1.d5459p-3, 0x1.7d0dbap-3, 0x1.0fd742p-1, 0x1.480c8cp-1 };
    for (normals, [_]i32{ 1, 1, 0, 2 }, expected) |n, id, pmf| {
        const ctx = LightSampleContext.surface(Vec3.init(-0.875, -0.75, 1.125), Vec3.zero(), n, n, 0);
        const selected = ls.sample(ctx, 0.5).?;
        try std.testing.expectEqual(id, selected.light_idx);
        try std.testing.expectEqual(pmf, selected.pmf);
        try std.testing.expectEqual(pmf, ls.pmf(ctx, id));
    }
}

test "Light tree excludes a zero-power neighbor and a rejected root from the PMF" {
    const alloc = std.testing.allocator;
    const p = Vec3.init(0, 1, 0);
    const n = Vec3.init(0, 0, 1);
    var store = LightStore.init();
    defer store.deinit(alloc);
    for ([_]Float{ 1, 0 }) |scale| {
        _ = try store.add(alloc, Light.initPoint(Transform.translate(p), SpecParam.constant(1), scale, -1));
    }
    var ls = try LightSampler.init(alloc, .bvh, store.slice());
    defer ls.deinit(alloc);
    const origin = LightSampleContext.surface(Vec3.zero(), Vec3.zero(), Vec3.zero(), Vec3.zero(), 0);
    const selected = ls.sample(origin, 0.5).?;
    try std.testing.expectEqual(0, selected.light_idx);
    try std.testing.expectEqual(1, selected.pmf);
    try std.testing.expectEqual(selected.pmf, ls.pmf(origin, 0));
    try std.testing.expectEqual(0, ls.pmf(origin, 1));
    const surface = LightSampleContext.surface(p, Vec3.zero(), n, n, 0);
    try std.testing.expect(ls.sample(surface, 0.5) == null);
    try std.testing.expectEqual(0, ls.pmf(surface, 0));
}

test "infinite group PMF matches both divisions in the sample" {
    const alloc = std.testing.allocator;
    var store = LightStore.init();
    defer store.deinit(alloc);
    _ = try store.add(alloc, Light.initPoint(Transform.identity(), SpecParam.constant(1), 1, -1));
    for (0..5) |_| {
        _ = try store.add(alloc, Light.initDistant(Transform.identity(), SpecParam.constant(1), 1));
    }
    const ctx = LightSampleContext.surface(Vec3.init(0, 0, 2), Vec3.zero(), Vec3.zero(), Vec3.zero(), 0);
    for ([_]LightSamplerKind{ .bvh, .exhaustive }) |kind| {
        var sampler = try LightSampler.init(alloc, kind, store.slice());
        defer sampler.deinit(alloc);
        const selected = sampler.sample(ctx, 0.25).?;
        try std.testing.expectEqual(2, selected.light_idx);
        const p_infinite: Float = 5.0 / 6.0;
        try std.testing.expectEqual(p_infinite / 5, selected.pmf);
        try std.testing.expectEqual(selected.pmf, sampler.pmf(ctx, selected.light_idx));
    }
}

test "uniform light probability is rounded before promotion" {
    const sampler = UniformLightSampler.init(3);
    const chosen = sampler.sampleNoCtx(0.5).?;
    try std.testing.expectEqual(@as(i32, 1), chosen.light_idx);
    try std.testing.expectEqual(@as(Float, 0x1.555556p-2), chosen.pmf);
    try std.testing.expectEqual(chosen.pmf, sampler.pmfNoCtx(chosen.light_idx));
}

test "All 4 Light Samplers: PMF sums to 1.0, BVH tree parity, deep trails & ISS-45/49" {
    const t = std.testing;
    const alloc = t.allocator;

    // Build mixed scene with finite + infinite + zero-power lights via LightStore
    var store = LightStore.init();
    defer store.deinit(alloc);
    _ = try store.add(alloc, Light.initPoint(Transform.translate(Vec3.init(-2, 1, 2)), SpecParam.constant(1.0), 1.0, -1));
    _ = try store.add(alloc, Light.initPoint(Transform.translate(Vec3.init(2, -1, 3)), SpecParam.constant(5.0), 2.0, -1));
    _ = try store.add(alloc, Light.initSpot(Transform.translate(Vec3.init(0, 0, -2)), SpecParam.constant(3.0), 1.0, 60.0, 30.0, -1));
    _ = try store.add(alloc, Light.initPoint(Transform.translate(Vec3.init(1, 1, 1)), SpecParam.constant(0.0), 0.0, -1)); // black light
    _ = try store.add(alloc, Light.initUniformInfinite(Transform.identity(), SpecParam.constant(1.0), 0.5));
    _ = try store.add(alloc, Light.initDistant(Transform.identity(), SpecParam.constant(2.0), 1.0));
    store.preprocessAll(Bounds3.init(Vec3.init(-5, -5, -5), Vec3.init(5, 5, 5)));
    try t.expectEqual(@as(usize, 1), store.infinite_light_indices.items.len);

    const ctx = LightSampleContext.surface(Vec3.init(0, 0, 0), Vec3.zero(), Vec3.init(0, 0, 1), Vec3.init(0, 0, 1), 0.0);

    for ([_]LightSamplerKind{ .uniform, .power, .bvh, .exhaustive }) |skind| {
        var sampler = try LightSampler.init(alloc, skind, store.slice());
        defer sampler.deinit(alloc);

        // Sum of PMFs across all lights must equal 1.0
        var sum_pmf: Float = 0.0;
        var sum_pmf_no_ctx: Float = 0.0;
        for (0..store.count()) |idx| {
            const p_ctx = sampler.pmf(ctx, @intCast(idx));
            const p_nc = sampler.pmfNoCtx(@intCast(idx));
            try t.expect(p_ctx >= 0.0 and m.cfIsfinite(p_ctx));
            try t.expect(p_nc >= 0.0 and m.cfIsfinite(p_nc));
            sum_pmf += p_ctx;
            sum_pmf_no_ctx += p_nc;
        }
        try t.expectApproxEqAbs(@as(Float, 1.0), sum_pmf, 1e-5);
        try t.expectApproxEqAbs(@as(Float, 1.0), sum_pmf_no_ctx, 1e-5);

        // Every sampled light's reported PMF must match sampler.pmf()
        for (0..64) |k| {
            const uu = (@as(Float, @floatFromInt(k)) + 0.5) / 64.0;
            const s = sampler.sample(ctx, uu) orelse unreachable;
            try t.expect(s.light_idx >= 0 and s.light_idx < @as(i32, @intCast(store.count())));
            try t.expect(s.pmf > 0.0);
            try t.expectApproxEqRel(s.pmf, sampler.pmf(ctx, s.light_idx), 1e-5);

            const snc = sampler.sampleNoCtx(uu) orelse unreachable;
            try t.expectApproxEqRel(snc.pmf, sampler.pmfNoCtx(snc.light_idx), 1e-5);
        }
    }

    // BVHLightSampler exact tree split/partition/translated-endpoint parity (from c/tests/test_media_lights.c)
    const TreeLightProbe = struct { x: Float, y: Float, scale: Float, u: Float, pmf: Float };
    const checkTree = struct {
        fn run(a: std.mem.Allocator, probes: []const TreeLightProbe, p_ref: Vec3) !void {
            const lights = try a.alloc(Light, probes.len);
            defer {
                for (lights) |*l| l.deinit(a);
                a.free(lights);
            }
            for (probes, 0..) |pr, i| {
                lights[i] = Light.initPoint(Transform.translate(Vec3.init(pr.x, pr.y, 0.0)), SpecParam.constant(1.0), pr.scale, -1);
            }
            var ls = try BVHLightSampler.init(a, lights);
            defer ls.deinit(a);
            const c = LightSampleContext.point(p_ref, 0.0);
            const tol: Float = if (types.float_as_double) 1e-4 else 1e-6;
            for (probes, 0..) |pr, i| {
                const got_pmf = ls.pmf(c, @intCast(i));
                try t.expectApproxEqAbs(pr.pmf, got_pmf, tol);
                const s = ls.sample(c, pr.u) orelse unreachable;
                try t.expectEqual(@as(i32, @intCast(i)), s.light_idx);
                try t.expectApproxEqAbs(pr.pmf, s.pmf, tol);
                try t.expectApproxEqRel(s.pmf, ls.pmf(c, s.light_idx), 1e-5);
            }
        }
    }.run;

    try checkTree(alloc, &.{
        .{ .x = -3, .y = -5, .scale = 1, .u = 0.005, .pmf = 0.012178779 },
        .{ .x = -4, .y = -4, .scale = 100, .u = 0.50, .pmf = 0.979556978 },
        .{ .x = 4, .y = -6, .scale = 1, .u = 0.016, .pmf = 0.008264231 },
    }, Vec3.init(0, 0, 2));

    try checkTree(alloc, &.{
        .{ .x = 1, .y = -6, .scale = 1, .u = 0.00005, .pmf = 0.000137047 },
        .{ .x = -3, .y = 4, .scale = 1000, .u = 0.75, .pmf = 0.463705391 },
        .{ .x = -2, .y = 2, .scale = 5, .u = 0.534, .pmf = 0.005603064 },
        .{ .x = -3, .y = -2, .scale = 1000, .u = 0.25, .pmf = 0.528775692 },
        .{ .x = 0, .y = -4, .scale = 2, .u = 0.0004, .pmf = 0.000561893 },
        .{ .x = 6, .y = -4, .scale = 10, .u = 0.0012, .pmf = 0.001216906 },
    }, Vec3.init(0, 0, 2));

    try checkTree(alloc, &.{
        .{ .x = 999997, .y = 0, .scale = 1, .u = 0.50, .pmf = 0.661213398 },
        .{ .x = 999997.125, .y = 0, .scale = 1, .u = 0.9, .pmf = 0.330606699 },
        .{ .x = 999998.5, .y = 0, .scale = 1, .u = 0.995, .pmf = 0.007166203 },
        .{ .x = 1000001, .y = 0, .scale = 1, .u = 0.9999, .pmf = 0.001013756 },
    }, Vec3.init(999997, 0, 0.125));

    // Deep 64-bit trails (depth > 32)
    {
        const N = 64;
        var deep_lights: [N]Light = undefined;
        var x: Float = 0x1p48;
        for (0..N) |i| {
            deep_lights[i] = Light.initPoint(
                Transform.translate(Vec3.init(x, x, 0.0)),
                SpecParam.constant(1.0 + @as(Float, @floatFromInt(i))),
                1.0,
                -1,
            );
            x *= 0.125;
        }
        defer for (&deep_lights) |*l| l.deinit(alloc);

        var dls = try BVHLightSampler.init(alloc, &deep_lights);
        defer dls.deinit(alloc);
        const dctx = LightSampleContext.point(Vec3.init(0, 0, 1), 0.0);
        var deep_count: usize = 0;
        for (0..512) |k| {
            const s = dls.sample(dctx, (@as(Float, @floatFromInt(k)) + 0.5) / 512.0) orelse unreachable;
            if ((dls.light_bit_trails[@intCast(s.light_idx)] >> 32) != 0) deep_count += 1;
            try t.expect(s.pmf > 0.0);
            try t.expectApproxEqAbs(s.pmf, dls.pmf(dctx, s.light_idx), 1e-6);
        }
        try t.expect(deep_count > 0);
    }

    // ISS-45/49: zero-extent coincident point + huge overflow lights
    {
        const zero_b = Bounds3{ .pmin = Vec3.zero(), .pmax = Vec3.zero() };
        const cone = boundSubtendedDirections(zero_b, Vec3.zero());
        try t.expect(m.cfIsfinite(cone.cos_theta) and cone.cos_theta == 1.0);

        const huge = types.float_max / 1e4;
        var huge_lights = [3]Light{
            Light.initPoint(Transform.translate(Vec3.zero()), SpecParam.constant(1.0), huge, -1),
            Light.initPoint(Transform.translate(Vec3.zero()), SpecParam.constant(1.0), huge, -1),
            Light.initPoint(Transform.translate(Vec3.init(0, 0, 1e-3)), SpecParam.constant(1.0), huge, -1),
        };
        defer for (&huge_lights) |*l| l.deinit(alloc);

        var hls = try BVHLightSampler.init(alloc, &huge_lights);
        defer hls.deinit(alloc);
        var rng = PbrtRNG.init(1337, 1);
        for ([_]Vec3{ Vec3.zero(), Vec3.init(0, 0, 1) }) |nrm| {
            const hctx = LightSampleContext.surface(Vec3.zero(), Vec3.zero(), nrm, nrm, 0.0);
            for (0..64) |_| {
                const s = hls.sample(hctx, rng.nextFloat()) orelse unreachable;
                try t.expect(m.cfIsfinite(s.pmf) and s.pmf > 0.0);
                const p2 = hls.pmf(hctx, s.light_idx);
                try t.expect(m.cfIsfinite(p2));
                try t.expectApproxEqRel(s.pmf, p2, 1e-5);
            }
        }
    }
}

test "infinite light endpoint rounds the displacement before addition" {
    const e: Float = if (Float == f32) 0x1p-14 else 0x1p-29;
    const wi = Vec3.init(0.5 + e, 0, 0);
    const point = infiniteLightPoint(Vec3.init(-0.25, 0, 0), wi, (0.5 - e) / 2);
    try std.testing.expectEqual(@as(Float, 0), point.x);
}

test "infinite image illuminance accumulates each channel in double precision" {
    // This 7x7 map distinguishes a per-pixel RGB sum even in an FP32 build.
    var values: [7 * 7 * 3]f32 = undefined;
    for (0..7) |y| {
        for (0..7) |x| {
            for (0..3) |c| {
                const value = 1 + (1 + 3 * x + 5 * y + 11 * c) % 32;
                values[3 * (7 * y + x) + c] = @as(f32, @floatFromInt(value)) / 32;
            }
        }
    }
    const im = Image{ .width = 7, .height = 7, .n_channels = 3, .fmt = .float, .pixels_f32 = &values };
    const cs = spec.getColorSpace(.srgb);
    const ill = SpecParam.named(cs.illuminant_id);
    const ke = lightImageIlluminance(&im, cs);
    const scale = (1 / ill.toPhotometric()) * (23 / ke);
    try std.testing.expectEqual(@as(Float, if (Float == f64) 0.12473756609268845 else 0.1247376874089241), scale);
}

test "image light normalization uses renderer-precision channels and the stored Y map" {
    const t = std.testing;
    // Same two-sided sphere and 13 x 7 sRGB map as the v4 power fixture.
    var pixels: [13 * 7 * 3]u8 = undefined;
    for (0..7) |y| {
        for (0..13) |x| {
            for (0..3) |c| {
                pixels[3 * (13 * y + x) + c] =
                    @intCast(10 + (13 + 53 * x + 87 * y + 43 * c + 19 * y * x + 17 * y * c + 29 * x * c) % 244);
            }
        }
    }
    const im = Image{
        .width = 13,
        .height = 7,
        .n_channels = 3,
        .fmt = .u8,
        .u8_encoding = .srgb,
        .pixels_u8 = &pixels,
    };
    const cs = spec.getColorSpace(.srgb);
    const ill = SpecParam.named(cs.illuminant_id);
    const r: Float = 0.7;
    const area = 2 * types.pi * r * (r + r);
    const ke = lightImageMeanLuminance(&im, cs) * (2 * area * types.pi);
    const scale = (1 / ill.toPhotometric()) * (23 / ke);
    var proj = try ProjectionLight.init(t.allocator, Transform.identity(), im, false, cs, 1, 63, -1);
    defer proj.deinit(t.allocator);
    var sum_y: Float = 0;
    var map = try lightGoniometricImage(t.allocator, &im, &sum_y);
    defer map.deinit(t.allocator);
    try t.expect(map.n_channels == 1 and map.pixels_u8 != null and map.pixels_f32 == null);
    try t.expectEqual(@as(Float, if (Float == f64) 0.018753395283143345 else 0.018753424286842346), scale);
    try t.expectEqual(@as(Float, if (Float == f64) 0x1.ed80ccd9b9612p-2 else 0x1.ed80aep-2), proj.power());
    try t.expectEqual(@as(Float, if (Float == f64) 0x1.cdd3dc82dbf66p-1 else 0x1.cdd3cap-1), lightImageIlluminance(&im, cs));
    try t.expectEqual(@as(Float, if (Float == f64) 0x1.b555782ddd34cp+4 else 0x1.b5557ap+4), sum_y);

    // Round r*r before the subtraction in the equal-area pixel map.
    const p = Vec2.init(@as(f32, @bitCast(@as(u32, 0x3b808000))), @as(f32, @bitCast(@as(u32, 0x3f101000))));
    try t.expectEqual(@as(Float, if (Float == f64) -0x1.c587a3ep-3 else -0x1.c587ap-3), vm.equalAreaSquareToSphere(p).z);
}

test "byte image lights preserve the spectrum through direct and compensated sampling" {
    const t = std.testing;
    // Reference RGBIlluminantSpectrum samples for linear and sRGB bytes.
    const expected: [2][4]Float = if (Float == f64) .{
        .{ 0x1.3f0e918d3ea94p-1, 0x1.7c01cd199f353p-3, 0x1.9b56f675ffb8dp-6, 0x1.567245712ea20p-8 },
        .{ 0x1.1415d3b072bfap-2, 0x1.9aa29bbdfc008p-5, 0x1.eab905295fe41p-8, 0x1.dd4b5cd441489p-10 },
    } else .{
        .{ 0x1.3f0ea4p-1, 0x1.7c01f8p-3, 0x1.9b56f6p-6, 0x1.56721cp-8 },
        .{ 0x1.1415d4p-2, 0x1.9aa296p-5, 0x1.eab8f6p-8, 0x1.dd4b9p-10 },
    };
    var pixels = [_]u8{ 17, 98, 143 };
    const swl = spec.sampleUniformWavelengths(0.25, spec.lambda_min, spec.lambda_max);
    const scale: Float = @as(f32, 1.357);
    for ([_]codec.ImgEncoding{ .linear, .srgb }, expected) |enc, values| {
        const img = Image{ .width = 1, .height = 1, .n_channels = 3, .fmt = .u8, .u8_encoding = enc, .pixels_u8 = &pixels };
        var light = try Light.initImageInfinite(t.allocator, Transform.identity(), img, false, null, scale);
        defer light.deinit(t.allocator);
        light.preprocess(Bounds3.init(Vec3.init(-1, 0, 0), Vec3.init(1, 0, 0)));
        const ctx = LightSampleContext.point(Vec3.zero(), 0);
        const uv = Vec2.init(0.23, 0.35);
        const le = light.sampleLe(uv, Vec2.init(0.5, 0.5), &swl, 0, null, null);
        const phi = light.phi(&swl);
        try t.expect(le.valid);
        inline for (values, 0..) |v, k| {
            try t.expectEqual(scale * v, le.L[k]);
            try t.expectEqual(4 * types.pi * types.pi * scale * v, phi[k]);
        }
        for ([_]bool{ false, true }) |comp| {
            const li = light.sampleLi(ctx, uv, &swl, comp, null, null);
            try t.expect(li.valid);
            try t.expectEqual(types.inv_4pi, li.pdf);
            inline for (values, 0..) |v, k| try t.expectEqual(scale * v, li.L[k]);
        }
    }
}

test "point sources scale intensity before inverse-square falloff" {
    const t = std.testing;
    var value = [_]f32{0.713};
    const map = Image{ .width = 1, .height = 1, .n_channels = 1, .fmt = .float, .pixels_f32 = &value };
    const intensity: Float = @as(f32, 1.237);
    const scale: Float = @as(f32, 1.357);
    const swl = spec.sampleUniformWavelengths(0.25, spec.lambda_min, spec.lambda_max);
    var lights = [_]Light{
        Light.initPoint(Transform.identity(), SpecParam.constant(intensity), scale, -1),
        Light.initSpot(Transform.identity(), SpecParam.constant(intensity), scale, 45, 30, -1),
        try Light.initGoniometric(t.allocator, Transform.identity(), SpecParam.constant(intensity), scale, map, false, -1),
    };
    defer for (&lights) |*light| light.deinit(t.allocator);
    for (1..16) |i| {
        const p = Vec3.init(0.125, 0.25, 0.65 + @as(f32, @floatFromInt(i)) * 0.17);
        const ctx = LightSampleContext.point(p, 0);
        for (&lights, 0..) |*light, j| {
            const li = light.sampleLi(ctx, Vec2.init(0, 0), &swl, false, null, null);
            var emitted = scale * intensity;
            if (j == 2) emitted *= value[0];
            try t.expect(li.valid);
            try t.expectEqual(emitted / p.lenSq(), li.L[0]);
        }
    }
}

test "clipped sphere light skips the nearer root and rejects missing directions" {
    const t = std.testing;
    const center = Vec3.init(2, -3, 4);
    const shape = LightShape.sphere(Transform.translate(center), 1, -0.5, 0.5, 90, true);
    const x = Vec3.init(1, 0, 0);
    const hit = shape.intersect(Ray.init(center.sub(x.scale(3)), x, 0, -1));
    try t.expect(hit.hit);
    try t.expectApproxEqAbs(@as(Float, 4), hit.t, 2e-6);
    try t.expectEqual(center.add(x), hit.p);
    try t.expectEqual(x.neg(), hit.n);
    try t.expectEqual(@as(Float, 0), hit.uv.x);
    try t.expectApproxEqAbs(@as(Float, 0.5), hit.uv.y, 1e-6);

    // At the center, distance and absolute cosine are both one. This band
    // covers a quarter turn and has unit height, so its area is pi / 2.
    const ctx = LightSampleContext.point(center, 0);
    try t.expectApproxEqAbs(@as(Float, 2 / types.pi), shape.pdfFromCtx(ctx, x), 1e-6);
    try t.expectEqual(@as(Float, 0), shape.pdfFromCtx(ctx, x.neg()));
    try t.expectEqual(@as(Float, 0), shape.pdfFromCtx(ctx, Vec3.init(0, 0, 1)));
}

test "deep BVH light PMF intervals recover every leaf including high trail bits" {
    const t = std.testing;
    // v4 DeepBitTrail, then a larger tree that needs bit 33 even when the
    // depth-30 split is balanced. The array is in traversal order.
    for ([_]usize{ 35, 39 }, 0..) |n, k| {
        var points: [39]Light = undefined;
        var x: Float = if (k == 0) 0x1p-51 else 0x1p-57;
        for (points[0..n], 0..) |*light, i| {
            light.* = Light.initPoint(Transform.translate(Vec3.init(x, x, 0)), SpecParam.constant(1), if (i == 1) 2 else 1, -1);
            x *= 8;
        }
        defer for (points[0..n]) |*l| l.deinit(t.allocator);
        var sampler = try BVHLightSampler.init(t.allocator, points[0..n]);
        defer sampler.deinit(t.allocator);
        const ctx = LightSampleContext.point(Vec3.init(0, 0, x / 8), 0);
        var sum: Float = 0;
        var trails: u64 = 0;
        for (0..n) |i| {
            const pmf = sampler.pmf(ctx, @intCast(i));
            try t.expect(pmf > 0);
            const leaf = sampler.sample(ctx, sum + pmf / 2) orelse return error.TestUnexpectedResult;
            try t.expectEqual(@as(i32, @intCast(i)), leaf.light_idx);
            try t.expectApproxEqAbs(pmf, leaf.pmf, 1e-6);
            sum += pmf;
            trails |= sampler.light_bit_trails[i];
        }
        try t.expectApproxEqAbs(@as(Float, 1), sum, 1e-5);
        try t.expect((trails >> @intCast(32 + k)) != 0);
    }
}

test "image infinite emission transforms and normalizes the ray before choosing a texel" {
    const t = std.testing;
    var pixels: [12]f32 = @splat(0);
    pixels[9..12].* = .{ 1, 0.5, 0.25 };
    const img = Image{ .width = 2, .height = 2, .n_channels = 3, .fmt = .float, .colorspace = .srgb, .pixels_f32 = &pixels };
    const cs = spec.getColorSpace(.srgb);
    var light = try Light.initImageInfinite(t.allocator, Transform.rotateY(90), img, false, cs, 2);
    defer light.deinit(t.allocator);
    const swl = spec.sampleVisibleWavelengths(0.5);
    const expected = spec.rgbIlluminantSample(cs, Vec3.init(1, 0.5, 0.25), &swl);
    var ray = Ray.init(Vec3.init(1, 2, 3), Vec3.init(4, 1, -1), 0, -1);
    const lit = light.le(ray, &swl);
    ray.d = Vec3.init(4, 1, 1);
    const dark = light.le(ray, &swl);
    inline for (0..4) |j| {
        try t.expect(lit[j] == 2 * expected[j] and lit[j] > 0);
        try t.expectEqual(@as(Float, 0), dark[j]);
    }
}

test "direction cone unions with empty, orthogonal and opposite rays" {
    const t = std.testing;
    const empty = DirectionCone.empty();
    const x = DirectionCone.fromDir(Vec3.init(2, 0, 0));
    const y = DirectionCone.fromDir(Vec3.init(0, 1, 0));
    try t.expect(empty.unionCone(empty).isEmpty());
    try t.expect(x.unionCone(empty).w.x == 1);
    try t.expect(empty.unionCone(y).w.y == 1);
    const xy = x.unionCone(y);
    try t.expectApproxEqAbs(@as(Float, 0.7071067811865475), xy.cos_theta, 1e-6);
    try t.expectApproxEqAbs(xy.cos_theta, xy.w.x, 1e-6);
    try t.expectApproxEqAbs(xy.cos_theta, xy.w.y, 1e-6);
    try t.expect(x.unionCone(DirectionCone.fromDir(x.w.neg())).cos_theta == -1);
}

test "clipped area lights sample both emission sides and keep the original cone density" {
    const t = std.testing;
    const xf = Transform.translate(Vec3.init(0, 0, 4));
    const emitters = [_]LightShape{
        LightShape.sphere(xf, 1, 0, 1, 90, false),
        LightShape.disk(xf, 0, 1, 0.5, 90, false),
        LightShape.sphere(xf, 1, 0, 0, 360, false),
        LightShape.disk(xf, 0, 1, 1, 360, false),
    };
    const swl = spec.sampleVisibleWavelengths(0.5);
    const ctx = LightSampleContext.point(Vec3.zero(), 0);
    const axis = Vec3.init(0, 0, 1);
    const u = Vec2.init(0.625, 0.5);
    for (emitters, 0..) |shape, i| {
        var light = try Light.initDiffuseArea(t.allocator, xf, shape, SpecParam.constant(1), null, false, null, 1, true, -1, false, -1);
        defer light.deinit(t.allocator);
        if (i >= 2) {
            try t.expect(!light.sampleLi(ctx, u, &swl, false, null, null).valid);
            try t.expect(!light.sampleLe(u, u, &swl, 0, null, null).valid);
            try t.expectEqual(@as(Float, 0), light.pdfLi(ctx, axis, false));
            const pdf = light.pdfLePos(Vec3.init(0, 0, 4), axis, u, axis);
            try t.expectEqual(@as(Float, 0), pdf.pdf_pos);
            try t.expectApproxEqAbs(@as(Float, 0.5 / types.pi), pdf.pdf_dir, 1e-6);
            continue;
        }
        for ([_]Float{ 0.25, 0.75 }) |side| {
            const le = light.sampleLe(u, Vec2.init(side, 0.5), &swl, 0, null, null);
            try t.expect(le.valid and le.has_surface_normal and le.L[0] == 1);
            try t.expectApproxEqAbs(@as(Float, if (side < 0.5) 1 else -1), le.n_light.dot(le.ray.d), 1e-6);
            try t.expectApproxEqAbs(1 / shape.area, le.pdf_pos, 1e-6);
            try t.expectApproxEqAbs(@as(Float, 0.5 / types.pi), le.pdf_dir, 1e-6);
            const pdf = light.pdfLePos(le.p_light, le.n_light, le.uv_light, le.ray.d);
            try t.expectApproxEqAbs(le.pdf_pos, pdf.pdf_pos, 1e-6);
            try t.expectApproxEqAbs(le.pdf_dir, pdf.pdf_dir, 1e-6);
            // A quarter turn maps u.y = 1/2 to phi = pi/4. The sphere has
            // z = 3/8 and the annulus has squared radius 23/32.
            const xy: Float = if (i == 0) 0.6555055301063447 else 0.5994789404140899;
            try t.expectApproxEqAbs(xy, le.p_light.x, 2e-6);
            try t.expectApproxEqAbs(xy, le.p_light.y, 2e-6);
            try t.expectApproxEqAbs(@as(Float, if (i == 0) 4.375 else 4), le.p_light.z, 2e-6);
            try t.expectApproxEqAbs(@as(Float, 0.5), le.uv_light.x, 2e-6);
            try t.expectApproxEqAbs(@as(Float, if (i == 0) 0.244714587078246 else 0.304417504218683), le.uv_light.y, 2e-6);
        }
        if (i == 0) {
            // Only one azimuth reaches the far quarter. Its density stays
            // that of the original cone, without conditioning on acceptance.
            const full = shapes.Sphere.init(xf, false, 1, -1, 1, 360);
            const sc = shapes.ShapeSampleContext{};
            for (0..4) |j| {
                const v = Vec2.init(0.25, (@as(Float, @floatFromInt(j)) + 0.5) / 4);
                const proposal = full.sampleFromCtx(&sc, v);
                const wi = proposal.p.norm();
                const li = light.sampleLi(ctx, v, &swl, false, null, null);
                try t.expect(proposal.valid and li.valid == (j == 2));
                const pdf = light.pdfLi(ctx, wi, false);
                if (j != 2) {
                    try t.expectEqual(@as(Float, 0), pdf);
                    continue;
                }
                try t.expect(li.p_light.z > 4 and li.p_light.x > 0 and li.p_light.y > 0);
                try t.expectApproxEqAbs(@as(Float, 0), li.wi.dist(wi), 2e-6);
                try t.expectApproxEqAbs(proposal.pdf, li.pdf, 1e-6);
                try t.expectApproxEqAbs(li.pdf, pdf, 1e-5);
                try t.expectApproxEqAbs(li.pdf, light.pdfLi(ctx, li.wi, false), 1e-5);
            }
        } else {
            try t.expectEqual(@as(Float, 0), light.pdfLi(ctx, axis, false));
            const li = light.sampleLi(ctx, u, &swl, false, null, null);
            try t.expect(li.valid);
            const d2: Float = 16.0 + 23.0 / 32.0;
            try t.expectApproxEqAbs(d2 * m.cfSqrt(d2) / (4 * shape.area), li.pdf, 1e-5);
            try t.expectApproxEqAbs(li.pdf, light.pdfLi(ctx, li.wi, false), 1e-5);
        }
    }
}

test "area alpha acceptance leaves the sampling PDFs unchanged" {
    const t = std.testing;
    const swl = spec.sampleVisibleWavelengths(0.25);
    const tri = LightShape.triangle(Vec3.init(0, 0, 2), Vec3.init(2, 0, 2), Vec3.init(0, 2, 2), null, null, 17, false);
    var light = try Light.initDiffuseArea(t.allocator, Transform.identity(), tri, SpecParam.constant(2), null, false, null, 1, false, 5, false, -1);
    defer light.deinit(t.allocator);
    const alpha = struct {
        fn eval(ctx: ?*anyopaque, tex_id: i32, _: Vec2, face: i32) Float {
            if (tex_id != 5 or face != 17) return 0;
            const value: *const Float = @ptrCast(@alignCast(ctx.?));
            return value.*;
        }
    }.eval;
    const u = [_]Vec2{ Vec2.init(0.375, 0.375), Vec2.init(0.5, 0.875) };
    const p = [_]Vec3{ Vec3.init(0.375, 1.25, 2), Vec3.init(1.25, 0.25, 2) };
    const n = Vec3.init(0, 0, 1);
    // v4 HashFloat(Point3f) at the exact surface positions, before ray offset.
    const threshold = if (Float == f64) [_]Float{ 0x1.1c7c728p-4, 0x1.88e45222p-1 } else [_]Float{ 0x1.8c0dfp-2, 0x1.6a1a86p-1 };
    for (p, u, threshold, 0..) |point, sample, limit, i| {
        // The distant receiver forces area sampling, with a vertical
        // connection of length 128 and solid-angle density 128^2 / 2.
        const ctx = LightSampleContext.point(point.add(Vec3.init(0, 0, 128)), 0);
        try t.expectEqual(@as(Float, 8192), light.pdfLi(ctx, n.neg(), false));
        var values = [_]Float{ 0, 1, 0.5, limit, std.math.nextAfter(Float, limit, 0) };
        const accepted = [_]bool{ false, true, i == 0, true, false };
        for (&values, accepted) |*a, valid| {
            const le = light.sampleLe(sample, Vec2.init(0.5, 0.5), &swl, 0, alpha, a);
            try t.expectEqual(valid, le.valid);
            if (le.valid) {
                try t.expectEqual(point, le.p_light);
                try t.expect(le.pdf_pos == 0.5 and le.pdf_dir == types.inv_pi);
                try t.expectEqual(@as(Float, 2), le.L[0]);
            }
            const li = light.sampleLi(ctx, sample, &swl, false, alpha, a);
            try t.expectEqual(valid, li.valid);
            if (li.valid) {
                try t.expectEqual(point, li.p_light);
                try t.expect(li.wi.z == -1 and li.pdf == 8192 and li.L[0] == 2);
            }
            const L = light.lArea(point, n, Vec2.init(0, 0), n, &swl, alpha, a);
            try t.expect(if (valid) L[0] == 2 else spec.specIsZero(L));
        }
        const pdf = light.pdfLePos(point, n, Vec2.init(0, 0), n);
        try t.expect(pdf.pdf_pos == 0.5 and pdf.pdf_dir == types.inv_pi);
    }
    var half: Float = 0.5;
    try t.expect(spec.specIsZero(light.lArea(Vec3.init(0, 0, 2), n, Vec2.init(0, 0), n, &swl, alpha, &half)));
    try t.expectEqual(@as(Float, 2), light.lArea(Vec3.init(-0.0, 0, 2), n, Vec2.init(0, 0), n, &swl, alpha, &half)[0]);
}
