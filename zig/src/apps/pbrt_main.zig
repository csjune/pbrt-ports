// zig/src/apps/pbrt_main.zig — Zero-CRT Pure-Zig PBRT-v4 CLI Driver (`pbrt`)
//
// Full CLI parity with pbrt-v4 / pbrt-c / pbrt-cpp:
//   --spp, --outfile, --cropwindow, --pixelbounds, --pixel, --nthreads, --seed,
//   --quick, --quiet, --stats, --wavefront, --disable-pixel-jitter,
//   --disable-wavelength-jitter, --disable-texture-filtering, --disable-image-textures,
//   --force-diffuse, --displacement-edge-scale, --render-coord-sys, --display-server,
//   --pixelmaterial, --compact-meshes, --no-compact-meshes,
//   --format, --upgrade, --toply, --help
const std = @import("std");
const pbrt = @import("pbrt");

const types = pbrt.types;
const mem = pbrt.mem;
const thread = pbrt.thread;
const fs = pbrt.fs;
const display = pbrt.display;
const vm = pbrt.vecmath;
const fc = pbrt.film_camera;
const shapes = pbrt.shapes;
const lexer = pbrt.lexer;
const parser = pbrt.parser;
const sc = pbrt.scene;
const integ = pbrt.integrator;

const Float = types.Float;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Point2i = vm.Point2i;
const Bounds2 = vm.Bounds2;
const Bounds2i = vm.Bounds2i;

fn writeErrFmt(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    fs.writeStderr(msg);
}

fn reportImageError(path: []const u8, err: anyerror) void {
    fs.writeStderr("pbrt: failed to write image \"");
    fs.writeStderr(path);
    writeErrFmt("\": {s}\n", .{@errorName(err)});
}

fn writeOutFmt(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    fs.writeStdout(msg) catch {};
}

fn printUsage(msg: ?[]const u8) void {
    if (msg) |m| {
        if (m.len > 0) writeErrFmt("pbrt: {s}\n\n", .{m});
    }
    fs.writeStderr(
        \\usage: pbrt [<options>] <filename.pbrt...>
        \\
        \\Rendering options:
        \\  --cropwindow <x0,x1,y0,y1>    Specify an image crop window w.r.t. [0,1]^2.
        \\  --disable-image-textures      Always return the average color of image textures.
        \\  --disable-pixel-jitter        Always sample pixels at their centers.
        \\  --disable-texture-filtering   Point-sample all textures.
        \\  --disable-wavelength-jitter   Always sample the same 4 wavelengths of light.
        \\  --display-server <host:port>  Send final image to a tev display server.
        \\  --displacement-edge-scale <s> Scale target triangle edge length (Default: 1).
        \\  --force-diffuse               Convert all materials to be diffuse.
        \\  --help                        Print this help text.
        \\  --nthreads <num>              Use specified number of threads.
        \\  --outfile <filename>          Write the final image to the given filename.
        \\  --pixel <x,y>                 Render just the specified pixel.
        \\  --pixelbounds <x0,x1,y0,y1>   Specify an image crop window in pixels.
        \\  --quick                       Reduce quality settings for quick rendering.
        \\  --quiet                       Suppress non-error output.
        \\  --render-coord-sys <name>     Coordinate system for rendering (camera, cameraworld, world).
        \\  --seed <n>                    Set RNG seed (Default: 0).
        \\  --spp <n>                     Override pixel sample count.
        \\  --stats                       Print rendering statistics after completion.
        \\  --compact-meshes              Release redundant CPU mesh positions (default).
        \\  --no-compact-meshes           Keep original mesh positions.
        \\  --wavefront                   Use CPU Tiled Wavefront volumetric path integrator.
        \\
        \\Reformatting options:
        \\  --format                      Print reformatted scene to stdout.
        \\  --toply                       Print reformatted scene and export meshes to PLY.
        \\  --upgrade                     Upgrade a pbrt-v3 scene to pbrt-v4 format.
        \\
    );
}

fn parseCsvFloats(s: []const u8, out: []Float) bool {
    var it = std.mem.splitScalar(u8, s, ',');
    var idx: usize = 0;
    while (it.next()) |part| {
        if (idx >= out.len) return false;
        out[idx] = lexer.parseCliFloat(part) orelse return false;
        idx += 1;
    }
    return idx == out.len;
}

