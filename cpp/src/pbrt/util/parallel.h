// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_PARALLEL_H
#define PBRT_UTIL_PARALLEL_H

#include <pbrt/pbrt.h>

#include <pbrt/util/float.h>
#include <pbrt/util/vecmath.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <future>
#include <initializer_list>
#include <mutex>
#include <shared_mutex>
#include <string>
#include <thread>
#include <type_traits>
#include <vector>

namespace pbrt {

// Parallel Function Declarations
void ParallelInit(int nThreads = -1);
void ParallelCleanup();

int AvailableCores();
int RunningThreads();

// Fast monotonic thread slot ID for lock-free ThreadLocal fast path
inline int GetThreadSlot() {
    static std::atomic<int> nextSlot{0};
    thread_local int slot = nextSlot.fetch_add(1, std::memory_order_relaxed);
    return slot;
}

// ThreadLocal Definition
template <typename T>
class ThreadLocal {
  public:
    // ThreadLocal Public Methods
    ThreadLocal() : create([]() { return T(); }) {
        for (auto &p : fastSlots)
            p.store(nullptr, std::memory_order_relaxed);
    }
    ThreadLocal(std::function<T(void)> &&c) : create(std::move(c)) {
        for (auto &p : fastSlots)
            p.store(nullptr, std::memory_order_relaxed);
    }

    T &Get();

    template <typename F>
    void ForAll(F &&func);

  private:
    // ThreadLocal Private Members
    static constexpr int kFastSlots = 128;
    struct Entry {
        std::thread::id tid;
        T value;
    };
    std::atomic<T *> fastSlots[kFastSlots];
    std::mutex mutex;
    std::deque<Entry> entries;
    std::function<T(void)> create;
};

// ThreadLocal Inline Methods
template <typename T>
inline T &ThreadLocal<T>::Get() {
    int slot = GetThreadSlot();
    if (slot < kFastSlots) {
        T *ptr = fastSlots[slot].load(std::memory_order_acquire);
        if (ptr)
            return *ptr;
    }

    std::thread::id tid = std::this_thread::get_id();
    std::lock_guard<std::mutex> lock(mutex);
    for (auto &entry : entries) {
        if (entry.tid == tid) {
            if (slot < kFastSlots)
                fastSlots[slot].store(&entry.value, std::memory_order_release);
            return entry.value;
        }
    }
    entries.push_back(Entry{tid, create()});
    T &threadLocal = entries.back().value;
    if (slot < kFastSlots)
        fastSlots[slot].store(&threadLocal, std::memory_order_release);
    return threadLocal;
}

template <typename T>
template <typename F>
inline void ThreadLocal<T>::ForAll(F &&func) {
    std::lock_guard<std::mutex> lock(mutex);
    for (auto &entry : entries)
        func(entry.value);
}

// AtomicFloat Definition
class AtomicFloat {
  public:
    // AtomicFloat Public Methods
    PBRT_CPU_GPU
    explicit AtomicFloat(Float v = 0) {
#if defined(PBRT_IS_GPU_CODE) && (!defined(PBRT_FLOAT_AS_DOUBLE) || __CUDA_ARCH__ >= 600)
        value = v;
#else
        bits = FloatToBits(v);
#endif
    }

    PBRT_CPU_GPU
    operator Float() const {
#if defined(PBRT_IS_GPU_CODE) && (!defined(PBRT_FLOAT_AS_DOUBLE) || __CUDA_ARCH__ >= 600)
        return value;
#else
        return BitsToFloat(bits);
#endif
    }
    PBRT_CPU_GPU
    Float operator=(Float v) {
#if defined(PBRT_IS_GPU_CODE) && (!defined(PBRT_FLOAT_AS_DOUBLE) || __CUDA_ARCH__ >= 600)
        value = v;
        return value;
#else
        bits = FloatToBits(v);
        return v;
#endif
    }

