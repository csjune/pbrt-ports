/*
 * core/film_camera.h — C23 AnimatedTransform, Pixel Filters & FilterSampler,
 * Film (RGBFilm / GBufferFilm / SpectralFilm with PixelSensor & filter-convolved AddSplat),
 * and Cameras (Perspective / Orthographic / Spherical / Realistic with .dat lens tracing).
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_CORE_FILM_CAMERA_H
#define PBRT_CORE_FILM_CAMERA_H

#include "codec/codec.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "core/transform.h"
#include "core/vecmath.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Quaternion & AnimatedTransform (2-Keyframe Polar/Quaternion Decomposition)
 * ============================================================================ */

typedef struct PbrtQuaternion {
    Vec3f v;
    Float   w;
} PbrtQuaternion;

PbrtQuaternion pbrt_quat_identity(void);
Float            pbrt_quat_dot(PbrtQuaternion a, PbrtQuaternion b);
PbrtQuaternion pbrt_quat_norm(PbrtQuaternion q);
PbrtQuaternion pbrt_quat_slerp(Float t, PbrtQuaternion q1, PbrtQuaternion q2);
PbrtQuaternion pbrt_quat_from_transform(const Transform *xf);
Transform      pbrt_transform_from_quat(PbrtQuaternion q);
bool           pbrt_transform_decompose(const Transform *xf, Vec3f *T, Mat4 *R, Mat4 *S);
Transform      pbrt_transform_rotate_from_to(Vec3f from, Vec3f to);

typedef struct PbrtAnimatedTransform {
    Transform      start_xf;
    Transform      end_xf;
    Float            start_time;
    Float            end_time;
    bool           is_animated;
    bool           has_rotation;
    bool           decomposition_failed;
    Vec3f          T[2];
    PbrtQuaternion R[2];
    Mat4           S[2];
} PbrtAnimatedTransform;

PbrtAnimatedTransform pbrt_anim_xf_static(Transform xf);
PbrtAnimatedTransform pbrt_anim_xf_make(Transform xf0, Float t0, Transform xf1, Float t1);
Transform             pbrt_anim_xf_interpolate(const PbrtAnimatedTransform *at, Float time);

Vec3f    pbrt_anim_xf_point(const PbrtAnimatedTransform *at, Vec3f p, Float time);
Vec3f    pbrt_anim_xf_inv_point(const PbrtAnimatedTransform *at, Vec3f p, Float time);
Vec3f    pbrt_anim_xf_vec(const PbrtAnimatedTransform *at, Vec3f v, Float time);
Vec3f    pbrt_anim_xf_inv_vec(const PbrtAnimatedTransform *at, Vec3f v, Float time);
Vec3f    pbrt_anim_xf_normal(const PbrtAnimatedTransform *at, Vec3f n, Float time);
Vec3f    pbrt_anim_xf_inv_normal(const PbrtAnimatedTransform *at, Vec3f n, Float time);
Ray      pbrt_anim_xf_ray(const PbrtAnimatedTransform *at, Ray r);
Ray      pbrt_anim_xf_inv_ray(const PbrtAnimatedTransform *at, Ray r);
RayDiff  pbrt_anim_xf_ray_diff(const PbrtAnimatedTransform *at, RayDiff rd);
Bounds3f pbrt_anim_xf_motion_bounds(const PbrtAnimatedTransform *at, Bounds3f b);

/* ============================================================================
 * 2. Pixel Filters & FilterSampler (Box, Triangle, Gaussian, Mitchell, Lanczos)
 * ============================================================================ */

typedef enum PbrtFilterKind : u8 {
    PBRT_FILTER_BOX = 0,
    PBRT_FILTER_TRIANGLE = 1,
    PBRT_FILTER_GAUSSIAN = 2,
    PBRT_FILTER_MITCHELL = 3,
    PBRT_FILTER_LANCZOS_SINC = 4
} PbrtFilterKind;

