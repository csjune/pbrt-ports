// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/pbrt.h>

#include <pbrt/options.h>
#include <pbrt/util/args.h>
#include <pbrt/util/error.h>
#include <pbrt/util/print.h>

#include <gtest/gtest.h>
#include <string>

using namespace pbrt;

void usage(const std::string &msg = "") {
    if (!msg.empty())
        fprintf(stderr, "pbrt_test: %s\n\n", msg.c_str());

    fprintf(stderr, R"(pbrt_test arguments:
  --list-tests                List all tests.
  --log-level <level>         Log messages at or above this level, where <level>
                              is "verbose", "error", or "fatal". Default: "error".
  --nthreads <num>            Use specified number of threads for rendering.
  --test-filter <regexp>      Regular expression of test names to run.
  --vlog-level <n>            Set VLOG verbosity. (Default: 0, disabled.)
)");

    exit(msg.empty() ? 0 : 1);
}

int main(int argc, char **argv) {
    PBRTOptions opt;
    opt.quiet = true;
    std::string logLevel = "error";
    std::string testFilter;
    bool listTests = false;
    std::vector<std::string> gtestArgs;

    std::vector<std::string> args = GetCommandLineArguments(argv);

    // Process command-line arguments
    for (auto iter = args.begin(); iter != args.end(); ++iter) {
        auto onError = [](const std::string &err) {
            usage(err);
            exit(1);
        };

        if (ParseArg(&iter, args.end(), "list-tests", &listTests, onError) ||
            ParseArg(&iter, args.end(), "log-level", &logLevel, onError) ||
            ParseArg(&iter, args.end(), "nthreads", &opt.nThreads, onError) ||
            ParseArg(&iter, args.end(), "gtest-filter", &testFilter, onError) ||
            ParseArg(&iter, args.end(), "test-filter", &testFilter, onError)) {
            // success
        } else if (iter->rfind("--gtest_", 0) == 0) {
            gtestArgs.push_back(*iter);
        } else if (*iter == "--help" || *iter == "-help" || *iter == "-h") {
            usage();
            return 0;
        } else {
            usage(StringPrintf("argument \"%s\" unknown", *iter));
            return 1;
        }
    }

    opt.logLevel = LogLevelFromString(logLevel);

    InitPBRT(opt);

    std::vector<char *> googleArgv;
    googleArgv.push_back(argv[0]);
    std::string filter;
    if (!testFilter.empty()) {
        filter = StringPrintf("--gtest_filter=%s", testFilter);
        googleArgv.push_back(filter.data());
    }
    if (listTests)
        googleArgv.push_back(const_cast<char *>("--gtest_list_tests"));
    for (std::string &arg : gtestArgs)
        googleArgv.push_back(arg.data());
    int googleArgc = int(googleArgv.size());
    googleArgv.push_back(nullptr);

    testing::InitGoogleTest(&googleArgc, googleArgv.data());

    int ret = RUN_ALL_TESTS();

    CleanupPBRT();

    return ret;
}