    PBRT_CPU_GPU
    void Add(Float v) {
#if defined(PBRT_IS_GPU_CODE) && (!defined(PBRT_FLOAT_AS_DOUBLE) || __CUDA_ARCH__ >= 600)
        atomicAdd(&value, v);
#elif defined(PBRT_IS_GPU_CODE)
        FloatBits old = bits, assumed;
        do {
            assumed = old;
            old = atomicCAS((unsigned long long int *)&bits, assumed,
                            __double_as_longlong(v + __longlong_as_double(assumed)));
        } while (assumed != old);
#else
        FloatBits oldBits = bits.load(std::memory_order_relaxed), newBits;
        do {
            newBits = FloatToBits(BitsToFloat(oldBits) + v);
        } while (!bits.compare_exchange_weak(oldBits, newBits,
                                             std::memory_order_relaxed,
                                             std::memory_order_relaxed));
#endif
    }

    std::string ToString() const;

  private:
    // AtomicFloat Private Members
#if defined(PBRT_IS_GPU_CODE) && (!defined(PBRT_FLOAT_AS_DOUBLE) || __CUDA_ARCH__ >= 600)
    Float value;
#elif defined(PBRT_IS_GPU_CODE)
    FloatBits bits;
#else
    std::atomic<FloatBits> bits;
#endif
};

class AtomicDouble {
  public:
    // AtomicDouble Public Methods
    PBRT_CPU_GPU
    explicit AtomicDouble(double v = 0) {
#if (defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 600)
        value = v;
#else
        bits = FloatToBits(v);
#endif
    }

    PBRT_CPU_GPU
    operator double() const {
#if (defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 600)
        return value;
#else
        return BitsToFloat(bits);
#endif
    }

    PBRT_CPU_GPU
    double operator=(double v) {
#if (defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 600)
        value = v;
        return value;
#else
        bits = FloatToBits(v);
        return v;
#endif
    }

    PBRT_CPU_GPU
    void Add(double v) {
#if (defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 600)
        atomicAdd(&value, v);
#elif defined(__CUDA_ARCH__)
        uint64_t old = bits, assumed;

        do {
            assumed = old;
            old = atomicCAS((unsigned long long int *)&bits, assumed,
                            __double_as_longlong(v + __longlong_as_double(assumed)));
        } while (assumed != old);
#else
        uint64_t oldBits = bits.load(std::memory_order_relaxed), newBits;
        do {
            newBits = FloatToBits(BitsToFloat(oldBits) + v);
        } while (!bits.compare_exchange_weak(oldBits, newBits,
                                             std::memory_order_relaxed,
                                             std::memory_order_relaxed));
#endif
    }

    std::string ToString() const;

  private:
    // AtomicDouble Private Data
#if (defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 600)
    double value;
#elif defined(__CUDA_ARCH__)
    uint64_t bits;
#else
    std::atomic<uint64_t> bits;
#endif
};

// Barrier Definition
class Barrier {
  public:
    explicit Barrier(int n) : numToBlock(n), numToExit(n) {}

    Barrier(const Barrier &) = delete;
    Barrier &operator=(const Barrier &) = delete;

    // All block. Returns true to only one thread (which should delete the
    // barrier).
    bool Block();

  private:
    std::mutex mutex;
    std::condition_variable cv;
    int numToBlock, numToExit;
};

void ParallelFor(int64_t start, int64_t end, std::function<void(int64_t, int64_t)> func);
void ParallelFor2D(const Bounds2i &extent, std::function<void(Bounds2i)> func);

// Parallel Inline Functions
inline void ParallelFor(int64_t start, int64_t end, std::function<void(int64_t)> func) {
    ParallelFor(start, end, [&func](int64_t start, int64_t end) {
        for (int64_t i = start; i < end; ++i)
            func(i);
    });
}

inline void ParallelFor2D(const Bounds2i &extent, std::function<void(Point2i)> func) {
    ParallelFor2D(extent, [&func](Bounds2i b) {
        for (Point2i p : b)
            func(p);
    });
}

class ThreadPool;

// ParallelJob Definition
class ParallelJob {
  public:
    // ParallelJob Public Methods
    virtual ~ParallelJob() { DCHECK(removed); }

    virtual bool HaveWork() const = 0;
    virtual void RunStep(std::unique_lock<std::mutex> *lock) = 0;

    bool Finished() const { return !HaveWork() && activeWorkers == 0; }
    bool IsRemoved() const { return removed; }

