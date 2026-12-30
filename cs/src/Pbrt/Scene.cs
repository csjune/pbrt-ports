// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/scene.h and scene.cpp
//
// The scene entities are classes (pbrt's structs are copied, but never
// modified after they're created). InternedString is a string from
// SceneEntity.internedStrings. The builder's GraphicsState is copied with
// Clone() where pbrt copies it.
//
// BasicScene also keeps some of the entities it's given that pbrt only
// uses to start jobs (the filter, film, sampler, camera, media and lights),
// for tests. The image texture jobs get an empty NamedTextures where pbrt
// passes a null pointer.

global using MediumSceneEntity = Pbrt.TransformedSceneEntity;
global using TextureSceneEntity = Pbrt.TransformedSceneEntity;

using System.Buffers;

namespace Pbrt;

// SceneEntity Definition
public class SceneEntity
{
    // SceneEntity Public Members
    public string name = "";
    // (pbrt's default FileLoc has line 1; default(FileLoc) has line 0.)
    public FileLoc loc = new();
    public ParameterDictionary parameters = new();
    public static readonly InternCache<string> internedStrings = new();

    // SceneEntity Public Methods
    public SceneEntity() { }

    public SceneEntity(string name, ParameterDictionary parameters, FileLoc loc)
    {
        this.name = internedStrings.Lookup(name);
        this.parameters = parameters;
        this.loc = loc;
    }

    public override string ToString() => $"[ SceneEntity name: {name} parameters: {parameters} loc: {loc} ]";
}

public class TransformedSceneEntity : SceneEntity
{
    public AnimatedTransform renderFromObject = new();

    public TransformedSceneEntity() { }

    public TransformedSceneEntity(string name, ParameterDictionary parameters, FileLoc loc,
                                  AnimatedTransform renderFromObject)
        : base(name, parameters, loc)
    {
        this.renderFromObject = renderFromObject;
    }

    public override string ToString() =>
        $"[ TransformedSeneEntity name: {name} parameters: {parameters} loc: {loc} " +
        $"renderFromObject: {renderFromObject} ]";
}

// CameraSceneEntity Definition
public sealed class CameraSceneEntity : SceneEntity
{
    public CameraTransform cameraTransform = new();
    internal bool invalidTransform;
    public string medium = "";

    // CameraSceneEntity Public Methods
    public CameraSceneEntity() { }

    public CameraSceneEntity(string name, ParameterDictionary parameters, FileLoc loc,
                             CameraTransform cameraTransform, string medium)
        : base(name, parameters, loc)
    {
        this.cameraTransform = cameraTransform;
        this.medium = medium;
    }

    public override string ToString() =>
        $"[ CameraSeneEntity name: {name} parameters: {parameters} loc: {loc} " +
        $"cameraTransform: {cameraTransform} medium: {medium} ]";
}

#if !PBRT_FLOAT_AS_DOUBLE
// Adjacent curves with the same immutable scene state share one entity.
// Only numeric parent segments go in the pool, never material references.
internal sealed class ParsedCurves(CurveType type)
{
    public readonly CurveType Type = type;
    public const int Capacity = 1024;
    private CurveParentSegment[] parents = ArrayPool<CurveParentSegment>.Shared.Rent(16);
    public int Count { get; private set; }

    public void Append(ReadOnlySpan<float> p, float w0, float w1)
    {
        if (Count == parents.Length)
        {
            var next = ArrayPool<CurveParentSegment>.Shared.Rent(Count * 2);
            parents.CopyTo(next, 0);
            ArrayPool<CurveParentSegment>.Shared.Return(parents);
            parents = next;
        }
        parents[Count++] = new CurveParentSegment
        {
            Cp0 = new(p[0], p[1], p[2]), Cp1 = new(p[3], p[4], p[5]),
            Cp2 = new(p[6], p[7], p[8]), Cp3 = new(p[9], p[10], p[11]),
            W0 = w0, W1 = w1,
            SplitDepth = Options.useGPU ? 0 : 3, ExplicitUMax = 1f
        };
    }

    public void Resolve(BVHBatchInput batch, int style)
    {
        try
        {
            int depth = parents[0].SplitDepth;
            for (int i = 0; i < Count; ++i)
                parents[i].StyleIdx = style;
            batch.AddCurveParents(parents.AsSpan(0, Count), depth);
            Curve.RecordBatchStats(Count, 1 << depth);
        }
        finally
        {
            ArrayPool<CurveParentSegment>.Shared.Return(parents);
            parents = [];
            Count = 0;
        }
    }
}
#endif

public sealed class ShapeSceneEntity : SceneEntity
{
#if !PBRT_FLOAT_AS_DOUBLE
    internal ParsedCurves? curves;
#endif
    public Transform renderFromObject = null!, objectFromRender = null!;
    public bool reverseOrientation = false;
    public int materialIndex; // one of these two...  std::variant?
    public string materialName = "";
    public int lightIndex = -1;
    public string insideMedium = "", outsideMedium = "";

    public ShapeSceneEntity() { }

    public ShapeSceneEntity(string name, ParameterDictionary parameters, FileLoc loc, Transform renderFromObject,
                            Transform objectFromRender, bool reverseOrientation, int materialIndex,
                            string materialName, int lightIndex, string insideMedium, string outsideMedium)
        : base(name, parameters, loc)
    {
        this.renderFromObject = renderFromObject;
        this.objectFromRender = objectFromRender;
        this.reverseOrientation = reverseOrientation;
        this.materialIndex = materialIndex;
        this.materialName = materialName;
        this.lightIndex = lightIndex;
        this.insideMedium = insideMedium;
        this.outsideMedium = outsideMedium;
    }

    public override string ToString() =>
        $"[ ShapeSeneEntity name: {name} parameters: {parameters} loc: {loc} " +
        $"renderFromObject: {renderFromObject} objectFromRender: {objectFromRender} " +
        $"reverseOrientation: {(reverseOrientation ? "true" : "false")} materialIndex: {materialIndex} " +
        $"materialName: {materialName} lightIndex: {lightIndex} insideMedium: {insideMedium} " +
        $"outsideMedium: {outsideMedium}]";
}

public sealed class AnimatedShapeSceneEntity : TransformedSceneEntity
{
    public Transform identity = null!;
    public bool reverseOrientation = false;
    public int materialIndex; // one of these two...  std::variant?
    public string materialName = "";
    public int lightIndex = -1;
    public string insideMedium = "", outsideMedium = "";

    public AnimatedShapeSceneEntity() { }

    public AnimatedShapeSceneEntity(string name, ParameterDictionary parameters, FileLoc loc,
                                    AnimatedTransform renderFromObject, Transform identity, bool reverseOrientation,
                                    int materialIndex, string materialName, int lightIndex, string insideMedium,
                                    string outsideMedium)
        : base(name, parameters, loc, renderFromObject)
    {
        this.identity = identity;
        this.reverseOrientation = reverseOrientation;
        this.materialIndex = materialIndex;
        this.materialName = materialName;
        this.lightIndex = lightIndex;
        this.insideMedium = insideMedium;
        this.outsideMedium = outsideMedium;
    }

    public override string ToString() =>
        $"[ AnimatedShapeSeneEntity name: {name} parameters: {parameters} loc: {loc} " +
        $"renderFromObject: {renderFromObject} reverseOrientation: {(reverseOrientation ? "true" : "false")} " +
        $"materialIndex: {materialIndex} materialName: {materialName} insideMedium: {insideMedium} " +
        $"outsideMedium: {outsideMedium}]";
}

public sealed class InstanceDefinitionSceneEntity
{
    public string name = "";
    public FileLoc loc = new();
    public List<ShapeSceneEntity> shapes = [];
    public List<AnimatedShapeSceneEntity> animatedShapes = [];

    public InstanceDefinitionSceneEntity() { }

    public InstanceDefinitionSceneEntity(string name, FileLoc loc)
    {
        this.name = SceneEntity.internedStrings.Lookup(name);
        this.loc = loc;
    }

    public override string ToString() =>
        $"[ InstanceDefinitionSceneEntity name: {name} loc: {loc}  shapes: [ {string.Join(", ", shapes)} ] " +
        $"animatedShapes: [ {string.Join(", ", animatedShapes)} ] ]";
}

public sealed class LightSceneEntity : TransformedSceneEntity
{
    public string medium = "";

    public LightSceneEntity() { }

    public LightSceneEntity(string name, ParameterDictionary parameters, FileLoc loc,
                            AnimatedTransform renderFromLight, string medium)
        : base(name, parameters, loc, renderFromLight)
    {
        this.medium = medium;
    }

    public override string ToString() =>
        $"[ LightSeneEntity name: {name} parameters: {parameters} loc: {loc} " +
        $"renderFromObject: {renderFromObject} medium: {medium} ]";
}

public sealed class InstanceSceneEntity
{
    public string name = "";
    public FileLoc loc = new();
    public AnimatedTransform? renderFromInstanceAnim = null;
#if PBRT_FLOAT_AS_DOUBLE
    public Transform? renderFromInstance;
#else
    internal StaticInstanceTransform? staticTransform;
    public Transform? renderFromInstance
    {
        get => staticTransform?.Expand();
        set => staticTransform = value == null ? null : new StaticInstanceTransform(value);
    }
#endif

    public InstanceSceneEntity() { }

    public InstanceSceneEntity(string n, FileLoc loc, AnimatedTransform renderFromInstanceAnim)
    {
        name = SceneEntity.internedStrings.Lookup(n);
        this.loc = loc;
        this.renderFromInstanceAnim = renderFromInstanceAnim;
        CHECK(this.renderFromInstanceAnim.IsAnimated());
    }

    public InstanceSceneEntity(string n, FileLoc loc, Transform renderFromInstance)
    {
        name = SceneEntity.internedStrings.Lookup(n);
        this.loc = loc;
        this.renderFromInstance = renderFromInstance;
    }

    public override string ToString() =>
        $"[ InstanceSeneEntity name: {name} loc: {loc} " +
        $"renderFromInstanceAnim: {renderFromInstanceAnim?.ToString() ?? "nullptr"} " +
        $"renderFromInstance: {renderFromInstance?.ToString() ?? "nullptr"} ]";
}

// TransformSet Definition
public struct TransformSet
{
    // MaxTransforms Definition
    public const int MaxTransforms = 2;

    private static readonly Transform identity = new();

    // (Null means the identity, so default(TransformSet) is valid.)
    private Transform? t0, t1;

    // TransformSet Public Methods
    public Transform this[int i]
    {
        readonly get
        {
            CHECK_GE(i, 0);
            CHECK_LT(i, MaxTransforms);
            return (i == 0 ? t0 : t1) ?? identity;
        }
        set
        {
            CHECK_GE(i, 0);
            CHECK_LT(i, MaxTransforms);
            if (i == 0)
                t0 = value;
            else
                t1 = value;
        }
    }

    public static TransformSet Inverse(TransformSet ts)
    {
        TransformSet tInv = new();
        for (int i = 0; i < MaxTransforms; ++i)
            tInv[i] = Util.Inverse(ts[i]);
        return tInv;
    }

    public readonly bool IsAnimated()
    {
        for (int i = 0; i < MaxTransforms - 1; ++i)
            if (this[i] != this[i + 1])
                return true;
        return false;
    }
}

// BasicScene Definition
public sealed class BasicScene
{
    // BasicScene Public Members
    public SceneEntity integrator = new(), accelerator = new();
    public RGBColorSpace? filmColorSpace;
    public List<ShapeSceneEntity> shapes = [];
    public List<AnimatedShapeSceneEntity> animatedShapes = [];
    public List<InstanceSceneEntity> instances = [];
    public Dictionary<string, InstanceDefinitionSceneEntity> instanceDefinitions = [];

    // The entities of the filter, film, sampler and camera, for tests.
    public SceneEntity filterEntity = new(), filmEntity = new(), samplerEntity = new();
    public CameraSceneEntity cameraEntity = new();
    // The media's entities, for tests (pbrt only keeps the jobs that
    // create them).
    public Dictionary<string, MediumSceneEntity> media = [];
    // The lights' entities, for tests (pbrt only keeps the jobs that
    // create them).
    public List<LightSceneEntity> lights = [];

    // BasicScene Private Members
    private Camera? camera;
    private Film? film;
    private readonly object cameraJobMutex = new();
    private AsyncJob<Camera>? cameraJob;
    private Sampler? sampler;
    private readonly object samplerJobMutex = new();
    private AsyncJob<Sampler>? samplerJob;
    private readonly object materialMutex = new();
    private readonly Dictionary<string, AsyncJob<Image>> normalMapJobs = [];
    private readonly Dictionary<string, Image> normalMaps = [];

    private readonly List<(string name, SceneEntity material)> namedMaterials = [];
    private readonly List<SceneEntity> materials = [];

    private readonly object lightMutex = new();
    private readonly List<AsyncJob<Light>> lightJobs = [];
    private readonly object areaLightMutex = new();
    private readonly List<SceneEntity> areaLights = [];

