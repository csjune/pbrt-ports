// zig/src/scene/parser.zig — Zero-CRT Zig 0.17.1 PBRT-v4 Scene Parser, Typed ParamList & Formatter.
// Ported faithfully from c/src/scene/parser.h and c/src/scene/parser.c.
// Implements complete PBRT-v4 directive dispatch, #556 fixes (exact INT_MIN, strict typed params,
// normalized Include cycle detection with dev/ino), Import hooks, and --format / --upgrade / --toply.
const std = @import("std");
const builtin = @import("builtin");
const types = @import("../sys/types.zig");
const math = @import("../sys/math.zig");
const fs = @import("../sys/fs.zig");
const vecmath = @import("../core/vecmath.zig");
const ply = @import("../codec/ply.zig");
const ctypes = @import("../codec/types.zig");
pub const lexer = @import("lexer.zig");

pub const Float = types.Float;
pub const Vec2 = vecmath.Vec2;
pub const Vec3 = vecmath.Vec3;
pub const FileLoc = lexer.FileLoc;
pub const ParseError = lexer.ParseError;
pub const TokenKind = lexer.TokenKind;
pub const Token = lexer.Token;
pub const Lexer = lexer.Lexer;

comptime {
    if (@sizeOf(Vec2) != 2 * @sizeOf(Float)) @compileError("Vec2 must be tightly packed Float[2]");
    if (@sizeOf(Vec3) != 3 * @sizeOf(Float)) @compileError("Vec3 must be tightly packed Float[3]");
}

// ============================================================================
// 1. Parameter Type Classification & Typed Parameter List
// ============================================================================

pub const ParamType = enum(u8) {
    unknown = 0,
    bool = 1,
    integer = 2,
    float = 3,
    point2 = 4,
    vector2 = 5,
    point3 = 6,
    vector3 = 7,
    normal3 = 8,
    spectrum = 9,
    rgb = 10,
    blackbody = 11,
    texture = 12,
    string = 13,

    /// Canonical PBRT-v4 type keyword.
    pub fn typeName(self: ParamType) []const u8 {
        return switch (self) {
            .bool => "bool",
            .integer => "integer",
            .float => "float",
            .point2 => "point2",
            .vector2 => "vector2",
            .point3 => "point3",
            .vector3 => "vector3",
            .normal3 => "normal",
            .spectrum => "spectrum",
            .rgb => "rgb",
            .blackbody => "blackbody",
            .texture => "texture",
            .string => "string",
            .unknown => "unknown",
        };
    }

    pub fn fromStr(s: []const u8) ParamType {
        if (s.len == 0) return .unknown;
        return switch (s[0]) {
            'b' => if (std.mem.eql(u8, s, "bool"))
                .bool
            else if (std.mem.eql(u8, s, "blackbody"))
                .blackbody
            else
                .unknown,
            'c' => if (std.mem.eql(u8, s, "color")) .rgb else .unknown,
            'f' => if (std.mem.eql(u8, s, "float")) .float else .unknown,
            'i' => if (std.mem.eql(u8, s, "integer")) .integer else .unknown,
            'n' => if (std.mem.eql(u8, s, "normal") or std.mem.eql(u8, s, "normal3")) .normal3 else .unknown,
            'p' => if (std.mem.eql(u8, s, "point3") or std.mem.eql(u8, s, "point"))
                .point3
            else if (std.mem.eql(u8, s, "point2"))
                .point2
            else
                .unknown,
            'r' => if (std.mem.eql(u8, s, "rgb")) .rgb else .unknown,
            's' => if (std.mem.eql(u8, s, "string"))
                .string
            else if (std.mem.eql(u8, s, "spectrum"))
                .spectrum
            else
                .unknown,
            't' => if (std.mem.eql(u8, s, "texture")) .texture else .unknown,
            'v' => if (std.mem.eql(u8, s, "vector3") or std.mem.eql(u8, s, "vector"))
                .vector3
            else if (std.mem.eql(u8, s, "vector2"))
                .vector2
            else
                .unknown,
            else => .unknown,
        };
    }

    pub inline fn isFloatOnly(self: ParamType) bool {
        return switch (self) {
            .float, .point2, .vector2, .point3, .vector3, .normal3, .rgb, .blackbody => true,
            else => false,
        };
    }
};

pub const ValKind = enum(u8) {
    none = 0,
    float = 1,
    int = 2,
    bool = 3,
    string = 4,
};

pub const SpectrumKind = enum(u8) {
    none = 0,
    rgb = 1, // "rgb" / "color" (3 floats)
    blackbody = 2, // "blackbody" (1 float temp, or legacy 2 floats temp + scale)
    inline_pairs = 3, // "spectrum" [ lambda0 val0 lambda1 val1 ... ]
    named = 4, // "spectrum" "metal-Cu-eta" (no '/', '\\', '.')
    filename = 5, // "spectrum" "spds/foo.spd" (contains '/', '\\', or '.')
    texture = 6, // "texture" "texname"
};

pub const ParamValues = union(ValKind) {
    none: void,
    float: []const Float,
    int: []const i32,
    bool: []const u8,
    string: []const []const u8,
};

pub const ParsedParam = struct {
    param_type: ParamType = .unknown,
    values: ParamValues = .none,
    used: bool = false,
    may_be_unused: bool = false,
    name: []const u8 = "",
    raw_type: []const u8 = "",
    loc: FileLoc = .{},

    pub inline fn valKind(self: *const ParsedParam) ValKind {
        return std.meta.activeTag(self.values);
    }

    pub inline fn elemCount(self: *const ParsedParam) usize {
        return switch (self.values) {
            .none => 0,
            .float => |s| s.len,
            .int => |s| s.len,
            .bool => |s| s.len,
            .string => |s| s.len,
        };
    }

    pub inline fn floats(self: *const ParsedParam) []const Float {
        return switch (self.values) {
            .float => |s| s,
            else => &.{},
        };
    }

    pub inline fn ints(self: *const ParsedParam) []const i32 {
        return switch (self.values) {
            .int => |s| s,
            else => &.{},
        };
    }

    pub inline fn bools(self: *const ParsedParam) []const u8 {
        return switch (self.values) {
            .bool => |s| s,
            else => &.{},
        };
    }

    pub inline fn strings(self: *const ParsedParam) []const []const u8 {
        return switch (self.values) {
            .string => |s| s,
            else => &.{},
        };
    }
};

pub const SpectrumLookup = struct {
    param: *ParsedParam,
    kind: SpectrumKind,
};

pub const RgbLookup = struct {
    value: Vec3,
    found: bool,
};

fn stringLooksLikePath(s: []const u8) bool {
    for (s) |c| {
        if (c == '/' or c == '\\' or c == '.') return true;
    }
    return false;
}

pub const ParamList = struct {
    params: []ParsedParam = &.{},
    cap: usize = 0,

    /// Reverse-scan lookup by name (later declaration shadows earlier, matching pbrt-v4).
    pub fn find(self: *const ParamList, name: []const u8) ?*ParsedParam {
        var idx = self.params.len;
        while (idx > 0) {
            idx -= 1;
            const p = &self.params[idx];
            if (std.mem.eql(u8, p.name, name)) return p;
        }
        return null;
    }

    /// Reverse-scan lookup by name and exact ParamType.
    pub fn findTyped(self: *const ParamList, name: []const u8, param_type: ParamType) ?*ParsedParam {
        var idx = self.params.len;
        while (idx > 0) {
            idx -= 1;
            const p = &self.params[idx];
            if (p.param_type == param_type and std.mem.eql(u8, p.name, name)) return p;
        }
        return null;
    }

    /// Reverse-scan spectrum parameter lookup (marks matched param.used = true).
    pub fn findSpectrum(self: *const ParamList, name: []const u8) ?SpectrumLookup {
        var idx = self.params.len;
        while (idx > 0) {
            idx -= 1;
            const p = &self.params[idx];
            if (!std.mem.eql(u8, p.name, name)) continue;
            switch (p.param_type) {
                .rgb => {
                    if (p.values == .float and p.values.float.len >= 3) {
                        p.used = true;
                        return .{ .param = p, .kind = .rgb };
                    }
                },
                .blackbody => {
                    if (p.values == .float and p.values.float.len >= 1) {
                        p.used = true;
                        return .{ .param = p, .kind = .blackbody };
                    }
                },
                .spectrum => {
                    if (p.values == .float and p.values.float.len >= 2) {
                        p.used = true;
                        return .{ .param = p, .kind = .inline_pairs };
                    }
                    if (p.values == .string and p.values.string.len >= 1) {
                        p.used = true;
                        const kind: SpectrumKind = if (stringLooksLikePath(p.values.string[0])) .filename else .named;
                        return .{ .param = p, .kind = kind };
                    }
                },
                .texture => {
                    if (p.values == .string and p.values.string.len >= 1) {
                        p.used = true;
                        return .{ .param = p, .kind = .texture };
                    }
                },
                else => {},
            }
        }
        return null;
    }

    // --- Scalar getters (mark matched param.used = true) ---

    pub fn getOneFloat(self: *const ParamList, name: []const u8, def: Float) Float {
        const p = self.findTyped(name, .float) orelse return def;
        if (p.values != .float or p.values.float.len < 1) return def;
        p.used = true;
        return p.values.float[0];
    }

    pub fn getOneInt(self: *const ParamList, name: []const u8, def: i32) i32 {
        const p = self.findTyped(name, .integer) orelse return def;
        if (p.values != .int or p.values.int.len < 1) return def;
        p.used = true;
        return p.values.int[0];
    }

    pub fn getOneBool(self: *const ParamList, name: []const u8, def: bool) bool {
        const p = self.findTyped(name, .bool) orelse return def;
        if (p.values != .bool or p.values.bool.len < 1) return def;
        p.used = true;
        return p.values.bool[0] != 0;
    }

    pub fn getOneString(self: *const ParamList, name: []const u8, def: []const u8) []const u8 {
        const p = self.findTyped(name, .string) orelse return def;
        if (p.values != .string or p.values.string.len < 1) return def;
        p.used = true;
        return p.values.string[0];
    }

    pub fn getOnePoint2(self: *const ParamList, name: []const u8, def: Vec2) Vec2 {
        const p = self.findTyped(name, .point2) orelse return def;
        if (p.values != .float or p.values.float.len < 2) return def;
        p.used = true;
        return Vec2.init(p.values.float[0], p.values.float[1]);
    }

    pub fn getOneVector2(self: *const ParamList, name: []const u8, def: Vec2) Vec2 {
        const p = self.findTyped(name, .vector2) orelse return def;
        if (p.values != .float or p.values.float.len < 2) return def;
        p.used = true;
        return Vec2.init(p.values.float[0], p.values.float[1]);
    }

    pub fn getOnePoint3(self: *const ParamList, name: []const u8, def: Vec3) Vec3 {
        const p = self.findTyped(name, .point3) orelse return def;
        if (p.values != .float or p.values.float.len < 3) return def;
        p.used = true;
        return Vec3.init(p.values.float[0], p.values.float[1], p.values.float[2]);
    }

    pub fn getOneVector3(self: *const ParamList, name: []const u8, def: Vec3) Vec3 {
        const p = self.findTyped(name, .vector3) orelse return def;
        if (p.values != .float or p.values.float.len < 3) return def;
        p.used = true;
        return Vec3.init(p.values.float[0], p.values.float[1], p.values.float[2]);
    }

    pub fn getOneNormal3(self: *const ParamList, name: []const u8, def: Vec3) Vec3 {
        const p = self.findTyped(name, .normal3) orelse return def;
        if (p.values != .float or p.values.float.len < 3) return def;
        p.used = true;
        return Vec3.init(p.values.float[0], p.values.float[1], p.values.float[2]);
    }

    pub fn getOneRgb(self: *const ParamList, name: []const u8, def: Vec3) RgbLookup {
        const p = self.findTyped(name, .rgb) orelse return .{ .value = def, .found = false };
        if (p.values != .float or p.values.float.len < 3) return .{ .value = def, .found = false };
        p.used = true;
        return .{
            .value = Vec3.init(p.values.float[0], p.values.float[1], p.values.float[2]),
            .found = true,
        };
    }

    pub fn getTexture(self: *const ParamList, name: []const u8) ?[]const u8 {
        const p = self.findTyped(name, .texture) orelse return null;
        if (p.values != .string or p.values.string.len < 1) return null;
        p.used = true;
        return p.values.string[0];
    }

    // --- Array getters (mark matched param.used = true; slice length = item count) ---

    pub fn getFloats(self: *const ParamList, name: []const u8) ?[]const Float {
        const p = self.findTyped(name, .float) orelse return null;
        if (p.values != .float or p.values.float.len == 0) return null;
        p.used = true;
        return p.values.float;
    }

    pub fn getInts(self: *const ParamList, name: []const u8) ?[]const i32 {
        const p = self.findTyped(name, .integer) orelse return null;
        if (p.values != .int or p.values.int.len == 0) return null;
        p.used = true;
        return p.values.int;
    }

    pub fn getBools(self: *const ParamList, name: []const u8) ?[]const u8 {
        const p = self.findTyped(name, .bool) orelse return null;
        if (p.values != .bool or p.values.bool.len == 0) return null;
        p.used = true;
        return p.values.bool;
    }

    pub fn getStrings(self: *const ParamList, name: []const u8) ?[]const []const u8 {
        const p = self.findTyped(name, .string) orelse return null;
        if (p.values != .string or p.values.string.len == 0) return null;
        p.used = true;
        return p.values.string;
    }

    pub fn getPoint2s(self: *const ParamList, name: []const u8) ?[]const Vec2 {
        const p = self.findTyped(name, .point2) orelse return null;
        if (p.values != .float or p.values.float.len < 2 or (p.values.float.len % 2) != 0) return null;
        p.used = true;
        const ptr: [*]const Vec2 = @ptrCast(p.values.float.ptr);
        return ptr[0 .. p.values.float.len / 2];
    }

    pub fn getVector2s(self: *const ParamList, name: []const u8) ?[]const Vec2 {
        const p = self.findTyped(name, .vector2) orelse return null;
        if (p.values != .float or p.values.float.len < 2 or (p.values.float.len % 2) != 0) return null;
        p.used = true;
        const ptr: [*]const Vec2 = @ptrCast(p.values.float.ptr);
        return ptr[0 .. p.values.float.len / 2];
    }

    pub fn getPoint3s(self: *const ParamList, name: []const u8) ?[]const Vec3 {
        const p = self.findTyped(name, .point3) orelse return null;
        if (p.values != .float or p.values.float.len < 3 or (p.values.float.len % 3) != 0) return null;
        p.used = true;
        const ptr: [*]const Vec3 = @ptrCast(p.values.float.ptr);
        return ptr[0 .. p.values.float.len / 3];
    }

    pub fn getVector3s(self: *const ParamList, name: []const u8) ?[]const Vec3 {
        const p = self.findTyped(name, .vector3) orelse return null;
        if (p.values != .float or p.values.float.len < 3 or (p.values.float.len % 3) != 0) return null;
        p.used = true;
        const ptr: [*]const Vec3 = @ptrCast(p.values.float.ptr);
        return ptr[0 .. p.values.float.len / 3];
    }

    pub fn getNormal3s(self: *const ParamList, name: []const u8) ?[]const Vec3 {
        const p = self.findTyped(name, .normal3) orelse return null;
        if (p.values != .float or p.values.float.len < 3 or (p.values.float.len % 3) != 0) return null;
        p.used = true;
        const ptr: [*]const Vec3 = @ptrCast(p.values.float.ptr);
        return ptr[0 .. p.values.float.len / 3];
    }

    /// Report in lookup order. A later used declaration shadows only the same type and name.
    pub fn firstUnused(self: *const ParamList) ?*const ParsedParam {
        var idx = self.params.len;
        while (idx > 0) {
            idx -= 1;
            const p = &self.params[idx];
            if (p.used or p.may_be_unused) continue;
            var shadowed = false;
            for (self.params[idx + 1 ..]) |*q| {
                if (q.used and !q.may_be_unused and q.param_type == p.param_type and std.mem.eql(u8, q.name, p.name)) {
                    shadowed = true;
                    break;
                }
            }
            if (!shadowed) return p;
        }
        return null;
    }

    pub fn hasUnused(self: *const ParamList) bool {
        return self.firstUnused() != null;
    }

    /// Deep-copy this ParamList (and all parameter names/values) into an arena allocator.
    pub fn cloneToArena(self: *const ParamList, arena_alloc: std.mem.Allocator) std.mem.Allocator.Error!ParamList {
        if (self.params.len == 0) return .{};
        const out_params = try arena_alloc.alloc(ParsedParam, self.params.len);
        for (self.params, 0..) |src, idx| {
            var dst = src;
            dst.name = try arena_alloc.dupe(u8, src.name);
            dst.raw_type = try arena_alloc.dupe(u8, src.raw_type);
            if (src.loc.filename.len > 0) {
                dst.loc.filename = try arena_alloc.dupe(u8, src.loc.filename);
            }
            dst.values = switch (src.values) {
                .none => .none,
                .float => |fs_arr| .{ .float = try arena_alloc.dupe(Float, fs_arr) },
                .int => |is_arr| .{ .int = try arena_alloc.dupe(i32, is_arr) },
                .bool => |bs_arr| .{ .bool = try arena_alloc.dupe(u8, bs_arr) },
                .string => |ss_arr| blk: {
                    const sc = try arena_alloc.alloc([]const u8, ss_arr.len);
                    for (ss_arr, 0..) |s, sidx| {
                        sc[sidx] = try arena_alloc.dupe(u8, s);
                    }
                    break :blk .{ .string = sc };
                },
            };
            out_params[idx] = dst;
        }
        return .{ .params = out_params, .cap = out_params.len };
    }
};

// ============================================================================
// 2. Complete PBRT-v4 Directive Callback Interface (ParserTarget)
// ============================================================================

pub const ActiveTransform = enum(u8) {
    all = 0,
    start_time = 1,
    end_time = 2,
};