typedef struct PbrtFilterSample {
    Vec2f p;
    Float   weight;
} PbrtFilterSample;

typedef struct PbrtFilterSampler {
    Bounds2f            domain;
    i32                 nx, ny;
    Float                *f; /* row-major [y * nx + x] */
    PiecewiseConstant2D dist;
} PbrtFilterSampler;

typedef struct PbrtFilter {
    PbrtFilterKind    kind;
    Vec2f             radius;
    Float               sigma;
    Float               exp_x, exp_y;
    Float               b, c;
    Float               tau;
    Float               integral;
    PbrtFilterSampler sampler;
    bool              has_sampler;
} PbrtFilter;

void             pbrt_filter_init_box(PbrtFilter *f, Vec2f radius);
void             pbrt_filter_init_triangle(PbrtFilter *f, Vec2f radius);
void             pbrt_filter_init_gaussian(PbrtFilter *f, Vec2f radius, Float sigma);
void             pbrt_filter_init_mitchell(PbrtFilter *f, Vec2f radius, Float b, Float c);
void             pbrt_filter_init_lanczos(PbrtFilter *f, Vec2f radius, Float tau);
void             pbrt_filter_clone(PbrtFilter *dst, const PbrtFilter *src);
void             pbrt_filter_destroy(PbrtFilter *f);

Float              pbrt_filter_eval(const PbrtFilter *f, Vec2f p);
Float              pbrt_filter_integral(const PbrtFilter *f);
PbrtFilterSample pbrt_filter_sample(const PbrtFilter *f, Vec2f u);

/* ============================================================================
 * 3. Film (RGBFilm, GBufferFilm, SpectralFilm with PixelSensor & Splat Filter)
 * ============================================================================ */

typedef enum PbrtFilmKind : u8 {
    PBRT_FILM_RGB = 0,
    PBRT_FILM_GBUFFER = 1,
    PBRT_FILM_SPECTRAL = 2
} PbrtFilmKind;

typedef struct PbrtVisibleSurface {
    bool            set;
    Vec3f           p;
    Vec3f           n;
    Vec3f           ns;
    Vec3f           dpdx;
    Vec3f           dpdy;
    Vec2f           uv;
    Float             time;
    SampledSpectrum albedo;
} PbrtVisibleSurface;

PbrtVisibleSurface pbrt_visible_surface_from_si(const SurfaceInteraction *si,
                                                SampledSpectrum albedo);

typedef struct PbrtFilmConfig {
    PbrtFilmKind          kind;
    Point2i               full_resolution;
    Bounds2i              pixel_bounds; /* empty -> [0..full_resolution) */
    Float                   diagonal_mm;  /* default 35.0 mm */
    const char           *sensor_name;  /* nullptr or "cie1931" or 17 named sensors */
    PbrtColorSpaceId      colorspace_id;
    Float                   whitebalance; /* 0 = disabled for cie1931, 6500K for named sensors */
    Float                   iso;          /* default 100.0 */
    Float                   exposure_time;/* default 1.0 */
    Float                   scale;        /* default 1.0 */
    Float                   max_component_value; /* default PBRT_INF */
    bool                  write_fp16;   /* default true */
    /* GBufferFilm options */
    PbrtAnimatedTransform output_from_render;
    bool                  apply_inverse;
    /* SpectralFilm options */
    Float                   lambda_min;   /* default 360.0 */
    Float                   lambda_max;   /* default 830.0 */
    i32                   n_buckets;    /* default 16 */
} PbrtFilmConfig;

/* RGB, weight and splat accumulators hold double values (atomic IEEE-754 bits). */
typedef struct PbrtRGBPixel {
    _Atomic u64 rgb_sum[3];
    _Atomic u64 weight_sum;
    _Atomic u64 splat_rgb[3];
} PbrtRGBPixel;

