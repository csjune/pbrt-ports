// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

using System.Globalization;
using System.IO.Compression;
using System.Numerics;
using System.Text;

namespace Pbrt.Tests;

[Collection("Options")]
public class CliInputTests
{
    [Fact]
    public void HexadecimalFloatArguments()
    {
        static bool Parse(string token, ref float v)
        {
            int i = 0;
            return ParseArg(["--value", token], ref i, "value", ref v, _ => { });
        }
        static bool ParseDouble(string token, ref double v)
        {
            int i = 0;
            return ParseArg(["--value=" + token], ref i, "value", ref v, _ => { });
        }

        float f = 0;
        double d = 0;
        Assert.True(Parse(" \t+0X.8P+1", ref f));
        Assert.Equal(1, f);
        Assert.True(ParseDouble("-0x0p99999999999999999999", ref d));
        Assert.True(double.IsNegative(d) && d == 0);
        Assert.True(Parse("0x1.000001p0", ref f));
        Assert.Equal(1, f);
        Assert.True(Parse("0x1.00000100000000000001p0", ref f));
        Assert.Equal(float.BitIncrement(1), f);
        Assert.True(ParseDouble("0x1.00000000000008000001p0", ref d));
        Assert.Equal(double.BitIncrement(1), d);
        Assert.True(Parse("0x1p-149", ref f));
        Assert.False(Parse("0x1.000001p-127", ref f));
        Assert.Equal(float.Epsilon, f);
        Assert.True(ParseDouble("0x1p-1074", ref d));
        Assert.False(ParseDouble("0x1.00000000000008p-1023", ref d));
        Assert.Equal(double.Epsilon, d);
        Assert.True(Parse("0x1.ffffffp-127", ref f));
        Assert.Equal(float.ScaleB(1, -126), f);
        Assert.False(Parse("0x1.fffffep-127", ref f));
        Assert.True(ParseDouble("0x1.fffffffffffff8p-1023", ref d));
        Assert.Equal(double.ScaleB(1, -1022), d);
        Assert.False(ParseDouble("0x1.fffffffffffffp-1023", ref d));
        Assert.False(Parse("0x1p128", ref f));
        Assert.False(ParseDouble("0x1p1024", ref d));
        Assert.True(ParseDouble("-0xA.8p+3suffix", ref d));
        Assert.Equal(-84, d);
    }

    [Fact]
    public void CsvUsesDestinationPrecisionAndCommitsOnlyOnSuccess()
    {
        int i = 0;
        float[] f = [0, 0];
        Assert.True(ParseArg(["--cropwindow=0x1p-2,0.75"], ref i, "cropwindow", f.AsSpan(), Assert.Fail));
        Assert.Equal([.25f, .75f], f);
        Assert.False(ParseArg(["--cropwindow=1,0x1p-2000"], ref i, "cropwindow", f.AsSpan(), _ => { }));
        Assert.Equal([.25f, .75f], f);
        Assert.True(ParseArg(["--cropwindow=0.50000002980232238770,0x1p-149"], ref i, "cropwindow",
                             f.AsSpan(), Assert.Fail));
        Assert.Equal([float.BitIncrement(.5f), float.Epsilon], f);
        double[] d = [1, 1];
        Assert.True(ParseArg(["--cropwindow=0.50000000000000005552,0x1p-1074"], ref i, "cropwindow",
                             d.AsSpan(), Assert.Fail));
        Assert.Equal([double.BitIncrement(.5), double.Epsilon], d);
        Assert.False(ParseArg(["--cropwindow=0,1e-310"], ref i, "cropwindow", d.AsSpan(), _ => { }));
        Assert.Equal([double.BitIncrement(.5), double.Epsilon], d);
    }

