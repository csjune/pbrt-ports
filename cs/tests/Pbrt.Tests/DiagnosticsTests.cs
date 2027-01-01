// SPDX-License-Identifier: Apache-2.0

using System.Globalization;

namespace Pbrt.Tests;

[Collection("Options")]
public class DiagnosticsTests
{
    // Compare one scalar or vector field numerically, independent of the
    // precision, separators and the order of the other diagnostic fields.
    private static void Numbers(string text, string field, params Float[] expected)
    {
        string label = $" {field}:";
        int start = text.IndexOf(label, StringComparison.Ordinal);
        Assert.True(start >= 0, $"Missing {field} in {text}");
        string tail = text[(start + label.Length)..].TrimStart();
        string values = tail[0] == '[' ? tail[1..tail.IndexOf(']')] : tail.Split(' ', 2)[0];
        var actual = values.Split([' ', ','], StringSplitOptions.RemoveEmptyEntries)
                           .Select(s => Float.Parse(s, CultureInfo.InvariantCulture)).ToArray();
        Assert.Equal(expected, actual);
    }

    [Fact]
    public void MajorantReportsSegmentConsumptionAndVoxelTraversal()
    {
        RayMajorantIterator uniform = new HomogeneousMajorantIterator(.25f, 2.5f, new SampledSpectrum(.75f));
        string initial = uniform.ToString();
        Assert.Contains(nameof(HomogeneousMajorantIterator), initial);
        Assert.Contains("called: false", initial);
        var segment = uniform.Next();
        Assert.True(segment.HasValue);
        Assert.Equal(.25f, segment.Value.tMin);
        Assert.Equal(2.5f, segment.Value.tMax);
        Assert.Equal(new SampledSpectrum(.75f), segment.Value.sigma_maj);
        Numbers(initial, "tMin", segment.Value.tMin);
        Numbers(initial, "tMax", segment.Value.tMax);
        Numbers(initial, "sigma_maj", .75f, .75f, .75f, .75f);
        Assert.Contains("called: true", uniform.ToString());
        Assert.Null(uniform.Next());

        MajorantGrid grid = new(new Bounds3f(default, new Point3f(1, 1, 1)), new Point3i(2, 1, 1));
        grid.Set(0, 0, 0, 2);
        grid.Set(1, 0, 0, 3);
        Ray ray = new(new Point3f(.75f, .25f, .25f), new Vector3f(-1, .125f, .125f));
        RayMajorantIterator cells = new DDAMajorantIterator(ray, 0, .75f, grid, new SampledSpectrum(.5f));
        Numbers(cells.ToString(), "step", -1, 1, 1);
        Numbers(cells.ToString(), "voxel", 1, 0, 0);
        var first = cells.Next();
        Assert.True(first.HasValue);
        Assert.Equal(.25f, first.Value.tMax);
        Assert.Equal(1.5f, first.Value.sigma_maj[0]);
        Numbers(cells.ToString(), "voxel", 0, 0, 0);
        var second = cells.Next();
        Assert.True(second.HasValue);
        Assert.Equal(first.Value.tMax, second.Value.tMin);
        Assert.Equal(1, second.Value.sigma_maj[0]);
        Assert.Null(cells.Next());
    }

    [Fact]
    public void MediumReportsTheInsideAndItsPhase()
    {
        HomogeneousMedium fog = new(new ConstantSpectrum(.25f), new ConstantSpectrum(.75f), 2,
                                    new ConstantSpectrum(0), 0, -.375f);
        MediumInterface boundary = new(fog, null);
        Assert.True(boundary.IsMediumTransition());
        Assert.Same(fog, boundary.inside);
        Assert.Null(boundary.outside);
        var properties = fog.SamplePoint(default, SampledWavelengths.SampleVisible(.5f));
        Assert.Equal(new SampledSpectrum(.5f), properties.sigma_a);
        Assert.Equal(new SampledSpectrum(1.5f), properties.sigma_s);
        var phase = Assert.IsType<HGPhaseFunction>(properties.phase);
        Assert.Equal(-.375f, phase.G);
        string description = boundary.ToString();
        Assert.Contains($"inside: {fog}", description);
        Assert.Contains("outside: (nullptr)", description);
        Assert.Contains($"phase: {phase}", description);
        Numbers(phase.ToString(), "g", phase.G);
    }

