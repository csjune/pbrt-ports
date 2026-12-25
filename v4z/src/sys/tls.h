// v4z/src/sys/tls.h — Zero-CRT Thread-Local Storage, TCB, thread_errno, and thread_atexit.
#pragma once

#include "types.h"

V4Z_EXTERN_C_BEGIN

typedef void (*V4zDtorFn)(void *arg);

typedef struct V4zTcb {
    struct V4zTcb *self;          // x86-64 %fs:0 must point to itself (Variant II)
    void          *map_base;      // mmap base for unmapping on exit
    usize          map_size;      // total mmap size
    void          *dtors_head;    // singly-linked list of thread_atexit entries
    i32            thread_errno;  // per-thread errno
    u32            tid_cached;    // optional cached thread id
} V4zTcb;

// Linux: allocate and initialize a fresh TLS block + TCB from PT_TLS metadata.
// Caller must set FS/TPIDR (main thread) or pass returned tcb as `tls` to CLONE_SETTLS.
void *v4z_tls_alloc_block(void **out_map_base, usize *out_map_size);
void  v4z_tls_free_block(void *map_base, usize map_size);
V4zTcb *v4z_tls_current(void);
void  v4z_tls_set_current(void *tcb);

// Per-thread errno & destructors (works across all 5 targets)
i32  *v4z_errno_ptr(void);
i32   v4z_thread_atexit_reg(V4zDtorFn dtor, void *obj, void *dso);
void  v4z_run_thread_dtors(void);

// Atexit / __cxa_atexit registry
i32   v4z_cxa_atexit(V4zDtorFn fn, void *arg, void *dso);
void  v4z_cxa_finalize(void *dso);

// Run C++ static initializers (called from startup)
void  v4z_run_init_array(void);

V4Z_EXTERN_C_END
