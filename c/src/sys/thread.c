// c/src/sys/thread.c — Zero-CRT clone()+futex threads and cache-line-isolated worker pool.
#include "thread.h"
#include "mem.h"
#include "syscall.h"

void sys_mutex_init(SysMutex *m) {
    atomic_store_explicit(&m->state, 0, memory_order_relaxed);
}

void sys_mutex_lock(SysMutex *m) {
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&m->state, &expected, 1,
                                                memory_order_acquire, memory_order_relaxed))
        return;
    // Brief spin before futex sleep
    for (int i = 0; i < 64; ++i) {
        if (atomic_load_explicit(&m->state, memory_order_relaxed) == 0) {
            expected = 0;
            if (atomic_compare_exchange_weak_explicit(&m->state, &expected, 1,
                                                      memory_order_acquire, memory_order_relaxed))
                return;
        }
        sys_cpu_relax();
    }
    for (;;) {
        i32 prev = atomic_exchange_explicit(&m->state, 2, memory_order_acquire);
        if (prev == 0)
            return;
        (void)sys_futex_wait((void *)&m->state, 2);
    }
}

void sys_mutex_unlock(SysMutex *m) {
    i32 prev = atomic_exchange_explicit(&m->state, 0, memory_order_release);
    if (prev == 2)
        (void)sys_futex_wake((void *)&m->state, 1);
}

#if defined(__linux__)
i32 sys_num_cpus(void) {
    u64 mask[16] = {0};
    i64 r = sys_sched_getaffinity(0, sizeof(mask), mask);
    if (r <= 0)
        return 1;
    usize words = (usize)r / sizeof(u64);
    if (words > ARRAY_LEN(mask))
        words = ARRAY_LEN(mask);
    u32 count = 0;
    for (usize i = 0; i < words; ++i)
        count += stdc_count_ones(mask[i]);
    return count > 0 ? (i32)count : 1;
}

bool sys_thread_spawn(SysThread *t, void (*fn)(void *), void *arg, usize stack_size) {
    constexpr usize PAGE = SYS_PAGE_SIZE;
    if (stack_size < 256u * 1024u)
        stack_size = 8u * 1024u * 1024u; // 8 MiB default (plenty for deep recursion)
    stack_size = (stack_size + PAGE - 1u) & ~(PAGE - 1u);
    usize map_size = stack_size + PAGE; // +1 guard page at low address

    u8 *base = (u8 *)sys_mmap(nullptr, map_size, PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!base)
        return false;
    (void)sys_mprotect(base, PAGE, PROT_NONE);

    t->stack_base = base;
    t->stack_size = map_size;
    atomic_store_explicit(&t->tid_futex, 1, memory_order_release);

    void *stack_top = base + map_size;
    u64 flags = CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_SIGHAND | CLONE_THREAD |
                CLONE_SYSVSEM | CLONE_PARENT_SETTID | CLONE_CHILD_CLEARTID | CLONE_CHILD_SETTID;
    i32 ptid = 0;
    i64 r = sys_clone_thread(flags, stack_top, &ptid, (i32 *)&t->tid_futex, fn, arg);
    if (r < 0) {
        (void)sys_munmap(base, map_size);
        t->stack_base = nullptr;
        t->stack_size = 0;
        atomic_store_explicit(&t->tid_futex, 0, memory_order_relaxed);
        return false;
    }
    return true;
}

void sys_thread_join(SysThread *t) {
    if (!t->stack_base)
        return;
    for (;;) {
        i32 v = atomic_load_explicit(&t->tid_futex, memory_order_acquire);
        if (v == 0)
            break;
        // Kernel CLONE_CHILD_CLEARTID wakes using shared FUTEX_WAKE (op=0)
        (void)sys_futex_wait_shared((void *)&t->tid_futex, v);
    }
    (void)sys_munmap(t->stack_base, t->stack_size);
    t->stack_base = nullptr;
    t->stack_size = 0;
}
#endif // __linux__

// ============================================================================
// Cache-line-isolated wait-free atomic-chunk parallel worker pool
// ============================================================================

typedef struct {
    i64                start;
    u64                total;
    u64                chunk;
    SysParallelRangeFn fn;
    void              *ctx;
} JobParams;

static i32          g_pool_nthreads = 1;
static SysThread   *g_pool_threads  = nullptr;
static _Atomic u64  g_pool_worker_os_tids[256];
static _Atomic i32  g_pool_starting = 0;
static _Atomic i32  g_pool_shutdown = 0;
static SysMutex     g_pool_mutex;

alignas(64) static _Atomic i32 g_job_epoch  = 0;
alignas(64) static _Atomic i32 g_job_active = 0;
alignas(64) static _Atomic u64 g_job_next   = 0;
alignas(64) static JobParams   g_job_params;

