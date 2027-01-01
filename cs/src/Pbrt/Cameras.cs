// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/cameras.h and cameras.cpp
//
// pbrt's optional pRaster/pdf/rOut pointer outputs are out parameters (We()
// has an overload without pRaster). RealisticCamera's debugging helpers
// (DrawLensSystem, DrawRayPathFromFilm/Scene) print to stdout as pbrt's do,
// or to the given writer.

namespace Pbrt;

// CameraTransform Definition
public sealed class CameraTransform
{
    // CameraTransform Private Members
    private readonly AnimatedTransform renderFromCamera = new();
    private readonly Transform worldFromRender = new();
    private readonly bool renderFromCameraIsIdentity = true;

    // CameraTransform Public Methods
    public CameraTransform() { }

    // Check both endpoints, including the inverse actually accumulated
    // by the parser. A fresh inverse can differ from that stored matrix.
    private static bool ValidEndpoint(Transform worldFromCamera)
    {
        ref readonly SquareMatrix4 m = ref worldFromCamera.GetMatrix();
        ref readonly SquareMatrix4 ctm = ref worldFromCamera.GetInverseMatrix();
        if (!m.IsFinite() || !ctm.IsFinite() || Inverse(ctm) is not SquareMatrix4 inverse ||
            !inverse.IsFinite() || m[3, 3] == 0)
            return false;
        for (int i = 0; i < 3; ++i)
            if (!Float.IsFinite(m[i, 3] / m[3, 3]))
                return false;
        return true;
    }

    private static bool CanAnimate(Transform a, Transform b)
    {
        static bool CanDecompose(Transform t) =>
            t.TryDecompose(out _, out SquareMatrix4 r, out SquareMatrix4 s) && r.IsFinite() && s.IsFinite();
        return a == b || (CanDecompose(a) && CanDecompose(b));
    }

    internal static CameraTransform? TryCreate(TransformSet worldFromCamera, Float startTime, Float endTime)
    {
        Transform a = worldFromCamera[0], b = worldFromCamera[1];
        if (!ValidEndpoint(a) || !ValidEndpoint(b) || !CanAnimate(a, b))
            return null;
        CameraTransform result = new(new AnimatedTransform(a, startTime, b, endTime), true, out bool valid);
        return valid ? result : null;
    }

    public CameraTransform(AnimatedTransform worldFromCamera) : this(worldFromCamera, false, out _) { }

    private CameraTransform(AnimatedTransform worldFromCamera, bool validate, out bool valid)
    {
        valid = true;
        switch (Options.renderingSpace)
        {
            case RenderingCoordinateSystem.Camera:
            {
                // Compute _worldFromRender_ for camera-space rendering
                Float tMid = (worldFromCamera.startTime + worldFromCamera.endTime) / 2;
                worldFromRender = worldFromCamera.Interpolate(tMid);
                break;
            }
            case RenderingCoordinateSystem.CameraWorld:
            {
                // Compute _worldFromRender_ for camera-world space rendering
                Float tMid = (worldFromCamera.startTime + worldFromCamera.endTime) / 2;
                Point3f pCamera = worldFromCamera.Apply(new Point3f(0, 0, 0), tMid);
                worldFromRender = Translate(new Vector3f(pCamera));
                break;
            }
            case RenderingCoordinateSystem.World:
            {
                // Compute _worldFromRender_ for world-space rendering
                worldFromRender = new Transform();
                break;
            }
            default:
                LOG_FATAL("Unhandled rendering coordinate space");
                break;
        }
        LOG_VERBOSE($"World-space position: {worldFromRender.Apply(new Point3f(0, 0, 0))}");
        // Compute _renderFromCamera_ transformation
        Transform renderFromWorld = Inverse(worldFromRender);
        Transform rfc0 = renderFromWorld * worldFromCamera.startTransform;
        Transform rfc1 = renderFromWorld * worldFromCamera.endTransform;
        if (validate && (!rfc0.GetMatrix().IsFinite() || !rfc1.GetMatrix().IsFinite() ||
                         !rfc0.GetInverseMatrix().IsFinite() || !rfc1.GetInverseMatrix().IsFinite() ||
                         !CanAnimate(rfc0, rfc1)))
        {
            valid = false;
            return;
        }
        renderFromCamera = new AnimatedTransform(rfc0, worldFromCamera.startTime, rfc1, worldFromCamera.endTime);
        renderFromCameraIsIdentity = !renderFromCamera.IsAnimated() && renderFromCamera.startTransform.IsIdentity();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Point3f RenderFromCamera(Point3f p, Float time) =>
        renderFromCameraIsIdentity ? p : renderFromCamera.Apply(p, time);
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Point3f CameraFromRender(Point3f p, Float time) =>
        renderFromCameraIsIdentity ? p : renderFromCamera.ApplyInverse(p, time);
    public Point3f RenderFromWorld(Point3f p) => worldFromRender.ApplyInverse(p);

    public Transform RenderFromWorld() => Inverse(worldFromRender);
    public Transform CameraFromRender(Float time) => Inverse(renderFromCamera.Interpolate(time));
    public Transform CameraFromWorld(Float time) => Inverse(worldFromRender * renderFromCamera.Interpolate(time));

    public bool CameraFromRenderHasScale() => renderFromCamera.HasScale();

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Vector3f RenderFromCamera(Vector3f v, Float time) =>
        renderFromCameraIsIdentity ? v : renderFromCamera.Apply(v, time);
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Normal3f RenderFromCamera(Normal3f n, Float time) =>
        renderFromCameraIsIdentity ? n : renderFromCamera.Apply(n, time);
    // Even an identity transform offsets a ray by its origin error.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Ray RenderFromCamera(in Ray r) => renderFromCamera.Apply(r);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RayDifferential RenderFromCamera(in RayDifferential r) => renderFromCamera.Apply(r);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Vector3f CameraFromRender(Vector3f v, Float time) =>
        renderFromCameraIsIdentity ? v : renderFromCamera.ApplyInverse(v, time);
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Normal3f CameraFromRender(Normal3f v, Float time) =>
        renderFromCameraIsIdentity ? v : renderFromCamera.ApplyInverse(v, time);

    public AnimatedTransform RenderFromCamera() => renderFromCamera;
    public Transform WorldFromRender() => worldFromRender;

    public override string ToString() =>
        $"[ CameraTransform renderFromCamera: {renderFromCamera} worldFromRender: {worldFromRender} ]";
}

// CameraWiSample Definition
public struct CameraWiSample
{
    public SampledSpectrum Wi;
    public Vector3f wi;
    public Float pdf;
    // Reverse directional density at the sampled lens point, for BDPT.
    public Float pdfDir;
    public Point2f pRaster;
    public Interaction pRef, pLens;

    // CameraWiSample Public Methods
    public CameraWiSample(in SampledSpectrum Wi, Vector3f wi, Float pdf, Point2f pRaster, in Interaction pRef,
                          in Interaction pLens, Float pdfDir = 0)
    {
        this.Wi = Wi;
        this.wi = wi;
        this.pdf = pdf;
        this.pdfDir = pdfDir;
        this.pRaster = pRaster;
        this.pRef = pRef;
        this.pLens = pLens;
    }
}

// CameraRay Definition
public struct CameraRay
{
    public Ray ray;
    public SampledSpectrum weight = new(1);
    // A real lens computes this before transforming the ray to render space.
    public Float pdfDir;

    public CameraRay(in Ray ray) => this.ray = ray;

    public CameraRay(in Ray ray, in SampledSpectrum weight, Float pdfDir = 0)
    {
        this.ray = ray;
        this.weight = weight;
        this.pdfDir = pdfDir;
    }
}

// CameraRayDifferential Definition
public struct CameraRayDifferential
{
    public RayDifferential ray;
    public SampledSpectrum weight = new(1);
    // A real lens computes this before transforming the ray to render space.
    public Float pdfDir;

    public CameraRayDifferential(in RayDifferential ray) => this.ray = ray;

    public CameraRayDifferential(in RayDifferential ray, in SampledSpectrum weight, Float pdfDir = 0)
    {
        this.ray = ray;
        this.weight = weight;
        this.pdfDir = pdfDir;
    }
}

// CameraBaseParameters Definition
public struct CameraBaseParameters
{
    public CameraTransform cameraTransform = new();
    public Float shutterOpen = 0, shutterClose = 1;
    public Film film = null!;
    public Medium? medium = null;

    public CameraBaseParameters() { }

    // CameraBaseParameters Method Definitions
    public CameraBaseParameters(CameraTransform cameraTransform, Film film, Medium? medium,
                                ParameterDictionary parameters, FileLoc? loc)
    {
        this.cameraTransform = cameraTransform;
        this.film = film;
        this.medium = medium;
        shutterOpen = parameters.GetOneFloat("shutteropen", 0f);
        shutterClose = parameters.GetOneFloat("shutterclose", 1f);
        if (shutterClose < shutterOpen)
        {
            Warning(loc, $"Shutter close time {FloatToString(shutterClose)} < shutter open {FloatToString(shutterOpen)}.  Swapping them.");
            (shutterClose, shutterOpen) = (shutterOpen, shutterClose);
        }
    }
}

public abstract partial class Camera
{
    public virtual bool TryGenerateRay(in CameraSample sample, ref SampledWavelengths lambda, out CameraRay result)
    {
        CameraRay? cr = GenerateRay(sample, ref lambda);
        if (cr.HasValue)
        {
            result = cr.GetValueOrDefault();
            return true;
        }
        result = default;
        return false;
    }

    public virtual bool TryGenerateRayDifferential(in CameraSample sample, ref SampledWavelengths lambda,
                                                   out CameraRayDifferential result)
    {
        CameraRayDifferential? crd = GenerateRayDifferential(sample, ref lambda);
        if (crd.HasValue)
        {
            result = crd.GetValueOrDefault();
            return true;
        }
        result = default;
        return false;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static Float ComputeRayDiffScale(int samplesPerPixel) =>
        FMath.Max(.125f, 1 / FMath.Sqrt((Float)samplesPerPixel));

    public static Camera Create(string name, ParameterDictionary parameters, Medium? medium,
                                CameraTransform cameraTransform, Film film, FileLoc? loc)
    {
        Camera? camera = null;
        if (name == "perspective")
            camera = PerspectiveCamera.Create(parameters, cameraTransform, film, medium, loc);
        else if (name == "orthographic")
            camera = OrthographicCamera.Create(parameters, cameraTransform, film, medium, loc);
        else if (name == "realistic")
            camera = RealisticCamera.Create(parameters, cameraTransform, film, medium, loc);
        else if (name == "spherical")
            camera = SphericalCamera.Create(parameters, cameraTransform, film, medium, loc);
        else
            ErrorExit(loc, $"{name}: camera type unknown.");

        if (camera == null)
            ErrorExit(loc, $"{name}: unable to create camera.");

        parameters.ReportUnused();
        return camera!;
    }

    // The screen window that the projective cameras' Create() methods share.
    private protected static Bounds2f ScreenWindow(ParameterDictionary parameters, Film film, FileLoc? loc,
                                                   bool errorHasLoc = true)
    {
        Float frame = parameters.GetOneFloat("frameaspectratio",
                                             (Float)film.FullResolution().x / (Float)film.FullResolution().y);
        Bounds2f screen = new();
        if (frame > 1f)
        {
            screen.pMin.x = -frame;
            screen.pMax.x = frame;
            screen.pMin.y = -1f;
            screen.pMax.y = 1f;
        }
        else
        {
            screen.pMin.x = -1f;
            screen.pMax.x = 1f;
            screen.pMin.y = -1f / frame;
            screen.pMax.y = 1f / frame;
        }
        List<Float> sw = parameters.GetFloatArray("screenwindow");
        if (sw.Count != 0)
        {
            if (Options.fullscreen)
                Warning("\"screenwindow\" is ignored in fullscreen mode");
            else
            {
                if (sw.Count == 4)
                {
                    screen.pMin.x = sw[0];
                    screen.pMax.x = sw[1];
                    screen.pMin.y = sw[2];
                    screen.pMax.y = sw[3];
                }
                else
                    Error(errorHasLoc ? loc : null, "\"screenwindow\" should have four values");
            }
        }
        return screen;
    }
}

// CameraBase Definition
public abstract class CameraBase : Camera
{
    // CameraBase Protected Members
    protected CameraTransform cameraTransform;
    protected Float shutterOpen, shutterClose;
    protected Film film;
    protected Medium? medium;
    protected Vector3f minPosDifferentialX, minPosDifferentialY;
    protected Vector3f minDirDifferentialX, minDirDifferentialY;
    private int cachedSpp;
    private Float cachedSppScale;

