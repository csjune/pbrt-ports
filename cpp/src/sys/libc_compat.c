// cpp/src/sys/libc_compat.c — Zero-CRT C runtime compatibility layer for cpp.
// Provides malloc/free, buffered FILE*, string/parse/sort, time, POSIX fs wrappers,
// standard C libm symbols (delegating to math.c), and 128-bit integer helpers.

#include "io_fmt.h"
#include "math.h"
#include "mem.h"
#include "syscall.h"
#include "thread.h"
#include "tls.h"

// Forward-declare ZSTD/C headers symbols without pulling host libc headers
typedef struct CppFile CppFile;

#define CPP_EOF (-1)
#define CPP_SEEK_SET 0
#define CPP_SEEK_CUR 1
#define CPP_SEEK_END 2

// ============================================================================
// Allocation
// ============================================================================

void *malloc(usize size) { return sys_alloc(size ? size : 1u); }

void *calloc(usize nmemb, usize size) {
    usize total = 0;
    if (__builtin_mul_overflow(nmemb, size, &total))
        return nullptr;
    return sys_alloc_zero(total ? total : 1u);
}

void *realloc(void *ptr, usize size) { return sys_realloc(ptr, size); }

void free(void *ptr) { sys_free(ptr); }

int posix_memalign(void **memptr, usize alignment, usize size) {
    if (!memptr || alignment < sizeof(void *) || (alignment & (alignment - 1u)) != 0)
        return 22; // EINVAL
    void *p = sys_alloc_aligned(size ? size : 1u, alignment);
    if (!p) return 12; // ENOMEM
    *memptr = p;
    return 0;
}

void *aligned_alloc(usize alignment, usize size) {
    if (alignment == 0 || (alignment & (alignment - 1u)) != 0)
        return nullptr;
    return sys_alloc_aligned(size ? size : 1u, alignment);
}

// ============================================================================
// Process & errno
// ============================================================================

i32 *__errno_location(void) { return cpp_errno_ptr(); }

void abort(void) {
    static const char msg[] = "cpp: abort()\n";
    (void)sys_write_all(2, msg, sizeof(msg) - 1);
    sys_exit_group(134);
}

void _Exit(int status) { sys_exit_group(status); }

void exit(int status) {
    extern int fflush(CppFile *);
    (void)fflush(nullptr);
    cpp_run_thread_dtors();
    cpp_cxa_finalize(nullptr);
    sys_exit_group(status);
}

void quick_exit(int status) { sys_exit_group(status); }

int atexit(void (*fn)(void)) {
    return cpp_cxa_atexit((CppDtorFn)fn, nullptr, nullptr);
}

char *getenv(const char *name) {
    return (char *)sys_getenv(name);
}

char *strerror(int errnum) {
    switch (errnum) {
    case 0: return (char *)"Success";
    case 1: return (char *)"Operation not permitted";
    case 2: return (char *)"No such file or directory";
    case 4: return (char *)"Interrupted system call";
    case 5: return (char *)"Input/output error";
    case 9: return (char *)"Bad file descriptor";
    case 11: return (char *)"Resource temporarily unavailable";
    case 12: return (char *)"Out of memory";
    case 13: return (char *)"Permission denied";
    case 16: return (char *)"Device or resource busy";
    case 17: return (char *)"File exists";
    case 20: return (char *)"Not a directory";
    case 21: return (char *)"Is a directory";
    case 22: return (char *)"Invalid argument";
    case 24: return (char *)"Too many open files";
    case 28: return (char *)"No space left on device";
    case 30: return (char *)"Read-only file system";
    case 34: return (char *)"Numerical result out of range";
    default: return (char *)"Unknown error";
    }
}

char *setlocale(int category, const char *locale) {
    (void)category;
    (void)locale;
    return (char *)"C";
}

// ============================================================================
// Buffered FILE* (stdin / stdout / stderr + file streams)
// ============================================================================

struct CppFile {
    i32      fd;
    u8       flags;    // 1=read, 2=write, 4=eof, 8=err, 16=owned, 32=linebuf, 64=unbuf, 128=static
    bool     has_unget;
    u8       unget_ch;
    u8       buf_mode; // 0=idle, 1=read, 2=write
    u8      *buf;
    usize    buf_cap;
    usize    buf_pos;
    usize    buf_len;
    i64      pos; // tracked logical position for seekable files
    SysMutex lock;
    CppFile *next_open;
    CppFile *prev_open;
};

static SysMutex g_open_files_lock = {0};
static CppFile *g_open_files_head = nullptr;

static void open_files_add(CppFile *f) {
    sys_mutex_lock(&g_open_files_lock);
    f->prev_open = nullptr;
    f->next_open = g_open_files_head;
    if (g_open_files_head) g_open_files_head->prev_open = f;
    g_open_files_head = f;
    sys_mutex_unlock(&g_open_files_lock);
}

static void open_files_remove(CppFile *f) {
    sys_mutex_lock(&g_open_files_lock);
    if (f->prev_open) f->prev_open->next_open = f->next_open;
    else if (g_open_files_head == f) g_open_files_head = f->next_open;
    if (f->next_open) f->next_open->prev_open = f->prev_open;
    f->prev_open = nullptr;
    f->next_open = nullptr;
    sys_mutex_unlock(&g_open_files_lock);
}

static CppFile g_stdin  = { .fd = 0, .flags = 1 | 64 | 128 };
static CppFile g_stdout = { .fd = 1, .flags = 2 | 32 | 128 };
static CppFile g_stderr = { .fd = 2, .flags = 2 | 64 | 128 };

CppFile *stdin  = &g_stdin;
CppFile *stdout = &g_stdout;
CppFile *stderr = &g_stderr;

#if defined(__linux__)
static i32 cpp_open_flags_mode(const char *mode, u8 *out_flags) {
    bool r = false, w = false, a = false, plus = false;
    for (const char *p = mode; p && *p; ++p) {
        if (*p == 'r') r = true;
        else if (*p == 'w') w = true;
        else if (*p == 'a') a = true;
        else if (*p == '+') plus = true;
    }
    i32 flags = O_CLOEXEC;
    u8 mf = 16;
    if (plus) { flags |= O_RDWR; mf |= 1 | 2; }
    else if (r) { flags |= O_RDONLY; mf |= 1; }
    else { flags |= O_WRONLY; mf |= 2; }
    if (w) flags |= O_CREAT | O_TRUNC;
    if (a) flags |= O_CREAT | O_APPEND;
    *out_flags = mf;
    return flags;
}
#endif

static bool file_flush_unlocked(CppFile *f) {
    if (!f || f->buf_mode != 2 || !(f->flags & 2) || !f->buf || f->buf_pos == 0)
        return true;
    bool ok = sys_write_all(f->fd, f->buf, f->buf_pos);
    if (!ok) f->flags |= 8;
    f->pos += (i64)f->buf_pos;
    f->buf_pos = 0;
    f->buf_mode = 0;
    return ok;
}

static void file_drop_read_buf_unlocked(CppFile *f) {
    if (!f || f->buf_mode != 1) return;
    i64 unread = (f->buf_len > f->buf_pos) ? (i64)(f->buf_len - f->buf_pos) : 0;
    if (f->has_unget) ++unread;
    if (unread > 0) (void)sys_lseek(f->fd, -unread, CPP_SEEK_CUR);
    f->buf_pos = 0;
    f->buf_len = 0;
    f->has_unget = false;
    f->buf_mode = 0;
}

