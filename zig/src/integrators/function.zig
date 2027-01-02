// SPDX-License-Identifier: Apache-2.0
// Estimate six unit-integral functions on [0,1)^2 and report the error
// versus sample count. The optional preview uses its own PCG stream.
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const fs = @import("../sys/fs.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("../core/vecmath.zig");
const spec = @import("../core/spectrum.zig");
const sampling = @import("../core/sampling.zig");
const codec = @import("../codec/codec.zig");
const sc = @import("../scene/scene.zig");
const Float = types.Float;

const Function = struct {
    kind: sc.FunctionKind,
    sine: f64 = 0,
    cosine: f64 = 0,
    gain: f64 = 0,
    norm: f64 = 0,

    fn init(kind: sc.FunctionKind) Function {
        var f = Function{ .kind = kind };
        if (kind == .rotatedcheckerboard) {
            const angle: f64 = vm.radians(45);
            f.sine = m.sin(angle);
            f.cosine = m.cos(angle);
        } else if (kind == .gaussian) {
            const integral = m.erf(0.5 / (0.25 * 1.414213562373095));
            f.gain = 1 / @sqrt(@as(f64, 2 * types.pi) * 0.25 * 0.25);
            f.norm = integral * integral;
        }
        return f;
    }

    fn checker(x: Float, y: Float) Float {
        const ix: i32 = @intFromFloat(10 * x);
        const iy: i32 = @intFromFloat(10 * y);
        return if ((ix ^ iy) & 1 != 0) 2 else 0;
    }

    fn eval(self: Function, x: Float, y: Float) Float {
        return switch (self.kind) {
            .step => if (x < 0.5) 2 else 0,
            .diagonal => if (x + y < 1) 2 else 0,
            .disk => blk: {
                const dx = x - 0.5;
                const dy = y - 0.5;
                break :blk if (@sqrt(dx * dx + dy * dy) < 0.5) @floatCast(4 / @as(f64, types.pi)) else 0;
            },
            .checkerboard => checker(x, y),
            .rotatedcheckerboard => blk: {
                const rx: Float = @floatCast((10 + x * self.cosine) - y * self.sine);
                const ry: Float = @floatCast((10 + x * self.sine) + y * self.cosine);
                break :blk @floatCast(@as(f64, checker(rx, ry)) / 1.00006866455078125);
            },
            .gaussian => blk: {
                const dx = @as(f64, x) - 0.5;
                const dy = @as(f64, y) - 0.5;
                const gx = self.gain * m.exp(-(dx * dx) / 0.125);
                const gy = self.gain * m.exp(-(dy * dy) / 0.125);
                break :blk @floatCast(gx * gy / self.norm);
            },
        };
    }
};

const Action = enum { skip, accumulate, report };

fn action(kind: sampling.SamplerKind, n: i32, skip_bad: bool) Action {
    if (!skip_bad) return .report;
    switch (kind) {
        .stratified => {
            const root: i32 = @intFromFloat(@sqrt(@as(f64, @floatFromInt(n))));
            if (root * root != n) return .skip;
        },
        .padded_sobol => if (n & (n - 1) != 0) return .accumulate,
        .halton => {
            var rest = n;
            while (rest > 1 and @rem(rest, 6) == 0) rest = @divExact(rest, 6);
            if (rest != 1) return .accumulate;
        },
        else => {},
    }
    return .report;
}

// Halton draws both dimensions' permutation seeds before the Owen hashes.
// The hash randomizers only consume the second word of each 64-bit draw.
fn initializeKeys(keys: [][2]u32, sampler: *const sampling.Sampler) void {
    var rng = vm.PbrtRNG.default();
    const halton = sampler.kind == .halton;
    const permute = halton and sampler.randomize == .permute_digits;
    if (halton and !permute) rng.advance(@intCast(2 * keys.len));
    for (0..2) |dim| {
        for (keys) |*pair| {
            if (!permute) _ = rng.nextU32();
            pair[dim] = rng.nextU32();
        }
    }
}

fn qmc(kind: sampling.SamplerKind, mode: sampling.RandomizeStrategy, index: i32, dim: usize, seed: u32) Float {
    if (kind == .padded_sobol) return sampling.sobolSample(index, dim, mode, seed);
    if (mode == .none) return sampling.radicalInverse(dim, @intCast(index));
    if (mode != .permute_digits) return sampling.owenScrambledRadicalInverse(dim, @intCast(index), seed);

    // Generate only the requested digit, avoiding a full table per pixel.
    const base: u32 = @intCast(2 + dim);
    const limit = std.math.maxInt(u64) / @as(u64, base) - base;
    const inv = 1 / @as(Float, @floatFromInt(base));
    var weight: Float = 1;
    var rev: u64 = 0;
    var a: u32 = @intCast(index);
    var d: i32 = 0;
    while (1 - @as(Float, @floatFromInt(base - 1)) * weight < 1 and rev < limit) : (d += 1) {
        const key: u32 = @truncate(vm.hashI32_3(@intCast(base), d, @bitCast(seed)));
        rev = rev * base + @as(u32, @intCast(vm.permutationElement(a % base, base, key)));
        a /= base;
        weight *= inv;
    }
    return @min(weight * @as(Float, @floatFromInt(rev)), types.one_minus_eps);
}

const Pass = struct {
    scene: *const sc.Scene,
    function: Function,
    width: usize,
    sums: []f64,
    keys: [][2]u32 = &.{},
    n: i32 = 0,
    factor: i32 = 0,
    taken: i32 = 0,

    fn stratified(self: *const Pass, pixel: usize) f64 {
        var rng = vm.PbrtRNG.init(pixel, vm.mixBits(@intCast(self.n)));
        const nx = self.factor;
        const ny = @divExact(self.n, nx);
        var total: Float = 0;
        var x: i32 = 0;
        while (x < nx) : (x += 1) {
            var y: i32 = 0;
            while (y < ny) : (y += 1) {
                const u = (@as(Float, @floatFromInt(x)) + rng.nextFloat()) / @as(Float, @floatFromInt(nx));
                const v = (@as(Float, @floatFromInt(y)) + rng.nextFloat()) / @as(Float, @floatFromInt(ny));
                total += self.function.eval(u, v);
            }
        }
        // Replace the previous grid and cancel the common MSE divisor.
        return total * @as(Float, @floatFromInt(self.taken)) / @as(Float, @floatFromInt(self.n));
    }

    fn evaluate(self: *const Pass, start: usize, end: usize) void {
        var sampler = self.scene.sampler.clone();
        const origin = self.scene.film.pixel_bounds.pmin;
        for (start..end) |i| {
            const u = switch (sampler.kind) {
                .stratified => {
                    self.sums[i] = self.stratified(i);
                    continue;
                },
                .halton, .padded_sobol => blk: {
                    const key = if (self.keys.len > 0) self.keys[i] else [2]u32{ 0, 0 };
                    break :blk vm.Vec2.init(qmc(sampler.kind, sampler.randomize, self.n - 1, 0, key[0]), qmc(sampler.kind, sampler.randomize, self.n - 1, 1, key[1]));
                },
                else => blk: {
                    const x = origin.x + @as(i32, @intCast(i % self.width));
                    const y = origin.y + @as(i32, @intCast(i / self.width));
                    sampler.startPixel(vm.Point2i.init(x, y), self.n - 1, 0);
                    break :blk sampler.getPixel2D();
                },
            };
            self.sums[i] += self.function.eval(u.x, u.y);
        }
    }
};

fn mse(sums: []const f64, taken: i32) Float {
    var err: f64 = 0;
    for (sums) |sum| {
        const diff = sum / @as(f64, @floatFromInt(taken)) - 1;
        err += diff * diff;
    }
    return @floatCast(err / @as(f64, @floatFromInt(sums.len)));
}

fn format(buf: []u8, value: Float) ![]const u8 {
    // v4's %f is a shortest round-trip decimal, scientific below 1e-6.
    return std.fmt.float.render(buf, value, .{
        .mode = if (value > 0 and value < 1e-6) .scientific else .decimal,
    });
}

fn writePreview(alloc: std.mem.Allocator, function: Function, path: []const u8, width: i32, height: i32) !void {
    const png = fs.endsWithIgnoreCase(path, ".png");
    var image = codec.Image{
        .width = width,
        .height = height,
        .n_channels = 1,
        .fmt = if (png) .u8 else .float,
        .u8_encoding = .srgb,
    };
    defer image.deinit(alloc);
    const count: usize = @intCast(width * height);
    if (png) image.pixels_u8 = try alloc.alloc(u8, count) else image.pixels_f32 = try alloc.alloc(f32, count);
    var rng = vm.PbrtRNG.default();
    var y: i32 = 0;
    while (y < height) : (y += 1) {
        var x: i32 = 0;
        while (x < width) : (x += 1) {
            var total: Float = 0;
            for (0..256) |_| {
                const u = (@as(Float, @floatFromInt(x)) + rng.nextFloat()) / @as(Float, @floatFromInt(width));
                const v = (@as(Float, @floatFromInt(y)) + rng.nextFloat()) / @as(Float, @floatFromInt(height));
                total += function.eval(u, v);
            }
            const i: usize = @intCast(y * width + x);
            const value: f32 = @floatCast(total / 256);
            if (png) {
                const dither = @as(f32, @floatCast(sampling.blueNoise(0, vm.Point2i.init(x, y)))) - 0.5;
                const q = 255 * spec.encodeSrgb(value) + dither;
                image.pixels_u8.?[i] = if (value <= 0) 0 else if (value >= 1) 255 else @intFromFloat(std.math.clamp(@round(q), 0, 255));
            } else image.pixels_f32.?[i] = value;
        }
    }
    try codec.writeImage(alloc, path, &image);
}

pub fn run(scene: *const sc.Scene) !void {
    var failed_image: ?[]const u8 = null;
    return runWithImageError(scene, &failed_image);
}

/// Preserve the original error and identify failures of the optional image
/// separately from generation of the MSE report.
pub fn runWithImageError(scene: *const sc.Scene, failed_image: *?[]const u8) !void {
    failed_image.* = null;
    const alloc = scene.allocator;
    const cfg = &scene.integrator;
    const sampler = &scene.sampler;
    const bounds = scene.film.pixel_bounds;
    const width = bounds.pmax.x - bounds.pmin.x;
    const height = bounds.pmax.y - bounds.pmin.y;
    if (width <= 0 or height <= 0 or @as(i64, width) * height > std.math.maxInt(i32) or sampler.spp <= 0)
        return error.InvalidFunctionDomain;
    const count: usize = @intCast(width * height);
    const function = Function.init(cfg.function_kind);
    if (cfg.function_image.len > 0) {
        writePreview(alloc, function, cfg.function_image, width, height) catch |err| {
            failed_image.* = cfg.function_image;
            return err;
        };
    }

    var pass = Pass{
        .scene = scene,
        .function = function,
        .width = @intCast(width),
        .sums = try alloc.alloc(f64, count),
    };
    defer alloc.free(pass.sums);
    @memset(pass.sums, 0);
    defer alloc.free(pass.keys);
    if ((sampler.kind == .halton or sampler.kind == .padded_sobol) and sampler.randomize != .none) {
        pass.keys = try alloc.alloc([2]u32, count);
        initializeKeys(pass.keys, sampler);
    }
    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(alloc);
    var index: i32 = 0;
    while (index < sampler.spp) : (index += 1) {
        pass.n = index + 1;
        const decision = action(sampler.kind, pass.n, cfg.function_skip_bad);
        if (decision == .skip) continue;
        pass.taken += 1;
        if (sampler.kind == .stratified) {
            pass.factor = @intFromFloat(@sqrt(@as(f64, @floatFromInt(pass.n))));
            while (@rem(pass.n, pass.factor) != 0) pass.factor -= 1;
        }
        thread.parallelFor(count, 256, @as(*const Pass, &pass), Pass.evaluate);
        if (decision == .report) {
            var buf: [64]u8 = undefined;
            const value = try format(&buf, mse(pass.sums, pass.taken));
            try report.print(alloc, "{d} {s}\n", .{ pass.n, value });
        }
    }
    var total: f64 = 0;
    for (pass.sums) |sum| total += sum;
    const average = total / (@as(f64, @floatFromInt(count)) * @as(f64, @floatFromInt(pass.taken)));
    if (average < 0.999 or average > 1.001) {
        var buf: [128]u8 = undefined;
        fs.writeStderr(try std.fmt.bufPrint(&buf, "pbrt: warning: Average estimate is {d}, which is suspiciously far from 1.\n", .{average}));
    }
    try fs.writeFile(cfg.function_output, report.items);
}

test "function diagnostic six unit-integral functions" {
    const t = std.testing;
    const step = Function.init(.step);
    try t.expect(step.eval(0, 1) == 2 and step.eval(0.5, 0) == 0);
    const diagonal = Function.init(.diagonal);
    try t.expect(diagonal.eval(0.25, 0.5) == 2 and diagonal.eval(0.25, 0.75) == 0);
    const disk = Function.init(.disk);
    try t.expect(disk.eval(0.5, 0.5) == @as(Float, @floatCast(4 / @as(f64, types.pi))));
    try t.expect(disk.eval(0.5, 0) == 0);
    const check = Function.init(.checkerboard);
    try t.expect(check.eval(0.125, 0.25) == 2 and check.eval(0.125, 0.125) == 0);
    const rotated = Function.init(.rotatedcheckerboard);
    try t.expect(rotated.eval(0.5, 0.5) == @as(Float, 2.0 / 1.00006866455078125));
    try t.expect(rotated.eval(0, 0) == 0);
    const gauss = Function.init(.gaussian);
    const peak = gauss.eval(0.5, 0.5);
    try t.expect(peak > 2.795 and peak < 2.796);
    try t.expect(gauss.eval(0.25, 0.375) == gauss.eval(0.625, 0.75));
}

test "function diagnostic sample schedule and randomization" {
    const t = std.testing;
    var i: i32 = 1;
    while (i <= 64) : (i += 1) {
        const square = std.mem.indexOfScalar(i32, &.{ 1, 4, 9, 16, 25, 36, 49, 64 }, i) != null;
        const halton = i == 1 or i == 6 or i == 36;
        const sobol = std.mem.indexOfScalar(i32, &.{ 1, 2, 4, 8, 16, 32, 64 }, i) != null;
        try t.expect(action(.stratified, i, true) == if (square) Action.report else Action.skip);
        try t.expect(action(.halton, i, true) == if (halton) Action.report else Action.accumulate);
        try t.expect(action(.padded_sobol, i, true) == if (sobol) Action.report else Action.accumulate);
        try t.expect(action(.stratified, i, false) == .report);
        try t.expect(action(.pmj02bn, i, true) == .report);
    }
    try t.expect(qmc(.halton, .none, 3, 0, 0) == 0.75);
    for (0..2) |d| {
        try t.expect(qmc(.halton, .owen, 17, d, 43) == sampling.owenScrambledRadicalInverse(d, 17, 43));
        for ([_]sampling.RandomizeStrategy{ .none, .permute_digits, .fast_owen, .owen }) |mode|
            try t.expect(qmc(.padded_sobol, mode, 17, d, 43) == sampling.sobolSample(17, d, mode, 43));
    }
    var keys: [3][2]u32 = undefined;
    initializeKeys(&keys, &.{ .kind = .halton, .randomize = .owen });
    var rng = vm.PbrtRNG.default();
    for (0..6) |_| _ = rng.nextU32();
    for (0..2) |d| {
        for (keys) |key| {
            _ = rng.nextU32();
            try t.expectEqual(rng.nextU32(), key[d]);
        }
    }
}

test "function diagnostic serial error reduction and shortest decimals" {
    const t = std.testing;
    try t.expect(mse(&.{ 3, 2, 1, 2 }, 2) == 0.125);
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("0", try format(&buf, 0));
    try t.expectEqualStrings("1", try format(&buf, 1));
    try t.expectEqualStrings("0.000001", try format(&buf, 1e-6));
    try t.expectEqualStrings("1e-7", try format(&buf, 1e-7));
    try t.expectEqualStrings(if (Float == f32) "0.33333334" else "0.3333333333333333", try format(&buf, 1.0 / 3.0));
    for ([_]Float{ std.math.floatTrueMin(Float), 0.039042962329742165, types.one_minus_eps, 0.125, 0.33333334, 3.456789123456789 }) |v| {
        try t.expectEqual(v, try std.fmt.parseFloat(Float, try format(&buf, v)));
    }
}

test "function output identifies image failures separately from the report before sampling" {
    const t = std.testing;
    var frame = @import("../core/film_camera.zig").Film{
        .pixel_bounds = vm.Bounds2i.init(.{ .x = 0, .y = 0 }, .{ .x = 1, .y = 1 }),
    };
    var scene = sc.Scene{
        .allocator = t.failing_allocator,
        .film = &frame,
        .sampler = .{ .spp = 1 },
        .integrator = .{ .kind = .function, .function_kind = .step, .function_output = "report.txt", .function_image = "preview.exr" },
    };
    var failed_image: ?[]const u8 = null;
    try t.expectError(error.OutOfMemory, runWithImageError(&scene, &failed_image));
    try t.expectEqualStrings("preview.exr", failed_image.?);
    scene.integrator.function_image = "";
    try t.expectError(error.OutOfMemory, runWithImageError(&scene, &failed_image));
    try t.expect(failed_image == null);
}

test "function step reports balanced samples and preserves the cropped preview" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(fs.defaultIo(), &buf)];
    const output = try std.fs.path.join(t.allocator, &.{ dir, "step.txt" });
    defer t.allocator.free(output);
    var frame = @import("../core/film_camera.zig").Film{
        .pixel_bounds = vm.Bounds2i.init(.{ .x = 3, .y = 7 }, .{ .x = 7, .y = 9 }),
    };
    var scene = sc.Scene{
        .allocator = t.allocator,
        .film = &frame,
        .integrator = .{ .kind = .function, .function_kind = .step, .function_output = output },
    };
    // The squared error of a single sample is always one. Balanced
    // base-two pairs and a complete 2x2 stratified grid integrate exactly.
    const cases = [_]struct {
        kind: sampling.SamplerKind,
        mode: sampling.RandomizeStrategy,
        spp: i32,
        rows: []const u8,
        preview: []const u8 = "",
    }{
        .{ .kind = .halton, .mode = .none, .spp = 6, .rows = "1 1\n6 0\n", .preview = "step.pfm" },
        .{ .kind = .halton, .mode = .permute_digits, .spp = 6, .rows = "1 1\n6 0\n", .preview = "step.png" },
        .{ .kind = .halton, .mode = .owen, .spp = 6, .rows = "1 1\n6 0\n" },
        .{ .kind = .padded_sobol, .mode = .fast_owen, .spp = 8, .rows = "1 1\n2 0\n4 0\n8 0\n" },
        .{ .kind = .stratified, .mode = .none, .spp = 4, .rows = "1 1\n4 0\n" },
    };
    for (cases) |case| {
        scene.sampler = .{ .kind = case.kind, .randomize = case.mode, .spp = case.spp };
        const preview = if (case.preview.len > 0) try std.fs.path.join(t.allocator, &.{ dir, case.preview }) else "";
        defer t.allocator.free(preview);
        scene.integrator.function_image = preview;
        try run(&scene);
        const report = try fs.readFileAlloc(t.allocator, output);
        defer t.allocator.free(report);
        try t.expectEqualStrings(case.rows, report);
        if (preview.len == 0) continue;
        var image = try codec.readImage(t.allocator, preview, .auto, 0);
        defer image.deinit(t.allocator);
        try t.expectEqual(4, image.width);
        try t.expectEqual(2, image.height);
        try t.expectEqual(1, image.n_channels);
        const bright: f32 = if (fs.endsWithIgnoreCase(preview, ".pfm")) 2 else 1;
        try t.expectEqualSlices(f32, &.{ bright, bright, 0, 0, bright, bright, 0, 0 }, image.pixels_f32.?);
    }
    scene.sampler.spp = 0;
    try t.expectError(error.InvalidFunctionDomain, run(&scene));
    scene.sampler.spp = 1;
    frame.pixel_bounds.pmax.x = frame.pixel_bounds.pmin.x;
    try t.expectError(error.InvalidFunctionDomain, run(&scene));
}

