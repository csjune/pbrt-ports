// cpp/src/sys/cxx_abi.cpp — Minimal Zero-CRT C++20 ABI runtime:
// operator new/delete, __cxa_pure_virtual, __cxa_guard_*, __cxa_atexit, __cxa_thread_atexit.
#include "sys/io_fmt.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/thread.h"
#include "sys/tls.h"

#include <new>

extern "C" {

static void cpp_abi_panic(const char *msg) __attribute__((noreturn));
static void cpp_abi_panic(const char *msg) {
    sys_write_all(2, msg, strlen(msg));
    sys_exit_group(134);
}

void *__dso_handle = &__dso_handle;

// ============================================================================
// Pure / deleted virtual traps
// ============================================================================

void __cxa_pure_virtual(void) {
    cpp_abi_panic("cpp: fatal: pure virtual function called\n");
}

void __cxa_deleted_virtual(void) {
    cpp_abi_panic("cpp: fatal: deleted virtual function called\n");
}

#ifdef _WIN32
__attribute__((used)) int _purecall(void) {
    cpp_abi_panic("cpp: fatal: _purecall invoked\n");
}
#endif

// ============================================================================
// Static local initialization guards (thread-safe via mutex + condvar)
// ============================================================================

static SysMutex g_guard_mutex = { 0 };
static SysCond  g_guard_cond  = { 0 };

int __cxa_guard_acquire(u64 *guard) {
    u8 *b = (u8 *)guard;
    if (__atomic_load_n(&b[0], __ATOMIC_ACQUIRE) == 1)
        return 0;
    sys_mutex_lock(&g_guard_mutex);
    for (;;) {
        if (__atomic_load_n(&b[0], __ATOMIC_ACQUIRE) == 1) {
            sys_mutex_unlock(&g_guard_mutex);
            return 0;
        }
        if (b[1] == 0) {
            b[1] = 1;
            sys_mutex_unlock(&g_guard_mutex);
            return 1;
        }
        sys_cond_wait(&g_guard_cond, &g_guard_mutex);
    }
}

void __cxa_guard_release(u64 *guard) {
    u8 *b = (u8 *)guard;
    sys_mutex_lock(&g_guard_mutex);
    b[1] = 0;
    __atomic_store_n(&b[0], 1, __ATOMIC_RELEASE);
    sys_cond_broadcast(&g_guard_cond);
    sys_mutex_unlock(&g_guard_mutex);
}

void __cxa_guard_abort(u64 *guard) {
    u8 *b = (u8 *)guard;
    sys_mutex_lock(&g_guard_mutex);
    b[1] = 0;
    sys_cond_broadcast(&g_guard_cond);
    sys_mutex_unlock(&g_guard_mutex);
}

#ifdef _WIN32
extern __declspec(thread) i32 _Init_thread_epoch;
static i32 g_init_thread_epoch = (i32)0x80000000u;

__attribute__((used)) void _Init_thread_header(i32 *pOnce) {
    sys_mutex_lock(&g_guard_mutex);
    for (;;) {
        i32 v = __atomic_load_n(pOnce, __ATOMIC_ACQUIRE);
        if (v == 0) {
            __atomic_store_n(pOnce, -1, __ATOMIC_RELEASE);
            sys_mutex_unlock(&g_guard_mutex);
            return;
        }
        if (v == -1) {
            sys_cond_wait(&g_guard_cond, &g_guard_mutex);
            continue;
        }
        _Init_thread_epoch = g_init_thread_epoch;
        sys_mutex_unlock(&g_guard_mutex);
        return;
    }
}

__attribute__((used)) void _Init_thread_footer(i32 *pOnce) {
    sys_mutex_lock(&g_guard_mutex);
    ++g_init_thread_epoch;
    i32 epoch = g_init_thread_epoch;
    __atomic_store_n(pOnce, epoch, __ATOMIC_RELEASE);
    _Init_thread_epoch = epoch;
    sys_cond_broadcast(&g_guard_cond);
    sys_mutex_unlock(&g_guard_mutex);
}

__attribute__((used)) void _Init_thread_abort(i32 *pOnce) {
    sys_mutex_lock(&g_guard_mutex);
    __atomic_store_n(pOnce, 0, __ATOMIC_RELEASE);
    sys_cond_broadcast(&g_guard_cond);
    sys_mutex_unlock(&g_guard_mutex);
}

__attribute__((used)) int __tlregdtor(void (*fn)(void)) {
    return cpp_thread_atexit_reg((CppDtorFn)fn, nullptr, nullptr);
}
#endif

// ============================================================================
// atexit / __cxa_atexit / __cxa_finalize / __cxa_thread_atexit
// ============================================================================

struct AtexitEntry {
    CppDtorFn    fn;
    void        *arg;
    void        *dso;
    AtexitEntry *next;
};

static SysMutex     g_atexit_mutex = { 0 };
static AtexitEntry *g_atexit_head  = nullptr;

int cpp_cxa_atexit(CppDtorFn fn, void *arg, void *dso) {
    if (!fn) return 0;
    AtexitEntry *e = (AtexitEntry *)sys_alloc(sizeof(AtexitEntry));
    if (!e) return -1;
    e->fn  = fn;
    e->arg = arg;
    e->dso = dso;
    sys_mutex_lock(&g_atexit_mutex);
    e->next = g_atexit_head;
    g_atexit_head = e;
    sys_mutex_unlock(&g_atexit_mutex);
    return 0;
}

void cpp_cxa_finalize(void *dso) {
    for (;;) {
        AtexitEntry *picked = nullptr;
        sys_mutex_lock(&g_atexit_mutex);
        AtexitEntry **pp = &g_atexit_head;
        while (*pp) {
            if (!dso || (*pp)->dso == dso) {
                picked = *pp;
                *pp = picked->next;
                break;
            }
            pp = &(*pp)->next;
        }
        sys_mutex_unlock(&g_atexit_mutex);
        if (!picked)
            break;
        CppDtorFn fn = picked->fn;
        void *arg = picked->arg;
        sys_free(picked);
        fn(arg);
    }
}

int __cxa_atexit(CppDtorFn fn, void *arg, void *dso) {
    return cpp_cxa_atexit(fn, arg, dso);
}

int __cxa_thread_atexit(CppDtorFn fn, void *arg, void *dso) {
    return cpp_thread_atexit_reg(fn, arg, dso);
}

int __cxa_thread_atexit_impl(CppDtorFn fn, void *arg, void *dso) {
    return cpp_thread_atexit_reg(fn, arg, dso);
}

void __stack_chk_fail(void) {
    cpp_abi_panic("cpp: fatal: stack smash detected\n");
}

} // extern "C"

