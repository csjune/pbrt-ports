// zig/src/sys/display.zig — Zero-CRT cross-platform TCP client for `tev` (--display-server).
const std = @import("std");
const fs = @import("fs.zig");
const Io = std.Io;

pub const DisplayClient = struct {
    stream: Io.net.Stream,
    connected: bool = true,

    /// Connect to `host:port` (e.g. "127.0.0.1:14158" or "localhost:14158").
    pub fn connect(spec: []const u8) !DisplayClient {
        const io = fs.defaultIo();
        var normalized_buf: [256]u8 = undefined;
        var addr_str = spec;
        if (std.mem.startsWith(u8, spec, "localhost:")) {
            const port_str = spec["localhost:".len..];
            addr_str = std.fmt.bufPrint(&normalized_buf, "127.0.0.1:{s}", .{port_str}) catch return error.InvalidAddress;
        }
        const addr = try Io.net.IpAddress.parseLiteral(addr_str);
        const stream = try addr.connect(io, .{ .mode = .stream, .protocol = .tcp });
        return .{ .stream = stream, .connected = true };
    }

    pub fn close(self: *DisplayClient) void {
        if (!self.connected) return;
        self.stream.close(fs.defaultIo());
        self.connected = false;
    }

    fn sendAll(self: *DisplayClient, bytes: []const u8) !void {
        if (!self.connected) return;
        var wbuf: [4096]u8 = undefined;
        var w = self.stream.writer(fs.defaultIo(), &wbuf);
        try w.interface.writeAll(bytes);
        try w.interface.flush();
    }

    /// Send tev CreateImage packet (type = 4) for RGB float channels.
    pub fn createImage(
        self: *DisplayClient,
        allocator: std.mem.Allocator,
        title: []const u8,
        width: i32,
        height: i32,
        channels: []const []const u8,
    ) !void {
        var pkt: std.ArrayList(u8) = .empty;
        defer pkt.deinit(allocator);
        try pkt.appendSlice(allocator, &.{ 0, 0, 0, 0 }); // total length placeholder
        try pkt.append(allocator, 4); // CreateImage
        try pkt.append(allocator, 1); // grab_focus
        try pkt.appendSlice(allocator, title);
        try pkt.append(allocator, 0);
        try appendI32(&pkt, allocator, width);
        try appendI32(&pkt, allocator, height);
        try appendI32(&pkt, allocator, @intCast(channels.len));
        for (channels) |ch| {
            try pkt.appendSlice(allocator, ch);
            try pkt.append(allocator, 0);
        }
        const total_len: u32 = @intCast(pkt.items.len);
        std.mem.writeInt(u32, pkt.items[0..4], total_len, .little);
        try self.sendAll(pkt.items);
    }

    /// Send tev UpdateImage packet (type = 3) for a single channel rectangle.
    pub fn updateImageChannel(
        self: *DisplayClient,
        allocator: std.mem.Allocator,
        title: []const u8,
        channel: []const u8,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        values: []const f32,
    ) !void {
        var pkt: std.ArrayList(u8) = .empty;
        defer pkt.deinit(allocator);
        try pkt.appendSlice(allocator, &.{ 0, 0, 0, 0 });
        try pkt.append(allocator, 3); // UpdateImage
        try pkt.append(allocator, 0); // grab_focus
        try pkt.appendSlice(allocator, title);
        try pkt.append(allocator, 0);
        try pkt.appendSlice(allocator, channel);
        try pkt.append(allocator, 0);
        try appendI32(&pkt, allocator, x);
        try appendI32(&pkt, allocator, y);
        try appendI32(&pkt, allocator, w);
        try appendI32(&pkt, allocator, h);
        try pkt.appendSlice(allocator, std.mem.sliceAsBytes(values));
        const total_len: u32 = @intCast(pkt.items.len);
        std.mem.writeInt(u32, pkt.items[0..4], total_len, .little);
        try self.sendAll(pkt.items);
    }

    /// Convenience helper: create and push full RGB image (interleaved RGB f32) to tev.
    pub fn sendRgbImage(
        self: *DisplayClient,
        allocator: std.mem.Allocator,
        title: []const u8,
        width: i32,
        height: i32,
        rgb: []const f32,
    ) !void {
        const chans = [_][]const u8{ "R", "G", "B" };
        try self.createImage(allocator, title, width, height, &chans);
        const npix: usize = @intCast(width * height);
        const plane = try allocator.alloc(f32, npix);
        defer allocator.free(plane);
        for (chans, 0..) |ch, c| {
            for (0..npix) |i| plane[i] = rgb[i * 3 + c];
            try self.updateImageChannel(allocator, title, ch, 0, 0, width, height, plane);
        }
    }
};

fn appendI32(list: *std.ArrayList(u8), allocator: std.mem.Allocator, v: i32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(i32, &b, v, .little);
    try list.appendSlice(allocator, &b);
}