fn parseCsvInts(s: []const u8, out: []i32) bool {
    var it = std.mem.splitScalar(u8, s, ',');
    var idx: usize = 0;
    while (it.next()) |part| {
        if (idx >= out.len) return false;
        const v = lexer.parseI32(part) orelse return false;
        out[idx] = v;
        idx += 1;
    }
    return idx == out.len;
}

fn parsePixel(s: []const u8) ?Bounds2i {
    var px: [2]i32 = undefined;
    if (!parseCsvInts(s, &px) or px[0] == std.math.maxInt(i32) or px[1] == std.math.maxInt(i32)) return null;
    return Bounds2i.init(.{ .x = px[0], .y = px[1] }, .{ .x = px[0] + 1, .y = px[1] + 1 });
}

/// Match v4 normalizeArg. Only an option name may end at '='; a boolean
/// value must match in full, including any additional '=' characters.
fn matchNormalized(arg: []const u8, name: []const u8, out_eq: ?*?[]const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        while (i < arg.len and (arg[i] == '-' or arg[i] == '_')) i += 1;
        while (j < name.len and (name[j] == '-' or name[j] == '_')) j += 1;
        if (j == name.len) {
            const eq = out_eq orelse return i == arg.len;
            if (i < arg.len and arg[i] != '=') return false;
            eq.* = if (i < arg.len) arg[i + 1 ..] else null;
            return true;
        }
        if (i == arg.len or std.ascii.toLower(arg[i]) != name[j]) return false;
        i += 1;
        j += 1;
    }
}

fn matchFlag(arg: []const u8, name: []const u8, out_eq: *?[]const u8) bool {
    return arg.len >= 2 and arg[0] == '-' and matchNormalized(arg, name, out_eq);
}

fn consumeValue(
    args: []const []const u8,
    idx: *usize,
    eq_val: ?[]const u8,
    flag_name: []const u8,
) ?[]const u8 {
    if (eq_val) |v| return v;
    if (idx.* + 1 >= args.len) {
        writeErrFmt("pbrt: missing value after --{s}\n", .{flag_name});
        return null;
    }
    idx.* += 1;
    return args[idx.*];
}