pub const ParserTarget = struct {
    user: ?*anyopaque = null,

    // Mode flags
    upgrade_mode: bool = false, // allow legacy v3 bool strings, WorldEnd, TransformBegin/End
    abort_parse: bool = false, // callback may set true to halt parsing immediately
    abort_msg_buf: [256]u8 = @splat(0),
    abort_msg_len: usize = 0,

    // Options & Globals
    on_option: ?*const fn (user: ?*anyopaque, name: []const u8, value: []const u8, loc: FileLoc) void = null,
    on_color_space: ?*const fn (user: ?*anyopaque, name: []const u8, loc: FileLoc) void = null,
    on_film: ?*const fn (user: ?*anyopaque, film_type: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_camera: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_sampler: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_integrator: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_pixel_filter: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_accelerator: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_world_begin: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null,
    on_world_end: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null, // legacy v3

    // Transforms
    on_identity: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null,
    on_translate: ?*const fn (user: ?*anyopaque, dx: Float, dy: Float, dz: Float, loc: FileLoc) void = null,
    on_scale: ?*const fn (user: ?*anyopaque, sx: Float, sy: Float, sz: Float, loc: FileLoc) void = null,
    on_rotate: ?*const fn (user: ?*anyopaque, angle: Float, ax: Float, ay: Float, az: Float, loc: FileLoc) void = null,
    on_look_at: ?*const fn (user: ?*anyopaque, ex: Float, ey: Float, ez: Float, lx: Float, ly: Float, lz: Float, ux: Float, uy: Float, uz: Float, loc: FileLoc) void = null,
    on_coordinate_system: ?*const fn (user: ?*anyopaque, name: []const u8, loc: FileLoc) void = null,
    on_coord_sys_transform: ?*const fn (user: ?*anyopaque, name: []const u8, loc: FileLoc) void = null,
    on_transform: ?*const fn (user: ?*anyopaque, m: *const [16]Float, loc: FileLoc) void = null,
    on_concat_transform: ?*const fn (user: ?*anyopaque, m: *const [16]Float, loc: FileLoc) void = null,
    on_transform_times: ?*const fn (user: ?*anyopaque, start: Float, end: Float, loc: FileLoc) void = null,
    on_active_transform: ?*const fn (user: ?*anyopaque, mode: ActiveTransform, loc: FileLoc) void = null,

    // State & Scopes
    on_attribute_begin: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null,
    on_attribute_end: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null,
    on_transform_begin: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null, // fallback -> on_attribute_begin
    on_transform_end: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null, // fallback -> on_attribute_end
    on_attribute: ?*const fn (user: ?*anyopaque, target_name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_reverse_orientation: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null,

    // Materials & Textures
    on_texture: ?*const fn (user: ?*anyopaque, name: []const u8, tex_type: []const u8, texname: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_material: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_make_named_material: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_named_material: ?*const fn (user: ?*anyopaque, name: []const u8, loc: FileLoc) void = null,

    // Media
    on_make_named_medium: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_medium_interface: ?*const fn (user: ?*anyopaque, inside: []const u8, outside: []const u8, loc: FileLoc) void = null,

    // Lights & Shapes
    on_light_source: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_area_light_source: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_shape: ?*const fn (user: ?*anyopaque, name: []const u8, params: *const ParamList, loc: FileLoc) void = null,
    on_object_begin: ?*const fn (user: ?*anyopaque, name: []const u8, loc: FileLoc) void = null,
    on_object_end: ?*const fn (user: ?*anyopaque, loc: FileLoc) void = null,
    on_object_instance: ?*const fn (user: ?*anyopaque, name: []const u8, loc: FileLoc) void = null,

    // Optional File / Comment / Completion Hooks
    // A custom include/import callback takes over expansion (e.g. formatting).
    // For inline expansion, the scope callback isolates graphics state while
    // keeping the same scene root and file stack for cycle detection.
    on_include: ?*const fn (user: ?*anyopaque, raw_filename: []const u8, resolved_path: []const u8, loc: FileLoc) void = null,
    on_import: ?*const fn (user: ?*anyopaque, raw_filename: []const u8, resolved_path: []const u8, loc: FileLoc) void = null,
    on_import_scope: ?*const fn (user: ?*anyopaque, enter: bool, loc: FileLoc) void = null,
    on_comment: ?*const fn (user: ?*anyopaque, text: []const u8, loc: FileLoc) void = null,
    on_end_of_files: ?*const fn (user: ?*anyopaque) void = null,

    pub fn setAbort(self: *ParserTarget, comptime fmt: []const u8, args: anytype) void {
        self.abort_parse = true;
        var w = std.Io.Writer.fixed(self.abort_msg_buf[0 .. self.abort_msg_buf.len - 1]);
        w.print(fmt, args) catch {};
        self.abort_msg_len = w.end;
        self.abort_msg_buf[w.end] = 0;
    }

    pub fn abortMsg(self: *const ParserTarget) []const u8 {
        return self.abort_msg_buf[0..self.abort_msg_len];
    }
};

// ============================================================================
// 3. Parser Context, Include Stack & Normalized Cycle Detection
// ============================================================================

pub const MAX_INCLUDE_DEPTH: usize = 64;

const FileId = struct {
    dev: u64 = 0,
    ino: u64 = 0,
};

fn statFileId(allocator: std.mem.Allocator, path: []const u8) FileId {
    if (path.len == 0 or std.mem.eql(u8, path, "-")) return .{};
    if (comptime builtin.os.tag == .linux) {
        var stack_z: [4096]u8 = undefined;
        var heap_z: ?[:0]u8 = null;
        defer if (heap_z) |hz| allocator.free(hz);

        const path_z: [*:0]const u8 = if (path.len < stack_z.len) blk: {
            @memcpy(stack_z[0..path.len], path);
            stack_z[path.len] = 0;
            break :blk @ptrCast(&stack_z);
        } else blk: {
            heap_z = allocator.dupeSentinel(u8, path, 0) catch return .{};
            break :blk heap_z.?.ptr;
        };

        var stx: std.os.linux.Statx = undefined;
        const rc = std.os.linux.statx(std.os.linux.AT.FDCWD, path_z, 0, .{ .INO = true }, &stx);
        if (std.os.linux.errno(rc) == .SUCCESS) {
            return .{
                .dev = (@as(u64, stx.dev_major) << 32) | @as(u64, stx.dev_minor),
                .ino = stx.ino,
            };
        }
        return .{};
    } else {
        const io = fs.defaultIo();
        const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return .{};
        return .{ .dev = 0, .ino = @intCast(st.inode) };
    }
}

fn makeCanonicalPath(allocator: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    if (path.len == 0) return allocator.dupe(u8, ".");
    if (std.fs.path.isAbsolute(path)) {
        return fs.normalizePath(allocator, path);
    }
    // On POSIX the current-path implementation searches the full buffer
    // for a terminator. Keep its final vector load defined after getcwd.
    var cwd_buf: [4096]u8 = @splat(0);
    const io = fs.defaultIo();
    if (std.Io.Dir.cwd().realPath(io, &cwd_buf)) |cwd_len| {
        return std.fs.path.resolve(allocator, &.{ cwd_buf[0..cwd_len], path });
    } else |_| {
        return fs.normalizePath(allocator, path);
    }
}

fn pathDirnameAlloc(allocator: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    if (path.len == 0 or std.mem.eql(u8, path, "-")) return allocator.dupe(u8, ".");
    const dir = std.fs.path.dirname(path) orelse return allocator.dupe(u8, ".");
    if (dir.len == 0) return allocator.dupe(u8, ".");
    return allocator.dupe(u8, dir);
}

const IncludeFrame = struct {
    lex: Lexer,
    dir: []u8,
    canon_path: ?[]u8,
    import_scope: bool = false,
    dev: u64 = 0,
    ino: u64 = 0,
};

const ParseCtx = struct {
    allocator: std.mem.Allocator,
    stack: [MAX_INCLUDE_DEPTH]IncludeFrame = undefined,
    depth: usize = 0,
    root_dir: []u8 = &.{},
    target: *ParserTarget,
    pl_arena: std.heap.ArenaAllocator,
    fname_arena: std.heap.ArenaAllocator,
    err: ?*ParseError,
    failed: bool = false,

    fn init(allocator: std.mem.Allocator, target: *ParserTarget, err: ?*ParseError) ParseCtx {
        return .{
            .allocator = allocator,
            .target = target,
            .pl_arena = std.heap.ArenaAllocator.init(allocator),
            .fname_arena = std.heap.ArenaAllocator.init(allocator),
            .err = err,
        };
    }

    fn setErr(self: *ParseCtx, loc: FileLoc, comptime fmt: []const u8, args: anytype) void {
        self.failed = true;
        if (self.err) |e| {
            if (!e.has_error) {
                e.setError(loc, fmt, args);
            }
        }
    }

    fn popFrame(self: *ParseCtx) void {
        if (self.depth == 0) return;
        self.depth -= 1;
        const f = &self.stack[self.depth];
        f.lex.deinit();
        if (f.dir.len > 0) self.allocator.free(f.dir);
        if (f.canon_path) |cp| self.allocator.free(cp);
    }

    fn deinit(self: *ParseCtx) void {
        while (self.depth > 0) self.popFrame();
        if (self.root_dir.len > 0) self.allocator.free(self.root_dir);
        self.root_dir = &.{};
        self.pl_arena.deinit();
        self.fname_arena.deinit();
    }

    fn checkIncludeCycle(
        self: *ParseCtx,
        canon: ?[]const u8,
        fid: FileId,
        display_path: []const u8,
        loc: FileLoc,
    ) bool {
        for (self.stack[0..self.depth]) |*f| {
            if (f.canon_path) |fcp| {
                if (canon) |cp| {
                    if ((fid.ino == 0 or f.ino == 0) and std.mem.eql(u8, fcp, cp)) {
                        self.setErr(loc, "{s}: recursive Include of file", .{display_path});
                        return false;
                    }
                }
            }
            if (fid.ino != 0 and f.ino == fid.ino and f.dev == fid.dev) {
                self.setErr(loc, "{s}: recursive Include of file", .{display_path});
                return false;
            }
        }
        return true;
    }

    fn pushFile(self: *ParseCtx, path: []const u8, inc_loc: FileLoc) bool {
        if (self.depth >= MAX_INCLUDE_DEPTH) {
            self.setErr(inc_loc, "{s}: maximum Include depth ({d}) exceeded", .{ path, MAX_INCLUDE_DEPTH });
            return false;
        }

        const is_stdin = std.mem.eql(u8, path, "-");
        const canon = (if (is_stdin) self.allocator.dupe(u8, "<stdin>") else makeCanonicalPath(self.allocator, path)) catch {
            self.setErr(inc_loc, "out of memory", .{});
            return false;
        };
        const fid = statFileId(self.allocator, path);

        if (!self.checkIncludeCycle(canon, fid, path, inc_loc)) {
            self.allocator.free(canon);
            return false;
        }

        var open_err: ParseError = .{};
        var lex = Lexer.openFile(self.allocator, path, &open_err) catch {
            self.allocator.free(canon);
            if (open_err.has_error) {
                const err_loc = if (inc_loc.filename.len > 0) inc_loc else open_err.loc();
                self.setErr(err_loc, "{s}", .{open_err.message()});
            } else {
                self.setErr(inc_loc, "{s}: unable to open file", .{path});
            }
            return false;
        };

        // Intern filename into fname_arena so FileLoc.filename outlives include pop
        if (self.fname_arena.allocator().dupe(u8, lex.filename)) |stable_fn| {
            if (lex.owns_filename and lex.filename.len > 0) {
                self.allocator.free(@constCast(lex.filename));
            }
            lex.filename = stable_fn;
            lex.owns_filename = false;
        } else |_| {}

        lex.emit_comments = (self.target.on_comment != null);
        const dir = pathDirnameAlloc(self.allocator, path) catch {
            lex.deinit();
            self.allocator.free(canon);
            self.setErr(inc_loc, "out of memory", .{});
            return false;
        };

        self.stack[self.depth] = .{
            .lex = lex,
            .dir = dir,
            .canon_path = canon,
            .dev = fid.dev,
            .ino = fid.ino,
        };
        self.depth += 1;
        return true;
    }

    fn pushMemory(self: *ParseCtx, src: []const u8, filename: []const u8) bool {
        if (self.depth >= MAX_INCLUDE_DEPTH) {
            self.setErr(.{ .filename = filename, .line = 1, .column = 1 }, "maximum include depth exceeded", .{});
            return false;
        }
        const fn_str = if (filename.len > 0) filename else "<string>";
        const stable_fn = self.fname_arena.allocator().dupe(u8, fn_str) catch fn_str;
        var init_err: ParseError = .{};
        var lex = Lexer.initMemory(self.allocator, src, stable_fn, &init_err) catch {
            self.setErr(init_err.loc(), "{s}", .{init_err.message()});
            return false;
        };
        lex.emit_comments = (self.target.on_comment != null);
        const dir = self.allocator.dupe(u8, ".") catch {
            lex.deinit();
            self.setErr(.{ .filename = stable_fn, .line = 1, .column = 1 }, "out of memory", .{});
            return false;
        };
        self.stack[self.depth] = .{
            .lex = lex,
            .dir = dir,
            .canon_path = null,
            .dev = 0,
            .ino = 0,
        };
        self.depth += 1;
        return true;
    }

    fn nextToken(self: *ParseCtx, required: bool) Token {
        while (true) {
            if (self.depth == 0) {
                const eof_loc = FileLoc{ .filename = "<eof>", .line = 1, .column = 1 };
                if (required) self.setErr(eof_loc, "premature end of file", .{});
                return .{ .kind = .eof, .loc = eof_loc };
            }

            const lex = &self.stack[self.depth - 1].lex;
            const tok = lex.next();

            if (tok.kind == .err) {
                self.setErr(lex.err.loc(), "{s}", .{lex.err.message()});
                return tok;
            }
            if (tok.kind == .eof) {
                const last_loc = tok.loc;
                // Leave the final directive's state intact during parameter lookahead.
                if (self.stack[self.depth - 1].import_scope) {
                    if (required) self.setErr(last_loc, "premature end of file", .{});
                    return tok;
                }
                self.popFrame();
                if (self.depth == 0) {
                    if (required) self.setErr(last_loc, "premature end of file", .{});
                    return .{ .kind = .eof, .loc = last_loc };
                }
                continue;
            }
            if (tok.kind == .comment) {
                if (self.target.on_comment) |cb| {
                    cb(self.target.user, tok.slice, tok.loc);
                }
                continue;
            }
            return tok;
        }
    }

    fn ungetToken(self: *ParseCtx, tok: Token) void {
        if (self.depth > 0) {
            self.stack[self.depth - 1].lex.unget(tok);
        }
    }

    fn expectString(self: *ParseCtx) ?[]const u8 {
        const tok = self.nextToken(true);
        if (self.failed) return null;
        if (tok.kind != .string) {
            self.setErr(tok.loc, "\"{s}\": expected quoted string", .{lexer.tokenSnippet(tok.slice)});
            return null;
        }
        return self.pl_arena.allocator().dupe(u8, tok.slice) catch {
            self.setErr(tok.loc, "out of memory", .{});
            return null;
        };
    }

    fn expectFloat(self: *ParseCtx) ?Float {
        const tok = self.nextToken(true);
        if (self.failed) return null;
        if (tok.kind != .ident) {
            self.setErr(tok.loc, "\"{s}\": expected floating-point value", .{lexer.tokenSnippet(tok.slice)});
            return null;
        }
        return lexer.parseFloat(tok.slice) orelse {
            self.setErr(tok.loc, "\"{s}\": expected floating-point value", .{lexer.tokenSnippet(tok.slice)});
            return null;
        };
    }

    fn resetPlArena(self: *ParseCtx) void {
        // Retain capacity up to 256 KiB; release giant mesh slabs back to backing allocator.
        _ = self.pl_arena.reset(.{ .retain_with_limit = 262144 });
    }
};

// ============================================================================
// 4. Typed Parameter List Parser (Fast Array Paths & Strict #556 Validation)
// ============================================================================

fn paramListPush(pl: *ParamList, arena_alloc: std.mem.Allocator, param: ParsedParam) bool {
    const cur_len = pl.params.len;
    if (cur_len == pl.cap) {
        const ncap: usize = if (pl.cap > 0) pl.cap * 2 else 16;
        const np = arena_alloc.alloc(ParsedParam, ncap) catch return false;
        if (cur_len > 0) @memcpy(np[0..cur_len], pl.params);
        pl.params = np[0..cur_len];
        pl.cap = ncap;
    }
    const base_ptr = pl.params.ptr;
    base_ptr[cur_len] = param;
    pl.params = base_ptr[0 .. cur_len + 1];
    return true;
}

fn parseBoolToken(tok: Token, upgrade_mode: bool) ?u8 {
    if (tok.kind == .ident) {
        if (tok.eql("true")) return 1;
        if (tok.eql("false")) return 0;
        return null;
    }
    if (upgrade_mode and tok.kind == .string) {
        if (tok.eql("true")) return 1;
        if (tok.eql("false")) return 0;
    }
    return null;
}

fn parseBracketedGeneral(ctx: *ParseCtx, param: *ParsedParam, lbrack_loc: FileLoc) bool {
    const upgrade = ctx.target.upgrade_mode;
    const alloc = ctx.allocator;
    const pl_alloc = ctx.pl_arena.allocator();

    var f_list: std.ArrayList(Float) = .empty;
    defer f_list.deinit(alloc);
    var i_list: std.ArrayList(i32) = .empty;
    defer i_list.deinit(alloc);
    var b_list: std.ArrayList(u8) = .empty;
    defer b_list.deinit(alloc);
    var s_list: std.ArrayList([]const u8) = .empty;
    defer s_list.deinit(alloc);

    var locked_kind: ValKind = switch (param.param_type) {
        .bool => .bool,
        .integer => .int,
        .float, .point2, .vector2, .point3, .vector3, .normal3, .rgb, .blackbody => .float,
        .string, .texture => .string,
        .spectrum => .none, // Locked by first element (either FLOAT pairs or STRING name/filename)
        .unknown => return false,
    };

    while (true) {
        const et = ctx.nextToken(true);
        if (ctx.failed) return false;
        if (et.kind == .rbrack) break;
        if (et.kind == .lbrack) {
            ctx.setErr(et.loc, "unexpected '[' inside parameter array", .{});
            return false;
        }

        if (locked_kind == .none) {
            if (et.kind == .string) {
                locked_kind = .string;
            } else if (et.kind == .ident) {
                locked_kind = .float;
            } else {
                ctx.setErr(et.loc, "expected string or numeric value for spectrum", .{});
                return false;
            }
        }

        switch (locked_kind) {
            .bool => {
                const bv = parseBoolToken(et, upgrade) orelse {
                    ctx.setErr(et.loc, "\"{s}\": expected boolean value", .{lexer.tokenSnippet(et.slice)});
                    return false;
                };
                b_list.append(alloc, bv) catch {
                    ctx.setErr(et.loc, "out of memory", .{});
                    return false;
                };
            },
            .int => {
                if (et.kind != .ident) {
                    ctx.setErr(et.loc, "\"{s}\": expected 32-bit integer value", .{lexer.tokenSnippet(et.slice)});
                    return false;
                }
                const iv = lexer.parseI32(et.slice) orelse {
                    ctx.setErr(et.loc, "\"{s}\": expected 32-bit integer value", .{lexer.tokenSnippet(et.slice)});
                    return false;
                };
                i_list.append(alloc, iv) catch {
                    ctx.setErr(et.loc, "out of memory", .{});
                    return false;
                };
            },
            .float => {
                if (et.kind != .ident) {
                    ctx.setErr(et.loc, "\"{s}\": expected floating-point value", .{lexer.tokenSnippet(et.slice)});
                    return false;
                }
                const fv = lexer.parseFloat(et.slice) orelse {
                    ctx.setErr(et.loc, "\"{s}\": expected floating-point value", .{lexer.tokenSnippet(et.slice)});
                    return false;
                };
                f_list.append(alloc, fv) catch {
                    ctx.setErr(et.loc, "out of memory", .{});
                    return false;
                };
            },
            .string => {
                if (et.kind != .string) {
                    ctx.setErr(et.loc, "\"{s}\": expected string value", .{lexer.tokenSnippet(et.slice)});
                    return false;
                }
                const cp = pl_alloc.dupe(u8, et.slice) catch {
                    ctx.setErr(et.loc, "out of memory", .{});
                    return false;
                };
                s_list.append(alloc, cp) catch {
                    ctx.setErr(et.loc, "out of memory", .{});
                    return false;
                };
            },
            .none => return false,
        }
    }

    switch (locked_kind) {
        .bool => {
            if (b_list.items.len == 0) {
                ctx.setErr(lbrack_loc, "empty parameter array for \"{s}\"", .{param.name});
                return false;
            }
            const dst = pl_alloc.dupe(u8, b_list.items) catch {
                ctx.setErr(lbrack_loc, "out of memory", .{});
                return false;
            };
            param.values = .{ .bool = dst };
        },
        .int => {
            if (i_list.items.len == 0) {
                ctx.setErr(lbrack_loc, "empty parameter array for \"{s}\"", .{param.name});
                return false;
            }
            const dst = pl_alloc.dupe(i32, i_list.items) catch {
                ctx.setErr(lbrack_loc, "out of memory", .{});
                return false;
            };
            param.values = .{ .int = dst };
        },
        .float => {
            if (f_list.items.len == 0) {
                ctx.setErr(lbrack_loc, "empty parameter array for \"{s}\"", .{param.name});
                return false;
            }
            const dst = pl_alloc.dupe(Float, f_list.items) catch {
                ctx.setErr(lbrack_loc, "out of memory", .{});
                return false;
            };
            param.values = .{ .float = dst };
        },
        .string => {
            if (s_list.items.len == 0) {
                ctx.setErr(lbrack_loc, "empty parameter array for \"{s}\"", .{param.name});
                return false;
            }
            const dst = pl_alloc.dupe([]const u8, s_list.items) catch {
                ctx.setErr(lbrack_loc, "out of memory", .{});
                return false;
            };
            param.values = .{ .string = dst };
        },
        .none => {
            ctx.setErr(lbrack_loc, "empty parameter array for \"{s}\"", .{param.name});
            return false;
        },
    }
    return true;
}

fn parseSingleParamValue(ctx: *ParseCtx, param: *ParsedParam, val_tok: Token) bool {
    const upgrade = ctx.target.upgrade_mode;
    const pl_alloc = ctx.pl_arena.allocator();

    if (val_tok.kind == .rbrack) {
        ctx.setErr(val_tok.loc, "unexpected ']'", .{});
        return false;
    }

    switch (param.param_type) {
        .bool => {
            const bv = parseBoolToken(val_tok, upgrade) orelse {
                ctx.setErr(val_tok.loc, "\"{s}\": expected boolean value", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            };
            const dst = pl_alloc.alloc(u8, 1) catch {
                ctx.setErr(val_tok.loc, "out of memory", .{});
                return false;
            };
            dst[0] = bv;
            param.values = .{ .bool = dst };
            return true;
        },
        .integer => {
            if (val_tok.kind != .ident) {
                ctx.setErr(val_tok.loc, "\"{s}\": expected 32-bit integer value", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            }
            const iv = lexer.parseI32(val_tok.slice) orelse {
                ctx.setErr(val_tok.loc, "\"{s}\": expected 32-bit integer value", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            };
            const dst = pl_alloc.alloc(i32, 1) catch {
                ctx.setErr(val_tok.loc, "out of memory", .{});
                return false;
            };
            dst[0] = iv;
            param.values = .{ .int = dst };
            return true;
        },
        .float, .point2, .vector2, .point3, .vector3, .normal3, .rgb, .blackbody => {
            if (val_tok.kind != .ident) {
                ctx.setErr(val_tok.loc, "\"{s}\": expected floating-point value", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            }
            const fv = lexer.parseFloat(val_tok.slice) orelse {
                ctx.setErr(val_tok.loc, "\"{s}\": expected floating-point value", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            };
            const dst = pl_alloc.alloc(Float, 1) catch {
                ctx.setErr(val_tok.loc, "out of memory", .{});
                return false;
            };
            dst[0] = fv;
            param.values = .{ .float = dst };
            return true;
        },
        .string, .texture => {
            if (val_tok.kind != .string) {
                ctx.setErr(val_tok.loc, "\"{s}\": expected string value", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            }
            const cp = pl_alloc.dupe(u8, val_tok.slice) catch {
                ctx.setErr(val_tok.loc, "out of memory", .{});
                return false;
            };
            const dst = pl_alloc.alloc([]const u8, 1) catch {
                ctx.setErr(val_tok.loc, "out of memory", .{});
                return false;
            };
            dst[0] = cp;
            param.values = .{ .string = dst };
            return true;
        },
        .spectrum => {
            if (val_tok.kind == .string) {
                const cp = pl_alloc.dupe(u8, val_tok.slice) catch {
                    ctx.setErr(val_tok.loc, "out of memory", .{});
                    return false;
                };
                const dst = pl_alloc.alloc([]const u8, 1) catch {
                    ctx.setErr(val_tok.loc, "out of memory", .{});
                    return false;
                };
                dst[0] = cp;
                param.values = .{ .string = dst };
                return true;
            }
            if (val_tok.kind != .ident) {
                ctx.setErr(val_tok.loc, "\"{s}\": expected string or floating-point value for spectrum", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            }
            const fv = lexer.parseFloat(val_tok.slice) orelse {
                ctx.setErr(val_tok.loc, "\"{s}\": expected string or floating-point value for spectrum", .{lexer.tokenSnippet(val_tok.slice)});
                return false;
            };
            const dst = pl_alloc.alloc(Float, 1) catch {
                ctx.setErr(val_tok.loc, "out of memory", .{});
                return false;
            };
            dst[0] = fv;
            param.values = .{ .float = dst };
            return true;
        },
        .unknown => {
            ctx.setErr(val_tok.loc, "unknown parameter type", .{});
            return false;
        },
    }
}

fn parseParamList(ctx: *ParseCtx, out: *ParamList) bool {
    out.* = .{};
    const has_comments = (ctx.target.on_comment != null);
    const pl_alloc = ctx.pl_arena.allocator();

    while (true) {
        const decl_tok = ctx.nextToken(false);
        if (ctx.failed) return false;
        if (decl_tok.kind == .eof) return true;
        if (decl_tok.kind != .string) {
            ctx.ungetToken(decl_tok);
            return true;
        }

        // Split "type name" inside decl_tok.slice
        const s = decl_tok.slice;
        var pos: usize = 0;
        while (pos < s.len and (s[pos] == ' ' or s[pos] == '\t')) pos += 1;
        const type_start = pos;
        while (pos < s.len and s[pos] != ' ' and s[pos] != '\t') pos += 1;
        const type_s = s[type_start..pos];
        if (type_s.len == 0) {
            ctx.setErr(decl_tok.loc, "parameter \"{s}\" missing type declaration", .{lexer.tokenSnippet(s)});
            return false;
        }

        while (pos < s.len and (s[pos] == ' ' or s[pos] == '\t')) pos += 1;
        const name_start = pos;
        while (pos < s.len and s[pos] != ' ' and s[pos] != '\t') pos += 1;
        const name_s = s[name_start..pos];
        if (name_s.len == 0) {
            ctx.setErr(decl_tok.loc, "parameter \"{s}\" missing name", .{lexer.tokenSnippet(s)});
            return false;
        }

        const ptype = ParamType.fromStr(type_s);
        if (ptype == .unknown) {
            ctx.setErr(decl_tok.loc, "\"{s}\": unknown parameter type", .{lexer.tokenSnippet(type_s)});
            return false;
        }

        const raw_type = pl_alloc.dupe(u8, type_s) catch {
            ctx.setErr(decl_tok.loc, "out of memory", .{});
            return false;
        };
        const pname = pl_alloc.dupe(u8, name_s) catch {
            ctx.setErr(decl_tok.loc, "out of memory", .{});
            return false;
        };

        var param = ParsedParam{
            .param_type = ptype,
            .values = .none,
            .used = false,
            .name = pname,
            .raw_type = raw_type,
            .loc = decl_tok.loc,
        };

        const val_tok = ctx.nextToken(true);
        if (ctx.failed) return false;

        if (val_tok.kind == .lbrack) {
            const cur_lex: ?*Lexer = if (ctx.depth > 0) &ctx.stack[ctx.depth - 1].lex else null;
            const fast_ok = !has_comments and cur_lex != null and !cur_lex.?.has_peek;
            if (fast_ok and ptype.isFloatOnly()) {
                var scan_err: ParseError = .{};
                const arr = cur_lex.?.scanFloatArray(pl_alloc, val_tok.loc, &scan_err) orelse {
                    ctx.setErr(scan_err.loc(), "{s}", .{scan_err.message()});
                    return false;
                };
                param.values = .{ .float = arr };
            } else if (fast_ok and ptype == .integer) {
                var scan_err: ParseError = .{};
                const arr = cur_lex.?.scanIntArray(pl_alloc, val_tok.loc, &scan_err) orelse {
                    ctx.setErr(scan_err.loc(), "{s}", .{scan_err.message()});
                    return false;
                };
                param.values = .{ .int = arr };
            } else {
                if (!parseBracketedGeneral(ctx, &param, val_tok.loc)) return false;
            }
        } else {
            if (!parseSingleParamValue(ctx, &param, val_tok)) return false;
        }

        if (!paramListPush(out, pl_alloc, param)) {
            ctx.setErr(decl_tok.loc, "out of memory", .{});
            return false;
        }
    }
}

// ============================================================================
// 5. Main Directive Loop
// ============================================================================

fn parseMat16(ctx: *ParseCtx, m: *[16]Float) bool {
    const lb = ctx.nextToken(true);
    if (ctx.failed) return false;
    if (lb.kind != .lbrack) {
        ctx.setErr(lb.loc, "expected '[' for 4x4 matrix", .{});
        return false;
    }
    for (0..16) |idx| {
        m[idx] = ctx.expectFloat() orelse return false;
    }
    const rb = ctx.nextToken(true);
    if (ctx.failed) return false;
    if (rb.kind != .rbrack) {
        ctx.setErr(rb.loc, "expected ']' after 16 matrix values", .{});
        return false;
    }
    return true;
}

fn resolveAndNormalize(allocator: std.mem.Allocator, base_dir: []const u8, rel: []const u8) std.mem.Allocator.Error![]u8 {
    if (std.fs.path.isAbsolute(rel)) {
        return fs.normalizePath(allocator, rel);
    }
    if (base_dir.len == 0 or std.mem.eql(u8, base_dir, ".")) {
        return fs.normalizePath(allocator, rel);
    }
    return std.fs.path.resolve(allocator, &.{ base_dir, rel });
}

fn handleIncludeOrImport(ctx: *ParseCtx, is_import: bool, loc: FileLoc) bool {
    const raw_fn = ctx.expectString() orelse return false;
    const cur_dir: []const u8 = if (ctx.depth > 0 and ctx.stack[ctx.depth - 1].dir.len > 0)
        ctx.stack[ctx.depth - 1].dir
    else
        ".";

    var norm = (if (builtin.os.tag == .windows)
        resolveAndNormalize(ctx.allocator, cur_dir, raw_fn)
    else
        fs.resolveScenePath(ctx.allocator, ctx.root_dir, cur_dir, raw_fn)) catch {
        ctx.setErr(loc, "out of memory", .{});
        return false;
    };
    defer ctx.allocator.free(norm);

    if (builtin.os.tag == .windows and !fs.fileExists(norm)) {
        var base: []const u8 = ctx.root_dir;
        var i = ctx.depth;
        while (i > 0) {
            i -= 1;
            if (ctx.stack[i].import_scope) {
                base = ctx.stack[i].dir;
                break;
            }
        }
        if (resolveAndNormalize(ctx.allocator, base, raw_fn)) |n2| {
            if (fs.fileExists(n2)) {
                ctx.allocator.free(norm);
                norm = n2;
            } else {
                ctx.allocator.free(n2);
            }
        } else |_| {}
    }

    if (is_import) {
        if (ctx.target.on_import) |cb| {
            cb(ctx.target.user, raw_fn, norm, loc);
            return true;
        }
    } else {
        if (ctx.target.on_include) |cb| {
            cb(ctx.target.user, raw_fn, norm, loc);
            return true;
        }
    }

    if (!ctx.pushFile(norm, loc)) return false;
    if (is_import) {
        if (ctx.target.on_import_scope) |cb| {
            ctx.stack[ctx.depth - 1].import_scope = true;
            cb(ctx.target.user, true, loc);
        }
    }
    return true;
}

fn parseDirectives(ctx: *ParseCtx) bool {
    const t = ctx.target;

    while (true) {
        ctx.resetPlArena();

        const tok = ctx.nextToken(false);
        if (ctx.failed) return false;
        if (tok.kind == .eof) {
            if (ctx.depth == 0) return true;
            t.on_import_scope.?(t.user, false, tok.loc);
            ctx.popFrame();
            continue;
        }

        if (tok.kind != .ident or tok.slice.len == 0) {
            ctx.setErr(tok.loc, "expected directive, got \"{s}\"", .{lexer.tokenSnippet(tok.slice)});
            return false;
        }

        const loc = tok.loc;
        var pl: ParamList = .{};

        switch (tok.slice[0]) {
            'A' => {
                if (tok.eql("AttributeBegin")) {
                    if (t.on_attribute_begin) |cb| cb(t.user, loc);
                } else if (tok.eql("AttributeEnd")) {
                    if (t.on_attribute_end) |cb| cb(t.user, loc);
                } else if (tok.eql("Attribute")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_attribute) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("ActiveTransform")) {
                    const m = ctx.nextToken(true);
                    if (ctx.failed) return false;
                    const mode: ActiveTransform = if (m.kind == .ident and m.eql("All"))
                        .all
                    else if (m.kind == .ident and m.eql("StartTime"))
                        .start_time
                    else if (m.kind == .ident and m.eql("EndTime"))
                        .end_time
                    else {
                        ctx.setErr(m.loc, "unknown ActiveTransform mode \"{s}\"", .{lexer.tokenSnippet(m.slice)});
                        return false;
                    };
                    if (t.on_active_transform) |cb| cb(t.user, mode, loc);
                } else if (tok.eql("AreaLightSource")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_area_light_source) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("Accelerator")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_accelerator) |cb| cb(t.user, name, &pl, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'C' => {
                if (tok.eql("Camera")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_camera) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("ColorSpace")) {
                    const name = ctx.expectString() orelse return false;
                    if (t.on_color_space) |cb| cb(t.user, name, loc);
                } else if (tok.eql("ConcatTransform")) {
                    var m: [16]Float = undefined;
                    if (!parseMat16(ctx, &m)) return false;
                    if (t.on_concat_transform) |cb| cb(t.user, &m, loc);
                } else if (tok.eql("CoordinateSystem")) {
                    const name = ctx.expectString() orelse return false;
                    if (t.on_coordinate_system) |cb| cb(t.user, name, loc);
                } else if (tok.eql("CoordSysTransform")) {
                    const name = ctx.expectString() orelse return false;
                    if (t.on_coord_sys_transform) |cb| cb(t.user, name, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'F' => {
                if (tok.eql("Film")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_film) |cb| cb(t.user, name, &pl, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'I' => {
                if (tok.eql("Identity")) {
                    if (t.on_identity) |cb| cb(t.user, loc);
                } else if (tok.eql("Include")) {
                    if (!handleIncludeOrImport(ctx, false, loc)) return false;
                } else if (tok.eql("Import")) {
                    if (!handleIncludeOrImport(ctx, true, loc)) return false;
                } else if (tok.eql("Integrator")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_integrator) |cb| cb(t.user, name, &pl, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'L' => {
                if (tok.eql("LightSource")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_light_source) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("LookAt")) {
                    var v: [9]Float = undefined;
                    for (0..9) |idx| v[idx] = ctx.expectFloat() orelse return false;
                    if (t.on_look_at) |cb| {
                        cb(t.user, v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], loc);
                    }
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'M' => {
                if (tok.eql("Material")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_material) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("MakeNamedMaterial")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_make_named_material) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("MakeNamedMedium")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_make_named_medium) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("MediumInterface")) {
                    const inside = ctx.expectString() orelse return false;
                    var outside = inside;
                    const second = ctx.nextToken(false);
                    if (ctx.failed) return false;
                    if (second.kind == .string) {
                        outside = ctx.pl_arena.allocator().dupe(u8, second.slice) catch {
                            ctx.setErr(second.loc, "out of memory", .{});
                            return false;
                        };
                    } else if (second.kind != .eof) {
                        ctx.ungetToken(second);
                    }
                    if (t.on_medium_interface) |cb| cb(t.user, inside, outside, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'N' => {
                if (tok.eql("NamedMaterial")) {
                    const name = ctx.expectString() orelse return false;
                    if (t.on_named_material) |cb| cb(t.user, name, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'O' => {
                if (tok.eql("ObjectBegin")) {
                    const name = ctx.expectString() orelse return false;
                    if (t.on_object_begin) |cb| cb(t.user, name, loc);
                } else if (tok.eql("ObjectEnd")) {
                    if (t.on_object_end) |cb| cb(t.user, loc);
                } else if (tok.eql("ObjectInstance")) {
                    const name = ctx.expectString() orelse return false;
                    if (t.on_object_instance) |cb| cb(t.user, name, loc);
                } else if (tok.eql("Option")) {
                    const name = ctx.expectString() orelse return false;
                    const vt = ctx.nextToken(true);
                    if (ctx.failed) return false;
                    const pl_alloc = ctx.pl_arena.allocator();
                    const val_str: []const u8 = if (vt.kind == .string) blk: {
                        const buf = pl_alloc.alloc(u8, vt.slice.len + 2) catch {
                            ctx.setErr(vt.loc, "out of memory", .{});
                            return false;
                        };
                        buf[0] = '"';
                        @memcpy(buf[1 .. 1 + vt.slice.len], vt.slice);
                        buf[1 + vt.slice.len] = '"';
                        break :blk buf;
                    } else pl_alloc.dupe(u8, vt.slice) catch {
                        ctx.setErr(vt.loc, "out of memory", .{});
                        return false;
                    };
                    if (t.on_option) |cb| cb(t.user, name, val_str, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'P' => {
                if (tok.eql("PixelFilter")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_pixel_filter) |cb| cb(t.user, name, &pl, loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'R' => {
                if (tok.eql("ReverseOrientation")) {
                    if (t.on_reverse_orientation) |cb| cb(t.user, loc);
                } else if (tok.eql("Rotate")) {
                    var v: [4]Float = undefined;
                    for (0..4) |idx| v[idx] = ctx.expectFloat() orelse return false;
                    if (t.on_rotate) |cb| cb(t.user, v[0], v[1], v[2], v[3], loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'S' => {
                if (tok.eql("Shape")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_shape) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("Sampler")) {
                    const name = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_sampler) |cb| cb(t.user, name, &pl, loc);
                } else if (tok.eql("Scale")) {
                    var v: [3]Float = undefined;
                    for (0..3) |idx| v[idx] = ctx.expectFloat() orelse return false;
                    if (t.on_scale) |cb| cb(t.user, v[0], v[1], v[2], loc);
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'T' => {
                if (tok.eql("Texture")) {
                    const tname = ctx.expectString() orelse return false;
                    const ttype = ctx.expectString() orelse return false;
                    const texcls = ctx.expectString() orelse return false;
                    if (!parseParamList(ctx, &pl)) return false;
                    if (t.on_texture) |cb| cb(t.user, tname, ttype, texcls, &pl, loc);
                } else if (tok.eql("Transform")) {
                    var m: [16]Float = undefined;
                    if (!parseMat16(ctx, &m)) return false;
                    if (t.on_transform) |cb| cb(t.user, &m, loc);
                } else if (tok.eql("Translate")) {
                    var v: [3]Float = undefined;
                    for (0..3) |idx| v[idx] = ctx.expectFloat() orelse return false;
                    if (t.on_translate) |cb| cb(t.user, v[0], v[1], v[2], loc);
                } else if (tok.eql("TransformTimes")) {
                    const v0 = ctx.expectFloat() orelse return false;
                    const v1 = ctx.expectFloat() orelse return false;
                    if (t.on_transform_times) |cb| cb(t.user, v0, v1, loc);
                } else if (tok.eql("TransformBegin")) {
                    if (t.on_transform_begin) |cb| {
                        cb(t.user, loc);
                    } else if (t.on_attribute_begin) |cb| {
                        cb(t.user, loc);
                    }
                } else if (tok.eql("TransformEnd")) {
                    if (t.on_transform_end) |cb| {
                        cb(t.user, loc);
                    } else if (t.on_attribute_end) |cb| {
                        cb(t.user, loc);
                    }
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            'W' => {
                if (tok.eql("WorldBegin")) {
                    if (t.on_world_begin) |cb| cb(t.user, loc);
                } else if (tok.eql("WorldEnd")) {
                    if (t.on_world_end) |cb| {
                        cb(t.user, loc);
                    } else if (!t.upgrade_mode) {
                        ctx.setErr(loc, "Unknown directive: WorldEnd", .{});
                        return false;
                    }
                } else {
                    ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                    return false;
                }
            },

            else => {
                ctx.setErr(loc, "Unknown directive: {s}", .{lexer.tokenSnippet(tok.slice)});
                return false;
            },
        }

        if (t.abort_parse) {
            const msg = t.abortMsg();
            ctx.setErr(loc, "{s}", .{if (msg.len > 0) msg else "parse aborted by target"});
            return false;
        }
    }
}

// ============================================================================
// 6. Public Parser Entrypoints
// ============================================================================

pub fn parseFiles(
    allocator: std.mem.Allocator,
    paths: []const []const u8,
    target: *ParserTarget,
    out_err: ?*ParseError,
) bool {
    if (out_err) |e| e.reset();
    target.abort_parse = false;
    target.abort_msg_len = 0;

    var ctx = ParseCtx.init(allocator, target, out_err);
    defer ctx.deinit();

    var ok = true;
    if (paths.len == 0) {
        ctx.root_dir = allocator.dupe(u8, ".") catch {
            ctx.setErr(.{ .filename = "<stdin>", .line = 1, .column = 1 }, "out of memory", .{});
            return false;
        };
        ok = ctx.pushFile("-", .{ .filename = "<stdin>", .line = 1, .column = 1 }) and parseDirectives(&ctx);
    } else {
        for (paths) |p| {
            if (!ok) break;
            const next_dir = pathDirnameAlloc(allocator, p) catch {
                ctx.setErr(.{ .filename = p, .line = 1, .column = 1 }, "out of memory", .{});
                return false;
            };
            if (ctx.root_dir.len > 0) allocator.free(ctx.root_dir);
            ctx.root_dir = next_dir;
            ok = ctx.pushFile(p, .{ .filename = p, .line = 1, .column = 1 }) and parseDirectives(&ctx);
        }
    }

    if (ok) {
        if (target.on_end_of_files) |cb| cb(target.user);
    }
    return ok and !ctx.failed and !target.abort_parse;
}

pub fn parseFile(
    allocator: std.mem.Allocator,
    path: []const u8,
    target: *ParserTarget,
    out_err: ?*ParseError,
) bool {
    const single = [_][]const u8{path};
    return parseFiles(allocator, &single, target, out_err);
}

pub fn parseString(
    allocator: std.mem.Allocator,
    src: []const u8,
    filename: []const u8,
    target: *ParserTarget,
    out_err: ?*ParseError,
) bool {
    if (out_err) |e| e.reset();
    target.abort_parse = false;
    target.abort_msg_len = 0;

    var ctx = ParseCtx.init(allocator, target, out_err);
    defer ctx.deinit();

    ctx.root_dir = allocator.dupe(u8, ".") catch {
        ctx.setErr(.{ .filename = filename, .line = 1, .column = 1 }, "out of memory", .{});
        return false;
    };

    const ok = ctx.pushMemory(src, filename) and parseDirectives(&ctx);
    if (ok) {
        if (target.on_end_of_files) |cb| cb(target.user);
    }
    return ok and !ctx.failed and !target.abort_parse;
}

// ============================================================================
// 7. Exact %.9g Float Formatter (matching C printf("%.9g"))
// ============================================================================

/// Format an f64 matching IEEE-754 ties-to-even `printf("%.9g")`.
pub fn formatFloatG9(out: *[64]u8, val: f64) []const u8 {
    if (math.isnan(val)) return "nan";
    const bits = types.f64ToU64(val);
    const neg = (bits >> 63) != 0;
    if (math.isinf(val)) return if (neg) "-inf" else "inf";
    if (val == 0.0) return if (neg) "-0" else "0";

    var sci_buf: [64]u8 = undefined;
    const sci_str = std.fmt.float.render(&sci_buf, @abs(val), .{ .mode = .scientific, .precision = 8 }) catch return "0";
    const e_idx = std.mem.indexOfScalar(u8, sci_str, 'e') orelse {
        const n = @min(sci_str.len, out.len);
        @memcpy(out[0..n], sci_str[0..n]);
        return out[0..n];
    };

    var digits: [16]u8 = undefined;
    var n_dig: usize = 0;
    for (sci_str[0..e_idx]) |c| {
        if (c >= '0' and c <= '9') {
            digits[n_dig] = c;
            n_dig += 1;
        }
    }
    while (n_dig > 1 and digits[n_dig - 1] == '0') {
        n_dig -= 1;
    }
    const exp10 = std.fmt.parseInt(i32, sci_str[e_idx + 1 ..], 10) catch 0;

    var pos: usize = 0;
    if (neg) {
        out[pos] = '-';
        pos += 1;
    }

    if (exp10 < -4 or exp10 >= 9) {
        out[pos] = digits[0];
        pos += 1;
        if (n_dig > 1) {
            out[pos] = '.';
            pos += 1;
            @memcpy(out[pos .. pos + n_dig - 1], digits[1..n_dig]);
            pos += n_dig - 1;
        }
        out[pos] = 'e';
        pos += 1;
        out[pos] = if (exp10 < 0) '-' else '+';
        pos += 1;
        const abs_e: u32 = @intCast(if (exp10 < 0) -exp10 else exp10);
        const e_slice = std.fmt.bufPrint(out[pos..], "{d:0>2}", .{abs_e}) catch "";
        pos += e_slice.len;
    } else if (exp10 >= 0) {
        const int_len: usize = @as(usize, @intCast(exp10)) + 1;
        for (0..int_len) |idx| {
            out[pos] = if (idx < n_dig) digits[idx] else '0';
            pos += 1;
        }
        if (n_dig > int_len) {
            out[pos] = '.';
            pos += 1;
            const frac_len = n_dig - int_len;
            @memcpy(out[pos .. pos + frac_len], digits[int_len..n_dig]);
            pos += frac_len;
        }
    } else {
        out[pos] = '0';
        out[pos + 1] = '.';
        pos += 2;
        const zeros: usize = @intCast(-exp10 - 1);
        @memset(out[pos .. pos + zeros], '0');
        pos += zeros;
        @memcpy(out[pos .. pos + n_dig], digits[0..n_dig]);
        pos += n_dig;
    }

    return out[0..pos];
}

// ============================================================================
// 8. Built-In Formatting / Upgrade / ToPly Target (--format/--upgrade/--toply)
// ============================================================================

pub const FormatConfig = struct {
    upgrade: bool = false, // rewrite v3 syntax/materials/lights/filters to v4
    to_ply: bool = false, // convert inline trianglemesh -> binary .ply + plymesh
    ply_min_indices: u32 = 0, // 0 => default 500 (matching pbrt-v4); e.g. 1 forces all meshes
    ply_dir: []const u8 = ".", // output dir for .ply files
    ply_prefix: []const u8 = "mesh", // filename prefix
    capture_to_buf: bool = false, // true => buffer output in memory; false => stream to out_file/stdout
    out_file: ?std.Io.File = null, // output file when !capture_to_buf (null => stdout)
};

const StrMap = struct {
    map: std.StringHashMapUnmanaged([]u8) = .empty,

    fn get(self: *const StrMap, key: []const u8) ?[]const u8 {
        return self.map.get(key);
    }

    fn put(self: *StrMap, allocator: std.mem.Allocator, key: []const u8, val: []const u8) void {
        if (self.map.getPtr(key)) |val_ptr| {
            const new_val = allocator.dupe(u8, val) catch return;
            allocator.free(val_ptr.*);
            val_ptr.* = new_val;
            return;
        }
        const key_copy = allocator.dupe(u8, key) catch return;
        const val_copy = allocator.dupe(u8, val) catch {
            allocator.free(key_copy);
            return;
        };
        self.map.put(allocator, key_copy, val_copy) catch {
            allocator.free(key_copy);
            allocator.free(val_copy);
            return;
        };
    }

    fn deinit(self: *StrMap, allocator: std.mem.Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            allocator.free(@constCast(entry.key_ptr.*));
            allocator.free(entry.value_ptr.*);
        }
        self.map.deinit(allocator);
    }
};

const FmtParam = struct {
    param_type: ParamType = .unknown,
    val_kind: ValKind = .none,
    type_str: []const u8 = "",
    name: []const u8 = "",
    floats: []const Float = &.{},
    ints: []const i32 = &.{},
    bools: []const u8 = &.{},
    strings: []const []const u8 = &.{},
    removed: bool = false,
    owns_strings: bool = false,
};

const FmtParamWork = struct {
    items: []FmtParam = &.{},
    on_heap: bool = false,

    fn init(
        allocator: std.mem.Allocator,
        stack_arr: []FmtParam,
        pl: *const ParamList,
        upgrade: bool,
    ) FmtParamWork {
        const count = pl.params.len;
        if (count == 0) return .{};
        var w = FmtParamWork{};
        if (count <= stack_arr.len) {
            w.items = stack_arr[0..count];
        } else {
            w.items = allocator.alloc(FmtParam, count) catch return .{};
            w.on_heap = true;
        }
        for (pl.params, 0..) |src, idx| {
            var dst = FmtParam{
                .param_type = src.param_type,
                .val_kind = src.valKind(),
                .name = src.name,
                .type_str = if (upgrade)
                    src.param_type.typeName()
                else if (src.raw_type.len > 0)
                    src.raw_type
                else
                    src.param_type.typeName(),
            };
            switch (src.values) {
                .float => |s| dst.floats = s,
                .int => |s| dst.ints = s,
                .bool => |s| dst.bools = s,
                .string => |s| dst.strings = s,
                .none => {},
            }
            w.items[idx] = dst;
        }
        return w;
    }

    fn deinit(self: *FmtParamWork, allocator: std.mem.Allocator) void {
        for (self.items) |*p| {
            if (p.owns_strings and p.strings.len > 0) {
                allocator.free(@constCast(p.strings));
            }
        }
        if (self.on_heap and self.items.len > 0) {
            allocator.free(self.items);
        }
        self.* = .{};
    }

    fn find(self: *FmtParamWork, name: []const u8, param_type: ParamType) ?*FmtParam {
        var idx = self.items.len;
        while (idx > 0) {
            idx -= 1;
            const p = &self.items[idx];
            if (!p.removed and p.param_type == param_type and std.mem.eql(u8, p.name, name)) {
                return p;
            }
        }
        return null;
    }

    fn remove(self: *FmtParamWork, name: []const u8, param_type: ParamType) void {
        for (self.items) |*p| {
            if (!p.removed and p.param_type == param_type and std.mem.eql(u8, p.name, name)) {
                p.removed = true;
            }
        }
    }

    fn removeSpectrum(self: *FmtParamWork, name: []const u8) void {
        self.remove(name, .spectrum);
        self.remove(name, .rgb);
        self.remove(name, .blackbody);
    }

    fn rename(self: *FmtParamWork, before: []const u8, after: []const u8) void {
        for (self.items) |*p| {
            if (!p.removed and std.mem.eql(u8, p.name, before)) {
                p.name = after;
            }
        }
    }

    fn renameTextures(self: *FmtParamWork, allocator: std.mem.Allocator, tex_map: *const StrMap) void {
        for (self.items) |*p| {
            if (p.removed or p.param_type != .texture or p.strings.len < 1) continue;
            const mapped = tex_map.get(p.strings[0]) orelse continue;
            if (std.mem.eql(u8, mapped, p.strings[0])) continue;
            const copy = allocator.dupe([]const u8, p.strings) catch continue;
            copy[0] = mapped;
            if (p.owns_strings and p.strings.len > 0) {
                allocator.free(@constCast(p.strings));
            }
            p.strings = copy;
            p.owns_strings = true;
        }
    }

    fn rgbIsConstant(self: *FmtParamWork, name: []const u8, target_val: Float) bool {
        const p = self.find(name, .rgb) orelse return false;
        if (p.floats.len < 3) return false;
        return p.floats[0] == target_val and p.floats[1] == target_val and p.floats[2] == target_val;
    }

    fn upgradeBlackbody(self: *FmtParamWork, name: []const u8) Float {
        var scale: Float = 1.0;
        for (self.items) |*p| {
            if (!p.removed and p.param_type == .blackbody and std.mem.eql(u8, p.name, name) and p.floats.len == 2) {
                scale *= p.floats[1];
                p.floats = p.floats[0..1];
            }
        }
        return scale;
    }

    fn upgradeRgbToScale(self: *FmtParamWork, name: []const u8, total_scale: *Float) bool {
        const p = self.find(name, .rgb) orelse return true;
        if (p.floats.len < 3 or p.floats[0] != p.floats[1] or p.floats[1] != p.floats[2]) return false;
        total_scale.* *= p.floats[0];
        p.removed = true;
        return true;
    }
};

pub const FormatTarget = struct {
    allocator: std.mem.Allocator,
    target_ptr: ?*ParserTarget = null,
    cfg: FormatConfig,
    ply_dir: []u8,
    ply_prefix: []u8,

    buf: std.ArrayList(u8) = .empty,
    indent_spaces: i32 = 0,
    ply_count: u32 = 0,
    tex_rename_cnt: u32 = 0,
    mat_rename_cnt: u32 = 0,
    obj_rename_cnt: u32 = 0,

    defined_textures: StrMap = .{},
    defined_materials: StrMap = .{},
    defined_objects: StrMap = .{},

    pub fn init(allocator: std.mem.Allocator, cfg: FormatConfig) std.mem.Allocator.Error!FormatTarget {
        const dir = try allocator.dupe(u8, if (cfg.ply_dir.len > 0) cfg.ply_dir else ".");
        errdefer allocator.free(dir);
        const prefix = try allocator.dupe(u8, if (cfg.ply_prefix.len > 0) cfg.ply_prefix else "mesh");
        return .{
            .allocator = allocator,
            .cfg = cfg,
            .ply_dir = dir,
            .ply_prefix = prefix,
        };
    }

    pub fn attach(self: *FormatTarget, target: *ParserTarget) void {
        self.target_ptr = target;
        target.* = .{
            .user = self,
            .upgrade_mode = self.cfg.upgrade,
            .on_comment = fmtOnComment,
            .on_option = fmtOnOption,
            .on_color_space = fmtOnColorSpace,
            .on_film = fmtOnFilm,
            .on_camera = fmtOnCamera,
            .on_sampler = fmtOnSampler,
            .on_integrator = fmtOnIntegrator,
            .on_pixel_filter = fmtOnPixelFilter,
            .on_accelerator = fmtOnAccelerator,
            .on_world_begin = fmtOnWorldBegin,
            .on_world_end = fmtOnWorldEnd,
            .on_identity = fmtOnIdentity,
            .on_translate = fmtOnTranslate,
            .on_scale = fmtOnScale,
            .on_rotate = fmtOnRotate,
            .on_look_at = fmtOnLookAt,
            .on_coordinate_system = fmtOnCoordinateSystem,
            .on_coord_sys_transform = fmtOnCoordSysTransform,
            .on_transform = fmtOnTransform,
            .on_concat_transform = fmtOnConcatTransform,
            .on_transform_times = fmtOnTransformTimes,
            .on_active_transform = fmtOnActiveTransform,
            .on_attribute_begin = fmtOnAttributeBegin,
            .on_attribute_end = fmtOnAttributeEnd,
            .on_transform_begin = fmtOnAttributeBegin,
            .on_transform_end = fmtOnAttributeEnd,
            .on_attribute = fmtOnAttribute,
            .on_reverse_orientation = fmtOnReverseOrientation,
            .on_texture = fmtOnTexture,
            .on_material = fmtOnMaterial,
            .on_make_named_material = fmtOnMakeNamedMaterial,
            .on_named_material = fmtOnNamedMaterial,
            .on_make_named_medium = fmtOnMakeNamedMedium,
            .on_medium_interface = fmtOnMediumInterface,
            .on_light_source = fmtOnLightSource,
            .on_area_light_source = fmtOnAreaLightSource,
            .on_shape = fmtOnShape,
            .on_object_begin = fmtOnObjectBegin,
            .on_object_end = fmtOnObjectEnd,
            .on_object_instance = fmtOnObjectInstance,
            .on_include = fmtOnInclude,
            .on_import = fmtOnImport,
            .on_end_of_files = fmtOnEndOfFiles,
        };
    }

    pub fn output(self: *const FormatTarget) []const u8 {
        return self.buf.items;
    }

    pub fn plyCount(self: *const FormatTarget) u32 {
        return self.ply_count;
    }

    pub fn flush(self: *FormatTarget) void {
        if (!self.cfg.capture_to_buf and self.buf.items.len > 0) {
            const file = self.cfg.out_file orelse std.Io.File.stdout();
            file.writeStreamingAll(fs.defaultIo(), self.buf.items) catch {};
            self.buf.clearRetainingCapacity();
        }
    }

    pub fn deinit(self: *FormatTarget) void {
        self.flush();
        self.buf.deinit(self.allocator);
        self.allocator.free(self.ply_dir);
        self.allocator.free(self.ply_prefix);
        self.defined_textures.deinit(self.allocator);
        self.defined_materials.deinit(self.allocator);
        self.defined_objects.deinit(self.allocator);
    }

    fn appendSlice(self: *FormatTarget, s: []const u8) void {
        if (s.len == 0) return;
        if (!self.cfg.capture_to_buf and self.buf.items.len >= 65536) {
            self.flush();
        }
        self.buf.appendSlice(self.allocator, s) catch {};
    }

    fn appendByte(self: *FormatTarget, c: u8) void {
        if (!self.cfg.capture_to_buf and self.buf.items.len >= 65536) {
            self.flush();
        }
        self.buf.append(self.allocator, c) catch {};
    }

    fn appendFloat(self: *FormatTarget, v: Float) void {
        var fbuf: [64]u8 = undefined;
        self.appendSlice(formatFloatG9(&fbuf, @floatCast(v)));
    }

    fn appendInt(self: *FormatTarget, v: i32) void {
        var ibuf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&ibuf, "{d}", .{v}) catch return;
        self.appendSlice(s);
    }

    fn indent(self: *FormatTarget, extra_levels: i32) void {
        var n = self.indent_spaces + extra_levels * 4;
        if (n <= 0) return;
        const spaces = "                                ";
        while (n >= 32) {
            self.appendSlice(spaces);
            n -= 32;
        }
        if (n > 0) {
            self.appendSlice(spaces[0..@intCast(n)]);
        }
    }

    fn quoted(self: *FormatTarget, s: []const u8) void {
        self.appendByte('"');
        for (s) |c| {
            switch (c) {
                '"' => self.appendSlice("\\\""),
                '\\' => self.appendSlice("\\\\"),
                '\n' => self.appendSlice("\\n"),
                '\r' => self.appendSlice("\\r"),
                '\t' => self.appendSlice("\\t"),
                '\x08' => self.appendSlice("\\b"),
                '\x0c' => self.appendSlice("\\f"),
                else => self.appendByte(c),
            }
        }
        self.appendByte('"');
    }

    fn emitParamList(self: *FormatTarget, w: *const FmtParamWork, single_line: bool) void {
        for (w.items) |*p| {
            if (p.removed) continue;
            if (!single_line) self.indent(1);
            self.appendByte('"');
            self.appendSlice(p.type_str);
            self.appendByte(' ');
            self.appendSlice(p.name);
            self.appendSlice("\" [ ");
            switch (p.val_kind) {
                .float => {
                    for (p.floats) |fv| {
                        self.appendFloat(fv);
                        self.appendByte(' ');
                    }
                },
                .int => {
                    for (p.ints) |iv| {
                        self.appendInt(iv);
                        self.appendByte(' ');
                    }
                },
                .bool => {
                    for (p.bools) |bv| {
                        self.appendSlice(if (bv != 0) "true " else "false ");
                    }
                },
                .string => {
                    for (p.strings) |sv| {
                        self.quoted(sv);
                        self.appendByte(' ');
                    }
                },
                .none => {},
            }
            self.appendSlice("]\n");
        }
    }

    fn emitIndentedLines(self: *FormatTarget, lines: []const u8, extra_lvl: i32) void {
        var rest = lines;
        while (rest.len > 0) {
            self.indent(extra_lvl);
            if (std.mem.indexOfScalar(u8, rest, '\n')) |nl| {
                self.appendSlice(rest[0 .. nl + 1]);
                rest = rest[nl + 1 ..];
            } else {
                self.appendSlice(rest);
                self.appendByte('\n');
                break;
            }
        }
    }
};

fn fmtState(user: ?*anyopaque) *FormatTarget {
    return @ptrCast(@alignCast(user.?));
}

fn fmtOnComment(user: ?*anyopaque, text: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice(text);
    st.appendByte('\n');
}

fn fmtOnOption(user: ?*anyopaque, name: []const u8, value: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Option ");
    st.quoted(name);
    st.appendByte(' ');
    st.appendSlice(value);
    st.appendByte('\n');
}

fn fmtOnColorSpace(user: ?*anyopaque, name: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("ColorSpace ");
    st.quoted(name);
    st.appendByte('\n');
}

fn fmtOnIdentity(user: ?*anyopaque, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Identity\n");
}

fn fmtOnTranslate(user: ?*anyopaque, dx: Float, dy: Float, dz: Float, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Translate ");
    st.appendFloat(dx);
    st.appendByte(' ');
    st.appendFloat(dy);
    st.appendByte(' ');
    st.appendFloat(dz);
    st.appendByte('\n');
}

fn fmtOnScale(user: ?*anyopaque, sx: Float, sy: Float, sz: Float, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Scale ");
    st.appendFloat(sx);
    st.appendByte(' ');
    st.appendFloat(sy);
    st.appendByte(' ');
    st.appendFloat(sz);
    st.appendByte('\n');
}

fn fmtOnRotate(user: ?*anyopaque, angle: Float, ax: Float, ay: Float, az: Float, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Rotate ");
    st.appendFloat(angle);
    st.appendByte(' ');
    st.appendFloat(ax);
    st.appendByte(' ');
    st.appendFloat(ay);
    st.appendByte(' ');
    st.appendFloat(az);
    st.appendByte('\n');
}

fn fmtOnLookAt(
    user: ?*anyopaque,
    ex: Float,
    ey: Float,
    ez: Float,
    lx: Float,
    ly: Float,
    lz: Float,
    ux: Float,
    uy: Float,
    uz: Float,
    _: FileLoc,
) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("LookAt ");
    st.appendFloat(ex);
    st.appendByte(' ');
    st.appendFloat(ey);
    st.appendByte(' ');
    st.appendFloat(ez);
    st.appendByte('\n');

    st.indent(1);
    st.appendFloat(lx);
    st.appendByte(' ');
    st.appendFloat(ly);
    st.appendByte(' ');
    st.appendFloat(lz);
    st.appendByte('\n');

    st.indent(1);
    st.appendFloat(ux);
    st.appendByte(' ');
    st.appendFloat(uy);
    st.appendByte(' ');
    st.appendFloat(uz);
    st.appendByte('\n');
}

fn fmtOnTransform(user: ?*anyopaque, m: *const [16]Float, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Transform [ ");
    for (m) |v| {
        st.appendFloat(v);
        st.appendByte(' ');
    }
    st.appendSlice("]\n");
}

fn fmtOnConcatTransform(user: ?*anyopaque, m: *const [16]Float, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("ConcatTransform [ ");
    for (m) |v| {
        st.appendFloat(v);
        st.appendByte(' ');
    }
    st.appendSlice("]\n");
}

fn fmtOnCoordinateSystem(user: ?*anyopaque, name: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("CoordinateSystem ");
    st.quoted(name);
    st.appendByte('\n');
}

fn fmtOnCoordSysTransform(user: ?*anyopaque, name: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("CoordSysTransform ");
    st.quoted(name);
    st.appendByte('\n');
}

fn fmtOnTransformTimes(user: ?*anyopaque, start: Float, end: Float, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("TransformTimes ");
    st.appendFloat(start);
    st.appendByte(' ');
    st.appendFloat(end);
    st.appendByte('\n');
}

fn fmtOnActiveTransform(user: ?*anyopaque, mode: ActiveTransform, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    switch (mode) {
        .all => st.appendSlice("ActiveTransform All\n"),
        .start_time => st.appendSlice("ActiveTransform StartTime\n"),
        .end_time => st.appendSlice("ActiveTransform EndTime\n"),
    }
}

fn fmtOnPixelFilter(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    st.indent(0);
    st.appendSlice("PixelFilter ");
    st.quoted(name);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        if (w.find("xwidth", .float)) |xw| {
            if (xw.floats.len >= 1) {
                const v = xw.floats[0];
                xw.removed = true;
                st.indent(1);
                st.appendSlice("\"float xradius\" [ ");
                st.appendFloat(v);
                st.appendSlice(" ]\n");
            }
        }
        if (w.find("ywidth", .float)) |yw| {
            if (yw.floats.len >= 1) {
                const v = yw.floats[0];
                yw.removed = true;
                st.indent(1);
                st.appendSlice("\"float yradius\" [ ");
                st.appendFloat(v);
                st.appendSlice(" ]\n");
            }
        }
        if (std.mem.eql(u8, name, "gaussian")) {
            if (w.find("alpha", .float)) |al| {
                if (al.floats.len >= 1 and al.floats[0] > 0.0) {
                    const sigma = 1.0 / math.cfSqrt(2.0 * al.floats[0]);
                    al.removed = true;
                    st.indent(1);
                    st.appendSlice("\"float sigma\" [ ");
                    st.appendFloat(sigma);
                    st.appendSlice(" ]\n");
                }
            }
        }
    }

    st.emitParamList(&w, false);
}

fn fmtOnFilm(user: ?*anyopaque, film_type: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    const out_type = if (st.cfg.upgrade and std.mem.eql(u8, film_type, "image")) "rgb" else film_type;
    st.indent(0);
    st.appendSlice("Film ");
    st.quoted(out_type);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        if (w.find("maxsampleluminance", .float)) |ml| {
            if (ml.floats.len >= 1) {
                const v = ml.floats[0];
                ml.removed = true;
                st.indent(1);
                st.appendSlice("\"float maxcomponentvalue\" [ ");
                st.appendFloat(v);
                st.appendSlice(" ]\n");
            }
        }
        if (w.find("scale", .float)) |sc| {
            if (sc.floats.len >= 1) {
                const v: Float = 100.0 * sc.floats[0];
                sc.removed = true;
                st.indent(1);
                st.appendSlice("\"float iso\" [ ");
                st.appendFloat(v);
                st.appendSlice(" ]\n");
            }
        }
    }

    st.emitParamList(&w, false);
}

fn fmtOnSampler(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    var out_name = name;
    if (st.cfg.upgrade) {
        if (std.mem.eql(u8, name, "lowdiscrepancy") or std.mem.eql(u8, name, "02sequence")) {
            out_name = "paddedsobol";
        } else if (std.mem.eql(u8, name, "maxmindist")) {
            out_name = "pmj02bn";
        } else if (std.mem.eql(u8, name, "random")) {
            out_name = "independent";
        }
    }
    st.indent(0);
    st.appendSlice("Sampler ");
    st.quoted(out_name);
    st.appendByte('\n');
    st.emitParamList(&w, false);
}

fn fmtOnAccelerator(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    st.indent(0);
    st.appendSlice("Accelerator ");
    st.quoted(name);
    st.appendByte('\n');
    st.emitParamList(&w, false);
}

fn fmtOnIntegrator(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    const is_dl = st.cfg.upgrade and std.mem.eql(u8, name, "directlighting");
    st.indent(0);
    st.appendSlice("Integrator ");
    st.quoted(if (is_dl) "path" else name);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        w.remove("rrthreshold", .float);
        if (std.mem.eql(u8, name, "sppm")) {
            w.remove("imagewritefrequency", .integer);
            w.remove("numiterations", .integer);
        }
        if (w.find("lightsamplestrategy", .string)) |lss| {
            if (lss.strings.len >= 1 and std.mem.eql(u8, lss.strings[0], "spatial")) {
                lss.removed = true;
                st.indent(1);
                st.appendSlice("\"string lightsamplestrategy\" [ \"bvh\" ]\n");
            }
        }
        if (is_dl) {
            st.indent(1);
            st.appendSlice("\"integer maxdepth\" [ 1 ]\n");
        }
    }

    st.emitParamList(&w, false);
}

fn fmtOnCamera(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    st.indent(0);
    if (st.cfg.upgrade and std.mem.eql(u8, name, "environment")) {
        st.appendSlice("Camera \"spherical\" \"string mapping\" \"equirectangular\"\n");
    } else {
        st.appendSlice("Camera ");
        st.quoted(name);
        st.appendByte('\n');
    }
    if (st.cfg.upgrade and std.mem.eql(u8, name, "realistic")) {
        w.remove("simpleweighting", .bool);
    }

    st.emitParamList(&w, false);
}

fn fmtOnMakeNamedMedium(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    const out_name = if (st.cfg.upgrade and std.mem.eql(u8, name, "heterogeneous")) "uniformgrid" else name;
    st.indent(0);
    st.appendSlice("MakeNamedMedium ");
    st.quoted(out_name);
    st.appendByte('\n');
    st.emitParamList(&w, false);
}

fn fmtOnMediumInterface(user: ?*anyopaque, inside: []const u8, outside: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("MediumInterface ");
    st.quoted(inside);
    st.appendByte(' ');
    st.quoted(outside);
    st.appendByte('\n');
}

fn fmtOnWorldBegin(user: ?*anyopaque, _: FileLoc) void {
    const st = fmtState(user);
    st.appendSlice("\nWorldBegin\n\n");
}

fn fmtOnWorldEnd(_: ?*anyopaque, _: FileLoc) void {
    // Swallowed in --format / --upgrade (matching pbrt-v4)
}

fn fmtOnAttributeBegin(user: ?*anyopaque, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("AttributeBegin\n");
    st.indent_spaces += 4;
}

fn fmtOnAttributeEnd(user: ?*anyopaque, _: FileLoc) void {
    const st = fmtState(user);
    if (st.indent_spaces >= 4) st.indent_spaces -= 4;
    st.indent(0);
    st.appendSlice("AttributeEnd\n");
}

fn fmtOnAttribute(user: ?*anyopaque, target_name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    st.indent(0);
    st.appendSlice("Attribute ");
    st.quoted(target_name);
    if (w.items.len == 1) {
        st.appendByte(' ');
        st.emitParamList(&w, true);
    } else {
        st.appendByte('\n');
        st.emitParamList(&w, false);
    }
}

fn fmtOnReverseOrientation(user: ?*anyopaque, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("ReverseOrientation\n");
}

fn fmtOnTexture(
    user: ?*anyopaque,
    name: []const u8,
    tex_type: []const u8,
    texname: []const u8,
    pl: *const ParamList,
    _: FileLoc,
) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    var out_name = name;
    var renamed_buf: [256]u8 = undefined;
    if (st.cfg.upgrade) {
        if (st.defined_textures.get(name) != null) {
            const cnt = st.tex_rename_cnt;
            st.tex_rename_cnt += 1;
            const renamed = std.fmt.bufPrint(&renamed_buf, "{s}-renamed-{d}", .{ name, cnt }) catch name;
            st.defined_textures.put(st.allocator, name, renamed);
            out_name = st.defined_textures.get(name) orelse name;
        } else {
            st.defined_textures.put(st.allocator, name, name);
        }

        if (std.mem.eql(u8, texname, "scale")) {
            if (std.mem.eql(u8, tex_type, "float")) {
                w.rename("tex1", "tex");
                w.rename("tex2", "scale");
            } else {
                for (w.items) |*p| {
                    if (!std.mem.eql(u8, p.name, "tex1") and !std.mem.eql(u8, p.name, "tex2")) continue;
                    if (p.param_type == .rgb and p.floats.len >= 3 and
                        p.floats[0] == p.floats[1] and p.floats[1] == p.floats[2])
                    {
                        p.param_type = .float;
                        p.type_str = "float";
                        p.name = "scale";
                        p.floats = p.floats[0..1];
                    } else {
                        p.name = "tex";
                    }
                }
            }
        }
        w.renameTextures(st.allocator, &st.defined_textures);
    }

    const out_type = if (st.cfg.upgrade and std.mem.eql(u8, tex_type, "color")) "spectrum" else tex_type;
    st.indent(0);
    st.appendSlice("Texture ");
    st.quoted(out_name);
    st.appendByte(' ');
    st.quoted(out_type);
    st.appendByte(' ');
    st.quoted(texname);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        if (std.mem.eql(u8, texname, "imagemap")) {
            if (w.find("trilinear", .bool)) |tri| {
                if (tri.bools.len >= 1) {
                    const bv = tri.bools[0] != 0;
                    tri.removed = true;
                    st.indent(1);
                    st.appendSlice(if (bv) "\"string filter\" [ \"trilinear\" ]\n" else "\"string filter\" [ \"bilinear\" ]\n");
                }
            }
        }
        if (std.mem.eql(u8, texname, "imagemap") or std.mem.eql(u8, texname, "ptex")) {
            var handled_gamma = false;
            if (w.find("gamma", .float)) |gf| {
                if (gf.floats.len >= 1 and gf.floats[0] != 0.0) {
                    const g = gf.floats[0];
                    gf.removed = true;
                    st.indent(1);
                    st.appendSlice("\"string encoding\" [ \"gamma ");
                    st.appendFloat(g);
                    st.appendSlice("\" ]\n");
                    handled_gamma = true;
                }
            }
            if (!handled_gamma) {
                if (w.find("gamma", .bool)) |gb| {
                    if (gb.bools.len >= 1) {
                        const bv = gb.bools[0] != 0;
                        gb.removed = true;
                        st.indent(1);
                        st.appendSlice(if (bv) "\"string encoding\" [ \"sRGB\" ]\n" else "\"string encoding\" [ \"linear\" ]\n");
                    }
                }
            }
        }
    }

    st.emitParamList(&w, false);
}

fn fmtUpgradeMaterialCommon(
    io_name: *[]const u8,
    w: *FmtParamWork,
    extra: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
) void {
    const nm = io_name.*;
    var fbuf: [64]u8 = undefined;

    if (std.mem.eql(u8, nm, "glass") or std.mem.eql(u8, nm, "uber")) {
        if (w.find("index", .texture)) |itex| {
            if (itex.strings.len >= 1) {
                extra.appendSlice(allocator, "\"texture eta\" [ \"") catch {};
                extra.appendSlice(allocator, itex.strings[0]) catch {};
                extra.appendSlice(allocator, "\" ]\n") catch {};
                itex.removed = true;
            }
        } else if (w.find("index", .float)) |iflt| {
            if (iflt.floats.len >= 1) {
                extra.appendSlice(allocator, "\"float eta\" [ ") catch {};
                extra.appendSlice(allocator, formatFloatG9(&fbuf, @floatCast(iflt.floats[0]))) catch {};
                extra.appendSlice(allocator, " ]\n") catch {};
                iflt.removed = true;
            }
        }
    }

    w.rename("bumpmap", "displacement");

    if (std.mem.eql(u8, nm, "uber")) {
        io_name.* = "coateddiffuse";
        if (w.rgbIsConstant("Ks", 0.0)) {
            io_name.* = "diffuse";
            w.remove("eta", .float);
            w.remove("roughness", .float);
        }
        w.removeSpectrum("Ks");
        w.remove("Ks", .texture);
        w.removeSpectrum("Kr");
        w.remove("Kr", .texture);
        w.removeSpectrum("Kt");
        w.remove("Kt", .texture);
        w.rename("Kd", "reflectance");
        if (w.rgbIsConstant("opacity", 1.0)) {
            w.removeSpectrum("opacity");
        }
    } else if (std.mem.eql(u8, nm, "mix")) {
        if (w.find("amount", .rgb)) |amt| {
            if (amt.floats.len >= 3) {
                const avg = (amt.floats[0] + amt.floats[1] + amt.floats[2]) / 3.0;
                extra.appendSlice(allocator, "\"float amount\" [ ") catch {};
                extra.appendSlice(allocator, formatFloatG9(&fbuf, @floatCast(avg))) catch {};
                extra.appendSlice(allocator, " ]\n") catch {};
                w.removeSpectrum("amount");
            }
        }
        const m1 = w.find("namedmaterial1", .string);
        const m2 = w.find("namedmaterial2", .string);
        if (m1 != null and m2 != null and m1.?.strings.len >= 1 and m2.?.strings.len >= 1) {
            // Note: swapped order vs pbrt-v3!
            extra.appendSlice(allocator, "\"string materials\" [ \"") catch {};
            extra.appendSlice(allocator, m2.?.strings[0]) catch {};
            extra.appendSlice(allocator, "\" \"") catch {};
            extra.appendSlice(allocator, m1.?.strings[0]) catch {};
            extra.appendSlice(allocator, "\" ]\n") catch {};
            m1.?.removed = true;
            m2.?.removed = true;
        }
    } else if (std.mem.eql(u8, nm, "substrate")) {
        io_name.* = "coateddiffuse";
        w.removeSpectrum("Ks");
        w.rename("Kd", "reflectance");
    } else if (std.mem.eql(u8, nm, "glass")) {
        io_name.* = "dielectric";
        w.removeSpectrum("Kr");
        w.removeSpectrum("Kt");
    } else if (std.mem.eql(u8, nm, "plastic")) {
        io_name.* = "coateddiffuse";
        if (w.rgbIsConstant("Ks", 0.0)) {
            io_name.* = "diffuse";
            w.remove("roughness", .float);
            w.remove("eta", .float);
        }
        w.removeSpectrum("Ks");
        w.rename("Kd", "reflectance");
    } else if (std.mem.eql(u8, nm, "kdsubsurface")) {
        io_name.* = "subsurface";
        w.rename("Kd", "reflectance");
    } else if (std.mem.eql(u8, nm, "matte")) {
        io_name.* = "diffuse";
        w.rename("Kd", "reflectance");
        w.remove("sigma", .float);
        w.remove("sigma", .texture);
    } else if (std.mem.eql(u8, nm, "metal")) {
        io_name.* = "conductor";
        w.removeSpectrum("Kr");
    } else if (std.mem.eql(u8, nm, "translucent")) {
        io_name.* = "diffusetransmission";
        w.rename("Kd", "transmittance");
        w.removeSpectrum("reflect");
        w.removeSpectrum("transmit");
        w.removeSpectrum("Ks");
        w.remove("roughness", .float);
    } else if (std.mem.eql(u8, nm, "mirror")) {
        io_name.* = "conductor";
        extra.appendSlice(
            allocator,
            "\"float roughness\" [ 0 ]\n" ++
                "\"spectrum eta\" [ \"metal-Ag-eta\" ]\n" ++
                "\"spectrum k\" [ \"metal-Ag-k\" ]\n",
        ) catch {};
        w.removeSpectrum("Kr");
    } else if (std.mem.eql(u8, nm, "disney")) {
        io_name.* = "diffuse";
        w.rename("color", "reflectance");
    } else if (std.mem.eql(u8, nm, "hair")) {
        w.rename("color", "reflectance");
    } else if (nm.len == 0 or std.mem.eql(u8, nm, "none")) {
        io_name.* = "interface";
    }
}

fn fmtOnMaterial(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    var out_name = name;
    var extra: std.ArrayList(u8) = .empty;
    defer extra.deinit(st.allocator);
    if (st.cfg.upgrade) {
        w.renameTextures(st.allocator, &st.defined_textures);
        fmtUpgradeMaterialCommon(&out_name, &w, &extra, st.allocator);
    }

    st.indent(0);
    st.appendSlice("Material ");
    st.quoted(out_name);
    st.appendByte('\n');
    st.emitIndentedLines(extra.items, 1);
    st.emitParamList(&w, false);
}

fn fmtOnMakeNamedMaterial(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    var out_name = name;
    var renamed_buf: [256]u8 = undefined;
    var extra: std.ArrayList(u8) = .empty;
    defer extra.deinit(st.allocator);

    if (st.cfg.upgrade) {
        w.renameTextures(st.allocator, &st.defined_textures);
        if (st.defined_materials.get(name) != null) {
            const cnt = st.mat_rename_cnt;
            st.mat_rename_cnt += 1;
            const renamed = std.fmt.bufPrint(&renamed_buf, "{s}-renamed-{d}", .{ name, cnt }) catch name;
            st.defined_materials.put(st.allocator, name, renamed);
            out_name = st.defined_materials.get(name) orelse name;
        } else {
            st.defined_materials.put(st.allocator, name, name);
        }
        var mat_type: []const u8 = "";
        if (w.find("type", .string)) |tp| {
            if (tp.strings.len >= 1) mat_type = tp.strings[0];
            tp.removed = true;
        }
        fmtUpgradeMaterialCommon(&mat_type, &w, &extra, st.allocator);
        st.indent(0);
        st.appendSlice("MakeNamedMaterial ");
        st.quoted(out_name);
        st.appendByte('\n');
        st.indent(1);
        st.appendSlice("\"string type\" [ ");
        st.quoted(mat_type);
        st.appendSlice(" ]\n");
        st.emitIndentedLines(extra.items, 1);
    } else {
        st.indent(0);
        st.appendSlice("MakeNamedMaterial ");
        st.quoted(out_name);
        st.appendByte('\n');
    }

    st.emitParamList(&w, false);
}

fn fmtOnNamedMaterial(user: ?*anyopaque, name: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    var out_name = name;
    if (st.cfg.upgrade) {
        if (st.defined_materials.get(name)) |mapped| out_name = mapped;
    }
    st.indent(0);
    st.appendSlice("NamedMaterial ");
    st.quoted(out_name);
    st.appendByte('\n');
}

fn fmtOnLightSource(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    st.indent(0);
    st.appendSlice("LightSource ");
    st.quoted(name);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        var total_scale: Float = 1.0;
        _ = w.upgradeRgbToScale("scale", &total_scale);
        w.remove("samples", .integer);

        const mp = w.find("mapname", .string);
        if (mp != null and mp.?.strings.len >= 1) {
            if (std.mem.eql(u8, name, "infinite")) {
                _ = w.upgradeRgbToScale("L", &total_scale);
            } else if (std.mem.eql(u8, name, "projection")) {
                _ = w.upgradeRgbToScale("I", &total_scale);
            }
        }

        total_scale *= w.upgradeBlackbody("I");
        total_scale *= w.upgradeBlackbody("L");

        if (mp) |m| {
            if (m.strings.len >= 1) {
                const fn_s = m.strings[0];
                m.removed = true;
                st.indent(1);
                st.appendSlice("\"string filename\" [ ");
                st.quoted(fn_s);
                st.appendSlice(" ]\n");
            }
        }

        if (total_scale != 1.0) {
            if (w.find("scale", .float)) |sc| {
                if (sc.floats.len >= 1) {
                    total_scale *= sc.floats[0];
                    sc.removed = true;
                }
            }
            st.indent(1);
            st.appendSlice("\"float scale\" [ ");
            st.appendFloat(total_scale);
            st.appendSlice(" ]\n");
        }
    }

    st.emitParamList(&w, false);
}

fn fmtOnAreaLightSource(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    const out_name = if (st.cfg.upgrade and std.mem.eql(u8, name, "area")) "diffuse" else name;
    st.indent(0);
    st.appendSlice("AreaLightSource ");
    st.quoted(out_name);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        var total_scale: Float = 1.0;
        _ = w.upgradeRgbToScale("scale", &total_scale);
        total_scale *= w.upgradeBlackbody("L");
        w.remove("nsamples", .integer);
        if (total_scale != 1.0) {
            if (w.find("scale", .float)) |sc| {
                if (sc.floats.len >= 1) {
                    total_scale *= sc.floats[0];
                    sc.removed = true;
                }
            }
            st.indent(1);
            st.appendSlice("\"float scale\" [ ");
            st.appendFloat(total_scale);
            st.appendSlice(" ]\n");
        }
    }

    st.emitParamList(&w, false);
}

fn fmtOnShape(user: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
    const st = fmtState(user);
    var stack_p: [16]FmtParam = undefined;
    var w = FmtParamWork.init(st.allocator, &stack_p, pl, st.cfg.upgrade);
    defer w.deinit(st.allocator);

    // --toply: convert inline trianglemesh -> binary .ply + Shape "plymesh"
    if (st.cfg.to_ply and std.mem.eql(u8, name, "trianglemesh")) {
        const min_idx: usize = if (st.cfg.ply_min_indices > 0) st.cfg.ply_min_indices else 500;
        const idx_opt = pl.getInts("indices");
        const pts_opt = pl.getPoint3s("P");

        if (idx_opt != null and pts_opt != null) {
            const idx_s = idx_opt.?;
            const pts_s = pts_opt.?;
            var can_ply = (idx_s.len >= min_idx and idx_s.len >= 3 and (idx_s.len % 3) == 0 and pts_s.len > 0);
            if (can_ply) {
                for (idx_s) |v| {
                    if (v < 0 or @as(usize, @intCast(v)) >= pts_s.len) {
                        can_ply = false;
                        break;
                    }
                }
            }

            if (can_ply) {
                const nrm_opt = pl.getNormal3s("N");
                const uv_p2_opt = pl.getPoint2s("uv") orelse pl.getPoint2s("st");
                var uv_floats: ?[]Float = null;
                if (uv_p2_opt) |uv2| {
                    if (uv2.len == pts_s.len) {
                        const raw: [*]const Float = @ptrCast(uv2.ptr);
                        uv_floats = @constCast(raw[0 .. pts_s.len * 2]);
                    }
                } else {
                    const uv_f = pl.getFloats("uv") orelse pl.getFloats("st");
                    if (uv_f) |uf| {
                        if (uf.len == pts_s.len * 2) {
                            uv_floats = @constCast(uf);
                        }
                    }
                }
                const fi_opt = pl.getInts("faceIndices");
                const n_tris = idx_s.len / 3;

                const p_raw: [*]const Float = @ptrCast(pts_s.ptr);
                var n_floats: ?[]Float = null;
                if (nrm_opt) |nrm| {
                    if (nrm.len == pts_s.len) {
                        const n_raw: [*]const Float = @ptrCast(nrm.ptr);
                        n_floats = @constCast(n_raw[0 .. pts_s.len * 3]);
                    }
                }
                var tfi: ?[]i32 = null;
                if (fi_opt) |fi| {
                    if (fi.len == n_tris) tfi = @constCast(fi);
                }

                const mesh = ctypes.TriQuadMesh{
                    .p = @constCast(p_raw[0 .. pts_s.len * 3]),
                    .n = n_floats,
                    .uv = uv_floats,
                    .n_verts = @intCast(pts_s.len),
                    .tri_indices = @constCast(idx_s),
                    .n_tris = @intCast(n_tris),
                    .quad_indices = &.{},
                    .n_quads = 0,
                    .tri_face_indices = tfi,
                    .quad_face_indices = null,
                };

                st.ply_count += 1;
                var rel_buf: [128]u8 = undefined;
                const rel_name = std.fmt.bufPrint(&rel_buf, "{s}_{d:0>5}.ply", .{ st.ply_prefix, st.ply_count }) catch "mesh.ply";
                const full_path = std.fs.path.join(st.allocator, &.{ st.ply_dir, rel_name }) catch {
                    if (st.target_ptr) |tp| tp.setAbort("{s}: out of memory writing PLY file", .{rel_name});
                    return;
                };
                defer st.allocator.free(full_path);

                ply.writeFile(st.allocator, full_path, &mesh) catch {
                    if (st.target_ptr) |tp| tp.setAbort("{s}: unable to write PLY file", .{rel_name});
                    return;
                };

                w.remove("indices", .integer);
                w.remove("P", .point3);
                w.remove("N", .normal3);
                w.remove("S", .vector3);
                w.remove("uv", .point2);
                w.remove("st", .point2);
                w.remove("uv", .float);
                w.remove("st", .float);
                w.remove("faceIndices", .integer);

                st.indent(0);
                st.appendSlice("Shape \"plymesh\" \"string filename\" ");
                st.quoted(rel_name);
                st.appendByte('\n');
                st.emitParamList(&w, false);
                return;
            }
        }
    }

    st.indent(0);
    st.appendSlice("Shape ");
    st.quoted(name);
    st.appendByte('\n');

    if (st.cfg.upgrade) {
        if (std.mem.eql(u8, name, "trianglemesh")) {
            const idx = w.find("indices", .integer);
            const pts = w.find("P", .point3);
            if (idx != null and pts != null and idx.?.ints.len == 3 and pts.?.floats.len == 9 and
                idx.?.ints[0] == 0 and idx.?.ints[1] == 1 and idx.?.ints[2] == 2)
            {
                idx.?.removed = true;
            }
            // Upgrade "point2 st", "float uv", "float st" -> "point2 uv"
            if (w.find("st", .point2)) |st_p2| {
                st_p2.name = "uv";
            } else {
                const uv_f = w.find("uv", .float) orelse w.find("st", .float);
                if (uv_f) |uf| {
                    uf.param_type = .point2;
                    uf.type_str = "point2";
                    uf.name = "uv";
                }
            }
        }
        if (std.mem.eql(u8, name, "bilinearmesh")) {
            const idx = w.find("indices", .integer);
            const pts = w.find("P", .point3);
            if (idx != null and pts != null and idx.?.ints.len == 4 and pts.?.floats.len == 12 and
                idx.?.ints[0] == 0 and idx.?.ints[1] == 1 and
                idx.?.ints[2] == 2 and idx.?.ints[3] == 3)
            {
                idx.?.removed = true;
            }
        }
        if (std.mem.eql(u8, name, "loopsubdiv")) {
            if (w.find("nlevels", .integer)) |nl| nl.name = "levels";
        }
        if (std.mem.eql(u8, name, "trianglemesh") or std.mem.eql(u8, name, "plymesh")) {
            w.remove("discarddegenerateUVs", .bool);
            w.remove("shadowalpha", .texture);
        }
        w.rename("Kd", "reflectance");
    }

    st.emitParamList(&w, false);
}

fn fmtOnObjectBegin(user: ?*anyopaque, name: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    var out_name = name;
    var renamed_buf: [256]u8 = undefined;
    if (st.cfg.upgrade) {
        if (st.defined_objects.get(name) != null) {
            const cnt = st.obj_rename_cnt;
            st.obj_rename_cnt += 1;
            const renamed = std.fmt.bufPrint(&renamed_buf, "{s}-renamed-{d}", .{ name, cnt }) catch name;
            st.defined_objects.put(st.allocator, name, renamed);
            out_name = st.defined_objects.get(name) orelse name;
        } else {
            st.defined_objects.put(st.allocator, name, name);
        }
    }
    st.indent(0);
    st.appendSlice("ObjectBegin ");
    st.quoted(out_name);
    st.appendByte('\n');
}

fn fmtOnObjectEnd(user: ?*anyopaque, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("ObjectEnd\n");
}

fn fmtOnObjectInstance(user: ?*anyopaque, name: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    var out_name = name;
    if (st.cfg.upgrade) {
        if (st.defined_objects.get(name)) |mapped| out_name = mapped;
    }
    st.indent(0);
    st.appendSlice("ObjectInstance ");
    st.quoted(out_name);
    st.appendByte('\n');
}

fn fmtOnInclude(user: ?*anyopaque, raw_fn: []const u8, _: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Include ");
    st.quoted(raw_fn);
    st.appendByte('\n');
}

fn fmtOnImport(user: ?*anyopaque, raw_fn: []const u8, _: []const u8, _: FileLoc) void {
    const st = fmtState(user);
    st.indent(0);
    st.appendSlice("Import ");
    st.quoted(raw_fn);
    st.appendByte('\n');
}

fn fmtOnEndOfFiles(user: ?*anyopaque) void {
    const st = fmtState(user);
    st.flush();
}

// ============================================================================
// 9. Unit Tests (Comprehensive #556, ISS-33, Directives, Gzip, Format/Upgrade/ToPly)
// ============================================================================

const TestCountStats = struct {
    directives: u64 = 0,
    shapes: u64 = 0,
    materials: u64 = 0,
    textures: u64 = 0,
    lights: u64 = 0,
    area_lights: u64 = 0,
    media: u64 = 0,
    transforms: u64 = 0,
    attr_begins: u64 = 0,
    attr_ends: u64 = 0,
    obj_begins: u64 = 0,
    obj_ends: u64 = 0,
    obj_instances: u64 = 0,
    world_begins: u64 = 0,
    end_of_files: u64 = 0,
    total_params: u64 = 0,
    total_vertices: u64 = 0,

    fn makeTarget(self: *TestCountStats) ParserTarget {
        const S = struct {
            fn st(u: ?*anyopaque) *TestCountStats {
                return @ptrCast(@alignCast(u.?));
            }
            fn onOpt(u: ?*anyopaque, _: []const u8, _: []const u8, _: FileLoc) void {
                st(u).directives += 1;
            }
            fn onCs(u: ?*anyopaque, _: []const u8, _: FileLoc) void {
                st(u).directives += 1;
            }
            fn onPl(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.total_params += pl.params.len;
            }
            fn onWb(u: ?*anyopaque, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.world_begins += 1;
            }
            fn onXf0(u: ?*anyopaque, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onXf2(u: ?*anyopaque, _: Float, _: Float, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onXf3(u: ?*anyopaque, _: Float, _: Float, _: Float, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onXf4(u: ?*anyopaque, _: Float, _: Float, _: Float, _: Float, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onXf9(u: ?*anyopaque, _: Float, _: Float, _: Float, _: Float, _: Float, _: Float, _: Float, _: Float, _: Float, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onXf16(u: ?*anyopaque, _: *const [16]Float, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onXfs(u: ?*anyopaque, _: []const u8, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onAxf(u: ?*anyopaque, _: ActiveTransform, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.transforms += 1;
            }
            fn onAb(u: ?*anyopaque, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.attr_begins += 1;
            }
            fn onAe(u: ?*anyopaque, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.attr_ends += 1;
            }
            fn onRev(u: ?*anyopaque, _: FileLoc) void {
                st(u).directives += 1;
            }
            fn onTex(u: ?*anyopaque, _: []const u8, _: []const u8, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.textures += 1;
                s.total_params += pl.params.len;
            }
            fn onMat(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.materials += 1;
                s.total_params += pl.params.len;
            }
            fn onNmat(u: ?*anyopaque, _: []const u8, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.materials += 1;
            }
            fn onMed(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.media += 1;
                s.total_params += pl.params.len;
            }
            fn onMedIf(u: ?*anyopaque, _: []const u8, _: []const u8, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.media += 1;
            }
            fn onLight(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.lights += 1;
                s.total_params += pl.params.len;
            }
            fn onAlight(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.area_lights += 1;
                s.total_params += pl.params.len;
            }
            fn onShape(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.shapes += 1;
                s.total_params += pl.params.len;
                if (pl.getPoint3s("P")) |pts| s.total_vertices += pts.len;
            }
            fn onOb(u: ?*anyopaque, _: []const u8, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.obj_begins += 1;
            }
            fn onOe(u: ?*anyopaque, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.obj_ends += 1;
            }
            fn onOi(u: ?*anyopaque, _: []const u8, _: FileLoc) void {
                const s = st(u);
                s.directives += 1;
                s.obj_instances += 1;
            }
            fn onEof(u: ?*anyopaque) void {
                st(u).end_of_files += 1;
            }
        };
        return .{
            .user = self,
            .on_option = S.onOpt,
            .on_color_space = S.onCs,
            .on_film = S.onPl,
            .on_camera = S.onPl,
            .on_sampler = S.onPl,
            .on_integrator = S.onPl,
            .on_pixel_filter = S.onPl,
            .on_accelerator = S.onPl,
            .on_world_begin = S.onWb,
            .on_identity = S.onXf0,
            .on_translate = S.onXf3,
            .on_scale = S.onXf3,
            .on_rotate = S.onXf4,
            .on_look_at = S.onXf9,
            .on_coordinate_system = S.onXfs,
            .on_coord_sys_transform = S.onXfs,
            .on_transform = S.onXf16,
            .on_concat_transform = S.onXf16,
            .on_transform_times = S.onXf2,
            .on_active_transform = S.onAxf,
            .on_attribute_begin = S.onAb,
            .on_attribute_end = S.onAe,
            .on_attribute = S.onPl,
            .on_reverse_orientation = S.onRev,
            .on_texture = S.onTex,
            .on_material = S.onMat,
            .on_make_named_material = S.onMat,
            .on_named_material = S.onNmat,
            .on_make_named_medium = S.onMed,
            .on_medium_interface = S.onMedIf,
            .on_light_source = S.onLight,
            .on_area_light_source = S.onAlight,
            .on_shape = S.onShape,
            .on_object_begin = S.onOb,
            .on_object_end = S.onOe,
            .on_object_instance = S.onOi,
            .on_end_of_files = S.onEof,
        };
    }
};

test "formatFloatG9 matches printf %.9g" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("0", formatFloatG9(&buf, 0.0));
    try t.expectEqualStrings("-0", formatFloatG9(&buf, -0.0));
    try t.expectEqualStrings("200", formatFloatG9(&buf, 200.0));
    try t.expectEqualStrings("1.5", formatFloatG9(&buf, 1.5));
    try t.expectEqualStrings("0.75", formatFloatG9(&buf, 0.75));
    try t.expectEqualStrings("0.0001", formatFloatG9(&buf, 0.0001));
    try t.expectEqualStrings("1e-05", formatFloatG9(&buf, 0.00001));
    try t.expectEqualStrings("1e+09", formatFloatG9(&buf, 1e9));
    try t.expectEqualStrings("-123456789", formatFloatG9(&buf, -123456789.0));
    try t.expectEqualStrings("nan", formatFloatG9(&buf, std.math.nan(f64)));
    try t.expectEqualStrings("inf", formatFloatG9(&buf, std.math.inf(f64)));
    try t.expectEqualStrings("-inf", formatFloatG9(&buf, -std.math.inf(f64)));
}

test "parser INT_MIN, FP64 precision, and strict #556 rejections" {
    const t = std.testing;
    const alloc = t.allocator;

    // INT_MIN + float precision capture
    const Cap = struct {
        ints: [8]i32 = @splat(0),
        n_ints: usize = 0,
        floats: [8]Float = @splat(0),
        n_floats: usize = 0,

        fn onInt(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            if (pl.getInts("vals")) |iv| {
                c.n_ints = @min(iv.len, 8);
                @memcpy(c.ints[0..c.n_ints], iv[0..c.n_ints]);
            }
            if (pl.getFloats("fvals")) |fv| {
                c.n_floats = @min(fv.len, 8);
                @memcpy(c.floats[0..c.n_floats], fv[0..c.n_floats]);
            }
        }
    };

    var cap = Cap{};
    var target = ParserTarget{ .user = &cap, .on_integrator = Cap.onInt };
    var err: ParseError = .{};
    const scene =
        "Integrator \"path\" \"integer vals\" [ -2147483648 2147483647 0 -1 ] " ++
        "\"float fvals\" [ 10000000000 -0.000007 1.000000123456 ]";
    try t.expect(parseString(alloc, scene, "intmin.pbrt", &target, &err));
    try t.expect(!err.has_error);
    try t.expectEqual(@as(usize, 4), cap.n_ints);
    try t.expectEqual(std.math.minInt(i32), cap.ints[0]);
    try t.expectEqual(std.math.maxInt(i32), cap.ints[1]);
    try t.expectEqual(@as(i32, 0), cap.ints[2]);
    try t.expectEqual(@as(i32, -1), cap.ints[3]);
    try t.expectEqual(@as(usize, 3), cap.n_floats);
    try t.expectApproxEqAbs(@as(Float, 1e10), cap.floats[0], 1e3);
    try t.expectApproxEqAbs(@as(Float, -7e-6), cap.floats[1], 1e-10);
    if (types.float_as_double) {
        try t.expectApproxEqAbs(@as(f64, 1.000000123456), cap.floats[2], 1e-12);
        try t.expect(cap.floats[2] != @as(f64, @as(f32, 1.000000123456)));
    }

    // Strict #556 type-mismatch & syntax rejections
    const bad_scenes = [_][]const u8{
        "Integrator \"path\" \"integer x\" [ 1.5 ]",
        "Integrator \"path\" \"integer x\" [ 2147483648 ]",
        "Integrator \"path\" \"integer x\" [ -2147483649 ]",
        "Integrator \"path\" \"integer x\" [ - ]",
        "Integrator \"path\" \"integer x\" [ + ]",
        "Integrator \"path\" \"integer x\" [ \"123\" ]",
        "Integrator \"path\" \"integer x\" 1.5",
        "Integrator \"path\" \"float x\" [ \"abc\" ]",
        "Integrator \"path\" \"float x\" [ + ]",
        "Integrator \"path\" \"float x\" [ - ]",
        "Integrator \"path\" \"float x\" [ . ]",
        "Integrator \"path\" \"float x\" [ +. ]",
        "Integrator \"path\" \"float x\" [ -. ]",
        "Integrator \"path\" \"float x\" [ 1e ]",
        "Integrator \"path\" \"float x\" [ 1e+ ]",
        "Integrator \"path\" \"float x\" [ true ]",
        "Integrator \"path\" \"float x\" -",
        "Integrator \"path\" \"bool x\" [ 1 ]",
        "Integrator \"path\" \"bool x\" [ 0 ]",
        "Integrator \"path\" \"bool x\" [ \"true\" ]",
        "Integrator \"path\" \"bool x\" 1",
        "Integrator \"path\" \"string x\" [ 123 ]",
        "Integrator \"path\" \"string x\" true",
        "Integrator \"path\" \"texture x\" [ 42 ]",
        "Integrator \"path\" \"spectrum x\" [ 400 \"foo\" ]",
        "Integrator \"path\" \"spectrum x\" [ \"metal-Cu-eta\" 500 ]",
        "Integrator \"path\" \"bogustype x\" [ 1 ]",
        "Integrator \"path\" \"float x\" [ ]",
        "Integrator \"path\" \"float\" [ 1 ]",
        "Translate + 0 0",
        "Translate 1e+ 0 0",
        "Scale 1 - 1",
        "Transform [ 1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 ]",
        "UnknownDirective \"foo\"",
        "WorldBegin\nWorldEnd\n",
    };

    for (bad_scenes) |bad| {
        var stats = TestCountStats{};
        var bt = stats.makeTarget();
        err.reset();
        try t.expect(!parseString(alloc, bad, "bad.pbrt", &bt, &err));
        try t.expect(err.has_error);
    }

    // Legacy v3 quoted bool and WorldEnd ARE allowed in upgrade_mode
    var stats = TestCountStats{};
    var ut = stats.makeTarget();
    ut.upgrade_mode = true;
    err.reset();
    try t.expect(parseString(alloc, "Integrator \"path\" \"bool regularize\" [ \"true\" ] WorldEnd", "v3.pbrt", &ut, &err));
    try t.expect(!err.has_error);
}

test "all directives, reverse-scan ParamList, spectrum kinds, and unused tracking" {
    const t = std.testing;
    const alloc = t.allocator;

    const Check = struct {
        checked_material: bool = false,
        checked_shape: bool = false,
        checked_med1: bool = false,
        checked_med2: bool = false,
        active_xforms: [3]ActiveTransform = @splat(.all),
        n_active: usize = 0,
        ok: bool = true,

        fn onMat(u: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            if (!std.mem.eql(u8, name, "coatedconductor")) c.ok = false;

            // Later declaration shadows earlier!
            if (@abs(pl.getOneFloat("roughness", -1.0) - 0.25) > 1e-6) c.ok = false;
            if (pl.getOneInt("maxdepth", -1) != 12) c.ok = false;
            if (pl.getOneBool("remaproughness", false) != true) c.ok = false;
            if (!std.mem.eql(u8, pl.getOneString("label", ""), "car")) c.ok = false;

            const p2 = pl.getOnePoint2("p2", Vec2.init(0, 0));
            if (@abs(p2.x - 1.0) > 1e-6 or @abs(p2.y - 2.0) > 1e-6) c.ok = false;
            const v2 = pl.getOneVector2("v2", Vec2.init(0, 0));
            if (@abs(v2.x - 3.0) > 1e-6 or @abs(v2.y - 4.0) > 1e-6) c.ok = false;
            const p3 = pl.getOnePoint3("p3", Vec3.zero());
            if (@abs(p3.z - 7.0) > 1e-6) c.ok = false;
            const v3 = pl.getOneVector3("v3", Vec3.zero());
            if (@abs(v3.y - 9.0) > 1e-6) c.ok = false;
            const n3 = pl.getOneNormal3("n3", Vec3.zero());
            if (@abs(n3.x) > 1e-6 or @abs(n3.z - 1.0) > 1e-6) c.ok = false;

            const rgb = pl.getOneRgb("albedo", Vec3.zero());
            if (!rgb.found or @abs(rgb.value.x - 0.8) > 1e-6 or @abs(rgb.value.y - 0.2) > 1e-6) c.ok = false;

            // All 6 SpectrumKind discriminators
            if (pl.findSpectrum("albedo")) |sp| {
                if (sp.kind != .rgb) c.ok = false;
            } else c.ok = false;

            if (pl.findSpectrum("bb")) |sp| {
                if (sp.kind != .blackbody or @abs(sp.param.floats()[0] - 6500.0) > 1e-4) c.ok = false;
            } else c.ok = false;

            if (pl.findSpectrum("pairs")) |sp| {
                if (sp.kind != .inline_pairs or sp.param.elemCount() != 4) c.ok = false;
            } else c.ok = false;

            if (pl.findSpectrum("eta")) |sp| {
                if (sp.kind != .named or !std.mem.eql(u8, sp.param.strings()[0], "metal-Cu-eta")) c.ok = false;
            } else c.ok = false;

            if (pl.findSpectrum("spdfile")) |sp| {
                if (sp.kind != .filename or !std.mem.eql(u8, sp.param.strings()[0], "spds/gold.spd")) c.ok = false;
            } else c.ok = false;

            if (pl.findSpectrum("texcol")) |sp| {
                if (sp.kind != .texture or !std.mem.eql(u8, sp.param.strings()[0], "wood_tex")) c.ok = false;
            } else c.ok = false;
            const tex = pl.getTexture("texcol") orelse "";
            if (!std.mem.eql(u8, tex, "wood_tex")) c.ok = false;

            // Earlier shadowed "roughness" must NOT be flagged unused, only "extra_unused"
            const unused = pl.firstUnused();
            if (unused == null or !std.mem.eql(u8, unused.?.name, "extra_unused")) c.ok = false;

            c.checked_material = true;
        }

        fn onShape(u: ?*anyopaque, name: []const u8, pl: *const ParamList, _: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            if (!std.mem.eql(u8, name, "trianglemesh")) c.ok = false;
            const pts = pl.getPoint3s("P") orelse {
                c.ok = false;
                return;
            };
            const nrm = pl.getNormal3s("N") orelse {
                c.ok = false;
                return;
            };
            const uv = pl.getPoint2s("uv") orelse {
                c.ok = false;
                return;
            };
            const sv = pl.getVector3s("S") orelse {
                c.ok = false;
                return;
            };
            const idx = pl.getInts("indices") orelse {
                c.ok = false;
                return;
            };
            const flags = pl.getBools("flags") orelse {
                c.ok = false;
                return;
            };
            const tags = pl.getStrings("tags") orelse {
                c.ok = false;
                return;
            };
            if (pts.len != 3 or nrm.len != 3 or uv.len != 3 or sv.len != 3 or idx.len != 3) c.ok = false;
            if (flags.len != 2 or flags[0] != 1 or flags[1] != 0) c.ok = false;
            if (tags.len != 2 or !std.mem.eql(u8, tags[0], "a") or !std.mem.eql(u8, tags[1], "b")) c.ok = false;
            if (@abs(pts[2].y - 1.0) > 1e-6 or @abs(uv[1].x - 1.0) > 1e-6) c.ok = false;
            c.checked_shape = true;
        }

        fn onMedIf(u: ?*anyopaque, in_m: []const u8, out_m: []const u8, _: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            if (std.mem.eql(u8, in_m, "fog") and std.mem.eql(u8, out_m, "fog")) c.checked_med1 = true;
            if (std.mem.eql(u8, in_m, "water") and std.mem.eql(u8, out_m, "air")) c.checked_med2 = true;
        }

        fn onAxf(u: ?*anyopaque, mode: ActiveTransform, _: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            if (c.n_active < 3) {
                c.active_xforms[c.n_active] = mode;
                c.n_active += 1;
            }
        }
    };

    const scene =
        \\Option "disablepixeljitter" true
        \\ColorSpace "srgb"
        \\PixelFilter "gaussian" "float xradius" 1.5
        \\Film "rgb" "integer xresolution" 640 "integer yresolution" 480
        \\Sampler "zsobol" "integer pixelsamples" 16
        \\Integrator "volpath" "integer maxdepth" 8
        \\Accelerator "bvh"
        \\TransformTimes 0 1
        \\ActiveTransform StartTime
        \\Identity
        \\Translate 1 2 3
        \\ActiveTransform EndTime
        \\Scale 2 2 2
        \\Rotate 45 0 1 0
        \\ActiveTransform All
        \\LookAt 0 1 5  0 0 0  0 1 0
        \\CoordinateSystem "cam"
        \\CoordSysTransform "cam"
        \\Transform [ 1 0 0 0  0 1 0 0  0 0 1 0  0 0 0 1 ]
        \\ConcatTransform [ 1 0 0 0  0 1 0 0  0 0 1 0  0 0 0 1 ]
        \\Camera "perspective" "float fov" 45
        \\WorldBegin
        \\MakeNamedMedium "fog" "string type" "homogeneous" "rgb sigma_s" [ 0.1 0.1 0.1 ]
        \\AttributeBegin
        \\  Attribute "shape" "float alpha" 0.5
        \\  ReverseOrientation
        \\  MediumInterface "fog"
        \\  MediumInterface "water" "air"
        \\  Texture "wood_tex" "spectrum" "constant" "rgb value" [ 0.5 0.3 0.1 ]
        \\  MakeNamedMaterial "m1" "string type" "diffuse"
        \\  NamedMaterial "m1"
        \\  Material "coatedconductor"
        \\    "float roughness" 0.9
        \\    "float roughness" 0.25
        \\    "integer maxdepth" 12
        \\    "bool remaproughness" true
        \\    "string label" "car"
        \\    "point2 p2" [ 1 2 ]
        \\    "vector2 v2" [ 3 4 ]
        \\    "point3 p3" [ 5 6 7 ]
        \\    "vector3 v3" [ 8 9 10 ]
        \\    "normal n3" [ 0 0 1 ]
        \\    "rgb albedo" [ 0.8 0.2 0.1 ]
        \\    "blackbody bb" [ 6500 ]
        \\    "spectrum pairs" [ 400 0.5 700 0.9 ]
        \\    "spectrum eta" [ "metal-Cu-eta" ]
        \\    "spectrum spdfile" "spds/gold.spd"
        \\    "texture texcol" "wood_tex"
        \\    "float extra_unused" 1.0
        \\  LightSource "distant" "point3 from" [ 0 10 0 ] "point3 to" [ 0 0 0 ]
        \\  AreaLightSource "diffuse" "rgb L" [ 10 10 10 ]
        \\  ObjectBegin "tri"
        \\    Shape "trianglemesh"
        \\      "point3 P" [ 0 0 0  1 0 0  0 1 0 ]
        \\      "normal N" [ 0 0 1  0 0 1  0 0 1 ]
        \\      "point2 uv" [ 0 0  1 0  0 1 ]
        \\      "vector3 S" [ 1 0 0  1 0 0  1 0 0 ]
        \\      "integer indices" [ 0 1 2 ]
        \\      "bool flags" [ true false ]
        \\      "string tags" [ "a" "b" ]
        \\  ObjectEnd
        \\  ObjectInstance "tri"
        \\AttributeEnd
        \\
    ;

    var chk = Check{};
    var target = ParserTarget{
        .user = &chk,
        .on_material = Check.onMat,
        .on_shape = Check.onShape,
        .on_medium_interface = Check.onMedIf,
        .on_active_transform = Check.onAxf,
    };
    var err: ParseError = .{};
    try t.expect(parseString(alloc, scene, "all.pbrt", &target, &err));
    try t.expect(!err.has_error);
    try t.expect(chk.ok);
    try t.expect(chk.checked_material);
    try t.expect(chk.checked_shape);
    try t.expect(chk.checked_med1);
    try t.expect(chk.checked_med2);
    try t.expectEqual(@as(usize, 3), chk.n_active);
    try t.expectEqual(ActiveTransform.start_time, chk.active_xforms[0]);
    try t.expectEqual(ActiveTransform.end_time, chk.active_xforms[1]);
    try t.expectEqual(ActiveTransform.all, chk.active_xforms[2]);
}

test "format and upgrade v3->v4 round-trip" {
    const t = std.testing;
    const alloc = t.allocator;
    var err: ParseError = .{};

    // 1. --format round-trip
    const fmt_in =
        \\# header comment
        \\LookAt 0 1 5 0 0 0 0 1 0
        \\Camera "perspective" "float fov" [ 45 ]
        \\WorldBegin
        \\AttributeBegin
        \\  Material "diffuse" "rgb reflectance" [ 0.5 0.5 0.5 ]
        \\  Shape "sphere" "float radius" 1.25
        \\AttributeEnd
        \\
    ;
    var fmt = try FormatTarget.init(alloc, .{ .capture_to_buf = true });
    defer fmt.deinit();
    var ft: ParserTarget = undefined;
    fmt.attach(&ft);
    try t.expect(parseString(alloc, fmt_in, "fmt.pbrt", &ft, &err));

    const formatted = fmt.output();
    try t.expect(formatted.len > 0);
    try t.expect(std.mem.indexOf(u8, formatted, "# header comment") != null);
    try t.expect(std.mem.indexOf(u8, formatted, "Shape \"sphere\"") != null);

    var stats1 = TestCountStats{};
    var stats2 = TestCountStats{};
    var ct1 = stats1.makeTarget();
    var ct2 = stats2.makeTarget();
    try t.expect(parseString(alloc, fmt_in, "in.pbrt", &ct1, &err));
    try t.expect(parseString(alloc, formatted, "out.pbrt", &ct2, &err));
    try t.expectEqual(stats1.directives, stats2.directives);
    try t.expectEqual(stats1.shapes, stats2.shapes);

    // 2. --upgrade (v3 -> v4) and strict v4 re-parse
    const v3_in =
        \\Film "image" "float scale" [ 2.0 ] "float maxsampleluminance" [ 10 ] "integer xresolution" [ 320 ]
        \\PixelFilter "gaussian" "float xwidth" [ 2 ] "float alpha" [ 2 ]
        \\Sampler "lowdiscrepancy" "integer pixelsamples" [ 64 ]
        \\Integrator "directlighting" "float rrthreshold" [ 1 ]
        \\Camera "perspective" "float fov" [ 40 ]
        \\WorldBegin
        \\TransformBegin
        \\  Texture "t1" "color" "imagemap" "string filename" "a.png" "bool trilinear" "true"
        \\  Material "matte" "color Kd" [ 0.5 0.5 0.5 ] "float sigma" [ 10 ]
        \\  Material "glass" "float index" [ 1.5 ]
        \\  AreaLightSource "area" "blackbody L" [ 6500 2.0 ] "integer nsamples" [ 4 ]
        \\  Shape "trianglemesh" "point P" [ 0 0 0 1 0 0 0 1 0 ] "float uv" [ 0 0 1 0 0 1 ] "integer indices" [ 0 1 2 ]
        \\TransformEnd
        \\WorldEnd
        \\
    ;
    var ufmt = try FormatTarget.init(alloc, .{ .upgrade = true, .capture_to_buf = true });
    defer ufmt.deinit();
    var uft: ParserTarget = undefined;
    ufmt.attach(&uft);
    err.reset();
    try t.expect(parseString(alloc, v3_in, "v3.pbrt", &uft, &err));

    const upgraded = ufmt.output();
    try t.expect(std.mem.indexOf(u8, upgraded, "Film \"rgb\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "\"float iso\" [ 200 ]") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "Sampler \"paddedsobol\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "Integrator \"path\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "AttributeBegin") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "Material \"diffuse\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "\"rgb reflectance\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "Material \"dielectric\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "\"float eta\" [ 1.5 ]") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "AreaLightSource \"diffuse\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "\"point3 P\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "\"point2 uv\"") != null);
    try t.expect(std.mem.indexOf(u8, upgraded, "WorldEnd") == null);

    // Must re-parse cleanly in STRICT v4 mode!
    var stats3 = TestCountStats{};
    var ct3 = stats3.makeTarget();
    err.reset();
    try t.expect(parseString(alloc, upgraded, "v4_upgraded.pbrt", &ct3, &err));
    try t.expect(!err.has_error);
    try t.expectEqual(@as(u64, 1), stats3.shapes);

    // 3. --upgrade duplicate renames, mix material swap, mirror, uber, and LightSource upgrades
    const v3_adv =
        \\WorldBegin
        \\Texture "dup_tex" "color" "constant" "rgb value" [ 1 0 0 ]
        \\Texture "dup_tex" "color" "constant" "rgb value" [ 0 1 0 ]
        \\MakeNamedMaterial "m_a" "string type" "mirror" "rgb Kr" [ 1 1 1 ]
        \\MakeNamedMaterial "m_a" "string type" "uber" "rgb Kd" [ 0.5 0.5 0.5 ] "rgb Ks" [ 0 0 0 ] "float index" [ 1.5 ]
        \\NamedMaterial "m_a"
        \\Material "mix" "string namedmaterial1" "first" "string namedmaterial2" "second" "rgb amount" [ 0.3 0.6 0.9 ]
        \\LightSource "infinite" "string mapname" "env.exr" "rgb scale" [ 2 2 2 ] "rgb L" [ 3 3 3 ] "integer samples" [ 16 ]
        \\ObjectBegin "obj"
        \\  Shape "loopsubdiv" "integer nlevels" [ 2 ]
        \\ObjectEnd
        \\ObjectBegin "obj"
        \\  Shape "sphere"
        \\ObjectEnd
        \\ObjectInstance "obj"
        \\
    ;
    var ufmt2 = try FormatTarget.init(alloc, .{ .upgrade = true, .capture_to_buf = true });
    defer ufmt2.deinit();
    var uft2: ParserTarget = undefined;
    ufmt2.attach(&uft2);
    err.reset();
    try t.expect(parseString(alloc, v3_adv, "v3_adv.pbrt", &uft2, &err));
    const up2 = ufmt2.output();
    try t.expect(std.mem.indexOf(u8, up2, "Texture \"dup_tex-renamed-0\"") != null);
    try t.expect(std.mem.indexOf(u8, up2, "MakeNamedMaterial \"m_a-renamed-0\"") != null);
    try t.expect(std.mem.indexOf(u8, up2, "NamedMaterial \"m_a-renamed-0\"") != null);
    try t.expect(std.mem.indexOf(u8, up2, "\"spectrum eta\" [ \"metal-Ag-eta\" ]") != null);
    try t.expect(std.mem.indexOf(u8, up2, "\"string materials\" [ \"second\" \"first\" ]") != null);
    try t.expect(std.mem.indexOf(u8, up2, "\"string filename\" [ \"env.exr\" ]") != null);
    try t.expect(std.mem.indexOf(u8, up2, "\"float scale\" [ 6 ]") != null);
    try t.expect(std.mem.indexOf(u8, up2, "\"integer levels\" [ 2 ]") != null);
    try t.expect(std.mem.indexOf(u8, up2, "ObjectBegin \"obj-renamed-0\"") != null);
    try t.expect(std.mem.indexOf(u8, up2, "ObjectInstance \"obj-renamed-0\"") != null);

    // Must re-parse cleanly in STRICT v4 mode
    var stats4 = TestCountStats{};
    var ct4 = stats4.makeTarget();
    err.reset();
    try t.expect(parseString(alloc, up2, "v4_adv.pbrt", &ct4, &err));
    try t.expect(!err.has_error);
}

test "ParamList.cloneToArena deep copy survives parser arena reset" {
    const t = std.testing;
    const alloc = t.allocator;
    var persist_arena = std.heap.ArenaAllocator.init(alloc);
    defer persist_arena.deinit();

    const Capture = struct {
        arena: std.mem.Allocator,
        saved: ParamList = .{},
        failed: bool = false,

        fn onShape(u: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            c.saved = pl.cloneToArena(c.arena) catch {
                c.failed = true;
                return;
            };
        }
    };

    var cap = Capture{ .arena = persist_arena.allocator() };
    var target = ParserTarget{ .user = &cap, .on_shape = Capture.onShape };
    var err: ParseError = .{};
    const src = "Shape \"sphere\" \"float radius\" 3.5 \"string tag\" \"hello\" \"integer ids\" [ 7 8 ]\nIdentity\n";
    try t.expect(parseString(alloc, src, "clone.pbrt", &target, &err));
    try t.expect(!cap.failed);
    // Parser's pl_arena has been freed by now; cloned ParamList must remain intact
    try t.expectApproxEqAbs(@as(Float, 3.5), cap.saved.getOneFloat("radius", 0.0), 1e-6);
    try t.expectEqualStrings("hello", cap.saved.getOneString("tag", ""));
    const ids = cap.saved.getInts("ids").?;
    try t.expectEqual(@as(usize, 2), ids.len);
    try t.expectEqual(@as(i32, 7), ids[0]);
    try t.expectEqual(@as(i32, 8), ids[1]);
}

test "relative scene canonicalization uses only the cwd and filename" {
    const t = std.testing;
    var dir_buf: [4096]u8 = @splat(0);
    const n = try std.Io.Dir.cwd().realPath(fs.defaultIo(), &dir_buf);
    const expected = try std.fs.path.join(t.allocator, &.{ dir_buf[0..n], "in.pbrt" });
    defer t.allocator.free(expected);
    const actual = try makeCanonicalPath(t.allocator, "in.pbrt");
    defer t.allocator.free(actual);
    try t.expectEqualStrings(expected, actual);
}

test "include cycle detection, import hook, gzip, and toply roundtrip" {
    const t = std.testing;
    const alloc = t.allocator;
    const io = fs.defaultIo();

    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();

    var dir_buf: [4096]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &dir_buf);
    const base_dir = dir_buf[0..dir_len];

    const sub_dir = try std.fs.path.join(alloc, &.{ base_dir, "sub" });
    defer alloc.free(sub_dir);
    try std.Io.Dir.createDirAbsolute(io, sub_dir, .default_dir);

    const a_path = try std.fs.path.join(alloc, &.{ base_dir, "a.pbrt" });
    defer alloc.free(a_path);
    const x_path = try std.fs.path.join(alloc, &.{ base_dir, "x.pbrt" });
    defer alloc.free(x_path);
    const y_path = try std.fs.path.join(alloc, &.{ sub_dir, "y.pbrt" });
    defer alloc.free(y_path);
    const ok_main = try std.fs.path.join(alloc, &.{ base_dir, "ok_main.pbrt" });
    defer alloc.free(ok_main);
    const ok_leaf = try std.fs.path.join(alloc, &.{ sub_dir, "leaf.pbrt" });
    defer alloc.free(ok_leaf);

    // Case 1: self-include cycle via ./sub/../a.pbrt
    try fs.writeFile(a_path, "WorldBegin\nInclude \"./sub/../a.pbrt\"\n");
    var stats = TestCountStats{};
    var target = stats.makeTarget();
    var err: ParseError = .{};
    try t.expect(!parseFile(alloc, a_path, &target, &err));
    try t.expect(err.has_error);
    try t.expect(std.mem.indexOf(u8, err.message(), "recursive Include") != null);

    // Case 2: mutual cycle x.pbrt -> sub/y.pbrt -> ../x.pbrt
    try fs.writeFile(x_path, "WorldBegin\nInclude \"sub/y.pbrt\"\n");
    try fs.writeFile(y_path, "Identity\nInclude \"../x.pbrt\"\n");
    stats = .{};
    target = stats.makeTarget();
    err.reset();
    try t.expect(!parseFile(alloc, x_path, &target, &err));
    try t.expect(err.has_error);
    try t.expect(std.mem.indexOf(u8, err.message(), "recursive Include") != null);

    // Case 3: sequential re-include + inline Import expansion
    try fs.writeFile(ok_leaf, "Shape \"sphere\" \"float radius\" 1.5\n");
    try fs.writeFile(ok_main, "WorldBegin\nInclude \"sub/leaf.pbrt\"\nInclude \"./sub/leaf.pbrt\"\nImport \"sub/leaf.pbrt\"\n");
    stats = .{};
    target = stats.makeTarget();
    err.reset();
    try t.expect(parseFile(alloc, ok_main, &target, &err));
    try t.expectEqual(@as(u64, 3), stats.shapes);
    try t.expectEqual(@as(u64, 1), stats.world_begins);

    // Case 4: custom on_import hook
    const ImportCap = struct {
        calls: u32 = 0,
        last_raw_buf: [128]u8 = @splat(0),
        last_raw_len: usize = 0,
        last_res_buf: [512]u8 = @splat(0),
        last_res_len: usize = 0,

        fn cb(u: ?*anyopaque, raw: []const u8, resolved: []const u8, _: FileLoc) void {
            const ic: *@This() = @ptrCast(@alignCast(u.?));
            ic.calls += 1;
            ic.last_raw_len = @min(raw.len, ic.last_raw_buf.len);
            @memcpy(ic.last_raw_buf[0..ic.last_raw_len], raw[0..ic.last_raw_len]);
            ic.last_res_len = @min(resolved.len, ic.last_res_buf.len);
            @memcpy(ic.last_res_buf[0..ic.last_res_len], resolved[0..ic.last_res_len]);
        }
    };
    var ic = ImportCap{};
    var itarget = ParserTarget{ .user = &ic, .on_import = ImportCap.cb };
    err.reset();
    try t.expect(parseFile(alloc, ok_main, &itarget, &err));
    try t.expectEqual(@as(u32, 1), ic.calls);
    try t.expectEqualStrings("sub/leaf.pbrt", ic.last_raw_buf[0..ic.last_raw_len]);
    try t.expectEqualStrings(ok_leaf, ic.last_res_buf[0..ic.last_res_len]);

    // Case 5: ISS-33 included file WorldEnd error preserves exact included filename & line
    const sub_we = try std.fs.path.join(alloc, &.{ base_dir, "sub_worldend.pbrt" });
    defer alloc.free(sub_we);
    const main_we = try std.fs.path.join(alloc, &.{ base_dir, "main_we.pbrt" });
    defer alloc.free(main_we);
    try fs.writeFile(sub_we, "Identity\nWorldEnd\n");
    try fs.writeFile(main_we, "WorldBegin\nInclude \"sub_worldend.pbrt\"\n");
    stats = .{};
    target = stats.makeTarget();
    err.reset();
    try t.expect(!parseFile(alloc, main_we, &target, &err));
    try t.expect(err.has_error);
    try t.expect(std.mem.indexOf(u8, err.message(), "Unknown directive: WorldEnd") != null);
    try t.expect(std.mem.indexOf(u8, err.filename(), "sub_worldend.pbrt") != null);
    try t.expectEqual(@as(u32, 2), err.line);

    // Case 5b: direct UTF-16LE BOM file rejection via Lexer.openFile
    const utf16_path = try std.fs.path.join(alloc, &.{ base_dir, "utf16.pbrt" });
    defer alloc.free(utf16_path);
    const utf16_bytes = [_]u8{ 0xFF, 0xFE, 'W', 0 };
    try fs.writeFile(utf16_path, &utf16_bytes);
    err.reset();
    try t.expectError(error.UnsupportedEncoding, Lexer.openFile(alloc, utf16_path, &err));
    try t.expect(err.has_error);
    try t.expectEqualStrings(utf16_path, err.filename());

    // Case 6: .pbrt.gz transparent gzip scene parsing
    const deflate = @import("../codec/deflate.zig");
    const plain_gz =
        \\WorldBegin
        \\AttributeBegin
        \\  Material "diffuse" "rgb reflectance" [ 0.4 0.5 0.6 ]
        \\  Shape "sphere" "float radius" 2.5
        \\  Shape "disk" "float radius" 1.0
        \\AttributeEnd
        \\
    ;
    const gz_bytes = try deflate.gzipCompress(alloc, plain_gz, 6);
    defer alloc.free(gz_bytes);
    const gz_path = try std.fs.path.join(alloc, &.{ base_dir, "scene.pbrt.gz" });
    defer alloc.free(gz_path);
    try fs.writeFile(gz_path, gz_bytes);

    stats = .{};
    target = stats.makeTarget();
    err.reset();
    try t.expect(parseFile(alloc, gz_path, &target, &err));
    try t.expect(!err.has_error);
    try t.expectEqual(@as(u64, 1), stats.world_begins);
    try t.expectEqual(@as(u64, 2), stats.shapes);
    try t.expectEqual(@as(u64, 1), stats.materials);
    try t.expectEqual(@as(u64, 1), stats.attr_begins);
    try t.expectEqual(@as(u64, 1), stats.attr_ends);

    // Case 7: --toply binary PLY write + readback verification
    const mesh_scene =
        \\WorldBegin
        \\Shape "trianglemesh"
        \\  "point3 P" [ 0 0 0  1 0 0  1 1 0  0 1 0 ]
        \\  "normal N" [ 0 0 1  0 0 1  0 0 1  0 0 1 ]
        \\  "point2 uv" [ 0 0  1 0  1 1  0 1 ]
        \\  "integer indices" [ 0 1 2  0 2 3 ]
        \\  "integer faceIndices" [ 10 20 ]
        \\  "float alpha" [ 0.75 ]
        \\
    ;
    var pfmt = try FormatTarget.init(alloc, .{
        .to_ply = true,
        .ply_min_indices = 3,
        .ply_dir = base_dir,
        .ply_prefix = "toply",
        .capture_to_buf = true,
    });
    defer pfmt.deinit();
    var pft: ParserTarget = undefined;
    pfmt.attach(&pft);
    err.reset();
    try t.expect(parseString(alloc, mesh_scene, "mesh.pbrt", &pft, &err));
    try t.expectEqual(@as(u32, 1), pfmt.plyCount());

    const toply_out = pfmt.output();
    try t.expect(std.mem.indexOf(u8, toply_out, "Shape \"plymesh\" \"string filename\" \"toply_00001.ply\"") != null);
    try t.expect(std.mem.indexOf(u8, toply_out, "\"float alpha\" [ 0.75 ]") != null);
    try t.expect(std.mem.indexOf(u8, toply_out, "\"point3 P\"") == null);

    // Re-parse emitted .pbrt
    stats = .{};
    target = stats.makeTarget();
    err.reset();
    try t.expect(parseString(alloc, toply_out, "toply.pbrt", &target, &err));
    try t.expectEqual(@as(u64, 1), stats.shapes);

    // Read back binary PLY and check exact geometry + #556 faceIndices
    const ply_path = try std.fs.path.join(alloc, &.{ base_dir, "toply_00001.ply" });
    defer alloc.free(ply_path);
    var mesh = try ply.readFile(alloc, ply_path);
    defer mesh.deinit(alloc);
    try t.expectEqual(@as(i32, 4), mesh.n_verts);
    try t.expectEqual(@as(i32, 2), mesh.n_tris);
    try t.expectEqual(@as(i32, 0), mesh.n_quads);
    try t.expect(mesh.n != null and mesh.uv != null and mesh.tri_face_indices != null);
    try t.expectEqual(@as(i32, 10), mesh.tri_face_indices.?[0]);
    try t.expectEqual(@as(i32, 20), mesh.tri_face_indices.?[1]);
    try t.expectApproxEqAbs(@as(Float, 1.0), mesh.p[2 * 3 + 0], 1e-6);
    try t.expectApproxEqAbs(@as(Float, 1.0), mesh.uv.?[3 * 2 + 1], 1e-6);
}

test "lexer subtests" {
    std.testing.refAllDecls(lexer);
}

test "an empty scene sends only the end of files callback" {
    const Capture = struct {
        fn eof(user: ?*anyopaque) void {
            const count: *usize = @ptrCast(@alignCast(user.?));
            count.* += 1;
        }
    };
    var count: usize = 0;
    var target = ParserTarget{ .user = &count, .on_end_of_files = Capture.eof };
    var err: ParseError = .{};
    try std.testing.expect(parseString(std.testing.allocator, "", "empty.pbrt", &target, &err));
    try std.testing.expectEqual(1, count);
}

test "vector2 accessor preserves pairs and rejects wrong types and odd counts" {
    const Capture = struct {
        fn shape(user: ?*anyopaque, _: []const u8, pl: *const ParamList, _: FileLoc) void {
            const ok: *bool = @ptrCast(@alignCast(user.?));
            const v = pl.getVector2s("du") orelse return;
            ok.* = v.len == 2 and v[0].x == -1 and v[0].y == 0.5 and v[1].x == 4 and v[1].y == 2 and
                pl.getVector2s("point") == null and pl.getVector2s("odd") == null;
        }
    };
    const src =
        \\Shape "sphere" "vector2 du" [-1 .5 4 2] "point2 point" [1 2] "vector2 odd" [1 2 3]
    ;
    var ok = false;
    var target = ParserTarget{ .user = &ok, .on_shape = Capture.shape };
    var err: ParseError = .{};
    try std.testing.expect(parseString(std.testing.allocator, src, "pairs.pbrt", &target, &err));
    try std.testing.expect(ok);
}

test "malformed directives report the failing token and preserve the source location" {
    const t = std.testing;
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "Identity\nShape sphere", "expected quoted string" },
        .{ "Identity\n\"Shape\"", "expected directive" },
        .{ "Identity\nActiveTransform Middle", "unknown ActiveTransform mode" },
        .{ "Identity\nConcatTransform 1 0 0 0", "expected '[' for 4x4 matrix" },
        .{ "Identity\nTransform [1 0 0 0 0 1 0 0 0 0 1 0 3 4 5 1 0]", "expected ']' after 16 matrix values" },
        .{ "Identity\nTranslate \"1\" 2 3", "expected floating-point value" },
        .{ "Identity\nTranslate 1 2", "premature end of file" },
        .{ "Identity\nShape \"sphere\" \"\" 1", "missing type declaration" },
        .{ "Identity\nShape \"sphere\" \"float \" 1", "missing name" },
        .{ "Identity\nShape \"sphere\" \"integer n\" \"1\"", "expected 32-bit integer value" },
        .{ "Identity\nShape \"sphere\" \"spectrum Kd\" true", "expected string or floating-point value for spectrum" },
        .{ "Identity\nShape \"sphere\" \"bool b\" [true false 0]", "expected boolean value" },
        .{ "Identity\nShape \"sphere\" \"string tag\" [\"a\" 1]", "expected string value" },
        .{ "Identity\nShape \"sphere\" \"vector2 uv\" ]", "unexpected ']'" },
        .{ "Identity\nShape \"sphere\" \"integer n\" [[1]]", "expected integer value" },
        .{ "Identity\nShape \"sphere\" \"bool a\" []", "empty parameter array" },
        .{ "Identity\nShape \"sphere\" \"string a\" []", "empty parameter array" },
        .{ "Identity\nShape \"sphere\" \"integer a\" []", "empty integer parameter array" },
        .{ "Identity\nShape \"sphere\" \"spectrum a\" []", "empty parameter array" },
        .{ "Identity\nShape \"sphere\" \"float a\" [1", "premature EOF before closing ']'" },
        .{ "Identity\nShape \"sphere\" \"integer n\" [1 2", "premature EOF before closing ']'" },
        .{ "Identity\nShape \"sphere\" \"spectrum Kd\" [400 [1]]", "unexpected '[' inside parameter array" },
        .{ "Identity\nShape \"sphere\" \"spectrum Kd\" [400 \"blue\"]", "expected floating-point value" },
        .{ "Identity\nShape \"sphere\" \"spectrum Kd\" [\"blue\" 400]", "expected string value" },
        .{ "Identity\nShape \"sphere\" \"string s\" [\"a\" [\"b\"]]", "unexpected '[' inside parameter array" },
        .{ "Identity\nShape \"sphere\" \"float a\" []", "empty floating-point parameter array" },
        .{ "Identity\nInclude \"pbrt-missing-include-394.pbrt\"", "pbrt-missing-include-394.pbrt: unable to open file" },
        .{ "Identity\nImport \"pbrt-missing-import-394.pbrt\"", "pbrt-missing-import-394.pbrt: unable to open file" },
        .{ "Identity\nShape \"sphere", "premature EOF" },
    };
    for (cases) |case| {
        var target = ParserTarget{};
        var err: ParseError = .{};
        try t.expect(!parseString(t.allocator, case[0], "broken.pbrt", &target, &err));
        try t.expect(err.has_error);
        try t.expectEqualStrings("broken.pbrt", err.filename());
        try t.expectEqual(2, err.line);
        if (std.mem.indexOf(u8, err.message(), case[1]) == null) {
            std.debug.print("{s}: expected '{s}', got '{s}'\n", .{ case[0], case[1], err.message() });
            return error.TestUnexpectedResult;
        }
    }
}

test "format preserves transforms, named objects, media and unexpanded file references" {
    const src =
        \\Option "integer seed" 17
        \\Option "string rendercoordsys" "world"
        \\ColorSpace "rec2020"
        \\Accelerator "kdtree"
        \\TransformTimes 0.25 0.75
        \\ActiveTransform StartTime
        \\Identity
        \\Translate -1 0.5 2
        \\ActiveTransform EndTime
        \\Scale 2 3 -4
        \\Rotate 60 0 1 0
        \\ActiveTransform All
        \\Transform [ 1 0 0 0 0 1 0 0 0 0 1 0 2 3 4 1 ]
        \\ConcatTransform [ 2 0 0 0 0 2 0 0 0 0 2 0 0 0 0 1 ]
        \\CoordinateSystem "named"
        \\CoordSysTransform "named"
        \\MakeNamedMedium "mist"
        \\    "string type" [ "homogeneous" ]
        \\
        \\WorldBegin
        \\
        \\MediumInterface "mist" ""
        \\Attribute "shape" "float alpha" [ 0.75 ]
        \\MakeNamedMaterial "clay"
        \\    "string type" [ "diffuse" ]
        \\ObjectBegin "unit"
        \\NamedMaterial "clay"
        \\ReverseOrientation
        \\Shape "sphere"
        \\ObjectEnd
        \\ObjectInstance "unit"
        \\LightSource "point"
        \\    "rgb I" [ 1 2 3 ]
        \\Include "sub/a.pbrt"
        \\Import "../other.pbrt"
        \\
    ;
    var fmt = try FormatTarget.init(std.testing.allocator, .{ .capture_to_buf = true });
    defer fmt.deinit();
    var target: ParserTarget = undefined;
    fmt.attach(&target);
    var err: ParseError = .{};
    try std.testing.expect(parseString(std.testing.allocator, src, "format.pbrt", &target, &err));
    try std.testing.expectEqualStrings(src, fmt.output());
}

test "upgrading uber removes a zero specular lobe and retains roughness otherwise" {
    const src =
        \\Material "uber" "rgb Kd" [0.25 0.5 1] "rgb Ks" [0 0 0] "float roughness" 0.5 "rgb opacity" [1 1 1]
        \\Material "uber" "rgb Ks" [0 0.125 0] "float roughness" 0.25
    ;
    const expected =
        \\Material "diffuse"
        \\    "rgb reflectance" [ 0.25 0.5 1 ]
        \\Material "coateddiffuse"
        \\    "float roughness" [ 0.25 ]
        \\
    ;
    var fmt = try FormatTarget.init(std.testing.allocator, .{ .upgrade = true, .capture_to_buf = true });
    defer fmt.deinit();
    var target: ParserTarget = undefined;
    fmt.attach(&target);
    var err: ParseError = .{};
    try std.testing.expect(parseString(std.testing.allocator, src, "upgrade.pbrt", &target, &err));
    try std.testing.expectEqualStrings(expected, fmt.output());
}

test "seventeen large strings survive parameter growth, the following directive and release of the input" {
    const t = std.testing;
    const alloc = t.allocator;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const Capture = struct {
        allocator: std.mem.Allocator,
        saved: [2]ParamList = .{ .{}, .{} },
        calls: usize = 0,
        failed: bool = false,

        fn onShape(u: ?*anyopaque, name: []const u8, pl: *const ParamList, loc: FileLoc) void {
            const c: *@This() = @ptrCast(@alignCast(u.?));
            if (c.calls >= 2 or !std.mem.eql(u8, "sphere", name) or loc.line != c.calls + 1) {
                c.failed = true;
                return;
            }
            c.saved[c.calls] = pl.cloneToArena(c.allocator) catch {
                c.failed = true;
                return;
            };
            c.calls += 1;
        }
    };
    var cap = Capture{ .allocator = arena.allocator() };
    var target = ParserTarget{ .user = &cap, .on_shape = Capture.onShape };
    var err = ParseError{};
    {
        var src: std.ArrayList(u8) = .empty;
        defer src.deinit(alloc);
        try src.appendSlice(alloc, "Shape \"sphere\" \"string tags\" [");
        for (0..17) |i| {
            try src.appendSlice(alloc, " \"");
            try src.appendNTimes(alloc, @intCast('A' + i), 16384);
            try src.append(alloc, '"');
        }
        try src.appendSlice(alloc, "] \"float radius\" 2\nShape \"sphere\" \"string tags\" \"after\" \"float radius\" 3\n");
        try t.expect(parseString(alloc, src.items, "tags.pbrt", &target, &err));
        @memset(src.items, 0);
    }
    try t.expect(!err.has_error and !cap.failed);
    try t.expectEqual(2, cap.calls);
    const tags = cap.saved[0].getStrings("tags") orelse return error.TestUnexpectedResult;
    try t.expectEqual(17, tags.len);
    for (tags, 0..) |tag, i| {
        try t.expectEqual(16384, tag.len);
        try t.expect(std.mem.allEqual(u8, tag, @intCast('A' + i)));
    }
    try t.expectEqual(@as(Float, 2), cap.saved[0].getOneFloat("radius", -1));
    try t.expectEqualStrings("after", cap.saved[1].getOneString("tags", ""));
    try t.expectEqual(@as(Float, 3), cap.saved[1].getOneFloat("radius", -1));
    for (&cap.saved) |*pl| try t.expect(pl.firstUnused() == null);
}

test "gzip scene members join split tokens and reject a damaged final member before any callbacks" {
    const t = std.testing;
    const alloc = t.allocator;
    const deflate = @import("../codec/deflate.zig");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const len = try tmp.dir.realPath(fs.defaultIo(), &dir_buf);
    const path = try std.fs.path.join(alloc, &.{ dir_buf[0..len], "members.pbrt.gz" });
    defer alloc.free(path);

    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    var tail: usize = 0;
    const parts = [_][]const u8{ "WorldBeg", "", "in\nShape \"sphere\"\n", "Shape \"disk\"\n" };
    for (parts, 0..) |part, i| {
        const gz = try deflate.gzipCompress(alloc, part, if (i == 0) 0 else 6);
        defer alloc.free(gz);
        tail = buf.items.len;
        try buf.appendSlice(alloc, gz);
    }
    try fs.writeFile(path, buf.items);
    var stats = TestCountStats{};
    var target = stats.makeTarget();
    var err: ParseError = .{};
    try t.expect(parseFile(alloc, path, &target, &err));
    try t.expect(!err.has_error and stats.world_begins == 1 and stats.shapes == 2 and stats.end_of_files == 1);

    // The prefix alone is valid. A bad final member must prevent all callbacks.
    const n = buf.items.len;
    for ([_]usize{ tail, tail + 3, n - 8, n - 4, n }) |off| {
        if (off < n) buf.items[off] ^= 0x20;
        try fs.writeFile(path, buf.items[0..if (off < n) n else n - 1]);
        if (off < n) buf.items[off] ^= 0x20;
        stats = .{};
        try t.expect(!parseFile(alloc, path, &target, &err));
        try t.expect(err.has_error and std.mem.indexOf(u8, err.message(), "gzip decompression failed") != null);
        try t.expectEqualStrings(path, err.filename());
        try t.expect(err.line == 1 and err.column == 1);
        try t.expect(stats.directives == 0 and stats.end_of_files == 0);
    }
}

test "include depth counts live files and preserves the rejecting location" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [4096]u8 = undefined;
    const n = try tmp.dir.realPath(fs.defaultIo(), &dir_buf);
    const dir = dir_buf[0..n];
    // All files are distinct, so a cycle check cannot mask the depth limit.
    for (0..65) |i| {
        var file_buf: [32]u8 = undefined;
        const path = try std.fmt.bufPrint(&file_buf, "depth-{d}.pbrt", .{i});
        var buf: [64]u8 = undefined;
        const text = if (i == 64)
            "Shape \"sphere\"\n"
        else
            try std.fmt.bufPrint(&buf, "Identity\nInclude \"depth-{d}.pbrt\"\n", .{i + 1});
        try tmp.dir.writeFile(fs.defaultIo(), .{ .sub_path = path, .data = text });
    }
    var stats = TestCountStats{};
    var target = stats.makeTarget();
    var err = ParseError{};
    const root = try std.fs.path.join(t.allocator, &.{ dir, "depth-0.pbrt" });
    defer t.allocator.free(root);
    try t.expect(!parseFile(t.allocator, root, &target, &err));
    try t.expect(err.has_error and std.mem.indexOf(u8, err.message(), "maximum Include depth (64)") != null);
    try t.expect(std.mem.endsWith(u8, err.filename(), "depth-63.pbrt"));
    try t.expect(err.line == 2 and err.column == 1);
    try t.expectEqual(@as(u64, 0), stats.shapes);

    const next = try std.fs.path.join(t.allocator, &.{ dir, "depth-1.pbrt" });
    defer t.allocator.free(next);
    stats = .{};
    err.reset();
    try t.expect(parseFile(t.allocator, next, &target, &err));
    try t.expect(!err.has_error);
    try t.expectEqual(@as(u64, 1), stats.shapes);
}

test "failure switching input files releases the previous root and lets the caller retry" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [4096]u8 = undefined;
    const n = try tmp.dir.realPath(fs.defaultIo(), &buf);
    const first = try std.fs.path.join(t.allocator, &.{ buf[0..n], "first.pbrt" });
    defer t.allocator.free(first);
    const second = try std.fs.path.join(t.allocator, &.{ buf[0..n], "second.pbrt" });
    defer t.allocator.free(second);
    try fs.writeFile(first, "WorldBegin\n");
    try fs.writeFile(second, "Shape \"sphere\"\n");
    const paths = [_][]const u8{ first, second };
    var stats = TestCountStats{};
    var target = stats.makeTarget();
    var err = ParseError{};
    var baseline = t.FailingAllocator.init(t.allocator, .{});
    try t.expect(parseFile(baseline.allocator(), first, &target, &err));
    try t.expectEqual(baseline.allocated_bytes, baseline.freed_bytes);

    // Fail the first allocation after the first file has been consumed.
    stats = .{};
    var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = baseline.alloc_index });
    try t.expect(!parseFiles(fail.allocator(), &paths, &target, &err));
    try t.expect(fail.has_induced_failure and err.has_error);
    try t.expectEqual(fail.allocated_bytes, fail.freed_bytes);
    try t.expectEqualStrings(second, err.filename());
    try t.expectEqualStrings("out of memory", err.message());
    try t.expect(stats.world_begins == 1 and stats.shapes == 0 and stats.end_of_files == 0);

    stats = .{};
    try t.expect(parseFiles(t.allocator, &paths, &target, &err));
    try t.expect(!err.has_error and stats.world_begins == 1 and stats.shapes == 1 and stats.end_of_files == 1);
}

test "allocation failure discards partial parameter lists before dispatching a shape" {
    const t = std.testing;
    const src =
        \\Shape "trianglemesh"
        \\    "point3 P" [0 0 0  1 0 0  0 1 0]
        \\    "integer indices" [0 1 2]
        \\    "bool flags" [true false true]
        \\    "spectrum values" [420 0.5 570 1]
        \\    "string tags" ["light" "camera" "surface"]
        \\    "float alpha" 0.5
        \\    "texture mask" "opacity"
    ;
    const Callbacks = struct {
        fn comment(_: ?*anyopaque, _: []const u8, _: FileLoc) void {}
    };
    for ([_]bool{ false, true }) |comments| {
        var step: usize = 0;
        while (true) : (step += 1) {
            var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = step, .resize_fail_index = 0 });
            var stats = TestCountStats{};
            var target = stats.makeTarget();
            // Comment callbacks switch numeric arrays to the general token reader.
            if (comments) target.on_comment = Callbacks.comment;
            var err = ParseError{};
            const ok = parseString(fail.allocator(), src, "mesh.pbrt", &target, &err);
            try t.expectEqual(fail.allocated_bytes, fail.freed_bytes);
            if (!ok) {
                try t.expect(fail.has_induced_failure and err.has_error);
                try t.expect(std.mem.startsWith(u8, err.message(), "out of memory"));
                try t.expectEqualStrings("mesh.pbrt", err.filename());
                try t.expect(err.line >= 1 and err.line <= 8 and err.column > 0);
                try t.expect(stats.shapes == 0 and stats.end_of_files == 0);
                continue;
            }
            // Retaining arena capacity after the final directive is optional.
            try t.expect(!err.has_error and stats.shapes == 1 and stats.end_of_files == 1);
            try t.expect(stats.total_params == 7 and stats.total_vertices == 3);
            if (!fail.has_induced_failure) break;
        }
    }
}
