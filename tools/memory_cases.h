// Shared freestanding C23/C++ test. Both harnesses provide EXPECT_TRUE and sys/mem.h.
#pragma once

static void test_memory_boundaries(void) {
    // Volatile loads force a call through the actual ABI even under full LTO.
    void *(*volatile copy)(void *, const void *, usize) = memcpy;
    void *(*volatile move)(void *, const void *, usize) = memmove;
    void *(*volatile fill)(void *, int, usize) = memset;
    static const usize lengths[] = {
        0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65,
        127, 128, 129, 255, 256, 257, 511, 512, 513, 1023, 1024, 1025, 4095, 4096, 4097};
    static const usize gaps[] = {0, 1, 5, 7, 8, 16, 31, 32, 63, 127};
    // Static buffers avoid large stack probes on Windows. The immutable source
    // is also the pre-move snapshot, not an oracle built with another memmove.
    alignas(4096) static u8 src[4097 + 256], dst[4097 + 256];
    for (usize i = 0; i < sizeof(src); ++i)
        src[i] = (u8)(i * 37u + (i >> 8) * 11u + 13u);
    for (usize k = 0; k < sizeof(lengths) / sizeof(lengths[0]); ++k) {
        const usize n = lengths[k];
        for (usize off = 0; off < 32; ++off) {
            const usize d = 32 + off;
            for (usize s = 32; s < 64; ++s) {
                for (usize i = d - 32; i < d + n + 32; ++i) dst[i] = 0xcd;
                EXPECT_TRUE(copy(dst + d, src + s, n) == dst + d);
                for (usize i = d - 32; i < d + n + 32; ++i)
                    EXPECT_TRUE(dst[i] == (i >= d && i < d + n ? src[s + (i - d)] : 0xcd));
            }
            EXPECT_TRUE(fill(dst + d, 0x15a, n) == dst + d);
            for (usize i = d - 32; i < d + n + 32; ++i)
                EXPECT_TRUE(dst[i] == (i >= d && i < d + n ? 0x5a : 0xcd));
        }
        for (usize j = 0; j < sizeof(gaps) / sizeof(gaps[0]); ++j) {
            for (int reverse = 0; reverse < 2; ++reverse) {
                const usize d = 33 + (reverse ? gaps[j] : 0);
                const usize s = 33 + (reverse ? 0 : gaps[j]);
                const usize end = 33 + gaps[j] + n + 32;
                for (usize i = 0; i < end; ++i) dst[i] = src[i];
                EXPECT_TRUE(move(dst + d, dst + s, n) == dst + d);
                for (usize i = 0; i < end; ++i)
                    EXPECT_TRUE(dst[i] == src[i >= d && i < d + n ? s + (i - d) : i]);
            }
        }
    }
}

static void test_arena_size_overflow(void) {
    SysArena arena;
    const usize limit = (usize)-1;
    sys_arena_init(&arena, 4096);
    EXPECT_TRUE(sys_arena_alloc(&arena, limit, 16) == nullptr);
    EXPECT_TRUE(sys_arena_alloc(&arena, limit - 16, 16) == nullptr);
    EXPECT_TRUE(sys_arena_alloc(&arena, limit - 256, 16) == nullptr);
    EXPECT_TRUE(arena.head == nullptr);
    sys_arena_destroy(&arena);

    sys_arena_init(&arena, 4096);
    void *first = sys_arena_alloc(&arena, 64, 16);
    EXPECT_TRUE(first != nullptr);
    if (!first) return;
    SysArenaChunk *head = arena.head;
    const usize used = head->used;
    EXPECT_TRUE(sys_arena_alloc(&arena, limit, 16) == nullptr);
    EXPECT_TRUE(arena.head == head && head->used == used);
    EXPECT_TRUE(sys_arena_alloc(&arena, 16, limit) == nullptr);
    EXPECT_TRUE(arena.head == head && head->used == used);
    EXPECT_TRUE(sys_arena_alloc(&arena, 32, 16) == (u8 *)first + 64);
    void *padded = sys_arena_alloc(&arena, 1, 128);
    EXPECT_TRUE(padded != nullptr && ((uintptr_t)padded & 127u) == 0);
    sys_arena_destroy(&arena);
}
