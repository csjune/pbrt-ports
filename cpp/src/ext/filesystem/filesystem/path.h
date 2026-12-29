// cpp Zero-CRT replacement for filesystem/path.h (based on Wenzel Jakob's BSD-licensed path.h)
#pragma once

#include "fwd.h"
#include "sys/syscall.h"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits.h>
#ifndef _WIN32
#include <unistd.h>
#endif
#include <sstream>
#include <string>
#include <vector>

NAMESPACE_BEGIN(filesystem)

class path {
public:
    enum path_type {
        windows_path = 0,
        posix_path = 1,
#if defined(_WIN32)
        native_path = windows_path
#else
        native_path = posix_path
#endif
    };

    path() : m_type(native_path), m_absolute(false), m_smb(false) {}
    path(const path &other)
        : m_type(other.m_type), m_path(other.m_path), m_absolute(other.m_absolute), m_smb(other.m_smb) {}
    path(path &&other)
        : m_type(other.m_type), m_path(std::move(other.m_path)),
          m_absolute(other.m_absolute), m_smb(other.m_smb) {}
    path(const char *s) : m_smb(false) { set(s); }
    path(const std::string &s) : m_smb(false) { set(s); }

    size_t length() const { return m_path.size(); }
    bool empty() const { return m_path.empty(); }
    bool is_absolute() const { return m_absolute; }

    path make_absolute() const {
#ifndef _WIN32
        // Resolve links before processing "..". The target of a relative
        // symlink starts in the link's parent, not the working directory.
        path result = m_absolute ? path("/") : getcwd();
        auto pending = m_path;
        std::reverse(pending.begin(), pending.end());
        int links = 0;
        while (!pending.empty()) {
            std::string name = std::move(pending.back());
            pending.pop_back();
            if (name == ".")
                continue;
            if (name == "..") {
                if (!result.m_path.empty())
                    result.m_path.pop_back();
                continue;
            }

            result.m_path.push_back(std::move(name));
            char buf[PATH_MAX];
            isize n = sys_readlink(result.str().c_str(), buf, sizeof(buf));
            if (n == -EINVAL)  // Ordinary file or directory.
                continue;
            // Keep the original spelling for the OS on a failed or
            // truncated read, or if the chain changes during lookup.
            if (n <= 0 || size_t(n) == sizeof(buf) || ++links > 40)
                return m_absolute ? *this : getcwd() / *this;
            path target(std::string(buf, size_t(n)));
            result.m_path.pop_back();
            if (target.m_absolute)
                result.m_path.clear();
            for (size_t i = target.m_path.size(); i > 0; --i)
                pending.push_back(std::move(target.m_path[i - 1]));
        }
        return result;
#else
        path res;
        size_t min_keep = 0;
        if (m_absolute) {
            res.m_type = m_type;
            res.m_absolute = true;
            res.m_smb = m_smb;
            if (m_type == windows_path && !m_smb && !m_path.empty()) {
                res.m_path.push_back(m_path[0]);
                min_keep = 1;
            }
            for (size_t i = min_keep; i < m_path.size(); ++i) {
                const auto &seg = m_path[i];
                if (seg == ".") continue;
                if (seg == "..") {
                    if (res.m_path.size() > min_keep)
                        res.m_path.pop_back();
                } else {
                    res.m_path.push_back(seg);
                }
            }
            return res;
        }
        res = getcwd();
        if (res.m_type == windows_path && !res.m_smb && !res.m_path.empty())
            min_keep = 1;
        for (const auto &seg : m_path) {
            if (seg == ".")
                continue;
            if (seg == "..") {
                if (res.m_path.size() > min_keep)
                    res.m_path.pop_back();
            } else {
                res.m_path.push_back(seg);
            }
        }
        return res;
#endif
    }

    bool exists() const {
#ifdef _WIN32
        return sys_file_exists(str().c_str());
#else
        // Scene-relative files take precedence even if reading will fail.
        return access(str().c_str(), F_OK) == 0;
#endif
    }

    size_t file_size() const {
        i32 fd = sys_open_ro(str().c_str());
        if (fd < 0)
            return 0;
        i64 sz = sys_fd_size(fd);
        (void)sys_close(fd);
        return sz > 0 ? static_cast<size_t>(sz) : 0;
    }

    bool is_directory() const {
        std::string s = str();
        if (s.empty())
            return false;
#ifndef _WIN32
        // A trailing slash requires a directory but not permission to list it.
        return access((s + "/").c_str(), F_OK) == 0;
#else
        bool seen = false;
        struct Probe {
            bool *seen;
            static bool cb(const char *, bool, void *p) {
                *static_cast<Probe *>(p)->seen = true;
                return false;
            }
        } pr{&seen};
        return sys_list_dir(s.c_str(), Probe::cb, &pr) || seen;
#endif
    }

