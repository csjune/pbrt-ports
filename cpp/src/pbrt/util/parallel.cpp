// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/parallel.h>
#include "sys/thread.h"

#include <pbrt/util/check.h>
#include <pbrt/util/print.h>
#ifdef PBRT_BUILD_GPU_RENDERER
#include <pbrt/gpu/util.h>
#endif  // PBRT_BUILD_GPU_RENDERER

#include <algorithm>
#include <iterator>
#include <list>
#include <thread>
#include <vector>

namespace pbrt {

std::string AtomicFloat::ToString() const {
    return StringPrintf("%f", Float(*this));
}

std::string AtomicDouble::ToString() const {
    return StringPrintf("%f", double(*this));
}

// Barrier Method Definitions
bool Barrier::Block() {
    std::unique_lock<std::mutex> lock(mutex);

    --numToBlock;
    CHECK_GE(numToBlock, 0);

    if (numToBlock > 0) {
        cv.wait(lock, [this]() { return numToBlock == 0; });
    } else
        cv.notify_all();

    return --numToExit == 0;
}

ThreadPool *ParallelJob::threadPool;

thread_local int g_pbrt_worker_tid = 0;

// ThreadPool Method Definitions
ThreadPool::ThreadPool(int nThreads) {
    for (int i = 0; i < nThreads - 1; ++i)
        threads.push_back(std::thread([this, tid = i + 1]() {
            g_pbrt_worker_tid = tid;
            Worker();
        }));
}

void ThreadPool::Worker() {
    LOG_VERBOSE("Started execution in worker thread");

#ifdef PBRT_BUILD_GPU_RENDERER
    GPUThreadInit();
#endif  // PBRT_BUILD_GPU_RENDERER

    std::unique_lock<std::mutex> lock(mutex);
    while (!shutdownThreads)
        WorkOrWait(&lock, false);

    LOG_VERBOSE("Exiting worker thread");
}

std::unique_lock<std::mutex> ThreadPool::AddToJobList(ParallelJob *job) {
    std::unique_lock<std::mutex> lock(mutex);
    // Add _job_ to head of _jobList_
    if (jobList)
        jobList->prev = job;
    job->next = jobList;
    jobList = job;

    jobListCondition.notify_all();
    return lock;
}

void ThreadPool::WorkOrWait(std::unique_lock<std::mutex> *lock, bool isEnqueuingThread) {
    DCHECK(lock->owns_lock());
    // Return if this is a worker thread and the thread pool is disabled
    if (!isEnqueuingThread && disabled) {
        jobListCondition.wait(*lock);
        return;
    }

    ParallelJob *job = jobList;
    while (job && !job->HaveWork())
        job = job->next;
    if (job) {
        // Execute work for _job_
        job->activeWorkers++;
        job->RunStep(lock);
        // Handle post-job-execution details
        DCHECK(!lock->owns_lock());
        lock->lock();
        job->activeWorkers--;
        if (job->Finished())
            jobListCondition.notify_all();

    } else
        // Wait for new work to arrive or the job to finish
        jobListCondition.wait(*lock);
}

void ThreadPool::RemoveFromJobList(ParallelJob *job) {
    DCHECK(!job->removed);

    if (job->prev)
        job->prev->next = job->next;
    else {
        DCHECK(jobList == job);
        jobList = job->next;
    }
    if (job->next)
        job->next->prev = job->prev;

    job->removed = true;
}

bool ThreadPool::WorkOrReturn() {
    std::unique_lock<std::mutex> lock(mutex);

    ParallelJob *job = jobList;
    while (job && !job->HaveWork())
        job = job->next;
    if (!job)
        return false;

    // Execute work for _job_
    job->activeWorkers++;
    job->RunStep(&lock);
    DCHECK(!lock.owns_lock());
    lock.lock();
    job->activeWorkers--;
    if (job->Finished())
        jobListCondition.notify_all();

    return true;
}

void ThreadPool::ForEachThread(std::function<void(void)> func) {
    Barrier *barrier = new Barrier(threads.size() + 1);

    ParallelFor(0, threads.size() + 1, [barrier, &func](int64_t) {
        func();
        if (barrier->Block())
            delete barrier;
    });
}

void ThreadPool::Disable() {
    CHECK(!disabled);
    disabled = true;
    CHECK(jobList == nullptr);  // Nothing should be running when Disable() is called.
}

void ThreadPool::Reenable() {
    CHECK(disabled);
    disabled = false;
}

ThreadPool::~ThreadPool() {
    if (threads.empty())
        return;

    {
        std::lock_guard<std::mutex> lock(mutex);
        shutdownThreads = true;
        jobListCondition.notify_all();
    }

    for (std::thread &thread : threads)
        thread.join();
}

std::string ThreadPool::ToString() const {
    std::string s = StringPrintf("[ ThreadPool threads.size(): %d shutdownThreads: %s ",
                                 threads.size(), shutdownThreads);
    if (mutex.try_lock()) {
        s += "jobList: [ ";
        ParallelJob *job = jobList;
        while (job) {
            s += job->ToString() + " ";
            job = job->next;
        }
        s += "] ";
        mutex.unlock();
    } else
        s += "(job list mutex locked) ";
    return s + "]";
}

bool DoParallelWork() {
    CHECK(ParallelJob::threadPool);
    // lock should be held when this is called...
    return ParallelJob::threadPool->WorkOrReturn();
}

// ParallelForLoop1D Definition (lock-free atomic chunk dispatch)
class ParallelForLoop1D : public ParallelJob {
  public:
    // ParallelForLoop1D Public Methods
    ParallelForLoop1D(int64_t startIndex, int64_t endIndex, int64_t chunkSize,
                      std::function<void(int64_t, int64_t)> func)
        : func(std::move(func)),
          endIndex(endIndex),
          chunkSize(chunkSize),
          nextIndex(startIndex) {}