/* Disjoint tiles can load and store the pixel once per batch. Resume from
 * the saved sums so signed filter weights are applied in sample order. */
typedef struct PbrtFilmTilePixel {
    f64 rgb_sum[3];
    f64 weight_sum;
} PbrtFilmTilePixel;

PBRT_INLINE PbrtFilmTilePixel pbrt_tile_pixel_load(const PbrtRGBPixel *src) {
    PbrtFilmTilePixel pixel;
    for (i32 i = 0; i < 3; ++i)
        pixel.rgb_sum[i] = u64_to_f64(atomic_load_explicit(&src->rgb_sum[i], memory_order_relaxed));
    pixel.weight_sum = u64_to_f64(atomic_load_explicit(&src->weight_sum, memory_order_relaxed));
    return pixel;
}

PBRT_INLINE void pbrt_tile_pixel_add(PbrtFilmTilePixel *pixel, Vec3f rgb, Float weight, Float max_c) {
    if (!cf_isfinite(rgb.x) || !cf_isfinite(rgb.y) || !cf_isfinite(rgb.z)) return;
    Float m = cf_max(rgb.x, cf_max(rgb.y, rgb.z));
    if (m > max_c && m > 0) rgb = v3_scale(rgb, max_c / m);
    pixel->rgb_sum[0] += weight * rgb.x;
    pixel->rgb_sum[1] += weight * rgb.y;
    pixel->rgb_sum[2] += weight * rgb.z;
    pixel->weight_sum += weight;
}

PBRT_INLINE void pbrt_tile_pixel_store_exclusive(PbrtRGBPixel *dst, const PbrtFilmTilePixel *pixel) {
    // Mitchell and sinc weights can cancel while their RGB contribution remains.
    for (i32 i = 0; i < 3; ++i)
        atomic_store_explicit(&dst->rgb_sum[i], f64_to_u64(pixel->rgb_sum[i]), memory_order_relaxed);
    atomic_store_explicit(&dst->weight_sum, f64_to_u64(pixel->weight_sum), memory_order_relaxed);
}

typedef struct PbrtVarianceEst {
    i64 count;
    Float mean;
    Float s;
} PbrtVarianceEst;

PBRT_INLINE Float pbrt_variance(const PbrtVarianceEst *ve) {
    return ve->count > 1 ? ve->s / (Float)(ve->count - 1) : PBRT_F(0.0);
}

PBRT_INLINE Float pbrt_relative_variance(const PbrtVarianceEst *ve) {
    return ve->mean != PBRT_F(0.0) ? pbrt_variance(ve) / ve->mean : PBRT_F(0.0);
}

typedef struct PbrtGBufferPixel {
    SysSpinlock     lock;
    f64             rgb_sum[3];
    f64             weight_sum;
    f64             gbuffer_weight_sum;
    _Atomic u64     splat_rgb[3];
    Vec3f           p_sum;
    Float             dzdx_sum;
    Float             dzdy_sum;
    Vec3f           n_sum;
    Vec3f           ns_sum;
    Vec2f           uv_sum;
    f64             albedo_sum[3];
    PbrtVarianceEst variance[3];
} PbrtGBufferPixel;

typedef struct PbrtSpectralPixel {
    _Atomic u64 rgb_sum[3];
    _Atomic u64 rgb_weight_sum;
    _Atomic u64 splat_rgb[3];
} PbrtSpectralPixel;

