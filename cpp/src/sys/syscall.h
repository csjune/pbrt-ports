// c/src/sys/syscall.h — Multi-platform Zero-CRT OS layer (Linux x86-64/aarch64, macOS arm64, Windows x64/arm64).
#pragma once

#include "types.h"

CPP_EXTERN_C_BEGIN

usize sys_page_size(void);
void  sys_set_page_size(usize ps);
#define SYS_PAGE_SIZE (sys_page_size())

typedef bool (*SysDirEntryFn)(const char *name, bool is_dir, void *ctx);

#if defined(__linux__)

enum : i32 {
    AT_FDCWD       = -100,
#ifndef F_OK
    F_OK           = 0,
    R_OK           = 4,
#endif
#ifndef O_RDONLY
    O_RDONLY       = 0,
    O_WRONLY       = 1,
    O_RDWR         = 2,
    O_CREAT        = 0100,
    O_TRUNC        = 01000,
    O_APPEND       = 02000,
#endif
#if defined(__aarch64__)
    O_DIRECTORY    = 040000,
#else
    O_DIRECTORY    = 0200000,
#endif
    O_CLOEXEC      = 02000000,

#ifndef SEEK_SET
    SEEK_SET       = 0,
    SEEK_CUR       = 1,
    SEEK_END       = 2,
#endif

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

#ifndef CLOCK_REALTIME
    CLOCK_REALTIME  = 0,
    CLOCK_MONOTONIC = 1,
#endif

    AF_INET     = 2,
    SOCK_STREAM = 1,
    SOL_SOCKET  = 1,
    SO_RCVTIMEO = 20,
    SO_SNDTIMEO = 21,
    MSG_NOSIGNAL = 0x4000,

#ifndef EINTR
    EINTR  = 4,
#endif
#ifndef EAGAIN
    EAGAIN = 11,
#endif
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

#if defined(__x86_64__)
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
    SYS_SOCKET            = 41,
    SYS_CONNECT           = 42,
    SYS_SETSOCKOPT        = 54,
    SYS_CLONE             = 56,
    SYS_EXIT              = 60,
    SYS_GETCWD            = 79,
    SYS_CHDIR             = 80,
    SYS_RENAME            = 82,
    SYS_FCHMOD            = 91,
    SYS_GETPID            = 39,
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

// Read inherited SIMD floating-point control flags (MXCSR FTZ | DAZ).
PBRT_INLINE u32 sys_get_fp_env(void) {
    u32 m;
    __asm__ volatile("stmxcsr %0" : "=m"(m));
    return m & 0x8040u;
}

#elif defined(__aarch64__)
enum : i64 {
    SYS_GETCWD            = 17,
    SYS_MKDIRAT           = 34,
    SYS_UNLINKAT          = 35,
    SYS_FACCESSAT         = 48,
    SYS_CHDIR             = 49,
    SYS_FCHMOD            = 52,
    SYS_OPENAT            = 56,
    SYS_CLOSE             = 57,
    SYS_GETDENTS64        = 61,
    SYS_GETPID            = 172,
    SYS_LSEEK             = 62,
    SYS_READ              = 63,
    SYS_WRITE             = 64,
    SYS_READLINKAT        = 78,
    SYS_FSTAT             = 80,
    SYS_EXIT              = 93,
    SYS_EXIT_GROUP        = 94,
    SYS_FUTEX             = 98,
    SYS_NANOSLEEP         = 101,
    SYS_CLOCK_GETTIME     = 113,
    SYS_SCHED_GETAFFINITY = 123,
    SYS_SCHED_YIELD       = 124,
    SYS_GETTID            = 178,
    SYS_SOCKET            = 198,
    SYS_CONNECT           = 203,
    SYS_SETSOCKOPT        = 208,
    SYS_SENDTO            = 206,
    SYS_MREMAP            = 216,
    SYS_CLONE             = 220,
    SYS_MUNMAP            = 215,
    SYS_MMAP              = 222,
    SYS_MPROTECT          = 226,
    SYS_MADVISE           = 233,
    SYS_PRLIMIT64         = 261,
    SYS_RENAMEAT2         = 276,
    SYS_STATX             = 291,
};

// Linux aarch64 (asm-generic) struct stat (128 bytes)
typedef struct {
    u64 st_dev;
    u64 st_ino;
    u32 st_mode;
    u32 st_nlink;
    u32 st_uid;
    u32 st_gid;
    u64 st_rdev;
    u64 _pad1;
    i64 st_size;
    i32 st_blksize;
    i32 _pad2;
    i64 st_blocks;
    i64 st_atime;
    i64 st_atime_nsec;
    i64 st_mtime;
    i64 st_mtime_nsec;
    i64 st_ctime;
    i64 st_ctime_nsec;
    u32 _unused4;
    u32 _unused5;
} SysStat;
static_assert(sizeof(SysStat) == 128, "SysStat size mismatch for Linux aarch64");

PBRT_INLINE i64 sys_call0(i64 nr) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0");
    __asm__ volatile("svc #0" : "=r"(x0) : "r"(x8) : "memory");
    return x0;
}

