// cpp/src/sys/thread.c — Zero-CRT clone()+CLONE_SETTLS+futex threads, mutex, condvar, rwlock.
#include "thread.h"
#include "mem.h"
#include "syscall.h"
#include "tls.h"

void sys_mutex_init(SysMutex *m) {
    __atomic_store_n(&m->state, 0, __ATOMIC_RELAXED);
}

bool sys_mutex_trylock(SysMutex *m) {
    i32 expected = 0;
    return __atomic_compare_exchange_n(&m->state, &expected, 1, false,
                                           __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
}

void sys_mutex_lock(SysMutex *m) {
    i32 expected = 0;
    if (__atomic_compare_exchange_n(&m->state, &expected, 1, false,
                                    __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
        return;
    for (int i = 0; i < 64; ++i) {
        if (__atomic_load_n(&m->state, __ATOMIC_RELAXED) == 0) {
            expected = 0;
            if (__atomic_compare_exchange_n(&m->state, &expected, 1, true,
                                            __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
                return;
        }
        sys_cpu_relax();
    }
    for (;;) {
        i32 prev = __atomic_exchange_n(&m->state, 2, __ATOMIC_ACQUIRE);
        if (prev == 0)
            return;
        (void)sys_futex_wait((void *)&m->state, 2);
    }
}

void sys_mutex_unlock(SysMutex *m) {
    i32 prev = __atomic_exchange_n(&m->state, 0, __ATOMIC_RELEASE);
    if (prev == 2)
        (void)sys_futex_wake((void *)&m->state, 1);
}

void sys_cond_init(SysCond *c) {
    __atomic_store_n(&c->seq, 0u, __ATOMIC_RELAXED);
}

void sys_cond_wait(SysCond *c, SysMutex *m) {
    u32 seq = __atomic_load_n(&c->seq, __ATOMIC_RELAXED);
    sys_mutex_unlock(m);
    (void)sys_futex_wait((void *)&c->seq, (i32)seq);
    sys_mutex_lock(m);
}

bool sys_cond_wait_timeout_ns(SysCond *c, SysMutex *m, u64 timeout_ns) {
    u32 seq = __atomic_load_n(&c->seq, __ATOMIC_RELAXED);
    sys_mutex_unlock(m);
#if defined(__linux__)
    SysTimespec ts;
    ts.tv_sec  = (i64)(timeout_ns / 1000000000ull);
    ts.tv_nsec = (i64)(timeout_ns % 1000000000ull);
    i32 r = (i32)sys_call6(SYS_FUTEX, (i64)(uintptr_t)&c->seq, FUTEX_WAIT_PRIVATE,
                           (u32)seq, (i64)(uintptr_t)&ts, 0, 0);
    sys_mutex_lock(m);
    return r != -110; // -ETIMEDOUT
#else
    bool ok = sys_futex_wait_timeout_ns((void *)&c->seq, (i32)seq, timeout_ns);
    sys_mutex_lock(m);
    return ok;
#endif
}

bool sys_once_enter(i32 *state) {
    if (__atomic_load_n(state, __ATOMIC_ACQUIRE) == 2)
        return false;
    for (;;) {
        i32 expected = 0;
        if (__atomic_compare_exchange_n(state, &expected, 1, false,
                                        __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE))
            return true;
        if (expected == 2)
            return false;
        if (expected == 1) {
            i32 e1 = 1;
            __atomic_compare_exchange_n(state, &e1, 3, false,
                                        __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
            expected = __atomic_load_n(state, __ATOMIC_ACQUIRE);
            if (expected == 2)
                return false;
        }
        if (expected == 3)
            (void)sys_futex_wait((void *)state, 3);
    }
}

void sys_once_finish(i32 *state) {
    i32 prev = __atomic_exchange_n(state, 2, __ATOMIC_RELEASE);
    if (prev == 3)
        (void)sys_futex_wake((void *)state, INT_MAX);
}

void sys_once_abort(i32 *state) {
    i32 prev = __atomic_exchange_n(state, 0, __ATOMIC_RELEASE);
    if (prev == 3)
        (void)sys_futex_wake((void *)state, INT_MAX);
}

void sys_cond_signal(SysCond *c) {
    __atomic_fetch_add(&c->seq, 1u, __ATOMIC_RELEASE);
    (void)sys_futex_wake((void *)&c->seq, 1);
}

void sys_cond_broadcast(SysCond *c) {
    __atomic_fetch_add(&c->seq, 1u, __ATOMIC_RELEASE);
    (void)sys_futex_wake((void *)&c->seq, INT_MAX);
}

void sys_rwlock_init(SysRwLock *rw) {
    __atomic_store_n(&rw->state, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&rw->waiters, 0, __ATOMIC_RELAXED);
}

bool sys_rwlock_try_rdlock(SysRwLock *rw) {
    i32 s = __atomic_load_n(&rw->state, __ATOMIC_RELAXED);
    while (s >= 0) {
        if (__atomic_compare_exchange_n(&rw->state, &s, s + 1, true,
                                        __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
            return true;
    }
    return false;
}

void sys_rwlock_rdlock(SysRwLock *rw) {
    for (;;) {
        i32 s = __atomic_load_n(&rw->state, __ATOMIC_ACQUIRE);
        if (s >= 0) {
            if (__atomic_compare_exchange_n(&rw->state, &s, s + 1, true,
                                            __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
                return;
            continue;
        }
        __atomic_fetch_add(&rw->waiters, 1, __ATOMIC_SEQ_CST);
        if (__atomic_load_n(&rw->state, __ATOMIC_SEQ_CST) == s)
            (void)sys_futex_wait((void *)&rw->state, s);
        __atomic_fetch_sub(&rw->waiters, 1, __ATOMIC_RELAXED);
    }
}

void sys_rwlock_rdunlock(SysRwLock *rw) {
    i32 prev = __atomic_fetch_sub(&rw->state, 1, __ATOMIC_SEQ_CST);
    if (prev == 1 && __atomic_load_n(&rw->waiters, __ATOMIC_SEQ_CST) > 0)
        (void)sys_futex_wake((void *)&rw->state, INT_MAX);
}

bool sys_rwlock_try_wrlock(SysRwLock *rw) {
    i32 expected = 0;
    return __atomic_compare_exchange_n(&rw->state, &expected, -1, false,
                                       __ATOMIC_ACQUIRE, __ATOMIC_RELAXED);
}

void sys_rwlock_wrlock(SysRwLock *rw) {
    for (;;) {
        i32 expected = 0;
        if (__atomic_compare_exchange_n(&rw->state, &expected, -1, false,
                                        __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
            return;
        __atomic_fetch_add(&rw->waiters, 1, __ATOMIC_SEQ_CST);
        if (__atomic_load_n(&rw->state, __ATOMIC_SEQ_CST) == expected)
            (void)sys_futex_wait((void *)&rw->state, expected);
        __atomic_fetch_sub(&rw->waiters, 1, __ATOMIC_RELAXED);
    }
}

void sys_rwlock_wrunlock(SysRwLock *rw) {
    __atomic_store_n(&rw->state, 0, __ATOMIC_SEQ_CST);
    if (__atomic_load_n(&rw->waiters, __ATOMIC_SEQ_CST) > 0)
        (void)sys_futex_wake((void *)&rw->state, INT_MAX);
}

#if defined(__linux__)

extern i64 sys_clone_thread_tls(u64 flags, void *stack_top, i32 *ptid, i32 *ctid,
                                void *tls, void (*fn)(void *), void *arg);

void sys_sleep_ns(u64 ns) {
    SysTimespec req = { (i64)(ns / 1000000000ull), (i64)(ns % 1000000000ull) };
    SysTimespec rem = { 0, 0 };
    while (sys_call2(SYS_NANOSLEEP, (i64)(uintptr_t)&req, (i64)(uintptr_t)&rem) == -EINTR)
        req = rem;
}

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

typedef struct ThreadStartPack {
    void (*fn)(void *);
    void  *arg;
} ThreadStartPack;

static void cpp_thread_trampoline(void *raw) {
    ThreadStartPack *pack = (ThreadStartPack *)raw;
    void (*fn)(void *) = pack->fn;
    void *arg = pack->arg;
    sys_free(pack);
    fn(arg);
    cpp_run_thread_dtors();
}

typedef struct ThreadCtrl {
    void              *stack_base;
    usize              stack_size;
    void              *tls_map_base;
    usize              tls_map_size;
    i32                tid_futex;
    struct ThreadCtrl *next_detached;
} ThreadCtrl;

static SysSpinlock g_detached_lock = {0};
static ThreadCtrl *g_detached_head = nullptr;

static void reap_detached_threads(void) {
    if (!__atomic_load_n(&g_detached_head, __ATOMIC_ACQUIRE))
        return;
    ThreadCtrl *reaped = nullptr;
    sys_spin_lock(&g_detached_lock);
    ThreadCtrl **pp = &g_detached_head;
    while (*pp) {
        ThreadCtrl *c = *pp;
        if (__atomic_load_n(&c->tid_futex, __ATOMIC_ACQUIRE) == 0) {
            *pp = c->next_detached;
            c->next_detached = reaped;
            reaped = c;
        } else {
            pp = &c->next_detached;
        }
    }
    sys_spin_unlock(&g_detached_lock);
    while (reaped) {
        ThreadCtrl *nx = reaped->next_detached;
        cpp_tls_free_block(reaped->tls_map_base, reaped->tls_map_size);
        (void)sys_munmap(reaped->stack_base, reaped->stack_size);
        sys_free(reaped);
        reaped = nx;
    }
}

bool sys_thread_spawn(SysThread *t, void (*fn)(void *), void *arg, usize stack_size) {
    t->handle = nullptr;
    t->tid = 0;
    reap_detached_threads();
    constexpr usize PAGE = SYS_PAGE_SIZE;
    if (stack_size < 256u * 1024u)
        stack_size = 8u * 1024u * 1024u;
    stack_size = (stack_size + PAGE - 1u) & ~(PAGE - 1u);
    usize map_size = stack_size + PAGE;

    u8 *base = (u8 *)sys_mmap(nullptr, map_size, PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!base)
        return false;
    (void)sys_mprotect(base, PAGE, PROT_NONE);

    void *tls_map = nullptr;
    usize tls_sz = 0;
    void *tp = cpp_tls_alloc_block(&tls_map, &tls_sz);
    if (!tp) {
        (void)sys_munmap(base, map_size);
        return false;
    }

    ThreadStartPack *pack = (ThreadStartPack *)sys_alloc(sizeof(ThreadStartPack));
    ThreadCtrl *ctrl = (ThreadCtrl *)sys_alloc(sizeof(ThreadCtrl));
    if (!pack || !ctrl) {
        sys_free(pack);
        sys_free(ctrl);
        cpp_tls_free_block(tls_map, tls_sz);
        (void)sys_munmap(base, map_size);
        return false;
    }
    pack->fn = fn;
    pack->arg = arg;

    ctrl->stack_base    = base;
    ctrl->stack_size    = map_size;
    ctrl->tls_map_base  = tls_map;
    ctrl->tls_map_size  = tls_sz;
    ctrl->next_detached = nullptr;
    __atomic_store_n(&ctrl->tid_futex, 1, __ATOMIC_RELEASE);

    void *stack_top = base + map_size;
    u64 flags = CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_SIGHAND | CLONE_THREAD |
                CLONE_SYSVSEM | CLONE_PARENT_SETTID | CLONE_CHILD_CLEARTID |
                CLONE_CHILD_SETTID | 0x00080000ull /* CLONE_SETTLS */;
    i32 ptid = 0;
    i64 r = sys_clone_thread_tls(flags, stack_top, &ptid, &ctrl->tid_futex, tp,
                                 cpp_thread_trampoline, pack);
    if (r < 0) {
        sys_free(pack);
        sys_free(ctrl);
        cpp_tls_free_block(tls_map, tls_sz);
        (void)sys_munmap(base, map_size);
        return false;
    }
    t->handle = ctrl;
    t->tid = (u64)r;
    return true;
}

void sys_thread_join(SysThread *t) {
    if (!t || !t->handle)
        return;
    ThreadCtrl *ctrl = (ThreadCtrl *)t->handle;
    t->handle = nullptr;
    t->tid = 0;
    for (;;) {
        i32 v = __atomic_load_n(&ctrl->tid_futex, __ATOMIC_ACQUIRE);
        if (v == 0)
            break;
        (void)sys_futex_wait_shared((void *)&ctrl->tid_futex, v);
    }
    cpp_tls_free_block(ctrl->tls_map_base, ctrl->tls_map_size);
    (void)sys_munmap(ctrl->stack_base, ctrl->stack_size);
    sys_free(ctrl);
    reap_detached_threads();
}

void sys_thread_detach(SysThread *t) {
    if (!t || !t->handle)
        return;
    ThreadCtrl *ctrl = (ThreadCtrl *)t->handle;
    t->handle = nullptr;
    t->tid = 0;
    if (__atomic_load_n(&ctrl->tid_futex, __ATOMIC_ACQUIRE) == 0) {
        cpp_tls_free_block(ctrl->tls_map_base, ctrl->tls_map_size);
        (void)sys_munmap(ctrl->stack_base, ctrl->stack_size);
        sys_free(ctrl);
    } else {
        sys_spin_lock(&g_detached_lock);
        ctrl->next_detached = g_detached_head;
        __atomic_store_n(&g_detached_head, ctrl, __ATOMIC_RELEASE);
        sys_spin_unlock(&g_detached_lock);
    }
    reap_detached_threads();
}

#endif // __linux__

// ============================================================================
// Wait-free atomic-chunk parallel worker pool (used by Zero-CRT EXR codec)
// ============================================================================

typedef struct JobParams {
    i64                start;
    u64                total;
    u64                chunk;
    SysParallelRangeFn fn;
    void              *ctx;
} JobParams;

static i32      g_pool_nthreads = 1;
static SysThread *g_pool_threads = nullptr;
static u64      g_pool_worker_os_tids[256];
static i32      g_pool_starting = 0;
static i32      g_pool_shutdown = 0;
static SysMutex g_pool_mutex;
static SysParallelForHook      g_parallel_for_hook = nullptr;
static SysParallelNThreadsHook g_parallel_nthreads_hook = nullptr;

void sys_parallel_set_hooks(SysParallelForHook for_hook, SysParallelNThreadsHook nthreads_hook) {
    __atomic_store_n(&g_parallel_for_hook, for_hook, __ATOMIC_RELEASE);
    __atomic_store_n(&g_parallel_nthreads_hook, nthreads_hook, __ATOMIC_RELEASE);
}

alignas(64) static i32 g_job_epoch  = 0;
alignas(64) static i32 g_job_active = 0;
alignas(64) static u64 g_job_next   = 0;
alignas(64) static JobParams g_job_params;

i32 sys_parallel_tid(void) {
    if (!g_pool_threads || g_pool_nthreads <= 1)
        return 0;
    u64 me = sys_current_tid();
    i32 nbg = g_pool_nthreads - 1;
    for (i32 i = 0; i < nbg; ++i) {
        if (__atomic_load_n(&g_pool_worker_os_tids[i], __ATOMIC_RELAXED) == me)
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
        u64 off = __atomic_fetch_add(&g_job_next, chunk, __ATOMIC_RELAXED);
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
        __atomic_store_n(&g_pool_worker_os_tids[tid - 1], sys_current_tid(), __ATOMIC_RELEASE);
    i32 rem_start = __atomic_sub_fetch(&g_pool_starting, 1, __ATOMIC_ACQ_REL);
    if (rem_start == 0)
        (void)sys_futex_wake((void *)&g_pool_starting, INT_MAX);
    i32 seen = 0;
    for (;;) {
        i32 cur = __atomic_load_n(&g_job_epoch, __ATOMIC_ACQUIRE);
        if (cur == seen) {
            bool woke = false;
            for (int spin = 0; spin < 1024; ++spin) {
                sys_cpu_relax();
                cur = __atomic_load_n(&g_job_epoch, __ATOMIC_ACQUIRE);
                if (cur != seen) { woke = true; break; }
            }
            if (!woke) {
                if (__atomic_load_n(&g_pool_shutdown, __ATOMIC_ACQUIRE) != 0)
                    return;
                (void)sys_futex_wait((void *)&g_job_epoch, seen);
                continue;
            }
        }
        if (__atomic_load_n(&g_pool_shutdown, __ATOMIC_ACQUIRE) != 0)
            return;
        run_job_chunks(tid);
        i32 prev = __atomic_sub_fetch(&g_job_active, 1, __ATOMIC_ACQ_REL);
        if (prev == 0)
            (void)sys_futex_wake((void *)&g_job_active, INT_MAX);
        seen = cur;
    }
}

void sys_parallel_cleanup(void) {
    if (!g_pool_threads) {
        g_pool_nthreads = 1;
        return;
    }
    __atomic_store_n(&g_pool_shutdown, 1, __ATOMIC_RELEASE);
    __atomic_fetch_add(&g_job_epoch, 1, __ATOMIC_ACQ_REL);
    (void)sys_futex_wake((void *)&g_job_epoch, INT_MAX);
    i32 nbg = g_pool_nthreads - 1;
    for (i32 i = 0; i < nbg; ++i)
        sys_thread_join(&g_pool_threads[i]);
    sys_free(g_pool_threads);
    g_pool_threads = nullptr;
    g_pool_nthreads = 1;
    for (i32 i = 0; i < nbg && i < 256; ++i)
        __atomic_store_n(&g_pool_worker_os_tids[i], 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_pool_starting, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_pool_shutdown, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_job_epoch, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_job_active, 0, __ATOMIC_RELAXED);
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
    if (!g_pool_threads) { g_pool_nthreads = 1; return; }
    __atomic_store_n(&g_pool_shutdown, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_job_epoch, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_pool_starting, nbg, __ATOMIC_RELEASE);
    i32 spawned = 0;
    for (i32 i = 0; i < nbg; ++i) {
        if (!sys_thread_spawn(&g_pool_threads[i], worker_entry, (void *)(uintptr_t)(i + 1),
                              8u * 1024u * 1024u)) {
            __atomic_fetch_sub(&g_pool_starting, nbg - i, __ATOMIC_ACQ_REL);
            break;
        }
        ++spawned;
    }
    g_pool_nthreads = spawned + 1;
    for (;;) {
        i32 rem = __atomic_load_n(&g_pool_starting, __ATOMIC_ACQUIRE);
        if (rem <= 0) break;
        (void)sys_futex_wait((void *)&g_pool_starting, rem);
    }
}

i32 sys_parallel_nthreads(void) {
    SysParallelNThreadsHook h = __atomic_load_n(&g_parallel_nthreads_hook, __ATOMIC_ACQUIRE);
    return h ? h() : g_pool_nthreads;
}

void sys_parallel_for(i64 start, i64 end, i64 chunk, SysParallelRangeFn fn, void *ctx) {
    if (end <= start) return;
    SysParallelForHook h = __atomic_load_n(&g_parallel_for_hook, __ATOMIC_ACQUIRE);
    if (h) {
        h(start, end, chunk, fn, ctx);
        return;
    }
    if (chunk < 1) chunk = 1;
    u64 total = (u64)(end - start);
    if (g_pool_nthreads <= 1 || total <= (u64)chunk) {
        fn(start, end, sys_parallel_tid(), ctx);
        return;
    }
    if (!sys_mutex_trylock(&g_pool_mutex)) {
        fn(start, end, sys_parallel_tid(), ctx);
        return;
    }
    i32 nbg = g_pool_nthreads - 1;
    g_job_params.start = start;
    g_job_params.total = total;
    g_job_params.chunk = (u64)chunk;
    g_job_params.fn    = fn;
    g_job_params.ctx   = ctx;
    __atomic_store_n(&g_job_next, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_job_active, nbg, __ATOMIC_RELEASE);
    __atomic_fetch_add(&g_job_epoch, 1, __ATOMIC_ACQ_REL);
    (void)sys_futex_wake((void *)&g_job_epoch, INT_MAX);
    run_job_chunks(0);
    for (;;) {
        i32 rem = __atomic_load_n(&g_job_active, __ATOMIC_ACQUIRE);
        if (rem == 0) break;
        bool done = false;
        for (int spin = 0; spin < 512; ++spin) {
            sys_cpu_relax();
            rem = __atomic_load_n(&g_job_active, __ATOMIC_ACQUIRE);
            if (rem == 0) { done = true; break; }
        }
        if (done) break;
        (void)sys_futex_wait((void *)&g_job_active, rem);
    }
    sys_mutex_unlock(&g_pool_mutex);
}

typedef struct Par2DCtx {
    i32 x0, y0, x1, y1, tile_w, tile_h, nx;
    SysParallel2DFn fn;
    void *ctx;
} Par2DCtx;

static void par_2d_trampoline(i64 s, i64 e, i32 tid, void *raw) {
    const Par2DCtx *c = (const Par2DCtx *)raw;
    for (i64 idx = s; idx < e; ++idx) {
        i32 tx = (i32)(idx % c->nx);
        i32 ty = (i32)(idx / c->nx);
        i32 bx0 = c->x0 + tx * c->tile_w;
        i32 by0 = c->y0 + ty * c->tile_h;
        c->fn(bx0, by0, i32_min(bx0 + c->tile_w, c->x1), i32_min(by0 + c->tile_h, c->y1), tid, c->ctx);
    }
}

void sys_parallel_for_2d(i32 x0, i32 y0, i32 x1, i32 y1, i32 tile_w, i32 tile_h,
                         SysParallel2DFn fn, void *ctx) {
    if (x1 <= x0 || y1 <= y0) return;
    if (tile_w < 1) tile_w = 16;
    if (tile_h < 1) tile_h = 16;
    i32 nx = (x1 - x0 + tile_w - 1) / tile_w;
    i32 ny = (y1 - y0 + tile_h - 1) / tile_h;
    Par2DCtx pctx = {x0, y0, x1, y1, tile_w, tile_h, nx, fn, ctx};
    sys_parallel_for(0, (i64)nx * (i64)ny, 1, par_2d_trampoline, &pctx);
}
