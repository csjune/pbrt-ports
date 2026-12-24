// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/parallel_test.cpp

namespace Pbrt.Tests;

[Collection("Options")]
public class ParallelTests
{
    [Fact]
    public void Basics()
    {
        int counter = 0;
        ParallelFor(0, 1000, (long _) => Interlocked.Increment(ref counter));
        Assert.Equal(1000, counter);

        counter = 0;
        ParallelFor(10, 1010, (long start, long end) =>
        {
            Assert.True(end > start);
            Assert.True(start >= 10 && start < 1010);
            Assert.True(end > 10 && end <= 1010);
            for (long i = start; i < end; ++i)
                Interlocked.Increment(ref counter);
        });
        Assert.Equal(1000, counter);

        counter = 0;
        ParallelFor2D(new Bounds2i(new Point2i(0, 0), new Point2i(15, 14)),
                      (Point2i p) => Interlocked.Increment(ref counter));
        Assert.Equal(15 * 14, counter);
    }

    [Fact]
    public void DoNothing()
    {
        int counter = 0;
        ParallelFor(0, 0, (long _) => Interlocked.Increment(ref counter));
        Assert.Equal(0, counter);

        counter = 0;
        ParallelFor2D(new Bounds2i(new Point2i(0, 0), new Point2i(0, 0)),
                      (Bounds2i b) => Interlocked.Increment(ref counter));
        Assert.Equal(0, counter);
    }

    [Fact]
    public void ForEachThread()
    {
        int count = RunningThreads();
        Util.ForEachThread(() => Interlocked.Decrement(ref count));
        Assert.Equal(0, count);
    }

    // Not in parallel_test.cpp: checks for the port.

    [Fact]
    public void AtomicAdds()
    {
        AtomicFloat[] af = [new(0)];
        AtomicDouble[] ad = [new(0)];
        ParallelFor(0, 10000, (long _) =>
        {
            af[0].Add(1);
            ad[0].Add(0.5);
        });
        Assert.Equal((Float)10000, af[0]);
        Assert.Equal(5000.0, ad[0]);
    }

    [Fact]
    public void NestedAndAsync()
    {
        // Parallel loops started from inside parallel loops and async jobs
        // must not deadlock.
        long sum = 0;
        ParallelFor(0, 16, (long i) =>
        {
            ParallelFor(0, 100, (long j) => Interlocked.Add(ref sum, j));
        });
        Assert.Equal(16 * 4950, sum);

        AsyncJob<int> job = RunAsync(() =>
        {
            int inner = 0;
            ParallelFor(0, 50, (long _) => Interlocked.Increment(ref inner));
            return inner;
        });
        Assert.Equal(50, job.GetResult());
        Assert.True(job.IsReady());

        object extMutex = new();
        AsyncJob<string> sjob = RunAsync(() => "done");
        string? r;
        lock (extMutex)
        {
            while (!sjob.TryGetResult(extMutex, out r))
                ;
        }
        Assert.Equal("done", r);
    }

    private sealed class ThrowingTestJob(ThreadPool pool, bool unlockBeforeThrow, int? onlyThreadId = null) : ParallelJob
    {
        public bool ran;

        public override bool HaveWork() =>
            !ran && (!onlyThreadId.HasValue || Environment.CurrentManagedThreadId == onlyThreadId.Value);

        public override void RunStep(ref UniqueLock @lock)
        {
            ran = true;
            pool.RemoveFromJobList(this);
            if (unlockBeforeThrow)
                @lock.Unlock();
            throw new InvalidOperationException("boom");
        }

        public override string ToString() => "[ ThrowingTestJob ]";
    }

    private sealed class ActionTestJob(ThreadPool pool, Action action) : ParallelJob
    {
        private bool ran;

        public override bool HaveWork() => !ran;

        public override void RunStep(ref UniqueLock @lock)
        {
            ran = true;
            pool.RemoveFromJobList(this);
            @lock.Unlock();
            action();
        }

