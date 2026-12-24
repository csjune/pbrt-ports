using System.Runtime.InteropServices;
using Xunit;

namespace Pbrt.Tests;

// Util.Erf() and Util.Log1p() port glibc 2.39's fdlibm erff, erf and log1p,
// which .NET lacks. Check them against libm on Linux: Log1p matches bit for
// bit; Erf allows up to 2 ULPs on finite non-zero values because newer glibc
// releases (2.41+, e.g. Ubuntu 26.04) switched erf/erff to CORE-MATH correctly
// rounded implementations (<= 0.5 ULP vs fdlibm's ~1 ULP).
// (Linux only: other C libraries compute these differently.)
public partial class LibmTests
{
    [LibraryImport("libm.so.6", EntryPoint = "erf")]
    private static partial double erf(double x);

    [LibraryImport("libm.so.6", EntryPoint = "erff")]
    private static partial float erff(float x);

    [LibraryImport("libm.so.6", EntryPoint = "log1p")]
    private static partial double log1p(double x);

    // Values over many magnitudes, both signs, and the special cases.
    private static IEnumerable<double> Inputs()
    {
        double[] special = [0, -0.0, 1, -1, 1e-300, 5e-324, 0.84375, 1.25, 1 / 0.35, 6, 28,
                            double.PositiveInfinity, double.NegativeInfinity, double.NaN];
        foreach (double v in special)
            yield return v;
        RNG rng = new(1234);
        for (int i = 0; i < 200000; ++i)
        {
            double v = Math.Pow(10, -12 + 14 * rng.Uniform<double>());
            yield return (i & 1) != 0 ? -v : v;
        }
    }

    private static bool SameBits(double a, double b) =>
        BitConverter.DoubleToUInt64Bits(a) == BitConverter.DoubleToUInt64Bits(b) || (double.IsNaN(a) && double.IsNaN(b));

    private static bool WithinUlps(double a, double b, ulong maxUlps)
    {
        if (double.IsNaN(a) && double.IsNaN(b))
            return true;
        ulong ba = BitConverter.DoubleToUInt64Bits(a);
        ulong bb = BitConverter.DoubleToUInt64Bits(b);
        if (ba == bb)
            return true;
        if (!double.IsFinite(a) || !double.IsFinite(b) || a == 0 || b == 0 || (ba >> 63) != (bb >> 63))
            return false;
        return (ba > bb ? ba - bb : bb - ba) <= maxUlps;
    }

    private static bool WithinUlps(float a, float b, uint maxUlps)
    {
        if (float.IsNaN(a) && float.IsNaN(b))
            return true;
        uint ba = BitConverter.SingleToUInt32Bits(a);
        uint bb = BitConverter.SingleToUInt32Bits(b);
        if (ba == bb)
            return true;
        if (!float.IsFinite(a) || !float.IsFinite(b) || a == 0 || b == 0 || (ba >> 31) != (bb >> 31))
            return false;
        return (ba > bb ? ba - bb : bb - ba) <= maxUlps;
    }

    [Fact]
    public void ErfDouble()
    {
        if (!OperatingSystem.IsLinux())
            return;
        foreach (double x in Inputs())
            Assert.True(WithinUlps(erf(x), Util.Erf(x), 2), $"erf({x:R}): {erf(x):R} vs {Util.Erf(x):R}");
    }

    [Fact]
    public void ErfFloat()
    {
        if (!OperatingSystem.IsLinux())
            return;
        foreach (double d in Inputs())
        {
            float x = (float)d;
            float e = erff(x), r = Util.Erf(x);
            Assert.True(WithinUlps(e, r, 2), $"erff({x:R}): {e:R} vs {r:R}");
        }
    }

    [Fact]
    public void Log1pDouble()
    {
        if (!OperatingSystem.IsLinux())
            return;
        bool exactBits = RuntimeInformation.ProcessArchitecture == Architecture.X64;
        foreach (double x in Inputs())
        {
            // log1p is defined for x >= -1; also cover x close to -1.
            double y = x < -1 ? -1 + 1 / -x : x;
            bool ok = exactBits ? SameBits(log1p(y), Util.Log1p(y)) : WithinUlps(log1p(y), Util.Log1p(y), 1);
            Assert.True(ok, $"log1p({y:R}): {log1p(y):R} vs {Util.Log1p(y):R}");
        }
    }
}