i32 sys_parallel_tid(void) {
    if (!g_pool_threads || g_pool_nthreads <= 1)
        return 0;
    u64 me = sys_current_tid();
    i32 nbg = g_pool_nthreads - 1;
    for (i32 i = 0; i < nbg; ++i) {
        if (atomic_load_explicit(&g_pool_worker_os_tids[i], memory_order_relaxed) == me)
            return i + 1;
    }
    return 0;
}

static void run_job_chunks(i32 tid) {
    i64 start = g_job_params.start;
    u64 total = g_job_params.total;
    u64 chunk = g_job_params.chunk;
    SysParallelRangeFn fn = g_job_params.fn;
    void *ctx = g_job_params.ctx;

    for (;;) {
        u64 off = atomic_fetch_add_explicit(&g_job_next, chunk, memory_order_relaxed);
        if (off >= total)
            return;
        u64 rem = total - off;
        u64 take = chunk < rem ? chunk : rem;
        i64 s = start + (i64)off;
        fn(s, s + (i64)take, tid, ctx);
    }
}

static void worker_entry(void *arg) {
    i32 tid = (i32)(uintptr_t)arg;
    if (tid >= 1 && tid < 256)
        atomic_store_explicit(&g_pool_worker_os_tids[tid - 1], sys_current_tid(), memory_order_release);
    i32 rem_start = atomic_fetch_sub_explicit(&g_pool_starting, 1, memory_order_acq_rel);
    if (rem_start == 1)
        (void)sys_futex_wake((void *)&g_pool_starting, INT_MAX);
    i32 seen = 0;
    for (;;) {
        i32 cur = atomic_load_explicit(&g_job_epoch, memory_order_acquire);
        if (cur == seen) {
            bool woke = false;
            for (int spin = 0; spin < 1024; ++spin) {
                sys_cpu_relax();
                cur = atomic_load_explicit(&g_job_epoch, memory_order_acquire);
                if (cur != seen) {
                    woke = true;
                    break;
                }
            }
            if (!woke) {
                if (atomic_load_explicit(&g_pool_shutdown, memory_order_acquire) != 0)
                    return;
                (void)sys_futex_wait((void *)&g_job_epoch, seen);
                continue;
            }
        }
        if (atomic_load_explicit(&g_pool_shutdown, memory_order_acquire) != 0)
            return;
        run_job_chunks(tid);
        i32 prev = atomic_fetch_sub_explicit(&g_job_active, 1, memory_order_acq_rel);
        if (prev == 1)
            (void)sys_futex_wake((void *)&g_job_active, INT_MAX);
        seen = cur;
    }
}

void sys_parallel_cleanup(void) {
    if (!g_pool_threads) {
        g_pool_nthreads = 1;
        return;
    }
    atomic_store_explicit(&g_pool_shutdown, 1, memory_order_release);
    atomic_fetch_add_explicit(&g_job_epoch, 1, memory_order_acq_rel);
    (void)sys_futex_wake((void *)&g_job_epoch, INT_MAX);
    i32 nbg = g_pool_nthreads - 1;
    for (i32 i = 0; i < nbg; ++i)
        sys_thread_join(&g_pool_threads[i]);
    sys_free(g_pool_threads);
    g_pool_threads = nullptr;
    g_pool_nthreads = 1;
    for (i32 i = 0; i < nbg && i < 256; ++i)
        atomic_store_explicit(&g_pool_worker_os_tids[i], 0, memory_order_relaxed);
    atomic_store_explicit(&g_pool_starting, 0, memory_order_relaxed);
    atomic_store_explicit(&g_pool_shutdown, 0, memory_order_relaxed);
    atomic_store_explicit(&g_job_epoch, 0, memory_order_relaxed);
    atomic_store_explicit(&g_job_active, 0, memory_order_relaxed);
}

void sys_parallel_init(i32 nthreads_req) {
    sys_parallel_cleanup();
    sys_mutex_init(&g_pool_mutex);
    i32 nt = nthreads_req <= 0 ? sys_num_cpus() : nthreads_req;
    if (nt < 1) nt = 1;
    if (nt > 256) nt = 256;
    g_pool_nthreads = nt;
    if (nt == 1)
        return;

    i32 nbg = nt - 1;
    g_pool_threads = (SysThread *)sys_alloc_zero((usize)nbg * sizeof(SysThread));
    if (!g_pool_threads) {
        g_pool_nthreads = 1;
        return;
    }
    for (i32 i = 0; i < nbg; ++i)
        atomic_store_explicit(&g_pool_worker_os_tids[i], 0, memory_order_relaxed);
    atomic_store_explicit(&g_pool_shutdown, 0, memory_order_release);
    atomic_store_explicit(&g_job_epoch, 0, memory_order_release);
    atomic_store_explicit(&g_pool_starting, nbg, memory_order_release);
    i32 spawned = 0;
    for (i32 i = 0; i < nbg; ++i) {
        if (!sys_thread_spawn(&g_pool_threads[i], worker_entry, (void *)(uintptr_t)(i + 1),
                              8u * 1024u * 1024u)) {
            atomic_fetch_sub_explicit(&g_pool_starting, nbg - i, memory_order_acq_rel);
            break;
        }
        ++spawned;
    }
    g_pool_nthreads = spawned + 1;
    for (;;) {
        i32 rem = atomic_load_explicit(&g_pool_starting, memory_order_acquire);
        if (rem <= 0)
            break;
        (void)sys_futex_wait((void *)&g_pool_starting, rem);
    }
}

