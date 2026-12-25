#pragma once
#include <stdlib.h>
#ifdef __cplusplus
extern "C" {
#endif
static inline void *_aligned_malloc(size_t size, size_t alignment) {
    if (alignment < sizeof(void *)) alignment = sizeof(void *);
    return aligned_alloc(alignment, size);
}
static inline void _aligned_free(void *ptr) {
    free(ptr);
}
#ifdef __cplusplus
}
#endif
