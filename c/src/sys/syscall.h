// c/src/sys/syscall.h — Raw Linux x86-64 syscalls (Zero-CRT, Zero-libc).
#pragma once

#include "types.h"

enum : i64 {
    SYS_READ              = 0,
    SYS_WRITE             = 1,
    SYS_CLOSE             = 3,
    SYS_FSTAT             = 5,
    SYS_LSEEK             = 8,
    SYS_MMAP              = 9,
    SYS_MPROTECT          = 10,
    SYS_MUNMAP            = 11,
    SYS_SCHED_YIELD       = 24,
    SYS_MREMAP            = 25,
    SYS_MADVISE           = 28,
    SYS_NANOSLEEP         = 35,
    SYS_CLONE             = 56,
    SYS_EXIT              = 60,
    SYS_GETCWD            = 79,
    SYS_CHDIR             = 80,
    SYS_FCHMOD            = 91,
    SYS_GETTID            = 186,
    SYS_FUTEX             = 202,
    SYS_SCHED_GETAFFINITY = 204,
    SYS_GETDENTS64        = 217,
    SYS_CLOCK_GETTIME     = 228,
    SYS_EXIT_GROUP        = 231,
    SYS_OPENAT            = 257,
    SYS_MKDIRAT           = 258,
    SYS_UNLINKAT          = 263,
    SYS_READLINKAT        = 267,
    SYS_FACCESSAT         = 269,
    SYS_RENAMEAT2         = 316,
    SYS_STATX             = 332,
};

enum : i32 {
    AT_FDCWD       = -100,
    F_OK           = 0,
    R_OK           = 4,
    O_RDONLY       = 0,
    O_WRONLY       = 1,
    O_RDWR         = 2,
    O_CREAT        = 0100,
    O_TRUNC        = 01000,
    O_APPEND       = 02000,
    O_DIRECTORY    = 0200000,
    O_CLOEXEC      = 02000000,

    SEEK_SET       = 0,
    SEEK_CUR       = 1,
    SEEK_END       = 2,

    PROT_NONE      = 0,
    PROT_READ      = 1,
    PROT_WRITE     = 2,
    MAP_SHARED     = 0x01,
    MAP_PRIVATE    = 0x02,
    MAP_ANONYMOUS  = 0x20,
    MAP_NORESERVE  = 0x4000,
    MREMAP_MAYMOVE = 1,
    MADV_WILLNEED  = 3,
    MADV_DONTNEED  = 4,
    MADV_HUGEPAGE  = 14,

    FUTEX_WAIT         = 0,
    FUTEX_WAKE         = 1,
    FUTEX_WAIT_PRIVATE = 128,
    FUTEX_WAKE_PRIVATE = 129,

    CLOCK_MONOTONIC = 1,

    EINTR  = 4,
    EAGAIN = 11,
};

enum : u64 {
    CLONE_VM             = 0x00000100ull,
    CLONE_FS             = 0x00000200ull,
    CLONE_FILES          = 0x00000400ull,
    CLONE_SIGHAND        = 0x00000800ull,
    CLONE_THREAD         = 0x00010000ull,
    CLONE_SYSVSEM        = 0x00040000ull,
    CLONE_PARENT_SETTID  = 0x00100000ull,
    CLONE_CHILD_CLEARTID = 0x00200000ull,
    CLONE_CHILD_SETTID   = 0x01000000ull,
};

// Linux x86-64 struct stat (144 bytes)
typedef struct {
    u64 st_dev;
    u64 st_ino;
    u64 st_nlink;
    u32 st_mode;
    u32 st_uid;
    u32 st_gid;
    u32 _pad0;
    u64 st_rdev;
    i64 st_size;
    i64 st_blksize;
    i64 st_blocks;
    i64 st_atime;
    i64 st_atime_nsec;
    i64 st_mtime;
    i64 st_mtime_nsec;
    i64 st_ctime;
    i64 st_ctime_nsec;
    i64 _unused[3];
} SysStat;
static_assert(sizeof(SysStat) == 144, "SysStat size mismatch for Linux x86-64");

typedef struct {
    i64 tv_sec;
    i64 tv_nsec;
} SysTimespec;

