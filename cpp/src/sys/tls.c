// cpp/src/sys/tls.c — Zero-CRT PT_TLS parser, Variant II (x86-64) / Variant I (aarch64) TCB,
// .init_array execution, and thread_local destructor runner.
#include "tls.h"
#include "mem.h"
#include "syscall.h"

typedef struct ThreadDtorNode {
    CppDtorFn              dtor;
    void                  *obj;
    struct ThreadDtorNode *next;
} ThreadDtorNode;

#if defined(__linux__)

typedef struct {
    u64 a_type;
    u64 a_val;
} Elf64Auxv;

typedef struct {
    u32 p_type;
    u32 p_flags;
    u64 p_offset;
    u64 p_vaddr;
    u64 p_paddr;
    u64 p_filesz;
    u64 p_memsz;
    u64 p_align;
} Elf64Phdr;

enum : u64 {
    AT_NULL  = 0,
    AT_PHDR  = 3,
    AT_PHENT = 4,
    AT_PHNUM  = 5,
    AT_PAGESZ = 6,
    AT_BASE   = 7,
    PT_PHDR  = 6,
    PT_TLS   = 7,
    SYS_ARCH_PRCTL = 158,
    ARCH_SET_FS    = 0x1002,
};

static const u8 *g_tls_init_data = nullptr;
static usize     g_tls_filesz    = 0;
static usize     g_tls_memsz     = 0;
static usize     g_tls_align     = 16;

extern void (*const __init_array_start[])(void) __attribute__((weak));
extern void (*const __init_array_end[])(void)   __attribute__((weak));
extern int main(int argc, char **argv);
extern char **g_sys_envp;

static usize align_up(usize v, usize a) {
    return (v + a - 1u) & ~(a - 1u);
}

static void parse_pt_tls(const Elf64Auxv *auxv) {
    u64 phdr_addr = 0, phent = 0, phnum = 0;
    for (const Elf64Auxv *a = auxv; a && a->a_type != AT_NULL; ++a) {
        if (a->a_type == AT_PHDR)   phdr_addr = a->a_val;
        if (a->a_type == AT_PHENT)  phent     = a->a_val;
        if (a->a_type == AT_PHNUM)  phnum     = a->a_val;
        if (a->a_type == AT_PAGESZ) sys_set_page_size((usize)a->a_val);
    }
    if (!phdr_addr || !phent || !phnum)
        return;

    // Determine load bias (for PIE executables) via PT_PHDR
    u64 load_bias = 0;
    for (u64 i = 0; i < phnum; ++i) {
        const Elf64Phdr *ph = (const Elf64Phdr *)(uintptr_t)(phdr_addr + i * phent);
        if (ph->p_type == PT_PHDR) {
            load_bias = phdr_addr - ph->p_vaddr;
            break;
        }
    }
    for (u64 i = 0; i < phnum; ++i) {
        const Elf64Phdr *ph = (const Elf64Phdr *)(uintptr_t)(phdr_addr + i * phent);
        if (ph->p_type == PT_TLS) {
            g_tls_init_data = (const u8 *)(uintptr_t)(load_bias + ph->p_vaddr);
            g_tls_filesz    = (usize)ph->p_filesz;
            g_tls_memsz     = (usize)ph->p_memsz;
            usize al        = (usize)ph->p_align;
            g_tls_align     = al > 0 ? al : 1;
            // Ensure power of two
            if (g_tls_align & (g_tls_align - 1u))
                g_tls_align = 16;
            break;
        }
    }
}

void *cpp_tls_alloc_block(void **out_map_base, usize *out_map_size) {
    usize al = g_tls_align;
    if (al < 64) al = 64;
    usize tls_size = align_up(g_tls_memsz, al);

#if defined(__x86_64__)
    // Variant II: static TLS block sits immediately BEFORE TCB (%fs:0 == tcb).
    // Linker computes negative offsets from %fs:0 using align_up(p_memsz, p_align).
    usize tcb_size = align_up(sizeof(CppTcb), al);
    usize tpoff_size = align_up(g_tls_memsz, g_tls_align);
    usize tcb_off = align_up(tpoff_size, al);
    usize total = align_up(tcb_off + tcb_size + al, SYS_PAGE_SIZE);
    u8 *base = (u8 *)sys_mmap(nullptr, total, PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!base)
        return nullptr;
    CppTcb *tcb = (CppTcb *)(base + tcb_off);
    if (g_tls_filesz > 0 && g_tls_init_data) {
        u8 *tls_start = (u8 *)tcb - tpoff_size;
        memcpy(tls_start, g_tls_init_data, g_tls_filesz);
    }
    tcb->self         = tcb;
    tcb->map_base     = base;
    tcb->map_size     = total;
    tcb->dtors_head   = nullptr;
    tcb->thread_errno = 0;
    tcb->tid_cached   = 0;
    if (out_map_base) *out_map_base = base;
    if (out_map_size) *out_map_size = total;
    return tcb;
#elif defined(__aarch64__)
    // Variant I: TCB is at TPIDR_EL0, static TLS sits at tp + align_up(16, p_align).
    // Align tp itself to max(16, p_align) so tp + align_up(16, p_align) meets p_align.
    // Place CppTcb immediately before tp at tp - align_up(sizeof(CppTcb), 16).
    usize p_align  = g_tls_align > 0 ? g_tls_align : 1;
    usize tp_align = p_align > 16 ? p_align : 16;
    usize tcb_slot = align_up(sizeof(CppTcb), 16);
    usize hdr_off  = align_up(tcb_slot, tp_align);
    usize data_off = hdr_off + align_up(16, p_align);
    usize total    = align_up(data_off + tls_size, SYS_PAGE_SIZE);
    u8 *base = (u8 *)sys_mmap(nullptr, total, PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!base)
        return nullptr;
    u8 *tp = base + hdr_off;
    CppTcb *tcb = (CppTcb *)(tp - tcb_slot);
    if (g_tls_filesz > 0 && g_tls_init_data) {
        memcpy(base + data_off, g_tls_init_data, g_tls_filesz);
    }
    tcb->self         = tcb;
    tcb->map_base     = base;
    tcb->map_size     = total;
    tcb->dtors_head   = nullptr;
    tcb->thread_errno = 0;
    tcb->tid_cached   = 0;
    if (out_map_base) *out_map_base = base;
    if (out_map_size) *out_map_size = total;
    return tp;
#else
#error "Unsupported Linux architecture for TLS"
#endif
}

