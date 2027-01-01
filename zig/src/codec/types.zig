// zig/src/codec/types.zig — Shared Zero-CRT codec container types (Image, TriQuadMesh).
const std = @import("std");
const types = @import("../sys/types.zig");
const Float = types.Float;

pub const PixelFmt = enum(u8) {
    u8 = 0, // 8-bit unsigned (sRGB for color, linear for alpha/encoding=linear)
    half = 1, // IEEE-754 binary16
    float = 2, // IEEE-754 binary32
};

pub const ImgEncoding = enum(u8) {
    auto = 0, // sRGB for U8 PNG/TGA/QOI, linear for EXR/PFM/HDR
    srgb = 1,
    linear = 2,
    gamma = 3,
};

pub const ImgColorSpace = enum(u8) {
    srgb = 0,
    dci_p3 = 1,
    rec2020 = 2,
    aces2065_1 = 3,
};

/// OpenEXR m44f attributes are row-major binary32 values in both builds.
pub const CameraMetadata = struct {
    world_to_camera: ?[16]f32 = null,
    world_to_ndc: ?[16]f32 = null,
};

pub const Image = struct {
    width: i32 = 0,
    height: i32 = 0,
    n_channels: i32 = 0, // 1 (Y/A), 3 (RGB), 4 (RGBA), or N for generic EXR
    fmt: PixelFmt = .float,
    colorspace: ImgColorSpace = .srgb,
    has_alpha: bool = false,
    source_nonopaque_alpha: bool = false, // retained before PNG16 half rounding
    alpha_linear: bool = false, // true: channel 3 is linear (e.g. PNG RGBA alpha, matches v4)
    texture_only_alpha: bool = false, // v4 ReadTexture keeps this channel, Image::Read drops it
    u8_encoding: ImgEncoding = .auto, // encoding of pixels_u8 color channels when pixels_f32 is null
    u8_gamma: f32 = 1.0,
    pixels_f32: ?[]f32 = null, // interleaved [y * width * n_channels + x * n_channels + c]
    pixels_u8: ?[]u8 = null, // optional compact u8 storage when loaded with keep_u8
    // Optional metadata (EXR dataWindow / displayWindow)
    data_x0: i32 = 0,
    data_y0: i32 = 0,
    data_x1: i32 = 0,
    data_y1: i32 = 0,
    full_w: i32 = 0,
    full_h: i32 = 0,
    render_time_sec: f32 = 0.0,
    spp: i32 = 0,
    camera_metadata: CameraMetadata = .{},

    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        if (self.pixels_f32) |p| allocator.free(p);
        if (self.pixels_u8) |p| allocator.free(p);
        self.* = .{};
    }
};

pub const TriQuadMesh = struct {
    p: []Float = &.{}, // 3 * n_verts (x, y, z)
    n: ?[]Float = null, // 3 * n_verts or null
    uv: ?[]Float = null, // 2 * n_verts or null
    n_verts: i32 = 0,
    tri_indices: []i32 = &.{}, // 3 * n_tris
    n_tris: i32 = 0,
    quad_indices: []i32 = &.{}, // 4 * n_quads (BLP order: 0,1,3,2 matching pbrt-v4)
    n_quads: i32 = 0,
    tri_face_indices: ?[]i32 = null, // n_tris or null (#556)
    quad_face_indices: ?[]i32 = null, // n_quads or null (#556)

    pub fn deinit(self: *TriQuadMesh, allocator: std.mem.Allocator) void {
        if (self.p.len > 0) allocator.free(self.p);
        if (self.n) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.uv) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.tri_indices.len > 0) allocator.free(self.tri_indices);
        if (self.quad_indices.len > 0) allocator.free(self.quad_indices);
        if (self.tri_face_indices) |arr| if (arr.len > 0) allocator.free(arr);
        if (self.quad_face_indices) |arr| if (arr.len > 0) allocator.free(arr);
        self.* = .{};
    }
};

pub const DisplaceDistFn = *const fn (p0: *const [3]Float, p1: *const [3]Float, ctx: ?*anyopaque) Float;
pub const DisplaceEvalFn = *const fn (p: []Float, n: ?[]const Float, uv: ?[]const Float, n_verts: i32, ctx: ?*anyopaque) void;
