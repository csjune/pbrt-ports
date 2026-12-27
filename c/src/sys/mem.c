// c/src/sys/mem.c — Freestanding memcpy/memset/etc., thread-safe slab+mmap allocator, SysArena, paths.
// Compiled with -fno-builtin to prevent Clang from turning loops into recursive libc calls.

#include "mem.h"
#include "syscall.h"

// ============================================================================
// Standard freestanding memory & string primitives
// ============================================================================

__attribute__((used))
void *memcpy(void *restrict dst, const void *restrict src, usize n) {
    u8 *d = (u8 *)dst;
    const u8 *s = (const u8 *)src;
#if defined(__AVX2__) || defined(__AVX__)
    typedef u8 u8x32 __attribute__((vector_size(32), aligned(1)));
    if (n >= 32) {
        while (n >= 128) {
            u8x32 v0 = *(const u8x32 *)(s + 0);
            u8x32 v1 = *(const u8x32 *)(s + 32);
            u8x32 v2 = *(const u8x32 *)(s + 64);
            u8x32 v3 = *(const u8x32 *)(s + 96);
            *(u8x32 *)(d + 0)  = v0;
            *(u8x32 *)(d + 32) = v1;
            *(u8x32 *)(d + 64) = v2;
            *(u8x32 *)(d + 96) = v3;
            d += 128;
            s += 128;
            n -= 128;
        }
        while (n >= 32) {
            *(u8x32 *)d = *(const u8x32 *)s;
            d += 32;
            s += 32;
            n -= 32;
        }
        if (n) {
            *(u8x32 *)(d + n - 32) = *(const u8x32 *)(s + n - 32);
        }
        return dst;
    }
#elif defined(__SSE2__) || defined(__aarch64__)
    typedef u8 u8x16 __attribute__((vector_size(16), aligned(1)));
    if (n >= 16) {
        while (n >= 64) {
            u8x16 v0 = *(const u8x16 *)(s + 0);
            u8x16 v1 = *(const u8x16 *)(s + 16);
            u8x16 v2 = *(const u8x16 *)(s + 32);
            u8x16 v3 = *(const u8x16 *)(s + 48);
            *(u8x16 *)(d + 0)  = v0;
            *(u8x16 *)(d + 16) = v1;
            *(u8x16 *)(d + 32) = v2;
            *(u8x16 *)(d + 48) = v3;
            d += 64;
            s += 64;
            n -= 64;
        }
        while (n >= 16) {
            *(u8x16 *)d = *(const u8x16 *)s;
            d += 16;
            s += 16;
            n -= 16;
        }
        if (n) {
            *(u8x16 *)(d + n - 16) = *(const u8x16 *)(s + n - 16);
        }
        return dst;
    }
#else
    while (n >= 32) {
        u64 a, b, c, e;
        __builtin_memcpy(&a, s + 0, 8);
        __builtin_memcpy(&b, s + 8, 8);
        __builtin_memcpy(&c, s + 16, 8);
        __builtin_memcpy(&e, s + 24, 8);
        __builtin_memcpy(d + 0, &a, 8);
        __builtin_memcpy(d + 8, &b, 8);
        __builtin_memcpy(d + 16, &c, 8);
        __builtin_memcpy(d + 24, &e, 8);
        d += 32;
        s += 32;
        n -= 32;
    }
#endif
    if (n >= 16) {
#if defined(__SSE2__) || defined(__aarch64__)
        typedef u8 u8x16_s __attribute__((vector_size(16), aligned(1)));
        u8x16_s a = *(const u8x16_s *)s;
        u8x16_s b = *(const u8x16_s *)(s + n - 16);
        *(u8x16_s *)d = a;
        *(u8x16_s *)(d + n - 16) = b;
#else
        u64 a0, a1, b0, b1;
        __builtin_memcpy(&a0, s + 0, 8);
        __builtin_memcpy(&a1, s + 8, 8);
        __builtin_memcpy(&b0, s + n - 16, 8);
        __builtin_memcpy(&b1, s + n - 8, 8);
        __builtin_memcpy(d + 0, &a0, 8);
        __builtin_memcpy(d + 8, &a1, 8);
        __builtin_memcpy(d + n - 16, &b0, 8);
        __builtin_memcpy(d + n - 8, &b1, 8);
#endif
        return dst;
    }
    if (n >= 8) {
        u64 a, b;
        __builtin_memcpy(&a, s, 8);
        __builtin_memcpy(&b, s + n - 8, 8);
        __builtin_memcpy(d, &a, 8);
        __builtin_memcpy(d + n - 8, &b, 8);
        return dst;
    }
    if (n >= 4) {
        u32 a, b;
        __builtin_memcpy(&a, s, 4);
        __builtin_memcpy(&b, s + n - 4, 4);
        __builtin_memcpy(d, &a, 4);
        __builtin_memcpy(d + n - 4, &b, 4);
        return dst;
    }
    if (n >= 2) {
        u16 a, b;
        __builtin_memcpy(&a, s, 2);
        __builtin_memcpy(&b, s + n - 2, 2);
        __builtin_memcpy(d, &a, 2);
        __builtin_memcpy(d + n - 2, &b, 2);
        return dst;
    }
    if (n == 1)
        *d = *s;
    return dst;
}