        public override string ToString() => "[ ActionTestJob ]";
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ThreadPoolWorkOrWaitAndWorkOrReturnExceptionSafety(bool unlockBeforeThrow)
    {
        using ThreadPool pool = new(1);

        // WorkOrWait: activeWorkers is restored to 0 and lock remains owned on exit.
        ThrowingTestJob waitJob = new(pool, unlockBeforeThrow);
        UniqueLock @lock = pool.AddToJobList(waitJob);
        try
        {
            InvalidOperationException? caught = null;
            try
            {
                pool.WorkOrWait(ref @lock, true);
            }
            catch (InvalidOperationException ex)
            {
                caught = ex;
            }
            Assert.NotNull(caught);
            Assert.Equal("boom", caught!.Message);
            Assert.True(@lock.OwnsLock());
            Assert.Equal(0, waitJob.activeWorkers);
            Assert.True(waitJob.Finished());
        }
        finally
        {
            if (@lock.OwnsLock())
                @lock.Unlock();
        }

        // WorkOrReturn: activeWorkers is restored to 0 and pool mutex is unlocked on exception.
        ThrowingTestJob returnJob = new(pool, unlockBeforeThrow);
        pool.AddToJobList(returnJob).Unlock();
        InvalidOperationException ex2 = Assert.Throws<InvalidOperationException>(() => pool.WorkOrReturn());
        Assert.Equal("boom", ex2.Message);
        Assert.Equal(0, returnJob.activeWorkers);
        Assert.True(returnJob.Finished());

        // Pool remains usable from another thread (proves mutex is not held).
        int ran = 0;
        ActionTestJob okJob = new(pool, () => Interlocked.Increment(ref ran));
        pool.AddToJobList(okJob).Unlock();
        bool worked = false;
        Thread t = new(() => worked = pool.WorkOrReturn());
        t.Start();
        Assert.True(t.Join(TimeSpan.FromSeconds(5)));
        Assert.True(worked);
        Assert.Equal(1, ran);
    }

    [Fact]
    public void AsyncJobTryGetResultRestoresExtMutexOnException()
    {
        int callerTid = Environment.CurrentManagedThreadId;
        ThreadPool pool = ParallelJob.threadPool!;
        ThrowingTestJob job = new(pool, unlockBeforeThrow: true, onlyThreadId: callerTid);
        pool.AddToJobList(job).Unlock();

        // An unqueued AsyncJob is never ready, forcing TryGetResult to release extMutex and call DoParallelWork().
        AsyncJob<int> unready = new(() => 42);
        object extMutex = new();
        try
        {
            InvalidOperationException ex = Assert.Throws<InvalidOperationException>(() =>
            {
                lock (extMutex)
                {
                    while (!unready.TryGetResult(extMutex, out _))
                        ;
                }
            });
            Assert.Equal("boom", ex.Message);
            Assert.False(Monitor.IsEntered(extMutex));
            Assert.Equal(0, job.activeWorkers);
            Assert.True(job.Finished());
        }
        finally
        {
            if (!job.removed)
            {
                UniqueLock l = pool.AddToJobList(new ActionTestJob(pool, () => { }));
                if (!job.removed)
                    pool.RemoveFromJobList(job);
                l.Unlock();
            }
        }
    }

    [Fact]
    public void ParallelForAndParallelFor2DWorkerExceptionPropagatesAndKeepsPoolHealthy()
    {
        int callerTid = Environment.CurrentManagedThreadId;

        // 1D: force a background worker thread (when RunningThreads() > 1) to throw.
        int workerThrew1D = 0;
        InvalidOperationException ex1 = Assert.Throws<InvalidOperationException>(() =>
            ParallelFor(0, 1024, (long s, long e) =>
            {
                if (RunningThreads() == 1 || Environment.CurrentManagedThreadId != callerTid)
                {
                    if (Interlocked.Exchange(ref workerThrew1D, 1) == 0)
                        throw new InvalidOperationException("worker-1d-boom");
                }
                else
                {
                    SpinWait.SpinUntil(() => Volatile.Read(ref workerThrew1D) != 0, TimeSpan.FromSeconds(15));
                }
            }));
        Assert.Equal("worker-1d-boom", ex1.Message);

        // 2D: force a background worker thread to throw.
        int workerThrew2D = 0;
        InvalidOperationException ex2 = Assert.Throws<InvalidOperationException>(() =>
            ParallelFor2D(new Bounds2i(new Point2i(0, 0), new Point2i(64, 64)), (Bounds2i b) =>
            {
                if (RunningThreads() == 1 || Environment.CurrentManagedThreadId != callerTid)
                {
                    if (Interlocked.Exchange(ref workerThrew2D, 1) == 0)
                        throw new InvalidOperationException("worker-2d-boom");
                }
                else
                {
                    SpinWait.SpinUntil(() => Volatile.Read(ref workerThrew2D) != 0, TimeSpan.FromSeconds(15));
                }
            }));
        Assert.Equal("worker-2d-boom", ex2.Message);

        // Pool must remain healthy and execute subsequent 1D and 2D loops completely.
        long sum = 0;
        ParallelFor(0, 256, i => Interlocked.Add(ref sum, i));
        Assert.Equal(256L * 255 / 2, sum);

        int count = 0;
        ParallelFor2D(new Bounds2i(new Point2i(0, 0), new Point2i(16, 16)), (Point2i _) => Interlocked.Increment(ref count));
        Assert.Equal(256, count);
    }

