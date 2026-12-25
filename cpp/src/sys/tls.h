// cpp/src/sys/tls.h — Zero-CRT Thread-Local Storage, TCB, thread_errno, and thread_atexit.
#pragma once

#include "types.h"

CPP_EXTERN_C_BEGIN

typedef void (*CppDtorFn)(void *arg);

typedef struct CppTcb {
    struct CppTcb *self;          // x86-64 %fs:0 must point to itself (Variant II)
    void          *map_base;      // mmap base for unmapping on exit
    usize          map_size;      // total mmap size
    void          *dtors_head;    // singly-linked list of thread_atexit entries
    i32            thread_errno;  // per-thread errno
    u32            tid_cached;    // optional cached thread id
} CppTcb;

// Linux: allocate and initialize a fresh TLS block + TCB from PT_TLS metadata.
// Caller must set FS/TPIDR (main thread) or pass returned tcb as `tls` to CLONE_SETTLS.
void *cpp_tls_alloc_block(void **out_map_base, usize *out_map_size);
void  cpp_tls_free_block(void *map_base, usize map_size);
CppTcb *cpp_tls_current(void);
void  cpp_tls_set_current(void *tcb);

// Per-thread errno & destructors (works across all 5 targets)
i32  *cpp_errno_ptr(void);
i32   cpp_thread_atexit_reg(CppDtorFn dtor, void *obj, void *dso);
void  cpp_run_thread_dtors(void);

// Atexit / __cxa_atexit registry
i32   cpp_cxa_atexit(CppDtorFn fn, void *arg, void *dso);
void  cpp_cxa_finalize(void *dso);

// Run C++ static initializers (called from startup)
void  cpp_run_init_array(void);

CPP_EXTERN_C_END