    bool is_file() const {
        return exists() && !is_directory();
    }

    std::string extension() const {
        const std::string &name = filename();
        size_t pos = name.find_last_of('.');
        if (pos == std::string::npos)
            return "";
        return name.substr(pos + 1);
    }

    std::string filename() const {
        if (empty())
            return "";
        return m_path[m_path.size() - 1];
    }

    path parent_path() const {
        path result;
        result.m_type = m_type;
        result.m_absolute = m_absolute;
        result.m_smb = m_smb;
        if (m_path.empty()) {
            if (!m_absolute)
                result.m_path.push_back("..");
        } else {
            for (size_t i = 0; i + 1 < m_path.size(); ++i)
                result.m_path.push_back(m_path[i]);
        }
        return result;
    }

    path operator/(const path &other) const {
        if (other.m_absolute)
            return other;
        path result(*this);
        for (const auto &seg : other.m_path)
            result.m_path.push_back(seg);
        return result;
    }

    std::string str(path_type type = native_path) const {
        std::ostringstream oss;
        if (m_absolute) {
            if (m_type == posix_path)
                oss << '/';
            else if (m_smb)
                oss << "\\\\";
        }
        for (size_t i = 0; i < m_path.size(); ++i) {
            oss << m_path[i];
            if (i + 1 < m_path.size())
                oss << (type == posix_path ? '/' : '\\');
        }
        if (m_absolute && m_type == windows_path && !m_smb && m_path.size() == 1)
            oss << (type == posix_path ? '/' : '\\');
        return oss.str();
    }

    void set(const std::string &s, path_type type = native_path) {
        m_type = type;
        if (type == windows_path) {
            std::string tmp = s;
            if (tmp.length() >= 4 && tmp.compare(0, 4, "\\\\?\\") == 0)
                tmp.erase(0, 4);
            if (tmp.length() >= 2 && tmp[0] == '\\' && tmp[1] == '\\') {
                m_path = {};
                tmp.erase(0, 2);
                m_absolute = m_smb = (tmp.find_first_of("/\\") != std::string::npos);
            } else if (tmp.length() >= 3 && static_cast<unsigned char>(tmp[0]) < 0x80 &&
                       std::isalpha(static_cast<unsigned char>(tmp[0])) && tmp[1] == ':' &&
                       (tmp[2] == '\\' || tmp[2] == '/')) {
                m_path = {tmp.substr(0, 2)};
                tmp.erase(0, 3);
                m_absolute = true;
                m_smb = false;
            } else {
                m_path = {};
                m_absolute = false;
                m_smb = false;
            }
            std::vector<std::string> tokenized = tokenize(tmp, "/\\");
            m_path.insert(m_path.end(), tokenized.begin(), tokenized.end());
        } else {
            m_path = tokenize(s, "/");
            m_absolute = !s.empty() && s[0] == '/';
        }
    }

    path &operator=(const path &other) {
        m_type = other.m_type;
        m_path = other.m_path;
        m_absolute = other.m_absolute;
        m_smb = other.m_smb;
        return *this;
    }

    path &operator=(path &&other) {
        if (this != &other) {
            m_type = other.m_type;
            m_path = std::move(other.m_path);
            m_absolute = other.m_absolute;
            m_smb = other.m_smb;
        }
        return *this;
    }

    friend std::ostream &operator<<(std::ostream &os, const path &p) {
        os << p.str();
        return os;
    }

    bool remove_file() {
        return sys_unlink(str().c_str()) == 0;
    }

    static path getcwd() {
        char temp[PATH_MAX];
        if (sys_getcwd(temp, sizeof(temp)) <= 0)
            return path(".");
        return path(temp);
    }

    bool operator==(const path &p) const { return p.m_path == m_path; }
    bool operator!=(const path &p) const { return p.m_path != m_path; }

protected:
    static std::vector<std::string> tokenize(const std::string &s, const std::string &delim) {
        std::string::size_type lastPos = 0, pos = s.find_first_of(delim, lastPos);
        std::vector<std::string> tokens;
        while (lastPos != std::string::npos) {
            if (pos != lastPos)
                tokens.push_back(s.substr(lastPos, pos - lastPos));
            lastPos = pos;
            if (lastPos == std::string::npos || lastPos + 1 == s.length())
                break;
            pos = s.find_first_of(delim, ++lastPos);
        }
        return tokens;
    }

    path_type m_type;
    std::vector<std::string> m_path;
    bool m_absolute;
    bool m_smb;
};

inline bool create_directory(const path &p) {
    return sys_mkdir(p.str().c_str()) == 0;
}

inline bool create_directories(const path &p) {
    if (create_directory(p))
        return true;
    if (p.empty())
        return false;
    path par = p.parent_path();
    if (!par.empty() && par != p && create_directories(par))
        return create_directory(p);
    return false;
}

NAMESPACE_END(filesystem)