__attribute__((used))
void *memmove(void *dst, const void *src, usize n) {
    u8 *d = (u8 *)dst;
    const u8 *s = (const u8 *)src;
    if (d == s || n == 0)
        return dst;
    if ((uintptr_t)d + n <= (uintptr_t)s || (uintptr_t)d >= (uintptr_t)s + n)
        return memcpy(dst, src, n);
    if ((uintptr_t)d < (uintptr_t)s) {
        while (n >= 8 && (uintptr_t)s - (uintptr_t)d >= 8) {
            u64 v;
            __builtin_memcpy(&v, s, 8);
            __builtin_memcpy(d, &v, 8);
            d += 8;
            s += 8;
            n -= 8;
        }
        while (n--)
            *d++ = *s++;
        return dst;
    }
    d += n;
    s += n;
#if defined(__AVX2__) || defined(__AVX__)
    typedef u8 u8x32 __attribute__((vector_size(32), aligned(1)));
    while (n >= 32) {
        d -= 32;
        s -= 32;
        *(u8x32 *)d = *(const u8x32 *)s;
        n -= 32;
    }
#endif
    while (n >= 8) {
        d -= 8;
        s -= 8;
        u64 v;
        __builtin_memcpy(&v, s, 8);
        __builtin_memcpy(d, &v, 8);
        n -= 8;
    }
    while (n--)
        *--d = *--s;
    return dst;
}

__attribute__((used))
void *memset(void *dst, int c, usize n) {
    u8 *d = (u8 *)dst;
    u8 b = (u8)c;
    u64 w = (u64)b * 0x0101010101010101ull;
#if defined(__AVX2__) || defined(__AVX__)
    typedef u64 u64x4 __attribute__((vector_size(32), aligned(1)));
    if (n >= 32) {
        u64x4 v = { w, w, w, w };
        while (n >= 128) {
            *(u64x4 *)(d + 0)  = v;
            *(u64x4 *)(d + 32) = v;
            *(u64x4 *)(d + 64) = v;
            *(u64x4 *)(d + 96) = v;
            d += 128;
            n -= 128;
        }
        while (n >= 32) {
            *(u64x4 *)d = v;
            d += 32;
            n -= 32;
        }
        if (n) {
            *(u64x4 *)(d + n - 32) = v;
        }
        return dst;
    }
#elif defined(__SSE2__) || defined(__aarch64__)
    typedef u64 u64x2 __attribute__((vector_size(16), aligned(1)));
    if (n >= 16) {
        u64x2 v = { w, w };
        while (n >= 64) {
            *(u64x2 *)(d + 0)  = v;
            *(u64x2 *)(d + 16) = v;
            *(u64x2 *)(d + 32) = v;
            *(u64x2 *)(d + 48) = v;
            d += 64;
            n -= 64;
        }
        while (n >= 16) {
            *(u64x2 *)d = v;
            d += 16;
            n -= 16;
        }
        if (n) {
            *(u64x2 *)(d + n - 16) = v;
        }
        return dst;
    }
#else
    while (n >= 32) {
        __builtin_memcpy(d + 0, &w, 8);
        __builtin_memcpy(d + 8, &w, 8);
        __builtin_memcpy(d + 16, &w, 8);
        __builtin_memcpy(d + 24, &w, 8);
        d += 32;
        n -= 32;
    }
#endif
    if (n >= 16) {
#if defined(__SSE2__) || defined(__aarch64__)
        typedef u64 u64x2_s __attribute__((vector_size(16), aligned(1)));
        u64x2_s v = { w, w };
        *(u64x2_s *)d = v;
        *(u64x2_s *)(d + n - 16) = v;
#else
        __builtin_memcpy(d + 0, &w, 8);
        __builtin_memcpy(d + 8, &w, 8);
        __builtin_memcpy(d + n - 16, &w, 8);
        __builtin_memcpy(d + n - 8, &w, 8);
#endif
        return dst;
    }
    if (n >= 8) {
        __builtin_memcpy(d, &w, 8);
        __builtin_memcpy(d + n - 8, &w, 8);
        return dst;
    }
    if (n >= 4) {
        u32 w32 = (u32)w;
        __builtin_memcpy(d, &w32, 4);
        __builtin_memcpy(d + n - 4, &w32, 4);
        return dst;
    }
    if (n >= 2) {
        u16 w16 = (u16)w;
        __builtin_memcpy(d, &w16, 2);
        __builtin_memcpy(d + n - 2, &w16, 2);
        return dst;
    }
    if (n == 1)
        *d = b;
    return dst;
}