    // CameraBase Public Methods
    public override Film GetFilm() => film;
    internal override bool HasMedium => medium != null;
    public override CameraTransform GetCameraTransform() => cameraTransform;

    public override Float SampleTime(Float u) => Lerp(u, shutterOpen, shutterClose);

    public override void InitMetadata(ImageMetadata metadata)
    {
        metadata.cameraFromWorld = cameraTransform.CameraFromWorld(shutterOpen).GetMatrix();
    }

    public override string ToString() =>
        $"cameraTransform: {cameraTransform} shutterOpen: {FloatToString(shutterOpen)} " +
        $"shutterClose: {FloatToString(shutterClose)} film: {film} " +
        $"medium: {medium?.ToString() ?? "(nullptr)"} minPosDifferentialX: {minPosDifferentialX} " +
        $"minPosDifferentialY: {minPosDifferentialY} minDirDifferentialX: {minDirDifferentialX} " +
        $"minDirDifferentialY: {minDirDifferentialY} ";

    public override void Approximate_dp_dxy(Point3f p, Normal3f n, Float time, int samplesPerPixel,
                                            out Vector3f dpdx, out Vector3f dpdy)
    {
        // Compute tangent plane equation for ray differential intersections
        Point3f pCamera = CameraFromRender(p, time);
        SquareMatrix4 downZFromCamera = RotateFromToMatrix(Normalize(new Vector3f(pCamera)), new Vector3f(0, 0, 1));
        SquareMatrix4 cameraFromDownZ = Transpose(downZFromCamera);
        Point3f pDownZ = ApplyMatrixPoint(in downZFromCamera, pCamera);
        Normal3f nDownZ = ApplyMatrixNormal(in cameraFromDownZ, CameraFromRender(n, time));
        Float d = nDownZ.z * pDownZ.z;

        // Find intersection points for approximated camera differential rays
        Ray xRay = new(new Point3f(0, 0, 0) + minPosDifferentialX, new Vector3f(0, 0, 1) + minDirDifferentialX);
        Float tx = -(Dot(nDownZ, new Vector3f(xRay.o)) - d) / Dot(nDownZ, xRay.d);
        Ray yRay = new(new Point3f(0, 0, 0) + minPosDifferentialY, new Vector3f(0, 0, 1) + minDirDifferentialY);
        Float ty = -(Dot(nDownZ, new Vector3f(yRay.o)) - d) / Dot(nDownZ, yRay.d);
        Point3f px = xRay.At(tx), py = yRay.At(ty);

        // Estimate $\dpdx$ and $\dpdy$ in tangent plane at intersection point
        Float sppScale;
        if (GetOptions().disablePixelJitter)
            sppScale = 1;
        else if (Volatile.Read(ref cachedSpp) == samplesPerPixel)
            sppScale = cachedSppScale;
        else
        {
            sppScale = ComputeRayDiffScale(samplesPerPixel);
            cachedSppScale = sppScale;
            Volatile.Write(ref cachedSpp, samplesPerPixel);
        }
        dpdx = sppScale * RenderFromCamera(ApplyMatrixVector(in cameraFromDownZ, px - pDownZ), time);
        dpdy = sppScale * RenderFromCamera(ApplyMatrixVector(in cameraFromDownZ, py - pDownZ), time);
    }

    public override SampledSpectrum We(in Ray ray, ref SampledWavelengths lambda) => We(ray, ref lambda, out _);

    // CameraBase Protected Methods
    // CameraBase Method Definitions
    protected CameraBase(CameraBaseParameters p)
    {
        cameraTransform = p.cameraTransform;
        shutterOpen = p.shutterOpen;
        shutterClose = p.shutterClose;
        film = p.film;
        medium = p.medium;
        if (cameraTransform.CameraFromRenderHasScale())
            Warning("Scaling detected in rendering space to camera space transformation!\n" +
                    "The system has numerous assumptions, implicit and explicit,\n" +
                    "that this transform will have no scale factors in it.\n" +
                    "Proceed at your own risk; your image may have errors or\n" +
                    "the system may crash as a result of this.");
    }

    // Applying a ray transform can move the origin slightly past the lens.
    protected static Float CameraOriginTolerance(in Ray ray) =>
        Gamma(32) * FMath.Max(1, MaxComponentValue(Abs(new Vector3f(ray.o))));

    protected static bool TryGenerateRayDifferential(Camera camera, in CameraSample sample,
                                                     ref SampledWavelengths lambda, out CameraRayDifferential result)
    {
        // Generate regular camera ray _cr_ for ray differential
        if (!camera.TryGenerateRay(in sample, ref lambda, out CameraRay cr))
        {
            result = default;
            return false;
        }
        RayDifferential rd = new(cr.ray);

        // Find camera ray after shifting one pixel in the $x$ direction
        bool hasRx = false;
        foreach (Float eps in (ReadOnlySpan<Float>)[.05f, -.05f])
        {
            CameraSample sshift = sample;
            sshift.pFilm.x += eps;
            // Try to generate ray with _sshift_ and compute $x$ differential
            if (camera.TryGenerateRay(in sshift, ref lambda, out CameraRay r))
            {
                rd.rxOrigin = rd.o + (r.ray.o - rd.o) / eps;
                rd.rxDirection = rd.d + (r.ray.d - rd.d) / eps;
                hasRx = true;
                break;
            }
        }

        // Find camera ray after shifting one pixel in the $y$ direction
        bool hasRy = false;
        foreach (Float eps in (ReadOnlySpan<Float>)[.05f, -.05f])
        {
            CameraSample sshift = sample;
            sshift.pFilm.y += eps;
            if (camera.TryGenerateRay(in sshift, ref lambda, out CameraRay r))
            {
                rd.ryOrigin = rd.o + (r.ray.o - rd.o) / eps;
                rd.ryDirection = rd.d + (r.ray.d - rd.d) / eps;
                hasRy = true;
                break;
            }
        }

        // Return approximate ray differential and weight
        rd.hasDifferentials = hasRx && hasRy;
        result = new CameraRayDifferential(rd, cr.weight, cr.pdfDir);
        return true;
    }

    protected static CameraRayDifferential? GenerateRayDifferential(Camera camera, CameraSample sample,
                                                                    ref SampledWavelengths lambda) =>
        TryGenerateRayDifferential(camera, in sample, ref lambda, out CameraRayDifferential crd) ? crd : null;

    protected Ray RenderFromCamera(in Ray r) => cameraTransform.RenderFromCamera(r);
    protected RayDifferential RenderFromCamera(in RayDifferential r) => cameraTransform.RenderFromCamera(r);
    protected Vector3f RenderFromCamera(Vector3f v, Float time) => cameraTransform.RenderFromCamera(v, time);
    protected Normal3f RenderFromCamera(Normal3f v, Float time) => cameraTransform.RenderFromCamera(v, time);
    protected Point3f RenderFromCamera(Point3f p, Float time) => cameraTransform.RenderFromCamera(p, time);
    protected Vector3f CameraFromRender(Vector3f v, Float time) => cameraTransform.CameraFromRender(v, time);
    protected Normal3f CameraFromRender(Normal3f v, Float time) => cameraTransform.CameraFromRender(v, time);
    protected Point3f CameraFromRender(Point3f p, Float time) => cameraTransform.CameraFromRender(p, time);

    protected void FindMinimumDifferentials(Camera camera)
    {
        minPosDifferentialX = minPosDifferentialY = minDirDifferentialX = minDirDifferentialY =
            new Vector3f(Infinity, Infinity, Infinity);
        bool haveDifferentials = false;

        CameraSample sample = new() { pLens = new Point2f(0.5f, 0.5f), time = 0.5f };
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);

        int n = 512;
        for (int i = 0; i < n; ++i)
        {
            sample.pFilm.x = (Float)i / (n - 1) * film.FullResolution().x;
            sample.pFilm.y = (Float)i / (n - 1) * film.FullResolution().y;

            CameraRayDifferential? crd = camera.GenerateRayDifferential(sample, ref lambda);
            if (crd is not { } c || !c.ray.hasDifferentials)
                continue;

            haveDifferentials = true;
            RayDifferential ray = c.ray;
            Vector3f dox = CameraFromRender(ray.rxOrigin - ray.o, ray.time);
            if (Length(dox) < Length(minPosDifferentialX))
                minPosDifferentialX = dox;
            Vector3f doy = CameraFromRender(ray.ryOrigin - ray.o, ray.time);
            if (Length(doy) < Length(minPosDifferentialY))
                minPosDifferentialY = doy;

            ray.d = Normalize(ray.d);
            ray.rxDirection = Normalize(ray.rxDirection);
            ray.ryDirection = Normalize(ray.ryDirection);

            Frame f = Frame.FromZ(ray.d);
            Vector3f df = f.ToLocal(ray.d);  // should be (0, 0, 1);
            Vector3f dxf = Normalize(f.ToLocal(ray.rxDirection));
            Vector3f dyf = Normalize(f.ToLocal(ray.ryDirection));

            if (Length(dxf - df) < Length(minDirDifferentialX))
                minDirDifferentialX = dxf - df;
            if (Length(dyf - df) < Length(minDirDifferentialY))
                minDirDifferentialY = dyf - df;
        }

        // A narrow aperture can admit primary rays but no complete probe pair.
        if (!haveDifferentials)
            minPosDifferentialX = minPosDifferentialY = minDirDifferentialX = minDirDifferentialY = default;

        LOG_VERBOSE($"Camera min pos differentials: {minPosDifferentialX}, {minPosDifferentialY}");
        LOG_VERBOSE($"Camera min dir differentials: {minDirDifferentialX}, {minDirDifferentialY}");
    }
}

// ProjectiveCamera Definition
public abstract class ProjectiveCamera : CameraBase
{
    // ProjectiveCamera Protected Members
    protected Transform screenFromCamera, cameraFromRaster;
    protected Transform rasterFromScreen, screenFromRaster;
    protected Float lensRadius, focalDistance;

    // ProjectiveCamera Public Methods
    // ProjectiveCamera Method Definitions
    public override void InitMetadata(ImageMetadata metadata)
    {
        metadata.cameraFromWorld = cameraTransform.CameraFromWorld(shutterOpen).GetMatrix();

        // TODO: double check this
        Transform NDCFromWorld = Translate(new Vector3f(0.5f, 0.5f, 0.5f)) * Scale(0.5f, 0.5f, 0.5f) *
                                 screenFromCamera * new Transform(metadata.cameraFromWorld.Value);
        metadata.NDCFromWorld = NDCFromWorld.GetMatrix();

        base.InitMetadata(metadata);
    }

    public string BaseToString() =>
        base.ToString() +
        $"screenFromCamera: {screenFromCamera} cameraFromRaster: {cameraFromRaster} " +
        $"rasterFromScreen: {rasterFromScreen} screenFromRaster: {screenFromRaster} " +
        $"lensRadius: {FloatToString(lensRadius)} focalDistance: {FloatToString(focalDistance)}";

    protected ProjectiveCamera(CameraBaseParameters baseParameters, Transform screenFromCamera,
                               Bounds2f screenWindow, Float lensRadius, Float focalDistance)
        : base(baseParameters)
    {
        this.screenFromCamera = screenFromCamera;
        this.lensRadius = lensRadius;
        this.focalDistance = focalDistance;
        // Compute projective camera transformations
        // Compute projective camera screen transformations
        Transform NDCFromScreen =
            Scale(1 / (screenWindow.pMax.x - screenWindow.pMin.x), 1 / (screenWindow.pMax.y - screenWindow.pMin.y), 1) *
            Translate(new Vector3f(-screenWindow.pMin.x, -screenWindow.pMax.y, 0));
        Transform rasterFromNDC = Scale(film.FullResolution().x, -film.FullResolution().y, 1);
        rasterFromScreen = rasterFromNDC * NDCFromScreen;
        screenFromRaster = Inverse(rasterFromScreen);

        cameraFromRaster = Inverse(screenFromCamera) * screenFromRaster;
    }
}

// OrthographicCamera Definition
public sealed class OrthographicCamera : ProjectiveCamera
{
    // OrthographicCamera Private Members
    private readonly Vector3f dxCamera, dyCamera;

    internal bool HasDeltaDirection => lensRadius <= 0;
    internal Float ImageArea { get; }

