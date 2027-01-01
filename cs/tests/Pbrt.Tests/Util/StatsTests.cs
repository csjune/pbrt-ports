// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Tests for the port of src/pbrt/util/stats.h (pbrt has no stats tests).

namespace Pbrt.Tests;

public class StatsTests
{
    private static readonly StatCounter counter = new("Test/Things counted");
    private static readonly StatMemoryCounter memory = new("Test/Bytes used");
    private static readonly StatPercent percent = new("Test/Hits");
    private static readonly StatRatio ratio = new("Test/Per thing");
    private static readonly StatIntDistribution intDistrib = new("Test/Int distribution");
    private static readonly StatFloatDistribution floatDistrib = new("Test/Float distribution");

    [Fact]
    public void ReportAndPrint()
    {
        // Four threads that each report their own values when done, as
        // pbrt's worker threads do via ForEachThread(ReportThreadStats).
        // (Statistics are process-wide; this test is the only user of these.)
        Thread[] threads = new Thread[4];
        for (int t = 0; t < threads.Length; ++t)
        {
            int t0 = t;
            threads[t] = new Thread(() =>
            {
                for (int i = 250 * t0; i < 250 * (t0 + 1); ++i)
                {
                    counter.Inc();
                    percent.Denom();
                    if (i % 4 == 0)
                        percent.Num();
                    ratio.Num(3);
                    ratio.Denom();
                    intDistrib.Add(i);
                    floatDistrib.Add(i * .5);
                }
                Stats.ReportThreadStats();
            });
            threads[t].Start();
        }
        foreach (Thread t in threads)
            t.Join();
        memory.Add(3 * 1024 * 1024);
        // (With one sample, pbrt's variance estimate is 0 / 0 and nothing is
        // reported.)
        for (int i = 0; i < 10; ++i)
            CHECK_RARE(1e-6, true);
        for (int i = 0; i < 1000; ++i)
            CHECK_RARE(.5, false);
        Stats.ReportThreadStats();

        StringWriter w = new();
        Stats.PrintStats(w);
        string s = w.ToString();
        string line(string title, string rest) => $"    {title,-42}{rest}\n";
        Assert.Contains("  Test\n", s);
        Assert.Contains(line("Things counted", $"{"",15}{1000,12}"), s);
        Assert.Contains(line("Bytes used", $"{"",18}{"3.00",9} MiB"), s);
        Assert.Contains(line("Hits", $"{250,12} / {1000,12} (25.00%)"), s);
        Assert.Contains(line("Per thing", $"{3000,12} / {1000,12} (3.00x)"), s);
        Assert.Contains(line("Int distribution", $"{"",22}499.500 avg [range 0 - 999]"), s);
        Assert.Contains(line("Float distribution", $"{"",22}249.750 avg [range 0.000000 - 499.500000]"), s);

        StringWriter rare = new();
        Assert.True(Stats.PrintCheckRare(rare));
        Assert.Contains("CHECK_RARE failed: true @ 1 failures", rare.ToString());
        Assert.DoesNotContain("false", rare.ToString());

        // Reported values are cleared from the threads.
        Stats.ClearStats();
        Stats.ReportThreadStats();
        w = new();
        Stats.PrintStats(w);
        Assert.DoesNotContain("Things counted", w.ToString());
    }
}

// The pixel statistics output path and crop bounds are process-wide.
[Collection("Options")]
public class PixelStatsTests
{
    private static readonly StatPixelCounter rays = new("Pixel/Rays");
    private static readonly StatPixelRatio hits = new("Pixel/Hits");

    [Fact]
    public void MergedPixelsUseTheCombinedDenominatorAndResetReportedSlots()
    {
        var saved = (Stats.pixelStatsEnabled, Stats.imageBounds, Stats.pixelStatsBaseName);
        DirectoryInfo dir = Directory.CreateTempSubdirectory("pbrt-pixel-stats");
        string prefix = Path.Combine(dir.FullName, "stats");
        try
        {
            Stats.StatsEnablePixelStats(new Bounds2i(new Point2i(5, 8), new Point2i(7, 9)), prefix);
            Point2i pixel = new(6, 8);
            StatsAccumulator totals = new();
            // Simulate independent worker slots without reading or flushing
            // any of the calling thread's accumulated renderer statistics.
            foreach ((int n, int d) in new[] { (1, 2), (5, 6) })
            {
                PixelStatsAccumulator worker = new();
                worker.ReportPixelMS(pixel, 0.5f);
                long[] slots = new long[Math.Max(rays.LongBase + 2, hits.LongBase + 4)];
                slots[rays.LongBase] = d;
                slots[hits.LongBase] = n;
                slots[hits.LongBase + 2] = d;
                rays.ReportPixel(pixel, 0, worker, slots);
                hits.ReportPixel(pixel, 0, worker, slots);
                totals.AccumulatePixelStats(worker);
                rays.Report(totals, slots, []);
                hits.Report(totals, slots, []);
                Assert.All(slots, value => Assert.Equal(0L, value));
            }

            totals.WritePixelImages();
            Point2i local = new(1, 0);
            Image counts = Image.Read(prefix + "-Pixel_Rays.exr").image;
            Assert.Equal(new Point2i(2, 1), counts.Resolution());
            Assert.Equal(0, counts.GetChannel(new Point2i(0, 0), 0));
            Assert.Equal(8, counts.GetChannel(local, 0));
            Assert.Equal(1, Image.Read(prefix + "-time.exr").image.GetChannel(local, 0));
            Image ratios = Image.Read(prefix + "-Pixel_Hits.exr").image;
            var channels = ratios.GetChannelDesc(["numerator", "denominator", "ratio"]);
            Assert.True((bool)channels);
            ImageChannelValues result = ratios.GetChannels(local, channels);
            Assert.Equal(6, result[0]);
            Assert.Equal(8, result[1]);
            Assert.Equal(0.75f, result[2]);
            StringWriter printed = new();
            totals.Print(printed);
            Assert.Contains($"{"Hits",-42}{6,12} / {8,12} (0.75x)", printed.ToString());
        }
        finally
        {
            (Stats.pixelStatsEnabled, Stats.imageBounds, Stats.pixelStatsBaseName) = saved;
            dir.Delete(recursive: true);
        }
    }
}
