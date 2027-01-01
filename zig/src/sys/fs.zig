// zig/src/sys/fs.zig — Cross-platform Zero-CRT file I/O, mmap, stdin, and path utilities.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

/// Return default Io instance (uses Zig's built-in global Threaded Io).
pub inline fn defaultIo() Io {
    return std.Options.debug_io;
}

/// Read an entire file into a heap-allocated slice (caller frees with `allocator.free`).
/// Supports "-" to read all of stdin.
pub fn readFileAlloc(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const io = defaultIo();
    if (std.mem.eql(u8, path, "-")) {
        return readStdinAlloc(allocator);
    }
    return Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
}

/// Read all bytes from stdin into a heap-allocated buffer.
pub fn readStdinAlloc(allocator: std.mem.Allocator) ![]u8 {
    const io = defaultIo();
    const stdin = Io.File.stdin();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var tmp: [16384]u8 = undefined;
    while (true) {
        const bufs = [_][]u8{&tmp};
        const n = stdin.readStreaming(io, &bufs) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) break;
        try out.appendSlice(allocator, tmp[0..n]);
    }
    return out.toOwnedSlice(allocator);
}

/// Write a full byte buffer to a file, creating/truncating it.
pub fn writeFile(path: []const u8, data: []const u8) !void {
    const io = defaultIo();
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

/// Write bytes directly to stdout.
pub fn writeStdout(data: []const u8) !void {
    const io = defaultIo();
    try Io.File.stdout().writeStreamingAll(io, data);
}

/// Write bytes directly to stderr (ignoring errors).
pub fn writeStderr(data: []const u8) void {
    const io = defaultIo();
    Io.File.stderr().writeStreamingAll(io, data) catch {};
}

/// Mapped or heap-backed read-only file buffer (uses mmap on Linux for >= 16 MiB files).
pub const MappedFile = struct {
    data: []const u8,
    kind: enum { heap, mmap_linux },
    allocator: std.mem.Allocator,

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !MappedFile {
        if (comptime builtin.os.tag == .linux) {
            if (!std.mem.eql(u8, path, "-")) {
                if (tryOpenLinuxMmap(path)) |mapped| {
                    return .{ .data = mapped, .kind = .mmap_linux, .allocator = allocator };
                }
            }
        }
        const buf = try readFileAlloc(allocator, path);
        return .{ .data = buf, .kind = .heap, .allocator = allocator };
    }

    pub fn close(self: *MappedFile) void {
        switch (self.kind) {
            .heap => self.allocator.free(@constCast(self.data)),
            .mmap_linux => {
                if (comptime builtin.os.tag == .linux) {
                    if (self.data.len > 0) {
                        _ = std.os.linux.munmap(self.data.ptr, self.data.len);
                    }
                }
            },
        }
        self.data = &.{};
    }
};

fn tryOpenLinuxMmap(path: []const u8) ?[]const u8 {
    if (comptime builtin.os.tag != .linux) return null;
    const io = defaultIo();
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer file.close(io);
    const st = file.stat(io) catch return null;
    if (st.kind != .file or st.size < (16 << 20)) return null;
    const len: usize = @intCast(st.size);
    const rc = std.os.linux.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, file.handle, 0);
    const err = std.os.linux.errno(rc);
    if (err != .SUCCESS) return null;
    const ptr: [*]const u8 = @ptrFromInt(rc);
    return ptr[0..len];
}

/// Check if file exists and is accessible.
pub fn fileExists(path: []const u8) bool {
    const io = defaultIo();
    Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// Search the scene directory and cwd before the older per-file fallback.
/// Preserve '..' for the operating system, as it may follow a symlink.
pub fn resolveScenePath(allocator: std.mem.Allocator, root: []const u8, local: []const u8, raw: []const u8) std.mem.Allocator.Error![]u8 {
    if (raw.len == 0 or std.fs.path.isAbsolute(raw)) return allocator.dupe(u8, raw);
    const base = if (root.len == 0) "." else root;
    const in_cwd = std.mem.eql(u8, base, ".");
    const path = if (in_cwd) try allocator.dupe(u8, raw) else try std.fs.path.join(allocator, &.{ base, raw });
    if (fileExists(path)) return path;
    if (!in_cwd and fileExists(raw)) {
        allocator.free(path);
        return allocator.dupe(u8, raw);
    }
    if (local.len > 0 and !std.mem.eql(u8, local, base) and !std.mem.eql(u8, local, ".")) {
        errdefer allocator.free(path);
        const candidate = try std.fs.path.join(allocator, &.{ local, raw });
        if (fileExists(candidate)) {
            allocator.free(path);
            return candidate;
        }
        allocator.free(candidate);
    }
    return path;
}

/// Resolve `rel_path` relative to `base_file`'s directory (if `rel_path` is not absolute).
/// Caller owns returned slice.
pub fn resolveRelativePath(allocator: std.mem.Allocator, base_file: []const u8, rel_path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(rel_path) or base_file.len == 0 or std.mem.eql(u8, base_file, "-")) {
        return allocator.dupe(u8, rel_path);
    }
    const dir = std.fs.path.dirname(base_file) orelse return allocator.dupe(u8, rel_path);
    if (dir.len == 0) return allocator.dupe(u8, rel_path);
    return std.fs.path.join(allocator, &.{ dir, rel_path });
}

/// Normalize path separators and collapse "." / ".." segments (for Include cycle detection).
pub fn normalizePath(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.fs.path.resolve(allocator, &.{path});
}

/// ASCII case-insensitive equality.
pub fn asciiEqlIgnoreCase(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

/// Check if `path` ends with `suffix` (ASCII case-insensitive).
pub fn endsWithIgnoreCase(path: []const u8, suffix: []const u8) bool {
    if (path.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(path[path.len - suffix.len ..], suffix);
}

test "case-insensitive image suffixes and path normalization preserve parent segments until resolution" {
    const t = std.testing;
    const alloc = t.allocator;
    try t.expect(asciiEqlIgnoreCase("RGb", "rGB"));
    try t.expect(!asciiEqlIgnoreCase("RGB", "RGBA"));
    try t.expect(endsWithIgnoreCase("maps/color.ExR", ".exr"));
    try t.expect(!endsWithIgnoreCase("exr", ".exr"));
    try t.expect(!endsWithIgnoreCase("map.exr.bak", ".exr"));
    const raw = try resolveRelativePath(alloc, "scene/mesh/dragon.pbrt", "../maps/color.exr");
    defer alloc.free(raw);
    const expected = try std.fs.path.join(alloc, &.{ "scene/mesh", "../maps/color.exr" });
    defer alloc.free(expected);
    try t.expectEqualStrings(expected, raw);
    const normalized = try normalizePath(alloc, raw);
    defer alloc.free(normalized);
    const clean = try normalizePath(alloc, "scene/maps/color.exr");
    defer alloc.free(clean);
    try t.expectEqualStrings(clean, normalized);
    const stdin = try resolveRelativePath(alloc, "-", "maps/color.exr");
    defer alloc.free(stdin);
    try t.expectEqualStrings("maps/color.exr", stdin);
}
