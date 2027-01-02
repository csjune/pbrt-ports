// c/src/sys/os_win.c — Zero-CRT Windows x64/arm64 OS backend (kernel32.dll + optional ws2_32.dll).
#ifdef _WIN32

#include <errno.h>

#include "io_fmt.h"
#include "mem.h"
#include "syscall.h"
#include "thread.h"
#include "tls.h"

__attribute__((used)) int _fltused = 1;

// Minimal PE static TLS metadata + C++ static initializer section pointers (.CRT$XCA..XCZ)
typedef void (*CppInitFn)(void);
#pragma section(".CRT$XCA", read)
#pragma section(".CRT$XCZ", read)
#pragma section(".CRT$XDA", read)
#pragma section(".CRT$XDZ", read)
__declspec(allocate(".CRT$XCA")) CppInitFn __xc_a[] = { nullptr };
__declspec(allocate(".CRT$XCZ")) CppInitFn __xc_z[] = { nullptr };
__declspec(allocate(".CRT$XDA")) CppInitFn __xd_a[] = { nullptr };
__declspec(allocate(".CRT$XDZ")) CppInitFn __xd_z[] = { nullptr };

__attribute__((used)) u32 _tls_index = 0;
#pragma section(".tls", read, write)
#pragma section(".tls$ZZZ", read, write)
__declspec(allocate(".tls")) char _tls_start = 0;
__declspec(allocate(".tls$ZZZ")) char _tls_end = 0;

__attribute__((used)) __declspec(thread) u8 __tls_guard = 0;
__attribute__((used)) __declspec(thread) i32 _Init_thread_epoch = (i32)0x80000000u;
static volatile bool g_win_crt_ready = false;

static void win_run_init_section(const CppInitFn *a, const CppInitFn *z) {
    uintptr_t cur = (uintptr_t)a;
    uintptr_t end = (uintptr_t)z;
    __asm__ volatile("" : "+r"(cur), "+r"(end) :: "memory");
    for (; cur < end; cur += sizeof(CppInitFn)) {
        CppInitFn fn = *(const CppInitFn *)cur;
        if (fn) fn();
    }
}

__attribute__((used)) void __dyn_tls_on_demand_init(void) {
    if (__tls_guard)
        return;
    __tls_guard = 1;
    win_run_init_section(__xd_a, __xd_z);
}

typedef void (*CppTlsCallback)(void *dll_handle, unsigned long reason, void *reserved);
__attribute__((used)) void __dyn_tls_init(void *dll_handle, unsigned long reason, void *reserved) {
    (void)dll_handle;
    (void)reserved;
    if (reason == 2u /* DLL_THREAD_ATTACH */ && g_win_crt_ready) {
        __dyn_tls_on_demand_init();
    }
}

static const CppTlsCallback g_win_tls_callbacks[] = {
    __dyn_tls_init,
    nullptr,
};

typedef struct {
    u64 StartAddressOfRawData;
    u64 EndAddressOfRawData;
    u64 AddressOfIndex;
    u64 AddressOfCallBacks;
    u32 SizeOfZeroFill;
    u32 Characteristics;
} CppImageTlsDirectory64;

#pragma section(".rdata$T", read)
__declspec(allocate(".rdata$T")) __attribute__((used))
const CppImageTlsDirectory64 _tls_used = {
    (u64)(uintptr_t)&_tls_start,
    (u64)(uintptr_t)&_tls_end,
    (u64)(uintptr_t)&_tls_index,
    (u64)(uintptr_t)g_win_tls_callbacks,
    0,
    0,
};

extern int main(int argc, char **argv);

typedef void *HANDLE;
typedef unsigned long DWORD;
typedef int BOOL;
typedef u16 WCHAR;

#define INVALID_HANDLE_VALUE ((HANDLE)(uintptr_t)-1)