    bool HaveWork() const { return nextIndex.load(std::memory_order_relaxed) < endIndex; }

    void RunStep(std::unique_lock<std::mutex> *lock);

    std::string ToString() const {
        return StringPrintf("[ ParallelForLoop1D nextIndex: %d endIndex: %d "
                            "chunkSize: %d ]",
                            nextIndex.load(std::memory_order_relaxed), endIndex,
                            chunkSize);
    }

  private:
    // ParallelForLoop1D Private Members
    std::function<void(int64_t, int64_t)> func;
    int64_t endIndex;
    int64_t chunkSize;
    alignas(64) std::atomic<int64_t> nextIndex;
};

class ParallelForLoop2D : public ParallelJob {
  public:
    ParallelForLoop2D(const Bounds2i &extent, int chunkSize,
                      std::function<void(Bounds2i)> func)
        : func(std::move(func)),
          extent(extent),
          chunkSize(chunkSize),
          tilesX((extent.Diagonal().x + chunkSize - 1) / chunkSize),
          tilesY((extent.Diagonal().y + chunkSize - 1) / chunkSize),
          totalTiles(int64_t(tilesX) * int64_t(tilesY)),
          nextTile(0) {}

    bool HaveWork() const { return nextTile.load(std::memory_order_relaxed) < totalTiles; }
    void RunStep(std::unique_lock<std::mutex> *lock);

    std::string ToString() const {
        return StringPrintf("[ ParallelForLoop2D extent: %s nextTile: %d/%d "
                            "chunkSize: %d ]",
                            extent, nextTile.load(std::memory_order_relaxed), totalTiles,
                            chunkSize);
    }

