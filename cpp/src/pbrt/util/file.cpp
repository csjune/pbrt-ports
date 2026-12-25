// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/file.h>

#include <pbrt/util/check.h>
#include <pbrt/util/error.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/string.h>

#include "codec/codec.h"
#include "sys/io_fmt.h"
#include "sys/mem.h"
#include "sys/syscall.h"

#include <filesystem/path.h>
#include <algorithm>
#include <cctype>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>

namespace pbrt {

static filesystem::path searchDirectory;

void SetSearchDirectory(std::string filename) {
    filesystem::path path(filename);
    if (!path.is_directory())
        path = path.parent_path();
    searchDirectory = path;
}

static bool IsAbsolutePath(std::string filename) {
    if (filename.empty())
        return false;
    return filesystem::path(filename).is_absolute();
}

bool HasExtension(std::string filename, std::string e) {
    std::string ext = e;
    if (!ext.empty() && ext[0] == '.')
        ext.erase(0, 1);

    std::string filenameExtension = filesystem::path(filename).extension();
    if (ext.size() > filenameExtension.size())
        return false;
    return std::equal(ext.rbegin(), ext.rend(), filenameExtension.rbegin(),
                      [](char a, char b) { return std::tolower(a) == std::tolower(b); });
}

std::string RemoveExtension(std::string filename) {
    std::string ext = filesystem::path(filename).extension();
    if (ext.empty())
        return filename;
    std::string f = filename;
    f.erase(f.end() - ext.size() - 1, f.end());
    return f;
}

std::string ResolveFilename(std::string filename) {
    if (searchDirectory.empty() || filename.empty() || IsAbsolutePath(filename))
        return filename;

    filesystem::path filepath = searchDirectory / filesystem::path(filename);
    if (filepath.exists())
        return filepath.make_absolute().str();
    return filename;
}

namespace {
struct MatchDirCtx {
    const filesystem::path *parent;
    std::string prefix;
    std::vector<std::string> *out;
};

bool match_dir_cb(const char *name, bool is_dir, void *raw) {
    auto *ctx = static_cast<MatchDirCtx *>(raw);
    if (!is_dir && strncmp(ctx->prefix.c_str(), name, ctx->prefix.size()) == 0)
        ctx->out->push_back((*ctx->parent / filesystem::path(name)).str());
    return true;
}
}  // namespace

std::vector<std::string> MatchingFilenames(std::string filenameBase) {
    std::vector<std::string> filenames;

    filesystem::path basePath(filenameBase);
    std::string dirStr = basePath.parent_path().str();
    if (dirStr.empty())
        dirStr = ".";
    filesystem::path parentPath = basePath.parent_path();
    MatchDirCtx ctx{&parentPath, basePath.filename(), &filenames};
    if (!sys_list_dir(dirStr.c_str(), match_dir_cb, &ctx))
        ErrorExit("%s: unable to open directory\n", basePath.parent_path().str().c_str());

    return filenames;
}

bool FileExists(std::string filename) {
    return sys_file_exists(filename.c_str());
}

bool RemoveFile(std::string filename) {
    return sys_unlink(filename.c_str()) == 0;
}

std::string ReadFileContents(std::string filename) {
    usize sz = 0;
    u8 *data = sys_read_entire_file(filename.c_str(), &sz);
    if (!data)
        ErrorExit("%s: %s", filename, ErrorString());
    std::string contents(reinterpret_cast<const char *>(data), sz);
    sys_free(data);
    return contents;
}

std::string ReadDecompressedFileContents(std::string filename) {
    std::string compressed = ReadFileContents(filename);
    CHECK_GT(compressed.size(), 4);
    usize outLen = 0;
    u8 *dec = c_gzip_decompress(reinterpret_cast<const u8 *>(compressed.data()),
                                compressed.size(), &outLen);
    if (!dec)
        ErrorExit("%s: invalid or corrupt compressed data", filename);
    LOG_VERBOSE("Decompressed %s from %d to %d bytes", filename, compressed.size(),
                outLen);
    std::string out(reinterpret_cast<const char *>(dec), outLen);
    sys_free(dec);
    return out;
}

FILE *FOpenRead(std::string filename) {
    return fopen(filename.c_str(), "rb");
}

FILE *FOpenWrite(std::string filename) {
    return fopen(filename.c_str(), "wb");
}

std::vector<Float> ReadFloatFile(std::string filename) {
    FILE *f = FOpenRead(filename);
    if (f == nullptr) {
        Error("%s: unable to open file", filename);
        return {};
    }

    int c;
    bool inNumber = false;
    char curNumber[32];
    int curNumberPos = 0;
    int lineNumber = 1;
    std::vector<Float> values;
    while ((c = getc(f)) != EOF) {
        if (c == '\n')
            ++lineNumber;
        if (inNumber) {
            if (curNumberPos >= (int)sizeof(curNumber))
                LOG_FATAL("Overflowed buffer for parsing number in file: %s at "
                          "line %d",
                          filename, lineNumber);
            // Note: this is not very robust, and would accept something
            // like 0.0.0.0eeee-+--2 as a valid number.
            if ((isdigit(c) != 0) || c == '.' || c == 'e' || c == 'E' || c == '-' ||
                c == '+') {
                CHECK_LT(curNumberPos, sizeof(curNumber));
                curNumber[curNumberPos++] = c;
            } else {
                curNumber[curNumberPos++] = '\0';
                Float v;
                if (!Atof(curNumber, &v))
                    ErrorExit("%s: unable to parse float value \"%s\"", filename,
                              curNumber);
                values.push_back(v);
                inNumber = false;
                curNumberPos = 0;
            }
        } else {
            if ((isdigit(c) != 0) || c == '.' || c == '-' || c == '+') {
                inNumber = true;
                curNumber[curNumberPos++] = c;
            } else if (c == '#') {
                while ((c = getc(f)) != '\n' && c != EOF)
                    ;
                ++lineNumber;
            } else if (isspace(c) == 0) {
                Error("%s: unexpected character \"%c\" found at line %d.", filename, c,
                      lineNumber);
                return {};
            }
        }
    }
    fclose(f);
    return values;
}

bool WriteFileContents(std::string filename, const std::string &contents) {
#if defined(PBRT_IS_WINDOWS) && !defined(CPP_ZERO_CRT)
    std::ofstream out(WStringFromUTF8(filename).c_str(), std::ios::binary);
#else
    std::ofstream out(filename, std::ios::binary);
#endif
    out << contents;
    out.close();
    if (!out.good()) {
        Error("%s: %s", filename, ErrorString());
        return false;
    }
    return true;
}

}  // namespace pbrt
