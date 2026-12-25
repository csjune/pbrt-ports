// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/error.h>

#include <pbrt/util/check.h>
#include <pbrt/util/display.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>

#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>

namespace pbrt {

static bool quiet = false;

void SuppressErrorMessages() {
    quiet = true;
}

std::string FileLoc::ToString() const {
    return StringPrintf("%s:%d:%d", std::string(filename.data(), filename.size()), line,
                        column);
}

static void processError(const char *errorType, const FileLoc *loc, const char *message) {
    // Build up an entire formatted error string and print it all at once;
    // this way, if multiple threads are printing messages at once, they
    // don't get jumbled up...
    std::string errorString = Red(errorType);

    if (loc)
        errorString += ": " + loc->ToString();

    errorString += ": ";
    errorString += message;

    // Print the error message (but not more than one time).
    static std::string lastError;
    static std::mutex mutex;
    std::lock_guard<std::mutex> lock(mutex);
    if (errorString != lastError) {
        fprintf(stderr, "%s\n", errorString.c_str());
        LOG_VERBOSE("%s", errorString);
        lastError = errorString;
    }
}

void Warning(const FileLoc *loc, const char *message) {
    if (quiet)
        return;
    processError("Warning", loc, message);
}

void Error(const FileLoc *loc, const char *message) {
    if (quiet)
        return;
    processError("Error", loc, message);
}

void ErrorExit(const FileLoc *loc, const char *message) {
    processError("Error", loc, message);
    DisconnectFromDisplayServer();
#ifdef PBRT_IS_OSX
    exit(1);
#else
    std::quick_exit(1);
#endif
}

int LastError() {
    return errno;
}

std::string ErrorString(int errorId) {
    return StringPrintf("%s (%d)", strerror(errorId), errorId);
}

}  // namespace pbrt