    [Fact]
    public void ExactAndInexactDecimalUnderflow()
    {
        // 2^-n = 5^n * 10^-n. The first normal has a quarter-step
        // threshold when rounding first with an unrestricted exponent.
        static string Decimal(BigInteger m, int n) =>
            (m * BigInteger.Pow(5, n)).ToString(CultureInfo.InvariantCulture) + "e-" + n;

        Assert.True(Atof(Decimal(1, 149), out float f));
        Assert.Equal(float.Epsilon, f);
        Assert.True(Atof(Decimal(1, 1074), out double d));
        Assert.Equal(double.Epsilon, d);
        Assert.False(Atof("1e-40", out f));
        Assert.False(Atof("1e-310", out d));
        Assert.True(Atof(Decimal((1 << 25) - 1, 151), out f));
        Assert.Equal(float.ScaleB(1, -126), f);
        Assert.False(Atof(Decimal((1 << 25) - 2, 151), out f));
        Assert.True(Atof(Decimal((1L << 54) - 1, 1076), out d));
        Assert.Equal(double.ScaleB(1, -1022), d);
        Assert.False(Atof(Decimal((1L << 54) - 2, 1076), out d));
    }

    [Fact]
    public void LongDecimalExponentAndSceneSyntax()
    {
        string digits = "5" + new string('0', 9999);
        Assert.True(Atof(digits + "e-10000", out Float half));
        Assert.Equal(.5f, half);
        Assert.False(Atof(digits + "e-100000", out Float _));
        Assert.True(StringToFloat(digits + "e-100000", out Float zero));
        Assert.Equal(0, zero);
        Assert.True(StringToFloatUtf8(Encoding.ASCII.GetBytes(digits + "e-10000"), out half));
        Assert.Equal(.5f, half);
        Assert.True(StringToFloatUtf8(Encoding.ASCII.GetBytes("-" + digits + "e-100000"), out zero));
        Assert.True(Float.IsNegative(zero) && zero == 0);
        Assert.False(StringToFloatUtf8("0x1.8p-1"u8, out _));
        Assert.True(StringToFloatUtf8("-0x1f"u8, out Float integer));
        Assert.Equal(-31, integer);
    }

    [Fact]
    public void UnixLinksResolveBeforeParentTraversal()
    {
        if (OperatingSystem.IsWindows())
            return;
        string dir = Directory.CreateTempSubdirectory("pbrt-links").FullName;
        try
        {
            string assets = Path.Combine(dir, "assets");
            Directory.CreateDirectory(Path.Combine(assets, "sub"));
            Directory.CreateSymbolicLink(Path.Combine(dir, "link Ω"), "assets/sub");
            File.WriteAllText(Path.Combine(dir, "part.pbrt"), "Shape \"wrong\"\n");
            File.WriteAllText(Path.Combine(assets, "part.pbrt"), "Include \"nested.pbrt\"\n");
            File.WriteAllText(Path.Combine(dir, "nested.pbrt"), "Shape \"right\"\n");
            using (var gzip = new GZipStream(File.Create(Path.Combine(assets, "shape.pbrt.gz")),
                                            CompressionLevel.Fastest))
                gzip.Write("Shape \"compressed\"\n"u8);
            File.CreateSymbolicLink(Path.Combine(dir, "alias"), "assets/shape.pbrt.gz");
            string entry = Path.Combine(dir, "entry.pbrt");
            File.WriteAllText(entry, """
                WorldBegin
                Include "link Ω/../part.pbrt"
                Import "link Ω/../part.pbrt"
                Include "alias"
                """);
            BasicScene scene = new();
            ParseFiles(new BasicSceneBuilder(scene), [entry]);
            Assert.Equal(["compressed", "right", "right"], scene.shapes.Select(s => s.name).Order());
            Assert.Equal("missing.pbrt", ResolveFilename("missing.pbrt"));

            // A nonexistent directory cannot be erased to find a namesake.
            string missing = Path.Combine(dir, "missing", "..", "part.pbrt");
            File.WriteAllText(entry, $"WorldBegin\nInclude \"{missing}\"\n");
            Assert.Throws<FatalErrorException>(() => ParseFiles(new BasicSceneBuilder(new BasicScene()), [entry]));
        }
        finally
        {
            SetSearchDirectory("");
            Directory.Delete(dir, true);
        }
    }
}
