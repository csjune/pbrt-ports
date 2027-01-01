// SPDX-License-Identifier: Apache-2.0

#ifndef PBRT_CMD_TOOLTEST_H
#define PBRT_CMD_TOOLTEST_H

#include <gtest/gtest.h>
#include <pbrt/util/file.h>
#include <pbrt/util/print.h>
#include <sys/syscall.h>
#include <unistd.h>

#include <iostream>
#include <string>
#include <vector>

namespace {
struct ToolTestFiles {
    std::string dir = pbrt::StringPrintf("pbrt-tool-%d", getpid());
    bool created = sys_mkdir(dir.c_str()) == 0;
    std::vector<std::string> paths;

    std::string Path(const char *name) {
        paths.push_back(dir + "/" + name);
        return paths.back();
    }

    template <typename F>
    std::string Capture(F fn) {
        std::string path = Path("stdout.txt");
        FILE *file = fopen(path.c_str(), "wb");
        if (!file)
            return {};
        {
            // The zero-CRT runtime uses both streams for command output.
            struct RestoreStreams {
                FILE *savedOut = stdout;
                std::ostream savedCout = std::cout;
                ~RestoreStreams() {
                    std::cout.flush();
                    std::cout = savedCout;
                    stdout = savedOut;
                }
            } streams;
            std::cout.flush();
            stdout = file;
            std::cout = std::ostream(file);
            fn();
        }
        EXPECT_EQ(0, fclose(file));
        return pbrt::ReadFileContents(path);
    }

    ~ToolTestFiles() {
        if (created) {
            for (const auto &path : paths)
                if (pbrt::FileExists(path))
                    EXPECT_TRUE(pbrt::RemoveFile(path));
            EXPECT_EQ(0, rmdir(dir.c_str()));
        }
    }
};
}  // namespace

#endif  // PBRT_CMD_TOOLTEST_H