    // Admit jobs before dispatch. Blocking workers on a semaphore here could
    // deadlock a nested ParallelFor in the decoder or mip pyramid builder.
    private const long TextureBudget = 128L << 20;
    private long availableScratch = TextureBudget;
    private readonly Queue<(long bytes, Action run)> pendingImages = new();

    private AsyncJob<T> LoadImageAsync<T>(string filename, Func<T> load)
    {
        if (RunningThreads() == 1)
            return RunAsync(load);
        AsyncJob<T> result = new(load);
        long bytes = Image.TextureScratchBytes(filename, TextureBudget);
        lock (pendingImages)
        {
            pendingImages.Enqueue((bytes, result.DoWork));
            DispatchImages();
        }
        return result;
    }

    private void DispatchImages()
    {
        while (pendingImages.TryPeek(out var next) && next.bytes <= availableScratch)
        {
            var job = pendingImages.Dequeue();
            availableScratch -= job.bytes;
            RunAsync(() =>
            {
                try
                {
                    job.run();
                    return true;
                }
                finally
                {
                    lock (pendingImages)
                    {
                        availableScratch += job.bytes;
                        DispatchImages();
                    }
                }
            });
        }
    }

    private readonly object textureMutex = new();
    private readonly List<(string name, TextureSceneEntity texture)> serialFloatTextures = [];
    private readonly List<(string name, TextureSceneEntity texture)> serialSpectrumTextures = [];
    private readonly List<(string name, TextureSceneEntity texture)> asyncSpectrumTextures = [];
    private readonly Dictionary<string, AsyncJob<FloatTexture>> floatTextureJobs = [];
    private readonly Dictionary<string, AsyncJob<SpectrumTexture>> spectrumTextureJobs = [];
    private readonly HashSet<string> loadingTextureFilenames = [];
    private int nMissingTextures = 0;

    private readonly object mediaMutex = new();
    private readonly Dictionary<string, AsyncJob<Medium>> mediumJobs = [];
    private readonly Dictionary<string, Medium> mediaMap = [];
    private readonly object shapeMutex = new(), animatedShapeMutex = new();
    private readonly object instanceDefinitionMutex = new(), instanceUseMutex = new();

    // Read-only views of what's been added, for tests.
    public IReadOnlyList<(string name, SceneEntity material)> NamedMaterials => namedMaterials;
    public IReadOnlyList<SceneEntity> Materials => materials;
    public IReadOnlyList<SceneEntity> AreaLights => areaLights;
    public IReadOnlyList<(string name, TextureSceneEntity texture)> SerialFloatTextures => serialFloatTextures;
    public IReadOnlyList<(string name, TextureSceneEntity texture)> SerialSpectrumTextures => serialSpectrumTextures;
    public IReadOnlyList<(string name, TextureSceneEntity texture)> AsyncSpectrumTextures => asyncSpectrumTextures;
    public IEnumerable<string> AsyncFloatTextureNames => floatTextureJobs.Keys;
    public int NMissingTextures => nMissingTextures;

    // BasicScene Public Methods
    public BasicScene() { }

    public void SetOptions(SceneEntity filter, SceneEntity film, CameraSceneEntity camera, SceneEntity sampler,
                           SceneEntity integ, SceneEntity accel)
    {
        // Store information for specified integrator and accelerator
        filmColorSpace = film.parameters.ColorSpace();
        integrator = integ;
        accelerator = accel;

        // It's a little ugly to poke into the camera's parameters here, but we
        // have this circular dependency that Camera::Create() expects a
        // Film, yet now the film needs to know the exposure time from
        // the camera....
        Float exposureTime = camera.parameters.GetOneFloat("shutterclose", 1f) -
                             camera.parameters.GetOneFloat("shutteropen", 0f);
        if (exposureTime <= 0)
            ErrorExit(camera.loc, "The specified camera shutter times imply that the shutter " +
                                  "does not open.  A black image will result.");
        if (camera.invalidTransform)
            ErrorExit(camera.loc, "Invalid camera transform.");

        filterEntity = filter;
        filmEntity = film;
        cameraEntity = camera;
        samplerEntity = sampler;

        // Immediately create filter and film
        LOG_VERBOSE($"Starting to create filter and film");
        Filter filt = Filter.Create(filter.name, filter.parameters, filter.loc);

        this.film = Film.Create(film.name, film.parameters, exposureTime, camera.cameraTransform, filt, film.loc);
        LOG_VERBOSE($"Finished creating filter and film");

        // Enqueue asynchronous job to create sampler
        samplerJob = RunAsync(() =>
        {
            LOG_VERBOSE($"Starting to create sampler");
            Point2i res = this.film.FullResolution();
            return Sampler.Create(sampler.name, sampler.parameters, res, sampler.loc);
        });

        // Enqueue asynchronous job to create camera
        cameraJob = RunAsync(() =>
        {
            LOG_VERBOSE($"Starting to create camera");
            Medium? cameraMedium = GetMedium(camera.medium, camera.loc);

            Camera c = Camera.Create(camera.name, camera.parameters, cameraMedium, camera.cameraTransform, this.film,
                                     camera.loc);
            LOG_VERBOSE($"Finished creating camera");
            return c;
        });
    }

    public Film GetFilm() => film!;

    public Camera GetCamera()
    {
        lock (cameraJobMutex)
        {
            while (camera == null)
            {
                if (cameraJob!.TryGetResult(cameraJobMutex, out Camera? c))
                    camera = c;
            }
        }
        LOG_VERBOSE($"Retrieved Camera from future");
        return camera;
    }

    public Sampler GetSampler()
    {
        lock (samplerJobMutex)
        {
            while (sampler == null)
            {
                if (samplerJob!.TryGetResult(samplerJobMutex, out Sampler? s))
                    sampler = s;
            }
        }
        LOG_VERBOSE($"Retrieved Sampler from future");
        return sampler;
    }

    // BasicScene Private Methods
    private Medium? GetMedium(string name, FileLoc? loc)
    {
        if (name.Length == 0)
            return null;

        lock (mediaMutex)
        {
            while (true)
            {
                if (mediaMap.TryGetValue(name, out Medium? m))
                    return m;
                if (!mediumJobs.TryGetValue(name, out AsyncJob<Medium>? job))
                    ErrorExit(loc, $"{name}: medium is not defined.");
                if (job!.TryGetResult(mediaMutex, out m))
                {
                    // CreateMedia can be enumerating the jobs while TryGetResult
                    // releases mediaMutex. Let CreateMedia clear them together.
                    mediaMap[name] = m;
                    return m;
                }
            }
        }
    }

    public void AddMedium(MediumSceneEntity medium)
    {
        // Define _create_ lambda function for _Medium_ creation
        Medium create()
        {
            string type = medium.parameters.GetOneString("type", "");
            // Check for missing medium ``type'' or animated medium transform
            if (type.Length == 0)
                ErrorExit(medium.loc, "No parameter \"string type\" found for medium.");
            if (medium.renderFromObject.IsAnimated())
                Warning(medium.loc, "Animated transformation provided for medium. Only the " +
                                    "start transform will be used.");

            return Medium.Create(type, medium.parameters, medium.renderFromObject.startTransform, medium.loc);
        }

        lock (mediaMutex)
        {
            media[medium.name] = medium;
            mediumJobs[medium.name] = RunAsync(create);
        }
    }

    public void AddNamedMaterial(string name, SceneEntity material)
    {
        lock (materialMutex)
        {
            startLoadingNormalMaps(material.parameters);
            namedMaterials.Add((name, material));
        }
    }

    public int AddMaterial(SceneEntity material)
    {
        lock (materialMutex)
        {
            startLoadingNormalMaps(material.parameters);
            materials.Add(material);
            return materials.Count - 1;
        }
    }

    private void startLoadingNormalMaps(ParameterDictionary parameters)
    {
        string filename = ResolveFilename(parameters.GetOneString("normalmap", ""));
        if (filename.Length == 0)
            return;

        // Overload materialMutex, which we already hold, for the futures...
        if (normalMapJobs.ContainsKey(filename))
            // It's already in flight.
            return;

        normalMapJobs[filename] = LoadImageAsync(filename, () =>
        {
            ImageAndMetadata immeta = Image.Read(filename, ColorEncoding.Linear);
            Image image = immeta.image;
            ImageChannelDesc rgbDesc = image.GetChannelDesc(["R", "G", "B"]);
            if (!rgbDesc)
                ErrorExit($"{filename}: normal map image must contain R, G, and B channels");
            return image.SelectChannels(rgbDesc);
        });
    }

    // Waits for the normal maps to be loaded and returns them (the start of
    // pbrt's CreateMaterials()).
    public IReadOnlyDictionary<string, Image> GetNormalMaps()
    {
        LOG_VERBOSE($"Starting to consume {normalMapJobs.Count} normal map futures");
        lock (materialMutex)
        {
            foreach ((string fn, AsyncJob<Image> job) in normalMapJobs)
            {
                CHECK(!normalMaps.ContainsKey(fn));
                normalMaps[fn] = job.GetResult();
            }
            normalMapJobs.Clear();
        }
        LOG_VERBOSE($"Finished consuming normal map futures");
        return normalMaps;
    }

    public void CreateMaterials(NamedTextures textures, Dictionary<string, Material?> namedMaterialsOut,
                                List<Material?> materialsOut)
    {
        GetNormalMaps();

        lock (materialMutex)
        {
            // Preload independent tensors only. Keep named material publication
            // in declaration order so mix references and diagnostics stay ordered.
            if (RunningThreads() > 1)
            {
                string[] files = namedMaterials
                    .Where(m => m.material.parameters.GetOneString("type", "") == "measured")
                    .Select(m => ResolveFilename(m.material.parameters.GetOneString("filename", "")))
                    .Where(f => f.Length > 0).Distinct().ToArray();
                int workers = Math.Min(files.Length, Math.Min(4, RunningThreads()));
                if (workers > 1)
                    ParallelFor(0, workers, (long worker) =>
                    {
                        for (int i = (int)worker; i < files.Length; i += workers)
                            MeasuredBxDF.BRDFDataFromFile(files[i]);
                    });
            }

            // Named materials
            foreach ((string name, SceneEntity mtl) in namedMaterials)
            {
                if (namedMaterialsOut.ContainsKey(name))
                {
                    ErrorExit(mtl.loc, $"{name}: trying to redefine named material.");
                    continue;
                }

                string type = mtl.parameters.GetOneString("type", "");
                if (type.Length == 0)
                {
                    ErrorExit(mtl.loc, $"{name}: \"string type\" not provided in named material's parameters.");
                    continue;
                }

                string fn = ResolveFilename(mtl.parameters.GetOneString("normalmap", ""));
                Image? normalMap = null;
                if (fn.Length > 0)
                {
                    CHECK(normalMaps.ContainsKey(fn));
                    normalMap = normalMaps[fn];
                }

                TextureParameterDictionary texDict = new(mtl.parameters, textures);
                Material? m = Material.Create(type, texDict, normalMap, namedMaterialsOut, mtl.loc);
                namedMaterialsOut[name] = m;
            }

            // Regular materials
            materialsOut.Capacity = Math.Max(materialsOut.Capacity, materials.Count);
            foreach (SceneEntity mtl in materials)
            {
                string fn = ResolveFilename(mtl.parameters.GetOneString("normalmap", ""));
                Image? normalMap = null;
                if (fn.Length > 0)
                {
                    CHECK(normalMaps.ContainsKey(fn));
                    normalMap = normalMaps[fn];
                }

                TextureParameterDictionary texDict = new(mtl.parameters, textures);
                Material? m = Material.Create(mtl.name, texDict, normalMap, namedMaterialsOut, mtl.loc);
                materialsOut.Add(m);
            }
        }
    }

