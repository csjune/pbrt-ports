// c/src/sys/thread.h — Multi-platform Zero-CRT threads, futex mutex, and wait-free parallel-for pool.
#pragma once

#include "types.h"

typedef struct {
#if defined(__linux__)
    void       *stack_base;
    usize       stack_size;
    _Atomic i32 tid_futex;
    i32         _pad;
#else
    void       *handle;
#endif
} SysThread;

typedef struct {
    alignas(64) _Atomic i32 state; // 0=unlocked, 1=locked uncontended, 2=locked contended
} SysMutex;

typedef struct {
    atomic_flag flag;
} SysSpinlock;

PBRT_INLINE void sys_spin_lock(SysSpinlock *s) {
    while (atomic_flag_test_and_set_explicit(&s->flag, memory_order_acquire))
        sys_cpu_relax();
}

PBRT_INLINE void sys_spin_unlock(SysSpinlock *s) {
    atomic_flag_clear_explicit(&s->flag, memory_order_release);
}

void sys_mutex_init(SysMutex *m);
void sys_mutex_lock(SysMutex *m);
void sys_mutex_unlock(SysMutex *m);

// Atomic float add via CAS loop
PBRT_INLINE void sys_atomic_add_f32(_Atomic u32 *addr, f32 delta) {
    if (delta == 0.0f) return;
    u32 old_u = atomic_load_explicit(addr, memory_order_relaxed);
    for (;;) {
        f32 nv = u32_to_f32(old_u) + delta;
        u32 new_u = f32_to_u32(nv);
        if (atomic_compare_exchange_weak_explicit(addr, &old_u, new_u,
                                                  memory_order_relaxed, memory_order_relaxed))
            return;
    }
}

PBRT_INLINE void sys_atomic_add_f64(_Atomic u64 *addr, f64 delta) {
    if (delta == 0.0) return;
    u64 old_u = atomic_load_explicit(addr, memory_order_relaxed);
    for (;;) {
        f64 nv = u64_to_f64(old_u) + delta;
        u64 new_u = f64_to_u64(nv);
        if (atomic_compare_exchange_weak_explicit(addr, &old_u, new_u,
                                                  memory_order_relaxed, memory_order_relaxed))
            return;
    }
}

PBRT_INLINE void sys_atomic_add_float(_Atomic FloatBits *addr, Float delta) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    sys_atomic_add_f64(addr, delta);
#else
    sys_atomic_add_f32(addr, delta);
#endif
}

i32  sys_num_cpus(void);
bool sys_thread_spawn(SysThread *t, void (*fn)(void *), void *arg, usize stack_size);
void sys_thread_join(SysThread *t);

// Wait-free atomic-chunk parallel worker pool (matching lml-std/thread/thread_pool.ll)
typedef void (*SysParallelRangeFn)(i64 start, i64 end, i32 tid, void *ctx);
typedef void (*SysParallel2DFn)(i32 x0, i32 y0, i32 x1, i32 y1, i32 tid, void *ctx);

void sys_parallel_init(i32 nthreads_req);
void sys_parallel_cleanup(void);
i32  sys_parallel_nthreads(void);
i32  sys_parallel_tid(void);
void sys_parallel_for(i64 start, i64 end, i64 chunk, SysParallelRangeFn fn, void *ctx);
void sys_parallel_for_2d(i32 x0, i32 y0, i32 x1, i32 y1, i32 tile_w, i32 tile_h,
                         SysParallel2DFn fn, void *ctx);