PBRT_INLINE i64 sys_call1(i64 nr, i64 a1) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0") = a1;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8) : "memory");
    return x0;
}

PBRT_INLINE i64 sys_call2(i64 nr, i64 a1, i64 a2) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0") = a1;
    register i64 x1 __asm__("x1") = a2;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1) : "memory");
    return x0;
}

PBRT_INLINE i64 sys_call3(i64 nr, i64 a1, i64 a2, i64 a3) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0") = a1;
    register i64 x1 __asm__("x1") = a2;
    register i64 x2 __asm__("x2") = a3;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
    return x0;
}

PBRT_INLINE i64 sys_call4(i64 nr, i64 a1, i64 a2, i64 a3, i64 a4) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0") = a1;
    register i64 x1 __asm__("x1") = a2;
    register i64 x2 __asm__("x2") = a3;
    register i64 x3 __asm__("x3") = a4;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

PBRT_INLINE i64 sys_call5(i64 nr, i64 a1, i64 a2, i64 a3, i64 a4, i64 a5) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0") = a1;
    register i64 x1 __asm__("x1") = a2;
    register i64 x2 __asm__("x2") = a3;
    register i64 x3 __asm__("x3") = a4;
    register i64 x4 __asm__("x4") = a5;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4) : "memory");
    return x0;
}

PBRT_INLINE i64 sys_call6(i64 nr, i64 a1, i64 a2, i64 a3, i64 a4, i64 a5, i64 a6) {
    register i64 x8 __asm__("x8") = nr;
    register i64 x0 __asm__("x0") = a1;
    register i64 x1 __asm__("x1") = a2;
    register i64 x2 __asm__("x2") = a3;
    register i64 x3 __asm__("x3") = a4;
    register i64 x4 __asm__("x4") = a5;
    register i64 x5 __asm__("x5") = a6;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
    return x0;
}

// Read inherited SIMD floating-point control flags (FPCR FZ bit 24).
PBRT_INLINE u32 sys_get_fp_env(void) {
    u64 fpcr;
    __asm__ volatile("mrs %0, fpcr" : "=r"(fpcr));
    return (u32)(fpcr & (1ull << 24));
}
#else
#error "Unsupported Linux architecture"
#endif

typedef struct {
    i64 tv_sec;
    i64 tv_nsec;
} SysTimespec;

typedef struct {
    i64 tv_sec;
    i64 tv_usec;
} SysTimeval;

typedef struct {
    u16 sin_family;
    u16 sin_port;
    u32 sin_addr;
    u8  sin_zero[8];
} SysSockAddrIn;
static_assert(sizeof(SysSockAddrIn) == 16, "SysSockAddrIn size mismatch for Linux");

PBRT_INLINE isize sys_read(i32 fd, void *buf, usize len) {
    return (isize)sys_call3(SYS_READ, fd, (i64)(uintptr_t)buf, (i64)len);
}

PBRT_INLINE isize sys_write(i32 fd, const void *buf, usize len) {
    return (isize)sys_call3(SYS_WRITE, fd, (i64)(uintptr_t)buf, (i64)len);
}

PBRT_INLINE i32 sys_close(i32 fd) {
    return (i32)sys_call1(SYS_CLOSE, fd);
}

PBRT_INLINE i32 sys_socket(i32 domain, i32 type, i32 protocol) {
    return (i32)sys_call3(SYS_SOCKET, domain, type, protocol);
}

PBRT_INLINE i32 sys_connect(i32 fd, const void *addr, u32 addrlen) {
    return (i32)sys_call3(SYS_CONNECT, fd, (i64)(uintptr_t)addr, (i64)addrlen);
}

PBRT_INLINE i32 sys_setsockopt(i32 fd, i32 level, i32 optname, const void *optval, u32 optlen) {
    return (i32)sys_call5(SYS_SETSOCKOPT, fd, level, optname, (i64)(uintptr_t)optval, (i64)optlen);
}

PBRT_INLINE i32 sys_openat(i32 dirfd, const char *path, i32 flags, u32 mode) {
    return (i32)sys_call4(SYS_OPENAT, dirfd, (i64)(uintptr_t)path, flags, mode);
}

PBRT_INLINE i32 sys_open_ro(const char *path) {
    return sys_openat(AT_FDCWD, path, O_RDONLY | O_CLOEXEC, 0);
}