// ============================================================================
// Global operator new / delete (plain, nothrow, sized, aligned)
// ============================================================================

static void *cpp_new_checked(usize size, usize align) {
    if (size == 0) size = 1;
    void *p = (align > 16) ? sys_alloc_aligned(size, align) : sys_alloc(size);
    if (!p)
        cpp_abi_panic("cpp: fatal: out of memory in operator new\n");
    return p;
}

static void *cpp_new_nothrow(usize size, usize align) {
    if (size == 0) size = 1;
    return (align > 16) ? sys_alloc_aligned(size, align) : sys_alloc(size);
}

namespace std {
const nothrow_t nothrow{};
}

void *operator new(size_t size) { return cpp_new_checked(size, 16); }
void *operator new[](size_t size) { return cpp_new_checked(size, 16); }
void *operator new(size_t size, const std::nothrow_t &) noexcept { return cpp_new_nothrow(size, 16); }
void *operator new[](size_t size, const std::nothrow_t &) noexcept { return cpp_new_nothrow(size, 16); }
void *operator new(size_t size, std::align_val_t al) { return cpp_new_checked(size, (usize)al); }
void *operator new[](size_t size, std::align_val_t al) { return cpp_new_checked(size, (usize)al); }
void *operator new(size_t size, std::align_val_t al, const std::nothrow_t &) noexcept { return cpp_new_nothrow(size, (usize)al); }
void *operator new[](size_t size, std::align_val_t al, const std::nothrow_t &) noexcept { return cpp_new_nothrow(size, (usize)al); }

void operator delete(void *p) noexcept { sys_free(p); }
void operator delete[](void *p) noexcept { sys_free(p); }
void operator delete(void *p, size_t) noexcept { sys_free(p); }
void operator delete[](void *p, size_t) noexcept { sys_free(p); }
void operator delete(void *p, const std::nothrow_t &) noexcept { sys_free(p); }
void operator delete[](void *p, const std::nothrow_t &) noexcept { sys_free(p); }
void operator delete(void *p, std::align_val_t) noexcept { sys_free(p); }
void operator delete[](void *p, std::align_val_t) noexcept { sys_free(p); }
void operator delete(void *p, size_t, std::align_val_t) noexcept { sys_free(p); }
void operator delete[](void *p, size_t, std::align_val_t) noexcept { sys_free(p); }
void operator delete(void *p, std::align_val_t, const std::nothrow_t &) noexcept { sys_free(p); }
void operator delete[](void *p, std::align_val_t, const std::nothrow_t &) noexcept { sys_free(p); }
