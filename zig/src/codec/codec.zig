// zig/src/codec/codec.zig — Unified Zero-CRT codec hub (deflate/gzip, PNG/EXR/PFM/QOI/TGA/HDR, Ptex, PLY, NanoVDB).
// Mirrors c/src/codec/codec.h and the auto-dispatch c_image_read / c_image_read_compact / c_image_write in c/src/codec/img_pfm.c.
const std = @import("std");
const Float = @import("../sys/types.zig").Float;
const fs = @import("../sys/fs.zig");

pub const types = @import("types.zig");
pub const deflate = @import("deflate.zig");
pub const img_png = @import("img_png.zig");
pub const img_pfm = @import("img_pfm.zig");
pub const img_exr = @import("img_exr.zig");
pub const img_ptex = @import("img_ptex.zig");
pub const ply = @import("ply.zig");
pub const nanovdb = @import("nanovdb.zig");

// Convenience type re-exports
pub const PixelFmt = types.PixelFmt;
pub const ImgEncoding = types.ImgEncoding;
pub const ImgColorSpace = types.ImgColorSpace;
pub const Image = types.Image;
pub const TriQuadMesh = types.TriQuadMesh;
pub const DisplaceDistFn = types.DisplaceDistFn;
pub const DisplaceEvalFn = types.DisplaceEvalFn;
pub const PtexTexture = img_ptex.PtexTexture;
pub const NanoVdbGrid = nanovdb.NanoVdbGrid;
pub const NanoVdbAccessor = nanovdb.NanoVdbAccessor;

pub const CodecError = error{
    EmptyImageFile,
    UnsupportedImageFormat,
};

inline fn isWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

fn readImageImpl(
    allocator: std.mem.Allocator,
    path: []const u8,
    enc: types.ImgEncoding,
    gamma: Float,
    comptime compact: bool,
) !types.Image {
    var mapped = try fs.MappedFile.open(allocator, path);
    defer mapped.close();

    const data = mapped.data;
    if (data.len == 0) return error.EmptyImageFile;

    // Dispatch by magic bytes first (exact match with c/src/codec/img_pfm.c image_read_impl)
    if (data.len >= 8 and data[0] == 0x89 and data[1] == 0x50 and data[2] == 0x4E and data[3] == 0x47 and
        data[4] == 0x0D and data[5] == 0x0A and data[6] == 0x1A and data[7] == 0x0A)
    {
        return if (compact)
            img_png.readMemU8(allocator, data, enc, gamma)
        else
            img_png.readMem(allocator, data, enc, @floatCast(gamma));
    } else if (data.len >= 4 and data[0] == 0x76 and data[1] == 0x2F and data[2] == 0x31 and data[3] == 0x01) {
        return img_exr.readMem(allocator, data);
    } else if (data.len >= 4 and std.mem.eql(u8, data[0..4], "qoif")) {
        return img_pfm.readQoiMemImpl(allocator, data, enc, @floatCast(gamma), compact);
    } else if (data.len >= 3 and data[0] == 'P' and (data[1] == 'F' or data[1] == 'f') and isWs(data[2])) {
        return img_pfm.readPfmMem(allocator, data);
    } else if ((data.len >= 10 and std.mem.eql(u8, data[0..10], "#?RADIANCE")) or
        (data.len >= 6 and std.mem.eql(u8, data[0..6], "#?RGBE")))
    {
        return img_pfm.readHdrMem(allocator, data);
    } else if (fs.endsWithIgnoreCase(path, ".tga")) {
        return img_pfm.readTgaMemImpl(allocator, data, enc, @floatCast(gamma), compact);
    } else if (fs.endsWithIgnoreCase(path, ".png")) {
        return if (compact)
            img_png.readMemU8(allocator, data, enc, gamma)
        else
            img_png.readMem(allocator, data, enc, @floatCast(gamma));
    } else if (fs.endsWithIgnoreCase(path, ".exr")) {
        return img_exr.readMem(allocator, data);
    } else if (fs.endsWithIgnoreCase(path, ".pfm")) {
        return img_pfm.readPfmMem(allocator, data);
    } else if (fs.endsWithIgnoreCase(path, ".qoi")) {
        return img_pfm.readQoiMemImpl(allocator, data, enc, @floatCast(gamma), compact);
    } else if (fs.endsWithIgnoreCase(path, ".hdr") or fs.endsWithIgnoreCase(path, ".pic")) {
        return img_pfm.readHdrMem(allocator, data);
    } else {
        // Last resort: try TGA
        return img_pfm.readTgaMemImpl(allocator, data, enc, @floatCast(gamma), compact);
    }
}

/// Auto-dispatch image reader by magic bytes / extension (PNG, EXR, PFM, QOI, TGA, HDR).
pub fn readImage(allocator: std.mem.Allocator, path: []const u8, enc: types.ImgEncoding, gamma: f32) !types.Image {
    return readImageImpl(allocator, path, enc, gamma, false);
}

/// Compact image reader for MIPMap loading: keeps 8-bit PNGs in pixels_u8 (zero f32 expansion).
pub fn readImageCompact(allocator: std.mem.Allocator, path: []const u8, enc: types.ImgEncoding, gamma: Float) !types.Image {
    return readImageImpl(allocator, path, enc, gamma, true);
}

/// Auto-dispatch image writer by extension (EXR, PNG, PFM, QOI).
pub fn writeImage(allocator: std.mem.Allocator, path: []const u8, img: *const types.Image) !void {
    if (fs.endsWithIgnoreCase(path, ".exr")) {
        return img_exr.writeFile(allocator, path, img, img.fmt == .half);
    }
    if (fs.endsWithIgnoreCase(path, ".png")) {
        return img_png.writeFile(allocator, path, img);
    }
    if (fs.endsWithIgnoreCase(path, ".pfm")) {
        return img_pfm.writePfm(allocator, path, img);
    }
    if (fs.endsWithIgnoreCase(path, ".qoi")) {
        return img_pfm.writeQoi(allocator, path, img);
    }
    return error.UnsupportedImageFormat;
}