    [Fact]
    public void ScatteringReportsLobesAndTransportMode()
    {
        Assert.Equal(nameof(TransportMode.Radiance), Util.ToString(TransportMode.Radiance));
        Assert.Equal(nameof(TransportMode.Importance), Util.ToString(Flip(TransportMode.Radiance)));
        Assert.Equal("Unset", Util.ToString(BxDFReflTransFlags.Unset));
        Assert.Equal("Unset", Util.ToString(BxDFFlags.Unset));
        string both = Util.ToString(BxDFReflTransFlags.All);
        Assert.Contains("Reflection", both);
        Assert.Contains("Transmission", both);

        DiffuseTransmissionBxDF sheet = new(new SampledSpectrum(.25f), new SampledSpectrum(.5f));
        Assert.Equal(BxDFFlags.DiffuseReflection | BxDFFlags.DiffuseTransmission, sheet.Flags());
        string flags = Util.ToString(sheet.Flags());
        Assert.Contains("Reflection", flags);
        Assert.Contains("Transmission", flags);
        Assert.Contains("Diffuse", flags);
        Assert.DoesNotContain("Specular", flags);
        Numbers(sheet.ToString(), "R", .25f, .25f, .25f, .25f);
        Numbers(sheet.ToString(), "T", .5f, .5f, .5f, .5f);

        TrowbridgeReitzDistribution roughness = new(.125f, .375f);
        DielectricBxDF glass = new(1.5f, roughness);
        ThinDielectricBxDF thin = new(1.5f);
        Assert.True(IsGlossy(glass.Flags()));
        Assert.True(IsSpecular(thin.Flags()));
        Assert.Contains("Glossy", Util.ToString(glass.Flags()));
        Assert.Contains("Specular", Util.ToString(thin.Flags()));
        Numbers(glass.ToString(), "alpha_x", .125f);
        Numbers(glass.ToString(), "alpha_y", .375f);
        Numbers(thin.ToString(), "eta", 1.5f);

        ConductorBxDF metal = new(roughness, new SampledSpectrum(.75f), new SampledSpectrum(2.5f));
        Assert.Equal(BxDFFlags.GlossyReflection, metal.Flags());
        Assert.DoesNotContain("Transmission", Util.ToString(metal.Flags()));
        Numbers(metal.ToString(), "eta", .75f, .75f, .75f, .75f);
        Numbers(metal.ToString(), "k", 2.5f, 2.5f, 2.5f, 2.5f);
    }

    [Fact]
    public void FiltersWithEqualSupportReportDistinctKernels()
    {
        Vector2f radius = new(.75f, 1.25f);
        GaussianFilter gaussian = new(radius, .375f);
        MitchellFilter mitchell = new(radius, .125f, .25f);
        LanczosSincFilter sinc = new(radius, 2.5f);
        Filter[] filters = [new BoxFilter(radius), new TriangleFilter(radius), gaussian, mitchell, sinc];
        foreach (var filter in filters)
        {
            Assert.Equal(radius, filter.Radius());
            string info = filter.ToString()!;
            Assert.Contains(filter.GetType().Name, info);
            Numbers(info, "radius", radius.x, radius.y);
        }
        Numbers(gaussian.ToString(), "sigma", .375f);
        Numbers(mitchell.ToString(), "b", .125f);
        Numbers(mitchell.ToString(), "c", .25f);
        Numbers(sinc.ToString(), "tau", 2.5f);
    }

