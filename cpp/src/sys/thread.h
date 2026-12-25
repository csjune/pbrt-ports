// cpp/src/sys/thread.h — Multi-platform Zero-CRT threads (with TLS), mutex, condvar, rwlock.
#pragma once

#include "types.h"

CPP_EXTERN_C_BEGIN

typedef struct SysThread {
    void  *handle;
    u64    tid;
} SysThread;

typedef struct SysMutex {
    alignas(64) i32 state; // 0=unlocked, 1=locked uncontended, 2=locked contended
} SysMutex;

typedef struct SysCond {
    alignas(64) u32 seq;
} SysCond;

typedef struct SysRwLock {
    alignas(64) i32 state; // 0=unlocked, >0=reader count, -1=writer locked
    i32 waiters;
} SysRwLock;

typedef struct SysSpinlock {
    u8 flag;
} SysSpinlock;

PBRT_INLINE void sys_spin_lock(SysSpinlock *s) {
    while (__atomic_test_and_set(&s->flag, __ATOMIC_ACQUIRE))
        sys_cpu_relax();
}

PBRT_INLINE void sys_spin_unlock(SysSpinlock *s) {
    __atomic_clear(&s->flag, __ATOMIC_RELEASE);
}

void sys_mutex_init(SysMutex *m);
void sys_mutex_lock(SysMutex *m);
bool sys_mutex_trylock(SysMutex *m);
void sys_mutex_unlock(SysMutex *m);

void sys_cond_init(SysCond *c);
void sys_cond_wait(SysCond *c, SysMutex *m);
bool sys_cond_wait_timeout_ns(SysCond *c, SysMutex *m, u64 timeout_ns);
void sys_cond_signal(SysCond *c);
void sys_cond_broadcast(SysCond *c);

void sys_rwlock_init(SysRwLock *rw);
void sys_rwlock_rdlock(SysRwLock *rw);
bool sys_rwlock_try_rdlock(SysRwLock *rw);
void sys_rwlock_rdunlock(SysRwLock *rw);
void sys_rwlock_wrlock(SysRwLock *rw);
bool sys_rwlock_try_wrlock(SysRwLock *rw);
void sys_rwlock_wrunlock(SysRwLock *rw);

i32  sys_num_cpus(void);
bool sys_thread_spawn(SysThread *t, void (*fn)(void *), void *arg, usize stack_size);
void sys_thread_join(SysThread *t);
void sys_thread_detach(SysThread *t);
void sys_sleep_ns(u64 ns);
bool sys_once_enter(i32 *state);
void sys_once_finish(i32 *state);
void sys_once_abort(i32 *state);

// Parallel-for helper pool (optional, used by codecs/tools)
typedef void (*SysParallelRangeFn)(i64 start, i64 end, i32 tid, void *ctx);
typedef void (*SysParallel2DFn)(i32 x0, i32 y0, i32 x1, i32 y1, i32 tid, void *ctx);
typedef void (*SysParallelForHook)(i64 start, i64 end, i64 chunk, SysParallelRangeFn fn, void *ctx);
typedef i32  (*SysParallelNThreadsHook)(void);

void sys_parallel_set_hooks(SysParallelForHook for_hook, SysParallelNThreadsHook nthreads_hook);
void sys_parallel_init(i32 nthreads);
void sys_parallel_cleanup(void);
i32  sys_parallel_nthreads(void);
i32  sys_parallel_tid(void);
void sys_parallel_for(i64 start, i64 end, i64 chunk, SysParallelRangeFn fn, void *ctx);
void sys_parallel_for_2d(i32 x0, i32 y0, i32 x1, i32 y1, i32 tile_w, i32 tile_h,
                         SysParallel2DFn fn, void *ctx);

CPP_EXTERN_C_END
