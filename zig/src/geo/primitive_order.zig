// Equal centroids and coincident kd-tree edges can decide which material
// wins an inclusive hit at tMax. Keep the same median, swaps and fallback
// order as the reference CPU accelerator.
const std = @import("std");

pub fn Order(comptime T: type, comptime Context: type, comptime less: fn (Context, T, T) bool) type {
    return struct {
        fn swap(a: []T, i: usize, j: usize) void {
            std.mem.swap(T, &a[i], &a[j]);
        }

        fn partition(a: []T, ctx: Context) usize {
            var i: usize = 1;
            var j = a.len / 2;
            const last = a.len - 1;
            if (less(ctx, a[i], a[j])) std.mem.swap(usize, &i, &j);
            const pivot = if (less(ctx, a[i], a[last])) i else if (less(ctx, a[j], a[last])) last else j;
            swap(a, 0, pivot);
            i = 1;
            j = a.len;
            while (true) {
                while (less(ctx, a[i], a[0])) i += 1;
                j -= 1;
                while (less(ctx, a[0], a[j])) j -= 1;
                if (i >= j) return i;
                swap(a, i, j);
                i += 1;
            }
        }

        fn insert(a: []T, ctx: Context) void {
            for (1..a.len) |i| {
                const v = a[i];
                var j = i;
                while (j > 0 and less(ctx, v, a[j - 1])) : (j -= 1)
                    a[j] = a[j - 1];
                a[j] = v;
            }
        }

        fn sift(a: []T, root: usize, ctx: Context) void {
            const v = a[root];
            var i = root;
            while (i < a.len / 2) {
                var child = 2 * i + 1;
                if (child + 1 < a.len and !less(ctx, a[child + 1], a[child])) child += 1;
                a[i] = a[child];
                i = child;
            }
            while (i > root) {
                const parent = (i - 1) / 2;
                if (!less(ctx, a[parent], v)) break;
                a[i] = a[parent];
                i = parent;
            }
            a[i] = v;
        }

        fn heapSelect(a: []T, count: usize, ctx: Context) void {
            const heap = a[0..count];
            var i = count / 2;
            while (i > 0) {
                i -= 1;
                sift(heap, i, ctx);
            }
            for (count..a.len) |j| {
                if (less(ctx, a[j], a[0])) {
                    swap(a, j, 0);
                    sift(heap, 0, ctx);
                }
            }
        }

        fn depthLimit(n: usize) usize {
            return 2 * (@bitSizeOf(usize) - 1 - @as(usize, @clz(n)));
        }

        pub fn select(items: []T, nth: usize, ctx: Context) void {
            var lo: usize = 0;
            var hi = items.len;
            var depth = depthLimit(items.len);
            while (hi - lo > 3) {
                if (depth == 0) {
                    heapSelect(items[lo..hi], nth - lo + 1, ctx);
                    swap(items, lo, nth);
                    return;
                }
                depth -= 1;
                const mid = lo + partition(items[lo..hi], ctx);
                if (nth < mid) hi = mid else lo = mid;
            }
            insert(items[lo..hi], ctx);
        }

        fn sortRange(a: []T, depth: usize, ctx: Context) void {
            if (a.len <= 16) return insert(a, ctx);
            if (depth == 0) {
                heapSelect(a, a.len, ctx);
                var n = a.len;
                while (n > 1) {
                    n -= 1;
                    swap(a, 0, n);
                    sift(a[0..n], 0, ctx);
                }
                return;
            }
            const mid = partition(a, ctx);
            sortRange(a[0..mid], depth - 1, ctx);
            sortRange(a[mid..], depth - 1, ctx);
        }

        pub fn sort(a: []T, ctx: Context) void {
            if (a.len > 1) sortRange(a, depthLimit(a.len), ctx);
        }
    };
}