    virtual std::string ToString() const = 0;

    // ParallelJob Public Members
    static ThreadPool *threadPool;

  protected:
    std::string BaseToString() const {
        return StringPrintf("activeWorkers: %d removed: %s", activeWorkers, removed);
    }

  private:
    // ParallelJob Private Members
    friend class ThreadPool;
    int activeWorkers = 0;
    ParallelJob *prev = nullptr, *next = nullptr;
    bool removed = false;
};

// ThreadPool Definition
class ThreadPool {
  public:
    // ThreadPool Public Methods
    explicit ThreadPool(int nThreads);

    ~ThreadPool();

    size_t size() const { return threads.size(); }

    std::unique_lock<std::mutex> AddToJobList(ParallelJob *job);
    void RemoveFromJobList(ParallelJob *job);

    void WorkOrWait(std::unique_lock<std::mutex> *lock, bool isEnqueuingThread);
    bool WorkOrReturn();

    void Disable();
    void Reenable();

    void ForEachThread(std::function<void(void)> func);

    std::string ToString() const;

  private:
    // ThreadPool Private Methods
    void Worker();

    // ThreadPool Private Members
    std::vector<std::thread> threads;
    mutable std::mutex mutex;
    bool shutdownThreads = false;
    bool disabled = false;
    ParallelJob *jobList = nullptr;
    std::condition_variable jobListCondition;
};

bool DoParallelWork();

// AsyncJob Definition
template <typename T>
class AsyncJob : public ParallelJob {
  public:
    // AsyncJob Public Methods
    AsyncJob(std::function<T(void)> w) : func(std::move(w)) {}

    bool HaveWork() const { return !started; }

    void RunStep(std::unique_lock<std::mutex> *lock) {
        threadPool->RemoveFromJobList(this);
        started = true;
        lock->unlock();
        // Execute asynchronous work and notify waiting threads of its completion
        T r = func();
        std::unique_lock<std::mutex> ul(mutex);
        result = r;
        cv.notify_all();
    }

    bool IsReady() const {
        std::lock_guard<std::mutex> lock(mutex);
        return result.has_value();
    }

    T GetResult() {
        Wait();
        std::lock_guard<std::mutex> lock(mutex);
        return *result;
    }

    pstd::optional<T> TryGetResult(std::mutex *extMutex) {
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (result)
                return result;
        }

        extMutex->unlock();
        DoParallelWork();
        extMutex->lock();
        return {};
    }

    void Wait() {
        while (!IsReady() && DoParallelWork())
            ;
        std::unique_lock<std::mutex> lock(mutex);
        if (!result.has_value())
            cv.wait(lock, [this]() { return result.has_value(); });
    }

    void DoWork() {
        T r = func();
        std::unique_lock<std::mutex> l(mutex);
        CHECK(!result.has_value());
        result = r;
        cv.notify_all();
    }

    std::string ToString() const {
        return StringPrintf("[ AsyncJob started: %s ]", started);
    }

  private:
    // AsyncJob Private Members
    std::function<T(void)> func;
    bool started = false;
    pstd::optional<T> result;
    mutable std::mutex mutex;
    std::condition_variable cv;
};

void ForEachThread(std::function<void(void)> func);

void DisableThreadPool();
void ReenableThreadPool();

// Asynchronous Task Launch Function Definitions
template <typename F, typename... Args>
inline auto RunAsync(F func, Args &&...args) {
    // Create _AsyncJob_ for _func_ and _args_
    auto fvoid = [func = std::move(func), args = std::make_tuple(std::forward<Args>(args)...)]() mutable {
        return std::apply(std::move(func), std::move(args));
    };
    using R = typename std::invoke_result_t<F, Args...>;
    AsyncJob<R> *job = new AsyncJob<R>(std::move(fvoid));

    // Enqueue _job_ or run it immediately
    std::unique_lock<std::mutex> lock;
    if (RunningThreads() == 1)
        job->DoWork();
    else
        lock = ParallelJob::threadPool->AddToJobList(job);

    return job;
}

}  // namespace pbrt

#endif  // PBRT_UTIL_PARALLEL_H