    // OrthographicCamera Public Methods
    public OrthographicCamera(CameraBaseParameters baseParameters, Bounds2f screenWindow, Float lensRadius,
                              Float focalDist)
        : base(baseParameters, Orthographic(0, 1), screenWindow, lensRadius, focalDist)
    {
        ImageArea = FMath.Abs(screenWindow.Area());
        // Compute differential changes in origin for orthographic camera rays
        dxCamera = cameraFromRaster.Apply(new Vector3f(1, 0, 0));
        dyCamera = cameraFromRaster.Apply(new Vector3f(0, 1, 0));

        if (HasDeltaDirection)
        {
            minDirDifferentialX = minDirDifferentialY = default;
            minPosDifferentialX = dxCamera;
            minPosDifferentialY = dyCamera;
        }
        else
            FindMinimumDifferentials(this);
    }

    // OrthographicCamera Method Definitions
    public override bool TryGenerateRay(in CameraSample sample, ref SampledWavelengths lambda, out CameraRay result)
    {
        // Compute raster and camera sample positions
        Point3f pFilm = new(sample.pFilm.x, sample.pFilm.y, 0);
        Point3f pCamera = cameraFromRaster.Apply(pFilm);

        Ray ray = new(pCamera, new Vector3f(0, 0, 1), SampleTime(sample.time), medium);
        // Modify ray for depth of field
        if (lensRadius > 0)
        {
            // Sample point on lens
            Point2f pLens = lensRadius * SampleUniformDiskConcentric(sample.pLens);

            // Compute point on plane of focus
            Float ft = focalDistance / ray.d.z;
            Point3f pFocus = ray.At(ft);

            // Update ray for effect of lens
            ray.o = new Point3f(pLens.x, pLens.y, 0);
            ray.d = Normalize(pFocus - ray.o);
        }

        result = new CameraRay(RenderFromCamera(ray));
        return true;
    }

    public override CameraRay? GenerateRay(CameraSample sample, ref SampledWavelengths lambda) =>
        TryGenerateRay(in sample, ref lambda, out CameraRay cr) ? cr : null;

    public override bool TryGenerateRayDifferential(in CameraSample sample, ref SampledWavelengths lambda,
                                                    out CameraRayDifferential result)
    {
        // Compute main orthographic viewing ray
        // Compute raster and camera sample positions
        Point3f pFilm = new(sample.pFilm.x, sample.pFilm.y, 0);
        Point3f pCamera = cameraFromRaster.Apply(pFilm);

        RayDifferential ray = new(pCamera, new Vector3f(0, 0, 1), SampleTime(sample.time), medium);
        // Modify ray for depth of field and compute ray differentials
        if (lensRadius > 0)
        {
            // Sample point on lens ONCE for both primary ray and differentials
            Point2f pLens = lensRadius * SampleUniformDiskConcentric(sample.pLens);

            // Compute point on plane of focus
            Float ft = focalDistance / ray.d.z;
            Point3f pFocus = ray.At(ft);

            // Keep the offset rays on the same lens sample and focus plane.
            ray.o = new Point3f(pLens.x, pLens.y, 0);
            ray.d = Normalize(pFocus - ray.o);
            ray.rxOrigin = ray.ryOrigin = ray.o;
            ray.rxDirection = Normalize(pFocus + dxCamera - ray.o);
            ray.ryDirection = Normalize(pFocus + dyCamera - ray.o);
        }
        else
        {
            ray.rxOrigin = ray.o + dxCamera;
            ray.ryOrigin = ray.o + dyCamera;
            ray.rxDirection = ray.ryDirection = ray.d;
        }

        ray.hasDifferentials = true;
        result = new CameraRayDifferential(RenderFromCamera(ray));
        return true;
    }

    public override CameraRayDifferential? GenerateRayDifferential(CameraSample sample, ref SampledWavelengths lambda) =>
        TryGenerateRayDifferential(in sample, ref lambda, out CameraRayDifferential crd) ? crd : null;

    public static OrthographicCamera Create(ParameterDictionary parameters, CameraTransform cameraTransform,
                                            Film film, Medium? medium, FileLoc? loc)
    {
        CameraBaseParameters cameraBaseParameters = new(cameraTransform, film, medium, parameters, loc);

        Float lensradius = parameters.GetOneFloat("lensradius", 0f);
        Float focaldistance = parameters.GetOneFloat("focaldistance", 1e6f);
        // (pbrt reports a bad "screenwindow" without the file location here)
        Bounds2f screen = ScreenWindow(parameters, film, loc, errorHasLoc: false);
        return new OrthographicCamera(cameraBaseParameters, screen, lensradius, focaldistance);
    }

    private Float EvaluateRay(in Ray ray, out Point2f raster, out Float pdfPos, out Float pdfDir)
    {
        pdfPos = pdfDir = 0;
        raster = default;
        Transform fromRender = cameraTransform.CameraFromRender(ray.time);
        Point3f o = fromRender.Apply(ray.o);
        Vector3f d = SurfaceInteraction.NormalizeSurfaceVector(fromRender.Apply(ray.d));
        Float tolerance = CameraOriginTolerance(ray);
        if (FMath.Abs(o.z) > tolerance || !(ImageArea > 0))
            return 0;

        Point3f pFilm = o;
        Float pPos, pDir, cosTheta;
        if (HasDeltaDirection)
        {
            if (!(d.z > 0) || FMath.Abs(d.x) > Gamma(32) || FMath.Abs(d.y) > Gamma(32))
                return 0;
            pPos = 1 / ImageArea;
            pDir = cosTheta = 1;
        }
        else
        {
            // Project the screen window at the focus plane to solid angle.
            if (!(d.z * focalDistance > 0) || Sqr(o.x) + Sqr(o.y) > Sqr(lensRadius + tolerance))
                return 0;
            Float t = (focalDistance - o.z) / d.z;
            if (!IsFinite(t))
                return 0;
            pFilm = o + t * d;
            cosTheta = FMath.Abs(d.z);
            pPos = 1 / (Pi * Sqr(lensRadius));
            pDir = Sqr(focalDistance / cosTheta) / (ImageArea * cosTheta);
        }

        Point3f p = cameraFromRaster.ApplyInverse(pFilm);
        raster = new Point2f(p.x, p.y);
        Float importance = pPos * pDir / cosTheta;
        if (!Inside(raster, film.SampleBounds()) || !(importance > 0) || !IsFinite(importance))
            return 0;
        pdfPos = pPos;
        pdfDir = pDir;
        return importance;
    }

    public override SampledSpectrum We(in Ray ray, ref SampledWavelengths lambda, out Point2f pRasterOut) =>
        new(EvaluateRay(ray, out pRasterOut, out _, out _));

    public override void PDF_We(in Ray ray, out Float pdfPos, out Float pdfDir) =>
        EvaluateRay(ray, out _, out pdfPos, out pdfDir);

    public override CameraWiSample? SampleWi(in Interaction @ref, Point2f u, ref SampledWavelengths lambda)
    {
        Transform toRender = cameraTransform.RenderFromCamera().Interpolate(@ref.time);
        Vector3f n = Normalize(toRender.Apply(new Vector3f(0, 0, 1)));
        Point3f pLens;
        Vector3f wi;
        Float pdf = 1;
        if (HasDeltaDirection)
        {
            // Exactly one parallel ray reaches the reference point.
            Point3f p = toRender.ApplyInverse(@ref.p());
            if (!(p.z > 0))
                return null;
            wi = -n;
            pLens = toRender.Apply(new Point3f(p.x, p.y, 0));
        }
        else
        {
            Point2f disk = lensRadius * SampleUniformDiskConcentric(u);
            pLens = toRender.Apply(new Point3f(disk.x, disk.y, 0));
            if (focalDistance < 0)
                n = -n;
            wi = pLens - @ref.p();
            Float dist2 = LengthSquared(wi);
            if (!(dist2 > 0) || !IsFinite(dist2))
                return null;
            wi /= FMath.Sqrt(dist2);
            Float cosTheta = -Dot(n, wi);
            if (!(cosTheta > 0))
                return null;
            pdf = dist2 / (cosTheta * Pi * Sqr(lensRadius));
            if (!(pdf > 0) || !IsFinite(pdf))
                return null;
        }

        Interaction lens = new(pLens, new Normal3f(n), @ref.time, medium);
        SampledSpectrum Wi = new(EvaluateRay(lens.SpawnRay(-wi), out Point2f raster, out _, out Float pdfDir));
        if (!Wi)
            return null;
        return new CameraWiSample(Wi, wi, pdf, raster, @ref, lens, pdfDir);
    }

    public override string ToString() =>
        $"[ OrthographicCamera {BaseToString()} dxCamera: {dxCamera} dyCamera: {dyCamera} ]";
}

// PerspectiveCamera Definition
public sealed class PerspectiveCamera : ProjectiveCamera
{
    // PerspectiveCamera Private Members
    private readonly Vector3f dxCamera, dyCamera;
    private readonly Float A;

    // PerspectiveCamera Public Methods
    public PerspectiveCamera(CameraBaseParameters baseParameters, Float fov, Bounds2f screenWindow,
                             Float lensRadius, Float focalDist)
        : base(baseParameters, Perspective(fov, 1e-2f, 1000f), screenWindow, lensRadius, focalDist)
    {
        // Compute differential changes in origin for perspective camera rays
        dxCamera = cameraFromRaster.Apply(new Point3f(1, 0, 0)) - cameraFromRaster.Apply(new Point3f(0, 0, 0));
        dyCamera = cameraFromRaster.Apply(new Point3f(0, 1, 0)) - cameraFromRaster.Apply(new Point3f(0, 0, 0));

        // Compute image plane area at $z=1$ for _PerspectiveCamera_
        Point2i res = film.FullResolution();
        Point3f pMin = cameraFromRaster.Apply(new Point3f(0, 0, 0));
        Point3f pMax = cameraFromRaster.Apply(new Point3f(res.x, res.y, 0));
        pMin /= pMin.z;
        pMax /= pMax.z;
        A = FMath.Abs((pMax.x - pMin.x) * (pMax.y - pMin.y));

        // Compute minimum differentials for _PerspectiveCamera_
        FindMinimumDifferentials(this);
    }

    // Use the CPU reference's length reduction for raster directions. Their
    // final bits can determine the random stream inside a layered BSDF.
    private static Vector3f PerspectiveDirection(Vector3f v) =>
        Normalize(v);

    // PerspectiveCamera Method Definitions
    public override bool TryGenerateRay(in CameraSample sample, ref SampledWavelengths lambda, out CameraRay result)
    {
        // Compute raster and camera sample positions
        Point3f pFilm = new(sample.pFilm.x, sample.pFilm.y, 0);
        Point3f pCamera = cameraFromRaster.Apply(pFilm);

        Ray ray = new(new Point3f(0, 0, 0), PerspectiveDirection(new Vector3f(pCamera)), SampleTime(sample.time), medium);
        // Modify ray for depth of field
        if (lensRadius > 0)
        {
            // Sample point on lens
            Point2f pLens = lensRadius * SampleUniformDiskConcentric(sample.pLens);

            // Compute point on plane of focus
            Float ft = focalDistance / ray.d.z;
            Point3f pFocus = ray.At(ft);

            // Update ray for effect of lens
            ray.o = new Point3f(pLens.x, pLens.y, 0);
            ray.d = Normalize(pFocus - ray.o);
        }

        result = new CameraRay(RenderFromCamera(ray));
        return true;
    }

    public override CameraRay? GenerateRay(CameraSample sample, ref SampledWavelengths lambda) =>
        TryGenerateRay(in sample, ref lambda, out CameraRay cr) ? cr : null;

    public override bool TryGenerateRayDifferential(in CameraSample sample, ref SampledWavelengths lambda,
                                                    out CameraRayDifferential result)
    {
        // Compute raster and camera sample positions
        Point3f pFilm = new(sample.pFilm.x, sample.pFilm.y, 0);
        Point3f pCamera = cameraFromRaster.Apply(pFilm);
        Vector3f dir = PerspectiveDirection(new Vector3f(pCamera));
        RayDifferential ray = new(new Point3f(0, 0, 0), dir, SampleTime(sample.time), medium);
        // Modify ray for depth of field and compute offset rays for differentials
        if (lensRadius > 0)
        {
            // Sample point on lens ONCE for both primary ray and differentials
            Point2f pLens = lensRadius * SampleUniformDiskConcentric(sample.pLens);
            Point3f lensOrigin = new(pLens.x, pLens.y, 0);

            // Compute point on plane of focus
            Float ft = focalDistance / ray.d.z;
            Point3f pFocus = ray.At(ft);

            // Update ray for effect of lens
            ray.o = lensOrigin;
            ray.d = Normalize(pFocus - ray.o);

            // Compute $x$ ray differential for _PerspectiveCamera_ with lens
            Vector3f dx = PerspectiveDirection(new Vector3f(pCamera + dxCamera));
            ft = focalDistance / dx.z;
            pFocus = new Point3f(0, 0, 0) + (ft * dx);
            ray.rxOrigin = lensOrigin;
            ray.rxDirection = Normalize(pFocus - lensOrigin);

            // Compute $y$ ray differential for _PerspectiveCamera_ with lens
            Vector3f dy = PerspectiveDirection(new Vector3f(pCamera + dyCamera));
            ft = focalDistance / dy.z;
            pFocus = new Point3f(0, 0, 0) + (ft * dy);
            ray.ryOrigin = lensOrigin;
            ray.ryDirection = Normalize(pFocus - lensOrigin);
        }
        else
        {
            ray.rxOrigin = ray.ryOrigin = ray.o;
            ray.rxDirection = PerspectiveDirection(new Vector3f(pCamera) + dxCamera);
            ray.ryDirection = PerspectiveDirection(new Vector3f(pCamera) + dyCamera);
        }

        ray.hasDifferentials = true;
        result = new CameraRayDifferential(RenderFromCamera(ray));
        return true;
    }

