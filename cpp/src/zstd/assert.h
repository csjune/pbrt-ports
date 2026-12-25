#pragma once
#include <stdlib.h>
#include <stdio.h>
#ifdef NDEBUG
#define assert(expr) ((void)0)
#else
#define assert(expr) \
    ((expr) ? (void)0 : (fprintf(stderr, "assert failed: %s (%s:%d)\n", #expr, __FILE__, __LINE__), abort()))
#endif