CppFile *fopen(const char *path, const char *mode) {
    if (!path || !mode) return nullptr;
#if defined(__linux__)
    u8 mf = 0;
    i32 flags = cpp_open_flags_mode(mode, &mf);
    i32 fd = sys_openat(AT_FDCWD, path, flags, 0644);
    if (fd < 0) {
        *cpp_errno_ptr() = -fd;
        return nullptr;
    }
#else
    u8 mf = 16;
    if (mode[0] == 'r') mf |= 1;
    else if (mode[0] == 'w' || mode[0] == 'a') mf |= 2;
    for (const char *p = mode; *p; ++p)
        if (*p == '+') mf |= 3;
    i32 fd = sys_open_mode(path, mode);
    if (fd < 0) {
        *cpp_errno_ptr() = -fd;
        return nullptr;
    }
#endif
    CppFile *f = (CppFile *)sys_alloc_zero(sizeof(CppFile));
    if (!f) { (void)sys_close(fd); return nullptr; }
    f->fd = fd;
    f->flags = mf;
    f->buf_cap = 16384u;
    f->buf = (u8 *)sys_alloc(f->buf_cap);
    if (!f->buf) f->buf_cap = 0;
    sys_mutex_init(&f->lock);
    if (mf & 2) open_files_add(f);
    return f;
}

int fclose(CppFile *f) {
    if (!f) return CPP_EOF;
    if ((f->flags & 2) && !(f->flags & 128)) open_files_remove(f);
    sys_mutex_lock(&f->lock);
    bool ok = file_flush_unlocked(f);
    i32 rc = 0;
    if (f->flags & 16)
        rc = sys_close(f->fd);
    if (rc != 0 && ok)
        *cpp_errno_ptr() = -rc;
    sys_mutex_unlock(&f->lock);
    if (f->buf) sys_free(f->buf);
    if (!(f->flags & 128)) sys_free(f);
    return (ok && rc == 0) ? 0 : CPP_EOF;
}

int fflush(CppFile *f) {
    if (!f) {
        int r1 = fflush(stdout);
        int r2 = fflush(stderr);
        bool all_ok = (r1 == 0 && r2 == 0);
        sys_mutex_lock(&g_open_files_lock);
        for (CppFile *cur = g_open_files_head; cur; cur = cur->next_open) {
            sys_mutex_lock(&cur->lock);
            if (!file_flush_unlocked(cur)) all_ok = false;
            sys_mutex_unlock(&cur->lock);
        }
        sys_mutex_unlock(&g_open_files_lock);
        return all_ok ? 0 : CPP_EOF;
    }
    sys_mutex_lock(&f->lock);
    bool ok = file_flush_unlocked(f);
    sys_mutex_unlock(&f->lock);
    return ok ? 0 : CPP_EOF;
}

usize fread(void *ptr, usize size, usize nmemb, CppFile *f) {
    if (!f || !ptr || size == 0 || nmemb == 0) return 0;
    usize want = 0;
    if (__builtin_mul_overflow(size, nmemb, &want)) return 0;
    u8 *dst = (u8 *)ptr;
    usize got = 0;
    sys_mutex_lock(&f->lock);
    if (f->buf_mode == 2) (void)file_flush_unlocked(f);
    if (f->has_unget && want > 0) {
        dst[got++] = f->unget_ch;
        f->has_unget = false;
        f->pos += 1;
    }
    while (got < want) {
        if (f->buf && f->buf_mode == 1 && f->buf_pos < f->buf_len) {
            usize avail = f->buf_len - f->buf_pos;
            usize take = (want - got < avail) ? (want - got) : avail;
            memcpy(dst + got, f->buf + f->buf_pos, take);
            f->buf_pos += take;
            f->pos += (i64)take;
            got += take;
            continue;
        }
        if ((want - got) >= 4096u || !f->buf || f->buf_cap == 0 || (f->flags & 64)) {
            f->buf_pos = 0;
            f->buf_len = 0;
            f->buf_mode = 0;
            isize r = sys_read(f->fd, dst + got, want - got);
            if (r == -EINTR) continue;
            if (r < 0) { f->flags |= 8; break; }
            if (r == 0) { f->flags |= 4; break; }
            f->pos += (i64)r;
            got += (usize)r;
        } else {
            f->buf_pos = 0;
            f->buf_len = 0;
            f->buf_mode = 1;
            isize r = sys_read(f->fd, f->buf, f->buf_cap);
            if (r == -EINTR) continue;
            if (r < 0) { f->flags |= 8; f->buf_mode = 0; break; }
            if (r == 0) { f->flags |= 4; f->buf_mode = 0; break; }
            f->buf_len = (usize)r;
        }
    }
    sys_mutex_unlock(&f->lock);
    return got / size;
}

usize fwrite(const void *ptr, usize size, usize nmemb, CppFile *f) {
    if (!f || !ptr || size == 0 || nmemb == 0) return 0;
    usize want = 0;
    if (__builtin_mul_overflow(size, nmemb, &want)) return 0;
    const u8 *src = (const u8 *)ptr;
    sys_mutex_lock(&f->lock);
    if (f->buf_mode == 1) file_drop_read_buf_unlocked(f);
    bool ok = true;
    if (!f->buf || f->buf_cap == 0 || (f->flags & 64)) {
        ok = sys_write_all(f->fd, src, want);
        if (ok) f->pos += (i64)want;
        else f->flags |= 8;
    } else if (f->flags & 32) {
        // Line-buffered stdout
        if (want >= f->buf_cap) {
            ok = file_flush_unlocked(f) && sys_write_all(f->fd, src, want);
            if (ok) f->pos += (i64)want;
            else f->flags |= 8;
        } else {
            if (f->buf_pos + want > f->buf_cap)
                ok = file_flush_unlocked(f);
            if (ok) {
                f->buf_mode = 2;
                memcpy(f->buf + f->buf_pos, src, want);
                f->buf_pos += want;
                if (memchr(src, '\n', want) != nullptr)
                    ok = file_flush_unlocked(f);
            }
        }
    } else {
        if (want >= f->buf_cap) {
            ok = file_flush_unlocked(f) && sys_write_all(f->fd, src, want);
            if (ok) f->pos += (i64)want;
            else f->flags |= 8;
        } else {
            if (f->buf_pos + want > f->buf_cap)
                ok = file_flush_unlocked(f);
            if (ok) {
                f->buf_mode = 2;
                memcpy(f->buf + f->buf_pos, src, want);
                f->buf_pos += want;
            }
        }
    }
    sys_mutex_unlock(&f->lock);
    return ok ? nmemb : 0;
}

int fgetc(CppFile *f) {
    u8 ch = 0;
    return fread(&ch, 1, 1, f) == 1 ? (int)ch : CPP_EOF;
}
int getc(CppFile *f) { return fgetc(f); }
int getchar(void) { return fgetc(stdin); }

int ungetc(int c, CppFile *f) {
    if (!f || c == CPP_EOF) return CPP_EOF;
    sys_mutex_lock(&f->lock);
    f->has_unget = true;
    f->unget_ch = (u8)c;
    f->flags &= (u8)~4u;
    f->pos -= 1;
    sys_mutex_unlock(&f->lock);
    return (int)(u8)c;
}

char *fgets(char *s, int size, CppFile *f) {
    if (!s || size <= 0 || !f) return nullptr;
    int i = 0;
    while (i + 1 < size) {
        int c = fgetc(f);
        if (c == CPP_EOF) break;
        s[i++] = (char)c;
        if (c == '\n') break;
    }
    if (i == 0) return nullptr;
    s[i] = '\0';
    return s;
}

int fputc(int c, CppFile *f) {
    u8 ch = (u8)c;
    return fwrite(&ch, 1, 1, f) == 1 ? (int)ch : CPP_EOF;
}
int putc(int c, CppFile *f) { return fputc(c, f); }
int putchar(int c) { return fputc(c, stdout); }
int fputs(const char *s, CppFile *f) {
    if (!s) return CPP_EOF;
    usize n = strlen(s);
    return fwrite(s, 1, n, f) == n ? (int)n : CPP_EOF;
}
int puts(const char *s) {
    if (fputs(s, stdout) == CPP_EOF) return CPP_EOF;
    return fputc('\n', stdout);
}

