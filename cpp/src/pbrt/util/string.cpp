// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifdef PBRT_IS_WINDOWS
#define _SILENCE_CXX17_CODECVT_HEADER_DEPRECATION_WARNING
#endif  // PBRT_IS_WINDOWS

#include <pbrt/util/string.h>

#include <pbrt/util/check.h>
#include <pbrt/util/error.h>

#define UTF8PROC_STATIC
#include <utf8proc/utf8proc.h>

#include <cerrno>
#include <climits>
#include <cstdlib>
#include <ctype.h>
#include <string>

namespace pbrt {

static bool parseInt64Strict(std::string_view str, int64_t *out) {
    std::string s(str);
    const char *p = s.c_str();
    while (*p && isspace(static_cast<unsigned char>(*p)))
        ++p;
    if (*p == '\0')
        return false;
    errno = 0;
    char *end = nullptr;
    long long v = strtoll(p, &end, 10);
    if (end == p || errno == ERANGE)
        return false;
    *out = static_cast<int64_t>(v);
    return true;
}

bool Atoi(std::string_view str, int *ptr) {
    int64_t v = 0;
    if (!parseInt64Strict(str, &v) || v < INT_MIN || v > INT_MAX)
        return false;
    *ptr = static_cast<int>(v);
    return true;
}

bool Atoi(std::string_view str, int64_t *ptr) {
    return parseInt64Strict(str, ptr);
}

bool Atof(std::string_view str, float *ptr) {
    std::string s(str);
    const char *p = s.c_str();
    while (*p && isspace(static_cast<unsigned char>(*p)))
        ++p;
    if (*p == '\0')
        return false;
    errno = 0;
    char *end = nullptr;
    double v = strtod(p, &end);
    if (end == p || errno == ERANGE)
        return false;
    *ptr = static_cast<float>(v);
    return true;
}

bool Atof(std::string_view str, double *ptr) {
    std::string s(str);
    const char *p = s.c_str();
    while (*p && isspace(static_cast<unsigned char>(*p)))
        ++p;
    if (*p == '\0')
        return false;
    errno = 0;
    char *end = nullptr;
    double v = strtod(p, &end);
    if (end == p || errno == ERANGE)
        return false;
    *ptr = v;
    return true;
}

std::vector<std::string> SplitStringsFromWhitespace(std::string_view str) {
    std::vector<std::string> ret;

    std::string_view::iterator start = str.begin();
    do {
        // skip leading ws
        while (start != str.end() && isspace(*start))
            ++start;

        // |start| is at the start of the current word
        auto end = start;
        while (end != str.end() && !isspace(*end))
            ++end;

        ret.push_back(std::string(start, end));
        start = end;
    } while (start != str.end());

    return ret;
}

std::vector<std::string> SplitString(std::string_view str, char ch) {
    std::vector<std::string> strings;

    if (str.empty())
        return strings;

    std::string_view::iterator begin = str.begin();
    while (true) {
        std::string_view::iterator end = begin;
        while (end != str.end() && *end != ch)
            ++end;

        strings.push_back(std::string(begin, end));

        if (end == str.end())
            break;

        begin = end + 1;
    }

    return strings;
}

std::vector<int> SplitStringToInts(std::string_view str, char ch) {
    std::vector<std::string> strs = SplitString(str, ch);
    std::vector<int> ints(strs.size());

    for (size_t i = 0; i < strs.size(); ++i)
        if (!Atoi(strs[i], &ints[i]))
            return {};
    return ints;
}

std::vector<int64_t> SplitStringToInt64s(std::string_view str, char ch) {
    std::vector<std::string> strs = SplitString(str, ch);
    std::vector<int64_t> ints(strs.size());

    for (size_t i = 0; i < strs.size(); ++i)
        if (!Atoi(strs[i], &ints[i]))
            return {};
    return ints;
}

std::vector<Float> SplitStringToFloats(std::string_view str, char ch) {
    std::vector<std::string> strs = SplitString(str, ch);
    std::vector<Float> floats(strs.size());

    for (size_t i = 0; i < strs.size(); ++i)
        if (!Atof(strs[i], &floats[i]))
            return {};
    return floats;
}

std::vector<double> SplitStringToDoubles(std::string_view str, char ch) {
    std::vector<std::string> strs = SplitString(str, ch);
    std::vector<double> doubles(strs.size());

    for (size_t i = 0; i < strs.size(); ++i)
        if (!Atof(strs[i], &doubles[i]))
            return {};
    return doubles;
}

#ifdef PBRT_IS_WINDOWS
std::wstring WStringFromU16String(std::u16string str) {
    std::wstring ws;
    ws.reserve(str.size());
    for (char16_t c : str)
        ws.push_back(c);
    return ws;
}

std::wstring WStringFromUTF8(std::string str) {
    return WStringFromU16String(UTF16FromUTF8(str));
}

std::u16string U16StringFromWString(std::wstring str) {
    std::u16string su16;
    su16.reserve(str.size());
    for (wchar_t c : str)
        su16.push_back(c);
    return su16;
}

std::string UTF8FromWString(std::wstring str) {
    return UTF8FromUTF16(U16StringFromWString(str));
}

#endif  // PBRT_IS_WINDOWS

std::string UTF8FromUTF16(std::u16string str) {
    std::string out;
    out.reserve(str.size());
    size_t i = 0;
    while (i < str.size()) {
        uint32_t cp = str[i++];
        if (cp >= 0xD800u && cp <= 0xDBFFu && i < str.size()) {
            uint32_t lo = str[i];
            if (lo >= 0xDC00u && lo <= 0xDFFFu) {
                ++i;
                cp = 0x10000u + (((cp - 0xD800u) << 10) | (lo - 0xDC00u));
            }
        }
        if (cp <= 0x7Fu) {
            out.push_back(static_cast<char>(cp));
        } else if (cp <= 0x7FFu) {
            out.push_back(static_cast<char>(0xC0u | (cp >> 6)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else if (cp <= 0xFFFFu) {
            out.push_back(static_cast<char>(0xE0u | (cp >> 12)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else if (cp <= 0x10FFFFu) {
            out.push_back(static_cast<char>(0xF0u | (cp >> 18)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        }
    }
    return out;
}

std::u16string UTF16FromUTF8(std::string str) {
    std::u16string out;
    out.reserve(str.size());
    size_t i = 0;
    const size_t n = str.size();
    while (i < n) {
        uint8_t c0 = static_cast<uint8_t>(str[i++]);
        uint32_t cp = 0;
        if (c0 < 0x80u) {
            cp = c0;
        } else if ((c0 & 0xE0u) == 0xC0u && i < n) {
            cp = ((c0 & 0x1Fu) << 6) | (static_cast<uint8_t>(str[i++]) & 0x3Fu);
        } else if ((c0 & 0xF0u) == 0xE0u && i + 1 < n) {
            cp = ((c0 & 0x0Fu) << 12) |
                 ((static_cast<uint8_t>(str[i]) & 0x3Fu) << 6) |
                 (static_cast<uint8_t>(str[i + 1]) & 0x3Fu);
            i += 2;
        } else if ((c0 & 0xF8u) == 0xF0u && i + 2 < n) {
            cp = ((c0 & 0x07u) << 18) |
                 ((static_cast<uint8_t>(str[i]) & 0x3Fu) << 12) |
                 ((static_cast<uint8_t>(str[i + 1]) & 0x3Fu) << 6) |
                 (static_cast<uint8_t>(str[i + 2]) & 0x3Fu);
            i += 3;
        } else {
            cp = 0xFFFDu;
        }
        if (cp <= 0xFFFFu) {
            out.push_back(static_cast<char16_t>(cp));
        } else {
            cp -= 0x10000u;
            out.push_back(static_cast<char16_t>(0xD800u + (cp >> 10)));
            out.push_back(static_cast<char16_t>(0xDC00u + (cp & 0x3FFu)));
        }
    }
    return out;
}

std::string NormalizeUTF8(std::string str) {
    utf8proc_option_t options = UTF8PROC_COMPOSE;

    utf8proc_uint8_t *result;
    utf8proc_ssize_t length =
        utf8proc_map((const unsigned char *)str.data(), str.size(), &result, options);
    if (length < 0)
        ErrorExit("Unicode normalization error: %s: \"%s\"", utf8proc_errmsg(length),
                  str);

    str = std::string(result, result + length);
    free(result);
    return str;
}

}  // namespace pbrt