    public List<Light> CreateLights(NamedTextures textures, Dictionary<int, List<Light>> shapeIndexToAreaLights)
    {
        Medium? findMedium(string s, FileLoc? loc)
        {
            if (s.Length == 0)
                return null;

            if (!mediaMap.TryGetValue(s, out Medium? m))
                ErrorExit(loc, $"{s}: medium not defined");
            return m;
        }

        FloatTexture? getAlphaTexture(ParameterDictionary parameters, FileLoc? loc)
        {
            string alphaTexName = parameters.GetTexture("alpha");
            if (alphaTexName.Length > 0)
            {
                if (textures.floatTextures.TryGetValue(alphaTexName, out FloatTexture? tex))
                    return tex;
                else
                    ErrorExit(loc, $"{alphaTexName}: couldn't find float texture for \"alpha\" parameter.");
                return null;
            }
            else if (parameters.GetOneFloat("alpha", 1f) is Float alpha && alpha < 1f)
                return new FloatConstantTexture(alpha);
            else
                return null;
        }

        LOG_VERBOSE($"Starting area lights");
        List<Light> lights = [];
        Dictionary<string, SceneEntity>? namedMaterialMap = null;
        // Area Lights
        for (int i = 0; i < shapes.Count; ++i)
        {
            ShapeSceneEntity sh = shapes[i];

            if (sh.lightIndex == -1)
                continue;

            string materialName;
            if (sh.materialName.Length > 0)
            {
                if (namedMaterialMap == null)
                {
                    namedMaterialMap = new Dictionary<string, SceneEntity>(namedMaterials.Count);
                    foreach ((string nmName, SceneEntity nmMtl) in namedMaterials)
                        namedMaterialMap.TryAdd(nmName, nmMtl);
                }
                if (!namedMaterialMap.TryGetValue(sh.materialName, out SceneEntity? mtl))
                    ErrorExit(sh.loc, $"{sh.materialName}: no named material defined.");
                CHECK(mtl!.parameters.GetStringArray("type").Count > 0);
                materialName = mtl.parameters.GetOneString("type", "");
            }
            else
            {
                CHECK_LT(sh.materialIndex, materials.Count);
                materialName = materials[sh.materialIndex].name;
            }
            if (materialName == "interface" || materialName == "none" || materialName == "")
            {
                Warning(sh.loc, "Ignoring area light specification for shape with \"interface\" material.");
                continue;
            }

            List<Shape> shapeObjects = Shape.Create(sh.name, sh.renderFromObject, sh.objectFromRender,
                                                    sh.reverseOrientation, sh.parameters, textures.floatTextures,
                                                    sh.loc);

            FloatTexture? alphaTex = getAlphaTexture(sh.parameters, sh.loc);

            MediumInterface mi = new(findMedium(sh.insideMedium, sh.loc), findMedium(sh.outsideMedium, sh.loc));

            List<Light> shapeLights = [];
            SceneEntity areaLightEntity = areaLights[sh.lightIndex];
            foreach (Shape ps in shapeObjects)
            {
                Light area = Light.CreateArea(areaLightEntity.name, areaLightEntity.parameters, sh.renderFromObject,
                                              mi, ps, alphaTex, areaLightEntity.loc);
                lights.Add(area);
                shapeLights.Add(area);
            }

            shapeIndexToAreaLights[i] = shapeLights;
        }

        LOG_VERBOSE($"Finished area lights");

        LOG_VERBOSE($"Starting to consume non-area light futures");
        lock (lightMutex)
        {
            foreach (AsyncJob<Light> job in lightJobs)
                lights.Add(job.GetResult());
        }
        LOG_VERBOSE($"Finished consuming non-area light futures");

        return lights;
    }

    public Dictionary<string, Medium> CreateMedia()
    {
        lock (mediaMutex)
        {
            if (mediumJobs.Count > 0)
            {
                // Consume results for asynchronously-created _Medium_ objects
                LOG_VERBOSE($"Consume media futures start");
                foreach (var (name, job) in mediumJobs)
                {
                    while (!mediaMap.ContainsKey(name))
                    {
                        if (job.TryGetResult(mediaMutex, out Medium? med))
                            mediaMap[name] = med;
                    }
                }
                LOG_VERBOSE($"Consume media futures finished");
                mediumJobs.Clear();
            }
            return new Dictionary<string, Medium>(mediaMap);
        }
    }

    internal bool LastAggregateHasNullMaterial { get; private set; }

    private static bool HasDisplacement(SceneEntity sh) =>
        sh.name == "plymesh" && sh.parameters.GetTexture("displacement").Length > 0;

    public Primitive? CreateAggregate(NamedTextures textures, Dictionary<int, List<Light>> shapeIndexToAreaLights,
                                      Dictionary<string, Medium> media, Dictionary<string, Material?> namedMaterials,
                                      List<Material?> materials)
    {
        LastAggregateHasNullMaterial = false;
#if !PBRT_FLOAT_AS_DOUBLE
        if (accelerator.name == "bvh" &&
            System.Runtime.Intrinsics.X86.Avx2.IsSupported &&
            System.Runtime.Intrinsics.X86.Fma.IsSupported)
        {
            return CreateAggregateBatch(textures, shapeIndexToAreaLights, media, namedMaterials, materials);
        }
#endif
        Medium? findMedium(string s, FileLoc? loc)
        {
            if (s.Length == 0)
                return null;

            if (!media.TryGetValue(s, out Medium? m))
                ErrorExit(loc, $"{s}: medium not defined");
            return m;
        }

        // Primitives
        FloatTexture? getAlphaTexture(ParameterDictionary parameters, FileLoc? loc)
        {
            string alphaTexName = parameters.GetTexture("alpha");
            if (alphaTexName.Length > 0)
            {
                if (textures.floatTextures.TryGetValue(alphaTexName, out FloatTexture? tex))
                    return tex;
                else
                    ErrorExit(loc, $"{alphaTexName}: couldn't find float texture for \"alpha\" parameter.");
                return null;
            }
            else if (parameters.GetOneFloat("alpha", 1f) is Float alpha && alpha < 1f)
                return new FloatConstantTexture(alpha);
            else
                return null;
        }

        bool hasNullMaterial = false;

        Material? findMaterial(string materialName, int materialIndex, FileLoc? loc)
        {
            Material? m;
            if (materialName.Length > 0)
            {
                if (!namedMaterials.TryGetValue(materialName, out m))
                    ErrorExit(loc, $"{materialName}: no named material defined.");
            }
            else
            {
                CHECK_LT(materialIndex, materials.Count);
                m = materials[materialIndex];
            }
            if (m == null)
                Volatile.Write(ref hasNullMaterial, true);
            return m;
        }

        // Non-animated shapes
        List<Primitive> CreatePrimitivesForShapes(List<ShapeSceneEntity> shapes)
        {
            // Parallelize Shape::Create calls, which will in turn
            // parallelize PLY file loading, etc...
            List<Shape>[] shapeVectors = new List<Shape>[shapes.Count];
            ParallelFor(0, shapes.Count, (long i) =>
            {
                ShapeSceneEntity sh = shapes[(int)i];
                shapeVectors[i] = Shape.Create(sh.name, sh.renderFromObject, sh.objectFromRender,
                                               sh.reverseOrientation, sh.parameters, textures.floatTextures, sh.loc);
            });

            List<Primitive> primitives = [];
            for (int i = 0; i < shapes.Count; ++i)
            {
                ShapeSceneEntity sh = shapes[i];
                List<Shape> shapeObjs = shapeVectors[i];
                if (shapeObjs.Count == 0)
                    continue;

                FloatTexture? alphaTex = getAlphaTexture(sh.parameters, sh.loc);
                sh.parameters.ReportUnused(); // do now so can grab alpha...

                Material? mtl = findMaterial(sh.materialName, sh.materialIndex, sh.loc);

                MediumInterface mi = new(findMedium(sh.insideMedium, sh.loc), findMedium(sh.outsideMedium, sh.loc));

                shapeIndexToAreaLights.TryGetValue(i, out List<Light>? areaLights);
                for (int j = 0; j < shapeObjs.Count; ++j)
                {
                    // Possibly create area light for shape
                    Light? area = null;
                    // Will not be present in the map if it has an "interface"
                    // material...
                    if (sh.lightIndex != -1 && areaLights != null)
                        area = areaLights[j];

                    if (area == null && !mi.IsMediumTransition() && alphaTex == null)
                        primitives.Add(new SimplePrimitive(shapeObjs[j], mtl));
                    else
                        primitives.Add(new GeometricPrimitive(shapeObjs[j], mtl, area, mi, alphaTex));
                }
            }
            return primitives;
        }

        LOG_VERBOSE($"Starting shapes");
        List<Primitive> primitives = CreatePrimitivesForShapes(shapes);

        shapes.Clear();
        shapes.TrimExcess();

        // Animated shapes
        List<Primitive> CreatePrimitivesForAnimatedShapes(List<AnimatedShapeSceneEntity> shapes)
        {
            List<Primitive> primitives = new(shapes.Count);

            foreach (AnimatedShapeSceneEntity sh in shapes)
            {
                List<Shape> shapeObjs = Shape.Create(sh.name, sh.identity, sh.identity, sh.reverseOrientation,
                                                     sh.parameters, textures.floatTextures, sh.loc);
                if (shapeObjs.Count == 0)
                    continue;

                FloatTexture? alphaTex = getAlphaTexture(sh.parameters, sh.loc);
                sh.parameters.ReportUnused(); // do now so can grab alpha...

                // Create initial shape or shapes for animated shape

                Material? mtl = findMaterial(sh.materialName, sh.materialIndex, sh.loc);

                MediumInterface mi = new(findMedium(sh.insideMedium, sh.loc), findMedium(sh.outsideMedium, sh.loc));

                List<Primitive> prims = [];
                foreach (Shape s in shapeObjs)
                {
                    if (sh.lightIndex != -1)
                    {
                        CHECK(sh.renderFromObject.IsAnimated());
                        ErrorExit(sh.loc, "Animated area lights are not supported.");
                    }

                    if (!mi.IsMediumTransition() && alphaTex == null)
                        prims.Add(new SimplePrimitive(s, mtl));
                    else
                        prims.Add(new GeometricPrimitive(s, mtl, null /* area light */, mi, alphaTex));
                }

                // TODO: could try to be greedy or even segment them according
                // to same sh.renderFromObject...

                // Create single _Primitive_ for _prims_
                if (prims.Count > 1)
                {
                    Primitive bvh = new BVHAggregate(prims);
                    prims.Clear();
                    prims.Add(bvh);
                }
                primitives.Add(new AnimatedPrimitive(prims[0], sh.renderFromObject));
            }
            return primitives;
        }
        List<Primitive> animatedPrimitives = CreatePrimitivesForAnimatedShapes(animatedShapes);
        primitives.AddRange(animatedPrimitives);

        animatedShapes.Clear();
        animatedShapes.TrimExcess();
        LOG_VERBOSE($"Finished shapes");

        // Instance definitions
        LOG_VERBOSE($"Starting instances");
        Dictionary<string, Primitive?> instanceDefinitionPrims = [];
        Lock instanceDefinitionsMutex = new();
        void BuildInstance(KeyValuePair<string, InstanceDefinitionSceneEntity> inst)
        {
            List<Primitive> instancePrimitives = CreatePrimitivesForShapes(inst.Value.shapes);
            List<Primitive> movingInstancePrimitives = CreatePrimitivesForAnimatedShapes(inst.Value.animatedShapes);
            instancePrimitives.AddRange(movingInstancePrimitives);

            if (instancePrimitives.Count > 1)
            {
                Primitive bvh = new BVHAggregate(instancePrimitives);
                instancePrimitives = [bvh];
            }

            lock (instanceDefinitionsMutex)
            {
                if (instancePrimitives.Count == 0)
                    instanceDefinitionPrims[inst.Key] = null;
                else
                    instanceDefinitionPrims[inst.Key] = instancePrimitives[0];
            }
        }

        // Refinement can turn a small PLY into millions of triangles. Avoid
        // keeping several such BVH builds live at once. Each definition still
        // uses parallel refinement, texture evaluation and BVH construction.
        List<KeyValuePair<string, InstanceDefinitionSceneEntity>> regular = [], displaced = [];
        foreach (var entry in instanceDefinitions.OrderBy(kv => kv.Key, StringComparer.Ordinal))
        {
            var def = entry.Value;
            if (def.shapes.Exists(HasDisplacement) || def.animatedShapes.Exists(HasDisplacement))
                displaced.Add(entry);
            else
                regular.Add(entry);
        }
        ParallelFor(0, regular.Count, (long i) => BuildInstance(regular[(int)i]));
        foreach (var entry in displaced)
            BuildInstance(entry);

        instanceDefinitions.Clear();

        // Instances
        foreach (InstanceSceneEntity inst in instances)
        {
            if (!instanceDefinitionPrims.TryGetValue(inst.name, out Primitive? prim))
                ErrorExit(inst.loc, $"{inst.name}: object instance not defined");

            if (prim == null)
                // empty instance
                continue;

            if (inst.renderFromInstance is Transform transform)
                primitives.Add(new TransformedPrimitive(prim, transform));
            else
                primitives.Add(new AnimatedPrimitive(prim, inst.renderFromInstanceAnim!));
        }

        instances.Clear();
        instances.TrimExcess();
        instanceDefinitionPrims.Clear();
        LOG_VERBOSE($"Finished instances");

        // Accelerator
        Primitive? aggregate = null;
        LOG_VERBOSE($"Starting top-level accelerator");
        if (primitives.Count > 0)
            aggregate = CreateAccelerator(accelerator.name, primitives, accelerator.parameters);
        LastAggregateHasNullMaterial = hasNullMaterial;
        LOG_VERBOSE($"Finished top-level accelerator");
        return aggregate;
    }

#if !PBRT_FLOAT_AS_DOUBLE
    private static readonly StatCounter displacedTrisDelta =
        new("Geometry/Triangles added from displacement mapping");