pub fn main(init: std.process.Init) !u8 {
    const alloc = mem.gpa;
    const arena_alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena_alloc);

    var opts = sc.SceneOverrides.default();
    opts.compact_meshes = true; // Render CLI only; library callers may need indexed positions.
    var do_format = false;
    var do_upgrade = false;
    var do_toply = false;
    var print_stats = false;
    var has_pixel_material = false;
    var pixel_material = Point2i{ .x = 0, .y = 0 };
    var display_server: ?[]const u8 = null;

    // A bare boolean never consumes the next argument. Null targets are
    // recognized v4 options that this port currently warns about.
    const bool_options = [_]struct { name: []const u8, target: ?*bool }{
        .{ .name = "disable-image-textures", .target = &opts.disable_image_textures },
        .{ .name = "disable-pixel-jitter", .target = &opts.disable_pixel_jitter },
        .{ .name = "disable-texture-filtering", .target = &opts.disable_texture_filtering },
        .{ .name = "disable-wavelength-jitter", .target = &opts.disable_wavelength_jitter },
        .{ .name = "force-diffuse", .target = &opts.force_diffuse },
        .{ .name = "format", .target = &do_format },
        .{ .name = "quick", .target = &opts.quick },
        .{ .name = "quiet", .target = &opts.quiet },
        .{ .name = "stats", .target = &print_stats },
        .{ .name = "toply", .target = &do_toply },
        .{ .name = "upgrade", .target = &do_upgrade },
        .{ .name = "wavefront", .target = &opts.use_wavefront },
        .{ .name = "log-utilization", .target = null },
        .{ .name = "pixelstats", .target = null },
        .{ .name = "write-partial-images", .target = null },
    };

    var filenames: std.ArrayList([]const u8) = .empty;
    defer filenames.deinit(alloc);

    var arg_i: usize = 1;
    while (arg_i < args.len) : (arg_i += 1) {
        const arg = args[arg_i];
        if (arg.len == 0 or arg[0] != '-' or std.mem.eql(u8, arg, "-")) {
            try filenames.append(alloc, arg);
            continue;
        }

        var eq: ?[]const u8 = null;
        if (matchFlag(arg, "help", &eq) or matchFlag(arg, "h", &eq)) {
            printUsage(null);
            return 0;
        } else if (matchFlag(arg, "cropwindow", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "cropwindow") orelse return 1;
            var c: [4]Float = undefined;
            if (!parseCsvFloats(val, &c)) {
                printUsage("invalid --cropwindow (expected x0,x1,y0,y1)");
                return 1;
            }
            opts.crop_window = Bounds2.init(Vec2.init(c[0], c[2]), Vec2.init(c[1], c[3]));
        } else if (matchFlag(arg, "pixelbounds", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "pixelbounds") orelse return 1;
            var pb: [4]i32 = undefined;
            if (!parseCsvInts(val, &pb)) {
                printUsage("invalid --pixelbounds (expected x0,x1,y0,y1)");
                return 1;
            }
            opts.pixel_bounds = Bounds2i.init(.{ .x = pb[0], .y = pb[2] }, .{ .x = pb[1], .y = pb[3] });
        } else if (matchFlag(arg, "pixel", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "pixel") orelse return 1;
            opts.pixel_bounds = parsePixel(val) orelse {
                printUsage("invalid --pixel (expected x,y)");
                return 1;
            };
        } else if (matchFlag(arg, "spp", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "spp") orelse return 1;
            const spp = lexer.parseI32(val) orelse {
                printUsage("invalid --spp value");
                return 1;
            };
            if (spp <= 0) {
                printUsage("invalid --spp value");
                return 1;
            }
            opts.spp_override = spp;
        } else if (matchFlag(arg, "nthreads", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "nthreads") orelse return 1;
            const nt = lexer.parseI32(val) orelse {
                printUsage("invalid --nthreads value");
                return 1;
            };
            opts.n_threads = nt;
        } else if (matchFlag(arg, "seed", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "seed") orelse return 1;
            const sd = lexer.parseI32(val) orelse {
                printUsage("invalid --seed value");
                return 1;
            };
            opts.seed = sd;
        } else if (matchFlag(arg, "outfile", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "outfile") orelse return 1;
            opts.outfile_override = val;
        } else if (matchFlag(arg, "displacement-edge-scale", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "displacement-edge-scale") orelse return 1;
            const s = lexer.parseCliFloat(val) orelse {
                printUsage("invalid --displacement-edge-scale value");
                return 1;
            };
            if (!(s > 0.0)) {
                printUsage("invalid --displacement-edge-scale value");
                return 1;
            }
            opts.displacement_edge_scale = s;
        } else if (matchFlag(arg, "compact-meshes", &eq)) {
            opts.compact_meshes = true;
        } else if (matchFlag(arg, "no-compact-meshes", &eq)) {
            opts.compact_meshes = false;
        } else if (matchFlag(arg, "pixelmaterial", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "pixelmaterial") orelse return 1;
            var pm: [2]i32 = undefined;
            if (!parseCsvInts(val, &pm)) {
                printUsage("invalid --pixelmaterial (expected x,y)");
                return 1;
            }
            has_pixel_material = true;
            pixel_material = .{ .x = pm[0], .y = pm[1] };
        } else if (matchFlag(arg, "render-coord-sys", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "render-coord-sys") orelse return 1;
            if (std.mem.eql(u8, val, "camera")) {
                opts.render_coord_sys = .camera;
            } else if (std.mem.eql(u8, val, "cameraworld")) {
                opts.render_coord_sys = .camera_world;
            } else if (std.mem.eql(u8, val, "world")) {
                opts.render_coord_sys = .world;
            } else {
                printUsage("invalid --render-coord-sys (expected camera, cameraworld, or world)");
                return 1;
            }
        } else if (matchFlag(arg, "display-server", &eq)) {
            const val = consumeValue(args, &arg_i, eq, "display-server") orelse return 1;
            display_server = val;
        } else if (matchFlag(arg, "log-level", &eq) or
            matchFlag(arg, "log-file", &eq) or
            matchFlag(arg, "mse-reference-image", &eq) or
            matchFlag(arg, "mse-reference-out", &eq) or
            matchFlag(arg, "debugstart", &eq))
        {
            _ = consumeValue(args, &arg_i, eq, arg) orelse return 1;
            writeErrFmt("pbrt: warning: option {s} is not supported in pbrt-zig (ignored)\n", .{arg});
        } else {
            const option = for (bool_options) |opt| {
                if (matchFlag(arg, opt.name, &eq)) break opt;
            } else {
                writeErrFmt("pbrt: unknown argument \"{s}\"\n", .{arg});
                printUsage(null);
                return 1;
            };
            var enabled = true;
            if (eq) |value| {
                enabled = matchNormalized(value, "true", null);
                if (!enabled and !matchNormalized(value, "false", null)) {
                    // Inline values can exceed writeErrFmt's fixed buffer.
                    fs.writeStderr("pbrt: invalid value \"");
                    fs.writeStderr(value);
                    writeErrFmt("\" for --{s} argument\n", .{option.name});
                    return 1;
                }
            }
            if (option.target) |target| {
                target.* = enabled;
            } else {
                fs.writeStderr("pbrt: warning: option ");
                fs.writeStderr(arg);
                fs.writeStderr(" is not supported in pbrt-zig (ignored)\n");
            }
        }
    }

    if (filenames.items.len == 0) {
        try filenames.append(alloc, "-");
    }

    // Reformatting / Upgrade / ToPly mode (no rendering)
    if (do_format or do_upgrade or do_toply) {
        var fmt_state = try parser.FormatTarget.init(alloc, .{
            .upgrade = do_upgrade,
            .to_ply = do_toply,
            .ply_min_indices = 500,
            .ply_dir = ".",
            .ply_prefix = "mesh",
            .capture_to_buf = false,
            .out_file = null,
        });
        defer fmt_state.deinit();

        var target = parser.ParserTarget{};
        fmt_state.attach(&target);
        var perr = lexer.ParseError{};
        const ok = parser.parseFiles(alloc, filenames.items, &target, &perr);
        fmt_state.flush();
        if (!ok) {
            const fname = if (perr.filename().len > 0) perr.filename() else "<input>";
            const msg = if (perr.message().len > 0) perr.message() else "parse error";
            writeErrFmt("pbrt: {s}:{d}:{d}: {s}\n", .{ fname, perr.line, perr.column, msg });
            return 1;
        }
        return 0;
    }

    const t_total_start = thread.monotonicSeconds();
    if (opts.n_threads > 0) {
        thread.setNumThreads(@intCast(opts.n_threads));
    } else {
        thread.setNumThreads(0);
    }
    defer thread.deinitPool();

    if (!opts.quiet) {
        writeOutFmt("pbrt-zig (Zig Zero-CRT, {d} threads)\n", .{thread.getNumThreads()});
    }

    var perr = lexer.ParseError{};
    var scene = sc.loadScene(alloc, filenames.items, opts, &perr) catch {
        const fname = if (perr.filename().len > 0) perr.filename() else filenames.items[0];
        const msg = if (perr.message().len > 0) perr.message() else "failed to build scene";
        writeErrFmt("pbrt: {s}:{d}:{d}: {s}\n", .{ fname, perr.line, perr.column, msg });
        return 1;
    };
    defer scene.deinit();

    const use_wf = scene.use_wavefront or opts.use_wavefront;
    const eff_spp = if (!use_wf and scene.integrator.kind == .mlt) scene.integrator.mlt_mutations_per_pixel else scene.effectiveSpp();
    if (use_wf and scene.force_diffuse) {
        writeErrFmt("pbrt: The wavefront integrator does not support --force-diffuse.\n", .{});
        return 1;
    }

    if (!opts.quiet) {
        writeOutFmt(
            "Scene: {d}x{d}, {d} spp, integrator={s}, lights={d}, shapes={d}, inst={d} (parse {d:.3}s, build {d:.3}s, bvh {d:.3}s)\n",
            .{
                scene.film.full_resolution.x,
                scene.film.full_resolution.y,
                eff_spp,
                integ.kindName(scene.integrator.kind, use_wf),
                scene.lights.len,
                scene.n_shapes,
                scene.n_instances,
                scene.parse_time_sec,
                scene.build_time_sec,
                scene.bvh_time_sec,
            },
        );
    }

    if (has_pixel_material) {
        const cs = fc.CameraSample{
            .p_film = Vec2.init(@as(Float, @floatFromInt(pixel_material.x)) + 0.5, @as(Float, @floatFromInt(pixel_material.y)) + 0.5),
            .p_lens = Vec2.init(0.5, 0.5),
            .time = 0.5,
            .filter_weight = 1.0,
        };
        var swl = scene.film.sampleWavelengths(0.5);
        var ray: vm.Ray = undefined;
        const w = scene.camera.generateRay(cs, &swl, &ray);
        if (w <= 0.0) {
            writeErrFmt("pbrt: unable to generate camera ray for ({d},{d})\n", .{ pixel_material.x, pixel_material.y });
        } else {
            const cam_o = ray.o;
            var depth: i32 = 1;
            while (depth <= 6) : (depth += 1) {
                const hit = scene.intersectAlpha(ray, types.inf, shapes.alpha_u_hash) orelse {
                    if (depth == 1) writeOutFmt("No geometry visible at ({d},{d})\n", .{ pixel_material.x, pixel_material.y });
                    break;
                };
                const si = hit.si;
                const wp = scene.world_from_render.applyPoint(si.p);
                const wn = Vec3.norm(scene.world_from_render.applyNormal(si.n));
                const wns = Vec3.norm(scene.world_from_render.applyNormal(si.shading.n));
                const mat_kind: i32 = if (scene.materials.get(si.material_id)) |mat| @intFromEnum(mat.kind()) else -1;
                writeOutFmt("Intersection depth {d}\n", .{depth});
                writeOutFmt("World-space p: [ {d}, {d}, {d} ]\n", .{ @as(f64, @floatCast(wp.x)), @as(f64, @floatCast(wp.y)), @as(f64, @floatCast(wp.z)) });
                writeOutFmt("World-space n: [ {d}, {d}, {d} ]\n", .{ @as(f64, @floatCast(wn.x)), @as(f64, @floatCast(wn.y)), @as(f64, @floatCast(wn.z)) });
                writeOutFmt("World-space ns: [ {d}, {d}, {d} ]\n", .{ @as(f64, @floatCast(wns.x)), @as(f64, @floatCast(wns.y)), @as(f64, @floatCast(wns.z)) });
                writeOutFmt("Distance from camera: {d}\n", .{@as(f64, @floatCast(Vec3.dist(si.p, cam_o)))});
                writeOutFmt("mat_id={d} kind={d} area_light_id={d} uv=({d},{d}) med=({d},{d})\n\n", .{
                    si.material_id,
                    mat_kind,
                    si.area_light_id,
                    @as(f64, @floatCast(si.uv.x)),
                    @as(f64, @floatCast(si.uv.y)),
                    si.medium_inside,
                    si.medium_outside,
                });
                ray = vm.spawnRay(si.p, si.p_err, si.n, ray.time, ray.d, ray.medium_id);
            }
        }
        return 0;
    }

    if (scene.integrator.kind == .function and !use_wf) {
        var failed_image: ?[]const u8 = null;
        integ.function.runWithImageError(&scene, &failed_image) catch |err| {
            if (failed_image) |path| {
                reportImageError(path, err);
            } else {
                writeErrFmt("pbrt: failed to generate {s}: {s}\n", .{ scene.integrator.function_output, @errorName(err) });
            }
            return 1;
        };
        return 0;
    }

    const is_sppm = scene.integrator.kind == .sppm and !use_wf;
    if (is_sppm and scene.film.kind == .spectral) {
        fs.writeStderr("pbrt: SPPM does not support spectral film\n");
        return 1;
    }

    var stats = integ.RenderStats{};
    const t_render_start = thread.monotonicSeconds();
    integ.dispatch(&scene, &opts, &stats) catch |err| switch (err) {
        error.UnsupportedSpectralFilm, error.BdptImageFailed => return 1,
        error.UnsupportedSimpleVolPathLight => {
            fs.writeStderr("pbrt: SimpleVolPathIntegrator only supports area and infinite light sources\n");
            return 1;
        },
        error.UnsupportedSurfaceScattering => {
            fs.writeStderr("pbrt: SimpleVolPathIntegrator doesn't support surface scattering.\n");
            return 1;
        },
        else => {
            writeErrFmt("pbrt: rendering failed: {s}\n", .{@errorName(err)});
            return 1;
        },
    };
    const t_render_elapsed = thread.monotonicSeconds() - t_render_start;
    if (stats.render_time_sec <= 0.0) stats.render_time_sec = t_render_elapsed;

    const out_path = opts.outfile_override orelse scene.outputFilename();

    scene.film.render_time_sec = @floatCast(stats.render_time_sec);
    scene.film.spp = eff_spp;

    const t_write_start = thread.monotonicSeconds();
    const write_res = if (is_sppm)
        scene.film.writeFloatRgb(alloc, out_path, stats.splat_scale)
    else
        scene.film.writeImage(alloc, out_path, stats.splat_scale);
    const t_write_elapsed = thread.monotonicSeconds() - t_write_start;

    write_res catch |err| {
        reportImageError(out_path, err);
        return 1;
    };

    if (display_server) |srv| {
        const fw = scene.film.width;
        const fh = scene.film.height;
        var sent = false;
        if (fw > 0 and fh > 0) {
            const npix: usize = @intCast(@as(i64, fw) * @as(i64, fh));
            if (alloc.alloc(f32, npix * 3)) |disp_rgb| {
                defer alloc.free(disp_rgb);
                var y: i32 = 0;
                while (y < fh) : (y += 1) {
                    var x: i32 = 0;
                    while (x < fw) : (x += 1) {
                        const p = Point2i{
                            .x = scene.film.pixel_bounds.pmin.x + x,
                            .y = scene.film.pixel_bounds.pmin.y + y,
                        };
                        const rgb = scene.film.getPixelRgb(p, stats.splat_scale);
                        const off: usize = (@as(usize, @intCast(y)) * @as(usize, @intCast(fw)) + @as(usize, @intCast(x))) * 3;
                        disp_rgb[off + 0] = @floatCast(rgb.x);
                        disp_rgb[off + 1] = @floatCast(rgb.y);
                        disp_rgb[off + 2] = @floatCast(rgb.z);
                    }
                }
                if (display.DisplayClient.connect(srv)) |client_val| {
                    var client = client_val;
                    defer client.close();
                    if (client.sendRgbImage(alloc, out_path, fw, fh, disp_rgb)) |_| {
                        sent = true;
                    } else |_| {}
                } else |_| {}
            } else |_| {}
        }
        if (!sent) {
            writeErrFmt("pbrt: warning: failed to send image to display server \"{s}\"\n", .{srv});
        }
    }

    const t_total = thread.monotonicSeconds() - t_total_start;
    if (!opts.quiet or print_stats) {
        writeOutFmt(
            "Rendering finished in {d:.3}s (write {d:.3}s, total {d:.3}s, peak RSS {d:.1} MB) -> {s}\n",
            .{ stats.render_time_sec, t_write_elapsed, t_total, mem.peakRssMb(), out_path },
        );
        if (print_stats) {
            writeOutFmt("Mesh compaction option: {s}\n", .{if (opts.compact_meshes) "on" else "off"});
            writeOutFmt("  total_rays={d} samples={d}\n", .{ stats.total_rays, stats.samples_completed });
        }
    }

    return 0;
}

