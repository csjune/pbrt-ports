// Linux x86-64 Zero-CRT coverage startup for instrumented binaries only.
// The kernel supplies a 16-byte aligned stack. Jump to the unchanged port's
// entry point with its original stack after connecting the shared counters.
#include <stdint.h>

__attribute__((naked, noreturn)) void pbrt_coverage_start(void) {
    __asm__("movq (%rsp), %rdi\n"
            "leaq 16(%rsp,%rdi,8), %rdi\n"
            "call collect\n"
            "jmp _start");
}

static long kernel(long nr, long a, long b, long c, long d, long e) {
    register long r10 __asm__("r10") = d;
    register long r8 __asm__("r8") = e;
    register long r9 __asm__("r9") = 0;
    long rc;
    __asm__ volatile("syscall" : "=a"(rc)
                     : "a"(nr), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9)
                     : "rcx", "r11", "memory");
    return rc;
}

static void fail(void) {
    static const char message[] = "PBRT_COVERAGE requires a writable profile for this build\n";
    kernel(1, 2, (long)message, sizeof(message) - 1, 0, 0);
    kernel(231, 125, 0, 0, 0, 0);
    __builtin_unreachable();
}

static const unsigned char id[] = {BUILD_ID};

#ifdef ZIG_BLOCKS
unsigned char *pbrt_hits;
#else
// Use the Clang resource header and buffer writer from the same compiler.
// Only compiler-rt's freestanding profiling objects are linked.
typedef struct {
#define INSTR_PROF_RAW_HEADER(Type, Name, Init) Type Name;
#include <profile/InstrProfData.inc>
} RawHeader;
extern uint64_t __llvm_profile_get_size_for_buffer(void);
extern int __llvm_profile_write_buffer(char *);
extern char __start___llvm_prf_data[], __stop___llvm_prf_data[];
extern char __start___llvm_prf_cnts[], __stop___llvm_prf_cnts[];
extern uintptr_t __llvm_profile_counter_bias;
#endif

void collect(char **env) {
    const char key[] = "PBRT_COVERAGE=";
    char *path = 0;
    for (; *env; ++env) {
        int i = 0;
        while (key[i] && (*env)[i] == key[i]) ++i;
        if (!key[i]) {
            path = *env + i;
            break;
        }
    }
    if (!path || !*path) fail();
#ifdef ZIG_BLOCKS
    const long size = sizeof(id) + ZIG_BLOCKS;
#else
    const long size = __llvm_profile_get_size_for_buffer();
#endif
    // open(O_RDWR|O_CREAT|O_NOFOLLOW), flock(LOCK_EX), lseek(SEEK_END).
    // Lock only file initialization. Atomic updates can run concurrently,
    // including on error paths that call exit_group directly.
    long fd = kernel(2, (long)path, 2 | 64 | 131072, 0600, 0, 0);
    if (fd < 0 || kernel(73, fd, 2, 0, 0, 0)) fail();
    long len = kernel(8, fd, 0, 2, 0, 0);
    if (!len) {
        if (kernel(77, fd, size, 0, 0, 0)) fail();
    } else if (len != size) fail();
    // mmap(PROT_READ|PROT_WRITE, MAP_SHARED)
    long base = kernel(9, 0, size, 3, 1, fd);
    if (base < 0) fail();
    unsigned char *mapping = (unsigned char *)base;
#ifdef ZIG_BLOCKS
    if (!len)
        for (unsigned i = 0; i < sizeof(id); ++i) mapping[i] = id[i];
    unsigned char *stored_id = mapping;
    pbrt_hits = mapping + sizeof(id);
#else
    if (!len && __llvm_profile_write_buffer((char *)mapping)) fail();
    const RawHeader *h = (RawHeader *)mapping;
    // One length-prefixed, 8-byte aligned ELF build ID precedes the data.
    if (h->BinaryIdsSize != sizeof(uint64_t) + sizeof(id) ||
        *(uint64_t *)(h + 1) != sizeof(id) || h->PaddingBytesBeforeCounters != 0)
        fail();
    unsigned char *stored_id = mapping + sizeof(*h) + sizeof(uint64_t);
    uintptr_t offset = sizeof(*h) + h->BinaryIdsSize +
                       ((uintptr_t)__stop___llvm_prf_data - (uintptr_t)__start___llvm_prf_data);
    uintptr_t bytes = (uintptr_t)__stop___llvm_prf_cnts - (uintptr_t)__start___llvm_prf_cnts;
    if (offset + bytes > (uintptr_t)size || bytes != h->NumCounters * sizeof(uint64_t)) fail();
    __llvm_profile_counter_bias = base + offset - (uintptr_t)__start___llvm_prf_cnts;
#endif
    for (unsigned i = 0; i < sizeof(id); ++i)
        if (stored_id[i] != id[i]) fail();
    if (kernel(73, fd, 8, 0, 0, 0)) fail();  // flock(LOCK_UN)
    kernel(3, fd, 0, 0, 0, 0);
}