__attribute__((used))
int memcmp(const void *a, const void *b, usize n) {
    const u8 *p = (const u8 *)a;
    const u8 *q = (const u8 *)b;
    while (n >= 8) {
        u64 wa, wb;
        __builtin_memcpy(&wa, p, 8);
        __builtin_memcpy(&wb, q, 8);
        if (wa != wb)
            break;
        p += 8;
        q += 8;
        n -= 8;
    }
    while (n--) {
        if (*p != *q)
            return (int)*p - (int)*q;
        ++p;
        ++q;
    }
    return 0;
}

__attribute__((used))
int bcmp(const void *a, const void *b, usize n) {
    return memcmp(a, b, n);
}

__attribute__((used))
usize strlen(const char *s) {
    const char *p = s;
    while (((uintptr_t)p & 7u) != 0) {
        if (*p == '\0')
            return (usize)(p - s);
        ++p;
    }
    constexpr u64 LO = 0x0101010101010101ull;
    constexpr u64 HI = 0x8080808080808080ull;
    for (;;) {
        u64 w;
        __builtin_memcpy(&w, p, 8);
        if (((w - LO) & ~w & HI) != 0) {
            for (usize i = 0; i < 8; ++i) {
                if (p[i] == '\0')
                    return (usize)(p + i - s);
            }
        }
        p += 8;
    }
}

__attribute__((used))
int strcmp(const char *a, const char *b) {
    while (*a && *a == *b) {
        ++a;
        ++b;
    }
    return (int)(u8)*a - (int)(u8)*b;
}

__attribute__((used))
int strncmp(const char *a, const char *b, usize n) {
    while (n && *a && *a == *b) {
        ++a;
        ++b;
        --n;
    }
    if (n == 0)
        return 0;
    return (int)(u8)*a - (int)(u8)*b;
}

__attribute__((used))
void *memchr(const void *s, int c, usize n) {
    const u8 *p = (const u8 *)s;
    u8 ch = (u8)c;
    constexpr u64 LO = 0x0101010101010101ull;
    constexpr u64 HI = 0x8080808080808080ull;
    u64 mask = (u64)ch * LO;
    while (n >= 8) {
        u64 w;
        __builtin_memcpy(&w, p, 8);
        u64 x = w ^ mask;
        if (((x - LO) & ~x & HI) != 0)
            break;
        p += 8;
        n -= 8;
    }
    while (n--) {
        if (*p == ch)
            return (void *)p;
        ++p;
    }
    return nullptr;
}

// ============================================================================
// Thread-safe segregated size-class slab + direct mmap general allocator
// ============================================================================
// Every returned pointer is at least sizeof(AllocHdr)-byte aligned (16B in FP32, 32B in FP64; 64B for large/aligned allocs).
// Immediately preceding the returned pointer sits an AllocHdr (magic + tag/size).
//   kind == 0: slab block of size class `cls` (0..NUM_SLAB_CLASSES-1)
//   kind == 1: direct mmap block (`base` = ptr - offset, `map_len` = total mapped bytes)