    private sealed class DisplacedPlyJob
    {
        public required int OriginalIndex;
        public required string ShapeName;
        public required FileLoc Loc;
        public required Transform RenderFromObject;
        public required bool ReverseOrientation;
        public required string Filename;
        public required Float EdgeLength;
        public required string DisplacementTexName;
        public required FloatTexture Displacement;
        public required FloatTexture? AlphaTex;
        public required Material? Material;
        public required MediumInterface MediumInterface;
        public required bool HasMediumInterface;
        public required List<Light>? AreaLights;
        public required BVHBatchInput TargetBatch;

        public TriQuadMesh? BaseMesh;
        public int OrigTriCount;
        public double EstTris;
        public Point3f[]? DispP;
        public Normal3f[]? DispN;
        public Point2f[]? DispUV;
        public int[]? DispTris;
        public int[]? DispFaceIndices;
    }

    // Direct batch scene ingestion for AVX2 MBVH8: avoids allocating per-triangle / per-curve /
    // per-quad Shape + Primitive GC objects and separates small vs large instance prototypes.
    private Primitive? CreateAggregateBatch(NamedTextures textures, Dictionary<int, List<Light>> shapeIndexToAreaLights,
                                            Dictionary<string, Medium> media, Dictionary<string, Material?> namedMaterials,
                                            List<Material?> materials)
    {
        Medium? findMedium(string s, FileLoc? loc)
        {
            if (s.Length == 0)
                return null;
            if (!media.TryGetValue(s, out Medium? m))
                ErrorExit(loc, $"{s}: medium not defined");
            return m;
        }

        FloatTexture? getAlphaTexture(ParameterDictionary parameters, FileLoc? loc)
        {
            string alphaTexName = parameters.GetTexture("alpha");
            if (alphaTexName.Length > 0)
            {
                if (textures.floatTextures.TryGetValue(alphaTexName, out FloatTexture? tex))
                    return tex;
                else
                    ErrorExit(loc, $"{alphaTexName}: couldn't find float texture for \"alpha\" parameter.");
                return null;
            }
            else if (parameters.GetOneFloat("alpha", 1f) is Float alpha && alpha < 1f)
                return new FloatConstantTexture(alpha);
            else
                return null;
        }

        bool hasNullMaterial = false;

        Material? findMaterial(string materialName, int materialIndex, FileLoc? loc)
        {
            Material? m;
            if (materialName.Length > 0)
            {
                if (!namedMaterials.TryGetValue(materialName, out m))
                    ErrorExit(loc, $"{materialName}: no named material defined.");
            }
            else
            {
                CHECK_LT(materialIndex, materials.Count);
                m = materials[materialIndex];
            }
            if (m == null)
                Volatile.Write(ref hasNullMaterial, true);
            return m;
        }

        bool canPar = ParallelJob.threadPool != null && RunningThreads() > 1;

        void IngestSingleShape(ShapeSceneEntity sh, int shapeIdx, Dictionary<int, List<Light>>? areaLightMap,
                               BVHBatchInput dst)
        {
            FloatTexture? alphaTex = getAlphaTexture(sh.parameters, sh.loc);
            Material? mtl = findMaterial(sh.materialName, sh.materialIndex, sh.loc);
            MediumInterface mi = new(findMedium(sh.insideMedium, sh.loc), findMedium(sh.outsideMedium, sh.loc));
            bool hasMi = mi.IsMediumTransition();

            if (sh.curves is { } curves)
            {
                int style = dst.AddCurveStyle(curves.Type, sh.reverseOrientation, sh.renderFromObject, mtl, in mi, hasMi);
                curves.Resolve(dst, style);
                return;
            }
            List<Light>? shapeAreaLights = null;
            if (sh.lightIndex != -1 && areaLightMap != null)
                areaLightMap.TryGetValue(shapeIdx, out shapeAreaLights);

            Shape.CreateBatch(sh.name, sh.renderFromObject, sh.objectFromRender, sh.reverseOrientation,
                              sh.parameters, textures.floatTextures, sh.loc,
                              mtl, shapeAreaLights, in mi, hasMi, alphaTex, dst);
            sh.parameters.ReportUnused();
        }

        DisplacedPlyJob CreateDisplacedPlyJob(ShapeSceneEntity sh, int shapeIdx, Dictionary<int, List<Light>>? areaLightMap,
                                              BVHBatchInput targetBatch, int orderIndex)
        {
            FloatTexture? alphaTex = getAlphaTexture(sh.parameters, sh.loc);
            Material? mtl = findMaterial(sh.materialName, sh.materialIndex, sh.loc);
            MediumInterface mi = new(findMedium(sh.insideMedium, sh.loc), findMedium(sh.outsideMedium, sh.loc));
            bool hasMi = mi.IsMediumTransition();

            List<Light>? shapeAreaLights = null;
            if (sh.lightIndex != -1 && areaLightMap != null)
                areaLightMap.TryGetValue(shapeIdx, out shapeAreaLights);

            string filename = ResolveFilename(sh.parameters.GetOneString("filename", ""));
            Float edgeLength = sh.parameters.GetOneFloat("edgelength", 1f) * Options.displacementEdgeScale;
            string displacementTexName = sh.parameters.GetTexture("displacement");
            if (!textures.floatTextures.TryGetValue(displacementTexName, out FloatTexture? displacement))
                ErrorExit(sh.loc, $"{displacementTexName}: no such texture defined.");
            sh.parameters.ReportUnused();

            return new DisplacedPlyJob
            {
                OriginalIndex = orderIndex,
                ShapeName = sh.name,
                Loc = sh.loc,
                RenderFromObject = sh.renderFromObject,
                ReverseOrientation = sh.reverseOrientation,
                Filename = filename,
                EdgeLength = edgeLength,
                DisplacementTexName = displacementTexName,
                Displacement = displacement!,
                AlphaTex = alphaTex,
                Material = mtl,
                MediumInterface = mi,
                HasMediumInterface = hasMi,
                AreaLights = shapeAreaLights,
                TargetBatch = targetBatch,
            };
        }

        void IngestShapesToBatch(List<ShapeSceneEntity> shapeList, Dictionary<int, List<Light>>? areaLightMap,
                                 BVHBatchInput targetBatch, bool allowParallel,
                                 List<DisplacedPlyJob>? deferredDisplaced)
        {
            int n = shapeList.Count;
            if (n == 0)
                return;

            HashSet<int>? deferred = null;
            int prepared = 0, parentCount = 0;
            for (int i = 0; i < n; ++i)
            {
                if (shapeList[i].curves is { } curves)
                {
                    prepared++;
                    parentCount += curves.Count;
                }
                if (deferredDisplaced != null && HasDisplacement(shapeList[i]))
                {
                    deferredDisplaced.Add(CreateDisplacedPlyJob(shapeList[i], i, areaLightMap, targetBatch, deferredDisplaced.Count));
                    (deferred ??= []).Add(i);
                }
            }

            void Ingest(int index, BVHBatchInput dst)
            {
                if (deferred?.Contains(index) == true)
                    dst.ReserveDisplacedMesh();
                else
                    IngestSingleShape(shapeList[index], index, areaLightMap, dst);
                shapeList[index] = null!;
            }

            if (parentCount != 0)
                targetBatch.CurveParents.EnsureCapacity(targetBatch.CurveParents.Count + parentCount);
            // Already converted batches need only a bulk copy. Avoid building
            // an extra set of parallel range lists when these dominate.
            if (n == 1 || prepared * 2 >= n || !allowParallel || !canPar)
            {
                for (int idx = 0; idx < n; ++idx)
                    Ingest(idx, targetBatch);
                return;
            }

            List<(long start, BVHBatchInput batch)> rangeBatches = [];
            Lock rangeBatchLock = new();
            int chunk = Math.Clamp(n / (8 * RunningThreads()), 1, 64);
            ParallelFor(0, n, (long start, long end) =>
            {
                BVHBatchInput local = new();
                for (long k = start; k < end; ++k)
                    Ingest((int)k, local);
                if (local.Sources.Count > 0)
                {
                    lock (rangeBatchLock)
                        rangeBatches.Add((start, local));
                }
            }, chunk);

            rangeBatches.Sort((a, b) => a.start.CompareTo(b.start));
            for (int k = 0; k < rangeBatches.Count; ++k)
            {
                targetBatch.MergeFrom(rangeBatches[k].batch);
                rangeBatches[k].batch.Clear();
                rangeBatches[k] = default;
            }
        }

        void RunDisplacedPlyPipeline(List<DisplacedPlyJob> jobs)
        {
            // Pre-stage: read tiny base PLYs and estimate output triangle counts (zero-sqrt)
            if (jobs.Count > 1 && canPar)
            {
                ParallelFor(0, jobs.Count, (long k) =>
                {
                    DisplacedPlyJob job = jobs[(int)k];
                    TriQuadMesh m = TriQuadMesh.ReadPLY(job.Filename);
                    job.BaseMesh = m;
                    job.OrigTriCount = m.triIndices.Count / 3;
                    job.EstTris = m.EstimateDisplacedTris(job.RenderFromObject, job.EdgeLength);
                });
            }
            else
            {
                foreach (DisplacedPlyJob job in jobs)
                {
                    TriQuadMesh m = TriQuadMesh.ReadPLY(job.Filename);
                    job.BaseMesh = m;
                    job.OrigTriCount = m.triIndices.Count / 3;
                    job.EstTris = m.EstimateDisplacedTris(job.RenderFromObject, job.EdgeLength);
                }
            }

            // Sort largest-first for longest-processing-time (LPT) scheduling across threads
            jobs.Sort((a, b) =>
            {
                int c = b.EstTris.CompareTo(a.EstTris);
                return c != 0 ? c : a.OriginalIndex.CompareTo(b.OriginalIndex);
            });

            // Stage 1: parallel edge refinement across meshes (each frees its hash table & native buffers before returning)
            if (jobs.Count > 1 && canPar)
            {
                ParallelFor(0, jobs.Count, (long start, long end) =>
                {
                    for (long k = start; k < end; ++k)
                    {
                        DisplacedPlyJob job = jobs[(int)k];
                        LOG_VERBOSE($"Starting to displace mesh \"{job.Filename}\" with \"{job.DisplacementTexName}\"");
                        (job.DispP, job.DispN, job.DispUV, job.DispTris, job.DispFaceIndices) =
                            job.BaseMesh!.RefineToArrays(job.RenderFromObject, job.EdgeLength, job.Loc);
                        job.BaseMesh = null;
                    }
                }, chunkSize: 1);
            }
            else
            {
                foreach (DisplacedPlyJob job in jobs)
                {
                    LOG_VERBOSE($"Starting to displace mesh \"{job.Filename}\" with \"{job.DisplacementTexName}\"");
                    (job.DispP, job.DispN, job.DispUV, job.DispTris, job.DispFaceIndices) =
                        job.BaseMesh!.RefineToArrays(job.RenderFromObject, job.EdgeLength, job.Loc);
                    job.BaseMesh = null;
                }
            }

            // Stage 2: all-core displacement texture evaluation per mesh (devirtualized fast paths)
            foreach (DisplacedPlyJob job in jobs)
                TriQuadMesh.EvaluateDisplacement(job.DispP!, job.DispN!, job.DispUV!, job.Displacement);

            // Stage 3: parallel face-normal accumulation across meshes (largest actual triangle count first)
            jobs.Sort((a, b) =>
            {
                int c = b.DispTris!.Length.CompareTo(a.DispTris!.Length);
                return c != 0 ? c : a.OriginalIndex.CompareTo(b.OriginalIndex);
            });
            if (jobs.Count > 1 && canPar)
            {
                ParallelFor(0, jobs.Count, (long start, long end) =>
                {
                    for (long k = start; k < end; ++k)
                    {
                        DisplacedPlyJob job = jobs[(int)k];
                        TriQuadMesh.AccumulateFaceNormals(job.DispP!, job.DispN!, job.DispTris!);
                    }
                }, chunkSize: 1);
            }
            else
            {
                foreach (DisplacedPlyJob job in jobs)
                    TriQuadMesh.AccumulateFaceNormals(job.DispP!, job.DispN!, job.DispTris!);
            }

            // Stage 4: restore deterministic order, run all-core fused normalize + CTM transform into TriangleMesh
            jobs.Sort((a, b) => a.OriginalIndex.CompareTo(b.OriginalIndex));
            foreach (DisplacedPlyJob job in jobs)
            {
                Point3f[] dispP = job.DispP!;
                Normal3f[] dispN = job.DispN!;
                Point2f[] dispUV = job.DispUV!;
                int[] dispTris = job.DispTris!;
                int[]? dispFaceIndices = job.DispFaceIndices;
                job.DispP = null;
                job.DispN = null;
                job.DispUV = null;
                job.DispTris = null;
                job.DispFaceIndices = null;

                int newTriCount = dispTris.Length / 3;
                LOG_VERBOSE($"Finished displacing mesh \"{job.Filename}\" with \"{job.DisplacementTexName}\" -> " +
                            $"{newTriCount} tris");
                displacedTrisDelta.Add(newTriCount - job.OrigTriCount);

                if (newTriCount == 0)
                    ErrorExit(job.Loc, $"{job.ShapeName}: unable to create shape.");

                TriangleMesh mesh = TriangleMesh.CreateFromDisplacedOwnedArrays(
                    job.RenderFromObject, job.ReverseOrientation,
                    dispTris, dispP, dispN, dispUV, dispFaceIndices);
                Triangle.RecordBatchStats(mesh.nTriangles);
                job.TargetBatch.AddTriMesh(
                    mesh, job.Material, job.AreaLights != null ? Shape.CopyLights(job.AreaLights) : null,
                    in job.MediumInterface, job.HasMediumInterface, job.AlphaTex, deferred: true);
            }
        }

        void IngestAnimatedShapesToBatch(List<AnimatedShapeSceneEntity> animShapes, BVHBatchInput targetBatch)
        {
            foreach (AnimatedShapeSceneEntity sh in animShapes)
            {
                if (sh.lightIndex != -1)
                {
                    CHECK(sh.renderFromObject.IsAnimated());
                    ErrorExit(sh.loc, "Animated area lights are not supported.");
                }

                FloatTexture? alphaTex = getAlphaTexture(sh.parameters, sh.loc);
                Material? mtl = findMaterial(sh.materialName, sh.materialIndex, sh.loc);
                MediumInterface mi = new(findMedium(sh.insideMedium, sh.loc), findMedium(sh.outsideMedium, sh.loc));
                bool hasMi = mi.IsMediumTransition();

                BVHBatchInput animBatch = new();
                Shape.CreateBatch(sh.name, sh.identity, sh.identity, sh.reverseOrientation,
                                  sh.parameters, textures.floatTextures, sh.loc,
                                  mtl, null, in mi, hasMi, alphaTex, animBatch);
                sh.parameters.ReportUnused();

                if (animBatch.TotalPrimitives == 0)
                    continue;

                Primitive prim = (animBatch.TotalPrimitives == 1 && animBatch.GenericPrimitives.Count == 1)
                    ? animBatch.GenericPrimitives[0]
                    : new BVHAggregate(animBatch);
                targetBatch.AddGeneric(new AnimatedPrimitive(prim, sh.renderFromObject));
            }
        }

        BVHBatchInput topBatch = new();
        List<DisplacedPlyJob> displacedJobs = [];

        LOG_VERBOSE($"Starting shapes");
        IngestShapesToBatch(shapes, shapeIndexToAreaLights, topBatch, allowParallel: true, displacedJobs);
        shapes.Clear();
        shapes.TrimExcess();

        IngestAnimatedShapesToBatch(animatedShapes, topBatch);
        animatedShapes.Clear();
        animatedShapes.TrimExcess();
        LOG_VERBOSE($"Finished shapes");

        // Instance definitions: ingest non-displaced defs in parallel, collect displaced PLYs from both
        // world shapes and instance definitions into a unified 4-stage parallel displacement pipeline,
        // then build small prototype BVHs (<= 32768 prims) in parallel and large prototype BVHs (> 32768)
        // sequentially so large prototypes unlock all cores for internal parallel BVH + MBVH8 build.
        LOG_VERBOSE($"Starting instances");
        Dictionary<string, Primitive?> instanceDefinitionPrims = new(instanceDefinitions.Count);
        if (instanceDefinitions.Count > 0)
        {
            List<KeyValuePair<string, InstanceDefinitionSceneEntity>> defList =
                [.. instanceDefinitions.OrderBy(kv => kv.Key, StringComparer.Ordinal)];
            int nDefs = defList.Count;
            BVHBatchInput?[] protoBatches = new BVHBatchInput?[nDefs];

            List<int> nonDispDefs = new(nDefs);
            List<int>? dispDefs = null;
            for (int i = 0; i < nDefs; ++i)
            {
                bool hasDisp = false;
                foreach (ShapeSceneEntity sh in defList[i].Value.shapes)
                {
                    if (HasDisplacement(sh)) { hasDisp = true; break; }
                }
                if (hasDisp)
                    (dispDefs ??= []).Add(i);
                else
                    nonDispDefs.Add(i);
            }

            void IngestProto(int idx, bool allowInnerPar, List<DisplacedPlyJob>? deferredDisplaced)
            {
                InstanceDefinitionSceneEntity def = defList[idx].Value;
                BVHBatchInput b = new();
                IngestShapesToBatch(def.shapes, null, b, allowParallel: allowInnerPar, deferredDisplaced);
                IngestAnimatedShapesToBatch(def.animatedShapes, b);
                protoBatches[idx] = b;
            }

            if (nonDispDefs.Count > 1 && canPar)
            {
                ParallelFor(0, nonDispDefs.Count, (long k) =>
                    IngestProto(nonDispDefs[(int)k], allowInnerPar: false, deferredDisplaced: null));
            }
            else
            {
                foreach (int idx in nonDispDefs)
                    IngestProto(idx, allowInnerPar: true, deferredDisplaced: null);
            }

            if (dispDefs != null)
            {
                foreach (int idx in dispDefs)
                    IngestProto(idx, allowInnerPar: true, deferredDisplaced: displacedJobs);
            }

            if (displacedJobs.Count > 0)
            {
                RunDisplacedPlyPipeline(displacedJobs);
                displacedJobs.Clear();
            }

            const long LargeProtoThreshold = 32768;
            Primitive?[] builtProtos = new Primitive?[nDefs];
            List<int> smallProtoIdx = [];
            List<int> largeProtoIdx = [];

            for (int i = 0; i < nDefs; ++i)
            {
                BVHBatchInput b = protoBatches[i]!;
                if (b.TotalPrimitives == 0)
                {
                    builtProtos[i] = null;
                    protoBatches[i] = null;
                }
                else if (b.TotalPrimitives == 1 && b.GenericPrimitives.Count == 1)
                {
                    builtProtos[i] = b.GenericPrimitives[0];
                    protoBatches[i] = null;
                }
                else if (b.TotalPrimitives <= LargeProtoThreshold)
                {
                    smallProtoIdx.Add(i);
                }
                else
                {
                    largeProtoIdx.Add(i);
                }
            }

            if (smallProtoIdx.Count > 1 && canPar)
            {
                ParallelFor(0, smallProtoIdx.Count, (long k) =>
                {
                    int idx = smallProtoIdx[(int)k];
                    builtProtos[idx] = new BVHAggregate(protoBatches[idx]!, allowParallel: false);
                    protoBatches[idx] = null;
                });
            }
            else
            {
                foreach (int idx in smallProtoIdx)
                {
                    builtProtos[idx] = new BVHAggregate(protoBatches[idx]!);
                    protoBatches[idx] = null;
                }
            }

            foreach (int idx in largeProtoIdx)
            {
                builtProtos[idx] = new BVHAggregate(protoBatches[idx]!);
                protoBatches[idx] = null;
            }

            for (int i = 0; i < nDefs; ++i)
                instanceDefinitionPrims[defList[i].Key] = builtProtos[i];
        }
        else if (displacedJobs.Count > 0)
        {
            RunDisplacedPlyPipeline(displacedJobs);
            displacedJobs.Clear();
        }

        instanceDefinitions.Clear();

        // Instances: static BVHAggregate prototypes go directly into HotInstanceEntry (TLAS -> BLAS)
        foreach (InstanceSceneEntity inst in instances)
        {
            if (!instanceDefinitionPrims.TryGetValue(inst.name, out Primitive? prim))
                ErrorExit(inst.loc, $"{inst.name}: object instance not defined");

            if (prim == null)
                continue;

            if (inst.staticTransform is { } transform)
            {
                if (prim is BVHAggregate childBvh && childBvh.MBVH is { IsEmpty: false } childTree)
                    topBatch.AddInstance(childTree, transform, transform.Apply(childTree.RootBounds));
                else
                    topBatch.AddGeneric(new TransformedPrimitive(prim, transform.Expand()));
            }
            else
            {
                topBatch.AddGeneric(new AnimatedPrimitive(prim, inst.renderFromInstanceAnim!));
            }
        }

        instances.Clear();
        instances.TrimExcess();
        instanceDefinitionPrims.Clear();
        LOG_VERBOSE($"Finished instances");

        // Top-level Accelerator
        Primitive? aggregate = null;
        LOG_VERBOSE($"Starting top-level accelerator");
        if (topBatch.TotalPrimitives > 0)
        {
            aggregate = BVHAggregate.Create(topBatch, accelerator.parameters);
            accelerator.parameters.ReportUnused();
        }
        // The regular CPU path already clears all build caches before rendering.
        if (Options.compactMeshes && Options.wavefront)
            BufferCaches.point3BufferCache.Clear();
        LastAggregateHasNullMaterial = hasNullMaterial;
        LOG_VERBOSE($"Finished top-level accelerator");
        return aggregate;
    }
#endif

