// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/string.h and string.cpp
//
// C# strings are UTF-16, so pbrt's UTF-8/UTF-16 conversions aren't needed;
// NormalizeUTF8() is NFC normalization (pbrt uses utf8proc's COMPOSE). The
// InternedString class becomes a plain string from InternCache.

using System.Globalization;
using System.Numerics;
using System.Text;

namespace Pbrt;

public static partial class Util
{
    // Atoi()/Atof() follow std::stoi()/std::stof(): leading whitespace is
    // skipped and the longest numeric prefix is converted; they fail if
    // there is none or it's out of range.
    public static bool Atoi(string str, out int v)
    {
        v = 0;
        if (!Atoi(str, out long l) || l < int.MinValue || l > int.MaxValue)
            return false;
        v = (int)l;
        return true;
    }

    public static bool Atoi(string str, out long v)
    {
        int i = 0;
        while (i < str.Length && str[i] is ' ' or >= '\t' and <= '\r')
            ++i;
        int start = i;
        if (i < str.Length && (str[i] == '+' || str[i] == '-'))
            ++i;
        int digits = i;
        while (i < str.Length && char.IsAsciiDigit(str[i]))
            ++i;
        if (i == digits)
        {
            v = 0;
            return false;
        }
        return long.TryParse(str.AsSpan(start, i - start), NumberStyles.AllowLeadingSign,
                             CultureInfo.InvariantCulture, out v);
    }

    // std::stof()/std::stod() accept a numeric prefix and report a range
    // error on overflow or inexact underflow. Exact subnormals are valid.
    public static bool Atof(string str, out float v) => AtofPrefix(str, out v);

    public static bool Atof(string str, out double v) => AtofPrefix(str, out v);

    // The C library's atof(): the value of the longest numeric prefix
    // (strtod() rounding and range: infinity on overflow), or 0 if there is
    // none.
    public static double CAtof(string str) => AtofPrefix(str, out double v, checkRange: false) ? v : 0;

    private static bool AtofPrefix<T>(string str, out T v, bool checkRange = true)
        where T : struct, IBinaryFloatingPointIeee754<T>
    {
        v = T.Zero;
        int i = 0;
        while (i < str.Length && str[i] is ' ' or >= '\t' and <= '\r')
            ++i;
        int start = i;
        if (i < str.Length && (str[i] == '+' || str[i] == '-'))
            ++i;
        if (i + 1 < str.Length && str[i] == '0' && str[i + 1] is 'x' or 'X')
            return HexFloat(str.AsSpan(i + 2), str[start] == '-', checkRange, out v);
        // inf, infinity, nan
        foreach (string word in (ReadOnlySpan<string>)["infinity", "inf", "nan"])
            if (string.Compare(str, i, word, 0, word.Length, StringComparison.OrdinalIgnoreCase) == 0)
            {
                bool neg = i > start && str[start] == '-';
                v = word == "nan" ? T.NaN : neg ? T.NegativeInfinity : T.PositiveInfinity;
                return true;
            }
        int mantissa = i;
        bool nonzeroDigit = false;
        while (i < str.Length && char.IsAsciiDigit(str[i]))
            nonzeroDigit |= str[i++] != '0';
        if (i < str.Length && str[i] == '.')
        {
            ++i;
            while (i < str.Length && char.IsAsciiDigit(str[i]))
                nonzeroDigit |= str[i++] != '0';
        }
        if (i == mantissa || (i == mantissa + 1 && str[mantissa] == '.'))
            return false;
        if (i < str.Length && (str[i] == 'e' || str[i] == 'E'))
        {
            int e = i + 1;
            if (e < str.Length && (str[e] == '+' || str[e] == '-'))
                ++e;
            int expDigits = e;
            while (e < str.Length && char.IsAsciiDigit(str[e]))
                ++e;
            if (e > expDigits)
                i = e;
        }
        if (!T.TryParse(str.AsSpan(start, i - start), NumberStyles.Float, CultureInfo.InvariantCulture, out v))
            return false;
        if (!checkRange || !nonzeroDigit)
            return true;
        if (T.IsInfinity(v) || T.IsZero(v))
            return false;
        T magnitude = T.Abs(v);
        return magnitude > T.ScaleB(T.One, typeof(T) == typeof(float) ? -126 : -1022) ||
               DecimalInRange(str.AsSpan(mantissa, i - mantissa), magnitude);
    }

    // Read as much exponent as can affect a string of at most int.MaxValue
    // characters. An incomplete exponent leaves the numeric prefix intact.
    private static long ReadExponent(ReadOnlySpan<char> text)
    {
        bool negative = text.StartsWith("-");
        long e = 0;
        for (int i = negative || text.StartsWith("+") ? 1 : 0; i < text.Length && char.IsAsciiDigit(text[i]); ++i)
            if (e < (1L << 40))
                e = e * 10 + (text[i] - '0');
        return negative ? -e : e;
    }