constexpr u32   ALLOC_MAGIC       = 0xC23A110Cu;
constexpr usize SLAB_PAGE_SIZE    = 65536; // 64 KiB per slab refill
#ifdef PBRT_FLOAT_AS_DOUBLE
constexpr usize NUM_SLAB_CLASSES  = 10;    // 64, 128, 256, 512, 1K, 2K, 4K, 8K, 16K, 32K
static constexpr usize g_slab_sizes[NUM_SLAB_CLASSES] = {
    64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768
};

typedef struct {
    u32 magic;
    u32 flags;    // bit 0: 0=slab, 1=mmap; bits 1..7: slab class; bits 8..31: hdr offset (mmap)
    u64 size;     // slab: payload cap; mmap: total mmap length
    u64 _pad[2];  // pad to 32B so f64x4 (alignof 32) allocations are properly aligned
} AllocHdr;
static_assert(sizeof(AllocHdr) == 32, "AllocHdr must be 32 bytes in FP64");
#else
constexpr usize NUM_SLAB_CLASSES  = 11;    // 32, 64, 128, 256, 512, 1K, 2K, 4K, 8K, 16K, 32K
static constexpr usize g_slab_sizes[NUM_SLAB_CLASSES] = {
    32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768
};

typedef struct {
    u32 magic;
    u32 flags;    // bit 0: 0=slab, 1=mmap; bits 1..7: slab class; bits 8..31: hdr offset (mmap)
    u64 size;     // slab: payload cap; mmap: total mmap length
} AllocHdr;
static_assert(sizeof(AllocHdr) == 16, "AllocHdr must be 16 bytes");
#endif

typedef struct FreeNode {
    struct FreeNode *next;
} FreeNode;

typedef struct {
    alignas(64) atomic_flag lock;
    FreeNode               *free_list;
    u32                     count;
} SlabBin;

// TLS-free sharded slab caches (works on all Zero-CRT targets without ELF TLS).
// Threads hash via their stack address (1 MiB granularity) into 16 cache-line-isolated
// shard bins, spilling/refilling batches through g_slab_global to stay bounded under
// producer-consumer patterns.
constexpr usize NUM_SLAB_SHARDS = 16;
static SlabBin g_slab_shards[NUM_SLAB_SHARDS][NUM_SLAB_CLASSES];
static SlabBin g_slab_global[NUM_SLAB_CLASSES];

PBRT_INLINE u32 slab_shard_index(const void *stack_anchor) {
    u64 x = (u64)(uintptr_t)stack_anchor >> 20;
    return (u32)((x * 0x9e3779b97f4a7c15ull) >> 60) & (NUM_SLAB_SHARDS - 1u);
}

PBRT_INLINE u32 shard_max_for(usize bsz) {
    return (bsz <= 256u) ? 128u : ((bsz <= 2048u) ? 64u : 16u);
}

PBRT_INLINE void bin_lock(SlabBin *b) {
    while (atomic_flag_test_and_set_explicit(&b->lock, memory_order_acquire))
        sys_cpu_relax();
}

PBRT_INLINE void bin_unlock(SlabBin *b) {
    atomic_flag_clear_explicit(&b->lock, memory_order_release);
}

static i32 slab_class_for(usize total_need) {
    for (usize i = 0; i < NUM_SLAB_CLASSES; ++i) {
        if (total_need <= g_slab_sizes[i])
            return (i32)i;
    }
    return -1;
}

// Reject impossible lengths before calling mmap/mremap. A wrapped length can
// otherwise succeed with a mapping smaller than the requested payload.
static bool mapping_size(usize size, usize overhead, usize *total) {
    const usize mask = SYS_PAGE_SIZE - 1u;
    if (ckd_add(total, size, overhead) || ckd_add(total, *total, mask))
        return false;
    *total &= ~mask;
    return true;
}

static void *alloc_mmap_aligned(usize size, usize align) {
    if (align < sizeof(AllocHdr))
        align = sizeof(AllocHdr);
    // Total bytes needed: align + sizeof(AllocHdr) + size, rounded up to SYS_PAGE_SIZE
    usize overhead, total;
    if (ckd_add(&overhead, align, sizeof(AllocHdr)) || !mapping_size(size, overhead, &total))
        return nullptr;
    void *base = sys_mmap(nullptr, total, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!base)
        return nullptr;
    if (total >= 2u * 1024u * 1024u)
        (void)sys_madvise(base, total, MADV_HUGEPAGE);

    uintptr_t raw = (uintptr_t)base + sizeof(AllocHdr);
    uintptr_t aligned = (raw + (align - 1u)) & ~(align - 1u);
    u32 offset = (u32)(aligned - (uintptr_t)base);

    AllocHdr *hdr = (AllocHdr *)(aligned - sizeof(AllocHdr));
    hdr->magic = ALLOC_MAGIC;
    hdr->flags = 1u | (offset << 8);
    hdr->size  = total;
    return (void *)aligned;
}

