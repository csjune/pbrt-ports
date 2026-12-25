// zig/src/sys/thread.zig — Zero-CRT ThreadPool, parallelFor/parallelFor2D, SpinLock, monotonic timer.
const std = @import("std");
const builtin = @import("builtin");

pub const SpinLock = struct {
    state: std.atomic.Value(u32) = .init(0),

    pub inline fn lock(self: *SpinLock) void {
        while (self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) != null) {
            while (self.state.load(.monotonic) != 0) {
                std.atomic.spinLoopHint();
            }
        }
    }

    pub inline fn unlock(self: *SpinLock) void {
        self.state.store(0, .release);
    }
};

/// Monotonic wall-clock time in seconds (cross-platform, zero-libc).
pub fn monotonicSeconds() f64 {
    const io = std.Options.debug_io;
    const ts = std.Io.Clock.awake.now(io);
    const ns: i128 = ts.toNanoseconds();
    return @as(f64, @floatFromInt(ns)) * 1e-9;
}

/// Configured thread count for rendering & parallel codecs (0 = auto CPU count).
var g_num_threads: std.atomic.Value(u32) = .init(0);

pub fn getCpuCount() usize {
    const n = std.Thread.getCpuCount() catch 1;
    return @max(@as(usize, 1), n);
}

pub fn setNumThreads(n: usize) void {
    const clamped: u32 = if (n == 0) 0 else @intCast(@min(n, 256));
    g_num_threads.store(clamped, .release);
}

pub fn getNumThreads() usize {
    const cfg = g_num_threads.load(.acquire);
    if (cfg > 0) return cfg;
    return getCpuCount();
}

/// Parallel 1D loop over [0, count) using atomic chunk claiming across `nthreads` worker threads.
/// Safe to call nested (falls back to serial execution when already inside a parallel worker
/// or when count <= chunk_size or nthreads <= 1).
threadlocal var tls_in_parallel: bool = false;

pub fn parallelFor(
    count: usize,
    chunk_size_in: usize,
    ctx: anytype,
    comptime func: fn (@TypeOf(ctx), usize, usize) void,
) void {
    if (count == 0) return;
    const chunk_size = @max(@as(usize, 1), chunk_size_in);
    const nthreads = getNumThreads();
    if (nthreads <= 1 or count <= chunk_size or tls_in_parallel or builtin.single_threaded) {
        func(ctx, 0, count);
        return;
    }

    const total_chunks = (count + chunk_size - 1) / chunk_size;
    const workers_to_spawn = @min(nthreads, total_chunks) - 1;
    if (workers_to_spawn == 0) {
        func(ctx, 0, count);
        return;
    }

    const CtxT = @TypeOf(ctx);
    const Shared = struct {
        next_idx: std.atomic.Value(usize),
        count: usize,
        chunk: usize,
        ctx: CtxT,

        fn run(self: *@This()) void {
            const prev = tls_in_parallel;
            tls_in_parallel = true;
            defer tls_in_parallel = prev;
            while (true) {
                const start = self.next_idx.fetchAdd(self.chunk, .monotonic);
                if (start >= self.count) break;
                const end = @min(start + self.chunk, self.count);
                func(self.ctx, start, end);
            }
        }
    };

    var shared = Shared{
        .next_idx = .init(0),
        .count = count,
        .chunk = chunk_size,
        .ctx = ctx,
    };

    var handles: [255]std.Thread = undefined;
    var spawned: usize = 0;
    for (0..workers_to_spawn) |_| {
        const t = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, Shared.run, .{&shared}) catch break;
        handles[spawned] = t;
        spawned += 1;
    }

    // Main thread also participates
    shared.run();

    for (handles[0..spawned]) |t| {
        t.join();
    }
}

/// Parallel 2D tiled loop over [x0..x1) x [y0..y1) with tile_size x tile_size tiles.
pub fn parallelFor2D(
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
    tile_size: i32,
    ctx: anytype,
    comptime func: fn (@TypeOf(ctx), i32, i32, i32, i32) void,
) void {
    if (x1 <= x0 or y1 <= y0) return;
    const ts = @max(@as(i32, 1), tile_size);
    const nx: usize = @intCast(@divTrunc((x1 - x0) + ts - 1, ts));
    const ny: usize = @intCast(@divTrunc((y1 - y0) + ts - 1, ts));
    const total = nx * ny;

    const CtxT = @TypeOf(ctx);
    const TileCtx = struct {
        x0: i32,
        y0: i32,
        x1: i32,
        y1: i32,
        ts: i32,
        nx: usize,
        user: CtxT,
    };
    const tc = TileCtx{
        .x0 = x0,
        .y0 = y0,
        .x1 = x1,
        .y1 = y1,
        .ts = ts,
        .nx = nx,
        .user = ctx,
    };

    parallelFor(total, 1, tc, struct {
        fn work(c: TileCtx, start: usize, end: usize) void {
            var idx = start;
            while (idx < end) : (idx += 1) {
                const tx: i32 = @intCast(idx % c.nx);
                const ty: i32 = @intCast(idx / c.nx);
                const bx0 = c.x0 + tx * c.ts;
                const by0 = c.y0 + ty * c.ts;
                const bx1 = @min(bx0 + c.ts, c.x1);
                const by1 = @min(by0 + c.ts, c.y1);
                func(c.user, bx0, by0, bx1, by1);
            }
        }
    }.work);
}
