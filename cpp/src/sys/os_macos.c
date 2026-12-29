// c/src/sys/os_macos.c — Zero-CRT macOS arm64 OS backend (libSystem.B.dylib only).
#ifdef __APPLE__

#include "io_fmt.h"
#include "mem.h"
#include "syscall.h"
#include "thread.h"
#include "tls.h"

extern int cpp_user_main(int argc, char **argv) __asm__("_main");

// libSystem.B.dylib declarations (no libc headers)
extern int *__error(void);
extern int open(const char *path, int flags, ...);
extern isize read(int fd, void *buf, usize n);
extern isize write(int fd, const void *buf, usize n);
extern int close(int fd);
extern isize readlink(const char *path, char *buf, usize len);
extern i64 lseek(int fd, i64 off, int whence);
extern int access(const char *path, int mode);
extern int stat(const char *path, void *st);
extern int fstat(int fd, void *st);
extern int unlink(const char *path);
extern int rename(const char *oldpath, const char *newpath);
extern int rmdir(const char *path);
extern int mkdir(const char *path, u16 mode);
extern int chdir(const char *path);
extern int getpid(void);
extern char *getcwd(char *buf, usize size);
extern void *opendir(const char *path);
extern void *readdir(void *dirp);
extern int closedir(void *dirp);
extern void *mmap(void *addr, usize len, int prot, int flags, int fd, i64 off);
extern int munmap(void *addr, usize len);
extern int clock_gettime(int clk_id, void *ts);
extern int getrusage(int who, void *ru);
extern long sysconf(int name);
extern int sched_yield(void);
extern void _exit(int status) __attribute__((noreturn));
extern int pthread_threadid_np(void *thread, u64 *tid);
extern int pthread_attr_init(void *attr);
extern int pthread_attr_setstacksize(void *attr, usize stacksize);
extern int pthread_attr_destroy(void *attr);
extern int pthread_create(void **thread, const void *attr, void *(*start)(void *), void *arg);
extern int pthread_join(void *thread, void **retval);
extern int pthread_detach(void *thread);
extern int pthread_mutex_init(void *mutex, const void *attr);
extern int pthread_mutex_lock(void *mutex);
extern int pthread_mutex_unlock(void *mutex);
extern int pthread_cond_init(void *cond, const void *attr);
extern int pthread_cond_wait(void *cond, void *mutex);
extern int pthread_cond_timedwait(void *cond, void *mutex, const void *abstime);
extern int pthread_cond_broadcast(void *cond);
extern int nanosleep(const void *req, void *rem);
extern char ***_NSGetEnviron(void);
extern int socket(int domain, int type, int protocol);
extern int setsockopt(int fd, int level, int optname, const void *optval, u32 optlen);
extern int connect(int fd, const void *addr, u32 addrlen);
extern isize send(int fd, const void *buf, usize len, int flags);

// Darwin constants
enum : int {
    DARWIN_O_RDONLY       = 0x0000,
    DARWIN_O_WRONLY       = 0x0001,
    DARWIN_O_RDWR         = 0x0002,
    DARWIN_O_APPEND       = 0x0008,
    DARWIN_O_CREAT        = 0x0200,
    DARWIN_O_TRUNC        = 0x0400,
    DARWIN_O_CLOEXEC      = 0x01000000,
    DARWIN_CLOCK_REALTIME  = 0,
    DARWIN_MAP_PRIVATE    = 0x0002,
    DARWIN_MAP_ANON       = 0x1000,
    DARWIN_CLOCK_MONOTONIC = 6,
    DARWIN_SC_NPROC_ONLN  = 58,
    DARWIN_RUSAGE_SELF    = 0,
    DARWIN_AF_INET        = 2,
    DARWIN_SOCK_STREAM    = 1,
    DARWIN_SOL_SOCKET     = 0xFFFF,
    DARWIN_SO_SNDTIMEO    = 0x1005,
    DARWIN_SO_RCVTIMEO    = 0x1006,
    DARWIN_SO_NOSIGPIPE   = 0x1022,
    DARWIN_EINTR          = 4,
    DARWIN_ETIMEDOUT      = 60,
};