    public Integrator CreateIntegrator(Camera camera, Sampler sampler, Primitive? accel, List<Light> lights) =>
        Integrator.Create(integrator.name, integrator.parameters, camera, sampler, accel, lights, filmColorSpace!,
                          integrator.loc);

    public NamedTextures CreateTextures()
    {
        NamedTextures textures = new();

        if (nMissingTextures > 0)
            ErrorExit($"{nMissingTextures} missing textures");

        // Consume futures
        LOG_VERBOSE($"Starting to consume texture futures");
        lock (textureMutex)
        {
            foreach ((string name, AsyncJob<FloatTexture> job) in floatTextureJobs)
                textures.floatTextures[name] = job.GetResult();
            floatTextureJobs.Clear();
            foreach ((string name, AsyncJob<SpectrumTexture> job) in spectrumTextureJobs)
                textures.albedoSpectrumTextures[name] = job.GetResult();
            spectrumTextureJobs.Clear();
        }
        LOG_VERBOSE($"Finished consuming texture futures");

        LOG_VERBOSE($"Starting to create remaining textures");
        // Create the other SpectrumTypes for the spectrum textures.
        foreach ((string name, TextureSceneEntity tex) in asyncSpectrumTextures)
        {
            Transform renderFromTexture = tex.renderFromObject.startTransform;
            // These are all image textures, so no textures are needed, as
            // earlier.
            TextureParameterDictionary texDict = new(tex.parameters, new NamedTextures());

            // These should be fast since they should hit the texture cache
            SpectrumTexture unboundedTex =
                SpectrumTexture.Create(tex.name, renderFromTexture, texDict, SpectrumType.Unbounded, tex.loc);
            SpectrumTexture illumTex =
                SpectrumTexture.Create(tex.name, renderFromTexture, texDict, SpectrumType.Illuminant, tex.loc);

            textures.unboundedSpectrumTextures[name] = unboundedTex;
            textures.illuminantSpectrumTextures[name] = illumTex;
        }

        // And do the rest serially
        foreach ((string name, TextureSceneEntity tex) in serialFloatTextures)
        {
            Transform renderFromTexture = tex.renderFromObject.startTransform;
            TextureParameterDictionary texDict = new(tex.parameters, textures);
            FloatTexture t = FloatTexture.Create(tex.name, renderFromTexture, texDict, tex.loc);
            textures.floatTextures[name] = t;
        }

        foreach ((string name, TextureSceneEntity tex) in serialSpectrumTextures)
        {
            if (tex.renderFromObject.IsAnimated())
                Warning(tex.loc, "Animated world to texture transform not supported. Using start transform.");

            Transform renderFromTexture = tex.renderFromObject.startTransform;
            TextureParameterDictionary texDict = new(tex.parameters, textures);
            SpectrumTexture albedoTex =
                SpectrumTexture.Create(tex.name, renderFromTexture, texDict, SpectrumType.Albedo, tex.loc);
            SpectrumTexture unboundedTex =
                SpectrumTexture.Create(tex.name, renderFromTexture, texDict, SpectrumType.Unbounded, tex.loc);
            SpectrumTexture illumTex =
                SpectrumTexture.Create(tex.name, renderFromTexture, texDict, SpectrumType.Illuminant, tex.loc);

            textures.albedoSpectrumTextures[name] = albedoTex;
            textures.unboundedSpectrumTextures[name] = unboundedTex;
            textures.illuminantSpectrumTextures[name] = illumTex;
        }

        LOG_VERBOSE($"Done creating textures");
        return textures;
    }

    public void AddFloatTexture(string name, TextureSceneEntity texture)
    {
        if (texture.renderFromObject.IsAnimated())
            Warning(texture.loc, "Animated world to texture transforms are not supported. " +
                                 "Using start transform.");

        lock (textureMutex)
        {
            if (texture.name != "imagemap" && texture.name != "ptex")
            {
                serialFloatTextures.Add((name, texture));
                return;
            }

            string filename = ResolveFilename(texture.parameters.GetOneString("filename", ""));
            if (filename.Length == 0)
            {
                Error(texture.loc, "\"string filename\" not provided for image texture.");
                ++nMissingTextures;
                return;
            }
            if (!FileExists(filename))
            {
                Error(texture.loc, $"{filename}: file not found.");
                ++nMissingTextures;
                return;
            }

            if (loadingTextureFilenames.Contains(filename))
            {
                serialFloatTextures.Add((name, texture));
                return;
            }
            loadingTextureFilenames.Add(filename);

            floatTextureJobs[name] = LoadImageAsync(filename, () =>
            {
                Transform renderFromTexture = texture.renderFromObject.startTransform;
                // Pass no textures, since they shouldn't be accessed anyway.
                TextureParameterDictionary texDict = new(texture.parameters, new NamedTextures());
                return FloatTexture.Create(texture.name, renderFromTexture, texDict, texture.loc);
            });
        }
    }

