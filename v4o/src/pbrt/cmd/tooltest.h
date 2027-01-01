// SPDX-License-Identifier: Apache-2.0

#ifndef PBRT_CMD_TOOLTEST_H
#define PBRT_CMD_TOOLTEST_H

#include <gtest/gtest.h>
#include <pbrt/util/file.h>
#include <pbrt/util/print.h>

#include <algorithm>
#include <filesystem>
#include <iostream>
#include <random>
#include <string>

namespace {
struct ToolTestFiles {
    std::string dir = pbrt::StringPrintf("pbrt-tool-%d", std::random_device{}());
    bool created = std::filesystem::create_directory(dir);

    std::string Path(const char *name) { return dir + "/" + name; }

    template <typename F>
    std::string Capture(F fn) {
        std::cout.flush();
        testing::internal::CaptureStdout();
        fn();
        std::cout.flush();
        std::string output = testing::internal::GetCapturedStdout();
        output.erase(std::remove(output.begin(), output.end(), '\r'), output.end());
        return output;
    }

    ~ToolTestFiles() {
        if (created) {
            std::error_code ec;
            std::filesystem::remove_all(dir, ec);
            EXPECT_FALSE(ec);
        }
    }
};
}  // namespace

#endif  // PBRT_CMD_TOOLTEST_H