PBRT_INLINE i32 sys_open_wo_trunc(const char *path) {
    return sys_openat(AT_FDCWD, path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
}

PBRT_INLINE isize sys_readlink(const char *path, char *buf, usize len) {
    return (isize)sys_call4(SYS_READLINKAT, AT_FDCWD, (i64)(uintptr_t)path,
                            (i64)(uintptr_t)buf, (i64)len);
}

PBRT_INLINE i32 sys_faccessat(i32 dirfd, const char *path, i32 mode) {
    return (i32)sys_call3(SYS_FACCESSAT, dirfd, (i64)(uintptr_t)path, mode);
}

PBRT_INLINE i32 sys_fstat(i32 fd, SysStat *st) {
    return (i32)sys_call2(SYS_FSTAT, fd, (i64)(uintptr_t)st);
}

PBRT_INLINE i64 sys_fd_size(i32 fd) {
    SysStat st;
    if (sys_fstat(fd, &st) != 0)
        return -1;
    return st.st_size;
}

PBRT_INLINE bool sys_file_id(const char *path, u64 *out_dev, u64 *out_ino) {
    *out_dev = 0;
    *out_ino = 0;
    i32 fd = sys_open_ro(path);
    if (fd < 0)
        return false;
    SysStat st;
    bool ok = (sys_fstat(fd, &st) == 0);
    if (ok) {
        *out_dev = st.st_dev;
        *out_ino = st.st_ino;
    }
    (void)sys_close(fd);
    return ok;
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

PBRT_INLINE i32 sys_unlink(const char *path) {
    return sys_unlinkat(AT_FDCWD, path, 0);
}

PBRT_INLINE i32 sys_rmdir(const char *path) {
    return sys_unlinkat(AT_FDCWD, path, 0x200);
}

PBRT_INLINE i32 sys_mkdirat(i32 dirfd, const char *path, u32 mode) {
    return (i32)sys_call3(SYS_MKDIRAT, dirfd, (i64)(uintptr_t)path, mode);
}

PBRT_INLINE i32 sys_mkdir(const char *path) {
    return sys_mkdirat(AT_FDCWD, path, 0755);
}

PBRT_INLINE isize sys_getcwd(char *buf, usize size) {
    return (isize)sys_call2(SYS_GETCWD, (i64)(uintptr_t)buf, (i64)size);
}

PBRT_INLINE i32 sys_gettid(void) {
    return (i32)sys_call0(SYS_GETTID);
}

PBRT_INLINE u64 sys_current_tid(void) {
    return (u64)(u32)sys_gettid();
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

PBRT_INLINE u64 sys_clock_realtime_ns(void) {
    SysTimespec ts = {0, 0};
    if (sys_call2(SYS_CLOCK_GETTIME, 0 /* CLOCK_REALTIME */, (i64)(uintptr_t)&ts) < 0)
        return sys_clock_monotonic_ns();
    return (u64)ts.tv_sec * 1000000000ull + (u64)ts.tv_nsec;
}

PBRT_INLINE bool sys_list_dir(const char *dir_path, SysDirEntryFn cb, void *ctx) {
    if (!dir_path || !cb)
        return false;
    i32 fd = sys_openat(AT_FDCWD, dir_path, O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
    if (fd < 0)
        return false;
    alignas(8) u8 dbuf[16384];
    for (;;) {
        i64 nread = sys_call3(SYS_GETDENTS64, fd, (i64)(uintptr_t)dbuf, (i64)sizeof(dbuf));
        if (nread < 0) {
            (void)sys_close(fd);
            return false;
        }
        if (nread == 0)
            break;
        i64 pos = 0;
        while (pos < nread) {
            u16 reclen = 0;
            __builtin_memcpy(&reclen, dbuf + pos + 16, 2);
            if (reclen < 20 || pos + reclen > nread)
                break;
            u8 d_type = dbuf[pos + 18];
            const char *dname = (const char *)(dbuf + pos + 19);
            if (!(dname[0] == '.' && (dname[1] == '\0' || (dname[1] == '.' && dname[2] == '\0')))) {
                bool is_dir = (d_type == 4);
                if (d_type == 0) {
                    i32 tfd = sys_openat(fd, dname, O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
                    if (tfd >= 0) {
                        is_dir = true;
                        (void)sys_close(tfd);
                    }
                }
                if (!cb(dname, is_dir, ctx)) {
                    (void)sys_close(fd);
                    return false;
                }
            }
            pos += reclen;
        }
    }
    (void)sys_close(fd);
    return true;
}

PBRT_INLINE i64 sys_tcp_connect(u32 ip_be, u16 port_h, i32 timeout_sec) {
    if (port_h == 0 || timeout_sec <= 0)
        return -1;
    i32 fd = sys_socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;
    SysTimeval tv = { .tv_sec = timeout_sec, .tv_usec = 0 };
    (void)sys_setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, (u32)sizeof(tv));
    (void)sys_setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, (u32)sizeof(tv));
    SysSockAddrIn addr = {};
    addr.sin_family = (u16)AF_INET;
    addr.sin_port = (u16)((port_h >> 8) | (port_h << 8));
    addr.sin_addr = ip_be;
    i32 rc;
    do {
        rc = sys_connect(fd, &addr, (u32)sizeof(addr));
    } while (rc == -EINTR);
    if (rc < 0) {
        (void)sys_close(fd);
        return -1;
    }
    return (i64)fd;
}

PBRT_INLINE bool sys_tcp_send_all(i64 sock, const u8 *data, usize len) {
    i32 fd = (i32)sock;
    usize sent = 0;
    while (sent < len) {
        isize r = sys_write(fd, data + sent, len - sent);
        if (r == -EINTR)
            continue;
        if (r <= 0)
            return false;
        sent += (usize)r;
    }
    return true;
}

PBRT_INLINE void sys_tcp_close(i64 sock) {
    if (sock >= 0)
        (void)sys_close((i32)sock);
}

extern i64 sys_clone_thread(u64 flags, void *stack_top, i32 *ptid, i32 *ctid,
                            void (*fn)(void *), void *arg);

#else // macOS arm64 & Windows x64/arm64

enum : i32 {
#ifndef SEEK_SET
    SEEK_SET       = 0,
    SEEK_CUR       = 1,
    SEEK_END       = 2,
#endif

    PROT_NONE      = 0,
    PROT_READ      = 1,
    PROT_WRITE     = 2,
    MAP_SHARED     = 0x01,
    MAP_PRIVATE    = 0x02,
    MAP_ANONYMOUS  = 0x1000,
    MAP_NORESERVE  = 0,
    MREMAP_MAYMOVE = 1,
    MADV_WILLNEED  = 3,
    MADV_DONTNEED  = 4,
    MADV_HUGEPAGE  = 14,

#ifndef EINTR
    EINTR  = 4,
#endif
#ifndef EAGAIN
    EAGAIN = 11,
#endif
};

PBRT_INLINE u32 sys_get_fp_env(void) {
#if defined(__x86_64__) || defined(_M_X64)
    u32 m;
    __asm__ volatile("stmxcsr %0" : "=m"(m));
    return m & 0x8040u;
#elif defined(__aarch64__) || defined(_M_ARM64)
    u64 fpcr;
    __asm__ volatile("mrs %0, fpcr" : "=r"(fpcr));
    return (u32)(fpcr & (1ull << 24));
#else
    return 0u;
#endif
}

i32   sys_open_ro(const char *path);
i32   sys_open_wo_trunc(const char *path);
i32   sys_open_mode(const char *path, const char *mode);
i64   sys_lseek(i32 fd, i64 off, i32 whence);
isize sys_read(i32 fd, void *buf, usize len);
isize sys_write(i32 fd, const void *buf, usize len);
i32   sys_close(i32 fd);
i64   sys_fd_size(i32 fd);
bool  sys_file_id(const char *path, u64 *out_dev, u64 *out_ino);
i32   sys_unlink(const char *path);
i32   sys_rename(const char *oldpath, const char *newpath);
i32   sys_rmdir(const char *path);
i32   sys_mkdir(const char *path);
i32   sys_chdir(const char *path);
i32   sys_getpid(void);
isize sys_getcwd(char *buf, usize size);
#if defined(__APPLE__)
isize sys_readlink(const char *path, char *buf, usize len);
#endif
bool  sys_list_dir(const char *dir_path, SysDirEntryFn cb, void *ctx);

void *sys_mmap(void *addr, usize len, i32 prot, i32 flags, i32 fd, i64 off);
i32   sys_munmap(void *addr, usize len);
void *sys_mremap(void *old_addr, usize old_len, usize new_len, i32 flags);
i32   sys_madvise(void *addr, usize len, i32 advice);

u64   sys_current_tid(void);
void  sys_sched_yield(void);
i32   sys_futex_wait(void *addr, i32 expected);
bool  sys_futex_wait_timeout_ns(void *addr, i32 expected, u64 timeout_ns);
i32   sys_futex_wake(void *addr, i32 count);
u64   sys_clock_monotonic_ns(void);
u64   sys_clock_realtime_ns(void);
PBRT_NORETURN void sys_exit_group(i32 code);

i64   sys_tcp_connect(u32 ip_be, u16 port_h, i32 timeout_sec);
bool  sys_tcp_send_all(i64 sock, const u8 *data, usize len);
void  sys_tcp_close(i64 sock);

#endif

CPP_EXTERN_C_END