    public void AddSpectrumTexture(string name, TextureSceneEntity texture)
    {
        lock (textureMutex)
        {
            if (texture.name != "imagemap" && texture.name != "ptex")
            {
                serialSpectrumTextures.Add((name, texture));
                return;
            }

            string filename = ResolveFilename(texture.parameters.GetOneString("filename", ""));
            if (filename.Length == 0)
            {
                Error(texture.loc, "\"string filename\" not provided for image texture.");
                ++nMissingTextures;
                return;
            }
            if (!FileExists(filename))
            {
                Error(texture.loc, $"{filename}: file not found.");
                ++nMissingTextures;
                return;
            }

            if (loadingTextureFilenames.Contains(filename))
            {
                serialSpectrumTextures.Add((name, texture));
                return;
            }
            loadingTextureFilenames.Add(filename);

            asyncSpectrumTextures.Add((name, texture));

            spectrumTextureJobs[name] = LoadImageAsync(filename, () =>
            {
                Transform renderFromTexture = texture.renderFromObject.startTransform;
                // No textures, as with float textures.
                TextureParameterDictionary texDict = new(texture.parameters, new NamedTextures());
                // Only create SpectrumType::Albedo for now; will get the other two
                // types in CreateTextures().
                return SpectrumTexture.Create(texture.name, renderFromTexture, texDict, SpectrumType.Albedo,
                                              texture.loc);
            });
        }
    }

    public void AddLight(LightSceneEntity light)
    {
        Medium? lightMedium = GetMedium(light.medium, light.loc);
        lock (lightMutex)
        {
            if (light.renderFromObject.IsAnimated())
                Warning(light.loc, "Animated lights aren't supported. Using the start transform.");
            lights.Add(light);

            // A camera waiting for its medium may run this job itself.
            // Use the transform already passed to Camera.Create so a light
            // never waits for that camera to finish.
            CameraTransform cameraTransform = cameraEntity.cameraTransform;
            lightJobs.Add(RunAsync(() =>
                Light.Create(light.name, light.parameters, light.renderFromObject.startTransform,
                             cameraTransform, lightMedium, light.loc)));
        }
    }

    public int AddAreaLight(SceneEntity light)
    {
        lock (areaLightMutex)
        {
            areaLights.Add(light);
            return areaLights.Count - 1;
        }
    }

    public void AddShapes(IEnumerable<ShapeSceneEntity> s)
    {
        lock (shapeMutex)
            shapes.AddRange(s);
    }

    public void AddAnimatedShape(AnimatedShapeSceneEntity shape)
    {
        lock (animatedShapeMutex)
            animatedShapes.Add(shape);
    }

    public void AddInstanceDefinition(InstanceDefinitionSceneEntity instance)
    {
        lock (instanceDefinitionMutex)
            instanceDefinitions[instance.name] = instance;
    }

    public void AddInstanceUses(IEnumerable<InstanceSceneEntity> instanceUses)
    {
        lock (instanceUseMutex)
            instances.AddRange(instanceUses);
    }

    // (pbrt's Done() reports unused textures in code that's disabled.)
    public void Done() { }

    // Releases transient scene-parsing entity lists after the integrator and aggregate are built.
    internal void ReleaseBuildData()
    {
        shapes.Clear();
        shapes.TrimExcess();
        animatedShapes.Clear();
        animatedShapes.TrimExcess();
        instances.Clear();
        instances.TrimExcess();
        instanceDefinitions.Clear();
        media.Clear();
        lights.Clear();
        lights.TrimExcess();
        lock (materialMutex)
        {
            normalMapJobs.Clear();
            normalMaps.Clear();
            namedMaterials.Clear();
            namedMaterials.TrimExcess();
            materials.Clear();
            materials.TrimExcess();
        }
        lock (lightMutex)
        {
            lightJobs.Clear();
            lightJobs.TrimExcess();
        }
        lock (areaLightMutex)
        {
            areaLights.Clear();
            areaLights.TrimExcess();
        }
        lock (textureMutex)
        {
            serialFloatTextures.Clear();
            serialFloatTextures.TrimExcess();
            serialSpectrumTextures.Clear();
            serialSpectrumTextures.TrimExcess();
            asyncSpectrumTextures.Clear();
            asyncSpectrumTextures.TrimExcess();
            floatTextureJobs.Clear();
            spectrumTextureJobs.Clear();
            loadingTextureFilenames.Clear();
        }
        lock (mediaMutex)
        {
            mediumJobs.Clear();
            mediaMap.Clear();
        }
    }
}

// BasicSceneBuilder Definition
public sealed class BasicSceneBuilder : ParserTarget
{
    private static readonly StatCounter nObjectInstancesCreated = new("Scene/Object instances created");

    // BasicSceneBuilder::GraphicsState Definition
    private sealed class GraphicsState
    {
        private static readonly List<ParsedParameter> EmptyAttributes = [];
        private const byte AllAttributesShared = 0x1F;

        // Bitmask of which attribute lists are currently shared (Copy-on-Write).
        private byte sharedAttributesMask = AllAttributesShared;

        // GraphicsState Public Members
        public string currentInsideMedium = "", currentOutsideMedium = "";

        public int currentMaterialIndex = 0;
        public string currentMaterialName = "";

        public string areaLightName = "";
        public ParameterDictionary areaLightParams = new();
        public FileLoc areaLightLoc = new();

        public List<ParsedParameter> shapeAttributes = EmptyAttributes;
        public List<ParsedParameter> lightAttributes = EmptyAttributes;
        public List<ParsedParameter> materialAttributes = EmptyAttributes;
        public List<ParsedParameter> mediumAttributes = EmptyAttributes;
        public List<ParsedParameter> textureAttributes = EmptyAttributes;
        public bool reverseOrientation = false;
        public RGBColorSpace colorSpace = RGBColorSpace.sRGB;
        public TransformSet ctm;
        public uint activeTransformBits = AllTransformsBits;
        public Float transformStartTime = 0, transformEndTime = 1;

        // GraphicsState Public Methods
        public List<ParsedParameter> GetMutableAttributes(int kind)
        {
            byte bit = (byte)(1 << kind);
            switch (kind)
            {
                case 0:
                    if ((sharedAttributesMask & bit) != 0)
                    {
                        shapeAttributes = shapeAttributes.Count > 0 ? [.. shapeAttributes] : [];
                        sharedAttributesMask &= (byte)~bit;
                    }
                    return shapeAttributes;
                case 1:
                    if ((sharedAttributesMask & bit) != 0)
                    {
                        lightAttributes = lightAttributes.Count > 0 ? [.. lightAttributes] : [];
                        sharedAttributesMask &= (byte)~bit;
                    }
                    return lightAttributes;
                case 2:
                    if ((sharedAttributesMask & bit) != 0)
                    {
                        materialAttributes = materialAttributes.Count > 0 ? [.. materialAttributes] : [];
                        sharedAttributesMask &= (byte)~bit;
                    }
                    return materialAttributes;
                case 3:
                    if ((sharedAttributesMask & bit) != 0)
                    {
                        mediumAttributes = mediumAttributes.Count > 0 ? [.. mediumAttributes] : [];
                        sharedAttributesMask &= (byte)~bit;
                    }
                    return mediumAttributes;
                default:
                    if ((sharedAttributesMask & bit) != 0)
                    {
                        textureAttributes = textureAttributes.Count > 0 ? [.. textureAttributes] : [];
                        sharedAttributesMask &= (byte)~bit;
                    }
                    return textureAttributes;
            }
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void SetActiveTransforms(Transform tr)
        {
            if ((activeTransformBits & StartTransformBits) != 0)
                ctm[0] = tr;
            if ((activeTransformBits & EndTransformBits) != 0)
                ctm[1] = tr;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public void ConcatActiveTransforms(Transform right)
        {
            uint bits = activeTransformBits;
            if (bits == AllTransformsBits)
            {
                Transform t0 = ctm[0];
                Transform t1 = ctm[1];
                Transform n0 = t0 * right;
                ctm[0] = n0;
                ctm[1] = ReferenceEquals(t0, t1) ? n0 : t1 * right;
            }
            else
            {
                if ((bits & StartTransformBits) != 0)
                    ctm[0] = ctm[0] * right;
                if ((bits & EndTransformBits) != 0)
                    ctm[1] = ctm[1] * right;
            }
        }

        public GraphicsState Clone()
        {
            sharedAttributesMask = AllAttributesShared;
            return (GraphicsState)MemberwiseClone();
        }
    }

    // BasicSceneBuilder Private Members
    private static readonly Transform identityTransform = new();
    private readonly BasicScene scene;
    public enum BlockState { OptionsBlock, WorldBlock }
    internal BlockState currentBlock = BlockState.OptionsBlock;
    private GraphicsState graphicsState = new();
    private const int StartTransformBits = 1 << 0;
    private const int EndTransformBits = 1 << 1;
    private const int AllTransformsBits = (1 << TransformSet.MaxTransforms) - 1;
    private readonly Dictionary<string, TransformSet> namedCoordinateSystems = [];
    private Transform renderFromWorld = identityTransform;
    private Transform worldFromRender = identityTransform;
    private readonly InternCache<Transform> transformCache = new();
    private readonly List<GraphicsState> pushedGraphicsStates = [];
    private readonly List<(char, FileLoc)> pushStack = []; // 'a': attribute, 'o': object

    private sealed class ActiveInstanceDefinition(string name, FileLoc loc)
    {
        public readonly object mutex = new();
        public int activeImports = 1;
        public InstanceDefinitionSceneEntity entity = new(name, loc);
        public ActiveInstanceDefinition? parent = null;
    }

    private ActiveInstanceDefinition? activeInstanceDefinition = null;

    // Buffer these both to avoid mutex contention and so that they are
    // consistently ordered across runs.
    private List<ShapeSceneEntity> shapes = [];
    private List<InstanceSceneEntity> instanceUses = [];

    private readonly HashSet<string> namedMaterialNames = [], mediumNames = [];
    private readonly HashSet<string> floatTextureNames = [], spectrumTextureNames = [], instanceNames = [];
#pragma warning disable CS0414 // (unused in pbrt too)
    private int currentMaterialIndex = 0, currentLightIndex = -1;
#pragma warning restore CS0414
    private SceneEntity sampler = new();
    private SceneEntity film = new(), integrator = new(), filter = new(), accelerator = new();
    private CameraSceneEntity camera = new();

    // BasicSceneBuilder Private Methods
    private Transform RenderFromObject(int index) =>
        new(renderFromWorld.GetMatrix() * graphicsState.ctm[index].GetMatrix());

    private AnimatedTransform RenderFromObject() =>
        new(RenderFromObject(0), graphicsState.transformStartTime, RenderFromObject(1),
            graphicsState.transformEndTime);

    private bool CTMIsAnimated() => graphicsState.ctm.IsAnimated();

    // API State Macros
    private bool VERIFY_OPTIONS(string func, FileLoc loc)
    {
        if (currentBlock == BlockState.WorldBlock)
        {
            ErrorExit(loc, "Options cannot be set inside world block; " + $"\"{func}\" is not allowed.");
            return false;
        }
        return true;
    }

    private bool VERIFY_WORLD(string func, FileLoc loc)
    {
        if (currentBlock == BlockState.OptionsBlock)
        {
            ErrorExit(loc, "Scene description must be inside world block; " + $"\"{func}\" is not allowed.");
            return false;
        }
        return true;
    }

    // BasicSceneBuilder Method Definitions
    public BasicSceneBuilder(BasicScene scene)
    {
        this.scene = scene;
        // Set scene defaults
        camera.name = SceneEntity.internedStrings.Lookup("perspective");
        sampler.name = SceneEntity.internedStrings.Lookup("zsobol");
        filter.name = SceneEntity.internedStrings.Lookup("gaussian");
        integrator.name = SceneEntity.internedStrings.Lookup("volpath");
        accelerator.name = SceneEntity.internedStrings.Lookup("bvh");

        film.name = SceneEntity.internedStrings.Lookup("rgb");
        film.parameters = new ParameterDictionary([], RGBColorSpace.sRGB);

        ParameterDictionary dict = new([], RGBColorSpace.sRGB);
        currentMaterialIndex = scene.AddMaterial(new SceneEntity("diffuse", dict, new FileLoc()));
    }

    public override string ToString() =>
        $"[ BasicSceneBuilder camera: {camera} film: {film} sampler: {sampler} integrator: {integrator} " +
        $"filter: {filter} accelerator: {accelerator} ]";

    public override void ReverseOrientation(FileLoc loc)
    {
        if (!VERIFY_WORLD("ReverseOrientation", loc))
            return;
        graphicsState.reverseOrientation = !graphicsState.reverseOrientation;
    }

    public override void ColorSpace(string name, FileLoc loc)
    {
        if (RGBColorSpace.GetNamed(name) is RGBColorSpace cs)
            graphicsState.colorSpace = cs;
        else
            Error(loc, $"{name}: color space unknown");
    }

    public override void Identity(FileLoc loc) => graphicsState.SetActiveTransforms(identityTransform);

    public override void Translate(Float dx, Float dy, Float dz, FileLoc loc) =>
        graphicsState.ConcatActiveTransforms(Util.Translate(new Vector3f(dx, dy, dz)));

    public override void CoordinateSystem(string origName, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        namedCoordinateSystems[name] = graphicsState.ctm;
    }

    public override void CoordSysTransform(string origName, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        if (namedCoordinateSystems.TryGetValue(name, out TransformSet ts))
            graphicsState.ctm = ts;
        else
            Warning(loc, $"Couldn't find named coordinate system \"{name}\"");
    }

    public override void Camera(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, graphicsState.colorSpace);

        if (!VERIFY_OPTIONS("Camera", loc))
            return;

        TransformSet worldFromCamera = TransformSet.Inverse(graphicsState.ctm);
        namedCoordinateSystems["camera"] = worldFromCamera;

        // Pre-world media use the current rendering space. Set it for valid
        // cameras now but report an invalid transform only for the final one.
        CameraTransform? cameraTransform = CameraTransform.TryCreate(
            worldFromCamera, graphicsState.transformStartTime, graphicsState.transformEndTime);
        renderFromWorld = cameraTransform?.RenderFromWorld() ?? identityTransform;
        worldFromRender = Inverse(renderFromWorld);

        camera = new CameraSceneEntity(name, dict, loc, cameraTransform ?? new(), graphicsState.currentOutsideMedium)
        {
            invalidTransform = cameraTransform == null
        };
    }