// Darwin arm64 __DARWIN_STRUCT_STAT64 (144 bytes)
typedef struct {
    i32 st_dev;
    u16 st_mode;
    u16 st_nlink;
    u64 st_ino;
    u32 st_uid;
    u32 st_gid;
    i32 st_rdev;
    i32 _pad;
    i64 st_atimespec[2];
    i64 st_mtimespec[2];
    i64 st_ctimespec[2];
    i64 st_birthtimespec[2];
    i64 st_size;
    i64 st_blocks;
    i32 st_blksize;
    u32 st_flags;
    u32 st_gen;
    i32 st_lspare;
    i64 st_qspare[2];
} DarwinStat;
static_assert(sizeof(DarwinStat) == 144, "DarwinStat size mismatch");

typedef struct {
    u8  sin_len;
    u8  sin_family;
    u16 sin_port;
    u32 sin_addr;
    u8  sin_zero[8];
} DarwinSockAddrIn;

typedef struct {
    i64 tv_sec;
    i32 tv_usec;
    i32 _pad;
} DarwinTimeVal;

char **sys_macos_environ(void) {
    char ***ep = _NSGetEnviron();
    return ep ? *ep : nullptr;
}

void cpp_mac_entry(int argc, char **argv, char **envp) {
    g_sys_envp = envp;
    int rc = cpp_user_main(argc, argv);
    cpp_run_thread_dtors();
    cpp_cxa_finalize(nullptr);
    _exit(rc);
}

static i32 mac_neg_errno(void) {
    int e = *__error();
    return e > 0 ? -e : -1;
}

i32 sys_open_ro(const char *path) {
    int fd = open(path, DARWIN_O_RDONLY | DARWIN_O_CLOEXEC);
    return fd < 0 ? mac_neg_errno() : fd;
}

i32 sys_open_wo_trunc(const char *path) {
    int fd = open(path, DARWIN_O_WRONLY | DARWIN_O_CREAT | DARWIN_O_TRUNC | DARWIN_O_CLOEXEC, 0644);
    return fd < 0 ? mac_neg_errno() : fd;
}

i32 sys_open_mode(const char *path, const char *mode) {
    if (!path || !mode) return -1;
    bool plus = false;
    for (const char *p = mode; *p; ++p)
        if (*p == '+') plus = true;
    int flags = DARWIN_O_CLOEXEC;
    if (mode[0] == 'r') flags |= plus ? DARWIN_O_RDWR : DARWIN_O_RDONLY;
    else if (mode[0] == 'w') flags |= (plus ? DARWIN_O_RDWR : DARWIN_O_WRONLY) | DARWIN_O_CREAT | DARWIN_O_TRUNC;
    else if (mode[0] == 'a') flags |= (plus ? DARWIN_O_RDWR : DARWIN_O_WRONLY) | DARWIN_O_CREAT | DARWIN_O_APPEND;
    else return -1;
    int fd = open(path, flags, 0644);
    return fd < 0 ? mac_neg_errno() : fd;
}

i64 sys_lseek(i32 fd, i64 off, i32 whence) {
    i64 r = lseek(fd, off, whence);
    return r < 0 ? (i64)mac_neg_errno() : r;
}

i32 sys_rename(const char *oldpath, const char *newpath) {
    return rename(oldpath, newpath) < 0 ? mac_neg_errno() : 0;
}

i32 sys_chdir(const char *path) {
    return chdir(path) < 0 ? mac_neg_errno() : 0;
}

i32 sys_getpid(void) {
    return (i32)getpid();
}

u64 sys_clock_realtime_ns(void) {
    struct { i64 sec; i64 nsec; } ts = {0, 0};
    (void)clock_gettime(DARWIN_CLOCK_REALTIME, &ts);
    return (u64)ts.sec * 1000000000ull + (u64)ts.nsec;
}

isize sys_read(i32 fd, void *buf, usize len) {
    isize r = read(fd, buf, len);
    return r < 0 ? (isize)mac_neg_errno() : r;
}

isize sys_write(i32 fd, const void *buf, usize len) {
    isize r = write(fd, buf, len);
    return r < 0 ? (isize)mac_neg_errno() : r;
}