    // Compare the original decimal digits to the exact binary result. At
    // the first normal the full-precision rounding threshold is one quarter
    // of a subnormal step below it. Every boundary here has at most 769
    // significant decimal digits, even in binary64.
    private static bool DecimalInRange<T>(ReadOnlySpan<char> text, T magnitude)
        where T : struct, IBinaryFloatingPointIeee754<T>
    {
        int n = typeof(T) == typeof(float) ? 149 : 1074;
        ulong units = ulong.CreateChecked(magnitude / T.Epsilon);
        bool normal = T.IsNormal(magnitude);
        if (normal)
        {
            units = 4 * units - 1;
            n += 2;
        }
        string reference = (units * BigInteger.Pow(5, n)).ToString(CultureInfo.InvariantCulture);
        long exponent = 0;
        int significant = 0, comparison = 0;
        bool fraction = false;
        for (int i = 0; i < text.Length; ++i)
        {
            char c = text[i];
            if (c is 'e' or 'E')
            {
                exponent += ReadExponent(text[(i + 1)..]);
                break;
            }
            if (c == '.')
            {
                fraction = true;
                continue;
            }
            if (fraction)
                --exponent;
            if (significant == 0 && c == '0')
                continue;
            if (comparison == 0)
                comparison = c - (significant < reference.Length ? reference[significant] : '0');
            ++significant;
        }
        if (exponent + significant != reference.Length - n)
            comparison = (exponent + significant).CompareTo(reference.Length - n);
        else if (comparison == 0 && significant < reference.Length &&
                 reference.AsSpan(significant).ContainsAnyExcept('0'))
            comparison = -1;
        return normal ? comparison >= 0 : comparison == 0;
    }

    // Round hexadecimal input once at the destination precision. Retain
    // 61 to 64 bits and whether the discarded tail contained any ones.
    private static bool HexFloat<T>(ReadOnlySpan<char> text, bool negative, bool checkRange, out T value)
        where T : struct, IBinaryFloatingPointIeee754<T>
    {
        value = negative ? T.NegativeZero : T.Zero;
        ulong sig = 0;
        long exponent = 0;
        bool fraction = false, sticky = false;
        int i = 0;
        for (; i < text.Length; ++i)
        {
            char c = text[i];
            if (!fraction && c == '.')
            {
                fraction = true;
                continue;
            }
            if (!char.IsAsciiHexDigit(c))
                break;
            uint digit = (uint)(c <= '9' ? c - '0' : (c | 32) - 'a' + 10);
            if (fraction)
                exponent -= 4;
            if (sig < (1UL << 60))
                sig = (sig << 4) | digit;
            else
            {
                exponent += 4;
                sticky |= digit != 0;
            }
        }
        if (sig == 0)
            return true; // Includes the decimal zero prefix of a bare "0x".
        if (i < text.Length && text[i] is 'p' or 'P')
            exponent += ReadExponent(text[(i + 1)..]);

        int bits = typeof(T) == typeof(float) ? 23 : 52;
        int minBit = typeof(T) == typeof(float) ? -149 : -1074;
        int left = BitOperations.LeadingZeroCount(sig);
        sig <<= left;
        exponent -= left;
        long leading = exponent + 63;
        if (leading < minBit - 1)
            return !checkRange;
        if (leading > 1 - minBit - bits)
        {
            value = negative ? T.NegativeInfinity : T.PositiveInfinity;
            return !checkRange;
        }

        int shift = Math.Max(63 - bits, minBit - (int)exponent);
        ulong half = 1UL << (shift - 1), kept = shift == 64 ? 0 : sig >> shift;
        bool tail = sticky || (sig & (half - 1)) != 0;
        if ((sig & half) != 0 && (tail || (kept & 1) != 0))
            ++kept;
        if (checkRange && leading < minBit + bits && (tail || (sig & half) != 0) &&
            !(kept == (1UL << bits) && (sig & (half >> 1)) != 0))
            return false;
        value = T.ScaleB(T.CreateChecked(kept), (int)exponent + shift);
        if (negative)
            value = -value;
        return !checkRange || T.IsFinite(value);
    }

    public static List<string> SplitStringsFromWhitespace(string str)
    {
        List<string> ret = [];

        int start = 0;
        do
        {
            // skip leading ws
            while (start != str.Length && char.IsWhiteSpace(str[start]))
                ++start;

            // |start| is at the start of the current word
            int end = start;
            while (end != str.Length && !char.IsWhiteSpace(str[end]))
                ++end;

            ret.Add(str[start..end]);
            start = end;
        } while (start != str.Length);

        return ret;
    }

    public static List<string> SplitString(string str, char ch)
    {
        List<string> strings = [];

        if (str.Length == 0)
            return strings;

        int begin = 0;
        while (true)
        {
            int end = begin;
            while (end != str.Length && str[end] != ch)
                ++end;

            strings.Add(str[begin..end]);

            if (end == str.Length)
                break;

            begin = end + 1;
        }

        return strings;
    }

    public static List<int> SplitStringToInts(string str, char ch)
    {
        List<string> strs = SplitString(str, ch);
        List<int> ints = new(strs.Count);

        foreach (string s in strs)
        {
            if (!Atoi(s, out int v))
                return [];
            ints.Add(v);
        }
        return ints;
    }

    public static List<long> SplitStringToInt64s(string str, char ch)
    {
        List<string> strs = SplitString(str, ch);
        List<long> ints = new(strs.Count);

        foreach (string s in strs)
        {
            if (!Atoi(s, out long v))
                return [];
            ints.Add(v);
        }
        return ints;
    }

    public static List<Float> SplitStringToFloats(string str, char ch) => SplitFloats<Float>(str, ch);

    public static List<double> SplitStringToDoubles(string str, char ch) => SplitFloats<double>(str, ch);

    private static List<T> SplitFloats<T>(string str, char ch)
        where T : struct, IBinaryFloatingPointIeee754<T>
    {
        List<string> strs = SplitString(str, ch);
        List<T> values = new(strs.Count);

        foreach (string s in strs)
        {
            if (!AtofPrefix(s, out T v))
                return [];
            values.Add(v);
        }
        return values;
    }

    public static string NormalizeUTF8(string str)
    {
        try
        {
            return str.Normalize(NormalizationForm.FormC);
        }
        catch (ArgumentException e)
        {
            ErrorExit($"Unicode normalization error: {e.Message}: \"{str}\"");
            return str;
        }
    }
}
