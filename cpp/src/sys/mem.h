// c/src/sys/mem.h — Zero-libc memory allocators, arenas, and string/path utilities.
#pragma once

#include "types.h"

CPP_EXTERN_C_BEGIN

// Freestanding memory & string primitives (also exported with standard names for Clang codegen)
void *memcpy(void *CPP_RESTRICT dst, const void *CPP_RESTRICT src, usize n);
void *memmove(void *dst, const void *src, usize n);
void *memset(void *dst, int c, usize n);
int   memcmp(const void *a, const void *b, usize n);
int   bcmp(const void *a, const void *b, usize n);
usize strlen(const char *s);
int   strcmp(const char *a, const char *b);
int   strncmp(const char *a, const char *b, usize n);
void *memchr(const void *s, int c, usize n);

// Thread-safe general allocator (mmap + segregated size-class slab pool + Linux tcache)
[[nodiscard]] void *sys_alloc(usize size);
[[nodiscard]] void *sys_alloc_zero(usize size);
[[nodiscard]] void *sys_alloc_aligned(usize size, usize align);
[[nodiscard]] void *sys_realloc(void *ptr, usize new_size);
void                sys_free(void *ptr);
void                cpp_mem_enable_tcache(void);
void                cpp_mem_thread_flush(void);

// Fast single-threaded / per-thread bump arena backed by mmap chunks
typedef struct SysArenaChunk {
    struct SysArenaChunk *next;
    usize                 cap;
    usize                 used;
    alignas(64) u8        data[];
} SysArenaChunk;

typedef struct {
    SysArenaChunk *head;
    usize          default_chunk_size;
} SysArena;

void                sys_arena_init(SysArena *a, usize chunk_size);
[[nodiscard]] void *sys_arena_alloc(SysArena *a, usize size, usize align);
[[nodiscard]] void *sys_arena_alloc_zero(SysArena *a, usize size, usize align);
void                sys_arena_reset(SysArena *a);
void                sys_arena_destroy(SysArena *a);

// String & path helpers
PBRT_INLINE bool c_streq(const char *a, const char *b) {
    return a && b && strcmp(a, b) == 0;
}

PBRT_INLINE bool c_starts_with(const char *s, const char *prefix) {
    usize n = strlen(prefix);
    return strncmp(s, prefix, n) == 0;
}

bool        c_ends_with(const char *s, const char *suffix);
const char *c_strchr(const char *s, int ch);
const char *c_strrchr(const char *s, int ch);
const char *c_strstr(const char *hay, const char *needle);
char       *c_strdup(const char *s);
char       *c_strndup(const char *s, usize n);
char       *c_path_dirname(const char *path);
char       *c_path_join(const char *dir, const char *rel);

CPP_EXTERN_C_END
char       *c_path_normalize(const char *path);