    public override void AttributeBegin(FileLoc loc)
    {
        if (!VERIFY_WORLD("AttributeBegin", loc))
            return;
        pushedGraphicsStates.Add(graphicsState.Clone());
        pushStack.Add(('a', loc));
    }

    public override void AttributeEnd(FileLoc loc)
    {
        if (!VERIFY_WORLD("AttributeEnd", loc))
            return;
        // Issue error on unmatched _AttributeEnd_
        if (pushedGraphicsStates.Count == 0)
        {
            Error(loc, "Unmatched AttributeEnd encountered. Ignoring it.");
            return;
        }

        // NOTE: must keep the following consistent with code in ObjectEnd
        graphicsState = pushedGraphicsStates[^1];
        pushedGraphicsStates.RemoveAt(pushedGraphicsStates.Count - 1);

        if (pushStack[^1].Item1 == 'o')
            ErrorExitDeferred(loc, $"Mismatched nesting: open ObjectBegin from {pushStack[^1].Item2} at AttributeEnd");
        else
            CHECK_EQ(pushStack[^1].Item1, 'a');
        pushStack.RemoveAt(pushStack.Count - 1);
    }

    public override void Attribute(string target, List<ParsedParameter> attrib, FileLoc loc)
    {
        int kind;
        if (target == "shape")
            kind = 0;
        else if (target == "light")
            kind = 1;
        else if (target == "material")
            kind = 2;
        else if (target == "medium")
            kind = 3;
        else if (target == "texture")
            kind = 4;
        else
        {
            ErrorExitDeferred(loc, $"Unknown attribute target \"{target}\". Must be \"shape\", \"light\", " +
                                   "\"material\", \"medium\", or \"texture\".");
            return;
        }

        if (attrib.Count == 0)
            return;

        List<ParsedParameter> currentAttributes = graphicsState.GetMutableAttributes(kind);

        // Note that we hold on to the current color space and associate it
        // with the parameters...
        foreach (ParsedParameter p in attrib)
        {
            p.mayBeUnused = true;
            p.colorSpace = graphicsState.colorSpace;
            currentAttributes.Add(p);
        }
    }

    public override void Sampler(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, graphicsState.colorSpace);
        if (!VERIFY_OPTIONS("Sampler", loc))
            return;
        sampler = new SceneEntity(name, dict, loc);
    }

    public override void WorldBegin(FileLoc loc)
    {
        if (!VERIFY_OPTIONS("WorldBegin", loc))
            return;
        // Reset graphics state for _WorldBegin_
        currentBlock = BlockState.WorldBlock;
        for (int i = 0; i < TransformSet.MaxTransforms; ++i)
            graphicsState.ctm[i] = identityTransform;
        graphicsState.activeTransformBits = AllTransformsBits;
        namedCoordinateSystems["world"] = graphicsState.ctm;

        // Pass pre-_WorldBegin_ entities to _scene_
        scene.SetOptions(filter, film, camera, sampler, integrator, accelerator);
    }

    public override void MakeNamedMedium(string origName, List<ParsedParameter> parameters, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        // Issue error if medium _name_ is multiply defined
        if (mediumNames.Contains(name))
        {
            ErrorExitDeferred(loc, $"Named medium \"{name}\" redefined.");
            return;
        }
        mediumNames.Add(name);

        // Create _ParameterDictionary_ for medium and call _AddMedium()_
        ParameterDictionary dict = new(parameters, graphicsState.mediumAttributes, graphicsState.colorSpace);
        scene.AddMedium(new MediumSceneEntity(name, dict, loc, RenderFromObject()));
    }

    public override void LightSource(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        if (!VERIFY_WORLD("LightSource", loc))
            return;
        ParameterDictionary dict = new(parameters, graphicsState.lightAttributes, graphicsState.colorSpace);
        scene.AddLight(new LightSceneEntity(name, dict, loc, RenderFromObject(),
                                            graphicsState.currentOutsideMedium));
    }

#if !PBRT_FLOAT_AS_DOUBLE
    // Match CreateAggregate's eligibility. Shape attributes and area lights
    // need the full dictionary. A changed CTM always starts a new lookup.
    internal bool CanBatchCurves =>
        currentBlock == BlockState.WorldBlock && scene.accelerator.name == "bvh" &&
        System.Runtime.Intrinsics.X86.Avx2.IsSupported && System.Runtime.Intrinsics.X86.Fma.IsSupported &&
        graphicsState.shapeAttributes.Count == 0 && graphicsState.areaLightName.Length == 0 &&
        !CTMIsAnimated();

    private Transform? lastCurveCtm, lastCurveTransform, lastCurveInverse;

    internal bool TryAppendCurve(ReadOnlySpan<float> p, float width0, float width1, CurveType type, FileLoc loc)
    {
        GraphicsState g = graphicsState;
        if (!ReferenceEquals(lastCurveCtm, g.ctm[0]))
        {
            lastCurveCtm = g.ctm[0];
            lastCurveTransform = transformCache.Lookup(RenderFromObject(0));
            lastCurveInverse = transformCache.Lookup(Inverse(lastCurveTransform));
        }

        var list = activeInstanceDefinition?.entity.shapes ?? shapes;
        ShapeSceneEntity? last = list.Count > 0 ? list[^1] : null;
        if (last?.curves is not { } curves || curves.Type != type || curves.Count == ParsedCurves.Capacity ||
            !ReferenceEquals(last.renderFromObject, lastCurveTransform) || last.reverseOrientation != g.reverseOrientation ||
            last.materialIndex != g.currentMaterialIndex || last.materialName != g.currentMaterialName ||
            last.insideMedium != g.currentInsideMedium || last.outsideMedium != g.currentOutsideMedium)
        {
            curves = new ParsedCurves(type);
            list.Add(new ShapeSceneEntity("curve", new ParameterDictionary(), loc, lastCurveTransform!,
                lastCurveInverse!, g.reverseOrientation, g.currentMaterialIndex, g.currentMaterialName, -1,
                g.currentInsideMedium, g.currentOutsideMedium) { curves = curves });
        }
        curves.Append(p, width0, width1);
        return true;
    }
#endif

    public override void Shape(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        if (!VERIFY_WORLD("Shape", loc))
            return;

        ParameterDictionary dict = new(parameters, graphicsState.shapeAttributes, graphicsState.colorSpace);

        int areaLightIndex = -1;
        if (graphicsState.areaLightName.Length > 0)
        {
            areaLightIndex = scene.AddAreaLight(new SceneEntity(graphicsState.areaLightName,
                                                                graphicsState.areaLightParams,
                                                                graphicsState.areaLightLoc));
            if (activeInstanceDefinition != null)
                Warning(loc, "Area lights not supported with object instancing");
        }

        if (CTMIsAnimated())
        {
            AnimatedTransform renderFromShape = RenderFromObject();
            Transform identity = transformCache.Lookup(new Transform());

            AnimatedShapeSceneEntity entity = new(
                name, dict, loc, renderFromShape, identity, graphicsState.reverseOrientation,
                graphicsState.currentMaterialIndex, graphicsState.currentMaterialName, areaLightIndex,
                graphicsState.currentInsideMedium, graphicsState.currentOutsideMedium);

            if (activeInstanceDefinition != null)
                activeInstanceDefinition.entity.animatedShapes.Add(entity);
            else
                scene.AddAnimatedShape(entity);
        }
        else
        {
            Transform renderFromObject = transformCache.Lookup(RenderFromObject(0));
            Transform objectFromRender = transformCache.Lookup(Inverse(renderFromObject));

            ShapeSceneEntity entity = new(
                name, dict, loc, renderFromObject, objectFromRender, graphicsState.reverseOrientation,
                graphicsState.currentMaterialIndex, graphicsState.currentMaterialName, areaLightIndex,
                graphicsState.currentInsideMedium, graphicsState.currentOutsideMedium);
            if (activeInstanceDefinition != null)
                activeInstanceDefinition.entity.shapes.Add(entity);
            else
                shapes.Add(entity);
        }
    }

    public override void ObjectBegin(string origName, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);

        if (!VERIFY_WORLD("ObjectBegin", loc))
            return;
        pushedGraphicsStates.Add(graphicsState.Clone());

        pushStack.Add(('o', loc));

        if (activeInstanceDefinition != null)
        {
            ErrorExitDeferred(loc, "ObjectBegin called inside of instance definition");
            return;
        }

        if (instanceNames.Contains(name))
        {
            ErrorExitDeferred(loc, $"{name}: trying to redefine an object instance");
            return;
        }
        instanceNames.Add(name);