int feof(CppFile *f) { return f ? ((f->flags & 4) != 0) : 1; }
int ferror(CppFile *f) { return f ? ((f->flags & 8) != 0) : 1; }
void clearerr(CppFile *f) { if (f) f->flags &= (u8)~(4u | 8u); }
int fileno(CppFile *f) { return f ? f->fd : -1; }
int isatty(int fd) { (void)fd; return 0; }
int setvbuf(CppFile *f, char *buf, int mode, usize size) {
    (void)f; (void)buf; (void)mode; (void)size;
    return 0;
}

int fseeko(CppFile *f, i64 offset, int whence) {
    if (!f) return -1;
    sys_mutex_lock(&f->lock);
    if (!file_flush_unlocked(f)) { sys_mutex_unlock(&f->lock); return -1; }
    i64 target = offset;
    if (whence == CPP_SEEK_CUR) {
        i64 buffered = (f->buf_mode == 1 && f->buf_len > f->buf_pos) ? (i64)(f->buf_len - f->buf_pos) : 0;
        target = offset - buffered - (f->has_unget ? 1 : 0);
    }
    i64 np = sys_lseek(f->fd, target, whence);
    if (np < 0) {
#if defined(__linux__)
        *cpp_errno_ptr() = (i32)(-np);
#endif
        sys_mutex_unlock(&f->lock);
        return -1;
    }
    f->buf_pos = 0;
    f->buf_len = 0;
    f->buf_mode = 0;
    f->has_unget = false;
    f->flags &= (u8)~4u;
    f->pos = np;
    sys_mutex_unlock(&f->lock);
    return 0;
}
int fseek(CppFile *f, long offset, int whence) { return fseeko(f, (i64)offset, whence); }

i64 ftello(CppFile *f) {
    if (!f) return -1;
    sys_mutex_lock(&f->lock);
    i64 p = f->pos + (i64)(f->buf_mode == 2 ? f->buf_pos : 0);
    sys_mutex_unlock(&f->lock);
    return p;
}
long ftell(CppFile *f) { return (long)ftello(f); }
void rewind(CppFile *f) { (void)fseeko(f, 0, CPP_SEEK_SET); clearerr(f); }

int vsnprintf(char *buf, usize size, const char *fmt, va_list ap) {
    return (int)c_vsnprintf(buf, size, fmt, ap);
}

int snprintf(char *buf, usize size, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = (int)c_vsnprintf(buf, size, fmt, ap);
    va_end(ap);
    return r;
}

int vsprintf(char *buf, const char *fmt, va_list ap) {
    return (int)c_vsnprintf(buf, (usize)0x7fffffff, fmt, ap);
}

int sprintf(char *buf, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = (int)c_vsnprintf(buf, (usize)0x7fffffff, fmt, ap);
    va_end(ap);
    return r;
}

int vfprintf(CppFile *f, const char *fmt, va_list ap) {
    char stack_buf[4096];
    va_list ap2;
    va_copy(ap2, ap);
    usize need = c_vsnprintf(stack_buf, sizeof(stack_buf), fmt, ap);
    if (need < sizeof(stack_buf)) {
        va_end(ap2);
        return (fwrite(stack_buf, 1, need, f) == need) ? (int)need : CPP_EOF;
    }
    char *dyn = (char *)sys_alloc(need + 1);
    if (!dyn) { va_end(ap2); return CPP_EOF; }
    usize got = c_vsnprintf(dyn, need + 1, fmt, ap2);
    va_end(ap2);
    usize wrote = fwrite(dyn, 1, got, f);
    sys_free(dyn);
    return (wrote == got) ? (int)got : CPP_EOF;
}

int fprintf(CppFile *f, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vfprintf(f, fmt, ap);
    va_end(ap);
    return r;
}

int vprintf(const char *fmt, va_list ap) { return vfprintf(stdout, fmt, ap); }

int printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vfprintf(stdout, fmt, ap);
    va_end(ap);
    return r;
}

// ============================================================================
// String, ctype, parse, sort helpers
// ============================================================================

char *strcpy(char *dst, const char *src) {
    char *d = dst;
    while ((*d++ = *src++) != '\0') {}
    return dst;
}
char *strncpy(char *dst, const char *src, usize n) {
    usize i = 0;
    for (; i < n && src[i]; ++i) dst[i] = src[i];
    for (; i < n; ++i) dst[i] = '\0';
    return dst;
}
char *strcat(char *dst, const char *src) {
    char *d = dst;
    while (*d) ++d;
    while ((*d++ = *src++) != '\0') {}
    return dst;
}
char *strncat(char *dst, const char *src, usize n) {
    char *d = dst;
    while (*d) ++d;
    usize i = 0;
    for (; i < n && src[i]; ++i) *d++ = src[i];
    *d = '\0';
    return dst;
}
char *strchr(const char *s, int c) { return (char *)c_strchr(s, c); }
char *strrchr(const char *s, int c) { return (char *)c_strrchr(s, c); }
char *strstr(const char *hay, const char *needle) { return (char *)c_strstr(hay, needle); }
char *strdup(const char *s) { return c_strdup(s); }
char *strndup(const char *s, usize n) { return c_strndup(s, n); }

usize strspn(const char *s, const char *accept) {
    usize n = 0;
    for (; s[n]; ++n) {
        if (!c_strchr(accept, s[n])) break;
    }
    return n;
}
usize strcspn(const char *s, const char *reject) {
    usize n = 0;
    for (; s[n]; ++n) {
        if (c_strchr(reject, s[n])) break;
    }
    return n;
}
char *strpbrk(const char *s, const char *accept) {
    for (; *s; ++s) {
        if (c_strchr(accept, *s)) return (char *)s;
    }
    return nullptr;
}

static int lower_ch(unsigned char c) { return (c >= 'A' && c <= 'Z') ? (c + 32) : c; }
int strcasecmp(const char *a, const char *b) {
    while (*a && *b) {
        int d = lower_ch((unsigned char)*a) - lower_ch((unsigned char)*b);
        if (d != 0) return d;
        ++a; ++b;
    }
    return lower_ch((unsigned char)*a) - lower_ch((unsigned char)*b);
}
int _stricmp(const char *a, const char *b) { return strcasecmp(a, b); }
int strncasecmp(const char *a, const char *b, usize n) {
    for (usize i = 0; i < n; ++i) {
        int d = lower_ch((unsigned char)a[i]) - lower_ch((unsigned char)b[i]);
        if (d != 0) return d;
        if (!a[i]) return 0;
    }
    return 0;
}

