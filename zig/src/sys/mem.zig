// zig/src/sys/mem.zig — Zero-CRT multi-threaded allocator, HugePage advisor, and Arena.
const std = @import("std");
const builtin = @import("builtin");

/// Default process-wide thread-safe Zero-CRT general purpose allocator.
/// Uses Zig's lock-sharded SmpAllocator in multi-threaded builds.
pub const gpa: std.mem.Allocator = if (builtin.is_test)
    std.testing.allocator
else if (builtin.single_threaded)
    std.heap.page_allocator
else
    std.heap.smp_allocator;

/// Advise Linux kernel to back dense >= 2 MiB allocations with Transparent Huge Pages.
pub fn adviseHugePages(slice: anytype) void {
    if (comptime builtin.os.tag != .linux) return;
    const bytes = std.mem.sliceAsBytes(slice);
    if (bytes.len < (2 << 20)) return;
    const page_size: usize = std.heap.pageSize();
    const start = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), page_size);
    const end = std.mem.alignBackward(usize, @intFromPtr(bytes.ptr) + bytes.len, page_size);
    if (end <= start) return;
    _ = std.os.linux.madvise(@ptrFromInt(start), end - start, std.os.linux.MADV.HUGEPAGE);
}

/// Allocate a 64-byte aligned slice (cache-line aligned for BVH nodes, Tri8 blocks, Wavefront SoA).
pub fn allocAligned64(comptime T: type, allocator: std.mem.Allocator, count: usize) ![]align(64) T {
    return allocator.alignedAlloc(T, .fromByteUnits(64), count);
}

/// Free a 64-byte aligned slice.
pub fn freeAligned64(allocator: std.mem.Allocator, slice: anytype) void {
    allocator.free(slice);
}

/// Convenience wrapper for an arena allocator backed by `gpa`.
pub const Arena = struct {
    inner: std.heap.ArenaAllocator,

    pub fn init(backing: std.mem.Allocator) Arena {
        return .{ .inner = std.heap.ArenaAllocator.init(backing) };
    }

    pub fn deinit(self: *Arena) void {
        self.inner.deinit();
    }

    pub fn allocator(self: *Arena) std.mem.Allocator {
        return self.inner.allocator();
    }

    pub fn reset(self: *Arena) void {
        _ = self.inner.reset(.retain_capacity);
    }
};

/// Return process peak resident set size in MiB (Linux zero-libc getrusage; 0.0 elsewhere).
pub fn peakRssMb() f64 {
    if (comptime builtin.os.tag == .linux) {
        var ru: std.os.linux.rusage = std.mem.zeroes(std.os.linux.rusage);
        const rc = std.os.linux.getrusage(0, &ru);
        if (std.os.linux.errno(rc) == .SUCCESS and ru.maxrss > 0) {
            return @as(f64, @floatFromInt(ru.maxrss)) / 1024.0;
        }
    }
    return 0.0;
}

test "memory lowering preserves guard bytes and overlapping moves" {
    const t = std.testing;
    var src: [4097]u8 = undefined;
    for (&src, 0..) |*v, i| v.* = @truncate(37 * i + 13);
    var dst: [4101]u8 = undefined;
    for ([_]usize{ 0, 1, 7, 8, 15, 16, 31, 32, 33, 127, 128, 129, 257, 4095, 4096, 4097 }) |size| {
        // Keep the length dynamic so the backend can choose a runtime call.
        const n = @as(*const volatile usize, &size).*;
        @memset(&dst, 0xa5);
        @memcpy(dst[1..][0..n], src[0..n]);
        @memmove(dst[3..][0..n], dst[1..][0..n]);
        try t.expectEqualSlices(u8, src[0..n], dst[3..][0..n]);
        @memmove(dst[1..][0..n], dst[3..][0..n]);
        try t.expectEqualSlices(u8, src[0..n], dst[1..][0..n]);
        try t.expectEqual(@as(u8, 0xa5), dst[0]);
        try t.expectEqual(@as(u8, 0xa5), dst[n + 3]);
    }
}