// kernel32.dll imports only
__declspec(dllimport) BOOL   SetConsoleOutputCP(DWORD code_page);
__declspec(dllimport) WCHAR *GetCommandLineW(void);
__declspec(dllimport) WCHAR *GetEnvironmentStringsW(void);
__declspec(dllimport) BOOL   FreeEnvironmentStringsW(WCHAR *env);
__declspec(dllimport) HANDLE GetStdHandle(DWORD which);
__declspec(dllimport) HANDLE GetCurrentProcess(void);
__declspec(dllimport) void   ExitProcess(DWORD code) __attribute__((noreturn));
__declspec(dllimport) DWORD  GetLastError(void);
__declspec(dllimport) int    MultiByteToWideChar(DWORD cp, DWORD flags, const char *src, int src_len, WCHAR *dst, int dst_len);
__declspec(dllimport) int    WideCharToMultiByte(DWORD cp, DWORD flags, const WCHAR *src, int src_len, char *dst, int dst_len, const char *def, BOOL *used);
__declspec(dllimport) HANDLE CreateFileW(const WCHAR *name, DWORD access, DWORD share, void *sa, DWORD disp, DWORD attrs, HANDLE tmpl);
__declspec(dllimport) BOOL   ReadFile(HANDLE h, void *buf, DWORD to_read, DWORD *got, void *ov);
__declspec(dllimport) BOOL   WriteFile(HANDLE h, const void *buf, DWORD to_write, DWORD *wrote, void *ov);
__declspec(dllimport) BOOL   CloseHandle(HANDLE h);
__declspec(dllimport) BOOL   GetFileSizeEx(HANDLE h, i64 *size);
__declspec(dllimport) DWORD  GetFileAttributesW(const WCHAR *name);
__declspec(dllimport) BOOL   GetFileInformationByHandle(HANDLE h, void *info);
__declspec(dllimport) BOOL   DeleteFileW(const WCHAR *name);
__declspec(dllimport) BOOL   RemoveDirectoryW(const WCHAR *name);
__declspec(dllimport) BOOL   CreateDirectoryW(const WCHAR *name, void *sa);
__declspec(dllimport) BOOL   MoveFileExW(const WCHAR *src, const WCHAR *dst, DWORD flags);
__declspec(dllimport) DWORD  GetCurrentDirectoryW(DWORD len, WCHAR *buf);
__declspec(dllimport) BOOL   SetCurrentDirectoryW(const WCHAR *path);
__declspec(dllimport) BOOL   SetFilePointerEx(HANDLE h, i64 dist, i64 *new_pos, DWORD method);
__declspec(dllimport) DWORD  GetCurrentProcessId(void);
__declspec(dllimport) void   GetSystemTimeAsFileTime(u64 *ft);
__declspec(dllimport) HANDLE FindFirstFileW(const WCHAR *pattern, void *data);
__declspec(dllimport) BOOL   FindNextFileW(HANDLE h, void *data);
__declspec(dllimport) BOOL   FindClose(HANDLE h);
__declspec(dllimport) void  *VirtualAlloc(void *addr, usize size, DWORD type, DWORD prot);
__declspec(dllimport) BOOL   VirtualFree(void *addr, usize size, DWORD type);
__declspec(dllimport) BOOL   QueryPerformanceCounter(i64 *cnt);
__declspec(dllimport) BOOL   QueryPerformanceFrequency(i64 *freq);
__declspec(dllimport) BOOL   K32GetProcessMemoryInfo(HANDLE proc, void *pmc, DWORD cb);
__declspec(dllimport) DWORD  GetActiveProcessorCount(u16 group);
__declspec(dllimport) void   GetSystemInfo(void *si);
__declspec(dllimport) DWORD  GetCurrentThreadId(void);
__declspec(dllimport) BOOL   SwitchToThread(void);
__declspec(dllimport) void   Sleep(DWORD ms);
__declspec(dllimport) HANDLE CreateThread(void *sa, usize stack, DWORD (*fn)(void *), void *arg, DWORD flags, DWORD *tid);
__declspec(dllimport) DWORD  WaitForSingleObject(HANDLE h, DWORD ms);
__declspec(dllimport) void   AcquireSRWLockExclusive(void *lock);
__declspec(dllimport) void   ReleaseSRWLockExclusive(void *lock);
__declspec(dllimport) BOOL   SleepConditionVariableSRW(void *cv, void *lock, DWORD ms, DWORD flags);
__declspec(dllimport) void   WakeAllConditionVariable(void *cv);

// Win32 constants
enum : DWORD {
    CP_UTF8                 = 65001,
    STD_INPUT_HANDLE        = (DWORD)-10,
    STD_OUTPUT_HANDLE       = (DWORD)-11,
    STD_ERROR_HANDLE        = (DWORD)-12,
    GENERIC_READ            = 0x80000000u,
    GENERIC_WRITE           = 0x40000000u,
    FILE_SHARE_ALL          = 0x7u,
    CREATE_ALWAYS           = 2u,
    OPEN_EXISTING           = 3u,
    FILE_ATTRIBUTE_NORMAL   = 0x80u,
    FILE_ATTRIBUTE_DIR      = 0x10u,
    INVALID_FILE_ATTRIBUTES = 0xFFFFFFFFu,
    MEM_COMMIT              = 0x1000u,
    MEM_RESERVE             = 0x2000u,
    MEM_RELEASE             = 0x8000u,
    PAGE_READWRITE          = 0x04u,
    INFINITE_MS             = 0xFFFFFFFFu,
};