i32 sys_parallel_nthreads(void) {
    return g_pool_nthreads;
}

void sys_parallel_for(i64 start, i64 end, i64 chunk, SysParallelRangeFn fn, void *ctx) {
    if (end <= start)
        return;
    if (chunk < 1)
        chunk = 1;
    u64 total = (u64)(end - start);

    // Run serially if single-threaded, tiny range, nested call from a worker thread,
    // or pool is currently owned by an active outer parallel dispatch (deadlock-free).
    // Note: g_pool_mutex.state is guaranteed non-zero while any pool worker runs fn().
    if (g_pool_nthreads <= 1 || total <= (u64)chunk) {
        fn(start, end, sys_parallel_tid(), ctx);
        return;
    }

    i32 expected = 0;
    if (!atomic_compare_exchange_strong_explicit(&g_pool_mutex.state, &expected, 1,
                                                 memory_order_acquire, memory_order_relaxed)) {
        fn(start, end, sys_parallel_tid(), ctx);
        return;
    }
    i32 nbg = g_pool_nthreads - 1;
    g_job_params.start = start;
    g_job_params.total = total;
    g_job_params.chunk = (u64)chunk;
    g_job_params.fn    = fn;
    g_job_params.ctx   = ctx;

    atomic_store_explicit(&g_job_next, 0, memory_order_relaxed);
    atomic_store_explicit(&g_job_active, nbg, memory_order_release);
    atomic_fetch_add_explicit(&g_job_epoch, 1, memory_order_acq_rel);
    (void)sys_futex_wake((void *)&g_job_epoch, INT_MAX);

    // Main thread participates as tid = 0
    run_job_chunks(0);

    // Wait for all background workers to complete
    for (;;) {
        i32 rem = atomic_load_explicit(&g_job_active, memory_order_acquire);
        if (rem == 0)
            break;
        bool done = false;
        for (int spin = 0; spin < 512; ++spin) {
            sys_cpu_relax();
            rem = atomic_load_explicit(&g_job_active, memory_order_acquire);
            if (rem == 0) {
                done = true;
                break;
            }
        }
        if (done)
            break;
        (void)sys_futex_wait((void *)&g_job_active, rem);
    }
    sys_mutex_unlock(&g_pool_mutex);
}

typedef struct {
    i32             x0, y0, x1, y1;
    i32             tile_w, tile_h;
    i32             nx;
    SysParallel2DFn fn;
    void           *ctx;
} Par2DCtx;

static void par_2d_trampoline(i64 s, i64 e, i32 tid, void *raw) {
    const Par2DCtx *c = (const Par2DCtx *)raw;
    for (i64 idx = s; idx < e; ++idx) {
        i32 tx = (i32)(idx % c->nx);
        i32 ty = (i32)(idx / c->nx);
        i32 bx0 = c->x0 + tx * c->tile_w;
        i32 by0 = c->y0 + ty * c->tile_h;
        i32 bx1 = i32_min(bx0 + c->tile_w, c->x1);
        i32 by1 = i32_min(by0 + c->tile_h, c->y1);
        c->fn(bx0, by0, bx1, by1, tid, c->ctx);
    }
}

void sys_parallel_for_2d(i32 x0, i32 y0, i32 x1, i32 y1, i32 tile_w, i32 tile_h,
                         SysParallel2DFn fn, void *ctx) {
    if (x1 <= x0 || y1 <= y0)
        return;
    if (tile_w < 1) tile_w = 16;
    if (tile_h < 1) tile_h = 16;
    i32 nx = (x1 - x0 + tile_w - 1) / tile_w;
    i32 ny = (y1 - y0 + tile_h - 1) / tile_h;
    Par2DCtx pctx = {x0, y0, x1, y1, tile_w, tile_h, nx, fn, ctx};
    sys_parallel_for(0, (i64)nx * (i64)ny, 1, par_2d_trampoline, &pctx);
}