    public override CameraRayDifferential? GenerateRayDifferential(CameraSample sample, ref SampledWavelengths lambda) =>
        TryGenerateRayDifferential(in sample, ref lambda, out CameraRayDifferential crd) ? crd : null;

    public override string ToString() =>
        $"[ PerspectiveCamera {BaseToString()} dxCamera: {dxCamera} dyCamera: {dyCamera} " +
        $"A: {FloatToString(A)} ]";

    public static PerspectiveCamera Create(ParameterDictionary parameters, CameraTransform cameraTransform,
                                           Film film, Medium? medium, FileLoc? loc)
    {
        CameraBaseParameters cameraBaseParameters = new(cameraTransform, film, medium, parameters, loc);

        Float lensradius = parameters.GetOneFloat("lensradius", 0f);
        Float focaldistance = parameters.GetOneFloat("focaldistance", 1e6f);
        Bounds2f screen = ScreenWindow(parameters, film, loc);
        Float fov = parameters.GetOneFloat("fov", 90f);
        return new PerspectiveCamera(cameraBaseParameters, fov, screen, lensradius, focaldistance);
    }

    private Float EvaluateRay(in Ray ray, out Point2f raster, out Float pdfPos, out Float pdfDir)
    {
        raster = default;
        pdfPos = pdfDir = 0;
        // An off-axis window or finite aperture need not fit the cone through
        // one corner. Test the actual point on the raster.
        Float cosTheta = Dot(ray.d, RenderFromCamera(new Vector3f(0, 0, 1), ray.time));
        if (!(cosTheta > 0))
            return 0;
        Float t = (lensRadius > 0 ? focalDistance : 1) / cosTheta;
        if (!IsFinite(t))
            return 0;
        Point3f p = cameraFromRaster.ApplyInverse(CameraFromRender(ray.At(t), ray.time));
        raster = new Point2f(p.x, p.y);
        if (!Inside(raster, film.SampleBounds()))
            return 0;

        Float lensArea = lensRadius != 0 ? Pi * Sqr(lensRadius) : 1;
        Float importance = 1 / (A * lensArea * Pow(cosTheta, 4));
        Float dir = 1 / (A * Pow(cosTheta, 3));
        if (!(importance > 0) || !IsFinite(importance) || !(dir > 0) || !IsFinite(dir))
            return 0;
        pdfPos = 1 / lensArea;
        pdfDir = dir;
        return importance;
    }

    public override SampledSpectrum We(in Ray ray, ref SampledWavelengths lambda, out Point2f pRasterOut) =>
        new(EvaluateRay(ray, out pRasterOut, out _, out _));

    public override void PDF_We(in Ray ray, out Float pdfPos, out Float pdfDir) =>
        EvaluateRay(ray, out _, out pdfPos, out pdfDir);

    public override CameraWiSample? SampleWi(in Interaction @ref, Point2f u, ref SampledWavelengths lambda)
    {
        // Uniformly sample a lens interaction _lensIntr_
        Point2f pLens = lensRadius * SampleUniformDiskConcentric(u);
        Point3f pLensRender = RenderFromCamera(new Point3f(pLens.x, pLens.y, 0), @ref.time);
        Normal3f n = new(RenderFromCamera(new Vector3f(0, 0, 1), @ref.time));
        Interaction lensIntr = new(pLensRender, n, @ref.time, medium);

        // Find incident direction to camera _wi_ at _ref_
        Vector3f wi = lensIntr.p() - @ref.p();
        Float dist = Length(wi);
        if (!(dist > 0) || !IsFinite(dist))
            return null;
        wi /= dist;

        // Compute PDF for importance arriving at _ref_
        Float lensArea = lensRadius != 0 ? (Pi * Sqr(lensRadius)) : 1;
        Float cosLens = AbsDot(lensIntr.n, wi);
        if (!(cosLens > 0))
            return null;
        Float pdf = Sqr(dist) / (cosLens * lensArea);
        if (!(pdf > 0) || !IsFinite(pdf))
            return null;
        SampledSpectrum Wi = new(EvaluateRay(lensIntr.SpawnRay(-wi), out Point2f raster, out _, out Float pdfDir));
        if (!Wi)
            return null;
        return new CameraWiSample(Wi, wi, pdf, raster, @ref, lensIntr, pdfDir);
    }
}

// SphericalCamera Definition
public sealed class SphericalCamera : CameraBase
{
    // SphericalCamera::Mapping Definition
    public enum Mapping { EquiRectangular, EqualArea }

    // SphericalCamera Private Members
    private readonly Mapping mapping;

    // SphericalCamera Public Methods
    public SphericalCamera(CameraBaseParameters baseParameters, Mapping mapping) : base(baseParameters)
    {
        this.mapping = mapping;
        // Compute minimum differentials for _SphericalCamera_
        FindMinimumDifferentials(this);
    }

    // SphericalCamera Method Definitions
    public override bool TryGenerateRay(in CameraSample sample, ref SampledWavelengths lambda, out CameraRay result)
    {
        // Compute spherical camera ray direction
        Point2f uv = new(sample.pFilm.x / film.FullResolution().x, sample.pFilm.y / film.FullResolution().y);
        Vector3f dir;
        if (mapping == Mapping.EquiRectangular)
        {
            // Compute ray direction using equirectangular mapping
            Float theta = Pi * uv[1], phi = 2 * Pi * uv[0];
            dir = SphericalDirection(FMath.Sin(theta), FMath.Cos(theta), phi);
        }
        else
        {
            // Compute ray direction using equal area mapping
            // A wide filter on a small film can cross several edges.
            for (int i = 0; i < 2; ++i)
                if (uv[i] < -1 || uv[i] > 2)
                    uv[i] -= 2 * FMath.Floor(uv[i] / 2);
            uv = WrapEqualAreaSquare(uv);
            dir = EqualAreaSquareToSphere(uv);
        }
        (dir.y, dir.z) = (dir.z, dir.y);

        Ray ray = new(new Point3f(0, 0, 0), dir, SampleTime(sample.time), medium);
        result = new CameraRay(RenderFromCamera(ray));
        return true;
    }

    public override CameraRay? GenerateRay(CameraSample sample, ref SampledWavelengths lambda) =>
        TryGenerateRay(in sample, ref lambda, out CameraRay cr) ? cr : null;

    public override bool TryGenerateRayDifferential(in CameraSample sample, ref SampledWavelengths lambda,
                                                    out CameraRayDifferential result) =>
        TryGenerateRayDifferential(this, in sample, ref lambda, out result);

    public override CameraRayDifferential? GenerateRayDifferential(CameraSample sample, ref SampledWavelengths lambda) =>
        GenerateRayDifferential(this, sample, ref lambda);

    public static SphericalCamera Create(ParameterDictionary parameters, CameraTransform cameraTransform,
                                         Film film, Medium? medium, FileLoc? loc)
    {
        CameraBaseParameters cameraBaseParameters = new(cameraTransform, film, medium, parameters, loc);

        Float lensradius = parameters.GetOneFloat("lensradius", 0f);
        Float focaldistance = parameters.GetOneFloat("focaldistance", 1e30f);
        Bounds2f screen = ScreenWindow(parameters, film, loc);
        _ = lensradius;     // don't need this
        _ = focaldistance;  // don't need this
        _ = screen;

        string m = parameters.GetOneString("mapping", "equalarea");
        Mapping mapping = Mapping.EqualArea;
        if (m == "equalarea")
            mapping = Mapping.EqualArea;
        else if (m == "equirectangular")
            mapping = Mapping.EquiRectangular;
        else
            ErrorExit(loc, $"{m}: unknown mapping for spherical camera. (Must be \"equalarea\" or \"equirectangular\".)");

        return new SphericalCamera(cameraBaseParameters, mapping);
    }

    // Count the preimages of a direction inside the filter support and
    // select one uniformly. A splat near a seam can lie outside the film.
    private Float SphericalRaster(Point2f p, Point2i res, Bounds2f bounds, Float u, out Point2f raster)
    {
        raster = p;
        Float w = res.x, h = res.y;
        Float dx = FMath.Max(-bounds.pMin.x, bounds.pMax.x - w);
        Float dy = FMath.Max(-bounds.pMin.y, bounds.pMax.y - h);
        if (Inside(p, bounds) && (dx <= 0 || (p.x > dx && p.x < w - dx)) &&
            (dy <= 0 || (p.y > dy && p.y < h - dy)))
            return 1;

        Span<Point2f> origin = stackalloc Point2f[4];
        origin[0] = p;
        int n;
        Float xPeriod, yPeriod = 2 * h;
        if (mapping == Mapping.EquiRectangular)
        {
            // Crossing a pole shifts longitude by a half turn.
            origin[1] = new Point2f(p.x + w / 2, -p.y);
            n = 2;
            xPeriod = w;
        }
        else
        {
            origin[1] = new Point2f(-p.x, h - p.y);
            origin[2] = new Point2f(w - p.x, -p.y);
            origin[3] = new Point2f(p.x + w, p.y + h);
            n = 4;
            xPeriod = 2 * w;
        }

        Span<Float> count = stackalloc Float[4], nx = stackalloc Float[4];
        Float total = 0;
        for (int i = 0; i < n; ++i)
        {
            ref Point2f q = ref origin[i];
            q.x += xPeriod * FMath.Ceiling((bounds.pMin.x - q.x) / xPeriod);
            q.y += yPeriod * FMath.Ceiling((bounds.pMin.y - q.y) / yPeriod);
            nx[i] = FMath.Floor((bounds.pMax.x - q.x) / xPeriod) + 1;
            Float ny = FMath.Floor((bounds.pMax.y - q.y) / yPeriod) + 1;
            count[i] = nx[i] * ny;
            for (int j = 0; j < i; ++j)
                if (origin[j] == q)
                    count[i] = 0;
            total += count[i];
        }
        if (!(total > 0) || !IsFinite(total))
            return 0;

        Float index = FMath.Min(FMath.Floor(u * total), total - 1);
        for (int i = 0; i < n; ++i)
        {
            if (index < count[i])
            {
                Float y = FMath.Floor(index / nx[i]), x = index - y * nx[i];
                raster = origin[i] + new Vector2f(x * xPeriod, y * yPeriod);
                return total;
            }
            index -= count[i];
        }
        return 0;
    }

    private Float EvaluateRay(in Ray ray, out Point2f raster, Float sampleU = 0)
    {
        raster = default;
        Transform fromRender = cameraTransform.CameraFromRender(ray.time);
        if (MaxComponentValue(Abs(new Vector3f(fromRender.Apply(ray.o)))) > CameraOriginTolerance(ray))
            return 0;
        Vector3f d = SurfaceInteraction.NormalizeSurfaceVector(fromRender.Apply(ray.d));
        if (d == default)
            return 0;
        (d.y, d.z) = (d.z, d.y);
        Float x = FMath.Abs(d.x), y = FMath.Abs(d.y);
        Float hi = FMath.Max(x, y), lo = FMath.Min(x, y);
        Float sinTheta = hi == 0 ? 0 : hi * FMath.Sqrt(1 + Sqr(lo / hi));
        Point2f uv;
        Float pdf;
        if (mapping == Mapping.EquiRectangular)
        {
            // Longitude has a singular Jacobian at the poles.
            if (sinTheta == 0)
                return 0;
            uv = new Point2f(SphericalPhi(d) / (2 * Pi), FMath.Atan2(sinTheta, d.z) / Pi);
            pdf = 1 / (2 * Sqr(Pi) * sinTheta);
        }
        else
        {
            // Avoid subtracting nearly equal numbers close to a pole.
            Float r = FMath.Min(1, sinTheta / FMath.Sqrt(1 + FMath.Abs(d.z)));
            Float v = r == 0 ? 0 : r * (2 / Pi) * FMath.Atan2(y, x), u = r - v;
            if (d.z < 0)
                (u, v) = (1 - v, 1 - u);
            uv = new Point2f((1 + FMath.CopySign(u, d.x)) / 2, (1 + FMath.CopySign(v, d.y)) / 2);
            pdf = Inv4Pi;
        }
        Point2i res = film.FullResolution();
        Point2f p = new(uv.x * res.x, uv.y * res.y);
        Float count = SphericalRaster(p, res, film.SampleBounds(), sampleU, out raster);
        return count > 0 && IsFinite(pdf * count) ? pdf * count : 0;
    }

