// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Pieces of the C and C++ standard libraries that imgtool's output depends
// on: printf()'s "%g" and "%f" conversions, and std::sort() and
// std::nth_element() for "imgtool cat --sort" and "imgtool convert
// --despike".

namespace Pbrt.ImgTool;

internal static class CStd
{
    // printf("%.<precision>f", v) and printf("%<width>.<precision>g", v)
    public static string F(double v, int precision = 6) => Util.CFormatF(v, precision);
    public static string G(double v, int precision = 6, int width = 0) => Util.CFormatG(v, precision, width);

    ///////////////////////////////////////////////////////////////////////////
    // std::sort() and std::nth_element() (the order of equivalent elements is
    // unspecified, as in C++)

    public static void Sort<T>(Span<T> a, Func<T, T, bool> comp) =>
        a.Sort((x, y) => comp(x, y) ? -1 : comp(y, x) ? 1 : 0);

    // Sorting the whole span puts the nth element in place.
    public static void NthElement<T>(Span<T> a, int nth, Func<T, T, bool> comp) => Sort(a, comp);
}