typedef struct PbrtFilm {
    PbrtFilmKind          kind;
    Point2i               full_resolution;
    Bounds2i              pixel_bounds;
    Float                   diagonal_m; /* stored in meters = diagonal_mm * 0.001f */
    PbrtFilter            filter;
    Float                   filter_integral;
    PixelSensor           sensor;
    const RGBColorSpace  *colorspace;
    Mat3                  output_rgb_from_sensor_rgb;
    bool                  pixels_in_output_space; /* Reconstructed SPPM pixels already use output RGB. */
    Float                   max_component_value;
    bool                  write_fp16;
    Float                   render_time_sec;
    i32                   spp;
    CImgCameraMetadata    camera_metadata;
    /* Storage for RGB / GBuffer / Spectral */
    i32                   width;
    i32                   height;
    PbrtRGBPixel         *rgb_pixels;
    PbrtGBufferPixel     *gbuf_pixels;
    PbrtSpectralPixel    *spec_pixels;
    /* GBuffer transform */
    PbrtAnimatedTransform output_from_render;
    bool                  apply_inverse;
    /* Spectral bucket flat buffers */
    Float                   lambda_min;
    Float                   lambda_max;
    i32                   n_buckets;
    _Atomic u64          *bucket_sums;
    _Atomic u64          *bucket_weights;
    _Atomic u64          *bucket_splats;
} PbrtFilm;

PbrtFilmConfig     pbrt_film_config_default(i32 width, i32 height);
bool               pbrt_film_init(PbrtFilm *film, const PbrtFilmConfig *cfg,
                                  const PbrtFilter *filter);
bool               pbrt_film_init_matching_rgb(PbrtFilm *film, const PbrtFilm *source);
void               pbrt_film_destroy(PbrtFilm *film);
void               pbrt_film_reset(PbrtFilm *film);

Bounds2f           pbrt_film_sample_bounds(const PbrtFilm *film);
SampledWavelengths pbrt_film_sample_wavelengths(const PbrtFilm *film, Float u);

/* Thread-safe sample accumulation & filter-convolved splat accumulation */
void               pbrt_film_add_sample(PbrtFilm *film, Point2i p_film, SampledSpectrum L,
                                        const SampledWavelengths *swl,
                                        const PbrtVisibleSurface *vs, Float weight);
void               pbrt_film_add_splat(PbrtFilm *film, Vec2f p_film, SampledSpectrum L,
                                       const SampledWavelengths *swl);

Vec3f              pbrt_film_get_pixel_rgb(const PbrtFilm *film, Point2i p, Float splat_scale);
Vec3f              pbrt_film_to_output_rgb(const PbrtFilm *film, SampledSpectrum L,
                                           const SampledWavelengths *swl);
/* Returns nullptr on success or a static description of the output failure. */
const char        *pbrt_film_write_error(const PbrtFilm *film, const char *path, Float splat_scale,
                                         bool force_float_rgb);
/* SPPM outputs the reconstructed RGB image, not the film's named channels. */
bool               pbrt_film_write_float_rgb(const PbrtFilm *film, const char *path, Float splat_scale);
bool               pbrt_film_write_image(const PbrtFilm *film, const char *path, Float splat_scale);

/* ============================================================================
 * 4. Cameras (Perspective, Orthographic, Spherical, Realistic)
 * ============================================================================ */

typedef enum PbrtCameraKind : u8 {
    PBRT_CAM_PERSPECTIVE = 0,
    PBRT_CAM_ORTHOGRAPHIC = 1,
    PBRT_CAM_SPHERICAL = 2,
    PBRT_CAM_REALISTIC = 3
} PbrtCameraKind;

typedef enum PbrtSphericalMapping : u8 {
    PBRT_SPHERICAL_EQUIRECTANGULAR = 0,
    PBRT_SPHERICAL_EQUAL_AREA = 1
} PbrtSphericalMapping;

typedef struct PbrtCameraSample {
    Vec2f p_film;
    Vec2f p_lens;
    Float   time;
    Float   filter_weight;
} PbrtCameraSample;

/* Keep GetCameraSample's dimensions and addition order. Even a one-bit
 * change in p_film can change the ray hash for volume scattering. */