    public override SampledSpectrum We(in Ray ray, ref SampledWavelengths lambda, out Point2f pRasterOut) =>
        new(EvaluateRay(ray, out pRasterOut));

    public override void PDF_We(in Ray ray, out Float pdfPos, out Float pdfDir)
    {
        pdfDir = EvaluateRay(ray, out _);
        pdfPos = pdfDir > 0 ? 1 : 0;
    }

    public override CameraWiSample? SampleWi(in Interaction @ref, Point2f u, ref SampledWavelengths lambda)
    {
        Point3f pLens = RenderFromCamera(new Point3f(0, 0, 0), @ref.time);
        Vector3f wi = pLens - @ref.p();
        Float dist2 = LengthSquared(wi);
        if (!(dist2 > 0) || !IsFinite(dist2))
            return null;
        wi /= FMath.Sqrt(dist2);
        // A point sensor has no preferred orientation.
        Interaction lens = new(pLens, new Normal3f(-wi), @ref.time, medium);
        Float Wi = EvaluateRay(lens.SpawnRay(-wi), out Point2f raster, u.x);
        if (!(Wi > 0))
            return null;
        return new CameraWiSample(new SampledSpectrum(Wi), wi, dist2, raster, @ref, lens, Wi);
    }

    public override string ToString() =>
        $"[ SphericalCamera {base.ToString()} mapping: {(mapping == Mapping.EquiRectangular ? "EquiRectangular" : "EqualArea")} ]";
}

// ExitPupilSample Definition
public struct ExitPupilSample
{
    public Point3f pPupil;
    public Float pdf;
}

// RealisticCamera Definition
public sealed class RealisticCamera : CameraBase
{
    private static readonly StatPercent vignettedRays = new("Camera/Rays vignetted by lens system");

    // RealisticCamera Private Declarations
    private struct LensElementInterface
    {
        public Float curvatureRadius;
        public Float thickness;
        public Float eta;
        public Float apertureRadius;

        public override readonly string ToString() =>
            $"[ LensElementInterface curvatureRadius: {FloatToString(curvatureRadius)} " +
            $"thickness: {FloatToString(thickness)} eta: {FloatToString(eta)} " +
            $"apertureRadius: {FloatToString(apertureRadius)} ]";
    }

    // Sample a curved front element by area on its spherical cap. The cap
    // height formula avoids cancellation for a nearly flat element.
    private readonly struct FrontElement
    {
        public readonly Float z, radius, aperture, height, area;

        public FrontElement(Float z, LensElementInterface element, Float maskRadius)
        {
            this.z = z;
            radius = element.curvatureRadius;
            if (radius == 0)
            {
                aperture = element.apertureRadius * maskRadius;
                height = 0;
                area = Pi * Sqr(aperture);
            }
            else
            {
                Float r = FMath.Abs(radius);
                aperture = FMath.Min(r, element.apertureRadius);
                height = Sqr(aperture) / (r + SafeSqrt((r - aperture) * (r + aperture)));
                area = 2 * Pi * r * height;
            }
        }

        public Point3f Sample(Point2f u)
        {
            Point2f d = SampleUniformDiskConcentric(u);
            if (radius == 0)
                return new Point3f(aperture * d.x, aperture * d.y, z);
            Float s = height * (Sqr(d.x) + Sqr(d.y));
            Float scale = SafeSqrt(height * (2 * FMath.Abs(radius) - s));
            return new Point3f(d.x * scale, d.y * scale, z - FMath.CopySign(s, radius));
        }

        public Normal3f Normal(Point3f p) => radius == 0
            ? new Normal3f(0, 0, 1)
            : Normalize(new Normal3f(p.x / radius, p.y / radius, 1 + (p.z - z) / radius));
    }

    // RealisticCamera Private Members
    private readonly FrontElement front;
    private readonly Float maskRadius = 1;
    private readonly Bounds2f physicalExtent;
    private readonly LensElementInterface[] elementInterfaces;
    private readonly Image apertureImage;
    private readonly Bounds2f[] exitPupilBounds;

    // RealisticCamera Method Definitions
    public RealisticCamera(CameraBaseParameters baseParameters, IReadOnlyList<Float> lensParameters,
                           Float focusDistance, Float setApertureDiameter, Image apertureImage)
        : base(baseParameters)
    {
        this.apertureImage = apertureImage;
        // Compute film's physical extent
        Float aspect = (Float)film.FullResolution().y / (Float)film.FullResolution().x;
        Float diagonal = film.Diagonal();
        Float x = FMath.Sqrt(Sqr(diagonal) / (1 + Sqr(aspect)));
        Float y = aspect * x;
        physicalExtent = new Bounds2f(new Point2f(-x / 2, -y / 2), new Point2f(x / 2, y / 2));

        // Initialize _elementInterfaces_ for camera
        List<LensElementInterface> interfaces = [];
        for (int i = 0; i < lensParameters.Count; i += 4)
        {
            // Extract lens element configuration from _lensParameters_
            Float curvatureRadius = lensParameters[i] / 1000;
            Float thickness = lensParameters[i + 1] / 1000;
            Float eta = lensParameters[i + 2];
            Float apertureDiameter = lensParameters[i + 3] / 1000;

            if (curvatureRadius == 0)
            {
                // Set aperture stop diameter
                setApertureDiameter /= 1000;
                if (setApertureDiameter > apertureDiameter)
                    Warning($"Aperture diameter {FloatToString(setApertureDiameter)} is greater than maximum possible {FloatToString(apertureDiameter)}. Clamping it.");
                else
                    apertureDiameter = setApertureDiameter;
            }
            // Add element interface to end of _elementInterfaces_
            interfaces.Add(new LensElementInterface
            {
                curvatureRadius = curvatureRadius, thickness = thickness, eta = eta,
                apertureRadius = apertureDiameter / 2
            });
        }
        elementInterfaces = [.. interfaces];

        // Pupil bounds rotate around the optical axis, but the mask does
        // not. Include the bilinear support of each nonzero texel.
        if ((bool)apertureImage)
        {
            Point2i res = apertureImage.Resolution();
            Float maxR2 = 0;
            for (int iy = 0; iy < res.y; ++iy)
                for (int ix = 0; ix < res.x; ++ix)
                {
                    if (apertureImage.GetChannel(new Point2i(ix, iy), 0) == 0)
                        continue;
                    Float dx = (Math.Abs(2 * ix + 1 - res.x) + 2) / (Float)res.x;
                    Float dy = (Math.Abs(2 * iy + 1 - res.y) + 2) / (Float)res.y;
                    maxR2 = FMath.Max(maxR2, Sqr(dx) + Sqr(dy));
                }
            maskRadius = NextFloatUp(FMath.Sqrt(maxR2));
        }

        // Compute lens--film distance for given focus distance
        elementInterfaces[^1].thickness = FocusThickLens(focusDistance);
        front = new FrontElement(LensFrontZ(), elementInterfaces[0], maskRadius);

        // Compute exit pupil bounds at sampled points on the film
        int nSamples = 64;
        exitPupilBounds = new Bounds2f[nSamples];
        ParallelFor(0, nSamples, (long i) =>
        {
            Float r0 = (Float)i / nSamples * film.Diagonal() / 2;
            Float r1 = (Float)(i + 1) / nSamples * film.Diagonal() / 2;
            exitPupilBounds[i] = BoundExitPupil(r0, r1);
        });

        // Compute minimum differentials for _RealisticCamera_
        FindMinimumDifferentials(this);
    }

    // RealisticCamera Private Methods
    private Float LensRearZ() => elementInterfaces[^1].thickness;

    private Float LensFrontZ()
    {
        Float zSum = 0;
        foreach (LensElementInterface element in elementInterfaces)
            zSum += element.thickness;
        return zSum;
    }

    private Float RearElementRadius() => elementInterfaces[^1].apertureRadius;

    private static bool IntersectSphericalElement(Float radius, Float zCenter, in Ray ray, out Float t,
                                                  out Normal3f n)
    {
        t = 0;
        n = default;
        // Compute _t0_ and _t1_ for ray--element intersection
        Point3f o = ray.o - new Vector3f(0, 0, zCenter);
        Float A = ray.d.x * ray.d.x + ray.d.y * ray.d.y + ray.d.z * ray.d.z;
        Float B = 2 * (ray.d.x * o.x + ray.d.y * o.y + ray.d.z * o.z);
        Float C = o.x * o.x + o.y * o.y + o.z * o.z - radius * radius;
        if (!Quadratic(A, B, C, out Float t0, out Float t1))
            return false;

        // Select intersection $t$ based on ray direction and element curvature
        bool useCloserT = (ray.d.z > 0) ^ (radius < 0);
        t = useCloserT ? FMath.Min(t0, t1) : FMath.Max(t0, t1);
        if (t < 0)
            return false;

        // Compute surface normal of element at ray intersection point
        n = new Normal3f(new Vector3f(o + t * ray.d));
        n = FaceForward(Normalize(n), -ray.d);

        return true;
    }

    private Float StopTransmission(Point3f p, Float radius)
    {
        if (!(radius > 0) || Sqr(p.x) + Sqr(p.y) > Sqr(maskRadius * radius))
            return 0;
        Point2f uv = new((p.x / radius + 1) / 2, (p.y / radius + 1) / 2);
        return apertureImage.BilerpChannel(uv, 0, WrapMode.Black);
    }

    private Float TraceLensesFromFilm(in Ray rCamera) => TraceLensesFromFilm(rCamera, out _, false);

    private Float TraceLensesFromFilm(in Ray rCamera, out Ray rOut, bool wantOut = true,
                                      bool boundPupil = false)
    {
        rOut = default;
        Float elementZ = 0, weight = 1;
        // Transform _rCamera_ from camera to lens system space
        Ray rLens = new(new Point3f(rCamera.o.x, rCamera.o.y, -rCamera.o.z),
                        new Vector3f(rCamera.d.x, rCamera.d.y, -rCamera.d.z), rCamera.time);
        for (int i = elementInterfaces.Length - 1; i >= 0; --i)
        {
            ref readonly LensElementInterface element = ref elementInterfaces[i];
            // Update ray from film accounting for interaction with _element_
            elementZ -= element.thickness;
            // Compute intersection of ray with lens element
            Float t;
            Normal3f n = default;
            bool isStop = (element.curvatureRadius == 0);
            if (isStop)
            {
                // Compute _t_ at plane of aperture stop
                t = (elementZ - rLens.o.z) / rLens.d.z;
                if (t < 0)
                    return 0;
            }
            else
            {
                // Intersect ray with element to compute _t_ and _n_
                Float radius = element.curvatureRadius;
                Float zCenter = elementZ + element.curvatureRadius;
                if (!IntersectSphericalElement(radius, zCenter, rLens, out t, out n))
                    return 0;
            }
            DCHECK_GE(t, 0f);

            // Test intersection point against element aperture
            Point3f pHit = rLens.At(t);
            if (isStop && (bool)apertureImage && !boundPupil)
            {
                weight *= StopTransmission(pHit, element.apertureRadius);
                if (weight == 0)
                    return 0;
            }
            else
            {
                Float radius = element.apertureRadius;
                if (isStop && boundPupil)
                    radius *= maskRadius;
                if (Sqr(pHit.x) + Sqr(pHit.y) > Sqr(radius))
                    return 0;
            }
            rLens.o = pHit;

            // Update ray path for element interface interaction
            if (!isStop)
            {
                Float eta_i = element.eta;
                Float eta_t = (i > 0 && elementInterfaces[i - 1].eta != 0) ? elementInterfaces[i - 1].eta : 1;
                if (!Refract(Normalize(-rLens.d), n, eta_t / eta_i, out Vector3f w))
                    return 0;
                rLens.d = w;
            }
        }
        // Transform lens system space ray back to camera space
        if (wantOut)
            rOut = new Ray(new Point3f(rLens.o.x, rLens.o.y, -rLens.o.z),
                           new Vector3f(rLens.d.x, rLens.d.y, -rLens.d.z), rLens.time);

        return weight;
    }