void cpp_tls_free_block(void *map_base, usize map_size) {
    if (map_base && map_size > 0)
        (void)sys_munmap(map_base, map_size);
}

void cpp_tls_set_current(void *tp) {
#if defined(__x86_64__)
    (void)sys_call2(SYS_ARCH_PRCTL, ARCH_SET_FS, (i64)(uintptr_t)tp);
#elif defined(__aarch64__)
    __asm__ volatile("msr tpidr_el0, %0" :: "r"(tp) : "memory");
#endif
}

CppTcb *cpp_tls_current(void) {
#if defined(__x86_64__)
    CppTcb *tcb;
    __asm__ volatile("movq %%fs:0, %0" : "=r"(tcb));
    return tcb;
#elif defined(__aarch64__)
    u8 *tp;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(tp));
    usize hdr_off = align_up(sizeof(CppTcb), 16);
    return (CppTcb *)(tp - hdr_off);
#endif
}

i32 *cpp_errno_ptr(void) {
    CppTcb *tcb = cpp_tls_current();
    return &tcb->thread_errno;
}

void cpp_run_init_array(void) {
    uintptr_t cur = (uintptr_t)__init_array_start;
    uintptr_t end = (uintptr_t)__init_array_end;
    __asm__ volatile("" : "+r"(cur), "+r"(end) :: "memory");
    for (; cur < end; cur += sizeof(void (*)(void))) {
        void (*fn)(void) = *(void (*const *)(void))cur;
        if (fn)
            fn();
    }
}

__attribute__((used))
int cpp_linux_start(int argc, char **argv, char **envp, const Elf64Auxv *auxv) {
    g_sys_envp = envp;
    parse_pt_tls(auxv);
    void *main_map = nullptr;
    usize main_sz = 0;
    void *main_tp = cpp_tls_alloc_block(&main_map, &main_sz);
    if (!main_tp) {
        static const char msg[] = "cpp: fatal: failed to allocate main TLS block\n";
        sys_write(2, msg, sizeof(msg) - 1);
        sys_exit_group(1);
    }
    cpp_tls_set_current(main_tp);
    cpp_mem_enable_tcache();
    cpp_run_init_array();
    int rc = main(argc, argv);
    cpp_run_thread_dtors();
    cpp_cxa_finalize(nullptr);
    cpp_tls_free_block(main_map, main_sz);
    return rc;
}

#else // Windows & macOS use OS-managed native TLS; keep lightweight per-thread errno fallback

static _Thread_local i32 g_cpp_os_errno = 0;
static _Thread_local ThreadDtorNode *g_cpp_os_dtors = nullptr;

void *cpp_tls_alloc_block(void **out_map_base, usize *out_map_size) {
    if (out_map_base) *out_map_base = nullptr;
    if (out_map_size) *out_map_size = 0;
    return nullptr;
}
void cpp_tls_free_block(void *map_base, usize map_size) {
    (void)map_base; (void)map_size;
}
CppTcb *cpp_tls_current(void) { return nullptr; }
void cpp_tls_set_current(void *tcb) { (void)tcb; }
i32 *cpp_errno_ptr(void) { return &g_cpp_os_errno; }
void cpp_run_init_array(void) {}

#endif // __linux__

i32 cpp_thread_atexit_reg(CppDtorFn dtor, void *obj, void *dso) {
    (void)dso;
    if (!dtor) return 0;
    ThreadDtorNode *node = (ThreadDtorNode *)sys_alloc(sizeof(ThreadDtorNode));
    if (!node) return -1;
    node->dtor = dtor;
    node->obj  = obj;
#if defined(__linux__)
    CppTcb *tcb = cpp_tls_current();
    node->next = (ThreadDtorNode *)tcb->dtors_head;
    tcb->dtors_head = node;
#else
    node->next = g_cpp_os_dtors;
    g_cpp_os_dtors = node;
#endif
    return 0;
}

void cpp_run_thread_dtors(void) {
    // Repeat while destructors register new thread-local destructors (bounded).
    for (int pass = 0; pass < 4; ++pass) {
#if defined(__linux__)
        CppTcb *tcb = cpp_tls_current();
        ThreadDtorNode *head = (ThreadDtorNode *)tcb->dtors_head;
        tcb->dtors_head = nullptr;
#else
        ThreadDtorNode *head = g_cpp_os_dtors;
        g_cpp_os_dtors = nullptr;
#endif
        if (!head)
            break;
        while (head) {
            ThreadDtorNode *next = head->next;
            CppDtorFn fn = head->dtor;
            void *obj = head->obj;
            sys_free(head);
            fn(obj);
            head = next;
        }
    }
    cpp_mem_thread_flush();
}
