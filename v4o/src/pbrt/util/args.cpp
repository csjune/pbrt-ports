// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/args.h>
#include <pbrt/util/cpumath.h>

#include <algorithm>
#include <cerrno>
#include <limits>

#ifdef PBRT_IS_WINDOWS
#include <Windows.h>
#endif

namespace pbrt {

namespace {

// Hexadecimal command-line numbers follow the strtof/strtod prefix rules.
// Some C runtimes drop a low bit when checking for inexact underflow. Keep
// 61 to 64 significant bits plus a sticky bit, as in the freestanding parser,
// and round once at the destination precision without consulting errno.
template <typename T>
bool parseFloatArg(const std::string &str, T *out) {
    const char *p = str.c_str();
    while (*p == ' ' || (*p >= '\t' && *p <= '\r'))
        ++p;
    bool negative = *p == '-';
    if (negative || *p == '+')
        ++p;
    if (p[0] != '0' || (p[1] != 'x' && p[1] != 'X')) {
        int saved = errno;
        bool parsed = Atof(str, out);
        errno = saved;
        return parsed;
    }

    uint64_t sig = 0;
    int64_t exponent = 0;
    bool fraction = false, sticky = false;
    p += 2;
    for (;; ++p) {
        unsigned digit;
        if (*p >= '0' && *p <= '9')
            digit = *p - '0';
        else if (*p >= 'a' && *p <= 'f')
            digit = *p - 'a' + 10;
        else if (*p >= 'A' && *p <= 'F')
            digit = *p - 'A' + 10;
        else if (*p == '.' && !fraction) {
            fraction = true;
            continue;
        } else
            break;
        if (fraction)
            exponent -= 4;
        if (sig < (1ULL << 60))
            sig = (sig << 4) | digit;
        else {
            exponent += 4;
            sticky |= digit != 0;
        }
    }
    if (!sig) {
        // This includes the decimal zero prefix of a bare "0x".
        *out = negative ? -T(0) : T(0);
        return true;
    }

    if (*p == 'p' || *p == 'P') {
        ++p;
        bool negExp = *p == '-';
        if (negExp || *p == '+')
            ++p;
        int64_t e = 0;
        while (*p >= '0' && *p <= '9') {
            if (e < (1LL << 55))
                e = e * 10 + (*p - '0');
            ++p;
        }
        exponent += negExp ? -e : e;
    }

    using Limits = std::numeric_limits<T>;
    constexpr int minBit = Limits::min_exponent - Limits::digits;
    while (sig < (1ULL << 63)) {
        sig <<= 1;
        --exponent;
    }
    int64_t leading = exponent + 63;
    if (leading < minBit || leading >= Limits::max_exponent)
        return false;
    int shift = (std::max)(64 - Limits::digits, minBit - int(exponent));
    uint64_t half = 1ULL << (shift - 1), kept = sig >> shift;
    bool tail = sticky || (sig & (half - 1));
    if ((sig & half) && (tail || (kept & 1)))
        ++kept;

    // An exact subnormal is valid. For a tiny, inexact input, report an
    // error unless full-precision rounding already reaches the normal range.
    if (leading < Limits::min_exponent - 1 && (tail || (sig & half)) &&
        !(kept == (1ULL << (Limits::digits - 1)) && (sig & (half >> 1))))
        return false;
    double value = math::ldexp(double(kept), int(exponent) + shift);
    if (value > (Limits::max)())
        return false;
    *out = T(negative ? -value : value);
    return true;
}

template <typename T>
bool parseFloatArgs(const std::string &str, pstd::span<T> out) {
    auto parts = SplitString(str, ',');
    if (parts.size() != out.size())
        return false;
    std::vector<T> values(parts.size());
    for (size_t i = 0; i < parts.size(); ++i)
        if (!parseFloatArg(parts[i], &values[i]))
            return false;
    std::copy(values.begin(), values.end(), out.begin());
    return true;
}

}  // namespace

bool initArg(const std::string &str, float *ptr) { return parseFloatArg(str, ptr); }
bool initArg(const std::string &str, double *ptr) { return parseFloatArg(str, ptr); }
bool initArg(const std::string &str, pstd::span<float> out) {
    return parseFloatArgs(str, out);
}
bool initArg(const std::string &str, pstd::span<double> out) {
    return parseFloatArgs(str, out);
}

std::vector<std::string> GetCommandLineArguments(char *argv[]) {
    std::vector<std::string> argStrings;
#ifdef PBRT_IS_WINDOWS
    // Handle UTF16-encoded arguments on Windows
    int argc;
    LPWSTR *argvw = CommandLineToArgvW(GetCommandLineW(), &argc);
    CHECK(argv != nullptr);
    for (int i = 1; i < argc; ++i)
        argStrings.push_back(UTF8FromWString(argvw[i]));
#else
    ++argv;  // skip executable name
    while (*argv) {
        argStrings.push_back(*argv);
        ++argv;
    }
#endif  // PBRT_IS_WINDOWS
    return argStrings;
}

}  // namespace pbrt