int isspace(int c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'; }
int isdigit(int c) { return c >= '0' && c <= '9'; }
int isxdigit(int c) { return isdigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }
int isalpha(int c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
int isalnum(int c) { return isalpha(c) || isdigit(c); }
int isupper(int c) { return c >= 'A' && c <= 'Z'; }
int islower(int c) { return c >= 'a' && c <= 'z'; }
int isprint(int c) { return c >= 0x20 && c <= 0x7e; }
int tolower(int c) { return isupper(c) ? (c + 32) : c; }
int toupper(int c) { return islower(c) ? (c - 32) : c; }

long long strtoll(const char *s, char **endptr, int base) {
    const char *ep = nullptr;
    i64 v = c_strtoll(s, &ep, base);
    if (endptr) *endptr = (char *)ep;
    return v;
}
unsigned long long strtoull(const char *s, char **endptr, int base) {
    const char *ep = nullptr;
    u64 v = c_strtoull(s, &ep, base);
    if (endptr) *endptr = (char *)ep;
    return v;
}
long strtol(const char *s, char **endptr, int base) { return (long)strtoll(s, endptr, base); }
unsigned long strtoul(const char *s, char **endptr, int base) { return (unsigned long)strtoull(s, endptr, base); }
double strtod(const char *s, char **endptr) {
    const char *ep = nullptr;
    f64 v = c_strtod(s, &ep);
    if (endptr) *endptr = (char *)ep;
    return v;
}
float strtof(const char *s, char **endptr) {
    const char *ep = nullptr;
    f32 v = c_strtof(s, &ep);
    if (endptr) *endptr = (char *)ep;
    return v;
}
long double strtold(const char *s, char **endptr) { return (long double)strtod(s, endptr); }
int atoi(const char *s) { return (int)c_strtoll(s, nullptr, 10); }
long atol(const char *s) { return (long)c_strtoll(s, nullptr, 10); }
long long atoll(const char *s) { return c_strtoll(s, nullptr, 10); }
double atof(const char *s) { return c_strtod(s, nullptr); }

// __isoc23_* / __isoc99_* aliases
long __isoc23_strtol(const char *s, char **e, int b) { return strtol(s, e, b); }
long long __isoc23_strtoll(const char *s, char **e, int b) { return strtoll(s, e, b); }
unsigned long long __isoc23_strtoull(const char *s, char **e, int b) { return strtoull(s, e, b); }

// Simple freestanding vsscanf (handles %d %u %ld %lu %lld %llu %x %f %lf %s %c %n %% and width)
int vsscanf(const char *str, const char *fmt, va_list ap) {
    const char *s = str;
    const char *f = fmt;
    int assigned = 0;
    while (*f) {
        if (isspace((unsigned char)*f)) {
            while (isspace((unsigned char)*s)) ++s;
            while (isspace((unsigned char)*f)) ++f;
            continue;
        }
        if (*f != '%') {
            if (*s != *f) break;
            ++s; ++f;
            continue;
        }
        ++f;
        if (*f == '%') { if (*s != '%') break; ++s; ++f; continue; }
        bool suppress = false;
        if (*f == '*') { suppress = true; ++f; }
        int width = 0;
        while (isdigit((unsigned char)*f)) { width = width * 10 + (*f - '0'); ++f; }
        int lmod = 0;
        while (*f == 'l') { ++lmod; ++f; }
        if (*f == 'h') { while (*f == 'h') ++f; }
        char conv = *f++;
        if (conv == 'n') {
            if (!suppress) { *va_arg(ap, int *) = (int)(s - str); }
            continue;
        }
        if (conv != 'c') while (isspace((unsigned char)*s)) ++s;
        if (!*s) break;
        if (conv == 'c') {
            int cnt = width > 0 ? width : 1;
            char *dst = suppress ? nullptr : va_arg(ap, char *);
            for (int i = 0; i < cnt && *s; ++i) { if (dst) dst[i] = *s; ++s; }
            if (!suppress) ++assigned;
        } else if (conv == 's') {
            char *dst = suppress ? nullptr : va_arg(ap, char *);
            int i = 0;
            while (*s && !isspace((unsigned char)*s) && (width == 0 || i < width)) {
                if (dst) dst[i] = *s;
                ++i; ++s;
            }
            if (dst) dst[i] = '\0';
            if (i == 0) break;
            if (!suppress) ++assigned;
        } else if (conv == 'd' || conv == 'i' || conv == 'u' || conv == 'x' || conv == 'X') {
            char tmp[128];
            int i = 0;
            while (*s && i < 127 && (width == 0 || i < width)) {
                char c = *s;
                if (isspace((unsigned char)c) || c == ',' || c == ')') break;
                tmp[i++] = c; ++s;
            }
            tmp[i] = '\0';
            const char *ep = nullptr;
            int base = (conv == 'x' || conv == 'X') ? 16 : (conv == 'i' ? 0 : 10);
            if (conv == 'u' || conv == 'x' || conv == 'X') {
                u64 v = c_strtoull(tmp, &ep, base);
                if (ep == tmp) break;
                s -= (i - (ep - tmp));
                if (!suppress) {
                    if (lmod >= 2) *va_arg(ap, unsigned long long *) = v;
                    else if (lmod == 1) *va_arg(ap, unsigned long *) = (unsigned long)v;
                    else *va_arg(ap, unsigned int *) = (unsigned int)v;
                    ++assigned;
                }
            } else {
                i64 v = c_strtoll(tmp, &ep, base);
                if (ep == tmp) break;
                s -= (i - (ep - tmp));
                if (!suppress) {
                    if (lmod >= 2) *va_arg(ap, long long *) = v;
                    else if (lmod == 1) *va_arg(ap, long *) = (long)v;
                    else *va_arg(ap, int *) = (int)v;
                    ++assigned;
                }
            }
        } else if (conv == 'f' || conv == 'e' || conv == 'g' || conv == 'E' || conv == 'G') {
            char tmp[128];
            int i = 0;
            while (*s && i < 127 && (width == 0 || i < width)) {
                char c = *s;
                if (isspace((unsigned char)c) || c == ',' || c == ')') break;
                tmp[i++] = c; ++s;
            }
            tmp[i] = '\0';
            const char *ep = nullptr;
            f64 v = c_strtod(tmp, &ep);
            if (ep == tmp) break;
            s -= (i - (ep - tmp));
            if (!suppress) {
                if (lmod >= 1) *va_arg(ap, double *) = v;
                else *va_arg(ap, float *) = (float)v;
                ++assigned;
            }
        } else {
            break;
        }
    }
    return assigned;
}

int sscanf(const char *str, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vsscanf(str, fmt, ap);
    va_end(ap);
    return r;
}

int vfscanf(CppFile *file, const char *fmt, va_list ap) {
    if (!file || !fmt) return CPP_EOF;
    const char *f = fmt;
    int assigned = 0;
    int consumed = 0;
    bool hit_eof = false;
    while (*f) {
        if (isspace((unsigned char)*f)) {
            int c;
            while ((c = fgetc(file)) != CPP_EOF && isspace(c)) ++consumed;
            if (c != CPP_EOF) (void)ungetc(c, file);
            else hit_eof = true;
            while (isspace((unsigned char)*f)) ++f;
            continue;
        }
        if (*f != '%') {
            int c = fgetc(file);
            if (c == CPP_EOF) { hit_eof = true; break; }
            if (c != (unsigned char)*f) { (void)ungetc(c, file); break; }
            ++consumed;
            ++f;
            continue;
        }
        ++f;
        if (*f == '%') {
            int c = fgetc(file);
            if (c == CPP_EOF) { hit_eof = true; break; }
            if (c != '%') { (void)ungetc(c, file); break; }
            ++consumed;
            ++f;
            continue;
        }
        bool suppress = false;
        if (*f == '*') { suppress = true; ++f; }
        int width = 0;
        while (isdigit((unsigned char)*f)) { width = width * 10 + (*f - '0'); ++f; }
        int lmod = 0;
        while (*f == 'l') { ++lmod; ++f; }
        if (*f == 'h') { while (*f == 'h') ++f; }
        char conv = *f++;
        if (conv == 'n') {
            if (!suppress) *va_arg(ap, int *) = consumed;
            continue;
        }
        if (conv != 'c') {
            int c;
            while ((c = fgetc(file)) != CPP_EOF && isspace(c)) ++consumed;
            if (c == CPP_EOF) { hit_eof = true; break; }
            (void)ungetc(c, file);
        }
        if (conv == 'c') {
            int cnt = width > 0 ? width : 1;
            char *dst = suppress ? nullptr : va_arg(ap, char *);
            int i = 0;
            for (; i < cnt; ++i) {
                int c = fgetc(file);
                if (c == CPP_EOF) { hit_eof = true; break; }
                if (dst) dst[i] = (char)c;
                ++consumed;
            }
            if (i < cnt) break;
            if (!suppress) ++assigned;
        } else if (conv == 's') {
            char *dst = suppress ? nullptr : va_arg(ap, char *);
            int i = 0;
            for (;;) {
                if (width > 0 && i >= width) break;
                int c = fgetc(file);
                if (c == CPP_EOF) { hit_eof = true; break; }
                if (isspace(c)) { (void)ungetc(c, file); break; }
                if (dst) dst[i] = (char)c;
                ++i; ++consumed;
            }
            if (i == 0) break;
            if (dst) dst[i] = '\0';
            if (!suppress) ++assigned;
        } else if (conv == 'd' || conv == 'i' || conv == 'u' || conv == 'x' || conv == 'X') {
            char tmp[128];
            int i = 0;
            int lim = (width > 0 && width < 127) ? width : 127;
            while (i < lim) {
                int c = fgetc(file);
                if (c == CPP_EOF) { hit_eof = true; break; }
                bool ok = false;
                if (i == 0 && (c == '+' || c == '-')) ok = true;
                else if (c >= '0' && c <= '9') ok = true;
                else if ((conv == 'x' || conv == 'X' || conv == 'i') &&
                         ((c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') ||
                          ((c == 'x' || c == 'X') && i <= 2))) ok = true;
                if (!ok) { (void)ungetc(c, file); break; }
                tmp[i++] = (char)c;
            }
            tmp[i] = '\0';
            const char *ep = nullptr;
            int base = (conv == 'x' || conv == 'X') ? 16 : (conv == 'i' ? 0 : 10);
            if (conv == 'u' || conv == 'x' || conv == 'X') {
                u64 v = c_strtoull(tmp, &ep, base);
                if (ep == tmp) break;
                consumed += (int)(ep - tmp);
                if (!suppress) {
                    if (lmod >= 2) *va_arg(ap, unsigned long long *) = v;
                    else if (lmod == 1) *va_arg(ap, unsigned long *) = (unsigned long)v;
                    else *va_arg(ap, unsigned int *) = (unsigned int)v;
                    ++assigned;
                }
            } else {
                i64 v = c_strtoll(tmp, &ep, base);
                if (ep == tmp) break;
                consumed += (int)(ep - tmp);
                if (!suppress) {
                    if (lmod >= 2) *va_arg(ap, long long *) = v;
                    else if (lmod == 1) *va_arg(ap, long *) = (long)v;
                    else *va_arg(ap, int *) = (int)v;
                    ++assigned;
                }
            }
        } else if (conv == 'f' || conv == 'e' || conv == 'g' || conv == 'E' || conv == 'G') {
            char tmp[128];
            int i = 0;
            int lim = (width > 0 && width < 127) ? width : 127;
            bool seen_dot = false, seen_exp = false;
            while (i < lim) {
                int c = fgetc(file);
                if (c == CPP_EOF) { hit_eof = true; break; }
                bool ok = false;
                if (c >= '0' && c <= '9') ok = true;
                else if (i == 0 && (c == '+' || c == '-')) ok = true;
                else if (c == '.' && !seen_dot && !seen_exp) { seen_dot = true; ok = true; }
                else if ((c == 'e' || c == 'E') && !seen_exp && i > 0) { seen_exp = true; ok = true; }
                else if ((c == '+' || c == '-') && i > 0 && (tmp[i - 1] == 'e' || tmp[i - 1] == 'E')) ok = true;
                else if (i < 8 && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) {
                    // allow inf/infinity/nan prefixes only when no digit seen yet
                    bool any_dig = false;
                    for (int k = 0; k < i; ++k) if (tmp[k] >= '0' && tmp[k] <= '9') any_dig = true;
                    if (!any_dig) ok = true;
                }
                if (!ok) { (void)ungetc(c, file); break; }
                tmp[i++] = (char)c;
            }
            tmp[i] = '\0';
            const char *ep = nullptr;
            f64 v = c_strtod(tmp, &ep);
            if (ep == tmp) break;
            consumed += (int)(ep - tmp);
            if (!suppress) {
                if (lmod >= 1) *va_arg(ap, double *) = v;
                else *va_arg(ap, float *) = (float)v;
                ++assigned;
            }
        } else {
            break;
        }
    }
    return (assigned == 0 && hit_eof) ? CPP_EOF : assigned;
}

int fscanf(CppFile *f, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vfscanf(f, fmt, ap);
    va_end(ap);
    return r;
}

int scanf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int r = vfscanf(stdin, fmt, ap);
    va_end(ap);
    return r;
}

void perror(const char *s) {
    if (s && s[0]) fprintf(stderr, "%s: errno %d\n", s, *cpp_errno_ptr());
    else fprintf(stderr, "errno %d\n", *cpp_errno_ptr());
}

static void swap_bytes(u8 *a, u8 *b, usize size) {
    for (usize i = 0; i < size; ++i) {
        u8 t = a[i]; a[i] = b[i]; b[i] = t;
    }
}

void qsort(void *base, usize nmemb, usize size, int (*cmp)(const void *, const void *)) {
    if (!base || nmemb < 2 || size == 0 || !cmp) return;
    u8 *b = (u8 *)base;
    // Iterative quicksort with median-of-three pivot
    struct QsRange { usize lo, hi; } stack[64];
    int sp = 0;
    stack[sp++] = (struct QsRange){ 0, nmemb - 1 };
    while (sp > 0) {
        usize lo = stack[--sp].lo;
        usize hi = stack[sp].hi;
        while (hi > lo) {
            if (hi - lo < 16) {
                for (usize i = lo + 1; i <= hi; ++i) {
                    usize j = i;
                    while (j > lo && cmp(b + j * size, b + (j - 1) * size) < 0) {
                        swap_bytes(b + j * size, b + (j - 1) * size, size);
                        --j;
                    }
                }
                break;
            }
            usize mid = lo + (hi - lo) / 2;
            if (cmp(b + mid * size, b + lo * size) < 0) swap_bytes(b + mid * size, b + lo * size, size);
            if (cmp(b + hi * size, b + lo * size) < 0) swap_bytes(b + hi * size, b + lo * size, size);
            if (cmp(b + mid * size, b + hi * size) < 0) swap_bytes(b + mid * size, b + hi * size, size);
            u8 *piv = b + hi * size;
            usize i = lo;
            for (usize j = lo; j < hi; ++j) {
                if (cmp(b + j * size, piv) < 0) {
                    swap_bytes(b + i * size, b + j * size, size);
                    ++i;
                }
            }
            swap_bytes(b + i * size, b + hi * size, size);
            if (i - lo < hi - i) {
                if (i + 1 < hi) stack[sp++] = (struct QsRange){ i + 1, hi };
                hi = (i > 0) ? (i - 1) : 0;
            } else {
                if (i > lo + 1) stack[sp++] = (struct QsRange){ lo, i - 1 };
                lo = i + 1;
            }
        }
    }
}

void *bsearch(const void *key, const void *base, usize nmemb, usize size,
              int (*cmp)(const void *, const void *)) {
    const u8 *b = (const u8 *)base;
    usize lo = 0, hi = nmemb;
    while (lo < hi) {
        usize mid = lo + (hi - lo) / 2;
        int c = cmp(key, b + mid * size);
        if (c == 0) return (void *)(b + mid * size);
        if (c < 0) hi = mid;
        else lo = mid + 1;
    }
    return nullptr;
}

// ============================================================================
// POSIX filesystem / process / time helpers (Linux direct syscalls)
// ============================================================================

int remove(const char *path) {
    i32 r = sys_unlink(path);
    if (r == 0) return 0;
    return sys_rmdir(path) == 0 ? 0 : -1;
}

#if !defined(__APPLE__)
int rename(const char *oldpath, const char *newpath) {
#if defined(__linux__)
    i64 r = sys_call5(SYS_RENAMEAT2, AT_FDCWD, (i64)(uintptr_t)oldpath,
                      AT_FDCWD, (i64)(uintptr_t)newpath, 0);
    return r == 0 ? 0 : -1;
#else
    return sys_rename(oldpath, newpath) == 0 ? 0 : -1;
#endif
}

int getpid(void) {
#if defined(__linux__)
    return (int)sys_call0(SYS_GETPID);
#else
    return (int)sys_getpid();
#endif
}

int access(const char *path, int mode) {
#if defined(__linux__)
    return sys_faccessat(AT_FDCWD, path, mode) == 0 ? 0 : -1;
#else
    (void)mode;
    return sys_file_exists(path) ? 0 : -1;
#endif
}

int unlink(const char *path) { return sys_unlink(path) == 0 ? 0 : -1; }
int rmdir(const char *path) { return sys_rmdir(path) == 0 ? 0 : -1; }
int mkdir(const char *path, u32 mode) {
#if defined(__linux__)
    return sys_mkdirat(AT_FDCWD, path, mode) == 0 ? 0 : -1;
#else
    (void)mode;
    return sys_mkdir(path) == 0 ? 0 : -1;
#endif
}
int chdir(const char *path) {
#if defined(__linux__)
    return sys_call1(SYS_CHDIR, (i64)(uintptr_t)path) == 0 ? 0 : -1;
#else
    return sys_chdir(path) == 0 ? 0 : -1;
#endif
}
char *getcwd(char *buf, usize size) {
    if (!buf || size == 0) return nullptr;
    return sys_getcwd(buf, size) > 0 ? buf : nullptr;
}
#endif

char *realpath(const char *path, char *resolved) {
    if (!path) return nullptr;
    char *out = resolved ? resolved : (char *)sys_alloc(4096);
    if (!out) return nullptr;
    bool is_abs = (path[0] == '/');
#if defined(_WIN32)
    if ((path[0] == '\\' && path[1] == '\\') ||
        (isalpha((unsigned char)path[0]) && path[1] == ':' && (path[2] == '\\' || path[2] == '/')))
        is_abs = true;
#endif
    if (is_abs) {
        strncpy(out, path, 4095);
        out[4095] = '\0';
        return out;
    }
    char cwd[4096];
    if (sys_getcwd(cwd, sizeof(cwd)) <= 0) {
        if (!resolved) sys_free(out);
        return nullptr;
    }
    c_snprintf(out, 4096, "%s/%s", cwd, path);
    return out;
}

#if !defined(__APPLE__)
long sysconf(int name) {
    (void)name;
    return (long)sys_num_cpus();
}
#endif

int nanosleep_cpp(const void *req, void *rem) {
#if defined(__linux__)
    return (int)sys_call2(SYS_NANOSLEEP, (i64)(uintptr_t)req, (i64)(uintptr_t)rem);
#else
    typedef struct { i64 tv_sec; long tv_nsec; } CppTimespec;
    const CppTimespec *ts = (const CppTimespec *)req;
    (void)rem;
    if (ts && (ts->tv_sec > 0 || ts->tv_nsec > 0)) {
        u64 sec = ts->tv_sec > 0 ? (u64)ts->tv_sec : 0ull;
        u64 nsec = ts->tv_nsec > 0 ? (u64)ts->tv_nsec : 0ull;
        sys_sleep_ns(sec * 1000000000ull + nsec);
    }
    return 0;
#endif
}

i64 time(i64 *tloc) {
#if defined(__linux__)
    SysTimespec ts = {0, 0};
    (void)sys_call2(SYS_CLOCK_GETTIME, CLOCK_REALTIME, (i64)(uintptr_t)&ts);
    if (tloc) *tloc = ts.tv_sec;
    return ts.tv_sec;
#else
    i64 s = (i64)(sys_clock_realtime_ns() / 1000000000ull);
    if (tloc) *tloc = s;
    return s;
#endif
}

// ============================================================================
// Standard C libm exports (delegate to c/src/sys/math.c exact implementations)
// ============================================================================

f64 fabs(f64 x)           { return __builtin_fabs(x); }
f32 fabsf(f32 x)          { return __builtin_fabsf(x); }
f64 sqrt(f64 x)           { return __builtin_sqrt(x); }
f32 sqrtf(f32 x)          { return __builtin_sqrtf(x); }
f64 floor(f64 x)          { return __builtin_floor(x); }
f32 floorf(f32 x)         { return __builtin_floorf(x); }
f64 ceil(f64 x)           { return __builtin_ceil(x); }
f32 ceilf(f32 x)          { return __builtin_ceilf(x); }
f64 trunc(f64 x)          { return __builtin_trunc(x); }
f32 truncf(f32 x)         { return __builtin_truncf(x); }
f64 rint(f64 x)           { return __builtin_rint(x); }
f32 rintf(f32 x)          { return __builtin_rintf(x); }
f64 nearbyint(f64 x)      { return __builtin_rint(x); }
f32 nearbyintf(f32 x)     { return __builtin_rintf(x); }
f64 fma(f64 a, f64 b, f64 c) { return __builtin_fma(a, b, c); }
f32 fmaf(f32 a, f32 b, f32 c) { return __builtin_fmaf(a, b, c); }
f64 copysign(f64 x, f64 y) { return __builtin_copysign(x, y); }
f32 copysignf(f32 x, f32 y) { return __builtin_copysignf(x, y); }
f64 fmin(f64 x, f64 y)    { return __builtin_fmin(x, y); }
f32 fminf(f32 x, f32 y)   { return __builtin_fminf(x, y); }
f64 fmax(f64 x, f64 y)    { return __builtin_fmax(x, y); }
f32 fmaxf(f32 x, f32 y)   { return __builtin_fmaxf(x, y); }
f64 round(f64 x)          { return __builtin_round(x); }
f32 roundf(f32 x)         { return __builtin_roundf(x); }

// Test against the exact power-of-two bounds before converting. On NaN,
// infinity or overflow, return the minimum of the destination type.
long lround(f64 x) {
    f64 y = __builtin_round(x);
    return y >= (f64)LONG_MIN && y < -(f64)LONG_MIN ? (long)y : LONG_MIN;
}
long lroundf(f32 x) { return lround((f64)x); }

long long llround(f64 x) {
    f64 y = __builtin_round(x);
    return y >= (f64)LLONG_MIN && y < -(f64)LLONG_MIN ? (long long)y : LLONG_MIN;
}
long long llroundf(f32 x) { return llround((f64)x); }

f64 sin(f64 x)            { return c_sin(x); }
f32 sinf(f32 x)           { return c_sinf(x); }
f64 cos(f64 x)            { return c_cos(x); }
f32 cosf(f32 x)           { return c_cosf(x); }
void sincos(f64 x, f64 *s, f64 *c) { c_sincos(x, s, c); }
void sincosf(f32 x, f32 *s, f32 *c) { c_sincosf(x, s, c); }
f64 tan(f64 x)            { return c_tan(x); }
f32 tanf(f32 x)           { return c_tanf(x); }
f64 atan(f64 x)           { return c_atan(x); }
f32 atanf(f32 x)          { return c_atanf(x); }
f64 atan2(f64 y, f64 x)   { return c_atan2(y, x); }
f32 atan2f(f32 y, f32 x)  { return c_atan2f(y, x); }
f64 asin(f64 x)           { return c_asin(x); }
f32 asinf(f32 x)          { return c_asinf(x); }
f64 acos(f64 x)           { return c_acos(x); }
f32 acosf(f32 x)          { return c_acosf(x); }
f64 exp(f64 x)            { return c_exp(x); }
f32 expf(f32 x)           { return c_expf(x); }
f64 exp2(f64 x)           { return c_exp2(x); }
f32 exp2f(f32 x)          { return c_exp2f(x); }
f64 expm1(f64 x)          { return c_expm1(x); }
f32 expm1f(f32 x)         { return c_expm1f(x); }
f64 log(f64 x)            { return c_log(x); }
f32 logf(f32 x)           { return c_logf(x); }
f64 log2(f64 x)           { return c_log2(x); }
f32 log2f(f32 x)          { return c_log2f(x); }
f64 log10(f64 x)          { return c_log10(x); }
f32 log10f(f32 x)         { return c_log10f(x); }
f64 log1p(f64 x)          { return c_log1p(x); }
f32 log1pf(f32 x)         { return c_log1pf(x); }
f64 pow(f64 x, f64 y)     { return c_pow(x, y); }
f32 powf(f32 x, f32 y)    { return c_powf(x, y); }
f64 cbrt(f64 x)           { return c_cbrt(x); }
f32 cbrtf(f32 x)          { return c_cbrtf(x); }
f64 erf(f64 x)            { return c_erf(x); }
f32 erff(f32 x)           { return c_erff(x); }
f64 erfc(f64 x)           { return c_erfc(x); }
f32 erfcf(f32 x)          { return c_erfcf(x); }
f64 sinh(f64 x)           { return c_sinh(x); }
f32 sinhf(f32 x)          { return c_sinhf(x); }
f64 cosh(f64 x)           { return c_cosh(x); }
f32 coshf(f32 x)          { return c_coshf(x); }
f64 tanh(f64 x)           { return c_tanh(x); }
f32 tanhf(f32 x)          { return c_tanhf(x); }
f64 asinh(f64 x) {
    if (c_isnan(x) || x == 0.0) return x;
    f64 ax = x < 0.0 ? -x : x;
    f64 r;
    if (ax > 0x1p28) r = c_log(ax) + 0.693147180559945309417232121458176568;
    else if (ax < 0x1p-28) r = ax;
    else r = c_log1p(ax + (ax * ax) / (1.0 + __builtin_sqrt(ax * ax + 1.0)));
    return x < 0.0 ? -r : r;
}
f32 asinhf(f32 x)         { return (f32)asinh((f64)x); }
f64 acosh(f64 x) {
    if (c_isnan(x)) return x;
    if (x < 1.0) return __builtin_nan("");
    if (x > 0x1p28) return c_log(x) + 0.693147180559945309417232121458176568;
    f64 t = x - 1.0;
    return c_log1p(t + __builtin_sqrt(2.0 * t + t * t));
}
f32 acoshf(f32 x)         { return (f32)acosh((f64)x); }
f64 atanh(f64 x)          { return c_atanh(x); }
f32 atanhf(f32 x)         { return c_atanhf(x); }
f64 hypot(f64 x, f64 y)   { return c_hypot(x, y); }
f32 hypotf(f32 x, f32 y)  { return c_hypotf(x, y); }
f64 fmod(f64 x, f64 y)    { return c_fmod(x, y); }
f32 fmodf(f32 x, f32 y)   { return c_fmodf(x, y); }
f64 remainder(f64 x, f64 y) {
    if (y == 0.0 || c_isnan(x) || c_isnan(y) || c_isinf(x)) return __builtin_nan("");
    f64 q = __builtin_rint(x / y);
    return x - q * y;
}
f32 remainderf(f32 x, f32 y) { return (f32)remainder((f64)x, (f64)y); }
f64 ldexp(f64 x, int e)   { return c_ldexp(x, e); }
f32 ldexpf(f32 x, int e)  { return c_ldexpf(x, e); }
f64 scalbn(f64 x, int e)  { return c_ldexp(x, e); }
f32 scalbnf(f32 x, int e) { return c_ldexpf(x, e); }

f64 frexp(f64 x, int *exp) {
    u64 u = f64_to_u64(x);
    u64 s = u >> 63;
    i32 e = (i32)((u >> 52) & 0x7FFu);
    if (e == 0x7FF || (u & 0x7FFFFFFFFFFFFFFFull) == 0) {
        if (exp) *exp = 0;
        return x;
    }
    if (e == 0) {
        x *= 0x1p64;
        u = f64_to_u64(x);
        e = (i32)((u >> 52) & 0x7FFu) - 64;
    }
    if (exp) *exp = e - 1022;
    u = (u & 0x800FFFFFFFFFFFFFull) | (1022ull << 52);
    (void)s;
    return u64_to_f64(u);
}
f32 frexpf(f32 x, int *exp) {
    u32 u = f32_to_u32(x);
    i32 e = (i32)((u >> 23) & 0xFFu);
    if (e == 0xFF || (u & 0x7FFFFFFFu) == 0) {
        if (exp) *exp = 0;
        return x;
    }
    if (e == 0) {
        x *= 0x1p32f;
        u = f32_to_u32(x);
        e = (i32)((u >> 23) & 0xFFu) - 32;
    }
    if (exp) *exp = e - 126;
    u = (u & 0x807FFFFFu) | (126u << 23);
    return u32_to_f32(u);
}

f64 modf(f64 x, f64 *iptr) {
    f64 i = __builtin_trunc(x);
    if (iptr) *iptr = i;
    return x - i;
}
f32 modff(f32 x, f32 *iptr) {
    f32 i = __builtin_truncf(x);
    if (iptr) *iptr = i;
    return x - i;
}

f64 nextafter(f64 x, f64 y) {
    if (c_isnan(x) || c_isnan(y)) return x + y;
    if (x == y) return y;
    if (x == 0.0) return y > 0.0 ? u64_to_f64(1ull) : u64_to_f64(0x8000000000000001ull);
    u64 u = f64_to_u64(x);
    if ((x > 0.0 && y > x) || (x < 0.0 && y < x)) ++u;
    else --u;
    return u64_to_f64(u);
}
f32 nextafterf(f32 x, f32 y) {
    if (c_isnanf(x) || c_isnanf(y)) return x + y;
    if (x == y) return y;
    if (x == 0.0f) return y > 0.0f ? u32_to_f32(1u) : u32_to_f32(0x80000001u);
    u32 u = f32_to_u32(x);
    if ((x > 0.0f && y > x) || (x < 0.0f && y < x)) ++u;
    else --u;
    return u32_to_f32(u);
}

f64 fdim(f64 x, f64 y)  { return (c_isnan(x) || c_isnan(y)) ? (x + y) : (x > y ? x - y : 0.0); }
f32 fdimf(f32 x, f32 y) { return (c_isnanf(x) || c_isnanf(y)) ? (x + y) : (x > y ? x - y : 0.0f); }

// 128-bit unsigned division / modulo compiler-rt helpers
typedef unsigned __int128 u128;
typedef __int128 i128;

u128 __udivmodti4(u128 n, u128 d, u128 *rem) {
    u128 q = 0, r = 0;
    for (int i = 127; i >= 0; --i) {
        r = (r << 1) | ((n >> i) & 1);
        if (r >= d) { r -= d; q |= ((u128)1 << i); }
    }
    if (rem) *rem = r;
    return q;
}
u128 __udivti3(u128 n, u128 d) { return __udivmodti4(n, d, nullptr); }
u128 __umodti3(u128 n, u128 d) { u128 r = 0; (void)__udivmodti4(n, d, &r); return r; }
i128 __divti3(i128 n, i128 d) {
    bool neg = (n < 0) != (d < 0);
    u128 un = (n < 0) ? (u128)(-(n + 1)) + 1 : (u128)n;
    u128 ud = (d < 0) ? (u128)(-(d + 1)) + 1 : (u128)d;
    u128 q = __udivti3(un, ud);
    return neg ? -(i128)q : (i128)q;
}
i128 __modti3(i128 n, i128 d) {
    bool neg = (n < 0);
    u128 un = (n < 0) ? (u128)(-(n + 1)) + 1 : (u128)n;
    u128 ud = (d < 0) ? (u128)(-(d + 1)) + 1 : (u128)d;
    u128 r = __umodti3(un, ud);
    return neg ? -(i128)r : (i128)r;
}

#if defined(__aarch64__) && !defined(__APPLE__) && !defined(_WIN32)
// IEEE-754 binary128 (fp128) soft-fp compiler-rt helpers for AArch64 long double.
static inline u128 f128_to_u128(long double x) {
    u128 u;
    __builtin_memcpy(&u, &x, sizeof(u));
    return u;
}

static inline long double u128_to_f128(u128 u) {
    long double x;
    __builtin_memcpy(&x, &u, sizeof(x));
    return x;
}

long double __extendsftf2(float a) {
    const u128 qnan = ((u128)0x7FFFu << 112) | ((u128)1u << 111);
    u32 ua = f32_to_u32(a);
    u128 sign = (u128)(ua >> 31) << 127;
    i32 exp = (i32)((ua >> 23) & 0xFFu);
    u32 frac = ua & 0x7FFFFFu;
    if (exp == 0xFF)
        return u128_to_f128(sign | ((u128)0x7FFFu << 112) | (frac ? (qnan | ((u128)frac << 89)) : 0));
    if (exp == 0) {
        if (frac == 0)
            return u128_to_f128(sign);
        exp = 1;
        while ((frac & 0x800000u) == 0) {
            frac <<= 1;
            --exp;
        }
        frac &= 0x7FFFFFu;
    }
    u128 e128 = (u128)(exp - 127 + 16383);
    return u128_to_f128(sign | (e128 << 112) | ((u128)frac << 89));
}

long double __extenddftf2(double a) {
    const u128 qnan = ((u128)0x7FFFu << 112) | ((u128)1u << 111);
    u64 ua = f64_to_u64(a);
    u128 sign = (u128)(ua >> 63) << 127;
    i32 exp = (i32)((ua >> 52) & 0x7FFu);
    u64 frac = ua & 0xFFFFFFFFFFFFFull;
    if (exp == 0x7FF)
        return u128_to_f128(sign | ((u128)0x7FFFu << 112) | (frac ? (qnan | ((u128)frac << 60)) : 0));
    if (exp == 0) {
        if (frac == 0)
            return u128_to_f128(sign);
        exp = 1;
        while ((frac & (1ull << 52)) == 0) {
            frac <<= 1;
            --exp;
        }
        frac &= 0xFFFFFFFFFFFFFull;
    }
    u128 e128 = (u128)(exp - 1023 + 16383);
    return u128_to_f128(sign | (e128 << 112) | ((u128)frac << 60));
}

long double __addtf3(long double a, long double b) {
    const u128 sign_bit  = (u128)1u << 127;
    const u128 impl_bit  = (u128)1u << 112;
    const u128 mant_mask = impl_bit - 1;
    const u128 exp_inf   = (u128)0x7FFFu << 112;
    const u128 qnan      = exp_inf | ((u128)1u << 111);

    u128 ua = f128_to_u128(a);
    u128 ub = f128_to_u128(b);
    u128 sa = ua & sign_bit;
    u128 sb = ub & sign_bit;
    i32 ea = (i32)((ua >> 112) & 0x7FFFu);
    i32 eb = (i32)((ub >> 112) & 0x7FFFu);
    u128 ma = ua & mant_mask;
    u128 mb = ub & mant_mask;

    if (ea == 0x7FFF || eb == 0x7FFF) {
        if ((ea == 0x7FFF && ma != 0) || (eb == 0x7FFF && mb != 0))
            return u128_to_f128(qnan);
        if (ea == 0x7FFF && eb == 0x7FFF)
            return (sa == sb) ? a : u128_to_f128(qnan);
        return (ea == 0x7FFF) ? a : b;
    }
    if ((ea == 0 && ma == 0) && (eb == 0 && mb == 0))
        return u128_to_f128(sa & sb);
    if (ea == 0 && ma == 0)
        return b;
    if (eb == 0 && mb == 0)
        return a;

    if (ea == 0) {
        ea = 1;
        while (ma < impl_bit) { ma <<= 1; --ea; }
    } else {
        ma |= impl_bit;
    }
    if (eb == 0) {
        eb = 1;
        while (mb < impl_bit) { mb <<= 1; --eb; }
    } else {
        mb |= impl_bit;
    }

    if (eb > ea || (eb == ea && mb > ma)) {
        u128 ts = sa; sa = sb; sb = ts;
        i32 te = ea; ea = eb; eb = te;
        u128 tm = ma; ma = mb; mb = tm;
    }

    i32 diff = ea - eb;
    u128 ma_s = ma << 3;
    u128 mb_s = mb << 3;
    if (diff >= 117) {
        mb_s = (mb != 0) ? 1u : 0u;
    } else if (diff > 0) {
        u128 sticky = (mb_s & (((u128)1u << diff) - 1)) != 0;
        mb_s = (mb_s >> diff) | sticky;
    }

    u128 res_m;
    i32 res_e = ea;
    if (sa == sb) {
        res_m = ma_s + mb_s;
        if (res_m >= (impl_bit << 4)) {
            u128 sticky = res_m & 1u;
            res_m = (res_m >> 1) | sticky;
            ++res_e;
        }
    } else {
        res_m = ma_s - mb_s;
        if (res_m == 0)
            return u128_to_f128(0);
        while (res_m < (impl_bit << 3)) {
            res_m <<= 1;
            --res_e;
        }
    }

    if (res_e <= 0) {
        i32 sh = 1 - res_e;
        if (sh >= 117)
            return u128_to_f128(sa);
        u128 sticky = (res_m & (((u128)1u << sh) - 1)) != 0;
        res_m = (res_m >> sh) | sticky;
        res_e = 0;
    }

    u128 grs = res_m & 7u;
    u128 sig = res_m >> 3;
    if (grs > 4u || (grs == 4u && (sig & 1u))) {
        ++sig;
        if (res_e == 0 && sig >= impl_bit) {
            res_e = 1;
        } else if (sig >= (impl_bit << 1)) {
            sig >>= 1;
            ++res_e;
        }
    }
    if (res_e >= 0x7FFF)
        return u128_to_f128(sa | exp_inf);
    return u128_to_f128(sa | ((u128)res_e << 112) | (sig & mant_mask));
}

long double __subtf3(long double a, long double b) {
    return __addtf3(a, u128_to_f128(f128_to_u128(b) ^ ((u128)1u << 127)));
}

double __trunctfdf2(long double a) {
    const u128 impl_bit  = (u128)1u << 112;
    const u128 mant_mask = impl_bit - 1;
    u128 ua = f128_to_u128(a);
    u64 sign64 = (u64)(ua >> 127) << 63;
    i32 ea = (i32)((ua >> 112) & 0x7FFFu);
    u128 fa = ua & mant_mask;
    if (ea == 0x7FFF)
        return u64_to_f64(sign64 | 0x7FF0000000000000ull | (fa ? 0x0008000000000000ull : 0ull));
    if (ea == 0)
        return u64_to_f64(sign64);
    i32 e64 = ea - 16383 + 1023;
    if (e64 >= 0x7FF)
        return u64_to_f64(sign64 | 0x7FF0000000000000ull);
    u128 sig = impl_bit | fa;
    if (e64 >= 1) {
        u64 m53 = (u64)(sig >> 60);
        u64 rbit = (u64)((sig >> 59) & 1u);
        u64 sticky = (sig & (((u128)1u << 59) - 1)) != 0;
        if (rbit && (sticky || (m53 & 1u))) {
            ++m53;
            if (m53 == (1ull << 53)) {
                m53 >>= 1;
                ++e64;
                if (e64 >= 0x7FF)
                    return u64_to_f64(sign64 | 0x7FF0000000000000ull);
            }
        }
        return u64_to_f64(sign64 | ((u64)e64 << 52) | (m53 & 0xFFFFFFFFFFFFFull));
    }
    i32 sh = 60 + (1 - e64);
    if (sh > 113)
        return u64_to_f64(sign64);
    u64 m = (sh == 113) ? 0ull : (u64)(sig >> sh);
    u64 rbit = (u64)((sig >> (sh - 1)) & 1u);
    u64 sticky = (sh >= 2) && ((sig & (((u128)1u << (sh - 1)) - 1)) != 0);
    if (rbit && (sticky || (m & 1u)))
        ++m;
    return u64_to_f64(sign64 | m);
}
#endif // __aarch64__ && !__APPLE__ && !_WIN32