i32 sys_close(i32 fd) {
    int r = close(fd);
    return r < 0 ? mac_neg_errno() : 0;
}

i64 sys_fd_size(i32 fd) {
    DarwinStat st;
    if (fstat(fd, &st) != 0)
        return -1;
    return st.st_size;
}

bool sys_file_exists(const char *path) {
    if (!path || !path[0])
        return false;
    return access(path, 4) == 0;
}

bool sys_file_id(const char *path, u64 *out_dev, u64 *out_ino) {
    *out_dev = 0;
    *out_ino = 0;
    if (!path || !path[0])
        return false;
    DarwinStat st;
    if (stat(path, &st) != 0)
        return false;
    *out_dev = (u64)(u32)st.st_dev;
    *out_ino = st.st_ino;
    return true;
}

i32 sys_unlink(const char *path) {
    int r = unlink(path);
    return r < 0 ? mac_neg_errno() : 0;
}

i32 sys_rmdir(const char *path) {
    int r = rmdir(path);
    return r < 0 ? mac_neg_errno() : 0;
}

i32 sys_mkdir(const char *path) {
    int r = mkdir(path, 0755);
    return r < 0 ? mac_neg_errno() : 0;
}

isize sys_readlink(const char *path, char *buf, usize len) {
    isize n = readlink(path, buf, len);
    return n < 0 ? (isize)mac_neg_errno() : n;
}

isize sys_getcwd(char *buf, usize size) {
    char *r = getcwd(buf, size);
    if (!r)
        return -1;
    return (isize)strlen(buf);
}

bool sys_list_dir(const char *dir_path, SysDirEntryFn cb, void *ctx) {
    if (!dir_path || !cb)
        return false;
    void *dirp = opendir(dir_path);
    if (!dirp)
        return false;
    for (;;) {
        const u8 *ent = (const u8 *)readdir(dirp);
        if (!ent)
            break;
        // Darwin 64-bit inode dirent: d_type @ 20, d_name @ 21
        u8 d_type = ent[20];
        const char *name = (const char *)(ent + 21);
        if (name[0] == '.' && (name[1] == '\0' || (name[1] == '.' && name[2] == '\0')))
            continue;
        bool is_dir = (d_type == 4);
        if (d_type == 0) {
            char *full = c_path_join(dir_path, name);
            if (full) {
                DarwinStat st;
                if (stat(full, &st) == 0 && (st.st_mode & 0xF000u) == 0x4000u)
                    is_dir = true;
                sys_free(full);
            }
        }
        if (!cb(name, is_dir, ctx)) {
            (void)closedir(dirp);
            return false;
        }
    }
    (void)closedir(dirp);
    return true;
}

void *sys_mmap(void *addr, usize len, i32 prot, i32 flags, i32 fd, i64 off) {
    (void)flags;
    int mflags = DARWIN_MAP_PRIVATE | (fd < 0 ? DARWIN_MAP_ANON : 0);
    void *p = mmap(addr, len, prot, mflags, fd, off);
    if (p == (void *)(uintptr_t)-1)
        return nullptr;
    return p;
}

i32 sys_munmap(void *addr, usize len) {
    return munmap(addr, len);
}

void *sys_mremap(void *old_addr, usize old_len, usize new_len, i32 flags) {
    (void)old_addr; (void)old_len; (void)new_len; (void)flags;
    return nullptr;
}

i32 sys_madvise(void *addr, usize len, i32 advice) {
    (void)addr; (void)len; (void)advice;
    return 0;
}

u64 sys_clock_monotonic_ns(void) {
    i64 ts[2] = {0, 0};
    if (clock_gettime(DARWIN_CLOCK_MONOTONIC, ts) != 0)
        return 0;
    return (u64)ts[0] * 1000000000ull + (u64)ts[1];
}

f64 sys_peak_rss_mb(void) {
    i64 ru[18] = {0};
    if (getrusage(DARWIN_RUSAGE_SELF, ru) != 0)
        return 0.0;
    // Darwin reports ru_maxrss (offset 32, index 4) in bytes.
    return (f64)ru[4] / 1000000.0;
}