// ============================================================================
// UTF-8 <-> UTF-16 helpers
// ============================================================================

static WCHAR *win_utf8_to_utf16(const char *s) {
    if (!s)
        return nullptr;
    int need = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    if (need <= 0)
        return nullptr;
    WCHAR *w = (WCHAR *)sys_alloc((usize)need * sizeof(WCHAR));
    if (!w)
        return nullptr;
    if (MultiByteToWideChar(CP_UTF8, 0, s, -1, w, need) <= 0) {
        sys_free(w);
        return nullptr;
    }
    return w;
}

static char *win_utf16_to_utf8(const WCHAR *w) {
    if (!w)
        return nullptr;
    int need = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
    if (need <= 0)
        return nullptr;
    char *s = (char *)sys_alloc((usize)need);
    if (!s)
        return nullptr;
    if (WideCharToMultiByte(CP_UTF8, 0, w, -1, s, need, nullptr, nullptr) <= 0) {
        sys_free(s);
        return nullptr;
    }
    return s;
}

// ============================================================================
// Spinlock-protected FD table (0=stdin, 1=stdout, 2=stderr, 3..255=files)
// ============================================================================

enum { WIN_MAX_FDS = 256 };
static atomic_flag g_fd_lock = ATOMIC_FLAG_INIT;
static HANDLE g_fd_table[WIN_MAX_FDS];

static inline void fd_lock(void) {
    while (atomic_flag_test_and_set_explicit(&g_fd_lock, memory_order_acquire))
        sys_cpu_relax();
}

static inline void fd_unlock(void) {
    atomic_flag_clear_explicit(&g_fd_lock, memory_order_release);
}

static HANDLE fd_to_handle(i32 fd) {
    if (fd == 0) return GetStdHandle(STD_INPUT_HANDLE);
    if (fd == 1) return GetStdHandle(STD_OUTPUT_HANDLE);
    if (fd == 2) return GetStdHandle(STD_ERROR_HANDLE);
    if (fd < 3 || fd >= WIN_MAX_FDS) return INVALID_HANDLE_VALUE;
    fd_lock();
    HANDLE h = g_fd_table[fd];
    fd_unlock();
    return h ? h : INVALID_HANDLE_VALUE;
}

static i32 fd_alloc(HANDLE h) {
    if (!h || h == INVALID_HANDLE_VALUE)
        return -EBADF;
    fd_lock();
    for (i32 i = 3; i < WIN_MAX_FDS; ++i) {
        if (!g_fd_table[i]) {
            g_fd_table[i] = h;
            fd_unlock();
            return i;
        }
    }
    fd_unlock();
    (void)CloseHandle(h);
    return -EMFILE;
}

// ============================================================================
// Startup: CommandLineToArgv-compatible UTF-8 splitter + EnvironmentStrings
// ============================================================================

static char **win_split_argv(const char *cmd, int *out_argc) {
    int cap = 16, argc = 0;
    char **argv = (char **)sys_alloc((usize)cap * sizeof(char *));
    if (!argv) { *out_argc = 0; return nullptr; }
    const char *p = cmd ? cmd : "";
    for (;;) {
        while (*p == ' ' || *p == '\t') ++p;
        if (!*p) break;
        usize bcap = 64, blen = 0;
        char *buf = (char *)sys_alloc(bcap);
        if (!buf) break;
        bool in_quote = false;
        while (*p) {
            if (!in_quote && (*p == ' ' || *p == '\t')) break;
            if (*p == '\\') {
                usize bs = 0;
                while (*p == '\\') { ++bs; ++p; }
                if (*p == '"') {
                    for (usize i = 0; i < bs / 2; ++i) {
                        if (blen + 2 > bcap) { bcap *= 2; buf = (char *)sys_realloc(buf, bcap); }
                        buf[blen++] = '\\';
                    }
                    if (bs & 1) {
                        if (blen + 2 > bcap) { bcap *= 2; buf = (char *)sys_realloc(buf, bcap); }
                        buf[blen++] = '"';
                        ++p;
                    }
                    continue;
                }
                for (usize i = 0; i < bs; ++i) {
                    if (blen + 2 > bcap) { bcap *= 2; buf = (char *)sys_realloc(buf, bcap); }
                    buf[blen++] = '\\';
                }
                continue;
            }
            if (*p == '"') {
                if (in_quote && p[1] == '"') {
                    if (blen + 2 > bcap) { bcap *= 2; buf = (char *)sys_realloc(buf, bcap); }
                    buf[blen++] = '"';
                    p += 2;
                    continue;
                }
                in_quote = !in_quote;
                ++p;
                continue;
            }
            if (blen + 2 > bcap) { bcap *= 2; buf = (char *)sys_realloc(buf, bcap); }
            buf[blen++] = *p++;
        }
        buf[blen] = '\0';
        if (argc + 2 > cap) {
            cap *= 2;
            char **na = (char **)sys_realloc(argv, (usize)cap * sizeof(char *));
            if (!na) { sys_free(buf); break; }
            argv = na;
        }
        argv[argc++] = buf;
    }
    argv[argc] = nullptr;
    *out_argc = argc;
    return argv;
}