    [Fact]
    public void TextureReportsCornerOrderAndMappedDerivatives()
    {
        UVMapping uv = new(2, -3, .125f, .75f);
        FloatBilerpTexture corners = new(uv, 1, 3, 5, 7);
        FloatConstantTexture other = new(9), fraction = new(.25f);
        FloatMixTexture mix = new(corners, other, fraction);
        FloatScaledTexture tree = new(mix, fraction);
        TextureEvalContext ctx = new() { uv = new Point2f(.4375f, .25f), dudx = .125f, dvdy = -.25f };
        var coord = uv.Map(ctx);
        Assert.Equal(new Point2f(1, 0), coord.st);
        Assert.Equal(.25f, coord.dsdx);
        Assert.Equal(.75f, coord.dtdy);
        Numbers(coord.ToString(), "dsdx", coord.dsdx);
        Numbers(coord.ToString(), "dtdy", coord.dtdy);
        Assert.Equal(5, corners.Evaluate(ctx));
        Assert.Equal(6, mix.Evaluate(ctx));
        Assert.Equal(1.5f, tree.Evaluate(ctx));
        string description = tree.ToString();
        Assert.Contains($"tex1: {corners}", description);
        Assert.Contains($"tex2: {other}", description);
        Assert.Contains($"amount: {fraction}", description);
        Numbers(description, "su", 2);
        Numbers(description, "sv", -3);
        Numbers(description, "du", .125f);
        Numbers(description, "dv", .75f);
        Numbers(description, "v00", 1);
        Numbers(description, "v01", 3);
        Numbers(description, "v10", 5);
        Numbers(description, "v11", 7);
    }

    [Fact]
    public void SamplerStateTracksDimensionsAndRestarts()
    {
        StratifiedSampler stratified = new(2, 4, false, 17);
        PaddedSobolSampler padded = new(8, RandomizeStrategy.FastOwen, 17);
        PMJ02BNSampler pmj = new(16, 17);
        Point2i pixel = new(7, 11);
        foreach (Sampler sampler in new Sampler[] { stratified, padded, pmj })
        {
            sampler.StartPixelSample(pixel, 5, 4);
            string initial = sampler.ToString()!;
            Numbers(initial, "pixel", pixel.x, pixel.y);
            Numbers(initial, "sampleIndex", 5);
            Numbers(initial, "dimension", 4);
            var xy = sampler.Get2D();
            Numbers(sampler.ToString()!, "dimension", 6);
            sampler.StartPixelSample(pixel, 5, 4);
            Assert.Equal(initial, sampler.ToString());
            Assert.Equal(xy, sampler.Get2D());
        }
        Numbers(stratified.ToString(), "xPixelSamples", 2);
        Numbers(stratified.ToString(), "yPixelSamples", 4);
        Assert.Contains("jitter: false", stratified.ToString());
        Numbers(padded.ToString(), "samplesPerPixel", padded.SamplesPerPixel());
        Numbers(padded.ToString(), "seed", 17);
        Numbers(pmj.ToString(), "samplesPerPixel", pmj.SamplesPerPixel());

        IndependentSampler random = new(8, 17);
        random.StartPixelSample(pixel, 5, 4);
        string start = random.ToString();
        Float first = random.Get1D();
        Assert.NotEqual(start, random.ToString());
        random.StartPixelSample(pixel, 5, 4);
        Assert.Equal(start, random.ToString());
        Assert.Equal(first, random.Get1D());
    }