  private:
    std::function<void(Bounds2i)> func;
    const Bounds2i extent;
    int chunkSize;
    int tilesX, tilesY;
    int64_t totalTiles;
    alignas(64) std::atomic<int64_t> nextTile;
};

// ParallelForLoop1D Method Definitions
void ParallelForLoop1D::RunStep(std::unique_lock<std::mutex> *lock) {
    int64_t indexStart = nextIndex.fetch_add(chunkSize, std::memory_order_relaxed);
    if (indexStart >= endIndex) {
        if (!IsRemoved())
            threadPool->RemoveFromJobList(this);
        lock->unlock();
        return;
    }
    if (indexStart + chunkSize >= endIndex && !IsRemoved())
        threadPool->RemoveFromJobList(this);

    lock->unlock();
    while (true) {
        int64_t indexEnd = std::min(indexStart + chunkSize, endIndex);
        func(indexStart, indexEnd);
        indexStart = nextIndex.fetch_add(chunkSize, std::memory_order_relaxed);
        if (indexStart >= endIndex)
            break;
    }
}

void ParallelForLoop2D::RunStep(std::unique_lock<std::mutex> *lock) {
    int64_t tileIdx = nextTile.fetch_add(1, std::memory_order_relaxed);
    if (tileIdx >= totalTiles) {
        if (!IsRemoved())
            threadPool->RemoveFromJobList(this);
        lock->unlock();
        return;
    }
    if (tileIdx + 1 >= totalTiles && !IsRemoved())
        threadPool->RemoveFromJobList(this);

    lock->unlock();
    while (true) {
        int tx = int(tileIdx % tilesX);
        int ty = int(tileIdx / tilesX);
        Point2i p0(extent.pMin.x + tx * chunkSize, extent.pMin.y + ty * chunkSize);
        Point2i p1(std::min(p0.x + chunkSize, extent.pMax.x),
                   std::min(p0.y + chunkSize, extent.pMax.y));
        Bounds2i b(p0, p1);
        DCHECK(!b.IsEmpty());
        func(b);
        tileIdx = nextTile.fetch_add(1, std::memory_order_relaxed);
        if (tileIdx >= totalTiles)
            break;
    }
}

// Parallel Function Definitions
void ParallelFor(int64_t start, int64_t end, std::function<void(int64_t, int64_t)> func) {
    CHECK(ParallelJob::threadPool);
    if (start == end)
        return;
    // Compute chunk size for parallel loop
    int64_t chunkSize = std::max<int64_t>(1, (end - start) / (8 * RunningThreads()));

    // Create and enqueue _ParallelForLoop1D_ for this loop
    ParallelForLoop1D loop(start, end, chunkSize, std::move(func));
    std::unique_lock<std::mutex> lock = ParallelJob::threadPool->AddToJobList(&loop);

    // Help out with parallel loop iterations in the current thread
    while (!loop.Finished())
        ParallelJob::threadPool->WorkOrWait(&lock, true);
    if (!loop.IsRemoved())
        ParallelJob::threadPool->RemoveFromJobList(&loop);
}

void ParallelFor2D(const Bounds2i &extent, std::function<void(Bounds2i)> func) {
    CHECK(ParallelJob::threadPool);

    if (extent.IsEmpty())
        return;
    if (extent.Area() == 1) {
        func(extent);
        return;
    }

    // Target ~16 tiles per thread (capped at 16x16) for smooth heterogeneous P+E load balance
    int tileSize = Clamp(int(std::sqrt(extent.Diagonal().x * extent.Diagonal().y /
                                       (16 * RunningThreads()))),
                         1, 16);

    ParallelForLoop2D loop(extent, tileSize, std::move(func));
    std::unique_lock<std::mutex> lock = ParallelJob::threadPool->AddToJobList(&loop);

    // Help out with parallel loop iterations in the current thread
    while (!loop.Finished())
        ParallelJob::threadPool->WorkOrWait(&lock, true);
    if (!loop.IsRemoved())
        ParallelJob::threadPool->RemoveFromJobList(&loop);
}

///////////////////////////////////////////////////////////////////////////

int AvailableCores() {
    return std::max<int>(1, std::thread::hardware_concurrency());
}

int RunningThreads() {
    return ParallelJob::threadPool ? (1 + ParallelJob::threadPool->size()) : 1;
}

namespace {

i32 cpp_pbrt_nthreads_hook() {
    return ParallelJob::threadPool ? RunningThreads() : 1;
}

void cpp_pbrt_parallel_for_hook(i64 start, i64 end, i64 chunk,
                                SysParallelRangeFn fn, void *ctx) {
    if (end <= start)
        return;
    i64 minChunk = chunk > 1 ? chunk : 1;
    if (!ParallelJob::threadPool || RunningThreads() <= 1 || (end - start) <= minChunk) {
        fn(start, end, 0, ctx);
        return;
    }
    i32 nthreads = cpp_pbrt_nthreads_hook();
    ParallelFor(start, end, [fn, ctx, nthreads](int64_t a, int64_t b) {
        i32 tid = g_pbrt_worker_tid;
        if (tid < 0 || tid >= nthreads)
            tid = 0;
        fn(a, b, tid, ctx);
    });
}

}  // namespace

void ParallelInit(int nThreads) {
    CHECK(!ParallelJob::threadPool);
    if (nThreads <= 0)
        nThreads = AvailableCores();
    ParallelJob::threadPool = new ThreadPool(nThreads);
    sys_parallel_set_hooks(cpp_pbrt_parallel_for_hook, cpp_pbrt_nthreads_hook);
}

void ParallelCleanup() {
    sys_parallel_set_hooks(nullptr, nullptr);
    delete ParallelJob::threadPool;
    ParallelJob::threadPool = nullptr;
}

void ForEachThread(std::function<void(void)> func) {
    if (ParallelJob::threadPool)
        ParallelJob::threadPool->ForEachThread(std::move(func));
}

void DisableThreadPool() {
    CHECK(ParallelJob::threadPool);
    ParallelJob::threadPool->Disable();
}

void ReenableThreadPool() {
    CHECK(ParallelJob::threadPool);
    ParallelJob::threadPool->Reenable();
}

}  // namespace pbrt
