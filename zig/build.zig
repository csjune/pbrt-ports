// zig/build.zig — Zero-CRT Zig 0.17.1 build graph for pbrt-zig (all 7 CLIs + unit tests, FP32 & FP64).
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .fast });
    const float_as_double = b.option(bool, "float_as_double", "Build with Float = f64 (PBRT_FLOAT_AS_DOUBLE)") orelse false;
    const strip = b.option(bool, "strip", "Strip debug symbols from release binaries") orelse (optimize != .debug);

    const unwind = b.option(bool, "unwind", "Linux x64 perf diagnostics in unwind/bin") orelse false;
    if (unwind and (target.result.os.tag != .linux or target.result.cpu.arch != .x86_64))
        @panic("-Dunwind requires Linux x64");

    const options = b.addOptions();
    options.addOption(bool, "float_as_double", float_as_double);

    // On macOS, Apple ABI requires linking /usr/lib/libSystem.B.dylib (which enables std.Thread pthreads).
    // On Linux & Windows, keep link_libc = false for strict Zero-CRT (NeededLibraries: [] / kernel32+ntdll only).
    const need_macos_system = (target.result.os.tag == .macos);

    const is_fast = (optimize == .fast);
    const is_windows = (target.result.os.tag == .windows);

    const pbrt_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = need_macos_system,
        .strip = if (unwind) false else strip,
        .unwind_tables = if (unwind) .async else if (is_fast) .none else null,
        .stack_protector = if (is_fast) false else null,
        .stack_check = if (is_fast and !is_windows) false else null,
        .omit_frame_pointer = if (is_fast) true else null,
        .error_tracing = if (is_fast) false else null,
    });
    pbrt_mod.addOptions("build_options", options);
    pbrt_mod.addAnonymousImport("sobol_m32", .{
        .root_source_file = b.path("data/sobol_m32.bin"),
    });
    pbrt_mod.addAnonymousImport("sobol_vdc", .{
        .root_source_file = b.path("data/sobol_vdc.bin"),
    });
    pbrt_mod.addAnonymousImport("sobol_vdc_inv", .{
        .root_source_file = b.path("data/sobol_vdc_inv.bin"),
    });
    pbrt_mod.addAnonymousImport("pmj02", .{
        .root_source_file = b.path("data/pmj02.bin"),
    });
    pbrt_mod.addAnonymousImport("bluenoise", .{
        .root_source_file = b.path("data/bluenoise.bin"),
    });
    pbrt_mod.addAnonymousImport("rgbspectrum_srgb", .{
        .root_source_file = b.path("../data/rgbspectrum/rgbspectrum_srgb.bin"),
    });
    pbrt_mod.addAnonymousImport("rgbspectrum_dci_p3", .{
        .root_source_file = b.path("../data/rgbspectrum/rgbspectrum_dci_p3.bin"),
    });
    pbrt_mod.addAnonymousImport("rgbspectrum_rec2020", .{
        .root_source_file = b.path("../data/rgbspectrum/rgbspectrum_rec2020.bin"),
    });
    pbrt_mod.addAnonymousImport("rgbspectrum_aces2065_1", .{
        .root_source_file = b.path("../data/rgbspectrum/rgbspectrum_aces2065_1.bin"),
    });

    const test_step = b.step("test", "Run all pbrt-zig unit tests");
    const apps = [_]struct { name: []const u8, root: []const u8 }{
        .{ .name = "pbrt", .root = "src/apps/pbrt_main.zig" },
        .{ .name = "imgtool", .root = "src/apps/imgtool_main.zig" },
        .{ .name = "plytool", .root = "src/apps/plytool_main.zig" },
        .{ .name = "pspec", .root = "src/apps/pspec_main.zig" },
        .{ .name = "nanovdb2pbrt", .root = "src/apps/nanovdb2pbrt_main.zig" },
        .{ .name = "rgb2spec_opt", .root = "src/apps/rgb2spec_opt_main.zig" },
        .{ .name = "cyhair2pbrt", .root = "src/apps/cyhair2pbrt_main.zig" },
    };
    for (apps) |app| {
        const exe_mod = b.createModule(.{
            .root_source_file = b.path(app.root),
            .target = target,
            .optimize = optimize,
            .link_libc = need_macos_system,
            .strip = if (unwind) false else strip,
            .unwind_tables = if (unwind) .async else if (is_fast) .none else null,
            .stack_protector = if (is_fast) false else null,
            .stack_check = if (is_fast and !is_windows) false else null,
            .omit_frame_pointer = if (is_fast) true else null,
            .error_tracing = if (is_fast) false else null,
            .imports = &.{
                .{ .name = "pbrt", .module = pbrt_mod },
            },
        });
        if (std.mem.eql(u8, app.name, "pbrt")) {
            const cli_tests = b.addTest(.{ .root_module = exe_mod });
            test_step.dependOn(&b.addRunArtifact(cli_tests).step);
        }
        const exe = b.addExecutable(.{
            .name = app.name,
            .root_module = exe_mod,
        });
        if (unwind) {
            exe.setLinkerScript(b.path("tools/unwind.ld"));
            const install = b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = .{ .custom = "unwind/bin" } } });
            b.getInstallStep().dependOn(&install.step);
        } else b.installArtifact(exe);
    }

    const unit_tests = b.addTest(.{
        .root_module = pbrt_mod,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    test_step.dependOn(&run_unit_tests.step);
}
