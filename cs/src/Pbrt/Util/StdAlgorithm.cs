// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// The C++ standard library algorithms that pbrt calls on data whose order
// matters (std::partition, std::nth_element and std::sort), with predicate
// and comparison structs so that calls do not allocate. Equal centroids
// and coincident split edges affect the selected surface. Match the pivot,
// partition and heap tie rules used by the reference CPU build.

namespace Pbrt;

public interface IStdPredicate<T>
{
    bool Evaluate(in T value);
}

public interface IStdLess<T>
{
    bool Less(in T a, in T b);
}

public static partial class Util
{
    // std::partition: moves the elements for which pred is true to the
    // front and returns the index of the first element for which it's
    // false. This is the classic two-ended (Hoare) partition: it scans
    // from the front for an element that is false and from the back for
    // one that is true and swaps them. C++ standard libraries use it for
    // bidirectional iterators, so the order of the elements within each
    // side matches theirs.
    public static int StdPartition<T, P>(Span<T> s, P pred) where P : IStdPredicate<T>, allows ref struct
    {
        int first = 0, last = s.Length;
        while (true)
        {
            while (true)
            {
                if (first == last)
                    return first;
                if (!pred.Evaluate(s[first]))
                    break;
                ++first;
            }
            --last;
            while (true)
            {
                if (first == last)
                    return first;
                if (pred.Evaluate(s[last]))
                    break;
                --last;
            }
            (s[first], s[last]) = (s[last], s[first]);
            ++first;
        }
    }

    public static void StdNthElement<T, C>(Span<T> s, int nth, C comp) where C : IStdLess<T>
    {
        DCHECK(nth >= 0 && nth <= s.Length);
        if (nth == s.Length)
            return;
        int depth = 2 * System.Numerics.BitOperations.Log2((uint)s.Length);
        while (s.Length > 3)
        {
            if (depth-- == 0)
            {
                SelectHeap(s, nth + 1, comp);
                (s[0], s[nth]) = (s[nth], s[0]);
                return;
            }
            int split = SplitAtMedian(s, comp);
            if (nth < split)
                s = s[..split];
            else
            {
                s = s[split..];
                nth -= split;
            }
        }
        InsertionSort(s, comp);
    }

    public static void StdSort<T, C>(Span<T> s, C comp) where C : IStdLess<T> =>
        IntroSort(s, 2 * System.Numerics.BitOperations.Log2((uint)s.Length), comp);

    private static void IntroSort<T, C>(Span<T> s, int depth, C comp) where C : IStdLess<T>
    {
        while (s.Length > 16)
        {
            if (depth-- == 0)
            {
                SelectHeap(s, s.Length, comp);
                for (int i = s.Length - 1; i > 0; --i)
                {
                    (s[0], s[i]) = (s[i], s[0]);
                    SiftDown(s[..i], 0, comp);
                }
                return;
            }
            int split = SplitAtMedian(s, comp);
            // Recurse only on the smaller range to bound stack depth.
            if (split <= s.Length / 2)
            {
                IntroSort(s[..split], depth, comp);
                s = s[split..];
            }
            else
            {
                IntroSort(s[split..], depth, comp);
                s = s[..split];
            }
        }
        InsertionSort(s, comp);
    }

    private static int SplitAtMedian<T, C>(Span<T> s, C comp) where C : IStdLess<T>
    {
        // Keep the median at position zero. The two remaining samples
        // provide sentinels for the opposing scans.
        int a = 1, b = s.Length / 2, c = s.Length - 1;
        if (comp.Less(s[a], s[b]))
            (a, b) = (b, a);
        int median = comp.Less(s[a], s[c]) ? a : comp.Less(s[b], s[c]) ? c : b;
        (s[0], s[median]) = (s[median], s[0]);
        int left = 1, right = s.Length;
        while (true)
        {
            while (comp.Less(s[left], s[0]))
                ++left;
            do { --right; } while (comp.Less(s[0], s[right]));
            if (left >= right)
                return left;
            (s[left], s[right]) = (s[right], s[left]);
            ++left;
        }
    }

    private static void InsertionSort<T, C>(Span<T> s, C comp) where C : IStdLess<T>
    {
        for (int i = 1; i < s.Length; ++i)
        {
            T value = s[i];
            int j = i;
            while (j > 0 && comp.Less(value, s[j - 1]))
            {
                s[j] = s[j - 1];
                --j;
            }
            s[j] = value;
        }
    }

    private static void SelectHeap<T, C>(Span<T> s, int count, C comp) where C : IStdLess<T>
    {
        Span<T> heap = s[..count];
        for (int i = count / 2 - 1; i >= 0; --i)
            SiftDown(heap, i, comp);
        for (int i = count; i < s.Length; ++i)
            if (comp.Less(s[i], heap[0]))
            {
                (s[i], heap[0]) = (heap[0], s[i]);
                SiftDown(heap, 0, comp);
            }
    }

    private static void SiftDown<T, C>(Span<T> heap, int root, C comp) where C : IStdLess<T>
    {
        T value = heap[root];
        int i = root;
        while (i < heap.Length / 2)
        {
            int child = 2 * i + 1;
            // Equal siblings promote the right child.
            if (child + 1 < heap.Length && !comp.Less(heap[child + 1], heap[child]))
                ++child;
            heap[i] = heap[child];
            i = child;
        }
        while (i > root && comp.Less(heap[(i - 1) / 2], value))
        {
            heap[i] = heap[(i - 1) / 2];
            i = (i - 1) / 2;
        }
        heap[i] = value;
    }
}