    [Fact]
    public void ParallelForAndParallelFor2DWaitForActiveWorkersBeforeUnwinding()
    {
        if (RunningThreads() < 2)
            return;

        int callerTid = Environment.CurrentManagedThreadId;

        // 1D: enqueuing thread throws while a worker is actively running and accessing a caller-owned ThreadLocal.
        using (ManualResetEventSlim workerStarted = new(false))
        {
            int workerCompleted = 0;
            int activeCount = 0;
            int timedOut = 0;
            using ThreadLocal<int> owned = new(() => 42);
            InvalidOperationException ex = Assert.Throws<InvalidOperationException>(() =>
                ParallelFor(0, 256, (long s, long e) =>
                {
                    Interlocked.Increment(ref activeCount);
                    try
                    {
                        if (Environment.CurrentManagedThreadId != callerTid)
                        {
                            workerStarted.Set();
                            Thread.Sleep(40);
                            Assert.Equal(42, owned.Value);
                            Interlocked.Increment(ref workerCompleted);
                        }
                        else
                        {
                            if (!workerStarted.Wait(TimeSpan.FromSeconds(15)))
                                Interlocked.Exchange(ref timedOut, 1);
                            throw new InvalidOperationException("enqueuer-1d-boom");
                        }
                    }
                    finally
                    {
                        Interlocked.Decrement(ref activeCount);
                    }
                }));
            Assert.Equal("enqueuer-1d-boom", ex.Message);
            // All in-flight workers must have finished before ParallelFor unwound (so disposing _owned_ is safe).
            Assert.Equal(0, Volatile.Read(ref timedOut));
            Assert.Equal(0, Volatile.Read(ref activeCount));
            Assert.True(Volatile.Read(ref workerCompleted) > 0);
        }

        // 2D: same guarantee for ParallelFor2D.
        using (ManualResetEventSlim workerStarted = new(false))
        {
            int workerCompleted = 0;
            int activeCount = 0;
            int timedOut = 0;
            using ThreadLocal<int> owned = new(() => 99);
            InvalidOperationException ex = Assert.Throws<InvalidOperationException>(() =>
                ParallelFor2D(new Bounds2i(new Point2i(0, 0), new Point2i(64, 64)), (Bounds2i _) =>
                {
                    Interlocked.Increment(ref activeCount);
                    try
                    {
                        if (Environment.CurrentManagedThreadId != callerTid)
                        {
                            workerStarted.Set();
                            Thread.Sleep(40);
                            Assert.Equal(99, owned.Value);
                            Interlocked.Increment(ref workerCompleted);
                        }
                        else
                        {
                            if (!workerStarted.Wait(TimeSpan.FromSeconds(15)))
                                Interlocked.Exchange(ref timedOut, 1);
                            throw new InvalidOperationException("enqueuer-2d-boom");
                        }
                    }
                    finally
                    {
                        Interlocked.Decrement(ref activeCount);
                    }
                }));
            Assert.Equal("enqueuer-2d-boom", ex.Message);
            Assert.Equal(0, Volatile.Read(ref timedOut));
            Assert.Equal(0, Volatile.Read(ref activeCount));
            Assert.True(Volatile.Read(ref workerCompleted) > 0);
        }
    }
}

public class ThreadLocalTests
{
    [Fact]
    public void Consistency()
    {
        using ThreadLocal<int> tids = new(() => Environment.CurrentManagedThreadId, trackAllValues: true);

        long dummy = 0;
        void busywork(long index)
        {
            // Do some busy work to burn some time
            // Use the index to do a varying amount of computation
            long result = 0;
            for (int i = 0; i <= index; ++i)
                for (int j = 0; j <= index; ++j)
                    result += i * j;
            // Store result in atomic to prevent optimization
            Interlocked.Add(ref dummy, result);
        }

        ParallelFor(0, 1000, (long index) =>
        {
            Assert.Equal(Environment.CurrentManagedThreadId, tids.Value);
            busywork(index);
        });

        var jobs = new List<AsyncJob<int>>();
        for (int i = 0; i < 100; ++i)
        {
            int ii = i;
            jobs.Add(RunAsync(() =>
            {
                Assert.Equal(Environment.CurrentManagedThreadId, tids.Value);
                busywork(ii);
                return ii;
            }));
        }
        for (int i = 0; i < 100; ++i)
            _ = jobs[i].GetResult();

        ParallelFor(0, 1000, (long index) =>
        {
            Assert.Equal(Environment.CurrentManagedThreadId, tids.Value);
            busywork(index);
        });

        // Not in parallel_test.cpp: there's one value for each thread.
        var seen = new List<int>(tids.Values);
        // (There can be more than RunningThreads() of them: threads waiting
        // in other ParallelFor() calls also help with this loop.)
        Assert.Equal(seen.Count, seen.Distinct().Count());
        Assert.Contains(Environment.CurrentManagedThreadId, seen);
    }
}