        activeInstanceDefinition = new ActiveInstanceDefinition(name, loc);
    }

    public override void ObjectEnd(FileLoc loc)
    {
        if (!VERIFY_WORLD("ObjectEnd", loc))
            return;
        if (activeInstanceDefinition == null)
        {
            ErrorExitDeferred(loc, "ObjectEnd called outside of instance definition");
            return;
        }
        if (activeInstanceDefinition.parent != null)
        {
            ErrorExitDeferred(loc, "ObjectEnd called inside Import for instance definition");
            return;
        }

        // NOTE: Must keep the following consistent with AttributeEnd
        graphicsState = pushedGraphicsStates[^1];
        pushedGraphicsStates.RemoveAt(pushedGraphicsStates.Count - 1);

        nObjectInstancesCreated.Inc();

        if (pushStack[^1].Item1 == 'a')
            ErrorExitDeferred(loc, $"Mismatched nesting: open AttributeBegin from {pushStack[^1].Item2} at ObjectEnd");
        else
            CHECK_EQ(pushStack[^1].Item1, 'o');
        pushStack.RemoveAt(pushStack.Count - 1);

        // Otherwise it will be taken care of in MergeImported()
        if (Interlocked.Decrement(ref activeInstanceDefinition.activeImports) == 0)
            scene.AddInstanceDefinition(activeInstanceDefinition.entity);

        activeInstanceDefinition = null;
    }

    public override void ObjectInstance(string origName, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        if (!VERIFY_WORLD("ObjectInstance", loc))
            return;

        if (activeInstanceDefinition != null)
        {
            ErrorExitDeferred(loc, "ObjectInstance can't be called inside instance definition");
            return;
        }

        if (CTMIsAnimated())
        {
            AnimatedTransform animatedRenderFromInstance = new(
                RenderFromObject(0) * worldFromRender, graphicsState.transformStartTime,
                RenderFromObject(1) * worldFromRender, graphicsState.transformEndTime);

            // For very small changes, animatedRenderFromInstance may have both
            // xforms equal even if CTMIsAnimated() has returned true. Fall
            // through to create a regular non-animated instance in that case.
            if (animatedRenderFromInstance.IsAnimated())
            {
                instanceUses.Add(new InstanceSceneEntity(name, loc, animatedRenderFromInstance));
                return;
            }
        }

        // Per-instance placements are usually unique. Interning would keep
        // every expanded transform alive alongside the compact representation.
        Transform renderFromInstance = RenderFromObject(0) * worldFromRender;
        instanceUses.Add(new InstanceSceneEntity(name, loc, renderFromInstance));
    }

    public override void EndOfFiles()
    {
        if (currentBlock != BlockState.WorldBlock)
            ErrorExitDeferred("End of files before \"WorldBegin\".");

        // Ensure there are no pushed graphics states
        while (pushedGraphicsStates.Count > 0)
        {
            ErrorExitDeferred("Missing end to AttributeBegin");
            pushedGraphicsStates.RemoveAt(pushedGraphicsStates.Count - 1);
        }

        if (errorExit)
            ErrorExit("Fatal errors during scene construction");

        if (shapes.Count > 0)
        {
            scene.AddShapes(shapes);
            shapes.Clear();
            shapes.TrimExcess();
        }
        if (instanceUses.Count > 0)
        {
            scene.AddInstanceUses(instanceUses);
            instanceUses.Clear();
            instanceUses.TrimExcess();
        }
        namedMaterialNames.Clear();
        floatTextureNames.Clear();
        spectrumTextureNames.Clear();

        scene.Done();
    }

    public BasicSceneBuilder CopyForImport()
    {
        BasicSceneBuilder importBuilder = new(scene)
        {
            renderFromWorld = renderFromWorld,
            worldFromRender = worldFromRender,
            graphicsState = graphicsState.Clone(),
            currentBlock = currentBlock
        };
        if (activeInstanceDefinition != null)
        {
            importBuilder.activeInstanceDefinition = new ActiveInstanceDefinition(
                activeInstanceDefinition.entity.name, activeInstanceDefinition.entity.loc);

            // Each parser joins its own imports before returning. Appending
            // to the root here would race the parser building that object.
            importBuilder.activeInstanceDefinition.parent = activeInstanceDefinition;
            Interlocked.Increment(ref activeInstanceDefinition.activeImports);
        }
        return importBuilder;
    }

    public void MergeImported(BasicSceneBuilder imported)
    {
        while (imported.pushedGraphicsStates.Count > 0)
        {
            ErrorExitDeferred("Missing end to AttributeBegin");
            imported.pushedGraphicsStates.RemoveAt(imported.pushedGraphicsStates.Count - 1);
        }

        errorExit |= imported.errorExit;

        if (imported.shapes.Count > 0)
        {
            scene.AddShapes(imported.shapes);
            imported.shapes.Clear();
            imported.shapes.TrimExcess();
        }
        if (imported.instanceUses.Count > 0)
        {
            scene.AddInstanceUses(imported.instanceUses);
            imported.instanceUses.Clear();
            imported.instanceUses.TrimExcess();
        }

        static void mergeVector<T>(List<T> @base, List<T> imported)
        {
            @base.AddRange(imported);
            imported.Clear();
        }
        if (imported.activeInstanceDefinition != null)
        {
            ActiveInstanceDefinition current = imported.activeInstanceDefinition;
            ActiveInstanceDefinition? parent = current.parent;
            CHECK(parent != null);

            lock (parent!.mutex)
            {
                mergeVector(parent.entity.shapes, current.entity.shapes);
                mergeVector(parent.entity.animatedShapes, current.entity.animatedShapes);

                if (Interlocked.Decrement(ref parent.activeImports) == 0)
                    scene.AddInstanceDefinition(parent.entity);
            }
        }

        void mergeSet(HashSet<string> @base, HashSet<string> imported, string name)
        {
            foreach (string item in imported)
            {
                if (@base.Contains(item))
                    ErrorExitDeferred($"{item}: multiply defined {name}.");
                @base.Add(item);
            }
            imported.Clear();
        }
        mergeSet(namedMaterialNames, imported.namedMaterialNames, "named material");
        mergeSet(floatTextureNames, imported.floatTextureNames, "texture");
        mergeSet(spectrumTextureNames, imported.spectrumTextureNames, "texture");
    }

    public override void Option(string name, string value, FileLoc loc)
    {
        string nName = normalizeArg(name);

        bool? parseBool()
        {
            if (value == "true")
                return true;
            else if (value == "false")
                return false;
            ErrorExitDeferred(loc, $"{value}: expected \"true\" or \"false\" for option value");
            return null;
        }
        string quoted()
        {
            if (value.Length < 3 || value[0] != '"' || value[^1] != '"')
                ErrorExitDeferred(loc, $"{value}: expected quoted string for option value");
            // (pbrt's substr() of a short value is empty or throws.)
            return value.Length >= 2 ? value[1..^1] : "";
        }

        if (nName == "disablepixeljitter")
            Options.disablePixelJitter = parseBool() ?? Options.disablePixelJitter;
        else if (nName == "disabletexturefiltering")
            Options.disableTextureFiltering = parseBool() ?? Options.disableTextureFiltering;
        else if (nName == "disablewavelengthjitter")
            Options.disableWavelengthJitter = parseBool() ?? Options.disableWavelengthJitter;
        else if (nName == "displacementedgescale")
        {
            if (!Atof(value, out Options.displacementEdgeScale))
                ErrorExitDeferred(loc, $"{value}: expected floating-point option value");
        }
        else if (nName == "msereferenceimage")
            Options.mseReferenceImage = quoted();
        else if (nName == "msereferenceout")
            Options.mseReferenceOutput = quoted();
        else if (nName == "rendercoordsys")
        {
            string renderCoordSys = quoted();
            if (renderCoordSys == "camera")
                Options.renderingSpace = RenderingCoordinateSystem.Camera;
            else if (renderCoordSys == "cameraworld")
                Options.renderingSpace = RenderingCoordinateSystem.CameraWorld;
            else if (renderCoordSys == "world")
                Options.renderingSpace = RenderingCoordinateSystem.World;
            else
                ErrorExit($"{renderCoordSys}: unknown rendering coordinate system.");
        }
        else if (nName == "seed")
            // std::atoi()
            Options.seed = Atoi(value, out int seed) ? seed : 0;
        else if (nName == "forcediffuse")
            Options.forceDiffuse = parseBool() ?? Options.forceDiffuse;
        else if (nName == "pixelstats")
            Options.recordPixelStatistics = parseBool() ?? Options.recordPixelStatistics;
        else if (nName == "wavefront")
            Options.wavefront = parseBool() ?? Options.wavefront;
        else
            ErrorExitDeferred(loc, $"{name}: unknown option");
    }

    public override void Transform(Float[] tr, FileLoc loc) =>
        graphicsState.SetActiveTransforms(Transpose(new Transform(new SquareMatrix4(tr))));

    public override void ConcatTransform(Float[] tr, FileLoc loc) =>
        graphicsState.ConcatActiveTransforms(Transpose(new Transform(new SquareMatrix4(tr))));

    // Do not normalize a zero vector or report a provisional camera error.
    // A singular matrix remains invalid through concatenation and named
    // coordinate systems. Identity or Transform can replace either endpoint.
    private void InvalidateCameraTransform() =>
        graphicsState.SetActiveTransforms(new Transform(SquareMatrix4.Zero(), SquareMatrix4.Zero()));

    public override void Rotate(Float angle, Float dx, Float dy, Float dz, FileLoc loc)
    {
        Vector3f axis = new(dx, dy, dz);
        if (currentBlock == BlockState.OptionsBlock && LengthSquared(axis) == 0)
            InvalidateCameraTransform();
        else
            graphicsState.ConcatActiveTransforms(Util.Rotate(angle, axis));
    }

    public override void Scale(Float sx, Float sy, Float sz, FileLoc loc) =>
        graphicsState.ConcatActiveTransforms(Util.Scale(sx, sy, sz));

    public override void LookAt(Float ex, Float ey, Float ez, Float lx, Float ly, Float lz, Float ux, Float uy,
                                Float uz, FileLoc loc)
    {
        static bool CanNormalize(Vector3f v)
        {
            Float len2 = LengthSquared(v);
            return len2 > 0 && Float.IsFinite(len2);
        }

        Point3f eye = new(ex, ey, ez), look = new(lx, ly, lz);
        Vector3f up = new(ux, uy, uz);
        if (currentBlock == BlockState.OptionsBlock &&
            (!CanNormalize(look - eye) || !CanNormalize(up) ||
             // Separately normalized multiples can round to nonparallel vectors.
             LengthSquared(CrossForDirection(up, look - eye)) == 0 ||
             !CanNormalize(Cross(Normalize(up), Normalize(look - eye)))))
            InvalidateCameraTransform();
        else
            graphicsState.ConcatActiveTransforms(Util.LookAt(eye, look, up));
    }

    public override void ActiveTransformAll(FileLoc loc) => graphicsState.activeTransformBits = AllTransformsBits;

    public override void ActiveTransformEndTime(FileLoc loc) =>
        graphicsState.activeTransformBits = EndTransformBits;

    public override void ActiveTransformStartTime(FileLoc loc) =>
        graphicsState.activeTransformBits = StartTransformBits;

    public override void TransformTimes(Float start, Float end, FileLoc loc)
    {
        if (!VERIFY_OPTIONS("TransformTimes", loc))
            return;
        graphicsState.transformStartTime = start;
        graphicsState.transformEndTime = end;
    }

    public override void PixelFilter(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, graphicsState.colorSpace);
        if (!VERIFY_OPTIONS("PixelFilter", loc))
            return;
        filter = new SceneEntity(name, dict, loc);
    }

    public override void Film(string type, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, graphicsState.colorSpace);
        if (!VERIFY_OPTIONS("Film", loc))
            return;
        film = new SceneEntity(type, dict, loc);
    }

    public override void Accelerator(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, graphicsState.colorSpace);
        if (!VERIFY_OPTIONS("Accelerator", loc))
            return;
        accelerator = new SceneEntity(name, dict, loc);
    }

    public override void Integrator(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        ParameterDictionary dict = new(parameters, graphicsState.colorSpace);

        if (!VERIFY_OPTIONS("Integrator", loc))
            return;
        integrator = new SceneEntity(name, dict, loc);
    }

    public override void MediumInterface(string origInsideName, string origOutsideName, FileLoc loc)
    {
        string insideName = NormalizeUTF8(origInsideName);
        string outsideName = NormalizeUTF8(origOutsideName);

        graphicsState.currentInsideMedium = insideName;
        graphicsState.currentOutsideMedium = outsideName;
    }

    public override void Texture(string origName, string type, string texname, List<ParsedParameter> parameters,
                                 FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        if (!VERIFY_WORLD("Texture", loc))
            return;

        ParameterDictionary dict = new(parameters, graphicsState.textureAttributes, graphicsState.colorSpace);

        if (type != "float" && type != "spectrum")
        {
            ErrorExitDeferred(loc, $"{type}: texture type unknown. Must be \"float\" or \"spectrum\".");
            return;
        }

        HashSet<string> names = type == "float" ? floatTextureNames : spectrumTextureNames;
        if (names.Contains(name))
        {
            ErrorExitDeferred(loc, $"Redefining texture \"{name}\".");
            return;
        }
        names.Add(name);

        if (type == "float")
            scene.AddFloatTexture(name, new TextureSceneEntity(texname, dict, loc, RenderFromObject()));
        else
            scene.AddSpectrumTexture(name, new TextureSceneEntity(texname, dict, loc, RenderFromObject()));
    }

    public override void Material(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        if (!VERIFY_WORLD("Material", loc))
            return;

        ParameterDictionary dict = new(parameters, graphicsState.materialAttributes, graphicsState.colorSpace);

        graphicsState.currentMaterialIndex = scene.AddMaterial(new SceneEntity(name, dict, loc));
        graphicsState.currentMaterialName = "";
    }

    public override void MakeNamedMaterial(string origName, List<ParsedParameter> parameters, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        if (!VERIFY_WORLD("MakeNamedMaterial", loc))
            return;

        ParameterDictionary dict = new(parameters, graphicsState.materialAttributes, graphicsState.colorSpace);

        if (namedMaterialNames.Contains(name))
        {
            ErrorExitDeferred(loc, $"{name}: named material redefined.");
            return;
        }
        namedMaterialNames.Add(name);

        scene.AddNamedMaterial(name, new SceneEntity("", dict, loc));
    }

    public override void NamedMaterial(string origName, FileLoc loc)
    {
        string name = NormalizeUTF8(origName);
        if (!VERIFY_WORLD("NamedMaterial", loc))
            return;
        graphicsState.currentMaterialName = name;
        graphicsState.currentMaterialIndex = -1;
    }

    public override void AreaLightSource(string name, List<ParsedParameter> parameters, FileLoc loc)
    {
        if (!VERIFY_WORLD("AreaLightSource", loc))
            return;
        graphicsState.areaLightName = name;
        graphicsState.areaLightParams = new ParameterDictionary(parameters, graphicsState.lightAttributes,
                                                                graphicsState.colorSpace);
        graphicsState.areaLightLoc = loc;
    }
}