static FreeNode *alloc_slab_raw(i32 cls) {
    u32 shard = slab_shard_index(&cls);
    SlabBin *sbin = &g_slab_shards[shard][cls];
    usize bsz = g_slab_sizes[cls];
    bin_lock(sbin);
    FreeNode *node = sbin->free_list;
    if (PBRT_LIKELY(node != nullptr)) {
        sbin->free_list = node->next;
        --sbin->count;
        bin_unlock(sbin);
        return node;
    }
    bin_unlock(sbin);

    u32 batch = shard_max_for(bsz) / 2u;
    SlabBin *gbin = &g_slab_global[cls];
    bin_lock(gbin);
    node = gbin->free_list;
    if (PBRT_LIKELY(node != nullptr)) {
        FreeNode *cur = node->next;
        u32 taken = 0;
        FreeNode *fill_head = nullptr;
        FreeNode *fill_tail = nullptr;
        while (cur && taken + 1u < batch) {
            FreeNode *nxt = cur->next;
            if (!fill_tail)
                fill_tail = cur;
            cur->next = fill_head;
            fill_head = cur;
            cur = nxt;
            ++taken;
        }
        gbin->free_list = cur;
        bin_unlock(gbin);
        if (fill_head) {
            bin_lock(sbin);
            fill_tail->next = sbin->free_list;
            sbin->free_list = fill_head;
            sbin->count += taken;
            bin_unlock(sbin);
        }
        return node;
    }
    bin_unlock(gbin);

    usize map_sz = bsz >= SLAB_PAGE_SIZE ? bsz : SLAB_PAGE_SIZE;
    u8 *mem = (u8 *)sys_mmap(nullptr, map_sz, PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!mem)
        return nullptr;
    usize count = map_sz / bsz;
    node = (FreeNode *)mem;
    usize local_end = count < (usize)batch ? count : (usize)batch;
    if (local_end > 1) {
        FreeNode *fill_head = nullptr;
        for (usize i = local_end; i-- > 1;) {
            FreeNode *fn = (FreeNode *)(mem + i * bsz);
            fn->next = fill_head;
            fill_head = fn;
        }
        FreeNode *fill_tail = (FreeNode *)(mem + (local_end - 1) * bsz);
        bin_lock(sbin);
        fill_tail->next = sbin->free_list;
        sbin->free_list = fill_head;
        sbin->count += (u32)(local_end - 1);
        bin_unlock(sbin);
    }
    if (count > local_end) {
        FreeNode *chain_head = nullptr;
        for (usize i = count; i-- > local_end;) {
            FreeNode *fn = (FreeNode *)(mem + i * bsz);
            fn->next = chain_head;
            chain_head = fn;
        }
        FreeNode *tail = (FreeNode *)(mem + (count - 1) * bsz);
        bin_lock(gbin);
        tail->next = gbin->free_list;
        gbin->free_list = chain_head;
        bin_unlock(gbin);
    }
    return node;
}

static void free_slab_raw(i32 cls, FreeNode *node) {
    u32 shard = slab_shard_index(&cls);
    SlabBin *sbin = &g_slab_shards[shard][cls];
    u32 mx = shard_max_for(g_slab_sizes[cls]);
    FreeNode *spill_head = nullptr;
    FreeNode *spill_tail = nullptr;
    bin_lock(sbin);
    node->next = sbin->free_list;
    sbin->free_list = node;
    ++sbin->count;
    if (PBRT_UNLIKELY(sbin->count >= mx)) {
        u32 batch = mx / 2u;
        spill_head = sbin->free_list;
        spill_tail = spill_head;
        for (u32 i = 1; i < batch; ++i)
            spill_tail = spill_tail->next;
        sbin->free_list = spill_tail->next;
        sbin->count -= batch;
    }
    bin_unlock(sbin);
    if (PBRT_UNLIKELY(spill_head != nullptr)) {
        SlabBin *gbin = &g_slab_global[cls];
        bin_lock(gbin);
        spill_tail->next = gbin->free_list;
        gbin->free_list = spill_head;
        bin_unlock(gbin);
    }
}