PBRT_NORETURN void sys_exit_group(i32 code) {
    _exit(code);
}

i32 sys_num_cpus(void) {
    long n = sysconf(DARWIN_SC_NPROC_ONLN);
    return n > 0 ? (i32)n : 1;
}

u64 sys_current_tid(void) {
    u64 tid = 0;
    (void)pthread_threadid_np(nullptr, &tid);
    return tid;
}

void sys_sched_yield(void) {
    (void)sched_yield();
}

typedef struct {
    alignas(64) u64 mutex[16]; // 128B >= 64B Darwin pthread_mutex_t
    u64 cond[16];              // 128B >= 48B Darwin pthread_cond_t
    _Atomic i32 init_state;    // 0=uninit, 1=initing, 2=ready
    i32 waiters;
} MacFutexBucket;

static MacFutexBucket g_mac_futex[64];

static MacFutexBucket *mac_futex_bucket(void *addr) {
    usize idx = ((uintptr_t)addr >> 2) & 63u;
    MacFutexBucket *b = &g_mac_futex[idx];
    if (atomic_load_explicit(&b->init_state, memory_order_acquire) == 2)
        return b;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&b->init_state, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        (void)pthread_mutex_init(b->mutex, nullptr);
        (void)pthread_cond_init(b->cond, nullptr);
        atomic_store_explicit(&b->init_state, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&b->init_state, memory_order_acquire) != 2)
            sys_cpu_relax();
    }
    return b;
}

void sys_sleep_ns(u64 ns) {
    typedef struct { i64 sec; i64 nsec; } DarwinTimespec;
    DarwinTimespec req = { (i64)(ns / 1000000000ull), (i64)(ns % 1000000000ull) };
    DarwinTimespec rem = { 0, 0 };
    while (nanosleep(&req, &rem) < 0 && *__error() == DARWIN_EINTR)
        req = rem;
}

i32 sys_futex_wait(void *addr, i32 expected) {
    MacFutexBucket *b = mac_futex_bucket(addr);
    (void)pthread_mutex_lock(b->mutex);
    if (atomic_load_explicit((_Atomic i32 *)addr, memory_order_acquire) == expected) {
        ++b->waiters;
        (void)pthread_cond_wait(b->cond, b->mutex);
        --b->waiters;
    }
    (void)pthread_mutex_unlock(b->mutex);
    return 0;
}

bool sys_futex_wait_timeout_ns(void *addr, i32 expected, u64 timeout_ns) {
    MacFutexBucket *b = mac_futex_bucket(addr);
    struct { i64 sec; i64 nsec; } ts = {0, 0};
    (void)clock_gettime(DARWIN_CLOCK_REALTIME, &ts);
    u64 add_sec = timeout_ns / 1000000000ull;
    u64 add_ns  = timeout_ns % 1000000000ull;
    if (add_sec > 1000000000ull) {
        add_sec = 1000000000ull;
        add_ns = 0;
    }
    ts.sec += (i64)add_sec;
    ts.nsec += (i64)add_ns;
    if (ts.nsec >= 1000000000ll) {
        ts.sec += 1;
        ts.nsec -= 1000000000ll;
    }
    bool not_timed_out = true;
    (void)pthread_mutex_lock(b->mutex);
    while (atomic_load_explicit((_Atomic i32 *)addr, memory_order_acquire) == expected) {
        ++b->waiters;
        int rc = pthread_cond_timedwait(b->cond, b->mutex, &ts);
        --b->waiters;
        if (rc == DARWIN_ETIMEDOUT || rc == 22 /* EINVAL */) {
            not_timed_out = atomic_load_explicit((_Atomic i32 *)addr, memory_order_acquire) != expected;
            break;
        }
    }
    (void)pthread_mutex_unlock(b->mutex);
    return not_timed_out;
}

i32 sys_futex_wake(void *addr, i32 count) {
    (void)count;
    MacFutexBucket *b = mac_futex_bucket(addr);
    (void)pthread_mutex_lock(b->mutex);
    i32 w = b->waiters;
    (void)pthread_mutex_unlock(b->mutex);
    if (w > 0)
        (void)pthread_cond_broadcast(b->cond);
    return 0;
}

