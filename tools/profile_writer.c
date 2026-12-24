// Linux x86-64, training only. No CRT constructors, atexit or libc file I/O.
// Supplying __llvm_profile_runtime keeps compiler-rt's normal initializer out.
int __llvm_profile_runtime;
extern unsigned long long __llvm_profile_get_size_for_buffer(void);
extern int __llvm_profile_write_buffer(char *);

static int write_profile(void) {
    static char buffer[16 << 20];
    unsigned long n = __llvm_profile_get_size_for_buffer();
    if (!n || n > sizeof(buffer) || __llvm_profile_write_buffer(buffer))
        return 1;

    char *p = buffer;
    while (n) {
        long r;
        __asm__ volatile("syscall" : "=a"(r) : "a"(1L), "D"(9L), "S"(p), "d"(n)
                         : "rcx", "r11", "memory");
        if (r == -4) // EINTR
            continue;
        if (r <= 0)
            return 1;
        p += r;
        n -= r;
    }
    return 0;
}

#ifdef PBRT_LL
extern int __real_pbrt_entry(void);
int __wrap_pbrt_entry(void) {
    int rc = __real_pbrt_entry();
#else
extern int __real_c_main(int, char **);
int __wrap_c_main(int argc, char **argv) {
    int rc = __real_c_main(argc, argv);
#endif
    return rc ? rc : write_profile();
}