    private static void ComputeCardinalPoints(Ray rIn, Ray rOut, out Float pz, out Float fz)
    {
        Float tf = -rOut.o.x / rOut.d.x;
        fz = -rOut.At(tf).z;
        Float tp = (rIn.o.x - rOut.o.x) / rOut.d.x;
        pz = -rOut.At(tp).z;
    }

    private void ComputeThickLensApproximation(Span<Float> pz, Span<Float> fz)
    {
        // Find height $x$ from optical axis for parallel rays
        Float x = .001f * film.Diagonal();

        // Compute cardinal points for film side of lens system
        Ray rScene = new(new Point3f(x, 0, LensFrontZ() + 1), new Vector3f(0, 0, -1));
        if (TraceLensesFromScene(rScene, out Ray rFilm) == 0)
            ErrorExit("Unable to trace ray from scene to film for thick lens " +
                      "approximation. Is aperture stop extremely small?");
        ComputeCardinalPoints(rScene, rFilm, out pz[0], out fz[0]);

        // Compute cardinal points for scene side of lens system
        rFilm = new Ray(new Point3f(x, 0, LensRearZ() - 1), new Vector3f(0, 0, 1));
        if (TraceLensesFromFilm(rFilm, out rScene) == 0)
            ErrorExit("Unable to trace ray from film to scene for thick lens " +
                      "approximation. Is aperture stop extremely small?");
        ComputeCardinalPoints(rFilm, rScene, out pz[1], out fz[1]);
    }

    private Float FocusThickLens(Float focusDistance)
    {
        Span<Float> pz = stackalloc Float[2], fz = stackalloc Float[2];
        ComputeThickLensApproximation(pz, fz);
        LOG_VERBOSE($"Cardinal points: p' = {FloatToString(pz[0])} f' = {FloatToString(fz[0])}, p = {FloatToString(pz[1])} f = {FloatToString(fz[1])}.\n");
        LOG_VERBOSE($"Effective focal length {FloatToString(fz[0] - pz[0])}\n");
        // Compute translation of lens, _delta_, to focus at _focusDistance_
        Float f = fz[0] - pz[0];
        Float z = -focusDistance;
        Float c = (pz[1] - z - pz[0]) * (pz[1] - z - 4 * f - pz[0]);
        if (c <= 0)
            ErrorExit($"Coefficient must be positive. It looks focusDistance {FloatToString(focusDistance)}  is too short for a given lenses configuration");
        Float delta = (pz[1] - z + pz[0] - FMath.Sqrt(c)) / 2;

        return elementInterfaces[^1].thickness + delta;
    }

    private Bounds2f BoundExitPupil(Float filmX0, Float filmX1)
    {
        Bounds2f pupilBounds = new();
        // Sample a collection of points on the rear lens to find exit pupil
        const int nSamples = 1024 * 1024;
        // Compute bounding box of projection of rear element on sampling plane
        Float rearRadius = RearElementRadius();
        if (elementInterfaces[^1].curvatureRadius == 0)
            rearRadius *= FMath.Max(1, maskRadius);
        Bounds2f projRearBounds = new(new Point2f(-1.5f * rearRadius, -1.5f * rearRadius),
                                      new Point2f(1.5f * rearRadius, 1.5f * rearRadius));

        for (int i = 0; i < nSamples; ++i)
        {
            // Find location of sample points on $x$ segment and rear lens element
            Point3f pFilm = new(Lerp((i + 0.5f) / nSamples, filmX0, filmX1), 0, 0);
            Float u0 = RadicalInverse(0, (ulong)i), u1 = RadicalInverse(1, (ulong)i);
            Point3f pRear = new(Lerp(u0, projRearBounds.pMin.x, projRearBounds.pMax.x),
                                Lerp(u1, projRearBounds.pMin.y, projRearBounds.pMax.y), LensRearZ());

            // Expand pupil bounds if ray makes it through the lens system
            if (!Inside(new Point2f(pRear.x, pRear.y), pupilBounds) &&
                TraceLensesFromFilm(new Ray(pFilm, pRear - pFilm), out _, wantOut: false, boundPupil: true) != 0)
                pupilBounds = Union(pupilBounds, new Point2f(pRear.x, pRear.y));
        }

        // Return degenerate bounds if no rays made it through the lens system
        if (pupilBounds.IsDegenerate())
        {
            LOG_VERBOSE($"Unable to find exit pupil in x = [{FloatToString(filmX0)},{FloatToString(filmX1)}] on film.");
            return pupilBounds;
        }

        // Expand bounds to account for sample spacing
        pupilBounds = Expand(pupilBounds, (Float)(2 * Length(projRearBounds.Diagonal()) / Math.Sqrt(nSamples)));

        return pupilBounds;
    }

    private Bounds2f ExitPupilBounds(Float rFilm)
    {
        int n = exitPupilBounds.Length;
        Float index = FMath.Min(n, rFilm / (film.Diagonal() / 2) * n);
        int i = Math.Min(n - 1, (int)index);
        Bounds2f bounds = exitPupilBounds[i];

        // A reverse trace can fall on either side of a bin boundary. Blend
        // toward the union near the boundary without shrinking the support.
        const Float width = 1f / 16;
        Float f = index - i;
        if (f >= width && f <= 1 - width)
            return bounds;
        int j = f < width ? i - 1 : i + 1;
        if (j < 0 || j >= n || bounds.IsDegenerate() || exitPupilBounds[j].IsDegenerate())
            return bounds;
        Bounds2f both = Union(bounds, exitPupilBounds[j]);
        Float t = SmoothStep(FMath.Min(f, 1 - f), 0, width);
        return Union(bounds, new Bounds2f(Lerp(t, both.pMin, bounds.pMin), Lerp(t, both.pMax, bounds.pMax)));
    }

    private ExitPupilSample? SampleExitPupil(Point2f pFilm, Point2f uLens)
    {
        // Find exit pupil bound for sample distance from film center
        Float rFilm = FMath.Sqrt(Sqr(pFilm.x) + Sqr(pFilm.y));
        Bounds2f pupilBounds = ExitPupilBounds(rFilm);
        if (pupilBounds.IsDegenerate())
            return null;

        // Generate sample point inside exit pupil bound
        Point2f pLens = pupilBounds.Lerp(uLens);
        Float pdf = 1 / pupilBounds.Area();

        // Return sample point rotated by angle of _pFilm_ with $+x$ axis
        Float sinTheta = (rFilm != 0) ? pFilm.y / rFilm : 0;
        Float cosTheta = (rFilm != 0) ? pFilm.x / rFilm : 1;
        Point3f pPupil = new(cosTheta * pLens.x - sinTheta * pLens.y, sinTheta * pLens.x + cosTheta * pLens.y,
                             LensRearZ());
        return new ExitPupilSample { pPupil = pPupil, pdf = pdf };
    }

    public override bool TryGenerateRay(in CameraSample sample, ref SampledWavelengths lambda, out CameraRay result)
    {
        // Find point on film, _pFilm_, corresponding to _sample.pFilm_
        Point2f s = new(sample.pFilm.x / film.FullResolution().x, sample.pFilm.y / film.FullResolution().y);
        Point2f pFilm2 = physicalExtent.Lerp(s);
        Point3f pFilm = new(-pFilm2.x, pFilm2.y, 0);

        // Trace ray from _pFilm_ through lens system
        ExitPupilSample? oeps = SampleExitPupil(new Point2f(pFilm.x, pFilm.y), sample.pLens);
        if (oeps is not { } eps)
        {
            result = default;
            return false;
        }
        Ray rFilm = new(pFilm, eps.pPupil - pFilm);
        Float weight = TraceLensesFromFilm(rFilm, out Ray ray);
        if (weight == 0)
        {
            result = default;
            return false;
        }

        // Preserve the direction PDF before the render-space transform can
        // round a valid ray across the edge of a stop.
        Float cosTheta = Normalize(rFilm.d).z;
        Float cosScene = Dot(front.Normal(ray.o), Normalize(ray.d));
        Float pdfDir = DirectionPDF(cosScene, cosTheta, eps.pdf);

        // Finish initialization of _RealisticCamera_ ray
        ray.time = SampleTime(sample.time);
        ray.medium = medium;
        ray = RenderFromCamera(ray);
        ray.d = Normalize(ray.d);

        // Compute weighting for _RealisticCamera_ ray
        weight *= Pow(cosTheta, 4) / (eps.pdf * Sqr(LensRearZ()));

        result = new CameraRay(ray, new SampledSpectrum(weight), pdfDir);
        return true;
    }

    public override CameraRay? GenerateRay(CameraSample sample, ref SampledWavelengths lambda) =>
        TryGenerateRay(in sample, ref lambda, out CameraRay cr) ? cr : null;

    public override bool TryGenerateRayDifferential(in CameraSample sample, ref SampledWavelengths lambda,
                                                    out CameraRayDifferential result) =>
        TryGenerateRayDifferential(this, in sample, ref lambda, out result);

    public override CameraRayDifferential? GenerateRayDifferential(CameraSample sample, ref SampledWavelengths lambda) =>
        GenerateRayDifferential(this, sample, ref lambda);

    private Float TraceLensesFromScene(in Ray rCamera, out Ray rOut, Normal3f? frontNormal = null)
    {
        rOut = default;
        Float elementZ = -LensFrontZ(), weight = 1;
        // Focusing starts outside the lens. Reverse sampling starts on the
        // known surface and must not offset or intersect that element again.
        Ray rLens = frontNormal.HasValue
            ? new Ray(new Point3f(rCamera.o.x, rCamera.o.y, -rCamera.o.z),
                      new Vector3f(rCamera.d.x, rCamera.d.y, -rCamera.d.z), rCamera.time)
            : LensFromCamera.Apply(rCamera);
        for (int i = 0; i < elementInterfaces.Length; ++i)
        {
            ref readonly LensElementInterface element = ref elementInterfaces[i];
            // Compute intersection of ray with lens element
            Float t;
            Normal3f n = default;
            bool isStop = (element.curvatureRadius == 0);
            if (i == 0 && frontNormal is Normal3f normal)
            {
                t = 0;
                n = new Normal3f(normal.x, normal.y, -normal.z);
            }
            else if (isStop)
            {
                t = (elementZ - rLens.o.z) / rLens.d.z;
                if (t < 0)
                    return 0;
            }
            else
            {
                Float radius = element.curvatureRadius;
                Float zCenter = elementZ + element.curvatureRadius;
                if (!IntersectSphericalElement(radius, zCenter, rLens, out t, out n))
                    return 0;
            }

            Point3f pHit = rLens.At(t);
            if (isStop && (bool)apertureImage && frontNormal.HasValue)
            {
                weight *= StopTransmission(pHit, element.apertureRadius);
                if (weight == 0)
                    return 0;
            }
            else if (Sqr(pHit.x) + Sqr(pHit.y) > Sqr(element.apertureRadius))
                return 0;
            rLens.o = pHit;

            // Update ray path for from-scene element interface interaction
            if (!isStop)
            {
                Float eta_i = (i == 0 || elementInterfaces[i - 1].eta == 0) ? 1 : elementInterfaces[i - 1].eta;
                Float eta_t = (elementInterfaces[i].eta != 0) ? elementInterfaces[i].eta : 1;
                if (!Refract(Normalize(-rLens.d), n, eta_t / eta_i, out Vector3f wt))
                    return 0;
                rLens.d = wt;
            }
            elementZ += element.thickness;
        }
        // Transform _rLens_ from lens system space back to camera space
        rOut = new Ray(new Point3f(rLens.o.x, rLens.o.y, -rLens.o.z),
                       new Vector3f(rLens.d.x, rLens.d.y, -rLens.d.z), rLens.time);
        return weight;
    }