PBRT_INLINE PbrtCameraSample pbrt_get_camera_sample(const PbrtFilter *filter, PbrtSampler *samp,
                                                    Point2i pixel, bool disable_pixel_jitter) {
    // Preserve sampler dimensions even when the sampled values are overridden.
    PbrtFilterSample fs = pbrt_filter_sample(filter, pbrt_sampler_get_pixel_2d(samp));
    PbrtCameraSample cs;
    cs.p_film = vec2((Float)pixel.x + fs.p.x + PBRT_F(0.5), (Float)pixel.y + fs.p.y + PBRT_F(0.5));
    cs.time = pbrt_sampler_get_1d(samp);
    cs.p_lens = pbrt_sampler_get_2d(samp);
    cs.filter_weight = fs.weight;
    if (disable_pixel_jitter) {
        cs.p_film = vec2((Float)pixel.x + PBRT_F(0.5), (Float)pixel.y + PBRT_F(0.5));
        cs.time = PBRT_F(0.5);
        cs.p_lens = vec2(PBRT_F(0.5), PBRT_F(0.5));
        cs.filter_weight = 1;
    }
    return cs;
}

typedef struct PbrtCameraWiSample {
    SampledSpectrum Wi;
    Vec3f           wi;
    Float           pdf;
    Float           pdf_dir; /* Camera directional density at the sampled endpoint. */
    Vec2f           p_raster;
    Vec3f           p_lens;
    Vec3f           n_lens;
    Float             time;
    i32             medium_id;
} PbrtCameraWiSample;

typedef struct PbrtLensElement {
    Float curvature_radius; /* meters (0 = aperture stop) */
    Float thickness;        /* meters */
    Float eta;              /* IOR on film-side of element (0 or 1 = air) */
    Float aperture_radius;  /* meters */
} PbrtLensElement;

typedef struct PbrtFrontElement {
    Float z, radius, aperture, height, area;
} PbrtFrontElement;

typedef struct PbrtCamera {
    PbrtCameraKind        kind;
    PbrtAnimatedTransform render_from_camera;
    Float                   shutter_open;
    Float                   shutter_close;
    const PbrtFilm       *film;
    i32                   medium_id;
    Vec3f                 min_pos_diff_x, min_pos_diff_y;
    Vec3f                 min_dir_diff_x, min_dir_diff_y;

    /* Projective (Perspective & Orthographic) */
    Transform             screen_from_camera;
    Transform             camera_from_raster;
    Transform             raster_from_screen;
    Transform             screen_from_raster;
    Float                   lens_radius;
    Float                   focal_distance;
    Vec3f                 dx_camera;
    Vec3f                 dy_camera;
    Float                 image_area;

    /* Spherical */
    PbrtSphericalMapping  spherical_mapping;

    /* Realistic */
    PbrtFrontElement      front;
    f32                  *aperture_mask;
    i32                   mask_width, mask_height;
    Float                 mask_radius;
    Bounds2f              physical_extent;
    PbrtLensElement      *elements;
    i32                   n_elements;
    Bounds2f             *exit_pupil_bounds;
    i32                   n_exit_pupil_bins;
    Float                   focal_length_approx;
} PbrtCamera;

CImgCameraMetadata pbrt_camera_metadata(const PbrtCamera *cam, const Transform *render_from_world);

Bounds2f pbrt_camera_default_screen_window(Point2i full_res, Float frame_aspect_ratio);

bool pbrt_camera_init_perspective(PbrtCamera *cam,
                                  const PbrtAnimatedTransform *render_from_camera,
                                  const PbrtFilm *film, Float shutter_open, Float shutter_close,
                                  i32 medium_id, Float fov_deg, Bounds2f screen_window,
                                  Float lens_radius, Float focal_distance);

bool pbrt_camera_init_orthographic(PbrtCamera *cam,
                                   const PbrtAnimatedTransform *render_from_camera,
                                   const PbrtFilm *film, Float shutter_open, Float shutter_close,
                                   i32 medium_id, Bounds2f screen_window,
                                   Float lens_radius, Float focal_distance);