test "normalized inline flags keep the original case, separators and equals signs in values" {
    const t = std.testing;
    var eq: ?[]const u8 = null;
    try t.expect(!matchFlag("-N_Threads=4", "nthread", &eq));
    try t.expect(!matchFlag("N_Threads=4", "nthreads", &eq));
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "-N_Threads=4", "nthreads", "4" },
        .{ "--RenderCoordSys=Camera-World_A", "render-coord-sys", "Camera-World_A" },
        .{ "--out_file=Photo-A_B=2.exr", "outfile", "Photo-A_B=2.exr" },
        .{ "--out-file==raw.exr", "outfile", "=raw.exr" },
        .{ "--outfile=", "outfile", "" },
    };
    for (cases) |case| {
        eq = null;
        try t.expect(matchFlag(case[0], case[1], &eq));
        try t.expectEqualStrings(case[2], eq orelse return error.TestUnexpectedResult);
    }
    try t.expect(matchNormalized("Tr_U-e", "true", null));
    try t.expect(matchNormalized("fa_LSe", "false", null));
    try t.expect(!matchNormalized("true=0", "true", null));
    try t.expect(!matchNormalized("TRU", "true", null));
}

test "option value cursor advances once for separate values and stays put on missing values" {
    const t = std.testing;
    const args = [_][]const u8{ "pbrt", "--out_file", "A-b=2.exr", "--seed" };
    var idx: usize = 1;
    var eq: ?[]const u8 = "stale";
    try t.expect(matchFlag(args[idx], "outfile", &eq) and eq == null);
    try t.expectEqualStrings(args[2], consumeValue(&args, &idx, eq, "outfile") orelse return error.TestUnexpectedResult);
    try t.expectEqual(@as(usize, 2), idx);
    idx = 3;
    try t.expectEqualStrings("42", consumeValue(&args, &idx, "42", "seed") orelse return error.TestUnexpectedResult);
    try t.expectEqual(@as(usize, 3), idx);
    try t.expect(consumeValue(&args, &idx, null, "seed") == null);
    try t.expectEqual(@as(usize, 3), idx);
}

