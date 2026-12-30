// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/bsdfs_test.cpp (the tests disabled with #if 0 there
// are left out). .NET has no std::lgamma, so LGamma() below uses a Lanczos
// approximation; it only feeds the chi^2 test's p-value. The tabulated
// chi^2 frequencies are computed with ParallelFor over the theta rows to
// keep the tests' running time reasonable; the result doesn't depend on
// the order.

namespace Pbrt.Tests;

public class BsdfsTests
{
    [Fact]
    public void HairResidualLobe()
    {
        // v4 CPU. Remapping a sample in the residual lobe amplifies small CDF errors.
        HairBxDF hair = new(0, 1.55f, new SampledSpectrum(.2f), .25f, .3f, 2);
        Vector3f wo = new(.6f, 0, .8f);
        const TransportMode mode = TransportMode.Radiance;
        var bs = hair.Sample_f(wo, .999f, new Point2f(.375f, .625f), mode);
        Assert.True(bs.HasValue);
        var sample = bs.Value;
#if PBRT_FLOAT_AS_DOUBLE
        const Float z = .275721101047, f = .000682247732, pdf = .000287403765;
#else
        const Float z = .275287867f, f = .000680743775f, pdf = .000286320021f;
#endif
        Assert.InRange(Math.Abs(sample.wi.z - z), 0, 3e-6f);
        Assert.InRange(Math.Abs(sample.f[0] - f), 0, 1e-4f * f);
        Assert.InRange(Math.Abs(sample.pdf - pdf), 0, 1e-4f * pdf);
        var combined = hair.f_and_pdf(wo, sample.wi, mode, out Float combinedPDF);
        Assert.Equal(combined[0], sample.f[0]);
        Assert.Equal(combined[0], hair.f(wo, sample.wi, mode)[0]);
        Assert.Equal(combinedPDF, hair.PDF(wo, sample.wi, mode));
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [Fact]
    public void GlassTransmissionProbability()
    {
        // v4 CPU Path, both interfaces. One ULP in T can move beta across 1.
        Assert.Equal(0.9519403577f, 1 - FrDielectric(0.546302021f, 1.33f));
        Assert.Equal(0.8862789273f, 1 - FrDielectric(-0.715714335f, 1.33f));
        Assert.Equal(0.9034377337f, 1 - FrDielectric(0.401260883f, 1.33f));
        Assert.Equal(0.8202488422f, 1 - FrDielectric(-0.693808079f, 1.33f));
    }

    [Fact]
    public void TransmittedDirection()
    {
        // Second interface of a glass sphere, from the CPU Path trace.
        Normal3f n = new(0.0299567487f, -0.487955332f, 0.872354448f);
        Vector3f du = new(2.45273113f, 0.15057905f, 0);
        BSDF bsdf = new(n, du, new DiffuseBxDF(new SampledSpectrum(1f)));
        var wi = bsdf.LocalToRender(new Vector3f(0.233173952f, 0.967709959f, 0.0957479477f));
        Assert.Equal(new Vector3f(0.183874846f, 0.8101670742f, 0.556614399f), wi);
        Assert.Equal(0.095748f, AbsDot(wi, n));
    }

    // The reference RNG hashes FP32 direction bytes. Check both the
    // independent MIS estimate and the density of a successful walk.
    [Theory]
    [InlineData(1, .0699736401f)]
    [InlineData(10, .0802446231f)]
    public void CoatedConductorWalk(int depth, float expected)
    {
        var coat = new CoatedConductorBxDF(
            new DielectricBxDF(1.5f, new TrowbridgeReitzDistribution(.27f, .54f)),
            new ConductorBxDF(new TrowbridgeReitzDistribution(.32f, .48f),
                              new SampledSpectrum(.2f), new SampledSpectrum(3f)),
            .3f, new SampledSpectrum(.65f), .25f, depth, 3);
        Vector3f wo = new(.36f, .48f, .8f), wi = new(-.48f, .36f, .8f);
        const TransportMode mode = TransportMode.Radiance;
        var f = coat.f_and_pdf(wo, wi, mode, out Float pdf);
        Assert.InRange(Math.Abs(f[0] - expected), 0, 2e-6f);
        Assert.InRange(Math.Abs(pdf - .314245194f), 0, 2e-6f);
        var bs = coat.Sample_f(wo, .825f, new Point2f(.25f, .5f), mode);
        Assert.Equal(depth == 10, bs.HasValue);
        if (!bs.HasValue) return;
        Assert.True(bs.Value.pdfIsProportional);
        Assert.InRange(Math.Abs(bs.Value.wi.x - .713370562f), 0, 2e-5f);
        Assert.InRange(Math.Abs(bs.Value.wi.y + .222642660f), 0, 2e-5f);
        Assert.InRange(Math.Abs(bs.Value.wi.z - .664478719f), 0, 2e-5f);
        Assert.InRange(Math.Abs(bs.Value.f[0] - 3.40434813f), 0, 2e-5f);
        Assert.InRange(Math.Abs(bs.Value.pdf - 2.57429481f), 0, 2e-5f);
    }

    [Fact]
    public void LayeredSeedDirection()
    {
        // FP32 direction recorded at the v4 CPU LayeredBxDF::Sample_f seed.
        Normal3f n = new(.743116915f, -.394654036f, -.540393829f);
        Vector3f du = new(1.98374748f, 3.73531294f, 0);
        Vector3f wo = new(-.214084089f, .21823664f, -.952124357f);
        BSDF bsdf = new(n, du, new DiffuseBxDF(new SampledSpectrum(1f)));
        Assert.Equal(new Vector3f(0.09232832491f, -0.9586190581f, 0.2693046629f), bsdf.RenderToLocal(wo));
    }
#endif

    [Fact]
    public void GgxPolarBasisOrientation()
    {
        TrowbridgeReitzDistribution d = new(1, 1);
        Point2f u = new(.25f, 0);
        const Float cutoff = .99999f;
        foreach (int sign in new[] { -1, 1 })
        {
            Assert.Equal(Normalize(new Vector3f(.5f, 0, FMath.Sqrt((Float).75f))),
                         d.Sample_wm(new Vector3f(0, 0, sign), u));
            foreach (Float z in new[] { NextFloatDown(cutoff), cutoff, NextFloatUp(cutoff) })
            {
                Vector3f wo = new Vector3f(FMath.Sqrt(1 - z * z), 0, z) * sign;
                Assert.Equal(z, FMath.Abs(Normalize(wo).z));
                Vector3f wm = d.Sample_wm(wo, u);
                // The ordinary branch starts along +Y, the polar branch along +X.
                Assert.Equal(z < cutoff, wm.y > wm.x);
                Assert.True(Dot(wo, wm) * wo.z > 0);
            }
        }
    }

    [Fact]
    public void GgxPolarCoatingSamples()
    {
        static float Bf(uint bits) => BitConverter.UInt32BitsToSingle(bits);
        static void Check(Float alpha, Vector3f wo, Float uc, Point2f u, Float expectedZ)
        {
            TrowbridgeReitzDistribution d = new(alpha, alpha);
            Vector3f wm = d.Sample_wm(wo, u);
            Assert.True(Dot(wo, wm) * wo.z > 0);
            Assert.Equal(expectedZ, wm.z);
            Assert.Equal(wm, d.Sample_wm(-wo, u));
            // Total internal reflection would leave the incident hemisphere.
            DielectricBxDFCore glass = new(1.5f, d);
            Assert.Null(glass.Sample_f(wo, uc, u));
        }

        // v4 coating interface inputs from explosion and zero-day, promoted in FP64.
#if PBRT_FLOAT_AS_DOUBLE
        Float explosion = BitsToFloat(0x3fc948d07ec3edd7UL), zeroDay = BitsToFloat(0x3fe0b4f7d85e397dUL);
#else
        Float explosion = Bf(0x3e4a13c8), zeroDay = Bf(0x3f059e14);
#endif
        Check(Bf(0x3d0186e3), new(Bf(0xbdee8023), Bf(0xbcbaceff), Bf(0xbf7e30ee)),
              Bf(0x3f7a7a4c), new(Bf(0x3f7fffa2), Bf(0x3f0c1d61)), explosion);
        Check(Bf(0x3c23d70a), new(Bf(0x3eb8d17b), Bf(0xbc0d79ef), Bf(0xbf6ebab1)),
              Bf(0x3f215cdf), new(Bf(0x3f7fffac), Bf(0x3f7d3539)), zeroDay);
    }

    [Fact]
    public void GgxPolarVisibleNormalsAndDensity()
    {
        TrowbridgeReitzDistribution d = new(.25f, .5f);
        DielectricBxDFCore glass = new(1.5f, d);
        const TransportMode mode = TransportMode.Radiance;
        foreach (int sign in new[] { -1, 1 })
        {
            Vector3f wo = Normalize(new Vector3f(1f / 64, 1f / 512, 1)) * sign;
            for (int i = 0; i < 64; ++i)
            {
                Vector3f m = d.Sample_wm(wo, new Point2f(NextFloatDown((Float)1), i / 64f));
                Assert.True(Dot(wo, m) * wo.z > 0);
            }
            foreach (Float uc in new Float[] { 0, .9f })
            {
                var bs = glass.Sample_f(wo, uc, new Point2f(.25f, .125f), mode);
                Assert.True(bs.HasValue);
                Assert.Equal(uc == 0, SameHemisphere(wo, bs.Value.wi));
                Float pdf = glass.PDF(wo, bs.Value.wi, mode);
                Assert.True(pdf > 0 && Float.IsFinite(pdf));
                Assert.InRange(FMath.Abs(bs.Value.pdf - pdf), 0, 128 * MachineEpsilon * pdf);
            }
        }
    }

    [Fact]
    public void GgxVisibleNormalsAndTransmission()
    {
        // Reference Sample_wm on the back of an anisotropic interface.
        Vector3f wo = new(.36f, .48f, -.8f);
        Point2f u = new(4629f / 65536, 26775f / 65536);
        TrowbridgeReitzDistribution d = new(.27f, .54f);
        Vector3f m = d.Sample_wm(wo, u);
        Assert.InRange(Math.Abs(m.x + .07372541f), 0, 1e-6f);
        Assert.InRange(Math.Abs(m.y + .03786539f), 0, 1e-6f);
        Assert.InRange(Math.Abs(m.z - .9965595f), 0, 1e-6f);
        Assert.InRange(Math.Abs(d.PDF(wo, m) - 1.9407133f), 0, 2e-5f);

        DielectricBxDFCore glass = new(1.33f, d);
        const TransportMode mode = TransportMode.Radiance;
        var bs = glass.Sample_f(wo, .85f, u, mode);
        Assert.True(bs.HasValue);
        Assert.InRange(Math.Abs(bs.Value.wi.z - .6421208f), 0, 1e-6f);
        Assert.InRange(Math.Abs(bs.Value.f[0] - 18.866604f), 0, 2e-4f);
        Assert.InRange(Math.Abs(bs.Value.pdf - 7.328756f), 0, 1e-4f);
        var f = glass.f_and_pdf(wo, bs.Value.wi, mode, out Float pdf);
        Assert.Equal(glass.f(wo, bs.Value.wi, mode)[0], f[0]);
        Assert.Equal(glass.PDF(wo, bs.Value.wi, mode), pdf);
        const BxDFReflTransFlags only = BxDFReflTransFlags.Transmission;
        var t = glass.Sample_f(wo, .85f, u, mode, only);
        Assert.True(t.HasValue);
        Assert.True(glass.TrySampleDirectionPdf(wo, .85f, u, mode, only, out var wi, out pdf));
        Assert.Equal(t.Value.wi, wi);
        Assert.Equal(t.Value.pdf, pdf);
    }

    [Fact]
    public void SmoothDielectricOrder()
    {
        // Inverting before squaring can also change the roulette decision.
        const Float eta = 1.33f;
        DielectricBxDFCore glass = new(eta, default);
        foreach (Float z in new Float[] { .8f, -.8f })
        {
            Vector3f wo = new(.36f, .48f, z);
            Assert.True(Refract(wo, new Normal3f(0, 0, 1), eta, out Float etap, out var wi));
            var bs = glass.Sample_f(wo, .85f, default);
            Assert.True(bs.HasValue);
            Assert.Equal(wi, bs.Value.wi);
            Float t = 1 - FrDielectric(z, eta);
            Assert.Equal(t / AbsCosTheta(wi) / Sqr(etap), bs.Value.f[0]);
        }
    }

    /* The null hypothesis will be rejected when the associated
       p-value is below the significance level specified here. */
    private const double CHI2_SLEVEL = 0.01;

    /* Resolution of the frequency table discretization. The azimuthal
       resolution is twice this value. */
    private const int CHI2_THETA_RES = 80;
    private const int CHI2_PHI_RES = 2 * CHI2_THETA_RES;

    /* Number of MC samples to compute the observed frequency table */
    private const int CHI2_SAMPLECOUNT = 1000000;

    /* Minimum expected bin frequency. The chi^2 test does not
       work reliably when the expected frequency in a cell is
       low (e.g. less than 5), because normality assumptions
       break down in this case. Therefore, the implementation
       will merge such low-frequency cells when they fall below
       the threshold specified here. */
    private const int CHI2_MINFREQ = 5;

    /* Each provided BSDF will be tested for a few different
       incident directions. The value specified here determines
       how many tests will be executed per BSDF */
    private const int CHI2_RUNS = 5;

    // log(Gamma(x)) (Lanczos approximation, g = 7, n = 9)
    private static double LGamma(double x)
    {
        if (x < 0.5)
            return Math.Log(Math.PI / Math.Abs(Math.Sin(Math.PI * x))) - LGamma(1 - x);
        double[] c =
        [
            0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
            -176.61502916214059, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6,
            1.5056327351493116e-7
        ];
        x -= 1;
        double a = c[0];
        double t = x + 7.5;
        for (int i = 1; i < 9; ++i)
            a += c[i] / (x + i);
        return 0.5 * Math.Log(2 * Math.PI) + (x + 0.5) * Math.Log(t) - t + Math.Log(a);
    }

    /// Regularized lower incomplete gamma function (based on code from Cephes)
    private static double RLGamma(double a, double x)
    {
        const double epsilon = 0.000000000000001;
        const double big = 4503599627370496.0;
        const double bigInv = 2.22044604925031308085e-16;
        if (a < 0 || x < 0)
            throw new ArgumentException("LLGamma: invalid arguments range!");

        if (x == 0)
            return 0.0f;

        double ax = (a * Math.Log(x)) - x - LGamma(a);
        if (ax < -709.78271289338399)
            return a < x ? 1.0 : 0.0;

        if (x <= 1 || x <= a)
        {
            double r2 = a;
            double c2 = 1;
            double ans2 = 1;

            do
            {
                r2 = r2 + 1;
                c2 = c2 * x / r2;
                ans2 += c2;
            } while ((c2 / ans2) > epsilon);

            return Math.Exp(ax) * ans2 / a;
        }

        int c = 0;
        double y = 1 - a;
        double z = x + y + 1;
        double p3 = 1;
        double q3 = x;
        double p2 = x + 1;
        double q2 = z * x;
        double ans = p2 / q2;
        double error;

        do
        {
            c++;
            y += 1;
            z += 2;
            double yc = y * c;
            double p = (p2 * z) - (p3 * yc);
            double q = (q2 * z) - (q3 * yc);

            if (q != 0)
            {
                double nextans = p / q;
                error = Math.Abs((ans - nextans) / nextans);
                ans = nextans;
            }
            else
            {
                // zero div, skip
                error = 1;
            }

            // shift
            p3 = p2;
            p2 = p;
            q3 = q2;
            q2 = q;

            // normalize fraction when the numerator becomes large
            if (Math.Abs(p) > big)
            {
                p3 *= bigInv;
                p2 *= bigInv;
                q3 *= bigInv;
                q2 *= bigInv;
            }
        } while (error > epsilon);

        return 1.0 - (Math.Exp(ax) * ans);
    }

    /// Chi^2 distribution cumulative distribution function
    private static double Chi2CDF(double x, int dof)
    {
        if (dof < 1 || x < 0)
            return 0.0;
        else if (dof == 2)
            return 1.0 - Math.Exp(-0.5 * x);
        else
            return (Float)RLGamma(0.5 * dof, 0.5 * x);
    }

    /// Adaptive Simpson integration over an 1D interval
    private static Float AdaptiveSimpson(Func<Float, Float> f, Float x0, Float x1, Float eps = 1e-6f, int depth = 6)
    {
        /* Define an recursive function for integration over subintervals */
        Float Integrate(Float a, Float b, Float c, Float fa, Float fb, Float fc, Float I, Float eps, int depth)
        {
            /* Evaluate the function at two intermediate points */
            Float d = 0.5f * (a + b), e = 0.5f * (b + c), fd = f(d), fe = f(e);

            /* Simpson integration over each subinterval */
            Float h = c - a, I0 = (Float)(1.0 / 12.0) * h * (fa + 4 * fd + fb),
                  I1 = (Float)(1.0 / 12.0) * h * (fb + 4 * fe + fc), Ip = I0 + I1;

            /* Stopping criterion from J.N. Lyness (1969)
              "Notes on the adaptive Simpson quadrature routine" */
            if (depth <= 0 || FMath.Abs(Ip - I) < 15 * eps)
            {
                // Richardson extrapolation
                return Ip + (Float)(1.0 / 15.0) * (Ip - I);
            }

            return Integrate(a, d, b, fa, fd, fb, I0, .5f * eps, depth - 1) +
                   Integrate(b, e, c, fb, fe, fc, I1, .5f * eps, depth - 1);
        }

        Float a = x0, b = 0.5f * (x0 + x1), c = x1;
        Float fa = f(a), fb = f(b), fc = f(c);
        Float I = (c - a) * (Float)(1.0 / 6.0) * (fa + 4 * fb + fc);
        return Integrate(a, b, c, fa, fb, fc, I, eps, depth);
    }

    /// Nested adaptive Simpson integration over a 2D rectangle
    private static Float AdaptiveSimpson2D(Func<Float, Float, Float> f, Float x0, Float y0, Float x1, Float y1,
                                           Float eps = 1e-6f, int depth = 6)
    {
        /* Lambda function that integrates over the X axis */
        Float Integrate(Float y) => AdaptiveSimpson(x => f(x, y), x0, x1, eps, depth);
        Float value = AdaptiveSimpson(Integrate, y0, y1, eps, depth);
        return value;
    }

    /// Generate a histogram of the BSDF density function via MC sampling
    private static void FrequencyTable(in BSDF bsdf, Vector3f wo, ref RNG rng, int sampleCount, int thetaRes,
                                       int phiRes, Float[] target)
    {
        Array.Clear(target);

        Float factorTheta = thetaRes / Pi, factorPhi = phiRes / (2 * Pi);

        for (int i = 0; i < sampleCount; ++i)
        {
            Float u = rng.Uniform<Float>();
            Float s0 = rng.Uniform<Float>();
            Float s1 = rng.Uniform<Float>();
            BSDFSample? obs = bsdf.Sample_f(wo, u, new Point2f(s0, s1));

            if (obs is not { } bs || bs.IsSpecular())
                continue;

            Vector3f wiL = bsdf.RenderToLocal(bs.wi);

            Point2f coords = new(SafeACos(wiL.z) * factorTheta, FMath.Atan2(wiL.y, wiL.x) * factorPhi);

            if (coords.y < 0)
                coords.y += 2 * Pi * factorPhi;

            int thetaBin = Math.Min(Math.Max(0, (int)FMath.Floor(coords.x)), thetaRes - 1);
            int phiBin = Math.Min(Math.Max(0, (int)FMath.Floor(coords.y)), phiRes - 1);

            target[thetaBin * phiRes + phiBin] += 1;
        }
    }

    // Numerically integrate the probability density function over rectangles in
    // spherical coordinates.
    private static void IntegrateFrequencyTable(BSDF bsdf, Vector3f wo, int sampleCount, int thetaRes, int phiRes,
                                                Float[] target)
    {
        Array.Clear(target);

        Float factorTheta = Pi / thetaRes, factorPhi = (2 * Pi) / phiRes;

        ParallelFor(0, thetaRes, (long il) =>
        {
            int i = (int)il;
            for (int j = 0; j < phiRes; ++j)
            {
                target[i * phiRes + j] =
                    sampleCount *
                    AdaptiveSimpson2D((theta, phi) =>
                    {
                        Float cosTheta = FMath.Cos(theta), sinTheta = FMath.Sin(theta);
                        Float cosPhi = FMath.Cos(phi), sinPhi = FMath.Sin(phi);
                        Vector3f wiL = new(sinTheta * cosPhi, sinTheta * sinPhi, cosTheta);
                        return bsdf.PDF(wo, bsdf.LocalToRender(wiL)) * sinTheta;
                    }, i * factorTheta, j * factorPhi, (i + 1) * factorTheta, (j + 1) * factorPhi);
            }
        });
    }

    /// Run A Chi^2 test based on the given frequency tables
    private static (bool, string) Chi2Test(Float[] frequencies, Float[] expFrequencies, int thetaRes, int phiRes,
                                           int sampleCount, Float minExpFrequency, Float significanceLevel,
                                           int numTests)
    {
        /* Sort all cells by their expected frequencies */
        (Float expFrequency, int index)[] cells = new (Float, int)[thetaRes * phiRes];
        for (int i = 0; i < cells.Length; ++i)
            cells[i] = (expFrequencies[i], i);
        Array.Sort(cells, (a, b) => a.expFrequency.CompareTo(b.expFrequency));

        /* Compute the Chi^2 statistic and pool cells as necessary */
        Float pooledFrequencies = 0, pooledExpFrequencies = 0, chsq = 0;
        int pooledCells = 0, dof = 0;

        foreach (var c in cells)
        {
            if (expFrequencies[c.index] == 0)
            {
                if (frequencies[c.index] > sampleCount * 1e-5f)
                {
                    /* Uh oh: samples in a c that should be completely empty
                       according to the probability density function. Ordinarily,
                       even a single sample requires immediate rejection of the null
                       hypothesis. But due to finite-precision computations and
                       rounding
                       errors, this can occasionally happen without there being an
                       actual bug. Therefore, the criterion here is a bit more
                       lenient. */
                    return (false, $"Encountered {frequencies[c.index]} samples in a c with expected " +
                                   "frequency 0. Rejecting the null hypothesis!");
                }
            }
            else if (expFrequencies[c.index] < minExpFrequency)
            {
                /* Pool cells with low expected frequencies */
                pooledFrequencies += frequencies[c.index];
                pooledExpFrequencies += expFrequencies[c.index];
                pooledCells++;
            }
            else if (pooledExpFrequencies > 0 && pooledExpFrequencies < minExpFrequency)
            {
                /* Keep on pooling cells until a sufficiently high
                   expected frequency is achieved. */
                pooledFrequencies += frequencies[c.index];
                pooledExpFrequencies += expFrequencies[c.index];
                pooledCells++;
            }
            else
            {
                Float diff = frequencies[c.index] - expFrequencies[c.index];
                chsq += (diff * diff) / expFrequencies[c.index];
                ++dof;
            }
        }

        if (pooledExpFrequencies > 0 || pooledFrequencies > 0)
        {
            Float diff = pooledFrequencies - pooledExpFrequencies;
            chsq += (diff * diff) / pooledExpFrequencies;
            ++dof;
        }

        /* All parameters are assumed to be known, so there is no
           additional DF reduction due to model parameters */
        dof -= 1;

        if (dof <= 0)
            return (false, $"The number of degrees of freedom {dof} is too low!");

        /* Probability of obtaining a test statistic at least
           as extreme as the one observed under the assumption
           that the distributions match */
        Float pval = 1 - (Float)Chi2CDF(chsq, dof);

        /* Apply the Sidak correction term, since we'll be conducting multiple
           independent
           hypothesis tests. This accounts for the fact that the probability of a
           failure
           increases quickly when several hypothesis tests are run in sequence. */
        Float alpha = 1.0f - FMath.Pow(1.0f - significanceLevel, 1.0f / numTests);

        if (pval < alpha || !Float.IsFinite(pval))
            return (false, $"Rejected the null hypothesis (p-value = {pval}, significance level = {alpha}");
        else
            return (true, "");
    }

    // A SurfaceInteraction on a disk, as pbrt's tests make one.
    private static SurfaceInteraction DiskInteraction()
    {
        Transform t = RotateX(-90);
        Transform tInv = Inverse(t);
        bool reverseOrientation = false;
        Disk disk = new(t, tInv, reverseOrientation, 0f, 1f, 0, 360f);
        Point3f origin = new(0.1f, 1, 0);  // offset slightly so we don't hit center of disk
        Vector3f direction = new(0, -1, 0);
        Ray r = new(origin, direction);
        ShapeIntersection? si = disk.Intersect(r);
        Assert.True(si.HasValue);
        return si!.Value.intr;
    }

    private static void TestBSDF(Func<SurfaceInteraction, BSDF> createBSDF, string description)
    {
        const int thetaRes = CHI2_THETA_RES;
        const int phiRes = CHI2_PHI_RES;
        const int sampleCount = CHI2_SAMPLECOUNT;
        Float[] frequencies = new Float[thetaRes * phiRes];
        Float[] expFrequencies = new Float[thetaRes * phiRes];
        RNG rng = new();

        // Create BSDF, which requires creating a Shape, casting a Ray that
        // hits the shape to get a SurfaceInteraction object.
        BSDF bsdf = createBSDF(DiskInteraction());

        for (int k = 0; k < CHI2_RUNS; ++k)
        {
            /* Randomly pick an outgoing direction on the hemisphere */
            Float s0 = rng.Uniform<Float>();
            Float s1 = rng.Uniform<Float>();
            Vector3f woL = SampleCosineHemisphere(new Point2f(s0, s1));
            Vector3f wo = bsdf.LocalToRender(woL);

            FrequencyTable(bsdf, wo, ref rng, sampleCount, thetaRes, phiRes, frequencies);

            IntegrateFrequencyTable(bsdf, wo, sampleCount, thetaRes, phiRes, expFrequencies);

            var (ok, message) = Chi2Test(frequencies, expFrequencies, thetaRes, phiRes, sampleCount, CHI2_MINFREQ,
                                         (Float)CHI2_SLEVEL, CHI2_RUNS);
            Assert.True(ok, $"{description}: {message}, iteration {k}");
        }
    }

    private static BSDF CreateLambertian(SurfaceInteraction si)
    {
        SampledSpectrum Kd = new(1f);
        return new BSDF(si.shading.n, si.shading.dpdu, new DiffuseBxDF(Kd));
    }

    [Fact]
    public void BSDFSampling_Lambertian() => TestBSDF(CreateLambertian, "Lambertian");

    private static BSDF CreateConductorMicrofacet(SurfaceInteraction si, float eta, float k, float roughx, float roughy)
    {
        Float alphax = TrowbridgeReitzDistribution.RoughnessToAlpha(roughx);
        Float alphay = TrowbridgeReitzDistribution.RoughnessToAlpha(roughy);
        TrowbridgeReitzDistribution distrib = new(alphax, alphay);
        return new BSDF(si.shading.n, si.shading.dpdu,
                        new ConductorBxDF(distrib, new SampledSpectrum(eta), new SampledSpectrum(k)));
    }

    private static BSDF CreateDielectricMicrofacet(SurfaceInteraction si, float ior, float roughx, float roughy)
    {
        Float alphax = TrowbridgeReitzDistribution.RoughnessToAlpha(roughx);
        Float alphay = TrowbridgeReitzDistribution.RoughnessToAlpha(roughy);
        TrowbridgeReitzDistribution distrib = new(alphax, alphay);
        return new BSDF(si.shading.n, si.shading.dpdu, new DielectricBxDF(ior, distrib));
    }

    [Fact]
    public void BSDFSampling_TRCondIso() =>
        TestBSDF(si => CreateConductorMicrofacet(si, 2f, 4f, 0.5f, 0.5f), "TRCondIso");

    [Fact]
    public void BSDFSampling_TRCondAniso() =>
        TestBSDF(si => CreateConductorMicrofacet(si, 2f, 4f, 0.3f, 0.15f), "TRCondAniso");

    [Fact]
    public void BSDFSampling_TRDielIso() => TestBSDF(si => CreateDielectricMicrofacet(si, 1.5f, 0.5f, 0.5f), "TRDielIso");

    [Fact]
    public void BSDFSampling_TRDielAniso() =>
        TestBSDF(si => CreateDielectricMicrofacet(si, 1.5f, 0.3f, 0.15f), "TRDielAniso");

    [Fact]
    public void BSDFSampling_TRDielIsoInv() =>
        TestBSDF(si => CreateDielectricMicrofacet(si, 1 / 1.5f, 0.5f, 0.5f), "TRDielIsoInv");

    [Fact]
    public void BSDFSampling_TRDielAnisoInv() =>
        TestBSDF(si => CreateDielectricMicrofacet(si, 1 / 1.5f, 0.3f, 0.15f), "TRDielAnisoInv");

    ///////////////////////////////////////////////////////////////////////////
    // Energy Conservation Tests

    private static void TestEnergyConservation(Func<SurfaceInteraction, BSDF> createBSDF, string description)
    {
        RNG rng = new();

        // Create BSDF, which requires creating a Shape, casting a Ray that
        // hits the shape to get a SurfaceInteraction object.
        SurfaceInteraction si = DiskInteraction();
        BSDF bsdf = createBSDF(si);

        for (int i = 0; i < 10; ++i)
        {
            Float uo0 = rng.Uniform<Float>();
            Float uo1 = rng.Uniform<Float>();
            Vector3f woL = SampleUniformHemisphere(new Point2f(uo0, uo1));
            Vector3f wo = bsdf.LocalToRender(woL);

            const int nSamples = 16384;
            SampledSpectrum Lo = new(0f);
            for (int j = 0; j < nSamples; ++j)
            {
                Float u = rng.Uniform<Float>();
                Float ui0 = rng.Uniform<Float>();
                Float ui1 = rng.Uniform<Float>();
                BSDFSample? obs = bsdf.Sample_f(wo, u, new Point2f(ui0, ui1));
                if (obs is { } bs)
                    Lo += bs.f * AbsDot(bs.wi, si.n) / bs.pdf;
            }
            Lo /= nSamples;

            Assert.True(Lo.MaxComponentValue() < 1.01, $"{description}: Lo = {Lo}, wo = {wo}");
        }
    }

    [Fact]
    public void BSDFEnergyConservation_LambertianReflection() =>
        TestEnergyConservation(si => new BSDF(si.shading.n, si.shading.dpdu, new DiffuseBxDF(new SampledSpectrum(1f))),
                               "LambertianReflection");

    // Hair Tests

    [Fact]
    public void Hair_WhiteFurnace()
    {
        RNG rng = new();
        Float s0 = rng.Uniform<Float>();
        Float s1 = rng.Uniform<Float>();
        Vector3f wo = SampleUniformSphere(new Point2f(s0, s1));
        for (Float beta_m = .1f; beta_m < 1; beta_m += .2f)
        {
            for (Float beta_n = .1f; beta_n < 1; beta_n += .2f)
            {
                // Estimate reflected uniform incident radiance from hair
                Float ySum = 0;

                // More samples for the smooth case, since we're sampling blindly.
                int count = (beta_m < .5 || beta_n < .5) ? 100000 : 20000;

                for (int i = 0; i < count; ++i)
                {
                    SampledWavelengths lambda = SampledWavelengths.SampleVisible(RadicalInverse(0, (ulong)i));

                    Float h = (Float)Math.Clamp(-1 + 2.0 * RadicalInverse(1, (ulong)i), -.999999, .999999);
                    SampledSpectrum sigma_a = new(0f);
                    HairBxDF hair = new(h, 1.55f, sigma_a, beta_m, beta_n, 0f);
                    Vector3f wi = SampleUniformSphere(new Point2f(RadicalInverse(2, (ulong)i), RadicalInverse(3, (ulong)i)));

                    SampledSpectrum f = hair.f(wo, wi, TransportMode.Radiance) * AbsCosTheta(wi);
                    ySum += f.y(lambda);
                }

                Float avg = ySum / (count * UniformSpherePDF());
                Assert.True(avg >= .95 && avg <= 1.05, $"{avg}");
            }
        }
    }

    [Fact]
    public void Hair_HOnTheEdge()
    {
        Vector3f wo = new(0.54986966f, 0.03359017f, 0.83457476f), wi = new(-0.37383357f, -0.91920084f, 0.12376696f);
        Float h = -1, beta_m = .1f, beta_n = .1f;
        SampledSpectrum sigma_a = new(0f);
        HairBxDF hair = new(h, 1.55f, sigma_a, beta_m, beta_n, 0f);

        SampledSpectrum f = hair.f(wo, wi, TransportMode.Radiance);
        Assert.False(f.HasNaNs());
    }

    [Fact]
    public void Hair_WhiteFurnaceSampled()
    {
        RNG rng = new();
        Float s0 = rng.Uniform<Float>();
        Float s1 = rng.Uniform<Float>();
        Vector3f wo = SampleUniformSphere(new Point2f(s0, s1));
        for (Float beta_m = .1f; beta_m < 1; beta_m += .2f)
        {
            for (Float beta_n = .1f; beta_n < 1; beta_n += .2f)
            {
                Float ySum = 0;

                int count = 10000;
                for (int i = 0; i < count; ++i)
                {
                    SampledWavelengths lambda = SampledWavelengths.SampleVisible(RadicalInverse(0, (ulong)i));
                    Float h = (Float)Math.Clamp(-1 + 2.0 * RadicalInverse(1, (ulong)i), -.999999, .999999);

                    SampledSpectrum sigma_a = new(0f);
                    HairBxDF hair = new(h, 1.55f, sigma_a, beta_m, beta_n, 0f);

                    Float uc = RadicalInverse(2, (ulong)i);
                    Point2f u = new(RadicalInverse(3, (ulong)i), RadicalInverse(4, (ulong)i));

                    BSDFSample? obs = hair.Sample_f(wo, uc, u, TransportMode.Radiance, BxDFReflTransFlags.All);
                    if (obs is { } bs)
                    {
                        SampledSpectrum f = bs.f * AbsCosTheta(bs.wi) / bs.pdf;
                        ySum += f.y(lambda);
                    }
                }

                Float avg = ySum / count;
                Assert.True(avg >= .99 && avg <= 1.01, $"{avg}");
            }
        }
    }

    [Fact]
    public void Hair_SamplingWeights()
    {
        for (Float beta_m = .1f; beta_m < 1; beta_m += .2f)
            for (Float beta_n = .4f; beta_n < 1; beta_n += .2f)
            {
                int count = 10000;
                for (int i = 0; i < count; ++i)
                {
                    Float h = (Float)Math.Clamp(-1 + 2.0 * RadicalInverse(0, (ulong)i), -.999999, .999999);

                    // Check _HairBxDF::Sample\_f()_ sample weight
                    SampledSpectrum sigma_a = new(0f);
                    HairBxDF hair = new(h, 1.55f, sigma_a, beta_m, beta_n, 0f);

                    Vector3f wo = SampleUniformSphere(new Point2f(RadicalInverse(1, (ulong)i), RadicalInverse(2, (ulong)i)));
                    Float uc = RadicalInverse(3, (ulong)i);
                    Point2f u = new(RadicalInverse(4, (ulong)i), RadicalInverse(5, (ulong)i));
                    BSDFSample? obs = hair.Sample_f(wo, uc, u, TransportMode.Radiance, BxDFReflTransFlags.All);
                    if (obs is { } bs)
                    {
                        Float sum = 0;
                        int ny = 20;
                        foreach (Float ul in Stratified1D(ny))
                        {
                            SampledWavelengths lambda = SampledWavelengths.SampleVisible(ul);
                            sum += bs.f.y(lambda) * AbsCosTheta(bs.wi) / bs.pdf;
                        }

                        // Verify that hair BSDF sample weight is close to 1 for
                        // _wi_
                        Float avg = sum / ny;
                        Assert.True(avg > 0.99);
                        Assert.True(avg < 1.01);
                    }
                }
            }
    }

    [Fact]
    public void Hair_SamplingConsistency()
    {
        RNG rng = new();
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
        for (Float beta_m = .2f; beta_m < 1; beta_m += .2f)
            for (Float beta_n = .4f; beta_n < 1; beta_n += .2f)
            {
                // Declare variables for hair sampling test
                const int count = 64 * 1024;
                SampledSpectrum sigma_a = new(.25f);
                Float s0 = rng.Uniform<Float>();
                Float s1 = rng.Uniform<Float>();
                Vector3f wo = SampleUniformSphere(new Point2f(s0, s1));
                static SampledSpectrum Li(Vector3f w) => new(w.z * w.z);
                SampledSpectrum fImportance = new(0f), fUniform = new(0f);
                for (int i = 0; i < count; ++i)
                {
                    // Compute estimates of scattered radiance for hair sampling
                    // test
                    Float h = -1 + 2 * rng.Uniform<Float>();
                    HairBxDF hair = new(h, 1.55f, sigma_a, beta_m, beta_n, 0f);
                    Float uc = rng.Uniform<Float>();
                    Float u0 = rng.Uniform<Float>();
                    Float u1 = rng.Uniform<Float>();
                    Point2f u = new(u0, u1);
                    BSDFSample? obs = hair.Sample_f(wo, uc, u, TransportMode.Radiance, BxDFReflTransFlags.All);
                    if (obs is { } bs)
                        fImportance += bs.f * Li(bs.wi) * AbsCosTheta(bs.wi) / (count * bs.pdf);
                    Vector3f wi = SampleUniformSphere(u);
                    fUniform += hair.f(wo, wi, TransportMode.Radiance) * Li(wi) * AbsCosTheta(wi) /
                                (count * UniformSpherePDF());
                }
                // Verify consistency of estimated hair reflected radiance values
                Float err = FMath.Abs(fImportance.y(lambda) - fUniform.y(lambda)) / fUniform.y(lambda);
                Assert.True(err < 0.05);
            }
    }

    // v4 hashes the bytes of wo and wi. The same input coordinates produce
    // different random walks for float and double builds of the reference.
    [Theory]
    [InlineData(0, 0, 1, 0.0479467884f, 0.059314681376953539)]
    [InlineData(0, .65f, 1, 0.0655945987f, 0.12328394590133167)]
    [InlineData(0, .65f, 3, 0.0773590878f, 0.10745575757335642)]
    [InlineData(.27f, .65f, 3, 0.0908382013f, 0.10630103035122478)]
    public void LayeredCombinedEvaluationUsesReferenceStreams(float alpha, float albedo, int samples,
                                                              float reference32, double reference64)
    {
        double expected = typeof(Float) == typeof(double) ? reference64 : reference32;
        // Even deterministic entrance refractions advance the BSDF walk's RNG.
        CoatedDiffuseBxDF coat = new(new DielectricBxDF(1.5f, new TrowbridgeReitzDistribution(alpha, 2 * alpha)),
                                     new DiffuseBxDF(new SampledSpectrum(.7f)), .3f,
                                     new SampledSpectrum(albedo), .25f, 10, samples);
        Vector3f wo = new(.36f, .48f, .8f), wi = new(-.48f, .36f, .8f);
        const TransportMode mode = TransportMode.Radiance;
        SampledSpectrum value = coat.f_and_pdf(wo, wi, mode, out Float pdf);
        SampledSpectrum separate = coat.f(wo, wi, mode);
        Assert.InRange(Math.Abs(separate[0] - expected), 0, 2e-6);
        for (int i = 0; i < NSpectrumSamples; ++i)
            Assert.Equal(separate[i], value[i]);
        Assert.Equal(coat.PDF(wo, wi, mode), pdf);
    }

    [Fact]
    public void CoatedDiffuseMISConsistency()
    {
        RNG rng = new(1337);
        TrowbridgeReitzDistribution distrib = new(0.25f, 0.25f);
        CoatedDiffuseBxDF bxdf = new(new DielectricBxDF(2.0f, distrib),
                                     new DiffuseBxDF(new SampledSpectrum(0.8f)), 0.01f,
                                     new SampledSpectrum(0f), 0f, 10, 1);

        Vector3f wo = Normalize(new Vector3f(0.3f, 0.2f, 0.9f));
        const int nSamples = 100000;
        double estSample = 0.0;
        double estEval = 0.0;
        for (int i = 0; i < nSamples; ++i)
        {
            Float uc = rng.Uniform<Float>();
            Float u0 = rng.Uniform<Float>();
            Float u1 = rng.Uniform<Float>();
            BSDFSample? obs = bxdf.Sample_f(wo, uc, new Point2f(u0, u1),
                                            TransportMode.Radiance, BxDFReflTransFlags.All);
            if (obs is { } bs && bs.pdf > 0)
                estSample += bs.f[0] * AbsCosTheta(bs.wi) / bs.pdf;

            Float v0 = rng.Uniform<Float>();
            Float v1 = rng.Uniform<Float>();
            Vector3f wi = SampleCosineHemisphere(new Point2f(v0, v1));
            Float pdf = CosineHemispherePDF(AbsCosTheta(wi));
            estEval += bxdf.f(wo, wi, TransportMode.Radiance)[0] * AbsCosTheta(wi) / pdf;
        }
        estSample /= nSamples;
        estEval /= nSamples;
        Assert.True(Math.Abs(estEval - estSample) <= 0.02 * estSample,
                    $"estEval={estEval}, estSample={estSample}");
    }

#if !PBRT_FLOAT_AS_DOUBLE
    // First rough-conductor sphere hits from fog_surface and smooth sphere wo
    // normalization from homogeneous. A one-ULP change in the outgoing ray
    // direction reseeds downstream medium transmittance.
    [Fact]
    public void RoughConductorBounce()
    {
        Float alpha = TrowbridgeReitzDistribution.RoughnessToAlpha(0.004f);
        TrowbridgeReitzDistribution tr = new(alpha, alpha);
        (Vector3f wo, Point2f u, Vector3f wm, Vector3f wi)[] cases =
        [
            (new(0.0748259351f, -0.539746225f, 0.838495791f),
             new(0.536929667f, 0.768321812f),
             new(0.0181211028f, -0.07131203264f, 0.997289479f),
             new(-0.04307525232f, 0.414797664f, 0.9088936448f)),
            (new(0.154942557f, -0.385954171f, 0.909413159f),
             new(0.703384399f, 0.435094833f),
             new(-0.094617486f, 0.0008144681924f, 0.99551332f),
             new(-0.3234294951f, 0.387404501f, 0.8633139729f)),
            (new(-0.169227242f, -0.979860902f, 0.105994344f),
             new(0.220560879f, 0.349122852f),
             new(-0.01868326217f, -0.001992953941f, 0.999823511f),
             new(0.1650761962f, 0.979418099f, 0.1161467731f)),
            (new(-0.0236604866f, -0.710722804f, 0.703074217f),
             new(0.306129426f, 0.700215697f),
             new(-0.01497731265f, -0.04516741633f, 0.998867095f),
             new(0.001651817933f, 0.644350767f, 0.764728189f)),
        ];
        foreach (var c in cases)
        {
            Vector3f wm = tr.Sample_wm(c.wo, c.u);
            Assert.Equal(c.wm.x, wm.x);
            Assert.Equal(c.wm.y, wm.y);
            Assert.Equal(c.wm.z, wm.z);
            Vector3f wi = Reflect(c.wo, wm);
            Assert.Equal(c.wi.x, wi.x);
            Assert.Equal(c.wi.y, wi.y);
            Assert.Equal(c.wi.z, wi.z);
        }

        Transform xf = Translate(new Vector3f(0.5f, 0.8f, 0.3f));
        (Vector3f input, Vector3f expected)[] woCases =
        [
            (new(-0.155754045f, 0.189785764f, -0.969392538f),
             new(-0.15575406f, 0.189785793f, -0.969392657f)),
            (new(-0.928766847f, 0.235937655f, 0.285876602f),
             new(-0.928766966f, 0.235937685f, 0.285876632f)),
        ];
        foreach (var c in woCases)
        {
            SurfaceInteraction si = new(new Point3fi(new Point3f(0, 0, 1)), new Point2f(0, 0),
                                        c.input, new Vector3f(1, 0, 0), new Vector3f(0, 1, 0),
                                        new Normal3f(0, 0, 0), new Normal3f(0, 0, 0), 0f, false);
            SurfaceInteraction world = xf.Apply(in si);
            Assert.Equal(c.expected.x, world.wo.x);
            Assert.Equal(c.expected.y, world.wo.y);
            Assert.Equal(c.expected.z, world.wo.z);
        }
    }

    [Fact]
    public void CoatingDielectricConductorExactBits()
    {
        static float Bf(uint h) => BitConverter.UInt32BitsToSingle(h);
        static uint Fb(float f) => BitConverter.SingleToUInt32Bits(f);

        // 1. CoatedDiffuseBxDF BSDF.f / BSDF.PDF / BSDF.f_and_pdf T/N order
        Vector3f ns = new(Bf(0x3f3e3ce9u), Bf(0xbeca1018u), Bf(0xbf0a5740u));
        Vector3f dpdu = new(Bf(0x3ffdeb70u), Bf(0x406f0f5eu), 0f);
        Vector3f wo = new(Bf(0x3f206ad1u), Bf(0xbe5de59du), Bf(0xbf3fa330u));
        Vector3f wi = new(Bf(0x3f2e692bu), Bf(0x3d06cba9u), Bf(0xbf3b349au));
        float cdAlpha = TrowbridgeReitzDistribution.RoughnessToAlpha(0.16f);
        TrowbridgeReitzDistribution cdTr = new(cdAlpha, cdAlpha);
        CoatedDiffuseBxDF cd = new(new DielectricBxDF(1.5f, cdTr),
                                   new DiffuseBxDF(new SampledSpectrum(0.5f)),
                                   0.6f, new SampledSpectrum(0.8f), 0f, 10, 1);
        BSDF bsdf = new(new Normal3f(ns), dpdu, cd);
        Assert.Equal(0x3d4bcaa7u, Fb(bsdf.f(wo, wi)[0]));
        Assert.Equal(0x3edfb099u, Fb(bsdf.PDF(wo, wi)));
        SampledSpectrum fp = bsdf.f_and_pdf(wo, wi, out float fpPdf);
        Assert.Equal(0x3d4bcaa7u, Fb(fp[0]));
        Assert.Equal(0x3edfb099u, Fb(fpPdf));

        // 2. Rough DielectricBxDF.Sample_f CPU dotWoWm (transmission & reflection)
        TrowbridgeReitzDistribution dTr = new(0.1f, 0.1f);
        DielectricBxDF diel = new(1.5f, dTr);
        Vector3f dwo = new(Bf(0xbf3c6bbeu), Bf(0xbe206654u), Bf(0x3f28994eu));
        Point2f du = new(Bf(0x3dd5a1a4u), Bf(0x3f525fedu));
        BSDFSample bsT = diel.Sample_f(dwo, Bf(0x3e6ade90u), du, TransportMode.Radiance,
                                       BxDFReflTransFlags.All)!.Value;
        Assert.Equal(0x4263c1ebu, Fb(bsT.f[0]));
        Assert.Equal(0x42db1ea5u, Fb(bsT.pdf));
        Assert.Equal(0x3f01c24bu, Fb(bsT.wi.x));
        Assert.Equal(0x3dea6406u, Fb(bsT.wi.y));
        Assert.Equal(0xbf5ab959u, Fb(bsT.wi.z));

        BSDFSample bsR = diel.Sample_f(dwo, 0.01f, du, TransportMode.Radiance,
                                       BxDFReflTransFlags.All)!.Value;
        Assert.Equal(0x3f17df7fu, Fb(bsR.f[0]));
        Assert.Equal(0x3edb64e6u, Fb(bsR.pdf));
        Assert.Equal(0x3f2ea7f6u, Fb(bsR.wi.x));
        Assert.Equal(0x3dfca468u, Fb(bsR.wi.y));
        Assert.Equal(0x3f387b9cu, Fb(bsR.wi.z));

        // 3. ConductorBxDF.PDF exact order
        TrowbridgeReitzDistribution cTr = new(0.004f, 0.004f);
        ConductorBxDF cond = new(cTr, new SampledSpectrum(1f), new SampledSpectrum(1f));
        Vector3f cwo = new(-0.119135745f, -0.950510204f, 0.28694433f);
        Vector3f cwi = new(0.296195149f, -0.338735878f, 0.893043399f);
        Assert.Equal(0x377729fdu, Fb(cond.PDF(cwo, cwi, TransportMode.Radiance, BxDFReflTransFlags.All)));
    }
#endif

    [Fact]
    public void DielectricBxDF_UnitEtaFlagsAndEtapPrecision()
    {
        TrowbridgeReitzDistribution rough = new((Float)0.2, (Float)0.2);
        DielectricBxDF unitEta = new(1, rough);
        Assert.Equal(BxDFFlags.SpecularTransmission, unitEta.Flags());
        InlineBxDF inlineUnit = InlineBxDF.CreateDielectric(1, rough);
        Assert.Equal(BxDFFlags.SpecularTransmission, inlineUnit.Flags());

        Float eta = (Float)1.5000001234567;
        DielectricBxDF bxdf = new(eta, rough);
        Vector3f wo = Normalize(new Vector3f((Float)0.2, (Float)0.3, (Float)0.9));
        Vector3f wi = Normalize(new Vector3f(-(Float)0.1, -(Float)0.2, -(Float)0.95));
        SampledSpectrum f = bxdf.f(wo, wi, TransportMode.Radiance);
        Float pdf = bxdf.PDF(wo, wi, TransportMode.Radiance);
        Assert.True(Float.IsFinite(f[0]) && Float.IsFinite(f[1]) && Float.IsFinite(f[2]) && Float.IsFinite(f[3]));
        Assert.True(Float.IsFinite(pdf));
        Assert.True(pdf > 0);
    }
}
