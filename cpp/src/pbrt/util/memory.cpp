// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/memory.h>

#include "sys/io_fmt.h"
#include "sys/syscall.h"

#include <cstdio>

namespace pbrt {

size_t GetCurrentRSS() {
#if defined(PBRT_IS_LINUX)
    FILE *fp = fopen("/proc/self/statm", "r");
    if (fp) {
        long rss = 0L;
        int got = fscanf(fp, "%*s%ld", &rss);
        fclose(fp);
        if (got == 1 && rss > 0)
            return (size_t)rss * (size_t)SYS_PAGE_SIZE;
    }
#endif
    return (size_t)(sys_peak_rss_mb() * (1024.0 * 1024.0));
}

}  // namespace pbrt