const film = "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4 \"string filename\" \"ignored.exr\"\n";

test "function diagnostic defaults, final directive and output precedence" {
    const t = std.testing;
    const src = film ++ "Integrator \"function\" \"string function\" \"bad\"\n" ++
        "Integrator \"function\" \"string function\" \"rotatedcheckerboard\"\nWorldBegin\n";
    var scene = try sc.loadSceneString(t.allocator, src, "function.pbrt", .{}, null);
    defer scene.deinit();
    try t.expect(scene.integrator.kind == .function);
    try t.expect(scene.integrator.function_kind == .rotatedcheckerboard and scene.integrator.function_skip_bad);
    try t.expectEqualStrings("rotatedcheckerboard-mse.txt", scene.integrator.function_output);
    try t.expect(scene.integrator.function_image.len == 0);

    const opts = sc.SceneOverrides{ .outfile_override = "cli.txt" };
    var cli = try sc.loadSceneString(t.allocator, film ++ "Integrator \"function\"\nWorldBegin\n", "function.pbrt", opts, null);
    defer cli.deinit();
    try t.expect(cli.integrator.function_kind == .step);
    try t.expectEqualStrings("cli.txt", cli.integrator.function_output);
    const override = film ++ "Integrator \"function\" \"string filename\" \"scene.txt\" " ++
        "\"string imagefilename\" \"preview.png\" \"bool skipbad\" false\nWorldBegin\n";
    var explicit = try sc.loadSceneString(t.allocator, override, "function.pbrt", opts, null);
    defer explicit.deinit();
    try t.expect(!explicit.integrator.function_skip_bad);
    try t.expectEqualStrings("scene.txt", explicit.integrator.function_output);
    try t.expectEqualStrings("preview.png", explicit.integrator.function_image);
}

test "function diagnostic input errors have source locations" {
    const t = std.testing;
    const cases = [_][2][]const u8{
        .{ film ++ "  Integrator \"function\" \"string function\" \"oops\"\nWorldBegin\n", "oops" },
        .{ film ++ "  Integrator \"function\"\nSampler \"sobol\"\nWorldBegin\n", "paddedsobol" },
    };
    for (cases) |case| {
        var perr: sc.ParseError = .{};
        try t.expectError(sc.LoadError.InvalidScene, sc.loadSceneString(t.allocator, case[0], "function.pbrt", .{}, &perr));
        try t.expect(perr.has_error);
        try t.expectEqualStrings("function.pbrt", perr.filename());
        try t.expect(perr.line == 2 and perr.column == 3);
        try t.expect(std.mem.indexOf(u8, perr.message(), case[1]) != null);
    }
}