    [Fact]
    public void ShapesReportEffectiveClipAndOrientation()
    {
        var reflected = Scale(-1, 1, 1);
        Sphere cap = new(reflected, reflected, false, 2, -4, .75f, 90);
        Disk annulus = new(reflected, reflected, true, .5f, 3, 1.25f, 180);
        Cylinder side = new(reflected, reflected, false, 2, 3, -1, 90);
        Assert.True(reflected.SwapsHandedness());
        Assert.Equal(-2, cap.Bounds().pMin.z);
        Assert.Equal(.75f, cap.Bounds().pMax.z);
        Assert.Equal(-1, side.Bounds().pMin.z);
        Assert.Equal(3, side.Bounds().pMax.z);
        Assert.Equal(Radians(180) * .5f * (9 - Sqr(1.25f)), annulus.Area());
        string sphere = cap.ToString(), disk = annulus.ToString(), cylinder = side.ToString();
        Assert.Contains("transformSwapsHandedness: true", sphere);
        Assert.Contains("reverseOrientation: false", sphere);
        Assert.Contains("reverseOrientation: true", disk);
        Numbers(sphere, "radius", 2);
        Numbers(sphere, "zMin", cap.Bounds().pMin.z);
        Numbers(sphere, "zMax", cap.Bounds().pMax.z);
        Numbers(sphere, "phiMax", Radians(90));
        Numbers(disk, "height", .5f);
        Numbers(disk, "radius", 3);
        Numbers(disk, "innerRadius", 1.25f);
        Numbers(disk, "phiMax", Radians(180));
        Numbers(cylinder, "zMin", side.Bounds().pMin.z);
        Numbers(cylinder, "zMax", side.Bounds().pMax.z);
    }

    [Fact]
    public void LightsReportEmitterTypeAndConeAngles()
    {
        ConstantSpectrum one = new(1);
        Transform identity = new();
        PointLight point = new(identity, default, one, 1.25f);
        DistantLight sun = new(identity, one, 2.5f);
        UniformInfiniteLight sky = new(identity, one, 1);
        SpotLight spot = new(identity, default, one, 1, 45, 30);
        Assert.Equal(LightType.DeltaPosition, point.Type());
        Assert.Equal(LightType.DeltaDirection, sun.Type());
        Assert.Equal(LightType.Infinite, sky.Type());
        foreach (Light light in new Light[] { point, sun, sky, spot })
        {
            string info = light.ToString()!;
            Assert.Contains(light.GetType().Name, info);
            Assert.Contains($"type: {light.Type()}", info);
        }
        Numbers(point.ToString(), "scale", 1.25f);
        Numbers(sun.ToString(), "scale", 2.5f);
        Numbers(spot.ToString(), "cosFalloffStart", FMath.Cos(Radians(30)));
        Numbers(spot.ToString(), "cosFalloffEnd", FMath.Cos(Radians(45)));
        var bound = spot.Bounds();
        Assert.True(bound.HasValue);
        Assert.Equal(FMath.Cos(Radians(30)), bound.Value.cosTheta_o);
        Assert.InRange(FMath.Abs(bound.Value.cosTheta_e - FMath.Cos(Radians(15))), 0, 8 * MachineEpsilon);
        Numbers(bound.Value.ToString(), "cosTheta_o", bound.Value.cosTheta_o);
        Numbers(bound.Value.ToString(), "cosTheta_e", bound.Value.cosTheta_e);
    }

    [Fact]
    public void SpectrumReportsSelectedWavelengthsAndHeroProbability()
    {
        var wavelengths = SampledWavelengths.SampleUniform(.375f, 400, 416);
        Float[] expected = [406, 410, 414, 402];
        for (int i = 0; i < expected.Length; ++i)
            Assert.Equal(expected[i], wavelengths[i]);
        Numbers(wavelengths.ToString(), "lambda", expected);
        Numbers(wavelengths.ToString(), "pdf", .0625f, .0625f, .0625f, .0625f);
        wavelengths.TerminateSecondary();
        Assert.True(wavelengths.SecondaryTerminated());
        Assert.Equal(.015625f, wavelengths.PDF()[0]);
        Numbers(wavelengths.ToString(), "pdf", .015625f, 0, 0, 0);

        var dense = DenselySampledSpectrum.SampleFunction(lambda => (lambda - 405) / 4, 406, 408);
        var values = dense.Sample(wavelengths);
        Assert.Equal(.25f, values[0]);
        Assert.Equal(0, values[1]);
        string info = dense.ToString();
        Numbers(info, "lambda_min", 406);
        Numbers(info, "lambda_max", 408);
        Numbers(info, "values", .25f, .5f, .75f);
        Numbers(new BlackbodySpectrum(6500).ToString(), "T", 6500);
        ConstantSpectrum flat = new(.625f);
        Numbers(flat.ToString(), "c", flat.Value);
    }
}