static char **win_capture_envp(void) {
    WCHAR *raw = GetEnvironmentStringsW();
    if (!raw)
        return nullptr;
    int count = 0;
    const WCHAR *p = raw;
    while (*p) {
        ++count;
        while (*p) ++p;
        ++p;
    }
    char **envp = (char **)sys_alloc((usize)(count + 1) * sizeof(char *));
    if (!envp) {
        (void)FreeEnvironmentStringsW(raw);
        return nullptr;
    }
    int idx = 0;
    p = raw;
    while (*p && idx < count) {
        char *u8 = win_utf16_to_utf8(p);
        if (u8)
            envp[idx++] = u8;
        while (*p) ++p;
        ++p;
    }
    envp[idx] = nullptr;
    (void)FreeEnvironmentStringsW(raw);
    return envp;
}

__attribute__((used)) void mainCRTStartup(void) {
    (void)SetConsoleOutputCP(CP_UTF8);
    g_sys_envp = win_capture_envp();
    char *cmd_u8 = win_utf16_to_utf8(GetCommandLineW());
    int argc = 0;
    char **argv = win_split_argv(cmd_u8, &argc);
    if (cmd_u8)
        sys_free(cmd_u8);
    win_run_init_section(__xc_a, __xc_z);
    g_win_crt_ready = true;
    __dyn_tls_on_demand_init();
    int rc = main(argc, argv);
    cpp_run_thread_dtors();
    cpp_cxa_finalize(nullptr);
    ExitProcess((DWORD)rc);
}

// ============================================================================
// File I/O
// ============================================================================