static void *alloc_slab(i32 cls) {
    FreeNode *node = alloc_slab_raw(cls);
    if (!node)
        return nullptr;
    usize bsz = g_slab_sizes[cls];
    AllocHdr *hdr = (AllocHdr *)node;
    hdr->magic = ALLOC_MAGIC;
    hdr->flags = (u32)(cls << 1) | ((u32)sizeof(AllocHdr) << 8);
    hdr->size  = bsz - sizeof(AllocHdr);
    return (void *)(hdr + 1);
}

void *sys_alloc(usize size) {
    if (size == 0)
        size = 1;
    usize need;
    if (ckd_add(&need, size, sizeof(AllocHdr)))
        return nullptr;
    i32 cls = slab_class_for(need);
    if (cls >= 0)
        return alloc_slab(cls);
    return alloc_mmap_aligned(size, 64);
}

void *sys_alloc_zero(usize size) {
    if (size == 0)
        size = 1;
    usize need;
    if (ckd_add(&need, size, sizeof(AllocHdr)))
        return nullptr;
    i32 cls = slab_class_for(need);
    if (cls >= 0) {
        void *p = alloc_slab(cls);
        if (p)
            memset(p, 0, size);
        return p;
    }
    // Fresh anonymous mmap is guaranteed zero-filled by Linux kernel!
    return alloc_mmap_aligned(size, 64);
}

void *sys_alloc_aligned(usize size, usize align) {
    if (size == 0)
        size = 1;
    if (align <= sizeof(AllocHdr))
        return sys_alloc(size);
    if (align <= 4096u && (align & (align - 1u)) == 0) {
        usize offset = align;
        usize need;
        if (ckd_add(&need, size, offset))
            return nullptr;
        usize min_need = need > align ? need : align;
        i32 cls = slab_class_for(min_need);
        if (cls >= 0) {
            u8 *blk = (u8 *)alloc_slab_raw(cls);
            if (!blk)
                return nullptr;
            u8 *ptr = blk + offset;
            AllocHdr *hdr = ((AllocHdr *)ptr) - 1;
            hdr->magic = ALLOC_MAGIC;
            hdr->flags = (u32)(cls << 1) | ((u32)offset << 8);
            hdr->size  = g_slab_sizes[cls] - offset;
            return (void *)ptr;
        }
    }
    return alloc_mmap_aligned(size, align);
}

void sys_free(void *ptr) {
    if (!ptr)
        return;
    AllocHdr *hdr = ((AllocHdr *)ptr) - 1;
    if (PBRT_UNLIKELY(hdr->magic != ALLOC_MAGIC))
        return;
    u32 flags = hdr->flags;
    hdr->magic = 0;
    u32 offset = flags >> 8;
    if ((flags & 1u) == 0) {
        u32 cls = (flags >> 1) & 0x7Fu;
        FreeNode *node = (FreeNode *)((u8 *)ptr - offset);
        free_slab_raw((i32)cls, node);
    } else {
        void *base = (u8 *)ptr - offset;
        (void)sys_munmap(base, (usize)hdr->size);
    }
}

void *sys_realloc(void *ptr, usize new_size) {
    if (!ptr)
        return sys_alloc(new_size);
    if (new_size == 0) {
        sys_free(ptr);
        return nullptr;
    }
    AllocHdr *hdr = ((AllocHdr *)ptr) - 1;
    if (PBRT_UNLIKELY(hdr->magic != ALLOC_MAGIC))
        return nullptr;
    u32 flags = hdr->flags;
    if ((flags & 1u) == 0) {
        usize old_cap = (usize)hdr->size;
        if (new_size <= old_cap)
            return ptr;
        void *np = sys_alloc(new_size);
        if (!np)
            return nullptr;
        memcpy(np, ptr, old_cap);
        sys_free(ptr);
        return np;
    } else {
        u32 offset = flags >> 8;
        usize old_map = (usize)hdr->size;
        usize old_cap = old_map - offset;
        if (new_size <= old_cap)
            return ptr;
        // Fast zero-copy page remapping via Linux mremap!
        usize new_map;
        if (!mapping_size(new_size, offset, &new_map))
            return nullptr;
        void *old_base = (u8 *)ptr - offset;
        void *new_base = sys_mremap(old_base, old_map, new_map, MREMAP_MAYMOVE);
        if (new_base) {
            void *new_ptr = (u8 *)new_base + offset;
            AllocHdr *nhdr = ((AllocHdr *)new_ptr) - 1;
            nhdr->magic = ALLOC_MAGIC;
            nhdr->flags = flags;
            nhdr->size  = new_map;
            return new_ptr;
        }
        void *np = alloc_mmap_aligned(new_size, 64);
        if (!np)
            return nullptr;
        memcpy(np, ptr, old_cap);
        sys_free(ptr);
        return np;
    }
}

