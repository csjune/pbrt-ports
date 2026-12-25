// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/pbrt.h>

#ifdef PBRT_BUILD_GPU_RENDERER
#include <pbrt/gpu/memory.h>
#include <pbrt/gpu/util.h>
#endif  // PBRT_BUILD_GPU_RENDERER
#include <pbrt/options.h>
#include <pbrt/shapes.h>
#include <pbrt/util/check.h>
#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/display.h>
#include <pbrt/util/error.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/stats.h>

#include <stdlib.h>

namespace pbrt {

// API Function Definitions
void InitPBRT(const PBRTOptions &opt) {
    Options = new PBRTOptions(opt);
    // API Initialization

    if (Options->quiet)
        SuppressErrorMessages();

    InitLogging(opt.logLevel, opt.logFile, opt.logUtilization, Options->useGPU);

    // General \pbrt Initialization
    int nThreads = Options->nThreads != 0 ? Options->nThreads : AvailableCores();
    ParallelInit(nThreads);  // Threads must be launched before the
                             // profiler is initialized.

    if (Options->useGPU) {
#ifdef PBRT_BUILD_GPU_RENDERER
        GPUInit();

        CopyOptionsToGPU();

        // Leak this so memory it allocates isn't freed
        pstd::pmr::monotonic_buffer_resource *bufferResource =
            new pstd::pmr::monotonic_buffer_resource(
                1024 * 1024, &CUDATrackedMemoryResource::singleton);
        Allocator alloc(bufferResource);
        ColorEncoding::Init(alloc);
        Spectra::Init(alloc);
        RGBToSpectrumTable::Init(alloc);

        RGBColorSpace::Init(alloc);
        Triangle::Init(alloc);
        BilinearPatch::Init(alloc);
#else
        LOG_FATAL("Options::useGPU set with non-GPU build");
#endif
    } else {
        ColorEncoding::Init(Allocator{});
        // Before RGBColorSpace::Init!
        Spectra::Init(Allocator{});
        RGBToSpectrumTable::Init(Allocator{});

        RGBColorSpace::Init(Allocator{});
        Triangle::Init({});
        BilinearPatch::Init({});
    }

    InitBufferCaches();

    if (Options->interactive) {
        ErrorExit("--interactive is not supported in v4z Zero-CRT build");
    }

    if (!Options->displayServer.empty())
        ConnectToDisplayServer(Options->displayServer);
}

void CleanupPBRT() {
    ForEachThread(ReportThreadStats);

    if (Options->recordPixelStatistics)
        StatsWritePixelImages();

    if (Options->printStatistics) {
        PrintStats(stdout);
        ClearStats();
    }
    if (PrintCheckRare(stdout))
        ErrorExit("CHECK_RARE failures");

    if (!Options->displayServer.empty())
        DisconnectFromDisplayServer();

    // API Cleanup
    ParallelCleanup();

    ShutdownLogging();

    Options = nullptr;
}

}  // namespace pbrt