i32 sys_open_ro(const char *path) {
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -1;
    HANDLE h = CreateFileW(w, GENERIC_READ, FILE_SHARE_ALL, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    sys_free(w);
    if (h == INVALID_HANDLE_VALUE) return -1;
    return fd_alloc(h);
}

// Return negative errno like the POSIX backends. In particular, Win32 error
// 4 is a descriptor limit, not EINTR. Capture it before cleanup changes it.
static i32 win_file_error(void) {
    switch (GetLastError()) {
    case 2: case 3: return -ENOENT;     // File or path not found
    case 4: return -EMFILE;
    case 5: return -EACCES;
    case 6: return -EBADF;
    case 8: case 14: return -ENOMEM;
    case 19: return -EROFS;
    case 32: case 33: return -EBUSY;    // Sharing or lock violation
    case 39: case 112: return -ENOSPC;  // Handle or disk full
    case 80: case 183: return -EEXIST;
    case 87: case 123: return -EINVAL;  // Invalid parameter or name
    case 267: return -ENOTDIR;
    default: return -EIO;
    }
}

i32 sys_open_wo_trunc(const char *path) {
    if (!path) return -EINVAL;
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -ENOMEM;
    HANDLE h = CreateFileW(w, GENERIC_WRITE, FILE_SHARE_ALL, nullptr,
                           CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    i32 error = h == INVALID_HANDLE_VALUE ? win_file_error() : 0;
    sys_free(w);
    if (error) return error;
    return fd_alloc(h);
}

i32 sys_open_mode(const char *path, const char *mode) {
    if (!path || !mode) return -EINVAL;
    bool plus = false;
    for (const char *p = mode; *p; ++p)
        if (*p == '+') plus = true;
    DWORD access = 0, disp = OPEN_EXISTING;
    if (mode[0] == 'r') {
        access = plus ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_READ;
        disp = OPEN_EXISTING;
    } else if (mode[0] == 'w') {
        access = plus ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_WRITE;
        disp = CREATE_ALWAYS;
    } else if (mode[0] == 'a') {
        access = plus ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_WRITE;
        disp = 4u; // OPEN_ALWAYS
    } else {
        return -EINVAL;
    }
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -ENOMEM;
    HANDLE h = CreateFileW(w, access, FILE_SHARE_ALL, nullptr,
                           disp, FILE_ATTRIBUTE_NORMAL, nullptr);
    i32 error = h == INVALID_HANDLE_VALUE ? win_file_error() : 0;
    sys_free(w);
    if (error) return error;
    if (mode[0] == 'a') {
        i64 np = 0;
        (void)SetFilePointerEx(h, 0, &np, 2u /* FILE_END */);
    }
    return fd_alloc(h);
}

i64 sys_lseek(i32 fd, i64 off, i32 whence) {
    HANDLE h = fd_to_handle(fd);
    if (h == INVALID_HANDLE_VALUE) return -1;
    DWORD method = (whence == SEEK_CUR) ? 1u : (whence == SEEK_END ? 2u : 0u);
    i64 np = 0;
    if (!SetFilePointerEx(h, off, &np, method))
        return -1;
    return np;
}

i32 sys_rename(const char *oldpath, const char *newpath) {
    WCHAR *wo = win_utf8_to_utf16(oldpath);
    WCHAR *wn = win_utf8_to_utf16(newpath);
    if (!wo || !wn) { sys_free(wo); sys_free(wn); return -1; }
    BOOL ok = MoveFileExW(wo, wn, 1u /* MOVEFILE_REPLACE_EXISTING */);
    sys_free(wo);
    sys_free(wn);
    return ok ? 0 : -1;
}

i32 sys_chdir(const char *path) {
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -1;
    BOOL ok = SetCurrentDirectoryW(w);
    sys_free(w);
    return ok ? 0 : -1;
}

i32 sys_getpid(void) {
    return (i32)GetCurrentProcessId();
}

u64 sys_clock_realtime_ns(void) {
    u64 ft = 0;
    GetSystemTimeAsFileTime(&ft);
    const u64 epoch_diff = 116444736000000000ull; // 1601->1970 in 100ns ticks
    return ft > epoch_diff ? (ft - epoch_diff) * 100ull : 0ull;
}

isize sys_read(i32 fd, void *buf, usize len) {
    HANDLE h = fd_to_handle(fd);
    if (h == INVALID_HANDLE_VALUE) return -1;
    DWORD chunk = len > 0x10000000u ? 0x10000000u : (DWORD)len;
    DWORD got = 0;
    if (!ReadFile(h, buf, chunk, &got, nullptr))
        return GetLastError() == 109u ? 0 : -1;
    return (isize)got;
}

isize sys_write(i32 fd, const void *buf, usize len) {
    HANDLE h = fd_to_handle(fd);
    if (h == INVALID_HANDLE_VALUE) return -EBADF;
    DWORD chunk = len > 0x10000000u ? 0x10000000u : (DWORD)len;
    DWORD wrote = 0;
    if (!WriteFile(h, buf, chunk, &wrote, nullptr))
        return win_file_error();
    return (isize)wrote;
}

i32 sys_close(i32 fd) {
    if (fd < 3 || fd >= WIN_MAX_FDS)
        return -EBADF;
    fd_lock();
    HANDLE h = g_fd_table[fd];
    g_fd_table[fd] = nullptr;
    fd_unlock();
    if (!h)
        return -EBADF;
    return CloseHandle(h) ? 0 : win_file_error();
}

i64 sys_fd_size(i32 fd) {
    HANDLE h = fd_to_handle(fd);
    if (h == INVALID_HANDLE_VALUE) return -1;
    i64 sz = 0;
    if (!GetFileSizeEx(h, &sz)) return -1;
    return sz;
}

bool sys_file_exists(const char *path) {
    if (!path || !path[0])
        return false;
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return false;
    DWORD attrs = GetFileAttributesW(w);
    sys_free(w);
    return attrs != INVALID_FILE_ATTRIBUTES;
}

bool sys_file_id(const char *path, u64 *out_dev, u64 *out_ino) {
    *out_dev = 0;
    *out_ino = 0;
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return false;
    HANDLE h = CreateFileW(w, GENERIC_READ, FILE_SHARE_ALL, nullptr,
                           OPEN_EXISTING, 0x02000000u /* FILE_FLAG_BACKUP_SEMANTICS */, nullptr);
    sys_free(w);
    if (h == INVALID_HANDLE_VALUE) return false;
    u32 info[13] = {0}; // BY_HANDLE_FILE_INFORMATION (52 bytes)
    BOOL ok = GetFileInformationByHandle(h, info);
    (void)CloseHandle(h);
    if (!ok) return false;
    *out_dev = (u64)info[7]; // dwVolumeSerialNumber @ 28
    *out_ino = ((u64)info[11] << 32) | (u64)info[12]; // nFileIndexHigh/Low @ 44/48
    return true;
}

i32 sys_unlink(const char *path) {
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -1;
    BOOL ok = DeleteFileW(w);
    sys_free(w);
    return ok ? 0 : -1;
}

i32 sys_rmdir(const char *path) {
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -1;
    BOOL ok = RemoveDirectoryW(w);
    sys_free(w);
    return ok ? 0 : -1;
}

i32 sys_mkdir(const char *path) {
    WCHAR *w = win_utf8_to_utf16(path);
    if (!w) return -1;
    BOOL ok = CreateDirectoryW(w, nullptr);
    sys_free(w);
    return ok ? 0 : -1;
}

isize sys_getcwd(char *buf, usize size) {
    if (!buf || size == 0)
        return -1;
    WCHAR wbuf[1024];
    DWORD n = GetCurrentDirectoryW(1024, wbuf);
    if (n == 0 || n >= 1024)
        return -1;
    int need = WideCharToMultiByte(CP_UTF8, 0, wbuf, -1, buf, (int)size, nullptr, nullptr);
    if (need <= 0)
        return -1;
    return (isize)(need - 1);
}

bool sys_list_dir(const char *dir_path, SysDirEntryFn cb, void *ctx) {
    if (!dir_path || !cb)
        return false;
    usize dl = strlen(dir_path);
    char *pat = (char *)sys_alloc(dl + 4);
    if (!pat)
        return false;
    memcpy(pat, dir_path, dl);
    if (dl > 0 && dir_path[dl - 1] != '/' && dir_path[dl - 1] != '\\')
        pat[dl++] = '\\';
    pat[dl++] = '*';
    pat[dl] = '\0';

    WCHAR *wpat = win_utf8_to_utf16(pat);
    sys_free(pat);
    if (!wpat)
        return false;

    u8 fd_data[600]; // WIN32_FIND_DATAW is 592 bytes
    HANDLE h = FindFirstFileW(wpat, fd_data);
    sys_free(wpat);
    if (h == INVALID_HANDLE_VALUE)
        return false;

    bool ok = true;
    do {
        DWORD attrs = 0;
        memcpy(&attrs, fd_data, 4);
        const WCHAR *wname = (const WCHAR *)(fd_data + 44);
        char *name = win_utf16_to_utf8(wname);
        if (!name) {
            ok = false;
            break;
        }
        if (!(name[0] == '.' && (name[1] == '\0' || (name[1] == '.' && name[2] == '\0')))) {
            bool is_dir = (attrs & FILE_ATTRIBUTE_DIR) != 0;
            if (!cb(name, is_dir, ctx)) {
                sys_free(name);
                ok = false;
                break;
            }
        }
        sys_free(name);
    } while (FindNextFileW(h, fd_data));

    (void)FindClose(h);
    return ok;
}

// ============================================================================
// Memory, clock, RSS, exit
// ============================================================================

void *sys_mmap(void *addr, usize len, i32 prot, i32 flags, i32 fd, i64 off) {
    (void)addr; (void)prot; (void)flags; (void)fd; (void)off;
    return VirtualAlloc(nullptr, len, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
}

i32 sys_munmap(void *addr, usize len) {
    (void)len;
    if (!addr) return 0;
    return VirtualFree(addr, 0, MEM_RELEASE) ? 0 : -1;
}

void *sys_mremap(void *old_addr, usize old_len, usize new_len, i32 flags) {
    (void)old_addr; (void)old_len; (void)new_len; (void)flags;
    return nullptr;
}

i32 sys_madvise(void *addr, usize len, i32 advice) {
    (void)addr; (void)len; (void)advice;
    return 0;
}

static _Atomic i64 g_qpc_freq = 0;

u64 sys_clock_monotonic_ns(void) {
    i64 freq = atomic_load_explicit(&g_qpc_freq, memory_order_acquire);
    if (freq <= 0) {
        i64 f = 0;
        (void)QueryPerformanceFrequency(&f);
        freq = f > 0 ? f : 10000000ll;
        atomic_store_explicit(&g_qpc_freq, freq, memory_order_release);
    }
    i64 cnt = 0;
    (void)QueryPerformanceCounter(&cnt);
    u64 ucnt = (u64)cnt;
    u64 ufreq = (u64)freq;
    u64 sec = ucnt / ufreq;
    u64 rem = ucnt % ufreq;
    return sec * 1000000000ull + (rem * 1000000000ull) / ufreq;
}

f64 sys_peak_rss_mb(void) {
    u64 pmc[10] = {0}; // PROCESS_MEMORY_COUNTERS (72 bytes)
    *(u32 *)pmc = 72u;
    if (!K32GetProcessMemoryInfo(GetCurrentProcess(), pmc, 72u))
        return 0.0;
    // PeakWorkingSetSize @ offset 8
    return (f64)pmc[1] / 1000000.0;
}

PBRT_NORETURN void sys_exit_group(i32 code) {
    ExitProcess((DWORD)code);
}

// ============================================================================
// Threads & SRWLOCK+CONDITION_VARIABLE hashed futex
// ============================================================================

i32 sys_num_cpus(void) {
    DWORD n = GetActiveProcessorCount(0xFFFFu);
    if (n > 0)
        return (i32)n;
    u8 si[64] = {0};
    GetSystemInfo(si);
    u32 nc = 0;
    memcpy(&nc, si + 32, 4);
    return nc > 0 ? (i32)nc : 1;
}

u64 sys_current_tid(void) {
    return (u64)GetCurrentThreadId();
}

void sys_sched_yield(void) {
    (void)SwitchToThread();
}

typedef struct {
    alignas(64) void *lock;
    void *cv;
    i32 waiters;
    u8 _pad[44];
} WinFutexBucket;

static WinFutexBucket g_win_futex[64];

static WinFutexBucket *win_futex_bucket(void *addr) {
    return &g_win_futex[((uintptr_t)addr >> 2) & 63u];
}

void sys_sleep_ns(u64 ns) {
    if (ns >= 1000000ull) {
        u64 ms = (ns + 999999ull) / 1000000ull;
        while (ms > 0) {
            DWORD chunk = ms > 0x7FFFFFFFull ? 0x7FFFFFFFu : (DWORD)ms;
            Sleep(chunk);
            ms -= chunk;
        }
        return;
    }
    u64 start = sys_clock_monotonic_ns();
    while (sys_clock_monotonic_ns() - start < ns)
        sys_sched_yield();
}

i32 sys_futex_wait(void *addr, i32 expected) {
    WinFutexBucket *b = win_futex_bucket(addr);
    AcquireSRWLockExclusive(&b->lock);
    if (atomic_load_explicit((_Atomic i32 *)addr, memory_order_acquire) == expected) {
        ++b->waiters;
        (void)SleepConditionVariableSRW(&b->cv, &b->lock, INFINITE_MS, 0);
        --b->waiters;
    }
    ReleaseSRWLockExclusive(&b->lock);
    return 0;
}

bool sys_futex_wait_timeout_ns(void *addr, i32 expected, u64 timeout_ns) {
    WinFutexBucket *b = win_futex_bucket(addr);
    u64 start_ns = sys_clock_monotonic_ns();
    u64 deadline = (timeout_ns > UINT64_MAX - start_ns) ? UINT64_MAX : (start_ns + timeout_ns);
    bool not_timed_out = true;
    AcquireSRWLockExclusive(&b->lock);
    while (atomic_load_explicit((_Atomic i32 *)addr, memory_order_acquire) == expected) {
        u64 now = sys_clock_monotonic_ns();
        if (now >= deadline) {
            not_timed_out = false;
            break;
        }
        u64 rem_ns = deadline - now;
        u64 rem_ms = (rem_ns + 999999ull) / 1000000ull;
        DWORD wait_ms = rem_ms > 0x7FFFFFFFull ? 0x7FFFFFFFu : (DWORD)rem_ms;
        ++b->waiters;
        BOOL ok = SleepConditionVariableSRW(&b->cv, &b->lock, wait_ms, 0);
        --b->waiters;
        if (!ok && GetLastError() == 1460u /* ERROR_TIMEOUT */) {
            if (sys_clock_monotonic_ns() >= deadline) {
                not_timed_out = atomic_load_explicit((_Atomic i32 *)addr, memory_order_acquire) != expected;
                break;
            }
        }
    }
    ReleaseSRWLockExclusive(&b->lock);
    return not_timed_out;
}

i32 sys_futex_wake(void *addr, i32 count) {
    (void)count;
    WinFutexBucket *b = win_futex_bucket(addr);
    AcquireSRWLockExclusive(&b->lock);
    i32 w = b->waiters;
    ReleaseSRWLockExclusive(&b->lock);
    if (w > 0)
        WakeAllConditionVariable(&b->cv);
    return 0;
}

typedef struct {
    void (*fn)(void *);
    void *arg;
} WinThreadArgs;

static DWORD win_thread_trampoline(void *raw) {
    WinThreadArgs *ta = (WinThreadArgs *)raw;
    void (*fn)(void *) = ta->fn;
    void *arg = ta->arg;
    sys_free(ta);
    fn(arg);
    cpp_run_thread_dtors();
    return 0;
}

bool sys_thread_spawn(SysThread *t, void (*fn)(void *), void *arg, usize stack_size) {
    if (!t || !fn)
        return false;
    t->handle = nullptr;
    t->tid = 0;
    if (stack_size < 256u * 1024u)
        stack_size = 8u * 1024u * 1024u;
    WinThreadArgs *ta = (WinThreadArgs *)sys_alloc(sizeof(WinThreadArgs));
    if (!ta)
        return false;
    ta->fn = fn;
    ta->arg = arg;
    DWORD tid = 0;
    HANDLE h = CreateThread(nullptr, stack_size, win_thread_trampoline, ta, 0, &tid);
    if (!h) {
        sys_free(ta);
        return false;
    }
    t->handle = h;
    t->tid = (u64)tid;
    return true;
}

void sys_thread_join(SysThread *t) {
    if (!t || !t->handle)
        return;
    HANDLE h = (HANDLE)t->handle;
    t->handle = nullptr;
    t->tid = 0;
    (void)WaitForSingleObject(h, INFINITE_MS);
    (void)CloseHandle(h);
}

void sys_thread_detach(SysThread *t) {
    if (!t || !t->handle)
        return;
    HANDLE h = (HANDLE)t->handle;
    t->handle = nullptr;
    t->tid = 0;
    (void)CloseHandle(h);
}

// ============================================================================
// Winsock2 TCP (ws2_32.lib) — stripped by /OPT:REF in non-display CLIs
// ============================================================================

__declspec(dllimport) int WSAStartup(u16 version, void *wsa_data);
__declspec(dllimport) u64 socket(int af, int type, int proto);
__declspec(dllimport) int setsockopt(u64 s, int level, int optname, const void *optval, int optlen);
__declspec(dllimport) int connect(u64 s, const void *name, int namelen);
__declspec(dllimport) int send(u64 s, const char *buf, int len, int flags);
__declspec(dllimport) int closesocket(u64 s);

static _Atomic i32 g_wsa_state = 0;

static bool win_wsa_ensure(void) {
    i32 st = atomic_load_explicit(&g_wsa_state, memory_order_acquire);
    if (st == 2) return true;
    if (st == 3) return false;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_wsa_state, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        u8 wsa[512];
        int rc = WSAStartup(0x0202u, wsa);
        atomic_store_explicit(&g_wsa_state, rc == 0 ? 2 : 3, memory_order_release);
        return rc == 0;
    }
    for (;;) {
        sys_cpu_relax();
        st = atomic_load_explicit(&g_wsa_state, memory_order_acquire);
        if (st == 2) return true;
        if (st == 3) return false;
    }
}

i64 sys_tcp_connect(u32 ip_be, u16 port_h, i32 timeout_sec) {
    if (port_h == 0 || timeout_sec <= 0 || timeout_sec > 2147483)
        return -1;
    if (!win_wsa_ensure())
        return -1;
    u64 s = socket(2 /* AF_INET */, 1 /* SOCK_STREAM */, 6 /* IPPROTO_TCP */);
    if (s == ~(u64)0)
        return -1;
    DWORD ms = (DWORD)(timeout_sec * 1000);
    (void)setsockopt(s, 0xFFFF, 0x1005 /* SO_SNDTIMEO */, &ms, (int)sizeof(ms));
    (void)setsockopt(s, 0xFFFF, 0x1006 /* SO_RCVTIMEO */, &ms, (int)sizeof(ms));
    struct {
        u16 sin_family;
        u16 sin_port;
        u32 sin_addr;
        u8  sin_zero[8];
    } sa = {};
    sa.sin_family = 2;
    sa.sin_port = (u16)((port_h >> 8) | (port_h << 8));
    sa.sin_addr = ip_be;
    if (connect(s, &sa, (int)sizeof(sa)) != 0) {
        (void)closesocket(s);
        return -1;
    }
    return (i64)s;
}

bool sys_tcp_send_all(i64 sock, const u8 *data, usize len) {
    u64 s = (u64)sock;
    usize sent = 0;
    while (sent < len) {
        usize rem = len - sent;
        int chunk = rem > 1048576u ? 1048576 : (int)rem;
        int n = send(s, (const char *)(data + sent), chunk, 0);
        if (n <= 0)
            return false;
        sent += (usize)n;
    }
    return true;
}

void sys_tcp_close(i64 sock) {
    if (sock != -1)
        (void)closesocket((u64)sock);
}

#endif // _WIN32