// ============================================================================
// SysArena — fast bump allocator backed by mmap chunks
// ============================================================================

void sys_arena_init(SysArena *a, usize chunk_size) {
    a->head = nullptr;
    a->default_chunk_size = chunk_size >= 4096 ? chunk_size : 65536;
}

void *sys_arena_alloc(SysArena *a, usize size, usize align) {
    if (align < 8)
        align = 8;
    if (size == 0)
        size = 1;
    if (align & (align - 1u))
        return nullptr;
    SysArenaChunk *c = a->head;
    if (c) {
        // Work in remaining bytes: an overflowing end address can look in range.
        usize cur = (usize)(uintptr_t)(c->data + c->used);
        usize padding = (0u - cur) & (align - 1u);
        usize available = c->cap - c->used;
        if (padding <= available && size <= available - padding) {
            c->used += padding + size;
            return (void *)(uintptr_t)(cur + padding);
        }
    }
    usize need;
    if (ckd_add(&need, size, align) ||
        ckd_add(&need, need, sizeof(SysArenaChunk)))
        return nullptr;
    usize map_sz = need > a->default_chunk_size ? need : a->default_chunk_size;
    if (!mapping_size(map_sz, 0, &map_sz))
        return nullptr;
    SysArenaChunk *nc = (SysArenaChunk *)sys_mmap(nullptr, map_sz, PROT_READ | PROT_WRITE,
                                                  MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (!nc)
        return nullptr;
    nc->next = a->head;
    nc->cap  = map_sz - sizeof(SysArenaChunk);
    nc->used = 0;
    a->head  = nc;

    usize cur = (usize)(uintptr_t)nc->data;
    usize aligned = (cur + (align - 1u)) & ~(align - 1u);
    nc->used = (aligned + size) - cur;
    return (void *)(uintptr_t)aligned;
}

void *sys_arena_alloc_zero(SysArena *a, usize size, usize align) {
    void *p = sys_arena_alloc(a, size, align);
    if (p)
        memset(p, 0, size);
    return p;
}

void sys_arena_reset(SysArena *a) {
    if (!a->head)
        return;
    // Keep head chunk for reuse, release older chunks
    SysArenaChunk *c = a->head->next;
    a->head->next = nullptr;
    a->head->used = 0;
    while (c) {
        SysArenaChunk *next = c->next;
        (void)sys_munmap(c, c->cap + sizeof(SysArenaChunk));
        c = next;
    }
}

void sys_arena_destroy(SysArena *a) {
    SysArenaChunk *c = a->head;
    a->head = nullptr;
    while (c) {
        SysArenaChunk *next = c->next;
        (void)sys_munmap(c, c->cap + sizeof(SysArenaChunk));
        c = next;
    }
}

// ============================================================================
// String & path utilities
// ============================================================================

bool c_ends_with(const char *s, const char *suffix) {
    usize sl = strlen(s);
    usize xl = strlen(suffix);
    return sl >= xl && memcmp(s + sl - xl, suffix, xl) == 0;
}

const char *c_strchr(const char *s, int ch) {
    char c = (char)ch;
    for (; *s; ++s)
        if (*s == c)
            return s;
    return c == '\0' ? s : nullptr;
}

const char *c_strrchr(const char *s, int ch) {
    char c = (char)ch;
    const char *last = nullptr;
    for (; *s; ++s)
        if (*s == c)
            last = s;
    return c == '\0' ? s : last;
}

const char *c_strstr(const char *hay, const char *needle) {
    usize nl = strlen(needle);
    if (nl == 0)
        return hay;
    for (; *hay; ++hay) {
        if (*hay == *needle && strncmp(hay, needle, nl) == 0)
            return hay;
    }
    return nullptr;
}

char *c_strndup(const char *s, usize n) {
    char *r = (char *)sys_alloc(n + 1);
    if (!r)
        return nullptr;
    memcpy(r, s, n);
    r[n] = '\0';
    return r;
}

char *c_strdup(const char *s) {
    return c_strndup(s, strlen(s));
}

static bool c_is_sep(char ch) {
    return ch == '/' || ch == '\\';
}

static bool c_is_win_drive(const char *p) {
    return p && ((p[0] >= 'A' && p[0] <= 'Z') || (p[0] >= 'a' && p[0] <= 'z')) && p[1] == ':';
}

static bool c_path_is_abs(const char *p) {
    return p && (c_is_sep(p[0]) || c_is_win_drive(p));
}

char *c_path_dirname(const char *path) {
    const char *slash = nullptr;
    for (const char *p = path; p && *p; ++p) {
        if (c_is_sep(*p))
            slash = p;
    }
    if (!slash) {
        if (c_is_win_drive(path))
            return c_strndup(path, 2);
        return c_strdup(".");
    }
    if (slash == path)
        return c_strdup("/");
    if (c_is_win_drive(path) && slash == path + 2)
        return c_strndup(path, 3);
    return c_strndup(path, (usize)(slash - path));
}

char *c_path_join(const char *dir, const char *rel) {
    if (!rel || !rel[0])
        return c_strdup(dir ? dir : "");
    if (c_path_is_abs(rel) || !dir || !dir[0] || c_streq(dir, "."))
        return c_strdup(rel);
    usize dl = strlen(dir);
    usize rl = strlen(rel);
    bool need_slash = !c_is_sep(dir[dl - 1]);
    char *out = (char *)sys_alloc(dl + (need_slash ? 1 : 0) + rl + 1);
    if (!out)
        return nullptr;
    memcpy(out, dir, dl);
    usize pos = dl;
    if (need_slash)
        out[pos++] = '/';
    memcpy(out + pos, rel, rl + 1);
    return out;
}

char *c_path_normalize(const char *path) {
    if (!path || !path[0])
        return c_strdup(".");
    bool has_drive = c_is_win_drive(path);
    const char *body = has_drive ? path + 2 : path;
    bool abs = c_is_sep(body[0]);
    usize len = strlen(body);
    // Split into segments, resolve "." and ".."
    const char **segs = (const char **)sys_alloc((len / 2 + 4) * sizeof(const char *));
    usize *seglens    = (usize *)sys_alloc((len / 2 + 4) * sizeof(usize));
    usize nseg = 0;

    const char *p = body;
    while (*p) {
        while (c_is_sep(*p))
            ++p;
        if (!*p)
            break;
        const char *start = p;
        while (*p && !c_is_sep(*p))
            ++p;
        usize sl = (usize)(p - start);
        if (sl == 1 && start[0] == '.') {
            continue;
        }
        if (sl == 2 && start[0] == '.' && start[1] == '.') {
            if (nseg > 0 && !(seglens[nseg - 1] == 2 && segs[nseg - 1][0] == '.' && segs[nseg - 1][1] == '.')) {
                --nseg;
            } else if (!abs) {
                segs[nseg] = start;
                seglens[nseg] = 2;
                ++nseg;
            }
            continue;
        }
        segs[nseg] = start;
        seglens[nseg] = sl;
        ++nseg;
    }

    usize out_len = (has_drive ? 2u : 0u) + (abs ? 1u : 0u);
    for (usize i = 0; i < nseg; ++i)
        out_len += seglens[i] + (i > 0 ? 1 : 0);
    if (out_len == 0) {
        sys_free(segs);
        sys_free(seglens);
        return c_strdup(".");
    }
    char *out = (char *)sys_alloc(out_len + 1);
    usize pos = 0;
    if (has_drive) {
        out[pos++] = path[0];
        out[pos++] = ':';
    }
    if (abs)
        out[pos++] = '/';
    for (usize i = 0; i < nseg; ++i) {
        if (i > 0)
            out[pos++] = '/';
        memcpy(out + pos, segs[i], seglens[i]);
        pos += seglens[i];
    }
    out[pos] = '\0';
    sys_free(segs);
    sys_free(seglens);
    return out;
}