    private Float EvaluateRay(in Ray ray, out Point2f raster, out Float pdfPos, out Float pdfDir)
    {
        raster = default;
        pdfPos = pdfDir = 0;
        if (!(front.area > 0))
            return 0;
        Transform fromRender = cameraTransform.CameraFromRender(ray.time);
        Point3f p = fromRender.Apply(ray.o);
        Vector3f w = SurfaceInteraction.NormalizeSurfaceVector(fromRender.Apply(ray.d));
        Float tolerance = CameraOriginTolerance(ray);
        if (Sqr(p.x) + Sqr(p.y) > Sqr(front.aperture + tolerance))
            return 0;
        if (front.radius == 0)
        {
            if (FMath.Abs(p.z - front.z) > tolerance)
                return 0;
            p.z = front.z;
        }
        else
        {
            Float r = FMath.Abs(front.radius);
            Vector3f op = new(p.x, p.y, (p.z - front.z) + front.radius);
            Float length = Length(op);
            if (!(length > 0) || FMath.Abs(length - r) > tolerance || op.z * front.radius < 0)
                return 0;
            p += op * ((r - length) / length);
        }
        return EvaluateFrontRay(p, w, ray.time, out raster, out pdfPos, out pdfDir);
    }

    private Float EvaluateFrontRay(Point3f p, Vector3f w, Float time, out Point2f raster,
                                   out Float pdfPos, out Float pdfDir)
    {
        raster = default;
        pdfPos = pdfDir = 0;
        Normal3f n = front.Normal(p);
        Float cosScene = Dot(n, w);
        if (!(cosScene > 0))
            return 0;
        Float transmission = TraceLensesFromScene(new Ray(p, -w, time), out Ray rear, n);
        if (!(transmission > 0) || !(rear.d.z < 0))
            return 0;
        Float tFilm = -rear.o.z / rear.d.z;
        if (!(tFilm > 0) || !IsFinite(tFilm))
            return 0;
        Point3f pf = rear.At(tFilm);
        Vector2f uv = physicalExtent.Offset(new Point2f(-pf.x, pf.y));
        Point2i res = film.FullResolution();
        raster = new Point2f(uv.x * res.x, uv.y * res.y);
        if (!Inside(raster, film.SampleBounds()))
            return 0;

        // Undo the rotation used by SampleExitPupil before testing support.
        Float rFilm = FMath.Sqrt(Sqr(pf.x) + Sqr(pf.y));
        Bounds2f pupil = ExitPupilBounds(rFilm);
        if (pupil.IsDegenerate())
            return 0;
        Point3f pr = rear.At((LensRearZ() - rear.o.z) / rear.d.z);
        Float c = rFilm == 0 ? 1 : pf.x / rFilm;
        Float s = rFilm == 0 ? 0 : pf.y / rFilm;
        if (!Inside(new Point2f(c * pr.x + s * pr.y, -s * pr.x + c * pr.y), pupil))
            return 0;

        Float dir = DirectionPDF(cosScene, -Normalize(rear.d).z, 1 / pupil.Area());
        if (!(dir > 0) || !IsFinite(dir))
            return 0;
        pdfPos = 1 / front.area;
        pdfDir = dir;
        return transmission / physicalExtent.Area();
    }

    private Float DirectionPDF(Float cosScene, Float cosFilm, Float pupilPDF)
    {
        // Convert the pupil-area density to solid angle and conserve
        // etendue in air. Factor out the front area density used by SampleWi.
        Float joint = Sqr(LensRearZ()) * cosScene * pupilPDF / (physicalExtent.Area() * Pow(cosFilm, 4));
        return joint * front.area;
    }

    public override SampledSpectrum We(in Ray ray, ref SampledWavelengths lambda, out Point2f pRasterOut) =>
        new(EvaluateRay(ray, out pRasterOut, out _, out _));

    public override void PDF_We(in Ray ray, out Float pdfPos, out Float pdfDir) =>
        EvaluateRay(ray, out _, out pdfPos, out pdfDir);

    public override CameraWiSample? SampleWi(in Interaction @ref, Point2f u, ref SampledWavelengths lambda)
    {
        if (!(front.area > 0))
            return null;
        Point3f p = front.Sample(u);
        Point3f pRender = RenderFromCamera(p, @ref.time);
        Normal3f n = Normalize(RenderFromCamera(front.Normal(p), @ref.time));
        Vector3f wi = pRender - @ref.p();
        Float dist2 = LengthSquared(wi);
        if (!(dist2 > 0) || !IsFinite(dist2))
            return null;
        wi /= FMath.Sqrt(dist2);
        Float cosScene = Dot(n, -wi);
        if (!(cosScene > 0))
            return null;
        Float pdf = dist2 / (front.area * cosScene);
        if (!(pdf > 0) || !IsFinite(pdf))
            return null;

        Interaction lens = new(pRender, n, @ref.time, medium);
        // Keep the exact cap sample in camera space at thin mask edges.
        Vector3f w = SurfaceInteraction.NormalizeSurfaceVector(CameraFromRender(-wi, @ref.time));
        SampledSpectrum Wi = new(EvaluateFrontRay(p, w, @ref.time, out Point2f raster, out _, out Float pdfDir));
        if (!Wi)
            return null;
        return new CameraWiSample(Wi, wi, pdf, raster, @ref, lens, pdfDir);
    }

    // RealisticCamera debugging methods. (printf()'s %f is six decimals.)
    private static string F(Float v) => ((double)v).ToString("F6", System.Globalization.CultureInfo.InvariantCulture);

    public void DrawLensSystem(TextWriter? output = null)
    {
        TextWriter o = output ?? Console.Out;
        Float sumz = -LensFrontZ();
        Float z = sumz;
        for (int i = 0; i < elementInterfaces.Length; ++i)
        {
            LensElementInterface element = elementInterfaces[i];
            Float r = element.curvatureRadius;
            if (r == 0)
            {
                // stop
                o.Write($"{{Thick, Line[{{{{{F(z)}, {F(element.apertureRadius)}}}, {{{F(z)}, {F(2 * element.apertureRadius)}}}}}], ");
                o.Write($"Line[{{{{{F(z)}, {F(-element.apertureRadius)}}}, {{{F(z)}, {F(-2 * element.apertureRadius)}}}}}]}}, ");
            }
            else
            {
                Float theta = FMath.Abs(SafeASin(element.apertureRadius / r));
                if (r > 0)
                {
                    // convex as seen from front of lens
                    Float t0 = Pi - theta;
                    Float t1 = Pi + theta;
                    o.Write($"Circle[{{{F(z + r)}, 0}}, {F(r)}, {{{F(t0)}, {F(t1)}}}], ");
                }
                else
                {
                    // concave as seen from front of lens
                    Float t0 = -theta;
                    Float t1 = theta;
                    o.Write($"Circle[{{{F(z + r)}, 0}}, {F(-r)}, {{{F(t0)}, {F(t1)}}}], ");
                }
                if (element.eta != 0 && element.eta != 1)
                {
                    // connect top/bottom to next element
                    CHECK_LT(i + 1, elementInterfaces.Length);
                    Float nextApertureRadius = elementInterfaces[i + 1].apertureRadius;
                    Float h = Max(element.apertureRadius, nextApertureRadius);
                    Float hlow = Min(element.apertureRadius, nextApertureRadius);

                    Float zp0, zp1;
                    if (r > 0)
                        zp0 = z + element.curvatureRadius - element.apertureRadius / FMath.Tan(theta);
                    else
                        zp0 = z + element.curvatureRadius + element.apertureRadius / FMath.Tan(theta);

                    Float nextCurvatureRadius = elementInterfaces[i + 1].curvatureRadius;
                    Float nextTheta = FMath.Abs(SafeASin(nextApertureRadius / nextCurvatureRadius));
                    if (nextCurvatureRadius > 0)
                        zp1 = z + element.thickness + nextCurvatureRadius - nextApertureRadius / FMath.Tan(nextTheta);
                    else
                        zp1 = z + element.thickness + nextCurvatureRadius + nextApertureRadius / FMath.Tan(nextTheta);

                    // Connect tops
                    o.Write($"Line[{{{{{F(zp0)}, {F(h)}}}, {{{F(zp1)}, {F(h)}}}}}], ");
                    o.Write($"Line[{{{{{F(zp0)}, {F(-h)}}}, {{{F(zp1)}, {F(-h)}}}}}], ");

                    // vertical lines when needed to close up the element profile
                    if (element.apertureRadius < nextApertureRadius)
                    {
                        o.Write($"Line[{{{{{F(zp0)}, {F(h)}}}, {{{F(zp0)}, {F(hlow)}}}}}], ");
                        o.Write($"Line[{{{{{F(zp0)}, {F(-h)}}}, {{{F(zp0)}, {F(-hlow)}}}}}], ");
                    }
                    else if (element.apertureRadius > nextApertureRadius)
                    {
                        o.Write($"Line[{{{{{F(zp1)}, {F(h)}}}, {{{F(zp1)}, {F(hlow)}}}}}], ");
                        o.Write($"Line[{{{{{F(zp1)}, {F(-h)}}}, {{{F(zp1)}, {F(-hlow)}}}}}], ");
                    }
                }
            }
            z += element.thickness;
        }

        // 24mm height for 35mm film
        o.Write("Line[{{0, -.012}, {0, .012}}], ");
        // optical axis
        o.Write($"Line[{{{{0, 0}}, {{{F(1.2f * sumz)}, 0}}}}] ");
    }

    private static readonly Transform LensFromCamera = Scale(1, 1, -1);

    public void DrawRayPathFromFilm(in Ray r, bool arrow, bool toOpticalIntercept, TextWriter? output = null)
    {
        TextWriter o = output ?? Console.Out;
        Float elementZ = 0;
        // Transform _ray_ from camera to lens system space
        Ray ray = LensFromCamera.Apply(r);
        o.Write("{ ");
        if (TraceLensesFromFilm(r) == 0)
            o.Write("Dashed, RGBColor[.8, .5, .5]");
        else
            o.Write("RGBColor[.5, .5, .8]");

        for (int i = elementInterfaces.Length - 1; i >= 0; --i)
        {
            LensElementInterface element = elementInterfaces[i];
            elementZ -= element.thickness;
            bool isStop = element.curvatureRadius == 0;
            // Compute intersection of ray with lens element
            Float t;
            Normal3f n = new();
            if (isStop)
                t = -(ray.o.z - elementZ) / ray.d.z;
            else
            {
                Float radius = element.curvatureRadius;
                Float zCenter = elementZ + element.curvatureRadius;
                if (!IntersectSphericalElement(radius, zCenter, ray, out t, out n))
                {
                    o.Write("}");
                    return;
                }
            }
            CHECK_GE(t, 0);

            o.Write($", Line[{{{{{F(ray.o.z)}, {F(ray.o.x)}}}, {{{F(ray.At(t).z)}, {F(ray.At(t).x)}}}}}]");

            // Test intersection point against element aperture
            Point3f pHit = ray.At(t);
            Float r2 = pHit.x * pHit.x + pHit.y * pHit.y;
            Float apertureRadius2 = element.apertureRadius * element.apertureRadius;
            if (r2 > apertureRadius2)
            {
                o.Write("}");
                return;
            }
            ray.o = pHit;

            // Update ray path for element interface interaction
            if (!isStop)
            {
                Float eta_i = element.eta;
                Float eta_t = (i > 0 && elementInterfaces[i - 1].eta != 0) ? elementInterfaces[i - 1].eta : 1;
                if (!Refract(Normalize(-ray.d), n, eta_t / eta_i, out Vector3f wt))
                {
                    o.Write("}");
                    return;
                }
                ray.d = wt;
            }
        }

        ray.d = Normalize(ray.d);
        {
            Float ta = FMath.Abs(elementZ / 4);
            if (toOpticalIntercept)
            {
                ta = -ray.o.x / ray.d.x;
                o.Write($", Point[{{{F(ray.At(ta).z)}, {F(ray.At(ta).x)}}}]");
            }
            o.Write($", {(arrow ? "Arrow" : "Line")}[{{{{{F(ray.o.z)}, {F(ray.o.x)}}}, {{{F(ray.At(ta).z)}, {F(ray.At(ta).x)}}}}}]");

            // overdraw the optical axis if needed...
            if (toOpticalIntercept)
                o.Write($", Line[{{{{{F(ray.o.z)}, 0}}, {{{F(ray.At(ta).z * 1.05f)}, 0}}}}]");
        }

        o.Write("}");
    }

