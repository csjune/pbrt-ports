// zig/src/sys/thread.zig — Zero-CRT persistent worker ThreadPool, parallelFor/parallelFor2D,
// SpinLock, monotonic timer.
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

/// Lightweight Zero-CRT futex-backed mutex (cross-platform via std.Options.debug_io).
const FutexMutex = struct {
    state: std.atomic.Value(u32) = .init(0),

    fn lock(self: *FutexMutex) void {
        if (self.state.cmpxchgStrong(0, 1, .acquire, .monotonic) == null) return;
        for (0..64) |_| {
            if (self.state.load(.monotonic) == 0) {
                if (self.state.cmpxchgWeak(0, 1, .acquire, .monotonic) == null) return;
            }
            std.atomic.spinLoopHint();
        }
        const io = std.Options.debug_io;
        while (self.state.swap(2, .acquire) != 0) {
            io.futexWaitUncancelable(u32, &self.state.raw, 2);
        }
    }

    fn tryLock(self: *FutexMutex) bool {
        return self.state.cmpxchgStrong(0, 1, .acquire, .monotonic) == null;
    }

    fn unlock(self: *FutexMutex) void {
        if (self.state.swap(0, .release) == 2) {
            std.Options.debug_io.futexWake(u32, &self.state.raw, 1);
        }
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
    return @max(@as(usize, 1), @min(n, 256));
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

/// Maximum number of concurrent worker slots (main thread = 0, workers = 1..max-1).
pub fn maxWorkerSlots() usize {
    return @max(@as(usize, 1), getNumThreads());
}

/// Dense per-thread worker slot index in [0, maxWorkerSlots()).
/// Main / calling thread is 0; persistent background workers are 1..n_workers.
threadlocal var tls_in_parallel: bool = false;
threadlocal var tls_worker_id: usize = 0;

pub fn currentWorkerIndex() usize {
    return tls_worker_id;
}

// ============================================================================
// Persistent Cache-Line-Isolated Epoch Worker Thread Pool (Zero-CRT, Zero-Leak)
// ============================================================================

const TrampolineFn = *const fn (?*anyopaque, usize, usize) void;

const JobParams = struct {
    count: usize = 0,
    chunk: usize = 1,
    ctx: ?*anyopaque = null,
    fn_ptr: ?TrampolineFn = null,
};

var g_pool_mutex: FutexMutex = .{};
var g_pool_nthreads: usize = 1;
var g_pool_threads: [255]std.Thread = undefined;

var g_job_epoch: std.atomic.Value(u32) align(64) = .init(0);
var g_job_active: std.atomic.Value(u32) align(64) = .init(0);
var g_job_next: std.atomic.Value(usize) align(64) = .init(0);
var g_pool_shutdown: std.atomic.Value(u32) align(64) = .init(0);
var g_job_params: JobParams align(64) = .{};

fn runJobChunks() void {
    const count = g_job_params.count;
    const chunk = g_job_params.chunk;
    const ctx = g_job_params.ctx;
    const fn_ptr = g_job_params.fn_ptr orelse return;
    while (true) {
        const start = g_job_next.fetchAdd(chunk, .monotonic);
        if (start >= count) return;
        const end = @min(start + chunk, count);
        fn_ptr(ctx, start, end);
    }
}

fn workerEntry(tid: usize) void {
    tls_worker_id = tid;
    tls_in_parallel = true;
    defer {
        tls_in_parallel = false;
        tls_worker_id = 0;
    }

    const io = std.Options.debug_io;
    var seen: u32 = 0;
    while (true) {
        var cur = g_job_epoch.load(.acquire);
        if (cur == seen) {
            var woke = false;
            for (0..1024) |_| {
                std.atomic.spinLoopHint();
                cur = g_job_epoch.load(.acquire);
                if (cur != seen) {
                    woke = true;
                    break;
                }
            }
            if (!woke) {
                if (g_pool_shutdown.load(.acquire) != 0) return;
                io.futexWaitUncancelable(u32, &g_job_epoch.raw, seen);
                continue;
            }
        }
        if (g_pool_shutdown.load(.acquire) != 0) return;
        runJobChunks();
        const prev = g_job_active.fetchSub(1, .acq_rel);
        if (prev == 1) {
            io.futexWake(u32, &g_job_active.raw, std.math.maxInt(u32));
        }
        seen = cur;
    }
}

fn shutdownPoolLocked() void {
    if (g_pool_nthreads <= 1) return;
    const nbg = g_pool_nthreads - 1;
    g_pool_shutdown.store(1, .release);
    _ = g_job_epoch.fetchAdd(1, .acq_rel);
    std.Options.debug_io.futexWake(u32, &g_job_epoch.raw, std.math.maxInt(u32));
    for (g_pool_threads[0..nbg]) |t| {
        t.join();
    }
    g_pool_nthreads = 1;
    g_pool_shutdown.store(0, .release);
    g_job_epoch.store(0, .release);
    g_job_active.store(0, .release);
}

fn ensurePoolLocked(target_nthreads: usize) void {
    const want = @max(@as(usize, 1), @min(target_nthreads, 256));
    if (g_pool_nthreads == want) return;
    shutdownPoolLocked();
    if (want <= 1 or builtin.single_threaded) return;

    g_pool_shutdown.store(0, .release);
    g_job_epoch.store(0, .release);
    g_job_active.store(0, .release);

    const want_bg = want - 1;
    var spawned: usize = 0;
    for (0..want_bg) |i| {
        const t = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, workerEntry, .{i + 1}) catch break;
        g_pool_threads[spawned] = t;
        spawned += 1;
    }
    g_pool_nthreads = spawned + 1;
}

/// Cleanly shut down persistent background worker threads (safe to call multiple times;
/// subsequent parallelFor calls lazily re-initialize the pool).
pub fn deinitPool() void {
    if (builtin.single_threaded or tls_in_parallel) return;
    g_pool_mutex.lock();
    defer g_pool_mutex.unlock();
    shutdownPoolLocked();
}

/// Parallel 1D loop over [0, count) using persistent wait-free chunk-claiming workers.
/// Safe to call nested (falls back to serial execution when already inside a parallel worker
/// or when count <= chunk_size or nthreads <= 1).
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

    // If another outer thread currently owns the pool, run serially to avoid blocking/deadlock.
    if (!g_pool_mutex.tryLock()) {
        func(ctx, 0, count);
        return;
    }
    defer g_pool_mutex.unlock();

    ensurePoolLocked(nthreads);
    if (g_pool_nthreads <= 1) {
        func(ctx, 0, count);
        return;
    }

    const CtxT = @TypeOf(ctx);
    var local_ctx: CtxT = ctx;
    const Tramp = struct {
        fn call(raw: ?*anyopaque, s: usize, e: usize) void {
            const p: *const CtxT = @ptrCast(@alignCast(raw.?));
            func(p.*, s, e);
        }
    };

    const nbg: u32 = @intCast(g_pool_nthreads - 1);
    g_job_params = .{
        .count = count,
        .chunk = chunk_size,
        .ctx = @ptrCast(&local_ctx),
        .fn_ptr = Tramp.call,
    };
    g_job_next.store(0, .monotonic);
    g_job_active.store(nbg, .release);
    _ = g_job_epoch.fetchAdd(1, .acq_rel);
    const io = std.Options.debug_io;
    io.futexWake(u32, &g_job_epoch.raw, std.math.maxInt(u32));

    // Main thread also participates as worker slot 0
    const prev_in = tls_in_parallel;
    const prev_id = tls_worker_id;
    tls_in_parallel = true;
    tls_worker_id = 0;
    runJobChunks();
    tls_in_parallel = prev_in;
    tls_worker_id = prev_id;

    // Wait for all background workers to complete
    while (true) {
        var rem = g_job_active.load(.acquire);
        if (rem == 0) break;
        var done = false;
        for (0..512) |_| {
            std.atomic.spinLoopHint();
            rem = g_job_active.load(.acquire);
            if (rem == 0) {
                done = true;
                break;
            }
        }
        if (done) break;
        io.futexWaitUncancelable(u32, &g_job_active.raw, rem);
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

test "ISS-86: persistent worker pool reuse, resize, nesting, and clean shutdown" {
    const prev = g_num_threads.load(.acquire);
    defer {
        deinitPool();
        g_num_threads.store(prev, .release);
    }

    const SumCtx = struct {
        total: std.atomic.Value(u64) = .init(0),
        max_slot: std.atomic.Value(usize) = .init(0),
    };

    const thread_counts = [_]usize{ 4, 4, 1, 3, 2 };
    for (thread_counts) |nt| {
        setNumThreads(nt);
        for (0..8) |_| {
            var sc = SumCtx{};
            parallelFor(256, 4, &sc, struct {
                fn work(c: *SumCtx, s: usize, e: usize) void {
                    const wid = currentWorkerIndex();
                    _ = c.max_slot.fetchMax(wid, .monotonic);
                    // Nested parallelFor must execute serially without deadlock
                    var inner: u64 = 0;
                    parallelFor(e - s, 1, &inner, struct {
                        fn sub(acc: *u64, a: usize, b: usize) void {
                            var k = a;
                            while (k < b) : (k += 1) acc.* += 1;
                        }
                    }.sub);
                    var local: u64 = 0;
                    for (s..e) |i| local += i + 1;
                    _ = c.total.fetchAdd(local + inner, .monotonic);
                }
            }.work);
            try std.testing.expectEqual(@as(u64, 256 * 257 / 2 + 256), sc.total.load(.acquire));
            try std.testing.expect(sc.max_slot.load(.acquire) < maxWorkerSlots());
        }
    }

    // Explicit shutdown & lazy re-initialization
    deinitPool();
    setNumThreads(4);
    var sc2 = SumCtx{};
    parallelFor(128, 2, &sc2, struct {
        fn work(c: *SumCtx, s: usize, e: usize) void {
            var local: u64 = 0;
            for (s..e) |i| local += i;
            _ = c.total.fetchAdd(local, .monotonic);
        }
    }.work);
    try std.testing.expectEqual(@as(u64, 128 * 127 / 2), sc2.total.load(.acquire));
}
