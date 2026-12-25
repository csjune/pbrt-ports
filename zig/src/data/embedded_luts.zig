// zig/src/data/embedded_luts.zig — Zero-CRT binary LUT embedding via @embedFile.
const std = @import("std");

pub const sobol_m32_bytes: []const u8 = @embedFile("sobol_m32");
pub const sobol_vdc_bytes: []const u8 = @embedFile("sobol_vdc");
pub const sobol_vdc_inv_bytes: []const u8 = @embedFile("sobol_vdc_inv");
pub const pmj02_bytes: []const u8 = @embedFile("pmj02");
pub const bluenoise_bytes: []const u8 = @embedFile("bluenoise");

comptime {
    std.debug.assert(sobol_m32_bytes.len == 1024 * 52 * 4);
    std.debug.assert(sobol_vdc_bytes.len == 25 * 52 * 8);
    std.debug.assert(sobol_vdc_inv_bytes.len == 26 * 52 * 8);
    std.debug.assert(pmj02_bytes.len == 5 * 65536 * 2 * 4);
    std.debug.assert(bluenoise_bytes.len == 48 * 128 * 128 * 2);
}

pub inline fn sobolMatrices32() []align(1) const u32 {
    return std.mem.bytesAsSlice(u32, sobol_m32_bytes);
}

pub inline fn vdcSobolMatrices() []align(1) const u64 {
    return std.mem.bytesAsSlice(u64, sobol_vdc_bytes);
}

pub inline fn vdcSobolMatricesInv() []align(1) const u64 {
    return std.mem.bytesAsSlice(u64, sobol_vdc_inv_bytes);
}

pub inline fn pmj02Samples() []align(1) const u32 {
    return std.mem.bytesAsSlice(u32, pmj02_bytes);
}

pub inline fn bluenoiseTextures() []align(1) const u16 {
    return std.mem.bytesAsSlice(u16, bluenoise_bytes);
}

// Shared 64^3 RGB-to-spectrum binary tables from repo-root data/rgbspectrum/*.bin
// Mounted in build.zig via Module.addAnonymousImport (zero duplication).
pub const rgb2spec_srgb: []const u8 = @embedFile("rgbspectrum_srgb");
pub const rgb2spec_dci_p3: []const u8 = @embedFile("rgbspectrum_dci_p3");
pub const rgb2spec_rec2020: []const u8 = @embedFile("rgbspectrum_rec2020");
pub const rgb2spec_aces2065_1: []const u8 = @embedFile("rgbspectrum_aces2065_1");