bool pbrt_camera_init_spherical(PbrtCamera *cam,
                                const PbrtAnimatedTransform *render_from_camera,
                                const PbrtFilm *film, Float shutter_open, Float shutter_close,
                                i32 medium_id, PbrtSphericalMapping mapping);

bool pbrt_camera_init_realistic_from_params(PbrtCamera *cam,
                                            const PbrtAnimatedTransform *render_from_camera,
                                            const PbrtFilm *film,
                                            Float shutter_open, Float shutter_close,
                                            i32 medium_id, const Float *lens_params, i32 n_floats,
                                            Float focus_distance, Float aperture_diameter_mm);

bool pbrt_camera_init_realistic_from_file(PbrtCamera *cam,
                                          const PbrtAnimatedTransform *render_from_camera,
                                          const PbrtFilm *film,
                                          Float shutter_open, Float shutter_close,
                                          i32 medium_id, const char *lens_dat_path,
                                          Float focus_distance, Float aperture_diameter_mm);

bool pbrt_realistic_builtin_aperture(const char *name);
bool pbrt_camera_init_realistic_with_aperture(PbrtCamera *cam,
                                              const PbrtAnimatedTransform *render_from_camera,
                                              const PbrtFilm *film,
                                              Float shutter_open, Float shutter_close,
                                              i32 medium_id, const char *lens_dat_path,
                                              Float focus_distance, Float aperture_diameter_mm,
                                              const char *aperture);

void pbrt_camera_destroy(PbrtCamera *cam);

PBRT_INLINE Float pbrt_camera_sample_time(const PbrtCamera *cam, Float u) {
    return cf_lerp(u, cam->shutter_open, cam->shutter_close);
}

/* Returns ray weight (> 0 on success, 0 if vignetted/invalid). */
Float             pbrt_camera_generate_ray(const PbrtCamera *cam, PbrtCameraSample sample,
                                         SampledWavelengths *swl, Ray *out_ray);
Float             pbrt_camera_generate_ray_diff(const PbrtCamera *cam, PbrtCameraSample sample,
                                              SampledWavelengths *swl, RayDiff *out_rd);
Float             pbrt_camera_generate_ray_diff_pdf(const PbrtCamera *cam, PbrtCameraSample sample,
                                                  SampledWavelengths *swl, RayDiff *out_rd,
                                                  Float *pdf_dir);

/* Camera importance & sampling for BDPT / LightPath / MLT */
SampledSpectrum pbrt_camera_we(const PbrtCamera *cam, Ray ray, Vec2f *out_p_raster);
void            pbrt_camera_pdf_we(const PbrtCamera *cam, Ray ray,
                                   Float *out_pdf_pos, Float *out_pdf_dir);
bool            pbrt_camera_sample_wi(const PbrtCamera *cam, Vec3f p_ref, Vec3f n_ref,
                                      Float time, Vec2f u, PbrtCameraWiSample *out_sample);

void            pbrt_camera_approximate_dp_dxy(const PbrtCamera *cam, Vec3f p, Vec3f n,
                                               Float time, i32 spp, Vec3f *dpdx, Vec3f *dpdy);
void            pbrt_si_approximate_differentials(SurfaceInteraction *si, const PbrtCamera *cam,
                                                  Float spp_scale);
void            pbrt_si_compute_differentials(SurfaceInteraction *si, const RayDiff *rd,
                                              const PbrtCamera *cam, i32 spp,
                                              bool disable_texture_filtering);

/* RealisticCamera lens-tracing utilities */
bool pbrt_realistic_parse_lens_dat(const u8 *data, usize size, Float **out_params, i32 *out_n_floats);
Float  pbrt_realistic_trace_from_film(const PbrtCamera *cam, Ray r_cam, Ray *r_out);
Float  pbrt_realistic_trace_from_scene(const PbrtCamera *cam, Ray r_cam, Ray *r_out);

#endif /* PBRT_CORE_FILM_CAMERA_H */