typedef struct {
    void (*fn)(void *);
    void *arg;
} MacThreadArgs;

static void *mac_thread_trampoline(void *raw) {
    MacThreadArgs *ta = (MacThreadArgs *)raw;
    void (*fn)(void *) = ta->fn;
    void *arg = ta->arg;
    sys_free(ta);
    fn(arg);
    cpp_run_thread_dtors();
    return nullptr;
}

bool sys_thread_spawn(SysThread *t, void (*fn)(void *), void *arg, usize stack_size) {
    if (!t || !fn)
        return false;
    t->handle = nullptr;
    t->tid = 0;
    if (stack_size < 256u * 1024u)
        stack_size = 8u * 1024u * 1024u;
    stack_size = (stack_size + SYS_PAGE_SIZE - 1u) & ~(usize)(SYS_PAGE_SIZE - 1u);

    MacThreadArgs *ta = (MacThreadArgs *)sys_alloc(sizeof(MacThreadArgs));
    if (!ta)
        return false;
    ta->fn = fn;
    ta->arg = arg;

    u64 attr[16] = {0};
    if (pthread_attr_init(attr) != 0) {
        sys_free(ta);
        return false;
    }
    (void)pthread_attr_setstacksize(attr, stack_size);
    void *th = nullptr;
    int rc = pthread_create(&th, attr, mac_thread_trampoline, ta);
    (void)pthread_attr_destroy(attr);
    if (rc != 0) {
        sys_free(ta);
        return false;
    }
    u64 tid = 0;
    (void)pthread_threadid_np(th, &tid);
    t->handle = th;
    t->tid = tid;
    return true;
}

void sys_thread_join(SysThread *t) {
    if (!t || !t->handle)
        return;
    void *th = t->handle;
    t->handle = nullptr;
    t->tid = 0;
    (void)pthread_join(th, nullptr);
}

void sys_thread_detach(SysThread *t) {
    if (!t || !t->handle)
        return;
    void *th = t->handle;
    t->handle = nullptr;
    t->tid = 0;
    (void)pthread_detach(th);
}

i64 sys_tcp_connect(u32 ip_be, u16 port_h, i32 timeout_sec) {
    if (port_h == 0 || timeout_sec <= 0)
        return -1;
    int fd = socket(DARWIN_AF_INET, DARWIN_SOCK_STREAM, 0);
    if (fd < 0)
        return -1;
    int one = 1;
    (void)setsockopt(fd, DARWIN_SOL_SOCKET, DARWIN_SO_NOSIGPIPE, &one, (u32)sizeof(one));
    DarwinTimeVal tv = { .tv_sec = timeout_sec, .tv_usec = 0, ._pad = 0 };
    (void)setsockopt(fd, DARWIN_SOL_SOCKET, DARWIN_SO_SNDTIMEO, &tv, (u32)sizeof(tv));
    (void)setsockopt(fd, DARWIN_SOL_SOCKET, DARWIN_SO_RCVTIMEO, &tv, (u32)sizeof(tv));
    DarwinSockAddrIn sa = {};
    sa.sin_len = sizeof(sa);
    sa.sin_family = (u8)DARWIN_AF_INET;
    sa.sin_port = (u16)((port_h >> 8) | (port_h << 8));
    sa.sin_addr = ip_be;
    int rc;
    do {
        rc = connect(fd, &sa, (u32)sizeof(sa));
    } while (rc < 0 && *__error() == DARWIN_EINTR);
    if (rc < 0) {
        (void)close(fd);
        return -1;
    }
    return (i64)fd;
}

bool sys_tcp_send_all(i64 sock, const u8 *data, usize len) {
    int fd = (int)sock;
    usize sent = 0;
    while (sent < len) {
        isize r = send(fd, data + sent, len - sent, 0);
        if (r < 0) {
            if (*__error() == DARWIN_EINTR)
                continue;
            return false;
        }
        if (r == 0)
            return false;
        sent += (usize)r;
    }
    return true;
}

void sys_tcp_close(i64 sock) {
    if (sock >= 0)
        (void)close((int)sock);
}

#endif // __APPLE__