test "pixel and crop lists accept signed limits and hex floats and require exactly the requested count" {
    const t = std.testing;
    var pixels: [4]i32 = undefined;
    var window: [4]Float = undefined;
    try t.expect(parseCsvInts("-2147483648,2147483647,+7,0009", &pixels));
    try t.expectEqualSlices(i32, &.{ std.math.minInt(i32), std.math.maxInt(i32), 7, 9 }, &pixels);
    try t.expect(parseCsvFloats("0,0x1.8p-1,2.5e-1,1", &window));
    try t.expectEqualSlices(Float, &.{ 0, 0.75, 0.25, 1 }, &window);
    for ([_][]const u8{ "", "1", ",1", "1,", "1,,2", "1,2,", "1,2,3", "1,2x", "1,-" }) |s| {
        try t.expect(!parseCsvInts(s, pixels[0..2]));
        try t.expect(!parseCsvFloats(s, window[0..2]));
    }
    try t.expect(!parseCsvFloats("1,1e9999", window[0..2]));
    try t.expect(!parseCsvFloats("0x1p-9999,1", window[0..2]));
    try t.expect(!parseCsvInts("2147483648,0", pixels[0..2]));
    try t.expect(!parseCsvInts("0,-2147483649", pixels[0..2]));
    try t.expect(!parseCsvInts("4294967297,0", pixels[0..2]));
    try t.expect(!parseCsvInts("0,888888888888888888888888", pixels[0..2]));
    try t.expect(!parseCsvInts("0,1,-888888888888888888888888,2", &pixels));
}

test "single pixel exclusive bounds reject either maximum coordinate only for pixel" {
    const t = std.testing;
    const min = std.math.minInt(i32);
    const max = std.math.maxInt(i32);
    const corner = parsePixel("-2147483648,2147483646") orelse return error.TestUnexpectedResult;
    try t.expect(corner.pmin.x == min and corner.pmax.x == min + 1);
    try t.expect(corner.pmin.y == max - 1 and corner.pmax.y == max);
    const other = parsePixel("2147483646,-1") orelse return error.TestUnexpectedResult;
    try t.expect(other.pmin.x == max - 1 and other.pmax.x == max);
    try t.expect(other.pmin.y == -1 and other.pmax.y == 0);
    try t.expect(parsePixel("2147483647,0") == null);
    try t.expect(parsePixel("0,2147483647") == null);
    try t.expect(parsePixel("2147483647,2147483647") == null);
    try t.expect(parsePixel("2") == null);
    // --pixelmaterial and --pixelbounds have no implicit increment.
    var values: [4]i32 = undefined;
    try t.expect(parseCsvInts("2147483647,0", values[0..2]));
    try t.expect(parseCsvInts("0,2147483647,0,2147483647", &values));
}
