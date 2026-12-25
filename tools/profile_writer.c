// Linux x86-64, training only. No CRT constructors, atexit or libc file I/O.
// Supplying __llvm_profile_runtime keeps compiler-rt's normal initializer out.
int __llvm_profile_runtime;
extern unsigned long long __llvm_profile_get_size_for_buffer(void);
extern int __llvm_profile_write_buffer(char *);

static char *map_profile_buf(unsigned long n) {
    long r;
    register long r10 __asm__("r10") = 0x22L;
    register long r8 __asm__("r8") = -1L;
    register long r9 __asm__("r9") = 0L;
    __asm__ volatile("syscall"
                     : "=a"(r)
                     : "a"(9L), "D"(0L), "S"(n), "d"(3L), "r"(r10), "r"(r8), "r"(r9)
                     : "rcx", "r11", "memory");
    return ((unsigned long)r > (unsigned long)-4096L) ? (char *)0 : (char *)r;
}

static void unmap_profile_buf(char *p, unsigned long n) {
    long r;
    __asm__ volatile("syscall"
                     : "=a"(r)
                     : "a"(11L), "D"(p), "S"(n)
                     : "rcx", "r11", "memory");
}

static int write_profile(void) {
    static char static_buf[16 << 20];
    unsigned long n = __llvm_profile_get_size_for_buffer();
    if (!n)
        return 1;
    char *buf = static_buf;
    int mapped = 0;
    if (n > sizeof(static_buf)) {
        buf = map_profile_buf(n);
        if (!buf)
            return 1;
        mapped = 1;
    }
    if (__llvm_profile_write_buffer(buf)) {
        if (mapped)
            unmap_profile_buf(buf, n);
        return 1;
    }

    char *p = buf;
    unsigned long rem = n;
    while (rem) {
        long r;
        __asm__ volatile("syscall" : "=a"(r) : "a"(1L), "D"(9L), "S"(p), "d"(rem)
                         : "rcx", "r11", "memory");
        if (r == -4) // EINTR
            continue;
        if (r <= 0) {
            if (mapped)
                unmap_profile_buf(buf, n);
            return 1;
        }
        p += r;
        rem -= r;
    }
    if (mapped)
        unmap_profile_buf(buf, n);
    return 0;
}

#ifdef PBRT_LL
extern int __real_pbrt_entry(void);
int __wrap_pbrt_entry(void) {
    int rc = __real_pbrt_entry();
#elif defined(PBRT_V4Z)
extern int __real_main(int, char **);
int __wrap_main(int argc, char **argv) {
    int rc = __real_main(argc, argv);
#else
extern int __real_c_main(int, char **);
int __wrap_c_main(int argc, char **argv) {
    int rc = __real_c_main(argc, argv);
#endif
    return rc ? rc : write_profile();
}
