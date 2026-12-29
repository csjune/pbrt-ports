// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

// The camera is inside a closed diffuse unit sphere. The central lights
// supply irradiance pi, giving direct reflected radiance 0.5. Alternatively
// the sphere itself emits 0.5. With reflectance 0.5 the series sums to one.
[Collection("Options")]
public class AnalyticTestScenes
{
    public enum Lighting { OnePoint, FourPoints, Emissive }
    public enum Method { Path, PathOrtho, VolPath, VolPathOrtho, SimplePath, BDPT, MLT }

    private static readonly Point2i Resolution = new(10, 10);
    private const int Spp = 16 * 16;

    // Integrators clone the prototypes. Share their immutable sampling
    // tables across cases without constructing them during test discovery.
    private static readonly Dictionary<string, Lazy<Sampler>> Samplers = new()
    {
        ["Halton"] = new(() => new HaltonSampler(Spp, Resolution)),
        ["PaddedSobol"] = new(() => new PaddedSobolSampler(Spp, RandomizeStrategy.PermuteDigits)),
        ["ZSobol"] = new(() => new ZSobolSampler(Spp, new Point2i(16, 16), RandomizeStrategy.PermuteDigits)),
        ["Sobol"] = new(() => new SobolSampler(Spp, Resolution, RandomizeStrategy.None)),
        ["SobolXor"] = new(() => new SobolSampler(Spp, Resolution, RandomizeStrategy.PermuteDigits)),
        ["SobolOwen"] = new(() => new SobolSampler(Spp, Resolution, RandomizeStrategy.Owen)),
        ["Independent"] = new(() => new IndependentSampler(Spp)),
        ["Stratified"] = new(() => new StratifiedSampler(16, 16, true)),
        ["PMJ02bn"] = new(() => new PMJ02BNSampler(Spp))
    };

    public static TheoryData<Lighting, Method, string> Cases
    {
        get
        {
            TheoryData<Lighting, Method, string> cases = new();
            foreach (Lighting lighting in Enum.GetValues<Lighting>())
            foreach (Method method in Enum.GetValues<Method>())
            {
                if (method == Method.MLT)
                    cases.Add(lighting, method, "MLT");
                else
                    foreach (string sampler in Samplers.Keys)
                        cases.Add(lighting, method, sampler);
            }
            return cases;
        }
    }

    private static Integrator Create(Lighting lighting, Method method, string samplerName, string filename)
    {
        Transform id = new();
        Sphere sphere = new(id, id, true, 1, -1, 1, 360);
        DiffuseMaterial material = new(new SpectrumConstantTexture(new ConstantSpectrum(.5f)), null, null);
        ConstantSpectrum white = new(1);
        Float photometric = SpectrumToPhotometric(white);
        List<Light> lights = [];
        Light? area = null;
        if (lighting == Lighting.Emissive)
        {
            area = new DiffuseAreaLight(id, default, white, .5f / photometric, sphere, null, new Image(), null, false);
            lights.Add(area);
        }
        else
        {
            int count = lighting == Lighting.OnePoint ? 1 : 4;
            for (int i = 0; i < count; ++i)
                lights.Add(new PointLight(id, default, white, Pi / (count * photometric)));
        }
        BVHAggregate bvh = new([new GeometricPrimitive(sphere, material, area, default, null)]);

        FilmBaseParameters fp = new(Resolution, new Bounds2i(default, Resolution), new BoxFilter(new Vector2f(.5f, .5f)),
                                    1, PixelSensor.CreateDefault(), filename);
        CameraBaseParameters settings = new()
        {
            cameraTransform = new CameraTransform(new AnimatedTransform(id, 0, id, 1)),
            film = new RGBFilm(fp, RGBColorSpace.sRGB)
        };
        Float extent = (Float).1;
        Camera camera = method is Method.PathOrtho or Method.VolPathOrtho
            ? new OrthographicCamera(settings, new Bounds2f(new(-extent, -extent), new(extent, extent)), 0, 10)
            : new PerspectiveCamera(settings, 45, new Bounds2f(new(-1, -1), new(1, 1)), 0, 10);
        if (method == Method.MLT)
            return new MLTIntegrator(camera, bvh, lights, 8, 100000, 1000, 1024, (Float).01, (Float).3, false);

        Sampler sampler = Samplers[samplerName].Value;
        return method switch
        {
            Method.Path or Method.PathOrtho => new PathIntegrator(8, camera, sampler, bvh, lights),
            Method.VolPath or Method.VolPathOrtho => new VolPathIntegrator(8, camera, sampler, bvh, lights),
            Method.SimplePath => new SimplePathIntegrator(8, true, true, camera, sampler, bvh, lights),
            Method.BDPT => new BDPTIntegrator(camera, sampler, bvh, lights, 6, false, false),
            _ => throw new ArgumentOutOfRangeException(nameof(method))
        };
    }

    [Theory]
    [MemberData(nameof(Cases))]
    public void RadianceMatches(Lighting lighting, Method method, string sampler)
    {
        string filename = ImageTests.InTestDir($"analytic-{Guid.NewGuid():N}.exr");
        try
        {
            Create(lighting, method, sampler, filename).Render();
            Image image = Image.Read(filename).image;
            Assert.Equal(Resolution, image.Resolution());
            Assert.Equal(3, image.NChannels());
            // Match the reference test's FP32 accumulator in both builds.
            float sum = 0;
            for (int y = 0; y < Resolution.y; ++y)
            for (int x = 0; x < Resolution.x; ++x)
            for (int c = 0; c < 3; ++c)
                sum = (float)(sum + image.GetChannel(new Point2i(x, y), c));
            float mean = sum / (Resolution.x * Resolution.y * 3);
            Assert.True(MathF.Abs(mean - 1) <= .025f, $"Expected mean radiance 1 ± 0.025, got {mean:R}.");
        }
        finally
        {
            File.Delete(filename);
        }
    }
}