PBRT_INLINE i64 sys_call0(i64 nr) {
    i64 ret;
    __asm__ volatile("syscall" : "=a"(ret) : "a"(nr) : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE i64 sys_call1(i64 nr, i64 a1) {
    i64 ret;
    __asm__ volatile("syscall" : "=a"(ret) : "a"(nr), "D"(a1) : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE i64 sys_call2(i64 nr, i64 a1, i64 a2) {
    i64 ret;
    __asm__ volatile("syscall" : "=a"(ret) : "a"(nr), "D"(a1), "S"(a2) : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE i64 sys_call3(i64 nr, i64 a1, i64 a2, i64 a3) {
    i64 ret;
    __asm__ volatile("syscall"
                     : "=a"(ret)
                     : "a"(nr), "D"(a1), "S"(a2), "d"(a3)
                     : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE i64 sys_call4(i64 nr, i64 a1, i64 a2, i64 a3, i64 a4) {
    i64 ret;
    register i64 r10 __asm__("r10") = a4;
    __asm__ volatile("syscall"
                     : "=a"(ret)
                     : "a"(nr), "D"(a1), "S"(a2), "d"(a3), "r"(r10)
                     : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE i64 sys_call5(i64 nr, i64 a1, i64 a2, i64 a3, i64 a4, i64 a5) {
    i64 ret;
    register i64 r10 __asm__("r10") = a4;
    register i64 r8  __asm__("r8")  = a5;
    __asm__ volatile("syscall"
                     : "=a"(ret)
                     : "a"(nr), "D"(a1), "S"(a2), "d"(a3), "r"(r10), "r"(r8)
                     : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE i64 sys_call6(i64 nr, i64 a1, i64 a2, i64 a3, i64 a4, i64 a5, i64 a6) {
    i64 ret;
    register i64 r10 __asm__("r10") = a4;
    register i64 r8  __asm__("r8")  = a5;
    register i64 r9  __asm__("r9")  = a6;
    __asm__ volatile("syscall"
                     : "=a"(ret)
                     : "a"(nr), "D"(a1), "S"(a2), "d"(a3), "r"(r10), "r"(r8), "r"(r9)
                     : "rcx", "r11", "memory");
    return ret;
}

PBRT_INLINE void sys_cpu_relax(void) {
    __asm__ volatile("pause" ::: "memory");
}

// Enable FTZ (bit 15) and DAZ (bit 6) in MXCSR to prevent E-core subnormal stalls if desired,
// or read/write MXCSR cleanly.
PBRT_INLINE u32 sys_get_mxcsr(void) {
    u32 m;
    __asm__ volatile("stmxcsr %0" : "=m"(m));
    return m;
}

PBRT_INLINE void sys_set_mxcsr(u32 m) {
    __asm__ volatile("ldmxcsr %0" :: "m"(m));
}

PBRT_INLINE isize sys_read(i32 fd, void *buf, usize len) {
    return (isize)sys_call3(SYS_READ, fd, (i64)(uintptr_t)buf, (i64)len);
}

PBRT_INLINE isize sys_write(i32 fd, const void *buf, usize len) {
    return (isize)sys_call3(SYS_WRITE, fd, (i64)(uintptr_t)buf, (i64)len);
}

PBRT_INLINE i32 sys_close(i32 fd) {
    return (i32)sys_call1(SYS_CLOSE, fd);
}

PBRT_INLINE i32 sys_openat(i32 dirfd, const char *path, i32 flags, u32 mode) {
    return (i32)sys_call4(SYS_OPENAT, dirfd, (i64)(uintptr_t)path, flags, mode);
}

PBRT_INLINE i32 sys_faccessat(i32 dirfd, const char *path, i32 mode) {
    return (i32)sys_call3(SYS_FACCESSAT, dirfd, (i64)(uintptr_t)path, mode);
}

PBRT_INLINE i32 sys_fstat(i32 fd, SysStat *st) {
    return (i32)sys_call2(SYS_FSTAT, fd, (i64)(uintptr_t)st);
}

PBRT_INLINE i64 sys_lseek(i32 fd, i64 off, i32 whence) {
    return sys_call3(SYS_LSEEK, fd, off, whence);
}

PBRT_INLINE void *sys_mmap(void *addr, usize len, i32 prot, i32 flags, i32 fd, i64 off) {
    i64 r = sys_call6(SYS_MMAP, (i64)(uintptr_t)addr, (i64)len, prot, flags, fd, off);
    if (r < 0 && r >= -4095)
        return nullptr;
    return (void *)(uintptr_t)r;
}

PBRT_INLINE i32 sys_munmap(void *addr, usize len) {
    return (i32)sys_call2(SYS_MUNMAP, (i64)(uintptr_t)addr, (i64)len);
}

PBRT_INLINE void *sys_mremap(void *old_addr, usize old_len, usize new_len, i32 flags) {
    i64 r = sys_call4(SYS_MREMAP, (i64)(uintptr_t)old_addr, (i64)old_len, (i64)new_len, flags);
    if (r < 0 && r >= -4095)
        return nullptr;
    return (void *)(uintptr_t)r;
}

PBRT_INLINE i32 sys_mprotect(void *addr, usize len, i32 prot) {
    return (i32)sys_call3(SYS_MPROTECT, (i64)(uintptr_t)addr, (i64)len, prot);
}

PBRT_INLINE i32 sys_madvise(void *addr, usize len, i32 advice) {
    return (i32)sys_call3(SYS_MADVISE, (i64)(uintptr_t)addr, (i64)len, advice);
}

PBRT_INLINE i32 sys_unlinkat(i32 dirfd, const char *path, i32 flags) {
    return (i32)sys_call3(SYS_UNLINKAT, dirfd, (i64)(uintptr_t)path, flags);
}

PBRT_INLINE i32 sys_mkdirat(i32 dirfd, const char *path, u32 mode) {
    return (i32)sys_call3(SYS_MKDIRAT, dirfd, (i64)(uintptr_t)path, mode);
}

PBRT_INLINE isize sys_getcwd(char *buf, usize size) {
    return (isize)sys_call2(SYS_GETCWD, (i64)(uintptr_t)buf, (i64)size);
}

PBRT_INLINE i32 sys_gettid(void) {
    return (i32)sys_call0(SYS_GETTID);
}

PBRT_INLINE void sys_sched_yield(void) {
    (void)sys_call0(SYS_SCHED_YIELD);
}

PBRT_INLINE i32 sys_futex_wait(void *addr, i32 expected) {
    return (i32)sys_call6(SYS_FUTEX, (i64)(uintptr_t)addr, FUTEX_WAIT_PRIVATE, (u32)expected, 0, 0, 0);
}

PBRT_INLINE i32 sys_futex_wait_shared(void *addr, i32 expected) {
    return (i32)sys_call6(SYS_FUTEX, (i64)(uintptr_t)addr, FUTEX_WAIT, (u32)expected, 0, 0, 0);
}

PBRT_INLINE i32 sys_futex_wake(void *addr, i32 count) {
    return (i32)sys_call6(SYS_FUTEX, (i64)(uintptr_t)addr, FUTEX_WAKE_PRIVATE, (u32)count, 0, 0, 0);
}

PBRT_INLINE i64 sys_sched_getaffinity(i32 pid, usize cpusetsize, void *mask) {
    return sys_call3(SYS_SCHED_GETAFFINITY, pid, (i64)cpusetsize, (i64)(uintptr_t)mask);
}

PBRT_NORETURN PBRT_INLINE void sys_exit_group(i32 code) {
    sys_call1(SYS_EXIT_GROUP, code);
    __builtin_unreachable();
}

PBRT_INLINE u64 sys_clock_monotonic_ns(void) {
    SysTimespec ts = {0, 0};
    if (sys_call2(SYS_CLOCK_GETTIME, CLOCK_MONOTONIC, (i64)(uintptr_t)&ts) < 0) {
        static const char msg[] = "clock_gettime(CLOCK_MONOTONIC) failed\n";
        sys_write(2, msg, sizeof(msg) - 1);
        sys_exit_group(1);
    }
    return (u64)ts.tv_sec * 1000000000ull + (u64)ts.tv_nsec;
}

extern i64 sys_clone_thread(u64 flags, void *stack_top, i32 *ptid, i32 *ctid,
                            void (*fn)(void *), void *arg);
