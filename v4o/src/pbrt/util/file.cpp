// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/file.h>

#include <pbrt/util/check.h>
#include <pbrt/util/error.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/string.h>

#include <libdeflate.h>

#include <filesystem/path.h>
#include <algorithm>
#include <cctype>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string_view>
#ifndef PBRT_IS_WINDOWS
#include <dirent.h>
#include <fcntl.h>
#include <sys/dir.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#endif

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

std::vector<std::string> MatchingFilenames(std::string filenameBase) {
    std::vector<std::string> filenames;

    filesystem::path basePath(filenameBase);
    std::string dirStr = basePath.parent_path().str();
    if (dirStr.empty())
        dirStr = ".";
#ifdef PBRT_IS_WINDOWS
    LOG_FATAL("Need Windows implementation of MatchingFilenames()");
#else
    DIR *dir = opendir(dirStr.c_str());
    if (!dir)
        ErrorExit("%s: unable to open directory\n", basePath.parent_path().str().c_str());

    struct dirent *ent;
    size_t n = basePath.filename().size();
    while ((ent = readdir(dir)) != nullptr) {
        if (ent->d_type == DT_REG &&
            strncmp(basePath.filename().c_str(), ent->d_name, n) == 0)
            filenames.push_back(
                (basePath.parent_path() / filesystem::path(ent->d_name)).str());
    }
    closedir(dir);
#endif

    return filenames;
}

bool FileExists(std::string filename) {
#ifdef PBRT_IS_WINDOWS
    std::ifstream ifs(WStringFromUTF8(filename).c_str());
#else
    std::ifstream ifs(filename);
#endif
    return (bool)ifs;
}

bool RemoveFile(std::string filename) {
#ifdef PBRT_IS_WINDOWS
    return _wremove(WStringFromUTF8(filename).c_str()) == 0;
#else
    return remove(filename.c_str()) == 0;
#endif
}

std::string ReadFileContents(std::string filename) {
#ifdef PBRT_IS_WINDOWS
    std::ifstream ifs(WStringFromUTF8(filename).c_str(), std::ios::binary);
    if (!ifs)
        ErrorExit("%s: %s", filename, ErrorString());
    return std::string((std::istreambuf_iterator<char>(ifs)),
                       (std::istreambuf_iterator<char>()));
#else
    int fd = open(filename.c_str(), O_RDONLY);
    if (fd == -1)
        ErrorExit("%s: %s", filename, ErrorString());

    struct stat stat;
    if (fstat(fd, &stat) != 0)
        ErrorExit("%s: %s", filename, ErrorString());

    std::string contents(stat.st_size, '\0');
    if (read(fd, contents.data(), stat.st_size) == -1)
        ErrorExit("%s: %s", filename, ErrorString());

    close(fd);
    return contents;
#endif
}

// libdeflate skips FHCRC. Its value is the low 16 bits of the CRC32 of
// the fixed header and all optional fields preceding the checksum.
static bool GzipHeaderCRCMatches(std::string_view member) {
    if (member.size() < 12)
        return false;
    unsigned flags = uint8_t(member[3]);
    if (!(flags & 0x02))
        return true;
    auto read16 = [&](size_t pos) {
        return uint16_t(uint8_t(member[pos]) | (uint16_t(uint8_t(member[pos + 1])) << 8));
    };
    size_t pos = 10;
    if (flags & 0x04)  // FEXTRA
        pos += 2 + read16(pos);
    for (unsigned flag : {0x08u, 0x10u}) {  // FNAME, FCOMMENT
        if (flags & flag) {
            size_t end = member.find('\0', pos);
            if (end == std::string_view::npos)
                return false;
            pos = end + 1;
        }
    }
    return pos <= member.size() - 2 &&
           uint16_t(libdeflate_crc32(0, member.data(), pos)) == read16(pos);
}

pstd::optional<std::string> detail::DecompressGzip(const std::string &compressed) {
    if (compressed.size() < 4)
        return {};

    // The final ISIZE belongs only to the last member and is modulo 2^32.
    // Keep the usual single-member allocation as a bounded hint. The decoder
    // verifies each member's CRC and length and reports its actual boundaries.
    const auto *s = reinterpret_cast<const unsigned char *>(
        compressed.data() + compressed.size() - 4);
    size_t hint = uint32_t(s[0]) | (uint32_t(s[1]) << 8) | (uint32_t(s[2]) << 16) |
                  (uint32_t(s[3]) << 24);
    if (hint / 32 > compressed.size())
        hint = compressed.size();
    std::string output(hint, '\0');

    // A libdeflate decompressor can't be used by multiple threads concurrently.
    static ThreadLocal<libdeflate_decompressor *> decompressors(
        []() { return libdeflate_alloc_decompressor(); });
    libdeflate_decompressor *d = decompressors.Get();
    if (!d)
        return {};

    size_t in = 0, out = 0;
    while (in < compressed.size()) {
        size_t consumed, produced;
        libdeflate_result result = libdeflate_gzip_decompress_ex(
            d, compressed.data() + in, compressed.size() - in, output.data() + out,
            output.size() - out, &consumed, &produced);
        if (result == LIBDEFLATE_INSUFFICIENT_SPACE) {
            // Retry just this member, preserving the already decoded prefix.
            size_t growth = std::max<size_t>(4096, output.size());
            if (growth > output.max_size() - output.size())
                return {};
            output.resize(output.size() + growth);
            continue;
        }
        if (result != LIBDEFLATE_SUCCESS || consumed == 0 ||
            consumed > compressed.size() - in || produced > output.size() - out)
            return {};
        if (!GzipHeaderCRCMatches(std::string_view(compressed.data() + in, consumed)))
            return {};
        in += consumed;
        out += produced;
    }
    output.resize(out);
    return output;
}

std::string ReadDecompressedFileContents(std::string filename) {
    std::string compressed = ReadFileContents(filename);
    auto output = detail::DecompressGzip(compressed);
    if (!output)
        ErrorExit("%s: invalid or corrupt compressed data", filename);
    LOG_VERBOSE("Decompressed %s from %d to %d bytes", filename, compressed.size(),
                output->size());
    return std::move(*output);
}

FILE *FOpenRead(std::string filename) {
#ifdef PBRT_IS_WINDOWS
    return _wfopen(WStringFromUTF8(filename).c_str(), L"rb");
#else
    return fopen(filename.c_str(), "rb");
#endif
}

FILE *FOpenWrite(std::string filename) {
#ifdef PBRT_IS_WINDOWS
    return _wfopen(WStringFromUTF8(filename).c_str(), L"wb");
#else
    return fopen(filename.c_str(), "wb");
#endif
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
#ifdef PBRT_IS_WINDOWS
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
