#ifndef PBRT_GEO_PRIMITIVE_ORDER_H
#define PBRT_GEO_PRIMITIVE_ORDER_H

#include "sys/types.h"

/* Keep the reference CPU's tie order. An index tie-breaker or a stable
 * sort can change the visible material at a shared edge. For BVH medians
 * the indices address the input range, for kd edges they identify shapes. */
typedef struct {
    Float value;
    u32 index;
    bool end;
} PrimitiveKey;

static inline bool key_less(PrimitiveKey a, PrimitiveKey b) {
    return a.value != b.value ? a.value < b.value : a.end < b.end;
}

static inline void key_swap(PrimitiveKey *a, PrimitiveKey *b) {
    PrimitiveKey tmp = *a;
    *a = *b;
    *b = tmp;
}

static u32 key_partition(PrimitiveKey *a, u32 n) {
    u32 i = 1, j = n / 2, last = n - 1;
    if (key_less(a[i], a[j])) {
        i = j;
        j = 1;
    }
    u32 pivot = key_less(a[i], a[last]) ? i : key_less(a[j], a[last]) ? last : j;
    key_swap(a, &a[pivot]);
    /* The other two median candidates bound the scans. */
    i = 1;
    j = n;
    for (;;) {
        while (key_less(a[i], a[0])) ++i;
        do { --j; } while (key_less(a[0], a[j]));
        if (i >= j) return i;
        key_swap(&a[i++], &a[j]);
    }
}

static void key_insert(PrimitiveKey *a, u32 n) {
    for (u32 i = 1; i < n; ++i) {
        PrimitiveKey v = a[i];
        u32 j = i;
        while (j && key_less(v, a[j - 1])) {
            a[j] = a[j - 1];
            --j;
        }
        a[j] = v;
    }
}

static void key_sift(PrimitiveKey *a, u32 n, u32 root) {
    PrimitiveKey v = a[root];
    u32 i = root;
    while (i < n / 2) {
        u32 child = 2 * i + 1;
        if (child + 1 < n && !key_less(a[child + 1], a[child])) ++child;
        a[i] = a[child];
        i = child;
    }
    while (i > root) {
        u32 parent = (i - 1) / 2;
        if (!key_less(a[parent], v)) break;
        a[i] = a[parent];
        i = parent;
    }
    a[i] = v;
}

static void key_heap(PrimitiveKey *a, u32 count, u32 n) {
    for (u32 i = count / 2; i; --i) key_sift(a, count, i - 1);
    for (u32 i = count; i < n; ++i) {
        if (key_less(a[i], a[0])) {
            key_swap(a, &a[i]);
            key_sift(a, count, 0);
        }
    }
}

static void key_select(PrimitiveKey *a, u32 n, u32 nth) {
    int depth = 2 * (31 - __builtin_clz(n));
    while (n > 3) {
        if (depth-- == 0) {
            key_heap(a, nth + 1, n);
            key_swap(a, &a[nth]);
            return;
        }
        u32 mid = key_partition(a, n);
        if (nth < mid) n = mid;
        else {
            a += mid;
            n -= mid;
            nth -= mid;
        }
    }
    key_insert(a, n);
}

static void key_sort_range(PrimitiveKey *a, u32 n, int depth) {
    while (n > 16) {
        if (depth-- == 0) {
            key_heap(a, n, n);
            while (--n) {
                key_swap(a, &a[n]);
                key_sift(a, n, 0);
            }
            return;
        }
        u32 mid = key_partition(a, n);
        key_sort_range(a, mid, depth);
        a += mid;
        n -= mid;
    }
    key_insert(a, n);
}

static inline void key_sort(PrimitiveKey *a, u32 n) {
    if (n > 1) key_sort_range(a, n, 2 * (31 - __builtin_clz(n)));
}

#endif
