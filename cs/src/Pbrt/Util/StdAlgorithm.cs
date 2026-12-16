// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// The C++ standard library algorithms that pbrt calls on data whose order
// matters (std::partition, std::nth_element and std::sort), with predicate
// and comparison structs so that calls don't allocate. StdPartition leaves
// elements in the same order as libstdc++'s std::partition. For
// std::nth_element and std::sort the standard leaves the order of
// equivalent elements unspecified, and so do these: where there are ties
// (primitives with equal centroids, for example), the resulting order, and
// so a BVH or kd-tree built from it, can differ from that of a particular
// C++ standard library, while being just as valid.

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

    // std::nth_element: s[nth] becomes the element that would be there if s
    // were sorted, with no larger elements before it and no smaller ones
    // after it. Implemented with Introselect (O(N) average, O(N log N) worst case).
    public static void StdNthElement<T, C>(Span<T> s, int nth, C comp) where C : IStdLess<T>
    {
        DCHECK(nth >= 0 && nth <= s.Length);
        if (nth == s.Length || s.Length <= 1)
            return;

        int lo = 0, hi = s.Length;
        int depthLimit = 2 * System.Numerics.BitOperations.Log2((uint)s.Length);

        while (hi - lo > 16)
        {
            if (depthLimit == 0)
            {
                StdSort(s.Slice(lo, hi - lo), comp);
                return;
            }
            --depthLimit;

            // Median-of-3 pivot selection
            int mid = lo + ((hi - lo) >> 1);
            int last = hi - 1;
            if (comp.Less(s[mid], s[lo]))
                (s[lo], s[mid]) = (s[mid], s[lo]);
            if (comp.Less(s[last], s[mid]))
            {
                (s[mid], s[last]) = (s[last], s[mid]);
                if (comp.Less(s[mid], s[lo]))
                    (s[lo], s[mid]) = (s[mid], s[lo]);
            }

            T pivot = s[mid];
            int i = lo, j = last;
            while (true)
            {
                while (comp.Less(s[i], pivot))
                    ++i;
                while (comp.Less(pivot, s[j]))
                    --j;
                if (i >= j)
                    break;
                (s[i], s[j]) = (s[j], s[i]);
                ++i;
                --j;
            }

            if (nth <= j)
                hi = j + 1;
            else
                lo = j + 1;
        }

        // Insertion sort for small final partition
        for (int i = lo + 1; i < hi; ++i)
        {
            T key = s[i];
            int j = i - 1;
            while (j >= lo && comp.Less(key, s[j]))
            {
                s[j + 1] = s[j];
                --j;
            }
            s[j + 1] = key;
        }
    }

    // std::sort
    public static void StdSort<T, C>(Span<T> s, C comp) where C : IStdLess<T> =>
        s.Sort(new LessComparer<T, C>(comp));

    private readonly struct LessComparer<T, C>(C less) : IComparer<T> where C : IStdLess<T>
    {
        public int Compare(T? a, T? b) => less.Less(a!, b!) ? -1 : less.Less(b!, a!) ? 1 : 0;
    }
}