    public void DrawRayPathFromScene(in Ray r, bool arrow, bool toOpticalIntercept, TextWriter? output = null)
    {
        TextWriter o = output ?? Console.Out;
        Float elementZ = LensFrontZ() * -1;

        // Transform _ray_ from camera to lens system space
        Ray ray = LensFromCamera.Apply(r);
        for (int i = 0; i < elementInterfaces.Length; ++i)
        {
            LensElementInterface element = elementInterfaces[i];
            bool isStop = element.curvatureRadius == 0;
            // Compute intersection of ray with lens element
            Float t;
            Normal3f n = new();
            if (isStop)
                t = -(ray.o.z - elementZ) / ray.d.z;
            else
            {
                Float radius = element.curvatureRadius;
                Float zCenter = elementZ + element.curvatureRadius;
                if (!IntersectSphericalElement(radius, zCenter, ray, out t, out n))
                    return;
            }
            CHECK_GE(t, 0f);

            o.Write($"Line[{{{{{F(ray.o.z)}, {F(ray.o.x)}}}, {{{F(ray.At(t).z)}, {F(ray.At(t).x)}}}}}],");

            // Test intersection point against element aperture
            Point3f pHit = ray.At(t);
            Float r2 = pHit.x * pHit.x + pHit.y * pHit.y;
            Float apertureRadius2 = element.apertureRadius * element.apertureRadius;
            if (r2 > apertureRadius2)
                return;
            ray.o = pHit;

            // Update ray path for from-scene element interface interaction
            if (!isStop)
            {
                Float eta_i = (i == 0 || elementInterfaces[i - 1].eta == 0f) ? 1f : elementInterfaces[i - 1].eta;
                Float eta_t = (elementInterfaces[i].eta != 0f) ? elementInterfaces[i].eta : 1f;
                if (!Refract(Normalize(-ray.d), n, eta_t / eta_i, out Vector3f wt))
                    return;
                ray.d = wt;
            }
            elementZ += element.thickness;
        }

        // go to the film plane by default
        {
            Float ta = -ray.o.z / ray.d.z;
            if (toOpticalIntercept)
            {
                ta = -ray.o.x / ray.d.x;
                o.Write($"Point[{{{F(ray.At(ta).z)}, {F(ray.At(ta).x)}}}], ");
            }
            o.Write($"{(arrow ? "Arrow" : "Line")}[{{{{{F(ray.o.z)}, {F(ray.o.x)}}}, {{{F(ray.At(ta).z)}, {F(ray.At(ta).x)}}}}}]");
        }
    }

    public void RenderExitPupil(Float sx, Float sy, string filename)
    {
        Point3f pFilm = new(sx, sy, 0);

        const int nSamples = 2048;
        Image image = new(PixelFormat.Float, new Point2i(nSamples, nSamples), ["Y"]);

        for (int y = 0; y < nSamples; ++y)
        {
            Float fy = (Float)y / (Float)(nSamples - 1);
            Float ly = Lerp(fy, -RearElementRadius(), RearElementRadius());
            for (int x = 0; x < nSamples; ++x)
            {
                Float fx = (Float)x / (Float)(nSamples - 1);
                Float lx = Lerp(fx, -RearElementRadius(), RearElementRadius());

                Point3f pRear = new(lx, ly, LensRearZ());

                if (lx * lx + ly * ly > RearElementRadius() * RearElementRadius())
                    image.SetChannel(new Point2i(x, y), 0, 1f);
                else if (TraceLensesFromFilm(new Ray(pFilm, pRear - pFilm)) != 0)
                    image.SetChannel(new Point2i(x, y), 0, 0.5f);
                else
                    image.SetChannel(new Point2i(x, y), 0, 0f);
            }
        }

        image.Write(filename);
    }

    // (pbrt's function-static RNG)
    private static RNG testExitPupilRng = new();

    public void TestExitPupilBounds()
    {
        Float filmDiagonal = film.Diagonal();

        Float u = testExitPupilRng.Uniform<Float>();
        Point3f pFilm = new(u * filmDiagonal / 2, 0, 0);

        Float r = pFilm.x / (filmDiagonal / 2);
        int pupilIndex = Math.Min(exitPupilBounds.Length - 1, (int)FMath.Floor(r * (exitPupilBounds.Length - 1)));
        Bounds2f pupilBounds = exitPupilBounds[pupilIndex];
        if (pupilIndex + 1 < exitPupilBounds.Length)
            pupilBounds = Union(pupilBounds, exitPupilBounds[pupilIndex + 1]);

        // Now, randomly pick points on the aperture and see if any are outside
        // of pupil bounds...
        for (int i = 0; i < 1000; ++i)
        {
            Float u0 = testExitPupilRng.Uniform<Float>();
            Point2f u2 = new(u0, testExitPupilRng.Uniform<Float>());
            Point2f pd = SampleUniformDiskConcentric(u2);
            pd *= RearElementRadius();

            Ray testRay = new(pFilm, new Point3f(pd.x, pd.y, 0f) - pFilm);
            if (TraceLensesFromFilm(testRay, out _) == 0)
                continue;

            if (!Inside(pd, pupilBounds))
            {
                Console.Error.Write($"Aha! ({F(pd.x)},{F(pd.y)}) went through, but outside bounds " +
                                    $"({F(pupilBounds.pMin[0])},{F(pupilBounds.pMin[1])}) - " +
                                    $"({F(pupilBounds.pMax[0])},{F(pupilBounds.pMax[1])})\n");
                RenderExitPupil((Float)pupilIndex / exitPupilBounds.Length * filmDiagonal / 2f, 0f, "low.exr");
                RenderExitPupil((Float)(pupilIndex + 1) / exitPupilBounds.Length * filmDiagonal / 2f, 0f,
                                "high.exr");
                RenderExitPupil(pFilm.x, 0f, "mid.exr");
                Environment.Exit(0);
            }
        }
        Console.Error.Write(".");
    }

    public override string ToString() =>
        $"[ RealisticCamera {base.ToString()} elementInterfaces: [ {string.Join(", ", elementInterfaces)} ] " +
        $"exitPupilBounds: [ {string.Join(", ", exitPupilBounds)} ] ]";

    public static RealisticCamera? Create(ParameterDictionary parameters, CameraTransform cameraTransform,
                                          Film film, Medium? medium, FileLoc? loc)
    {
        CameraBaseParameters cameraBaseParameters = new(cameraTransform, film, medium, parameters, loc);

        // Realistic camera-specific parameters
        string lensFile = ResolveFilename(parameters.GetOneString("lensfile", ""));
        Float apertureDiameter = parameters.GetOneFloat("aperturediameter", 1.0f);
        Float focusDistance = parameters.GetOneFloat("focusdistance", 10.0f);

        if (lensFile.Length == 0)
        {
            Error(loc, "No lens description file supplied!");
            return null;
        }
        // Load element data from lens description file
        List<Float> lensParameters = ReadFloatFile(lensFile);
        if (lensParameters.Count == 0)
        {
            Error(loc, $"Error reading lens specification file \"{lensFile}\".");
            return null;
        }
        if (lensParameters.Count % 4 != 0)
        {
            Error(loc, $"{lensFile}: excess values in lens specification file; must be multiple-of-four values, read {lensParameters.Count}.");
            return null;
        }

        int builtinRes = 256;
        Image Rasterize(ReadOnlySpan<Point2f> vert)
        {
            Image image = new(PixelFormat.Float, new Point2i(builtinRes, builtinRes), ["Y"]);

            for (int y = 0; y < image.Resolution().y; ++y)
                for (int x = 0; x < image.Resolution().x; ++x)
                {
                    Point2f p = new(-1 + 2 * (x + 0.5f) / image.Resolution().x,
                                    -1 + 2 * (y + 0.5f) / image.Resolution().y);
                    int windingNumber = 0;
                    // Test against edges
                    for (int i = 0; i < vert.Length; ++i)
                    {
                        int i1 = (i + 1) % vert.Length;
                        Float e = (p[0] - vert[i][0]) * (vert[i1][1] - vert[i][1]) -
                                  (p[1] - vert[i][1]) * (vert[i1][0] - vert[i][0]);
                        if (vert[i].y <= p.y)
                        {
                            if (vert[i1].y > p.y && e > 0)
                                ++windingNumber;
                        }
                        else if (vert[i1].y <= p.y && e < 0)
                            --windingNumber;
                    }

                    image.SetChannel(new Point2i(x, y), 0, windingNumber == 0 ? 0f : 1f);
                }

            return image;
        }

        string apertureName = parameters.GetOneString("aperture", "");
        Image apertureImage = new();
        if (apertureName.Length != 0)
        {
            // built-in diaphragm shapes
            if (apertureName == "gaussian")
            {
                apertureImage = new Image(PixelFormat.Float, new Point2i(builtinRes, builtinRes), ["Y"]);
                for (int y = 0; y < apertureImage.Resolution().y; ++y)
                    for (int x = 0; x < apertureImage.Resolution().x; ++x)
                    {
                        Point2f uv = new(-1 + 2 * (x + 0.5f) / apertureImage.Resolution().x,
                                         -1 + 2 * (y + 0.5f) / apertureImage.Resolution().y);
                        Float r2 = Sqr(uv.x) + Sqr(uv.y);
                        Float sigma2 = 1;
                        Float v = FMath.Max(0, FMath.Exp(-r2 / sigma2) - FMath.Exp(-1 / sigma2));
                        apertureImage.SetChannel(new Point2i(x, y), 0, v);
                    }
            }
            else if (apertureName == "square")
            {
                apertureImage = new Image(PixelFormat.Float, new Point2i(builtinRes, builtinRes), ["Y"]);
                for (int y = (int)(.25 * builtinRes); y < .75 * builtinRes; ++y)
                    for (int x = (int)(.25 * builtinRes); x < .75 * builtinRes; ++x)
                        apertureImage.SetChannel(new Point2i(x, y), 0, 4f);
            }
            else if (apertureName == "pentagon")
            {
                // https://mathworld.wolfram.com/RegularPentagon.html
                Float c1 = (FMath.Sqrt((Float)5) - 1) / 4;
                Float c2 = (FMath.Sqrt((Float)5) + 1) / 4;
                Float s1 = FMath.Sqrt((Float)10 + (Float)2 * FMath.Sqrt((Float)5)) / 4;
                Float s2 = FMath.Sqrt((Float)10 - (Float)2 * FMath.Sqrt((Float)5)) / 4;
                // Vertices in CW order.
                Point2f[] vert = [new(0, 1), new(s1, c1), new(s2, -c2), new(-s2, -c2), new(-s1, c1)];
                // Scale down slightly
                for (int i = 0; i < 5; ++i)
                    vert[i] *= (Float)0.8;
                apertureImage = Rasterize(vert);
            }
            else if (apertureName == "star")
            {
                // 5-sided. Vertices are two pentagons--inner and outer radius
                Point2f[] vert = new Point2f[10];
                for (int i = 0; i < 10; ++i)
                {
                    // inner radius: https://math.stackexchange.com/a/2136996
                    Float r = (i & 1) != 0 ? (Float)1 : (FMath.Cos(Radians((Float)72)) / FMath.Cos(Radians((Float)36)));
                    vert[i] = new Point2f(r * FMath.Cos(Pi * i / (Float)5), r * FMath.Sin(Pi * i / (Float)5));
                }
                Array.Reverse(vert);
                apertureImage = Rasterize(vert);
            }
            else
            {
                ImageAndMetadata im = Image.Read(ResolveFilename(apertureName));
                apertureImage = im.image;
                if (apertureImage.NChannels() > 1)
                {
                    ImageChannelDesc rgbDesc = apertureImage.GetChannelDesc(["R", "G", "B"]);
                    if (!rgbDesc)
                        ErrorExit($"{apertureName}: didn't find R, G, B channels to average for aperture image.");

                    Image mono = new(PixelFormat.Float, apertureImage.Resolution(), ["Y"]);
                    for (int y = 0; y < mono.Resolution().y; ++y)
                        for (int x = 0; x < mono.Resolution().x; ++x)
                        {
                            Float avg = apertureImage.GetChannels(new Point2i(x, y), rgbDesc).Average();
                            mono.SetChannel(new Point2i(x, y), 0, avg);
                        }

                    apertureImage = mono;
                }
            }

            if (apertureImage)
            {
                apertureImage.FlipY();

                // Normalize it so that brightness matches a circular aperture
                Float sum = 0;
                for (int y = 0; y < apertureImage.Resolution().y; ++y)
                    for (int x = 0; x < apertureImage.Resolution().x; ++x)
                        sum += apertureImage.GetChannel(new Point2i(x, y), 0);
                Float avg = sum / (apertureImage.Resolution().x * apertureImage.Resolution().y);

                Float scale = (Pi / 4) / avg;
                for (int y = 0; y < apertureImage.Resolution().y; ++y)
                    for (int x = 0; x < apertureImage.Resolution().x; ++x)
                        apertureImage.SetChannel(new Point2i(x, y), 0,
                                                 apertureImage.GetChannel(new Point2i(x, y), 0) * scale);
            }
        }

        return new RealisticCamera(cameraBaseParameters, lensParameters, focusDistance, apertureDiameter,
                                   apertureImage);
    }
}
