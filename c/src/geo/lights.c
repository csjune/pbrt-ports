/*
 * geo/lights.c — Self-Contained Light Shapes, All pbrt-v4 Lights,
 * WindowedPiecewiseConstant2D, Compensated Environment Maps, and Uniform/Power/BVH LightSamplers.
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "geo/lights.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Spherical Geometry, DirectionCone, OctahedralVector, SmoothStep & WindowedPC2D
 * ============================================================================ */

PbrtDirCone pbrt_dir_cone_union(PbrtDirCone a, PbrtDirCone b) {
    if (pbrt_dir_cone_is_empty(a)) return b;
    if (pbrt_dir_cone_is_empty(b)) return a;

    f32 theta_a = c_safe_acosf(a.cos_theta);
    f32 theta_b = c_safe_acosf(b.cos_theta);
    f32 theta_d = pbrt_angle_between(a.w, b.w);
    if (f32_min(theta_d + theta_b, PBRT_PI) <= theta_a)
        return a;
    if (f32_min(theta_d + theta_a, PBRT_PI) <= theta_b)
        return b;

    f32 theta_o = (theta_a + theta_d + theta_b) * 0.5f;
    if (theta_o >= PBRT_PI)
        return pbrt_dir_cone_entire_sphere();

    f32 theta_r = theta_o - theta_a;
    Vec3f wr = v3_cross(a.w, b.w);
    if (v3_len_sq(wr) == 0.0f)
        return pbrt_dir_cone_entire_sphere();
    Transform rot = xf_rotate(pbrt_degrees(theta_r), wr);
    Vec3f w = v3_norm(xf_vec(&rot, a.w));
    return (PbrtDirCone){ w, c_cosf(theta_o) };
}

static void bounds3f_bounding_sphere(Bounds3f b, Vec3f *out_center, f32 *out_radius) {
    if (b.pmin.x > b.pmax.x || b.pmin.y > b.pmax.y || b.pmin.z > b.pmax.z ||
        !c_isfinitef(b.pmin.x) || !c_isfinitef(b.pmax.x)) {
        *out_center = vec3(0.0f, 0.0f, 0.0f);
        *out_radius = 0.0f;
        return;
    }
    Vec3f c = v3_scale(v3_add(b.pmin, b.pmax), 0.5f);
    f32 r = bounds3f_inside(c, b) ? v3_dist(c, b.pmax) : 0.0f;
    *out_center = c;
    *out_radius = r;
}

PbrtDirCone pbrt_bound_subtended_directions(Bounds3f b, Vec3f p) {
    Vec3f pc;
    f32 radius;
    bounds3f_bounding_sphere(b, &pc, &radius);
    f32 d2 = v3_dist_sq(p, pc);
    if (d2 < radius * radius)
        return pbrt_dir_cone_entire_sphere();
    Vec3f w = v3_norm(v3_sub(pc, p));
    f32 sin2_theta_max = (radius * radius) / d2;
    f32 cos_theta_max = c_safe_sqrtf(1.0f - sin2_theta_max);
    return (PbrtDirCone){ w, cos_theta_max };
}

PBRT_INLINE u16 oct_encode_comp(f32 f) {
    f32 v = f32_clamp((f + 1.0f) * 0.5f, 0.0f, 1.0f) * 65535.0f;
    return (u16)c_rintf(v);
}

PbrtOctVec pbrt_oct_vec_encode(Vec3f v) {
    f32 l1 = c_fabsf(v.x) + c_fabsf(v.y) + c_fabsf(v.z);
    if (l1 == 0.0f)
        return (PbrtOctVec){ 32768u, 32768u };
    v = v3_scale(v, 1.0f / l1);
    if (v.z >= 0.0f) {
        return (PbrtOctVec){ oct_encode_comp(v.x), oct_encode_comp(v.y) };
    }
    f32 ox = (1.0f - c_fabsf(v.y)) * c_copysignf(1.0f, v.x);
    f32 oy = (1.0f - c_fabsf(v.x)) * c_copysignf(1.0f, v.y);
    return (PbrtOctVec){ oct_encode_comp(ox), oct_encode_comp(oy) };
}

Vec3f pbrt_oct_vec_decode(PbrtOctVec ov) {
    Vec3f v;
    v.x = -1.0f + 2.0f * ((f32)ov.x / 65535.0f);
    v.y = -1.0f + 2.0f * ((f32)ov.y / 65535.0f);
    v.z = 1.0f - (c_fabsf(v.x) + c_fabsf(v.y));
    if (v.z < 0.0f) {
        f32 xo = v.x;
        v.x = (1.0f - c_fabsf(v.y)) * c_copysignf(1.0f, xo);
        v.y = (1.0f - c_fabsf(xo)) * c_copysignf(1.0f, v.y);
    }
    return v3_norm(v);
}

f32 pbrt_smoothstep(f32 x, f32 a, f32 b) {
    if (a == b) return (x < a) ? 0.0f : 1.0f;
    f32 t = f32_clamp((x - a) / (b - a), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

f32 pbrt_smoothstep_pdf(f32 x, f32 a, f32 b) {
    if (x < a || x > b || a >= b) return 0.0f;
    return (2.0f / (b - a)) * pbrt_smoothstep(x, a, b);
}

f32 pbrt_sample_smoothstep(f32 u, f32 a, f32 b) {
    if (!(a < b)) return a;
    f32 x0 = a, x1 = b;
    f32 fx0 = -u;
    f32 fx1 = 1.0f - u;
    if (c_fabsf(fx0) < 1e-6f) return x0;
    if (c_fabsf(fx1) < 1e-6f) return x1;
    bool start_neg = fx0 < 0.0f;
    f32 x_mid = x0 + (x1 - x0) * (-fx0 / (fx1 - fx0));
    for (i32 iter = 0; iter < 64; ++iter) {
        if (!(x0 < x_mid && x_mid < x1))
            x_mid = 0.5f * (x0 + x1);
        f32 t = (x_mid - a) / (b - a);
        f32 t2 = t * t;
        f32 t3 = t2 * t;
        f32 fx = (2.0f * t3 - t2 * t2) - u;
        f32 dfx = pbrt_smoothstep_pdf(x_mid, a, b);
        if (start_neg == (fx < 0.0f)) x0 = x_mid;
        else                          x1 = x_mid;
        if ((x1 - x0) < 1e-6f || c_fabsf(fx) < 1e-6f)
            return x_mid;
        x_mid = (dfx != 0.0f) ? (x_mid - fx / dfx) : (0.5f * (x0 + x1));
    }
    return 0.5f * (x0 + x1);
}

/* ============================================================================
 * SummedAreaTable & WindowedPiecewiseConstant2D (Exact pbrt-v4)
 * ============================================================================ */

void pbrt_sat_init(PbrtSummedAreaTable *sat, const f32 *values, i32 nx, i32 ny) {
    sat->nx = nx;
    sat->ny = ny;
    if (nx <= 0 || ny <= 0 || !values) {
        sat->sum = nullptr;
        return;
    }
    sat->sum = (f64 *)sys_alloc((usize)nx * (usize)ny * sizeof(f64));
    sat->sum[0] = (f64)values[0];
    for (i32 x = 1; x < nx; ++x)
        sat->sum[x] = (f64)values[x] + sat->sum[x - 1];
    for (i32 y = 1; y < ny; ++y)
        sat->sum[(usize)y * (usize)nx] = (f64)values[(usize)y * (usize)nx] +
                                         sat->sum[(usize)(y - 1) * (usize)nx];
    for (i32 y = 1; y < ny; ++y) {
        usize row = (usize)y * (usize)nx;
        usize prev = (usize)(y - 1) * (usize)nx;
        for (i32 x = 1; x < nx; ++x) {
            sat->sum[row + (usize)x] = (f64)values[row + (usize)x] +
                                       sat->sum[row + (usize)(x - 1)] +
                                       sat->sum[prev + (usize)x] -
                                       sat->sum[prev + (usize)(x - 1)];
        }
    }
}

void pbrt_sat_destroy(PbrtSummedAreaTable *sat) {
    if (!sat) return;
    sys_free(sat->sum);
    sat->sum = nullptr;
    sat->nx = sat->ny = 0;
}

PBRT_INLINE f64 sat_lookup_int(const PbrtSummedAreaTable *sat, i32 x, i32 y) {
    if (x <= 0 || y <= 0) return 0.0;
    x = i32_min(x - 1, sat->nx - 1);
    y = i32_min(y - 1, sat->ny - 1);
    return sat->sum[(usize)y * (usize)sat->nx + (usize)x];
}

static f64 sat_lookup(const PbrtSummedAreaTable *sat, f32 x, f32 y) {
    f64 sx = (f64)f32_clamp(x, 0.0f, 1.0f) * (f64)sat->nx;
    f64 sy = (f64)f32_clamp(y, 0.0f, 1.0f) * (f64)sat->ny;
    i32 x0 = (i32)sx, y0 = (i32)sy;
    f64 v00 = sat_lookup_int(sat, x0, y0);
    f64 v10 = sat_lookup_int(sat, x0 + 1, y0);
    f64 v01 = sat_lookup_int(sat, x0, y0 + 1);
    f64 v11 = sat_lookup_int(sat, x0 + 1, y0 + 1);
    f64 dx = sx - (f64)x0, dy = sy - (f64)y0;
    return (1.0 - dx) * (1.0 - dy) * v00 + (1.0 - dx) * dy * v01 +
           dx * (1.0 - dy) * v10 + dx * dy * v11;
}

f32 pbrt_sat_integral(const PbrtSummedAreaTable *sat, Bounds2f extent) {
    if (!sat || !sat->sum || sat->nx <= 0 || sat->ny <= 0)
        return 0.0f;
    f64 s = (sat_lookup(sat, extent.pmax.x, extent.pmax.y) -
             sat_lookup(sat, extent.pmin.x, extent.pmax.y)) +
            (sat_lookup(sat, extent.pmin.x, extent.pmin.y) -
             sat_lookup(sat, extent.pmax.x, extent.pmin.y));
    return (f32)f64_max(s / (f64)((i64)sat->nx * (i64)sat->ny), 0.0);
}

void pbrt_wpc2d_init(PbrtWindowedPC2D *w, const f32 *func, i32 nx, i32 ny) {
    w->nx = nx;
    w->ny = ny;
    if (nx <= 0 || ny <= 0 || !func) {
        w->func = nullptr;
        w->sat.sum = nullptr;
        w->sat.nx = w->sat.ny = 0;
        return;
    }
    usize n = (usize)nx * (usize)ny;
    w->func = (f32 *)sys_alloc(n * sizeof(f32));
    memcpy(w->func, func, n * sizeof(f32));
    pbrt_sat_init(&w->sat, w->func, nx, ny);
}

void pbrt_wpc2d_destroy(PbrtWindowedPC2D *w) {
    if (!w) return;
    pbrt_sat_destroy(&w->sat);
    sys_free(w->func);
    w->func = nullptr;
    w->nx = w->ny = 0;
}

PBRT_INLINE f32 wpc2d_eval(const PbrtWindowedPC2D *w, Vec2f p) {
    i32 ix = i32_clamp((i32)(p.x * (f32)w->nx), 0, w->nx - 1);
    i32 iy = i32_clamp((i32)(p.y * (f32)w->ny), 0, w->ny - 1);
    return w->func[(usize)iy * (usize)w->nx + (usize)ix];
}

static f32 wpc2d_sample_bisect_x(const PbrtSummedAreaTable *sat, Bounds2f b, f32 b_int,
                                 f32 u, i32 nx) {
    f32 lo = b.pmin.x, hi = b.pmax.x;
    for (i32 iter = 0; iter < 64 && (c_ceilf((f32)nx * hi) - c_floorf((f32)nx * lo) > 1.0f); ++iter) {
        f32 mid = 0.5f * (lo + hi);
        Bounds2f bx = b;
        bx.pmax.x = mid;
        f32 pm = pbrt_sat_integral(sat, bx) / b_int;
        if (pm > u) hi = mid;
        else        lo = mid;
    }
    Bounds2f b_lo = b; b_lo.pmax.x = lo;
    Bounds2f b_hi = b; b_hi.pmax.x = hi;
    f32 plo = pbrt_sat_integral(sat, b_lo) / b_int;
    f32 phi = pbrt_sat_integral(sat, b_hi) / b_int;
    f32 den = phi - plo;
    f32 t = (den > 0.0f) ? ((u - plo) / den) : 0.5f;
    return f32_clamp(f32_lerp(t, lo, hi), lo, hi);
}

static f32 wpc2d_sample_bisect_y(const PbrtSummedAreaTable *sat, Bounds2f b_cond, f32 cond_int,
                                 f32 u, i32 ny) {
    f32 lo = b_cond.pmin.y, hi = b_cond.pmax.y;
    for (i32 iter = 0; iter < 64 && (c_ceilf((f32)ny * hi) - c_floorf((f32)ny * lo) > 1.0f); ++iter) {
        f32 mid = 0.5f * (lo + hi);
        Bounds2f by = b_cond;
        by.pmax.y = mid;
        f32 pm = pbrt_sat_integral(sat, by) / cond_int;
        if (pm > u) hi = mid;
        else        lo = mid;
    }
    Bounds2f b_lo = b_cond; b_lo.pmax.y = lo;
    Bounds2f b_hi = b_cond; b_hi.pmax.y = hi;
    f32 plo = pbrt_sat_integral(sat, b_lo) / cond_int;
    f32 phi = pbrt_sat_integral(sat, b_hi) / cond_int;
    f32 den = phi - plo;
    f32 t = (den > 0.0f) ? ((u - plo) / den) : 0.5f;
    return f32_clamp(f32_lerp(t, lo, hi), lo, hi);
}

bool pbrt_wpc2d_sample(const PbrtWindowedPC2D *w, Vec2f u, Bounds2f b,
                       Vec2f *out_p, f32 *out_pdf) {
    if (!w || !w->func) return false;
    f32 b_int = pbrt_sat_integral(&w->sat, b);
    if (!(b_int > 0.0f)) return false;

    Vec2f p;
    p.x = wpc2d_sample_bisect_x(&w->sat, b, b_int, u.x, w->nx);

    f32 inv_nx = 1.0f / (f32)w->nx;
    f32 cx0 = c_floorf(p.x * (f32)w->nx) * inv_nx;
    f32 cx1 = c_ceilf(p.x * (f32)w->nx) * inv_nx;
    if (cx0 == cx1) {
        if (cx1 < 1.0f) cx1 = f32_min(1.0f, cx1 + inv_nx);
        else            cx0 = f32_max(0.0f, cx0 - inv_nx);
    }
    Bounds2f b_cond = { { cx0, b.pmin.y }, { cx1, b.pmax.y } };
    f32 cond_int = pbrt_sat_integral(&w->sat, b_cond);
    if (!(cond_int > 0.0f)) return false;

    p.y = wpc2d_sample_bisect_y(&w->sat, b_cond, cond_int, u.y, w->ny);
    if (out_p) *out_p = p;
    if (out_pdf) *out_pdf = wpc2d_eval(w, p) / b_int;
    return true;
}

f32 pbrt_wpc2d_pdf(const PbrtWindowedPC2D *w, Vec2f p, Bounds2f b) {
    if (!w || !w->func) return 0.0f;
    if (p.x < b.pmin.x || p.x > b.pmax.x || p.y < b.pmin.y || p.y > b.pmax.y)
        return 0.0f;
    f32 func_int = pbrt_sat_integral(&w->sat, b);
    if (!(func_int > 0.0f)) return 0.0f;
    return wpc2d_eval(w, p) / func_int;
}

/* ============================================================================
 * 2. CImage Lookup & Wrapping Helpers (Clamp, Repeat, OctahedralSphere)
 * ============================================================================ */

typedef enum CImgWrapMode : u8 {
    CIMG_WRAP_CLAMP = 0,
    CIMG_WRAP_REPEAT,
    CIMG_WRAP_OCTAHEDRAL
} CImgWrapMode;

PBRT_INLINE bool cimg_remap_coords(i32 *px, i32 *py, i32 w, i32 h, CImgWrapMode wrap) {
    i32 x = *px, y = *py;
    if (wrap == CIMG_WRAP_OCTAHEDRAL) {
        if (x < 0) {
            x = -x;
            y = h - 1 - y;
        } else if (x >= w) {
            x = 2 * w - 1 - x;
            y = h - 1 - y;
        }
        if (y < 0) {
            x = w - 1 - x;
            y = -y;
        } else if (y >= h) {
            x = w - 1 - x;
            y = 2 * h - 1 - y;
        }
        if (w == 1) x = 0;
        if (h == 1) y = 0;
        *px = i32_clamp(x, 0, w - 1);
        *py = i32_clamp(y, 0, h - 1);
        return true;
    }
    if (wrap == CIMG_WRAP_REPEAT) {
        *px = pbrt_mod(x, w);
        *py = pbrt_mod(y, h);
    } else {
        *px = i32_clamp(x, 0, w - 1);
        *py = i32_clamp(y, 0, h - 1);
    }
    return true;
}

PBRT_INLINE f32 cimg_get_channel(const CImage *img, i32 x, i32 y, i32 c, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0 || img->n_channels <= 0)
        return 0.0f;
    if (c < 0) c = 0;
    if (c >= img->n_channels) c = img->n_channels - 1;
    cimg_remap_coords(&x, &y, img->width, img->height, wrap);
    usize idx = ((usize)y * (usize)img->width + (usize)x) * (usize)img->n_channels + (usize)c;
    if (img->pixels_f32)
        return img->pixels_f32[idx];
    if (img->pixels_u8)
        return pbrt_srgb_to_linear((f32)img->pixels_u8[idx] * (1.0f / 255.0f));
    return 0.0f;
}

static Vec3f cimg_lookup_nearest_rgb(const CImage *img, Vec2f uv, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0)
        return vec3(0.0f, 0.0f, 0.0f);
    i32 xi = (i32)c_floorf(uv.x * (f32)img->width);
    i32 yi = (i32)c_floorf(uv.y * (f32)img->height);
    if (img->n_channels == 1) {
        f32 v = cimg_get_channel(img, xi, yi, 0, wrap);
        return vec3(v, v, v);
    }
    return vec3(cimg_get_channel(img, xi, yi, 0, wrap),
                cimg_get_channel(img, xi, yi, 1, wrap),
                cimg_get_channel(img, xi, yi, 2, wrap));
}

static f32 cimg_lookup_nearest_ch0(const CImage *img, Vec2f uv, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0)
        return 0.0f;
    i32 xi = (i32)c_floorf(uv.x * (f32)img->width);
    i32 yi = (i32)c_floorf(uv.y * (f32)img->height);
    return cimg_get_channel(img, xi, yi, 0, wrap);
}

static Vec3f cimg_bilerp_rgb(const CImage *img, Vec2f uv, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0)
        return vec3(0.0f, 0.0f, 0.0f);
    f32 x = uv.x * (f32)img->width - 0.5f;
    f32 y = uv.y * (f32)img->height - 0.5f;
    i32 xi = (i32)c_floorf(x), yi = (i32)c_floorf(y);
    f32 dx = x - (f32)xi, dy = y - (f32)yi;
    f32 w00 = (1.0f - dx) * (1.0f - dy);
    f32 w10 = dx * (1.0f - dy);
    f32 w01 = (1.0f - dx) * dy;
    f32 w11 = dx * dy;
    f32 out[3];
    for (i32 c = 0; c < 3; ++c) {
        i32 ch = (img->n_channels == 1) ? 0 : c;
        out[c] = w00 * cimg_get_channel(img, xi, yi, ch, wrap) +
                 w10 * cimg_get_channel(img, xi + 1, yi, ch, wrap) +
                 w01 * cimg_get_channel(img, xi, yi + 1, ch, wrap) +
                 w11 * cimg_get_channel(img, xi + 1, yi + 1, ch, wrap);
    }
    return vec3(out[0], out[1], out[2]);
}

PBRT_INLINE f32 cimg_pixel_avg(const CImage *img, i32 x, i32 y) {
    if (img->n_channels == 1)
        return f32_max(0.0f, cimg_get_channel(img, x, y, 0, CIMG_WRAP_CLAMP));
    f32 r = f32_max(0.0f, cimg_get_channel(img, x, y, 0, CIMG_WRAP_CLAMP));
    f32 g = f32_max(0.0f, cimg_get_channel(img, x, y, 1, CIMG_WRAP_CLAMP));
    f32 b = f32_max(0.0f, cimg_get_channel(img, x, y, 2, CIMG_WRAP_CLAMP));
    return (r + g + b) * (1.0f / 3.0f);
}

/* ============================================================================
 * 3. Self-Contained PbrtLightShape Implementation (Triangle, BLP, Sphere, Disk, Cylinder)
 * ============================================================================ */

constexpr f32 PBRT_TRI_MIN_SPH_AREA = 3e-4f;
constexpr f32 PBRT_TRI_MAX_SPH_AREA = 6.22f;
constexpr f32 PBRT_BLP_MIN_SPH_AREA = 1e-4f;

typedef struct LShapeSample {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec2f uv;
    f32   pdf;
    bool  valid;
} LShapeSample;

typedef struct LShapeHit {
    Vec3f p;
    Vec3f n;
    Vec2f uv;
    f32   t;
    bool  hit;
} LShapeHit;

static bool blp_is_rectangle(Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11) {
    if (v3_dist_sq(p00, p01) == 0.0f || v3_dist_sq(p01, p11) == 0.0f ||
        v3_dist_sq(p11, p10) == 0.0f || v3_dist_sq(p10, p00) == 0.0f)
        return false;
    Vec3f cr = v3_cross(v3_sub(p10, p00), v3_sub(p01, p00));
    if (v3_len_sq(cr) == 0.0f) return false;
    Vec3f n = v3_norm(cr);
    if (v3_abs_dot(v3_norm(v3_sub(p11, p00)), n) > 1e-5f)
        return false;
    Vec3f pc = v3_scale(v3_add(v3_add(p00, p01), v3_add(p10, p11)), 0.25f);
    f32 d2[4] = {
        v3_dist_sq(p00, pc), v3_dist_sq(p01, pc),
        v3_dist_sq(p10, pc), v3_dist_sq(p11, pc)
    };
    if (d2[0] <= 0.0f) return false;
    for (i32 i = 1; i < 4; ++i) {
        if (c_fabsf(d2[i] - d2[0]) / d2[0] > 1e-4f)
            return false;
    }
    return true;
}

static Vec2f invert_bilinear_2d(Vec2f p, const Vec2f vert[4]) {
    /* vert in parametric layout: 0=uv00, 1=uv10, 2=uv01, 3=uv11 */
    Vec2f a = vert[0], b = vert[1], c = vert[3], d = vert[2];
    Vec2f e = v2_sub(b, a), f = v2_sub(d, a);
    Vec2f g = v2_add(v2_sub(a, b), v2_sub(c, d));
    Vec2f h = v2_sub(p, a);

    f32 k2 = pbrt_diff_of_products(g.x, f.y, g.y, f.x);
    f32 k1 = pbrt_diff_of_products(e.x, f.y, e.y, f.x) + pbrt_diff_of_products(h.x, g.y, h.y, g.x);
    f32 k0 = pbrt_diff_of_products(h.x, e.y, h.y, e.x);

    if (c_fabsf(k2) < 0.001f) {
        if (k1 == 0.0f) return vec2(0.0f, 0.0f);
        if (c_fabsf(e.x * k1 - g.x * k0) < 1e-5f) {
            f32 den = e.y * k1 - g.y * k0;
            return vec2(den != 0.0f ? (h.y * k1 + f.y * k0) / den : 0.0f, -k0 / k1);
        }
        return vec2((h.x * k1 + f.x * k0) / (e.x * k1 - g.x * k0), -k0 / k1);
    }

    f32 v0 = 0.0f, v1 = 0.0f;
    if (!pbrt_quadratic_f32(k2, k1, k0, &v0, &v1))
        return vec2(0.0f, 0.0f);
    f32 den0 = e.x + g.x * v0;
    f32 u = (den0 != 0.0f) ? ((h.x - f.x * v0) / den0) : -1.0f;
    if (u < 0.0f || u > 1.0f || v0 < 0.0f || v0 > 1.0f) {
        f32 den1 = e.x + g.x * v1;
        return vec2(den1 != 0.0f ? (h.x - f.x * v1) / den1 : 0.0f, v1);
    }
    return vec2(u, v0);
}

PbrtLightShape pbrt_lshape_triangle(Vec3f p0, Vec3f p1, Vec3f p2,
                                    const Vec2f *uv3, const Vec3f *n3,
                                    i32 face_index, bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_TRIANGLE;
    sh.reverse_orientation = reverse_orientation;
    sh.face_index = face_index;
    sh.area = 0.5f * v3_len(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
    sh.tri.p0 = p0;
    sh.tri.p1 = p1;
    sh.tri.p2 = p2;
    if (uv3) {
        sh.tri.uv0 = uv3[0];
        sh.tri.uv1 = uv3[1];
        sh.tri.uv2 = uv3[2];
        sh.tri.has_uv = true;
    } else {
        sh.tri.uv0 = vec2(0.0f, 0.0f);
        sh.tri.uv1 = vec2(1.0f, 0.0f);
        sh.tri.uv2 = vec2(1.0f, 1.0f);
        sh.tri.has_uv = false;
    }
    if (n3) {
        sh.tri.n0 = n3[0];
        sh.tri.n1 = n3[1];
        sh.tri.n2 = n3[2];
        sh.tri.has_n = true;
    }
    return sh;
}

PbrtLightShape pbrt_lshape_blp(Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11,
                               const Vec2f *uv4, const Vec3f *n4,
                               i32 face_index, bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_BLP;
    sh.reverse_orientation = reverse_orientation;
    sh.face_index = face_index;
    sh.blp.p00 = p00;
    sh.blp.p10 = p10;
    sh.blp.p01 = p01;
    sh.blp.p11 = p11;
    sh.blp.is_rectangle = blp_is_rectangle(p00, p10, p01, p11);
    if (sh.blp.is_rectangle) {
        sh.area = v3_dist(p00, p01) * v3_dist(p00, p10);
    } else {
        Vec3f pts[4][4];
        for (i32 i = 0; i <= 3; ++i) {
            f32 u = (f32)i / 3.0f;
            for (i32 j = 0; j <= 3; ++j) {
                f32 v = (f32)j / 3.0f;
                pts[i][j] = v3_lerp(u, v3_lerp(v, p00, p01), v3_lerp(v, p10, p11));
            }
        }
        f32 area = 0.0f;
        for (i32 i = 0; i < 3; ++i)
            for (i32 j = 0; j < 3; ++j)
                area += 0.5f * v3_len(v3_cross(v3_sub(pts[i + 1][j + 1], pts[i][j]),
                                               v3_sub(pts[i + 1][j], pts[i][j + 1])));
        sh.area = area;
    }
    if (uv4) {
        for (i32 i = 0; i < 4; ++i) sh.blp.uv[i] = uv4[i];
        sh.blp.has_uv = true;
    } else {
        sh.blp.uv[0] = vec2(0.0f, 0.0f);
        sh.blp.uv[1] = vec2(1.0f, 0.0f);
        sh.blp.uv[2] = vec2(0.0f, 1.0f);
        sh.blp.uv[3] = vec2(1.0f, 1.0f);
        sh.blp.has_uv = false;
    }
    if (n4) {
        for (i32 i = 0; i < 4; ++i) sh.blp.n[i] = n4[i];
        sh.blp.has_n = true;
    }
    return sh;
}

void pbrt_lshape_blp_set_image_distrib(PbrtLightShape *sh, const CImage *img) {
    if (!sh || sh->kind != PBRT_LSHAPE_BLP || !img || img->width <= 0 || img->height <= 0)
        return;
    if (sh->blp.owns_distrib && sh->blp.emission_distrib) {
        pbrt_pc2d_destroy(sh->blp.emission_distrib);
        sys_free(sh->blp.emission_distrib);
        sh->blp.emission_distrib = nullptr;
        sh->blp.owns_distrib = false;
    }
    i32 w = img->width, h = img->height;
    f32 *vals = (f32 *)sys_alloc((usize)w * (usize)h * sizeof(f32));
    /* DiffuseAreaLight::L flips uv.y -> 1 - uv.y, so row y in parametric space maps to h-1-y in image */
    for (i32 y = 0; y < h; ++y) {
        i32 iy = h - 1 - y;
        for (i32 x = 0; x < w; ++x) {
            vals[(usize)y * (usize)w + (usize)x] = cimg_pixel_avg(img, x, iy);
        }
    }
    PiecewiseConstant2D *pc = (PiecewiseConstant2D *)sys_alloc_zero(sizeof(PiecewiseConstant2D));
    pbrt_pc2d_init(pc, vals, w, h, (Bounds2f){ { 0.0f, 0.0f }, { 1.0f, 1.0f } });
    sys_free(vals);
    sh->blp.emission_distrib = pc;
    sh->blp.owns_distrib = true;
}

PbrtLightShape pbrt_lshape_sphere(Transform render_from_obj, f32 radius,
                                  f32 zmin, f32 zmax, f32 phimax_deg,
                                  bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_SPHERE;
    sh.reverse_orientation = reverse_orientation;
    sh.sphere.render_from_obj = render_from_obj;
    sh.sphere.radius = radius;
    f32 zlo = f32_clamp(f32_min(zmin, zmax), -radius, radius);
    f32 zhi = f32_clamp(f32_max(zmin, zmax), -radius, radius);
    sh.sphere.zmin = zlo;
    sh.sphere.zmax = zhi;
    sh.sphere.theta_zmin = c_safe_acosf(f32_clamp(zlo / radius, -1.0f, 1.0f));
    sh.sphere.theta_zmax = c_safe_acosf(f32_clamp(zhi / radius, -1.0f, 1.0f));
    sh.sphere.phimax = pbrt_radians(f32_clamp(phimax_deg, 0.0f, 360.0f));
    sh.area = sh.sphere.phimax * radius * (zhi - zlo);
    return sh;
}

PbrtLightShape pbrt_lshape_disk(Transform render_from_obj, f32 height, f32 radius,
                                f32 inner_radius, f32 phimax_deg,
                                bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_DISK;
    sh.reverse_orientation = reverse_orientation;
    sh.disk.render_from_obj = render_from_obj;
    sh.disk.height = height;
    sh.disk.radius = radius;
    sh.disk.inner_radius = f32_clamp(inner_radius, 0.0f, radius);
    sh.disk.phimax = pbrt_radians(f32_clamp(phimax_deg, 0.0f, 360.0f));
    sh.area = sh.disk.phimax * 0.5f * (radius * radius - sh.disk.inner_radius * sh.disk.inner_radius);
    return sh;
}

PbrtLightShape pbrt_lshape_cylinder(Transform render_from_obj, f32 radius,
                                    f32 zmin, f32 zmax, f32 phimax_deg,
                                    bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_CYLINDER;
    sh.reverse_orientation = reverse_orientation;
    sh.cylinder.render_from_obj = render_from_obj;
    sh.cylinder.radius = radius;
    sh.cylinder.zmin = f32_min(zmin, zmax);
    sh.cylinder.zmax = f32_max(zmin, zmax);
    sh.cylinder.phimax = pbrt_radians(f32_clamp(phimax_deg, 0.0f, 360.0f));
    sh.area = (sh.cylinder.zmax - sh.cylinder.zmin) * radius * sh.cylinder.phimax;
    return sh;
}

void pbrt_lshape_destroy(PbrtLightShape *sh) {
    if (!sh) return;
    if (sh->kind == PBRT_LSHAPE_BLP && sh->blp.owns_distrib && sh->blp.emission_distrib) {
        pbrt_pc2d_destroy(sh->blp.emission_distrib);
        sys_free(sh->blp.emission_distrib);
        sh->blp.emission_distrib = nullptr;
        sh->blp.owns_distrib = false;
    }
}

Bounds3f pbrt_lshape_bounds(const PbrtLightShape *sh) {
    if (!sh) return bounds3f_empty();
    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE:
        return bounds3f_union_pt(bounds3f_make(sh->tri.p0, sh->tri.p1), sh->tri.p2);
    case PBRT_LSHAPE_BLP:
        return bounds3f_union(bounds3f_make(sh->blp.p00, sh->blp.p01),
                              bounds3f_make(sh->blp.p10, sh->blp.p11));
    case PBRT_LSHAPE_SPHERE: {
        f32 r = sh->sphere.radius;
        return xf_bounds(&sh->sphere.render_from_obj,
                         (Bounds3f){ { -r, -r, sh->sphere.zmin }, { r, r, sh->sphere.zmax } });
    }
    case PBRT_LSHAPE_DISK: {
        f32 r = sh->disk.radius, h = sh->disk.height;
        return xf_bounds(&sh->disk.render_from_obj,
                         (Bounds3f){ { -r, -r, h }, { r, r, h } });
    }
    case PBRT_LSHAPE_CYLINDER: {
        f32 r = sh->cylinder.radius;
        return xf_bounds(&sh->cylinder.render_from_obj,
                         (Bounds3f){ { -r, -r, sh->cylinder.zmin }, { r, r, sh->cylinder.zmax } });
    }
    case PBRT_LSHAPE_NONE:
        return bounds3f_empty();
    }
    return bounds3f_empty();
}

PbrtDirCone pbrt_lshape_normal_bounds(const PbrtLightShape *sh) {
    if (!sh) return pbrt_dir_cone_entire_sphere();
    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f n = v3_norm(v3_cross(v3_sub(sh->tri.p1, sh->tri.p0), v3_sub(sh->tri.p2, sh->tri.p0)));
        if (sh->tri.has_n) {
            Vec3f ns = v3_add(v3_add(sh->tri.n0, sh->tri.n1), sh->tri.n2);
            n = v3_face_forward(n, ns);
        } else if (sh->reverse_orientation) {
            n = v3_neg(n);
        }
        return pbrt_dir_cone_make(n, 1.0f);
    }
    case PBRT_LSHAPE_BLP: {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        if (v3_dist_sq(p00, p10) == 0.0f || v3_dist_sq(p10, p11) == 0.0f ||
            v3_dist_sq(p11, p01) == 0.0f || v3_dist_sq(p01, p00) == 0.0f) {
            Vec3f dpdu = v3_sub(v3_lerp(0.5f, p10, p11), v3_lerp(0.5f, p00, p01));
            Vec3f dpdv = v3_sub(v3_lerp(0.5f, p01, p11), v3_lerp(0.5f, p00, p10));
            Vec3f n = v3_norm(v3_cross(dpdu, dpdv));
            if (sh->blp.has_n) {
                Vec3f ns = v3_add(v3_add(sh->blp.n[0], sh->blp.n[1]), v3_add(sh->blp.n[2], sh->blp.n[3]));
                n = v3_face_forward(n, ns);
            } else if (sh->reverse_orientation) {
                n = v3_neg(n);
            }
            return pbrt_dir_cone_make(n, 1.0f);
        }
        Vec3f n00 = v3_norm(v3_cross(v3_sub(p10, p00), v3_sub(p01, p00)));
        Vec3f n10 = v3_norm(v3_cross(v3_sub(p11, p10), v3_sub(p00, p10)));
        Vec3f n01 = v3_norm(v3_cross(v3_sub(p00, p01), v3_sub(p11, p01)));
        Vec3f n11 = v3_norm(v3_cross(v3_sub(p01, p11), v3_sub(p10, p11)));
        if (sh->blp.has_n) {
            n00 = v3_face_forward(n00, sh->blp.n[0]);
            n10 = v3_face_forward(n10, sh->blp.n[1]);
            n01 = v3_face_forward(n01, sh->blp.n[2]);
            n11 = v3_face_forward(n11, sh->blp.n[3]);
        } else if (sh->reverse_orientation) {
            n00 = v3_neg(n00); n10 = v3_neg(n10); n01 = v3_neg(n01); n11 = v3_neg(n11);
        }
        Vec3f n = v3_norm(v3_add(v3_add(n00, n10), v3_add(n01, n11)));
        f32 ct = f32_min(f32_min(v3_dot(n, n00), v3_dot(n, n01)),
                         f32_min(v3_dot(n, n10), v3_dot(n, n11)));
        return pbrt_dir_cone_make(n, f32_clamp(ct, -1.0f, 1.0f));
    }
    case PBRT_LSHAPE_DISK: {
        Vec3f n = v3_norm(xf_normal(&sh->disk.render_from_obj, vec3(0.0f, 0.0f, 1.0f)));
        if (sh->reverse_orientation) n = v3_neg(n);
        return pbrt_dir_cone_make(n, 1.0f);
    }
    case PBRT_LSHAPE_SPHERE:
    case PBRT_LSHAPE_CYLINDER:
    case PBRT_LSHAPE_NONE:
        return pbrt_dir_cone_entire_sphere();
    }
    return pbrt_dir_cone_entire_sphere();
}

/* Watertight ray-triangle intersection (exact pbrt-v4) */
static LShapeHit lshape_intersect_tri(const PbrtLightShape *sh, Ray ray) {
    LShapeHit out = {};
    Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
    if (v3_len_sq(v3_cross(v3_sub(p2, p0), v3_sub(p1, p0))) == 0.0f)
        return out;

    Vec3f p0t = v3_sub(p0, ray.o);
    Vec3f p1t = v3_sub(p1, ray.o);
    Vec3f p2t = v3_sub(p2, ray.o);

    i32 kz = v3_max_dim(v3_abs(ray.d));
    i32 kx = (kz + 1 == 3) ? 0 : (kz + 1);
    i32 ky = (kx + 1 == 3) ? 0 : (kx + 1);
    f32 dz = v3_comp(ray.d, kz);
    if (dz == 0.0f) return out;
    if (dz < 0.0f) { i32 tmp = kx; kx = ky; ky = tmp; }

    f32 sx = -v3_comp(ray.d, kx) / dz;
    f32 sy = -v3_comp(ray.d, ky) / dz;
    f32 sz = 1.0f / dz;

    f32 p0x = v3_comp(p0t, kx) + sx * v3_comp(p0t, kz);
    f32 p0y = v3_comp(p0t, ky) + sy * v3_comp(p0t, kz);
    f32 p1x = v3_comp(p1t, kx) + sx * v3_comp(p1t, kz);
    f32 p1y = v3_comp(p1t, ky) + sy * v3_comp(p1t, kz);
    f32 p2x = v3_comp(p2t, kx) + sx * v3_comp(p2t, kz);
    f32 p2y = v3_comp(p2t, ky) + sy * v3_comp(p2t, kz);

    f32 e0 = pbrt_diff_of_products(p1x, p2y, p1y, p2x);
    f32 e1 = pbrt_diff_of_products(p2x, p0y, p2y, p0x);
    f32 e2 = pbrt_diff_of_products(p0x, p1y, p0y, p1x);
    if (e0 == 0.0f || e1 == 0.0f || e2 == 0.0f) {
        e0 = (f32)((f64)p1x * (f64)p2y - (f64)p1y * (f64)p2x);
        e1 = (f32)((f64)p2x * (f64)p0y - (f64)p2y * (f64)p0x);
        e2 = (f32)((f64)p0x * (f64)p1y - (f64)p0y * (f64)p1x);
    }
    if ((e0 < 0.0f || e1 < 0.0f || e2 < 0.0f) && (e0 > 0.0f || e1 > 0.0f || e2 > 0.0f))
        return out;
    f32 det = e0 + e1 + e2;
    if (det == 0.0f) return out;

    f32 p0z = sz * v3_comp(p0t, kz);
    f32 p1z = sz * v3_comp(p1t, kz);
    f32 p2z = sz * v3_comp(p2t, kz);
    f32 t_scaled = e0 * p0z + e1 * p1z + e2 * p2z;
    if ((det < 0.0f && t_scaled >= 0.0f) || (det > 0.0f && t_scaled <= 0.0f))
        return out;

    f32 inv_det = 1.0f / det;
    f32 b0 = e0 * inv_det, b1 = e1 * inv_det, b2 = e2 * inv_det;
    f32 t = t_scaled * inv_det;
    if (!(t > 0.0f) || !c_isfinitef(t)) return out;

    Vec3f n = v3_norm(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
    if (sh->tri.has_n) {
        Vec3f ns = v3_add(v3_add(v3_scale(sh->tri.n0, b0), v3_scale(sh->tri.n1, b1)),
                          v3_scale(sh->tri.n2, b2));
        n = v3_face_forward(n, ns);
    } else if (sh->reverse_orientation) {
        n = v3_neg(n);
    }
    out.p = v3_add(v3_add(v3_scale(p0, b0), v3_scale(p1, b1)), v3_scale(p2, b2));
    out.n = n;
    out.uv = v2_add(v2_add(v2_scale(sh->tri.uv0, b0), v2_scale(sh->tri.uv1, b1)),
                    v2_scale(sh->tri.uv2, b2));
    out.t = t;
    out.hit = true;
    return out;
}

static LShapeHit lshape_intersect_blp(const PbrtLightShape *sh, Ray ray) {
    LShapeHit out = {};
    Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
    f32 a = v3_dot(v3_cross(v3_sub(p10, p00), v3_sub(p01, p11)), ray.d);
    f32 c = v3_dot(v3_cross(v3_sub(p00, ray.o), ray.d), v3_sub(p01, p00));
    f32 b = v3_dot(v3_cross(v3_sub(p10, ray.o), ray.d), v3_sub(p11, p10)) - (a + c);

    f32 u1 = 0.0f, u2 = 0.0f;
    if (!pbrt_quadratic_f32(a, b, c, &u1, &u2))
        return out;

    f32 eps = pbrt_gamma(30) * (v3_max_comp(v3_abs(ray.o)) + v3_max_comp(v3_abs(ray.d)) +
                                v3_max_comp(v3_abs(p00)) + v3_max_comp(v3_abs(p10)) +
                                v3_max_comp(v3_abs(p01)) + v3_max_comp(v3_abs(p11)));

    f32 best_t = PBRT_INF, best_u = 0.0f, best_v = 0.0f;
    f32 cand_u[2] = { u1, u2 };
    for (i32 k = 0; k < 2; ++k) {
        if (k == 1 && cand_u[1] == cand_u[0]) continue;
        f32 uk = cand_u[k];
        if (uk < 0.0f || uk > 1.0f) continue;
        Vec3f uo = v3_lerp(uk, p00, p10);
        Vec3f ud = v3_sub(v3_lerp(uk, p01, p11), uo);
        Vec3f deltao = v3_sub(uo, ray.o);
        Vec3f perp = v3_cross(ray.d, ud);
        f32 p2 = v3_len_sq(perp);
        if (p2 == 0.0f) continue;
        Mat3 mv = {{ { deltao.x, ray.d.x, perp.x }, { deltao.y, ray.d.y, perp.y }, { deltao.z, ray.d.z, perp.z } }};
        Mat3 mt = {{ { deltao.x, ud.x, perp.x },    { deltao.y, ud.y, perp.y },    { deltao.z, ud.z, perp.z } }};
        f32 vk = mat3_det(mv);
        f32 tk = mat3_det(mt);
        if (vk >= 0.0f && vk <= p2 && tk > p2 * eps) {
            f32 t_val = tk / p2;
            if (t_val < best_t) {
                best_t = t_val;
                best_u = uk;
                best_v = vk / p2;
            }
        }
    }
    if (!c_isfinitef(best_t)) return out;

    Vec3f pu0 = v3_lerp(best_v, p00, p01), pu1 = v3_lerp(best_v, p10, p11);
    Vec3f p = v3_lerp(best_u, pu0, pu1);
    Vec3f dpdu = v3_sub(pu1, pu0);
    Vec3f dpdv = v3_sub(v3_lerp(best_u, p01, p11), v3_lerp(best_u, p00, p10));
    Vec3f n = v3_norm(v3_cross(dpdu, dpdv));
    if (sh->blp.has_n) {
        Vec3f ns = v3_lerp(best_u, v3_lerp(best_v, sh->blp.n[0], sh->blp.n[2]),
                                   v3_lerp(best_v, sh->blp.n[1], sh->blp.n[3]));
        n = v3_face_forward(n, ns);
    } else if (sh->reverse_orientation) {
        n = v3_neg(n);
    }
    Vec2f st = vec2(best_u, best_v);
    if (sh->blp.has_uv) {
        st = v2_lerp(best_u, v2_lerp(best_v, sh->blp.uv[0], sh->blp.uv[2]),
                             v2_lerp(best_v, sh->blp.uv[1], sh->blp.uv[3]));
    }
    out.p = p;
    out.n = n;
    out.uv = st;
    out.t = best_t;
    out.hit = true;
    return out;
}

static LShapeHit lshape_intersect_sphere(const PbrtLightShape *sh, Ray ray) {
    LShapeHit out = {};
    Ray ro = xf_inv_ray(&sh->sphere.render_from_obj, ray);
    f64 ox = (f64)ro.o.x, oy = (f64)ro.o.y, oz = (f64)ro.o.z;
    f64 dx = (f64)ro.d.x, dy = (f64)ro.d.y, dz = (f64)ro.d.z;
    f64 r = (f64)sh->sphere.radius;

    f64 a = dx * dx + dy * dy + dz * dz;
    f64 b = 2.0 * (dx * ox + dy * oy + dz * oz);
    f64 c = ox * ox + oy * oy + oz * oz - r * r;
    f64 disc = b * b - 4.0 * a * c;
    if (disc < 0.0 || a == 0.0) return out;
    f64 root = c_sqrt(disc);
    f64 q = (b < 0.0) ? -0.5 * (b - root) : -0.5 * (b + root);
    f64 t0 = q / a, t1 = (q != 0.0) ? (c / q) : t0;
    if (t0 > t1) { f64 tmp = t0; t0 = t1; t1 = tmp; }
    if (t1 <= 0.0) return out;

    f64 cands[2] = { t0, t1 };
    for (i32 k = 0; k < 2; ++k) {
        if (cands[k] <= 0.0) continue;
        Vec3f ph = vec3((f32)(ox + cands[k] * dx), (f32)(oy + cands[k] * dy), (f32)(oz + cands[k] * dz));
        f32 plen = v3_len(ph);
        if (plen > 0.0f) ph = v3_scale(ph, sh->sphere.radius / plen);
        if (ph.x == 0.0f && ph.y == 0.0f) ph.x = 1e-5f * sh->sphere.radius;
        f32 phi = c_atan2f(ph.y, ph.x);
        if (phi < 0.0f) phi += 2.0f * PBRT_PI;
        if ((sh->sphere.zmin > -sh->sphere.radius && ph.z < sh->sphere.zmin) ||
            (sh->sphere.zmax <  sh->sphere.radius && ph.z > sh->sphere.zmax) ||
            phi > sh->sphere.phimax)
            continue;
        Vec3f n = v3_norm(xf_normal(&sh->sphere.render_from_obj, ph));
        if (sh->reverse_orientation) n = v3_neg(n);
        f32 theta = c_safe_acosf(ph.z / sh->sphere.radius);
        f32 v_span = sh->sphere.theta_zmax - sh->sphere.theta_zmin;
        out.p = xf_point(&sh->sphere.render_from_obj, ph);
        out.n = n;
        out.uv = vec2(sh->sphere.phimax > 0.0f ? (phi / sh->sphere.phimax) : 0.0f,
                      v_span != 0.0f ? ((theta - sh->sphere.theta_zmin) / v_span) : 0.0f);
        out.t = (f32)cands[k];
        out.hit = true;
        return out;
    }
    return out;
}

static LShapeHit lshape_intersect_disk(const PbrtLightShape *sh, Ray ray) {
    LShapeHit out = {};
    Ray ro = xf_inv_ray(&sh->disk.render_from_obj, ray);
    if (ro.d.z == 0.0f) return out;
    f32 t = (sh->disk.height - ro.o.z) / ro.d.z;
    if (!(t > 0.0f) || !c_isfinitef(t)) return out;
    Vec3f ph = ray_at(ro, t);
    ph.z = sh->disk.height;
    f32 dist2 = ph.x * ph.x + ph.y * ph.y;
    if (dist2 > sh->disk.radius * sh->disk.radius ||
        dist2 < sh->disk.inner_radius * sh->disk.inner_radius)
        return out;
    f32 phi = c_atan2f(ph.y, ph.x);
    if (phi < 0.0f) phi += 2.0f * PBRT_PI;
    if (phi > sh->disk.phimax) return out;

    Vec3f n = v3_norm(xf_normal(&sh->disk.render_from_obj, vec3(0.0f, 0.0f, 1.0f)));
    if (sh->reverse_orientation) n = v3_neg(n);
    f32 r_hit = c_sqrtf(dist2);
    f32 r_span = sh->disk.radius - sh->disk.inner_radius;
    out.p = xf_point(&sh->disk.render_from_obj, ph);
    out.n = n;
    out.uv = vec2(sh->disk.phimax > 0.0f ? (phi / sh->disk.phimax) : 0.0f,
                  r_span > 0.0f ? ((sh->disk.radius - r_hit) / r_span) : 0.0f);
    out.t = t;
    out.hit = true;
    return out;
}

static LShapeHit lshape_intersect_cylinder(const PbrtLightShape *sh, Ray ray) {
    LShapeHit out = {};
    Ray ro = xf_inv_ray(&sh->cylinder.render_from_obj, ray);
    f64 ox = (f64)ro.o.x, oy = (f64)ro.o.y, oz = (f64)ro.o.z;
    f64 dx = (f64)ro.d.x, dy = (f64)ro.d.y, dz = (f64)ro.d.z;
    f64 r = (f64)sh->cylinder.radius;

    f64 a = dx * dx + dy * dy;
    f64 b = 2.0 * (dx * ox + dy * oy);
    f64 c = ox * ox + oy * oy - r * r;
    f64 disc = b * b - 4.0 * a * c;
    if (disc < 0.0 || a == 0.0) return out;
    f64 root = c_sqrt(disc);
    f64 q = (b < 0.0) ? -0.5 * (b - root) : -0.5 * (b + root);
    f64 t0 = q / a, t1 = (q != 0.0) ? (c / q) : t0;
    if (t0 > t1) { f64 tmp = t0; t0 = t1; t1 = tmp; }
    if (t1 <= 0.0) return out;

    f64 cands[2] = { t0, t1 };
    for (i32 k = 0; k < 2; ++k) {
        if (cands[k] <= 0.0) continue;
        Vec3f ph = vec3((f32)(ox + cands[k] * dx), (f32)(oy + cands[k] * dy), (f32)(oz + cands[k] * dz));
        f32 hr = c_sqrtf(ph.x * ph.x + ph.y * ph.y);
        if (hr > 0.0f) { ph.x *= sh->cylinder.radius / hr; ph.y *= sh->cylinder.radius / hr; }
        f32 phi = c_atan2f(ph.y, ph.x);
        if (phi < 0.0f) phi += 2.0f * PBRT_PI;
        if (ph.z < sh->cylinder.zmin || ph.z > sh->cylinder.zmax || phi > sh->cylinder.phimax)
            continue;
        Vec3f n = v3_norm(xf_normal(&sh->cylinder.render_from_obj, vec3(ph.x, ph.y, 0.0f)));
        if (sh->reverse_orientation) n = v3_neg(n);
        f32 z_span = sh->cylinder.zmax - sh->cylinder.zmin;
        out.p = xf_point(&sh->cylinder.render_from_obj, ph);
        out.n = n;
        out.uv = vec2(sh->cylinder.phimax > 0.0f ? (phi / sh->cylinder.phimax) : 0.0f,
                      z_span > 0.0f ? ((ph.z - sh->cylinder.zmin) / z_span) : 0.0f);
        out.t = (f32)cands[k];
        out.hit = true;
        return out;
    }
    return out;
}

static LShapeHit lshape_intersect(const PbrtLightShape *sh, Ray ray) {
    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: return lshape_intersect_tri(sh, ray);
    case PBRT_LSHAPE_BLP:      return lshape_intersect_blp(sh, ray);
    case PBRT_LSHAPE_SPHERE:   return lshape_intersect_sphere(sh, ray);
    case PBRT_LSHAPE_DISK:     return lshape_intersect_disk(sh, ray);
    case PBRT_LSHAPE_CYLINDER: return lshape_intersect_cylinder(sh, ray);
    case PBRT_LSHAPE_NONE:     break;
    }
    return (LShapeHit){};
}

static LShapeSample lshape_sample_area(const PbrtLightShape *sh, Vec2f u) {
    LShapeSample ss = {};
    if (!sh || sh->area <= 0.0f) return ss;

    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f b = pbrt_sample_uniform_triangle(u);
        Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
        ss.p = v3_add(v3_add(v3_scale(p0, b.x), v3_scale(p1, b.y)), v3_scale(p2, b.z));
        Vec3f p_abs = v3_add(v3_add(v3_abs(v3_scale(p0, b.x)), v3_abs(v3_scale(p1, b.y))),
                             v3_abs(v3_scale(p2, b.z)));
        ss.p_err = v3_scale(p_abs, pbrt_gamma(6));
        Vec3f n = v3_norm(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
        if (sh->tri.has_n) {
            Vec3f ns = v3_add(v3_add(v3_scale(sh->tri.n0, b.x), v3_scale(sh->tri.n1, b.y)),
                              v3_scale(sh->tri.n2, b.z));
            n = v3_face_forward(n, ns);
        } else if (sh->reverse_orientation) {
            n = v3_neg(n);
        }
        ss.n = n;
        ss.uv = v2_add(v2_add(v2_scale(sh->tri.uv0, b.x), v2_scale(sh->tri.uv1, b.y)),
                       v2_scale(sh->tri.uv2, b.z));
        ss.pdf = 1.0f / sh->area;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_BLP: {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        f32 pdf = 1.0f;
        Vec2f uv;
        if (sh->blp.emission_distrib) {
            uv = pbrt_pc2d_sample(sh->blp.emission_distrib, u, &pdf, nullptr);
        } else if (!sh->blp.is_rectangle) {
            f32 w[4] = {
                v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p01, p00))),
                v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p11, p10))),
                v3_len(v3_cross(v3_sub(p01, p00), v3_sub(p11, p01))),
                v3_len(v3_cross(v3_sub(p11, p10), v3_sub(p11, p01)))
            };
            uv = pbrt_sample_bilinear(u, w);
            pdf = pbrt_bilinear_pdf(uv, w);
        } else {
            uv = u;
        }
        Vec3f pu0 = v3_lerp(uv.y, p00, p01), pu1 = v3_lerp(uv.y, p10, p11);
        Vec3f p = v3_lerp(uv.x, pu0, pu1);
        Vec3f dpdu = v3_sub(pu1, pu0);
        Vec3f dpdv = v3_sub(v3_lerp(uv.x, p01, p11), v3_lerp(uv.x, p00, p10));
        f32 cr_len = v3_len(v3_cross(dpdu, dpdv));
        if (cr_len <= 0.0f) return ss;

        Vec3f n = v3_scale(v3_cross(dpdu, dpdv), 1.0f / cr_len);
        if (sh->blp.has_n) {
            Vec3f ns = v3_lerp(uv.x, v3_lerp(uv.y, sh->blp.n[0], sh->blp.n[2]),
                                     v3_lerp(uv.y, sh->blp.n[1], sh->blp.n[3]));
            n = v3_face_forward(n, ns);
        } else if (sh->reverse_orientation) {
            n = v3_neg(n);
        }
        Vec2f st = uv;
        if (sh->blp.has_uv) {
            st = v2_lerp(uv.x, v2_lerp(uv.y, sh->blp.uv[0], sh->blp.uv[2]),
                               v2_lerp(uv.y, sh->blp.uv[1], sh->blp.uv[3]));
        }
        Vec3f p_abs = v3_add(v3_add(v3_abs(p00), v3_abs(p01)), v3_add(v3_abs(p10), v3_abs(p11)));
        ss.p = p;
        ss.p_err = v3_scale(p_abs, pbrt_gamma(6));
        ss.n = n;
        ss.uv = st;
        ss.pdf = pdf / cr_len;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_SPHERE: {
        f32 r = sh->sphere.radius;
        Vec3f p_obj;
        if (sh->sphere.zmin <= -r + 1e-5f * r && sh->sphere.zmax >= r - 1e-5f * r &&
            sh->sphere.phimax >= 2.0f * PBRT_PI - 1e-4f) {
            p_obj = v3_scale(pbrt_sample_uniform_sphere(u), r);
        } else {
            f32 z = f32_lerp(u.x, sh->sphere.zmin, sh->sphere.zmax);
            f32 phi = u.y * sh->sphere.phimax;
            f32 s, c;
            c_sincosf(phi, &s, &c);
            f32 rad_z = c_safe_sqrtf(r * r - z * z);
            p_obj = vec3(rad_z * c, rad_z * s, z);
        }
        f32 plen = v3_len(p_obj);
        if (plen > 0.0f) p_obj = v3_scale(p_obj, r / plen);
        Vec3f p_err_obj = v3_scale(v3_abs(p_obj), pbrt_gamma(5));
        ss.p = xf_point_err(&sh->sphere.render_from_obj, p_obj, p_err_obj, &ss.p_err);
        Vec3f n = v3_norm(xf_normal(&sh->sphere.render_from_obj, p_obj));
        if (sh->reverse_orientation) n = v3_neg(n);
        f32 theta = c_safe_acosf(p_obj.z / r);
        f32 phi = c_atan2f(p_obj.y, p_obj.x);
        if (phi < 0.0f) phi += 2.0f * PBRT_PI;
        f32 v_span = sh->sphere.theta_zmax - sh->sphere.theta_zmin;
        ss.n = n;
        ss.uv = vec2(sh->sphere.phimax > 0.0f ? (phi / sh->sphere.phimax) : 0.0f,
                     v_span != 0.0f ? ((theta - sh->sphere.theta_zmin) / v_span) : 0.0f);
        ss.pdf = 1.0f / sh->area;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_DISK: {
        Vec3f p_obj;
        if (sh->disk.inner_radius <= 0.0f && sh->disk.phimax >= 2.0f * PBRT_PI - 1e-4f) {
            Vec2f pd = pbrt_sample_uniform_disk_concentric(u);
            p_obj = vec3(pd.x * sh->disk.radius, pd.y * sh->disk.radius, sh->disk.height);
        } else {
            f32 r2 = f32_lerp(u.x, sh->disk.inner_radius * sh->disk.inner_radius,
                                   sh->disk.radius * sh->disk.radius);
            f32 r = c_safe_sqrtf(r2);
            f32 phi = u.y * sh->disk.phimax;
            f32 s, c;
            c_sincosf(phi, &s, &c);
            p_obj = vec3(r * c, r * s, sh->disk.height);
        }
        ss.p = xf_point_err(&sh->disk.render_from_obj, p_obj, vec3(0.0f, 0.0f, 0.0f), &ss.p_err);
        Vec3f n = v3_norm(xf_normal(&sh->disk.render_from_obj, vec3(0.0f, 0.0f, 1.0f)));
        if (sh->reverse_orientation) n = v3_neg(n);
        f32 phi = c_atan2f(p_obj.y, p_obj.x);
        if (phi < 0.0f) phi += 2.0f * PBRT_PI;
        f32 r_samp = c_sqrtf(p_obj.x * p_obj.x + p_obj.y * p_obj.y);
        f32 r_span = sh->disk.radius - sh->disk.inner_radius;
        ss.n = n;
        ss.uv = vec2(sh->disk.phimax > 0.0f ? (phi / sh->disk.phimax) : 0.0f,
                     r_span > 0.0f ? ((sh->disk.radius - r_samp) / r_span) : 0.0f);
        ss.pdf = 1.0f / sh->area;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_CYLINDER: {
        f32 z = f32_lerp(u.x, sh->cylinder.zmin, sh->cylinder.zmax);
        f32 phi = u.y * sh->cylinder.phimax;
        f32 s, c;
        c_sincosf(phi, &s, &c);
        Vec3f p_obj = vec3(sh->cylinder.radius * c, sh->cylinder.radius * s, z);
        f32 hr = c_sqrtf(p_obj.x * p_obj.x + p_obj.y * p_obj.y);
        if (hr > 0.0f) {
            p_obj.x *= sh->cylinder.radius / hr;
            p_obj.y *= sh->cylinder.radius / hr;
        }
        Vec3f p_err_obj = v3_scale(vec3(c_fabsf(p_obj.x), c_fabsf(p_obj.y), 0.0f), pbrt_gamma(3));
        ss.p = xf_point_err(&sh->cylinder.render_from_obj, p_obj, p_err_obj, &ss.p_err);
        Vec3f n = v3_norm(xf_normal(&sh->cylinder.render_from_obj, vec3(p_obj.x, p_obj.y, 0.0f)));
        if (sh->reverse_orientation) n = v3_neg(n);
        f32 z_span = sh->cylinder.zmax - sh->cylinder.zmin;
        ss.n = n;
        ss.uv = vec2(sh->cylinder.phimax > 0.0f ? (phi / sh->cylinder.phimax) : 0.0f,
                     z_span > 0.0f ? ((p_obj.z - sh->cylinder.zmin) / z_span) : 0.0f);
        ss.pdf = 1.0f / sh->area;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_NONE:
        return ss;
    }
    return ss;
}

static f32 lshape_pdf_area(const PbrtLightShape *sh, Vec2f uv_in) {
    if (!sh || sh->area <= 0.0f) return 0.0f;
    if (sh->kind == PBRT_LSHAPE_BLP) {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        Vec2f uv = uv_in;
        if (sh->blp.has_uv)
            uv = invert_bilinear_2d(uv_in, sh->blp.uv);
        f32 pdf;
        if (sh->blp.emission_distrib) {
            pdf = pbrt_pc2d_pdf(sh->blp.emission_distrib, uv);
        } else if (!sh->blp.is_rectangle) {
            f32 w[4] = {
                v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p01, p00))),
                v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p11, p10))),
                v3_len(v3_cross(v3_sub(p01, p00), v3_sub(p11, p01))),
                v3_len(v3_cross(v3_sub(p11, p10), v3_sub(p11, p01)))
            };
            pdf = pbrt_bilinear_pdf(uv, w);
        } else {
            pdf = 1.0f;
        }
        Vec3f pu0 = v3_lerp(uv.y, p00, p01), pu1 = v3_lerp(uv.y, p10, p11);
        Vec3f dpdu = v3_sub(pu1, pu0);
        Vec3f dpdv = v3_sub(v3_lerp(uv.x, p01, p11), v3_lerp(uv.x, p00, p10));
        f32 cr_len = v3_len(v3_cross(dpdu, dpdv));
        return cr_len > 0.0f ? (pdf / cr_len) : 0.0f;
    }
    return 1.0f / sh->area;
}

static LShapeSample lshape_sample_area_to_solid_angle(const PbrtLightShape *sh,
                                                      PbrtLightSampleCtx ctx, Vec2f u) {
    LShapeSample ss = lshape_sample_area(sh, u);
    if (!ss.valid) return ss;
    Vec3f wi = v3_sub(ss.p, ctx.p);
    f32 d2 = v3_len_sq(wi);
    if (d2 == 0.0f) { ss.valid = false; return ss; }
    wi = v3_scale(wi, 1.0f / c_sqrtf(d2));
    f32 cos_l = v3_abs_dot(ss.n, v3_neg(wi));
    if (cos_l == 0.0f) { ss.valid = false; return ss; }
    ss.pdf *= d2 / cos_l;
    if (!c_isfinitef(ss.pdf) || ss.pdf <= 0.0f) ss.valid = false;
    return ss;
}

static LShapeSample lshape_sample_from_ctx(const PbrtLightShape *sh,
                                           PbrtLightSampleCtx ctx, Vec2f u) {
    LShapeSample ss = {};
    if (!sh || sh->area <= 0.0f) return ss;

    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
        Vec3f d0 = v3_sub(p0, ctx.p), d1 = v3_sub(p1, ctx.p), d2 = v3_sub(p2, ctx.p);
        if (v3_len_sq(d0) == 0.0f || v3_len_sq(d1) == 0.0f || v3_len_sq(d2) == 0.0f)
            return lshape_sample_area_to_solid_angle(sh, ctx, u);
        Vec3f wi0 = v3_norm(d0), wi1 = v3_norm(d1), wi2 = v3_norm(d2);
        f32 sa = pbrt_spherical_triangle_area(wi0, wi1, wi2);
        if (sa < PBRT_TRI_MIN_SPH_AREA || sa > PBRT_TRI_MAX_SPH_AREA)
            return lshape_sample_area_to_solid_angle(sh, ctx, u);

        f32 pdf = 1.0f;
        if (v3_len_sq(ctx.ns) > 0.0f) {
            f32 w[4] = {
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi1)),
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi1)),
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi0)),
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi2))
            };
            u = pbrt_sample_bilinear(u, w);
            pdf = pbrt_bilinear_pdf(u, w);
        }
        Vec3f verts[3] = { p0, p1, p2 };
        f32 tri_pdf = 0.0f;
        Vec3f b = pbrt_sample_spherical_triangle(verts, ctx.p, u, &tri_pdf);
        if (!(tri_pdf > 0.0f)) return ss;
        pdf *= tri_pdf;

        ss.p = v3_add(v3_add(v3_scale(p0, b.x), v3_scale(p1, b.y)), v3_scale(p2, b.z));
        Vec3f p_abs = v3_add(v3_add(v3_abs(v3_scale(p0, b.x)), v3_abs(v3_scale(p1, b.y))),
                             v3_abs(v3_scale(p2, b.z)));
        ss.p_err = v3_scale(p_abs, pbrt_gamma(6));
        Vec3f n = v3_norm(v3_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
        if (sh->tri.has_n) {
            Vec3f ns = v3_add(v3_add(v3_scale(sh->tri.n0, b.x), v3_scale(sh->tri.n1, b.y)),
                              v3_scale(sh->tri.n2, b.z));
            n = v3_face_forward(n, ns);
        } else if (sh->reverse_orientation) {
            n = v3_neg(n);
        }
        ss.n = n;
        ss.uv = v2_add(v2_add(v2_scale(sh->tri.uv0, b.x), v2_scale(sh->tri.uv1, b.y)),
                       v2_scale(sh->tri.uv2, b.z));
        ss.pdf = pdf;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_BLP: {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        Vec3f v00 = v3_norm(v3_sub(p00, ctx.p)), v10 = v3_norm(v3_sub(p10, ctx.p));
        Vec3f v01 = v3_norm(v3_sub(p01, ctx.p)), v11 = v3_norm(v3_sub(p11, ctx.p));
        if (!sh->blp.is_rectangle || sh->blp.emission_distrib != nullptr ||
            pbrt_spherical_quad_area(v00, v10, v11, v01) <= PBRT_BLP_MIN_SPH_AREA) {
            return lshape_sample_area_to_solid_angle(sh, ctx, u);
        }
        f32 pdf = 1.0f;
        if (v3_len_sq(ctx.ns) > 0.0f) {
            f32 w[4] = {
                f32_max(0.01f, v3_abs_dot(v00, ctx.ns)),
                f32_max(0.01f, v3_abs_dot(v10, ctx.ns)),
                f32_max(0.01f, v3_abs_dot(v01, ctx.ns)),
                f32_max(0.01f, v3_abs_dot(v11, ctx.ns))
            };
            u = pbrt_sample_bilinear(u, w);
            pdf *= pbrt_bilinear_pdf(u, w);
        }
        Vec3f eu = v3_sub(p10, p00), ev = v3_sub(p01, p00);
        f32 quad_pdf = 0.0f;
        Vec3f p = pbrt_sample_spherical_rectangle(ctx.p, p00, eu, ev, u, &quad_pdf);
        pdf *= quad_pdf;
        if (!(pdf > 0.0f) || !c_isfinitef(pdf)) return ss;

        Vec2f uv = vec2(v3_dot(v3_sub(p, p00), eu) / v3_len_sq(eu),
                        v3_dot(v3_sub(p, p00), ev) / v3_len_sq(ev));
        Vec3f n = v3_norm(v3_cross(eu, ev));
        if (sh->blp.has_n) {
            Vec3f ns = v3_lerp(uv.x, v3_lerp(uv.y, sh->blp.n[0], sh->blp.n[2]),
                                     v3_lerp(uv.y, sh->blp.n[1], sh->blp.n[3]));
            n = v3_face_forward(n, ns);
        } else if (sh->reverse_orientation) {
            n = v3_neg(n);
        }
        Vec2f st = uv;
        if (sh->blp.has_uv) {
            st = v2_lerp(uv.x, v2_lerp(uv.y, sh->blp.uv[0], sh->blp.uv[2]),
                               v2_lerp(uv.y, sh->blp.uv[1], sh->blp.uv[3]));
        }
        Vec3f p_abs = v3_add(v3_add(v3_abs(p00), v3_abs(p01)), v3_add(v3_abs(p10), v3_abs(p11)));
        ss.p = p;
        ss.p_err = v3_scale(p_abs, pbrt_gamma(6));
        ss.n = n;
        ss.uv = st;
        ss.pdf = pdf;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_SPHERE: {
        f32 r = sh->sphere.radius;
        Vec3f pc = xf_point(&sh->sphere.render_from_obj, vec3(0.0f, 0.0f, 0.0f));
        Vec3f p_org = (v3_len_sq(ctx.n) > 0.0f)
                          ? pbrt_offset_ray_origin(ctx.p, ctx.p_err, ctx.n, v3_sub(pc, ctx.p))
                          : ctx.p;
        if (v3_dist_sq(p_org, pc) <= r * r)
            return lshape_sample_area_to_solid_angle(sh, ctx, u);

        f32 dist = v3_dist(ctx.p, pc);
        f32 sin_theta_max = r / dist;
        f32 sin2_theta_max = sin_theta_max * sin_theta_max;
        f32 cos_theta_max = c_safe_sqrtf(1.0f - sin2_theta_max);
        f32 one_minus_cos = 1.0f - cos_theta_max;

        f32 cos_theta = (cos_theta_max - 1.0f) * u.x + 1.0f;
        f32 sin2_theta = 1.0f - cos_theta * cos_theta;
        if (sin2_theta_max < 0.00068523f) {
            sin2_theta = sin2_theta_max * u.x;
            cos_theta = c_safe_sqrtf(1.0f - sin2_theta);
            one_minus_cos = sin2_theta_max * 0.5f;
        }
        if (!(one_minus_cos > 0.0f)) return ss;

        f32 cos_alpha = sin2_theta / sin_theta_max +
                        cos_theta * c_safe_sqrtf(1.0f - sin2_theta / sin2_theta_max);
        f32 sin_alpha = c_safe_sqrtf(1.0f - cos_alpha * cos_alpha);
        f32 phi = u.y * 2.0f * PBRT_PI;
        Vec3f w = pbrt_spherical_direction(sin_alpha, cos_alpha, phi);
        Frame sframe = frame_from_z(v3_norm(v3_sub(pc, ctx.p)));
        Vec3f n = frame_from_local(sframe, v3_neg(w));
        Vec3f p = v3_add(pc, v3_scale(n, r));
        if (sh->reverse_orientation) n = v3_neg(n);

        Vec3f p_obj = xf_inv_point(&sh->sphere.render_from_obj, p);
        f32 theta = c_safe_acosf(p_obj.z / r);
        f32 sphi = c_atan2f(p_obj.y, p_obj.x);
        if (sphi < 0.0f) sphi += 2.0f * PBRT_PI;
        f32 v_span = sh->sphere.theta_zmax - sh->sphere.theta_zmin;

        ss.p = p;
        ss.p_err = v3_scale(v3_abs(p), pbrt_gamma(5));
        ss.n = n;
        ss.uv = vec2(sh->sphere.phimax > 0.0f ? (sphi / sh->sphere.phimax) : 0.0f,
                     v_span != 0.0f ? ((theta - sh->sphere.theta_zmin) / v_span) : 0.0f);
        ss.pdf = 1.0f / (2.0f * PBRT_PI * one_minus_cos);
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_DISK:
    case PBRT_LSHAPE_CYLINDER:
        return lshape_sample_area_to_solid_angle(sh, ctx, u);

    case PBRT_LSHAPE_NONE:
        return ss;
    }
    return ss;
}

static Ray ctx_spawn_ray(PbrtLightSampleCtx ctx, Vec3f wi) {
    Vec3f o = (v3_len_sq(ctx.n) > 0.0f)
                  ? pbrt_offset_ray_origin(ctx.p, ctx.p_err, ctx.n, wi)
                  : ctx.p;
    return ray_make(o, wi, ctx.time, -1);
}

static f32 lshape_pdf_from_ctx(const PbrtLightShape *sh, PbrtLightSampleCtx ctx, Vec3f wi) {
    if (!sh || sh->area <= 0.0f) return 0.0f;

    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
        LShapeHit hit = lshape_intersect_tri(sh, ctx_spawn_ray(ctx, wi));
        if (!hit.hit) return 0.0f;

        Vec3f wi0 = v3_norm(v3_sub(p0, ctx.p));
        Vec3f wi1 = v3_norm(v3_sub(p1, ctx.p));
        Vec3f wi2 = v3_norm(v3_sub(p2, ctx.p));
        f32 sa = pbrt_spherical_triangle_area(wi0, wi1, wi2);
        if (sa < PBRT_TRI_MIN_SPH_AREA || sa > PBRT_TRI_MAX_SPH_AREA) {
            f32 cos_l = v3_abs_dot(hit.n, v3_neg(wi));
            if (cos_l == 0.0f) return 0.0f;
            f32 pdf = (1.0f / sh->area) * (v3_dist_sq(ctx.p, hit.p) / cos_l);
            return c_isfinitef(pdf) ? pdf : 0.0f;
        }
        f32 pdf = 1.0f / sa;
        if (v3_len_sq(ctx.ns) > 0.0f) {
            Vec3f verts[3] = { p0, p1, p2 };
            Vec2f u = pbrt_invert_spherical_triangle_sample(verts, ctx.p, wi);
            f32 w[4] = {
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi1)),
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi1)),
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi0)),
                f32_max(0.01f, v3_abs_dot(ctx.ns, wi2))
            };
            pdf *= pbrt_bilinear_pdf(u, w);
        }
        return c_isfinitef(pdf) ? pdf : 0.0f;
    }

    case PBRT_LSHAPE_BLP: {
        LShapeHit hit = lshape_intersect_blp(sh, ctx_spawn_ray(ctx, wi));
        if (!hit.hit) return 0.0f;
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        Vec3f v00 = v3_norm(v3_sub(p00, ctx.p)), v10 = v3_norm(v3_sub(p10, ctx.p));
        Vec3f v01 = v3_norm(v3_sub(p01, ctx.p)), v11 = v3_norm(v3_sub(p11, ctx.p));
        f32 sa = pbrt_spherical_quad_area(v00, v10, v11, v01);
        if (!sh->blp.is_rectangle || sh->blp.emission_distrib != nullptr ||
            sa <= PBRT_BLP_MIN_SPH_AREA) {
            f32 cos_l = v3_abs_dot(hit.n, v3_neg(wi));
            if (cos_l == 0.0f) return 0.0f;
            f32 pdf = lshape_pdf_area(sh, hit.uv) * (v3_dist_sq(ctx.p, hit.p) / cos_l);
            return c_isfinitef(pdf) ? pdf : 0.0f;
        }
        f32 pdf = 1.0f / sa;
        if (v3_len_sq(ctx.ns) > 0.0f) {
            f32 w[4] = {
                f32_max(0.01f, v3_abs_dot(v00, ctx.ns)),
                f32_max(0.01f, v3_abs_dot(v10, ctx.ns)),
                f32_max(0.01f, v3_abs_dot(v01, ctx.ns)),
                f32_max(0.01f, v3_abs_dot(v11, ctx.ns))
            };
            Vec2f u = pbrt_invert_spherical_rectangle_sample(ctx.p, p00, v3_sub(p10, p00),
                                                             v3_sub(p01, p00), hit.p);
            pdf *= pbrt_bilinear_pdf(u, w);
        }
        return c_isfinitef(pdf) ? pdf : 0.0f;
    }

    case PBRT_LSHAPE_SPHERE: {
        f32 r = sh->sphere.radius;
        Vec3f pc = xf_point(&sh->sphere.render_from_obj, vec3(0.0f, 0.0f, 0.0f));
        Vec3f p_org = (v3_len_sq(ctx.n) > 0.0f)
                          ? pbrt_offset_ray_origin(ctx.p, ctx.p_err, ctx.n, v3_sub(pc, ctx.p))
                          : ctx.p;
        if (v3_dist_sq(p_org, pc) <= r * r) {
            LShapeHit hit = lshape_intersect_sphere(sh, ctx_spawn_ray(ctx, wi));
            if (!hit.hit) return 0.0f;
            f32 cos_l = v3_abs_dot(hit.n, v3_neg(wi));
            if (cos_l == 0.0f) return 0.0f;
            f32 pdf = (1.0f / sh->area) * (v3_dist_sq(ctx.p, hit.p) / cos_l);
            return c_isfinitef(pdf) ? pdf : 0.0f;
        }
        /* Outside sphere: verify ray hits sphere, then return cone solid-angle PDF */
        LShapeHit hit = lshape_intersect_sphere(sh, ctx_spawn_ray(ctx, wi));
        if (!hit.hit) return 0.0f;
        f32 sin2_theta_max = (r * r) / v3_dist_sq(ctx.p, pc);
        f32 cos_theta_max = c_safe_sqrtf(1.0f - sin2_theta_max);
        f32 one_minus_cos = 1.0f - cos_theta_max;
        if (sin2_theta_max < 0.00068523f)
            one_minus_cos = sin2_theta_max * 0.5f;
        return one_minus_cos > 0.0f ? (1.0f / (2.0f * PBRT_PI * one_minus_cos)) : 0.0f;
    }

    case PBRT_LSHAPE_DISK:
    case PBRT_LSHAPE_CYLINDER: {
        LShapeHit hit = lshape_intersect(sh, ctx_spawn_ray(ctx, wi));
        if (!hit.hit) return 0.0f;
        f32 cos_l = v3_abs_dot(hit.n, v3_neg(wi));
        if (cos_l == 0.0f) return 0.0f;
        f32 pdf = (1.0f / sh->area) * (v3_dist_sq(ctx.p, hit.p) / cos_l);
        return c_isfinitef(pdf) ? pdf : 0.0f;
    }

    case PBRT_LSHAPE_NONE:
        return 0.0f;
    }
    return 0.0f;
}

/* ============================================================================
 * 4. LightBounds & CompactLightBounds (Exact pbrt-v4)
 * ============================================================================ */

PbrtLightBounds pbrt_light_bounds_empty(void) {
    return (PbrtLightBounds){
        bounds3f_empty(), vec3(0.0f, 0.0f, 1.0f), 0.0f, 1.0f, 0.0f, false
    };
}

PbrtLightBounds pbrt_light_bounds_make(Bounds3f b, Vec3f w, f32 phi,
                                       f32 cos_theta_o, f32 cos_theta_e, bool two_sided) {
    return (PbrtLightBounds){ b, v3_norm(w), phi, cos_theta_o, cos_theta_e, two_sided };
}

PbrtLightBounds pbrt_light_bounds_union(PbrtLightBounds a, PbrtLightBounds b) {
    if (a.phi == 0.0f) return b;
    if (b.phi == 0.0f) return a;
    PbrtDirCone cone = pbrt_dir_cone_union(pbrt_dir_cone_make(a.w, a.cos_theta_o),
                                           pbrt_dir_cone_make(b.w, b.cos_theta_o));
    return pbrt_light_bounds_make(bounds3f_union(a.bounds, b.bounds),
                                  cone.w, a.phi + b.phi,
                                  cone.cos_theta,
                                  f32_min(a.cos_theta_e, b.cos_theta_e),
                                  a.two_sided | b.two_sided);
}

PBRT_INLINE f32 cos_sub_clamped(f32 sin_a, f32 cos_a, f32 sin_b, f32 cos_b) {
    if (cos_a > cos_b) return 1.0f;
    return cos_a * cos_b + sin_a * sin_b;
}

PBRT_INLINE f32 sin_sub_clamped(f32 sin_a, f32 cos_a, f32 sin_b, f32 cos_b) {
    if (cos_a > cos_b) return 0.0f;
    return sin_a * cos_b - cos_a * sin_b;
}

static f32 eval_light_bounds_importance(Bounds3f bounds, Vec3f w, f32 phi,
                                        f32 cos_theta_o, f32 cos_theta_e, bool two_sided,
                                        Vec3f p, Vec3f n) {
    if (!(phi > 0.0f)) return 0.0f;
    Vec3f pc = v3_scale(v3_add(bounds.pmin, bounds.pmax), 0.5f);
    f32 d2 = v3_dist_sq(p, pc);
    d2 = f32_max(d2, v3_len(bounds3f_diagonal(bounds)) * 0.5f);
    if (d2 == 0.0f) d2 = 1e-12f;

    Vec3f wi = v3_norm(v3_sub(p, pc));
    f32 cos_theta_w = v3_dot(w, wi);
    if (two_sided) cos_theta_w = c_fabsf(cos_theta_w);
    f32 sin_theta_w = c_safe_sqrtf(1.0f - cos_theta_w * cos_theta_w);

    f32 cos_theta_b = pbrt_bound_subtended_directions(bounds, p).cos_theta;
    f32 sin_theta_b = c_safe_sqrtf(1.0f - cos_theta_b * cos_theta_b);

    f32 sin_theta_o = c_safe_sqrtf(1.0f - cos_theta_o * cos_theta_o);
    f32 cos_theta_x = cos_sub_clamped(sin_theta_w, cos_theta_w, sin_theta_o, cos_theta_o);
    f32 sin_theta_x = sin_sub_clamped(sin_theta_w, cos_theta_w, sin_theta_o, cos_theta_o);
    f32 cos_thetap = cos_sub_clamped(sin_theta_x, cos_theta_x, sin_theta_b, cos_theta_b);
    if (cos_thetap <= cos_theta_e)
        return 0.0f;

    f32 importance = phi * cos_thetap / d2;
    if (v3_len_sq(n) > 0.0f) {
        f32 cos_theta_i = v3_abs_dot(wi, n);
        f32 sin_theta_i = c_safe_sqrtf(1.0f - cos_theta_i * cos_theta_i);
        f32 cos_thetap_i = cos_sub_clamped(sin_theta_i, cos_theta_i, sin_theta_b, cos_theta_b);
        importance *= cos_thetap_i;
    }
    return f32_max(importance, 0.0f);
}

f32 pbrt_light_bounds_importance(const PbrtLightBounds *lb, Vec3f p, Vec3f n) {
    if (!lb) return 0.0f;
    return eval_light_bounds_importance(lb->bounds, lb->w, lb->phi,
                                        lb->cos_theta_o, lb->cos_theta_e, lb->two_sided,
                                        p, n);
}

PBRT_INLINE u32 clb_quantize_cos(f32 c) {
    c = f32_clamp(c, -1.0f, 1.0f);
    f32 q = c_floorf(32767.0f * ((c + 1.0f) * 0.5f));
    return (u32)i32_clamp((i32)q, 0, 32767);
}

PBRT_INLINE f32 clb_quantize_bound(f32 c, f32 mn, f32 mx) {
    if (mn == mx) return 0.0f;
    return 65535.0f * f32_clamp((c - mn) / (mx - mn), 0.0f, 1.0f);
}

static PbrtCompactLightBounds clb_make(const PbrtLightBounds *lb, Bounds3f allb) {
    PbrtCompactLightBounds cb = {};
    cb.w = pbrt_oct_vec_encode(v3_norm(lb->w));
    cb.phi = lb->phi;
    cb.q_cos_theta_o = clb_quantize_cos(lb->cos_theta_o);
    cb.q_cos_theta_e = clb_quantize_cos(lb->cos_theta_e);
    cb.two_sided = lb->two_sided ? 1u : 0u;
    const f32 lo[3] = { lb->bounds.pmin.x, lb->bounds.pmin.y, lb->bounds.pmin.z };
    const f32 hi[3] = { lb->bounds.pmax.x, lb->bounds.pmax.y, lb->bounds.pmax.z };
    const f32 alo[3] = { allb.pmin.x, allb.pmin.y, allb.pmin.z };
    const f32 ahi[3] = { allb.pmax.x, allb.pmax.y, allb.pmax.z };
    for (i32 c = 0; c < 3; ++c) {
        cb.qb[0][c] = (u16)i32_clamp((i32)c_floorf(clb_quantize_bound(lo[c], alo[c], ahi[c])), 0, 65535);
        cb.qb[1][c] = (u16)i32_clamp((i32)c_ceilf(clb_quantize_bound(hi[c], alo[c], ahi[c])), 0, 65535);
    }
    return cb;
}

PBRT_INLINE Vec3f clb_oct_decode_unnorm(PbrtOctVec ov) {
    Vec3f v;
    v.x = -1.0f + (2.0f / 65535.0f) * (f32)ov.x;
    v.y = -1.0f + (2.0f / 65535.0f) * (f32)ov.y;
    v.z = 1.0f - (c_fabsf(v.x) + c_fabsf(v.y));
    if (v.z < 0.0f) {
        f32 xo = v.x;
        v.x = (1.0f - c_fabsf(v.y)) * c_copysignf(1.0f, xo);
        v.y = (1.0f - c_fabsf(xo)) * c_copysignf(1.0f, v.y);
    }
    return v;
}

/* 2-wide SIMD sibling CompactLightBounds importance (matches v4o/src/pbrt/lightsamplers.h:275) */
PBRT_INLINE void clb_importance2(const PbrtCompactLightBounds *b0,
                                 const PbrtCompactLightBounds *b1,
                                 Vec3f p_rel, Vec3f half_diag_scale,
                                 Vec3f n, bool has_normal,
                                 f32 *imp0, f32 *imp1) {
    Vec3f diff0 = {
        p_rel.x - (f32)((i32)b0->qb[0][0] + (i32)b0->qb[1][0]) * half_diag_scale.x,
        p_rel.y - (f32)((i32)b0->qb[0][1] + (i32)b0->qb[1][1]) * half_diag_scale.y,
        p_rel.z - (f32)((i32)b0->qb[0][2] + (i32)b0->qb[1][2]) * half_diag_scale.z
    };
    Vec3f half0 = {
        (f32)((i32)b0->qb[1][0] - (i32)b0->qb[0][0]) * half_diag_scale.x,
        (f32)((i32)b0->qb[1][1] - (i32)b0->qb[0][1]) * half_diag_scale.y,
        (f32)((i32)b0->qb[1][2] - (i32)b0->qb[0][2]) * half_diag_scale.z
    };
    Vec3f diff1 = {
        p_rel.x - (f32)((i32)b1->qb[0][0] + (i32)b1->qb[1][0]) * half_diag_scale.x,
        p_rel.y - (f32)((i32)b1->qb[0][1] + (i32)b1->qb[1][1]) * half_diag_scale.y,
        p_rel.z - (f32)((i32)b1->qb[0][2] + (i32)b1->qb[1][2]) * half_diag_scale.z
    };
    Vec3f half1 = {
        (f32)((i32)b1->qb[1][0] - (i32)b1->qb[0][0]) * half_diag_scale.x,
        (f32)((i32)b1->qb[1][1] - (i32)b1->qb[0][1]) * half_diag_scale.y,
        (f32)((i32)b1->qb[1][2] - (i32)b1->qb[0][2]) * half_diag_scale.z
    };

    f32 raw_d2_0 = v3_len_sq(diff0), raw_d2_1 = v3_len_sq(diff1);
    f32 rad2_0   = v3_len_sq(half0), rad2_1   = v3_len_sq(half1);

    Vec3f wu0 = clb_oct_decode_unnorm(b0->w);
    Vec3f wu1 = clb_oct_decode_unnorm(b1->w);
    f32 wl2_0 = v3_len_sq(wu0), wl2_1 = v3_len_sq(wu1);

    constexpr f32 k_cos_scale = 2.0f / 32767.0f;
    f32 cos_o0 = (f32)b0->q_cos_theta_o * k_cos_scale - 1.0f;
    f32 cos_o1 = (f32)b1->q_cos_theta_o * k_cos_scale - 1.0f;
    f32 cos_e0 = (f32)b0->q_cos_theta_e * k_cos_scale - 1.0f;
    f32 cos_e1 = (f32)b1->q_cos_theta_e * k_cos_scale - 1.0f;

    /* 4-wide sqrt #1: [rad0, rad1, sin_o0, sin_o1] */
    f32x4 vzero = { 0.0f, 0.0f, 0.0f, 0.0f };
    f32x4 sq1 = { rad2_0, rad2_1, 1.0f - cos_o0 * cos_o0, 1.0f - cos_o1 * cos_o1 };
    f32x4 rt1 = __builtin_elementwise_sqrt((sq1 > vzero) ? sq1 : vzero);
    f32 rad0 = rt1[0], rad1 = rt1[1], sin_o0 = rt1[2], sin_o1 = rt1[3];

    /* 4-wide rsqrt + 1 NR step for [inv_d0, inv_d1, inv_w0, inv_w1] */
    f32x4 vr_raw  = { raw_d2_0, raw_d2_1, wl2_0, wl2_1 };
    f32x4 veps    = { 1e-30f, 1e-30f, 1e-30f, 1e-30f };
    f32x4 vr_safe = (vr_raw > veps) ? vr_raw : veps;
#ifdef __SSE__
    f32x4 r = __builtin_ia32_rsqrtps(vr_safe);
    r = r * ((f32x4){ 1.5f, 1.5f, 1.5f, 1.5f } - (f32x4){ 0.5f, 0.5f, 0.5f, 0.5f } * vr_safe * r * r);
#else
    f32x4 r = (f32x4){ 1.0f, 1.0f, 1.0f, 1.0f } / __builtin_elementwise_sqrt(vr_safe);
#endif
    f32 inv_d0 = (raw_d2_0 > 0.0f) ? r[0] : 0.0f;
    f32 inv_d1 = (raw_d2_1 > 0.0f) ? r[1] : 0.0f;
    f32 inv_w0 = (wl2_0 > 0.0f) ? r[2] : 0.0f;
    f32 inv_w1 = (wl2_1 > 0.0f) ? r[3] : 0.0f;

    Vec3f wi0 = v3_scale(diff0, inv_d0);
    Vec3f wi1 = v3_scale(diff1, inv_d1);

    f32 cos_w0 = v3_dot(wu0, wi0) * inv_w0;
    if (b0->two_sided) cos_w0 = c_fabsf(cos_w0);
    f32 cos_w1 = v3_dot(wu1, wi1) * inv_w1;
    if (b1->two_sided) cos_w1 = c_fabsf(cos_w1);

    bool in0 = raw_d2_0 < rad2_0;
    bool in1 = raw_d2_1 < rad2_1;
    f32 sin2_max0 = in0 ? 0.0f : f32_min(1.0f, rad2_0 * inv_d0 * inv_d0);
    f32 sin2_max1 = in1 ? 0.0f : f32_min(1.0f, rad2_1 * inv_d1 * inv_d1);

    /* 4-wide sqrt #2: [sin_w0, sin_w1, cos_b0, cos_b1] */
    f32x4 sq2 = { 1.0f - cos_w0 * cos_w0, 1.0f - cos_w1 * cos_w1,
                  1.0f - sin2_max0, 1.0f - sin2_max1 };
    f32x4 rt2 = __builtin_elementwise_sqrt((sq2 > vzero) ? sq2 : vzero);
    f32 sin_w0 = rt2[0], sin_w1 = rt2[1];
    f32 cos_b0 = in0 ? -1.0f : rt2[2];
    f32 cos_b1 = in1 ? -1.0f : rt2[3];
    f32 sin_b0 = in0 ? 0.0f : f32_min(1.0f, rad0 * inv_d0);
    f32 sin_b1 = in1 ? 0.0f : f32_min(1.0f, rad1 * inv_d1);

    f32 cos_x0 = (cos_w0 > cos_o0) ? 1.0f : (cos_w0 * cos_o0 + sin_w0 * sin_o0);
    f32 sin_x0 = (cos_w0 > cos_o0) ? 0.0f : (sin_w0 * cos_o0 - cos_w0 * sin_o0);
    f32 cos_p0 = (cos_x0 > cos_b0) ? 1.0f : (cos_x0 * cos_b0 + sin_x0 * sin_b0);

    f32 cos_x1 = (cos_w1 > cos_o1) ? 1.0f : (cos_w1 * cos_o1 + sin_w1 * sin_o1);
    f32 sin_x1 = (cos_w1 > cos_o1) ? 0.0f : (sin_w1 * cos_o1 - cos_w1 * sin_o1);
    f32 cos_p1 = (cos_x1 > cos_b1) ? 1.0f : (cos_x1 * cos_b1 + sin_x1 * sin_b1);

    f32 cos_pi0 = 1.0f, cos_pi1 = 1.0f;
    if (has_normal) {
        f32 cos_i0 = v3_abs_dot(wi0, n);
        f32 cos_i1 = v3_abs_dot(wi1, n);
        f32x4 sq3 = { 1.0f - cos_i0 * cos_i0, 1.0f - cos_i1 * cos_i1, 0.0f, 0.0f };
        f32x4 rt3 = __builtin_elementwise_sqrt((sq3 > vzero) ? sq3 : vzero);
        cos_pi0 = (cos_i0 > cos_b0) ? 1.0f : (cos_i0 * cos_b0 + rt3[0] * sin_b0);
        cos_pi1 = (cos_i1 > cos_b1) ? 1.0f : (cos_i1 * cos_b1 + rt3[1] * sin_b1);
    }

    f32 num0 = (b0->phi > 0.0f && cos_p0 > cos_e0 && cos_p0 > 0.0f)
               ? (b0->phi * cos_p0 * cos_pi0) : 0.0f;
    f32 num1 = (b1->phi > 0.0f && cos_p1 > cos_e1 && cos_p1 > 0.0f)
               ? (b1->phi * cos_p1 * cos_pi1) : 0.0f;
    f32 d2_0 = f32_max(f32_max(raw_d2_0, rad0), 1e-12f);
    f32 d2_1 = f32_max(f32_max(raw_d2_1, rad1), 1e-12f);

    f32x4 vimp = (f32x4){ num0, num1, 0.0f, 0.0f } /
                 (f32x4){ d2_0, d2_1, 1.0f, 1.0f };
    vimp = (vimp > vzero) ? vimp : vzero;
    *imp0 = vimp[0];
    *imp1 = vimp[1];
}

PBRT_INLINE f32 clb_importance(const PbrtCompactLightBounds *cb, Vec3f p, Vec3f n, Bounds3f allb) {
    Bounds3f b = {
        { f32_lerp((f32)cb->qb[0][0] / 65535.0f, allb.pmin.x, allb.pmax.x),
          f32_lerp((f32)cb->qb[0][1] / 65535.0f, allb.pmin.y, allb.pmax.y),
          f32_lerp((f32)cb->qb[0][2] / 65535.0f, allb.pmin.z, allb.pmax.z) },
        { f32_lerp((f32)cb->qb[1][0] / 65535.0f, allb.pmin.x, allb.pmax.x),
          f32_lerp((f32)cb->qb[1][1] / 65535.0f, allb.pmin.y, allb.pmax.y),
          f32_lerp((f32)cb->qb[1][2] / 65535.0f, allb.pmin.z, allb.pmax.z) }
    };
    f32 cos_o = 2.0f * ((f32)cb->q_cos_theta_o / 32767.0f) - 1.0f;
    f32 cos_e = 2.0f * ((f32)cb->q_cos_theta_e / 32767.0f) - 1.0f;
    Vec3f w = pbrt_oct_vec_decode(cb->w);
    return eval_light_bounds_importance(b, w, cb->phi, cos_o, cos_e, cb->two_sided != 0, p, n);
}

/* ============================================================================
 * 5. Portal Helper Functions (Exact pbrt-v4)
 * ============================================================================ */

static bool portal_image_from_render(const PbrtLight *l, Vec3f w_render,
                                     Vec2f *out_uv, f32 *out_duv_dw) {
    Vec3f w = frame_to_local(l->portal_frame, w_render);
    if (w.z <= 0.0f) return false;
    if (out_duv_dw)
        *out_duv_dw = (PBRT_PI * PBRT_PI) * (1.0f - w.x * w.x) * (1.0f - w.y * w.y) / w.z;
    f32 alpha = c_atan2f(w.x, w.z);
    f32 beta  = c_atan2f(w.y, w.z);
    if (out_uv) {
        *out_uv = vec2(f32_clamp((alpha + PBRT_PI_OVER_2) * PBRT_INV_PI, 0.0f, 1.0f),
                       f32_clamp((beta + PBRT_PI_OVER_2) * PBRT_INV_PI, 0.0f, 1.0f));
    }
    return true;
}

static Vec3f portal_render_from_image(const PbrtLight *l, Vec2f uv, f32 *out_duv_dw) {
    f32 u = f32_clamp(uv.x, 1e-6f, 1.0f - 1e-6f);
    f32 v = f32_clamp(uv.y, 1e-6f, 1.0f - 1e-6f);
    f32 alpha = -PBRT_PI_OVER_2 + u * PBRT_PI;
    f32 beta  = -PBRT_PI_OVER_2 + v * PBRT_PI;
    f32 x = c_tanf(alpha), y = c_tanf(beta);
    Vec3f w = v3_norm(vec3(x, y, 1.0f));
    if (out_duv_dw)
        *out_duv_dw = (w.z > 0.0f) ? ((PBRT_PI * PBRT_PI) * (1.0f - w.x * w.x) * (1.0f - w.y * w.y) / w.z) : 0.0f;
    return frame_from_local(l->portal_frame, w);
}

static bool portal_image_bounds(const PbrtLight *l, Vec3f p, Bounds2f *out_b) {
    Vec2f p0, p1;
    if (!portal_image_from_render(l, v3_norm(v3_sub(l->portal[0], p)), &p0, nullptr))
        return false;
    if (!portal_image_from_render(l, v3_norm(v3_sub(l->portal[2], p)), &p1, nullptr))
        return false;
    *out_b = bounds2f_make(p0, p1);
    return true;
}

static f32 portal_area(const PbrtLight *l) {
    return v3_len(v3_sub(l->portal[1], l->portal[0])) *
           v3_len(v3_sub(l->portal[3], l->portal[0]));
}

/* ============================================================================
 * 6. Light Constructors & Destructor
 * ============================================================================ */

void pbrt_light_init_point(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                           f32 scale, i32 medium_id) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_POINT;
    l->type = PBRT_LTYPE_DELTA_POSITION;
    l->render_from_light = render_from_light;
    l->spec = I;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = medium_id;
    l->alpha_tex_id = -1;
}

void pbrt_light_init_distant(PbrtLight *l, Transform render_from_light, PbrtSpecParam L,
                             f32 scale) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_DISTANT;
    l->type = PBRT_LTYPE_DELTA_DIRECTION;
    l->render_from_light = render_from_light;
    l->spec = L;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = 1.0f;
    l->alpha_tex_id = -1;
}

void pbrt_light_init_spot(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                          f32 scale, f32 total_width_deg, f32 falloff_start_deg, i32 medium_id) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_SPOT;
    l->type = PBRT_LTYPE_DELTA_POSITION;
    l->render_from_light = render_from_light;
    l->spec = I;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = medium_id;
    if (falloff_start_deg > total_width_deg)
        falloff_start_deg = total_width_deg;
    l->cos_total_width = c_cosf(pbrt_radians(total_width_deg));
    l->cos_falloff_start = c_cosf(pbrt_radians(falloff_start_deg));
    l->alpha_tex_id = -1;
}

bool pbrt_light_init_projection(PbrtLight *l, Transform render_from_light,
                                CImage image, bool owns_image, const RGBColorSpace *cs,
                                f32 scale, f32 fov_deg, i32 medium_id) {
    memset(l, 0, sizeof(*l));
    if (image.width <= 0 || image.height <= 0 || (!image.pixels_f32 && !image.pixels_u8))
        return false;

    l->kind = PBRT_LIGHT_PROJECTION;
    l->type = PBRT_LTYPE_DELTA_POSITION;
    l->render_from_light = render_from_light;
    l->image = image;
    l->has_image = true;
    l->owns_image = owns_image;
    l->image_cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    l->scale = scale;
    l->medium_id = medium_id;
    l->proj_fov = fov_deg;
    l->proj_hither = 1e-3f;
    l->alpha_tex_id = -1;

    f32 aspect = (f32)image.width / (f32)image.height;
    if (aspect > 1.0f)
        l->proj_screen_bounds = (Bounds2f){ { -aspect, -1.0f }, { aspect, 1.0f } };
    else
        l->proj_screen_bounds = (Bounds2f){ { -1.0f, -1.0f / aspect }, { 1.0f, 1.0f / aspect } };
    l->proj_screen_from_light = xf_perspective(fov_deg, l->proj_hither, 1e30f);
    l->proj_light_from_screen = xf_invert(l->proj_screen_from_light);
    f32 opposite = c_tanf(pbrt_radians(fov_deg) * 0.5f);
    l->proj_area = 4.0f * opposite * opposite * (aspect > 1.0f ? aspect : (1.0f / aspect));

    i32 w = image.width, h = image.height;
    f32 *d = (f32 *)sys_alloc((usize)w * (usize)h * sizeof(f32));
    for (i32 y = 0; y < h; ++y) {
        for (i32 x = 0; x < w; ++x) {
            Vec2f ps = bounds2f_lerp(l->proj_screen_bounds,
                                     vec2(((f32)x + 0.5f) / (f32)w, ((f32)y + 0.5f) / (f32)h));
            Vec3f wl = v3_norm(xf_point(&l->proj_light_from_screen, vec3(ps.x, ps.y, 0.0f)));
            f32 ct = f32_max(0.0f, wl.z);
            f32 dwdA = ct * ct * ct;
            d[(usize)y * (usize)w + (usize)x] = cimg_pixel_avg(&l->image, x, y) * dwdA;
        }
    }
    pbrt_pc2d_init(&l->distrib, d, w, h, l->proj_screen_bounds);
    l->has_distrib = true;
    sys_free(d);
    return true;
}

bool pbrt_light_init_goniometric(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                                 f32 scale, CImage image, bool owns_image, i32 medium_id) {
    memset(l, 0, sizeof(*l));
    if (image.width <= 0 || image.height <= 0 || (!image.pixels_f32 && !image.pixels_u8))
        return false;

    l->kind = PBRT_LIGHT_GONIOMETRIC;
    l->type = PBRT_LTYPE_DELTA_POSITION;
    l->render_from_light = render_from_light;
    l->spec = I;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = medium_id;
    l->image = image;
    l->has_image = true;
    l->owns_image = owns_image;
    l->alpha_tex_id = -1;

    i32 w = image.width, h = image.height;
    f32 *d = (f32 *)sys_alloc((usize)w * (usize)h * sizeof(f32));
    for (i32 y = 0; y < h; ++y)
        for (i32 x = 0; x < w; ++x)
            d[(usize)y * (usize)w + (usize)x] = f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP));
    pbrt_pc2d_init(&l->distrib, d, w, h, (Bounds2f){ { 0.0f, 0.0f }, { 1.0f, 1.0f } });
    l->has_distrib = true;
    sys_free(d);
    return true;
}

void pbrt_light_init_uniform_infinite(PbrtLight *l, Transform render_from_light,
                                      PbrtSpecParam L, f32 scale) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_UNIFORM_INFINITE;
    l->type = PBRT_LTYPE_INFINITE;
    l->render_from_light = render_from_light;
    l->spec = L;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = 1.0f;
    l->alpha_tex_id = -1;
}

bool pbrt_light_init_image_infinite(PbrtLight *l, Transform render_from_light,
                                    CImage image, bool owns_image, const RGBColorSpace *cs,
                                    f32 scale) {
    memset(l, 0, sizeof(*l));
    if (image.width <= 0 || image.height <= 0 || (!image.pixels_f32 && !image.pixels_u8))
        return false;

    l->kind = PBRT_LIGHT_IMAGE_INFINITE;
    l->type = PBRT_LTYPE_INFINITE;
    l->render_from_light = render_from_light;
    l->image = image;
    l->has_image = true;
    l->owns_image = owns_image;
    l->image_cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = 1.0f;
    l->alpha_tex_id = -1;

    i32 w = image.width, h = image.height;
    usize npix = (usize)w * (usize)h;
    f32 *d = (f32 *)sys_alloc(npix * sizeof(f32));
    f64 sum = 0.0;
    for (i32 y = 0; y < h; ++y) {
        for (i32 x = 0; x < w; ++x) {
            f32 v = cimg_pixel_avg(&l->image, x, y);
            d[(usize)y * (usize)w + (usize)x] = v;
            sum += (f64)v;
        }
    }
    Bounds2f dom = { { 0.0f, 0.0f }, { 1.0f, 1.0f } };
    pbrt_pc2d_init(&l->distrib, d, w, h, dom);
    l->has_distrib = true;

    /* CRITICAL pbrt-v4/ll parity fix: compensated distribution max(0, L(u,v) - avg_L) */
    f32 avg = (f32)(sum / (f64)npix);
    bool any_pos = false;
    for (usize i = 0; i < npix; ++i) {
        f32 cv = d[i] - avg;
        if (cv > 0.0f) {
            d[i] = cv;
            any_pos = true;
        } else {
            d[i] = 0.0f;
        }
    }
    if (!any_pos) {
        for (usize i = 0; i < npix; ++i) d[i] = 1.0f;
    }
    pbrt_pc2d_init(&l->compensated_distrib, d, w, h, dom);
    l->has_comp_distrib = true;
    sys_free(d);
    return true;
}

typedef struct PortalResampleCtx {
    PbrtLight    *l;
    const CImage *eq_img;
    f32          *dist_vals;
    i32           w, h;
} PortalResampleCtx;

static void portal_resample_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    PortalResampleCtx *c = (PortalResampleCtx *)raw;
    PbrtLight *l = c->l;
    const CImage *eq = c->eq_img;
    i32 w = c->w, h = c->h;
    f32 inv_w = 1.0f / (f32)w, inv_h = 1.0f / (f32)h;

    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        f32 v = ((f32)y + 0.5f) * inv_h;
        for (i32 x = 0; x < w; ++x) {
            f32 u = ((f32)x + 0.5f) * inv_w;
            f32 duv_dw = 0.0f;
            Vec3f wr = portal_render_from_image(l, vec2(u, v), &duv_dw);
            Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, wr));
            Vec2f uv_eq = pbrt_equal_area_sphere_to_square(wl);
            Vec3f rgb = cimg_bilerp_rgb(eq, uv_eq, CIMG_WRAP_OCTAHEDRAL);
            f32 r = f32_max(0.0f, rgb.x);
            f32 g = f32_max(0.0f, rgb.y);
            f32 b = f32_max(0.0f, rgb.z);
            usize p_idx = (usize)y * (usize)w + (usize)x;
            l->image.pixels_f32[p_idx * 3 + 0] = r;
            l->image.pixels_f32[p_idx * 3 + 1] = g;
            l->image.pixels_f32[p_idx * 3 + 2] = b;
            c->dist_vals[p_idx] = (r + g + b) * (1.0f / 3.0f) * duv_dw;
        }
    }
}

bool pbrt_light_init_portal_infinite(PbrtLight *l, Transform render_from_light,
                                     const CImage *equal_area_image, const RGBColorSpace *cs,
                                     f32 scale, const Vec3f portal[4]) {
    memset(l, 0, sizeof(*l));
    if (!equal_area_image || equal_area_image->width <= 0 || equal_area_image->height <= 0 || !portal)
        return false;

    l->kind = PBRT_LIGHT_PORTAL_IMAGE_INFINITE;
    l->type = PBRT_LTYPE_INFINITE;
    l->render_from_light = render_from_light;
    l->image_cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = 1.0f;
    l->alpha_tex_id = -1;

    for (i32 i = 0; i < 4; ++i) l->portal[i] = portal[i];
    Vec3f p01 = v3_norm(v3_sub(portal[1], portal[0]));
    Vec3f p03 = v3_norm(v3_sub(portal[3], portal[0]));
    l->portal_frame = frame_from_xy(p03, p01);

    i32 w = equal_area_image->width, h = equal_area_image->height;
    l->image.width = w;
    l->image.height = h;
    l->image.n_channels = 3;
    l->image.fmt = CIMG_FMT_FLOAT;
    l->image.colorspace = (CImgColorSpace)l->image_cs->id;
    l->image.pixels_f32 = (f32 *)sys_alloc((usize)w * (usize)h * 3u * sizeof(f32));
    l->has_image = true;
    l->owns_image = true;

    f32 *d = (f32 *)sys_alloc((usize)w * (usize)h * sizeof(f32));
    PortalResampleCtx rctx = { l, equal_area_image, d, w, h };
    if (h > 16 && sys_parallel_nthreads() > 1)
        sys_parallel_for(0, h, 4, portal_resample_rows, &rctx);
    else
        portal_resample_rows(0, h, 0, &rctx);

    pbrt_wpc2d_init(&l->portal_distrib, d, w, h);
    l->has_portal_distrib = true;
    sys_free(d);
    return true;
}

void pbrt_light_init_diffuse_area(PbrtLight *l, Transform render_from_light,
                                  PbrtLightShape shape, PbrtSpecParam L,
                                  const CImage *opt_image, bool take_image_ownership,
                                  const RGBColorSpace *image_cs, f32 scale,
                                  bool two_sided, i32 alpha_tex_id, bool alpha_const_zero,
                                  i32 medium_id) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_DIFFUSE_AREA;
    /* Match pbrt-v4: constant zero-alpha invisible area light -> DeltaPosition so MIS is disabled */
    l->type = alpha_const_zero ? PBRT_LTYPE_DELTA_POSITION : PBRT_LTYPE_AREA;
    l->render_from_light = render_from_light;
    l->shape = shape;
    l->spec = L;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->two_sided = two_sided;
    l->alpha_tex_id = alpha_const_zero ? -1 : alpha_tex_id;
    l->medium_id = medium_id;

    if (opt_image && opt_image->width > 0 && opt_image->height > 0) {
        l->image = *opt_image;
        l->has_image = true;
        l->owns_image = take_image_ownership;
        l->image_cs = image_cs ? image_cs : pbrt_colorspace_get(PBRT_CS_SRGB);
        if (l->shape.kind == PBRT_LSHAPE_BLP && !l->shape.blp.emission_distrib)
            pbrt_lshape_blp_set_image_distrib(&l->shape, &l->image);
    }
}

void pbrt_light_destroy(PbrtLight *l) {
    if (!l) return;
    pbrt_spec_param_destroy(&l->spec);
    if (l->owns_image && l->has_image)
        c_image_free(&l->image);
    if (l->has_distrib)
        pbrt_pc2d_destroy(&l->distrib);
    if (l->has_comp_distrib)
        pbrt_pc2d_destroy(&l->compensated_distrib);
    if (l->has_portal_distrib)
        pbrt_wpc2d_destroy(&l->portal_distrib);
    if (l->kind == PBRT_LIGHT_DIFFUSE_AREA)
        pbrt_lshape_destroy(&l->shape);
    memset(l, 0, sizeof(*l));
}

/* ============================================================================
 * 7. Unified Light API
 * ============================================================================ */

void pbrt_light_preprocess(PbrtLight *l, Bounds3f scene_bounds) {
    if (!l) return;
    Vec3f c;
    f32 r;
    bounds3f_bounding_sphere(scene_bounds, &c, &r);
    if (!(r > 0.0f) || !c_isfinitef(r)) {
        c = vec3(0.0f, 0.0f, 0.0f);
        r = 1.0f;
    }
    l->scene_center = c;
    l->scene_radius = r;
}

static bool area_alpha_masked(const PbrtLight *l, Vec3f p, Vec2f uv,
                              PbrtLightAlphaFn alpha_fn, void *alpha_ctx) {
    if (l->alpha_tex_id < 0 || !alpha_fn) return false;
    f32 a = alpha_fn(alpha_ctx, l->alpha_tex_id, uv, l->shape.face_index);
    if (a >= 1.0f) return false;
    if (a <= 0.0f) return true;
    /* Canonicalize -0.0f before hashing */
    Vec3f pc = { p.x + 0.0f, p.y + 0.0f, p.z + 0.0f };
    u64 h = pbrt_murmur_hash64a(&pc, sizeof(pc), 0);
    f32 u = f32_min((f32)(h >> 40) * 0x1p-24f, PBRT_ONE_MINUS_EPS);
    return u > a;
}

static SampledSpectrum proj_eval_i(const PbrtLight *l, Vec3f w, const SampledWavelengths *swl) {
    if (w.z < l->proj_hither) return spec_zero();
    Vec3f ps = xf_point(&l->proj_screen_from_light, w);
    if (ps.x < l->proj_screen_bounds.pmin.x || ps.x > l->proj_screen_bounds.pmax.x ||
        ps.y < l->proj_screen_bounds.pmin.y || ps.y > l->proj_screen_bounds.pmax.y)
        return spec_zero();
    Vec2f uv = bounds2f_offset(l->proj_screen_bounds, vec2(ps.x, ps.y));
    Vec3f rgb = cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_CLAMP);
    rgb = v3_max(rgb, vec3_splat(0.0f));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

static SampledSpectrum gonio_eval_i(const PbrtLight *l, Vec3f w, const SampledWavelengths *swl) {
    Vec2f uv = pbrt_equal_area_sphere_to_square(w);
    f32 v = f32_max(0.0f, cimg_lookup_nearest_ch0(&l->image, uv, CIMG_WRAP_OCTAHEDRAL));
    return spec_splat(l->scale * v) * pbrt_spec_param_sample(&l->spec, swl);
}

static SampledSpectrum spot_eval_i(const PbrtLight *l, Vec3f w, const SampledWavelengths *swl) {
    f32 falloff = pbrt_smoothstep(w.z, l->cos_total_width, l->cos_falloff_start);
    if (falloff <= 0.0f) return spec_zero();
    return spec_splat(falloff * l->scale) * pbrt_spec_param_sample(&l->spec, swl);
}

static SampledSpectrum image_inf_le(const PbrtLight *l, Vec2f uv, const SampledWavelengths *swl) {
    Vec3f rgb = cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_OCTAHEDRAL);
    rgb = v3_max(rgb, vec3_splat(0.0f));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

static SampledSpectrum portal_image_lookup(const PbrtLight *l, Vec2f uv, const SampledWavelengths *swl) {
    Vec3f rgb = cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_CLAMP);
    rgb = v3_max(rgb, vec3_splat(0.0f));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

SampledSpectrum pbrt_light_le(const PbrtLight *l, Ray ray, const SampledWavelengths *swl) {
    if (!l) return spec_zero();
    switch (l->kind) {
    case PBRT_LIGHT_UNIFORM_INFINITE:
        return spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);

    case PBRT_LIGHT_IMAGE_INFINITE: {
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, ray.d));
        Vec2f uv = pbrt_equal_area_sphere_to_square(wl);
        return image_inf_le(l, uv, swl);
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        Vec2f uv;
        Bounds2f b;
        if (!portal_image_from_render(l, v3_norm(ray.d), &uv, nullptr))
            return spec_zero();
        if (!portal_image_bounds(l, ray.o, &b))
            return spec_zero();
        if (uv.x < b.pmin.x || uv.x > b.pmax.x || uv.y < b.pmin.y || uv.y > b.pmax.y)
            return spec_zero();
        return portal_image_lookup(l, uv, swl);
    }

    default:
        return spec_zero();
    }
}

SampledSpectrum pbrt_light_l_area(const PbrtLight *l, Vec3f p, Vec3f n, Vec2f uv, Vec3f w,
                                  const SampledWavelengths *swl,
                                  PbrtLightAlphaFn alpha_fn, void *alpha_ctx) {
    if (!l || l->kind != PBRT_LIGHT_DIFFUSE_AREA)
        return spec_zero();
    if (!l->two_sided && v3_dot(n, w) < 0.0f)
        return spec_zero();
    if (area_alpha_masked(l, p, uv, alpha_fn, alpha_ctx))
        return spec_zero();
    if (l->has_image) {
        Vec2f uv_flip = vec2(uv.x, 1.0f - uv.y);
        Vec3f rgb = cimg_bilerp_rgb(&l->image, uv_flip, CIMG_WRAP_CLAMP);
        rgb = v3_max(rgb, vec3_splat(0.0f));
        return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
    }
    return spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);
}

PbrtLightLiSample pbrt_light_sample_li(const PbrtLight *l, PbrtLightSampleCtx ctx, Vec2f u,
                                       const SampledWavelengths *swl, bool allow_incomplete_pdf,
                                       PbrtLightAlphaFn alpha_fn, void *alpha_ctx) {
    PbrtLightLiSample out = {};
    out.medium_id = -1;
    if (!l) return out;
    out.medium_id = l->medium_id;
    out.is_delta = pbrt_light_type_is_delta(l->type);

    switch (l->kind) {
    case PBRT_LIGHT_POINT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f d = v3_sub(p, ctx.p);
        f32 d2 = v3_len_sq(d);
        if (d2 == 0.0f) return out;
        out.wi = v3_scale(d, 1.0f / c_sqrtf(d2));
        out.L = spec_splat(l->scale / d2) * pbrt_spec_param_sample(&l->spec, swl);
        out.pdf = 1.0f;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DISTANT: {
        Vec3f wi = v3_norm(xf_vec(&l->render_from_light, vec3(0.0f, 0.0f, 1.0f)));
        out.wi = wi;
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);
        out.pdf = 1.0f;
        out.p_light = v3_add(ctx.p, v3_scale(wi, 2.0f * l->scene_radius));
        out.medium_id = -1;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_SPOT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f d = v3_sub(p, ctx.p);
        f32 d2 = v3_len_sq(d);
        if (d2 == 0.0f) return out;
        Vec3f wi = v3_scale(d, 1.0f / c_sqrtf(d2));
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, v3_neg(wi)));
        SampledSpectrum Li = spot_eval_i(l, wl, swl) / spec_splat(d2);
        if (spec_is_zero(Li)) return out;
        out.L = Li;
        out.wi = wi;
        out.pdf = 1.0f;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PROJECTION: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f d = v3_sub(p, ctx.p);
        f32 d2 = v3_len_sq(d);
        if (d2 == 0.0f) return out;
        Vec3f wi = v3_scale(d, 1.0f / c_sqrtf(d2));
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, v3_neg(wi)));
        SampledSpectrum Li = proj_eval_i(l, wl, swl) / spec_splat(d2);
        if (spec_is_zero(Li)) return out;
        out.L = Li;
        out.wi = wi;
        out.pdf = 1.0f;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f d = v3_sub(p, ctx.p);
        f32 d2 = v3_len_sq(d);
        if (d2 == 0.0f) return out;
        Vec3f wi = v3_scale(d, 1.0f / c_sqrtf(d2));
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, v3_neg(wi)));
        SampledSpectrum Li = gonio_eval_i(l, wl, swl) / spec_splat(d2);
        out.L = Li;
        out.wi = wi;
        out.pdf = 1.0f;
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_UNIFORM_INFINITE: {
        if (allow_incomplete_pdf)
            return out;
        Vec3f wi = pbrt_sample_uniform_sphere(u);
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);
        out.wi = wi;
        out.pdf = pbrt_uniform_sphere_pdf();
        out.p_light = v3_add(ctx.p, v3_scale(wi, 2.0f * l->scene_radius));
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_IMAGE_INFINITE: {
        const PiecewiseConstant2D *dist = allow_incomplete_pdf ? &l->compensated_distrib : &l->distrib;
        f32 map_pdf = 0.0f;
        Vec2f uv = pbrt_pc2d_sample(dist, u, &map_pdf, nullptr);
        if (!(map_pdf > 0.0f)) return out;
        Vec3f wl = pbrt_equal_area_square_to_sphere(uv);
        Vec3f wi = v3_norm(xf_vec(&l->render_from_light, wl));
        out.L = image_inf_le(l, uv, swl);
        out.wi = wi;
        out.pdf = map_pdf * PBRT_INV_4PI;
        out.p_light = v3_add(ctx.p, v3_scale(wi, 2.0f * l->scene_radius));
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        Bounds2f b;
        if (!portal_image_bounds(l, ctx.p, &b))
            return out;
        Vec2f uv;
        f32 map_pdf = 0.0f;
        if (!pbrt_wpc2d_sample(&l->portal_distrib, u, b, &uv, &map_pdf))
            return out;
        f32 duv_dw = 0.0f;
        Vec3f wi = portal_render_from_image(l, uv, &duv_dw);
        if (!(duv_dw > 0.0f)) return out;
        f32 pdf = map_pdf / duv_dw;
        if (!(pdf > 0.0f) || !c_isfinitef(pdf)) return out;
        out.L = portal_image_lookup(l, uv, swl);
        out.wi = wi;
        out.pdf = pdf;
        out.p_light = v3_add(ctx.p, v3_scale(wi, 2.0f * l->scene_radius));
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        LShapeSample ss = lshape_sample_from_ctx(&l->shape, ctx, u);
        if (!ss.valid || !(ss.pdf > 0.0f))
            return out;
        Vec3f d = v3_sub(ss.p, ctx.p);
        f32 d2 = v3_len_sq(d);
        if (d2 == 0.0f) return out;
        if (area_alpha_masked(l, ss.p, ss.uv, alpha_fn, alpha_ctx))
            return out;
        Vec3f wi = v3_scale(d, 1.0f / c_sqrtf(d2));
        SampledSpectrum Le = pbrt_light_l_area(l, ss.p, ss.n, ss.uv, v3_neg(wi), swl,
                                               nullptr, nullptr);
        if (spec_is_zero(Le)) return out;
        out.L = Le;
        out.wi = wi;
        out.pdf = ss.pdf;
        out.p_light = ss.p;
        out.p_light_err = ss.p_err;
        out.n_light = ss.n;
        out.uv_light = ss.uv;
        out.valid = true;
        return out;
    }
    }
    return out;
}

f32 pbrt_light_pdf_li(const PbrtLight *l, PbrtLightSampleCtx ctx, Vec3f wi,
                      bool allow_incomplete_pdf) {
    if (!l) return 0.0f;
    switch (l->kind) {
    case PBRT_LIGHT_POINT:
    case PBRT_LIGHT_DISTANT:
    case PBRT_LIGHT_SPOT:
    case PBRT_LIGHT_PROJECTION:
    case PBRT_LIGHT_GONIOMETRIC:
        return 0.0f;

    case PBRT_LIGHT_UNIFORM_INFINITE:
        return allow_incomplete_pdf ? 0.0f : pbrt_uniform_sphere_pdf();

    case PBRT_LIGHT_IMAGE_INFINITE: {
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, wi));
        Vec2f uv = pbrt_equal_area_sphere_to_square(wl);
        const PiecewiseConstant2D *dist = allow_incomplete_pdf ? &l->compensated_distrib : &l->distrib;
        return pbrt_pc2d_pdf(dist, uv) * PBRT_INV_4PI;
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        f32 duv_dw = 0.0f;
        Vec2f uv;
        if (!portal_image_from_render(l, v3_norm(wi), &uv, &duv_dw) || !(duv_dw > 0.0f))
            return 0.0f;
        Bounds2f b;
        if (!portal_image_bounds(l, ctx.p, &b))
            return 0.0f;
        return pbrt_wpc2d_pdf(&l->portal_distrib, uv, b) / duv_dw;
    }

    case PBRT_LIGHT_DIFFUSE_AREA:
        return lshape_pdf_from_ctx(&l->shape, ctx, wi);
    }
    return 0.0f;
}

PbrtLightLeSample pbrt_light_sample_le(const PbrtLight *l, Vec2f u1, Vec2f u2,
                                       const SampledWavelengths *swl, f32 time,
                                       PbrtLightAlphaFn alpha_fn, void *alpha_ctx) {
    PbrtLightLeSample out = {};
    if (!l) return out;

    switch (l->kind) {
    case PBRT_LIGHT_POINT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f w = pbrt_sample_uniform_sphere(u1);
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);
        out.ray = ray_make(p, w, time, l->medium_id);
        out.p_light = p;
        out.pdf_pos = 1.0f;
        out.pdf_dir = pbrt_uniform_sphere_pdf();
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DISTANT: {
        Vec3f w = v3_norm(xf_vec(&l->render_from_light, vec3(0.0f, 0.0f, 1.0f)));
        Frame wf = frame_from_z(w);
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u1);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, 0.0f)), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(w, l->scene_radius));
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);
        out.ray = ray_make(ro, v3_neg(w), time, -1);
        out.p_light = ro;
        out.pdf_pos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        out.pdf_dir = 1.0f;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_SPOT: {
        f32 p_sec[2] = { 1.0f - l->cos_falloff_start, (l->cos_falloff_start - l->cos_total_width) * 0.5f };
        f32 sec_pdf = 0.0f;
        i32 sec = pbrt_sample_discrete(p_sec, 2, u2.x, &sec_pdf, nullptr);
        if (sec < 0 || sec_pdf <= 0.0f) return out;

        Vec3f wl;
        f32 pdf_dir = 0.0f;
        if (sec == 0) {
            wl = pbrt_sample_uniform_cone(u1, l->cos_falloff_start);
            pdf_dir = pbrt_uniform_cone_pdf(l->cos_falloff_start) * sec_pdf;
        } else {
            f32 ct = pbrt_sample_smoothstep(u1.x, l->cos_total_width, l->cos_falloff_start);
            f32 st = c_safe_sqrtf(1.0f - ct * ct);
            f32 phi = u1.y * 2.0f * PBRT_PI;
            wl = pbrt_spherical_direction(st, ct, phi);
            pdf_dir = pbrt_smoothstep_pdf(ct, l->cos_total_width, l->cos_falloff_start) *
                      sec_pdf * PBRT_INV_2PI;
        }
        if (!(pdf_dir > 0.0f)) return out;
        Ray r_local = ray_make(vec3(0.0f, 0.0f, 0.0f), wl, time, l->medium_id);
        Ray r_world = xf_ray(&l->render_from_light, r_local);
        r_world.d = v3_norm(r_world.d);
        out.L = spot_eval_i(l, wl, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = 1.0f;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PROJECTION: {
        f32 pdf = 0.0f;
        Vec2f ps = pbrt_pc2d_sample(&l->distrib, u1, &pdf, nullptr);
        if (!(pdf > 0.0f)) return out;
        Vec3f w = v3_norm(xf_point(&l->proj_light_from_screen, vec3(ps.x, ps.y, 0.0f)));
        f32 ct = w.z;
        if (!(ct > 0.0f)) return out;
        f32 pdf_dir = pdf * bounds2f_area(l->proj_screen_bounds) / (l->proj_area * ct * ct * ct);
        Vec2f uv = bounds2f_offset(l->proj_screen_bounds, ps);
        Vec3f rgb = v3_max(cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_CLAMP), vec3_splat(0.0f));
        Ray r_world = xf_ray(&l->render_from_light, ray_make(vec3(0.0f, 0.0f, 0.0f), w, time, l->medium_id));
        r_world.d = v3_norm(r_world.d);
        out.L = spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = 1.0f;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        f32 pdf = 0.0f;
        Vec2f uv = pbrt_pc2d_sample(&l->distrib, u1, &pdf, nullptr);
        if (!(pdf > 0.0f)) return out;
        Vec3f wl = pbrt_equal_area_square_to_sphere(uv);
        f32 pdf_dir = pdf * PBRT_INV_4PI;
        Ray r_world = xf_ray(&l->render_from_light, ray_make(vec3(0.0f, 0.0f, 0.0f), wl, time, l->medium_id));
        r_world.d = v3_norm(r_world.d);
        out.L = gonio_eval_i(l, wl, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = 1.0f;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_UNIFORM_INFINITE: {
        Vec3f w = pbrt_sample_uniform_sphere(u1);
        Frame wf = frame_from_z(v3_neg(w));
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u2);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, 0.0f)), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(v3_neg(w), l->scene_radius));
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample(&l->spec, swl);
        out.ray = ray_make(ro, w, time, -1);
        out.p_light = ro;
        out.pdf_pos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        out.pdf_dir = pbrt_uniform_sphere_pdf();
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_IMAGE_INFINITE: {
        f32 map_pdf = 0.0f;
        Vec2f uv = pbrt_pc2d_sample(&l->distrib, u1, &map_pdf, nullptr);
        if (!(map_pdf > 0.0f)) return out;
        Vec3f wl = pbrt_equal_area_square_to_sphere(uv);
        Vec3f w = v3_neg(v3_norm(xf_vec(&l->render_from_light, wl)));
        Frame wf = frame_from_z(v3_neg(w));
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u2);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, 0.0f)), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(v3_neg(w), l->scene_radius));
        out.L = image_inf_le(l, uv, swl);
        out.ray = ray_make(ro, w, time, -1);
        out.p_light = ro;
        out.pdf_pos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        out.pdf_dir = map_pdf * PBRT_INV_4PI;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        f32 map_pdf = 0.0f;
        Vec2f uv;
        Bounds2f full = { { 0.0f, 0.0f }, { 1.0f, 1.0f } };
        if (!pbrt_wpc2d_sample(&l->portal_distrib, u1, full, &uv, &map_pdf))
            return out;
        f32 duv_dw = 0.0f;
        Vec3f w = v3_neg(portal_render_from_image(l, uv, &duv_dw));
        if (!(duv_dw > 0.0f)) return out;
        Frame wf = frame_from_z(v3_neg(w));
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u2);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, 0.0f)), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(v3_neg(w), l->scene_radius));
        out.L = portal_image_lookup(l, uv, swl);
        out.ray = ray_make(ro, w, time, -1);
        out.p_light = ro;
        out.pdf_pos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        out.pdf_dir = map_pdf / duv_dw;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        LShapeSample ss = lshape_sample_area(&l->shape, u1);
        if (!ss.valid) return out;
        if (area_alpha_masked(l, ss.p, ss.uv, alpha_fn, alpha_ctx))
            return out;
        Vec3f w_loc;
        f32 pdf_dir;
        if (l->two_sided) {
            if (u2.x < 0.5f) {
                u2.x = f32_min(u2.x * 2.0f, PBRT_ONE_MINUS_EPS);
                w_loc = pbrt_sample_cosine_hemisphere(u2);
            } else {
                u2.x = f32_min((u2.x - 0.5f) * 2.0f, PBRT_ONE_MINUS_EPS);
                w_loc = pbrt_sample_cosine_hemisphere(u2);
                w_loc.z = -w_loc.z;
            }
            pdf_dir = pbrt_cosine_hemisphere_pdf(c_fabsf(w_loc.z)) * 0.5f;
        } else {
            w_loc = pbrt_sample_cosine_hemisphere(u2);
            pdf_dir = pbrt_cosine_hemisphere_pdf(w_loc.z);
        }
        if (!(pdf_dir > 0.0f)) return out;

        Frame nf = frame_from_z(ss.n);
        Vec3f w = frame_from_local(nf, w_loc);
        SampledSpectrum Le = pbrt_light_l_area(l, ss.p, ss.n, ss.uv, w, swl, nullptr, nullptr);
        out.L = Le;
        out.ray = pbrt_spawn_ray(ss.p, ss.p_err, ss.n, time, w, l->medium_id);
        out.p_light = ss.p;
        out.p_light_err = ss.p_err;
        out.n_light = ss.n;
        out.uv_light = ss.uv;
        out.has_surface_normal = true;
        out.pdf_pos = ss.pdf;
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }
    }
    return out;
}

void pbrt_light_pdf_le_pos(const PbrtLight *l, Vec3f p, Vec3f n, Vec2f uv, Vec3f w,
                           f32 *out_pdf_pos, f32 *out_pdf_dir) {
    if (!l) {
        if (out_pdf_pos) *out_pdf_pos = 0.0f;
        if (out_pdf_dir) *out_pdf_dir = 0.0f;
        return;
    }
    if (l->kind != PBRT_LIGHT_DIFFUSE_AREA) {
        pbrt_light_pdf_le_inf(l, ray_make(p, w, 0.0f, l->medium_id), out_pdf_pos, out_pdf_dir);
        return;
    }
    f32 ppos = lshape_pdf_area(&l->shape, uv);
    f32 pdir = l->two_sided
                   ? (pbrt_cosine_hemisphere_pdf(v3_abs_dot(n, w)) * 0.5f)
                   : pbrt_cosine_hemisphere_pdf(f32_max(0.0f, v3_dot(n, w)));
    if (out_pdf_pos) *out_pdf_pos = ppos;
    if (out_pdf_dir) *out_pdf_dir = pdir;
}

void pbrt_light_pdf_le_inf(const PbrtLight *l, Ray ray,
                           f32 *out_pdf_pos, f32 *out_pdf_dir) {
    f32 ppos = 0.0f, pdir = 0.0f;
    if (!l) {
        if (out_pdf_pos) *out_pdf_pos = 0.0f;
        if (out_pdf_dir) *out_pdf_dir = 0.0f;
        return;
    }

    switch (l->kind) {
    case PBRT_LIGHT_POINT:
        ppos = 0.0f;
        pdir = pbrt_uniform_sphere_pdf();
        break;
    case PBRT_LIGHT_DISTANT:
        ppos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        pdir = 0.0f;
        break;
    case PBRT_LIGHT_SPOT: {
        f32 p[2] = { 1.0f - l->cos_falloff_start, (l->cos_falloff_start - l->cos_total_width) * 0.5f };
        f32 psum = p[0] + p[1];
        f32 ct = v3_norm(xf_inv_vec(&l->render_from_light, ray.d)).z;
        ppos = 0.0f;
        if (psum > 0.0f) {
            if (ct >= l->cos_falloff_start)
                pdir = pbrt_uniform_cone_pdf(l->cos_falloff_start) * (p[0] / psum);
            else
                pdir = pbrt_smoothstep_pdf(ct, l->cos_total_width, l->cos_falloff_start) *
                       (p[1] / psum) * PBRT_INV_2PI;
        }
        break;
    }
    case PBRT_LIGHT_PROJECTION: {
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, ray.d));
        ppos = 0.0f;
        if (wl.z >= l->proj_hither) {
            Vec3f ps = xf_point(&l->proj_screen_from_light, wl);
            if (ps.x >= l->proj_screen_bounds.pmin.x && ps.x <= l->proj_screen_bounds.pmax.x &&
                ps.y >= l->proj_screen_bounds.pmin.y && ps.y <= l->proj_screen_bounds.pmax.y) {
                f32 ct = wl.z;
                pdir = pbrt_pc2d_pdf(&l->distrib, vec2(ps.x, ps.y)) *
                       bounds2f_area(l->proj_screen_bounds) / (l->proj_area * ct * ct * ct);
            }
        }
        break;
    }
    case PBRT_LIGHT_GONIOMETRIC: {
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, ray.d));
        ppos = 0.0f;
        pdir = pbrt_pc2d_pdf(&l->distrib, pbrt_equal_area_sphere_to_square(wl)) * PBRT_INV_4PI;
        break;
    }
    case PBRT_LIGHT_UNIFORM_INFINITE:
        ppos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        pdir = pbrt_uniform_sphere_pdf();
        break;
    case PBRT_LIGHT_IMAGE_INFINITE: {
        Vec3f wl = v3_neg(v3_norm(xf_inv_vec(&l->render_from_light, ray.d)));
        ppos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
        pdir = pbrt_pc2d_pdf(&l->distrib, pbrt_equal_area_sphere_to_square(wl)) * PBRT_INV_4PI;
        break;
    }
    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        Vec3f w = v3_neg(v3_norm(ray.d));
        f32 duv_dw = 0.0f;
        Vec2f uv;
        if (portal_image_from_render(l, w, &uv, &duv_dw) && duv_dw > 0.0f) {
            Bounds2f full = { { 0.0f, 0.0f }, { 1.0f, 1.0f } };
            ppos = 1.0f / (PBRT_PI * l->scene_radius * l->scene_radius);
            pdir = pbrt_wpc2d_pdf(&l->portal_distrib, uv, full) / duv_dw;
        }
        break;
    }
    case PBRT_LIGHT_DIFFUSE_AREA:
        break;
    }
    if (out_pdf_pos) *out_pdf_pos = ppos;
    if (out_pdf_dir) *out_pdf_dir = pdir;
}

SampledSpectrum pbrt_light_phi(const PbrtLight *l, const SampledWavelengths *swl) {
    if (!l) return spec_zero();
    switch (l->kind) {
    case PBRT_LIGHT_POINT:
        return spec_splat(4.0f * PBRT_PI * l->scale) * pbrt_spec_param_sample(&l->spec, swl);

    case PBRT_LIGHT_DISTANT:
        return spec_splat(l->scale * PBRT_PI * l->scene_radius * l->scene_radius) *
               pbrt_spec_param_sample(&l->spec, swl);

    case PBRT_LIGHT_SPOT: {
        f32 k = 2.0f * PBRT_PI * ((1.0f - l->cos_falloff_start) +
                                  (l->cos_falloff_start - l->cos_total_width) * 0.5f);
        return spec_splat(l->scale * k) * pbrt_spec_param_sample(&l->spec, swl);
    }

    case PBRT_LIGHT_PROJECTION: {
        i32 w = l->image.width, h = l->image.height;
        f64 sum[4] = { 0, 0, 0, 0 };
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                Vec2f ps = bounds2f_lerp(l->proj_screen_bounds,
                                         vec2(((f32)x + 0.5f) / (f32)w, ((f32)y + 0.5f) / (f32)h));
                Vec3f wl = v3_norm(xf_point(&l->proj_light_from_screen, vec3(ps.x, ps.y, 0.0f)));
                f32 ct = f32_max(0.0f, wl.z);
                f32 dwdA = ct * ct * ct;
                Vec3f rgb = vec3(f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP)),
                                 f32_max(0.0f, cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP)),
                                 f32_max(0.0f, cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP)));
                SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl) * spec_splat(dwdA);
                for (i32 c = 0; c < 4; ++c) sum[c] += (f64)s[c];
            }
        }
        f64 fac = (f64)l->scale * (f64)l->proj_area / (f64)((i64)w * (i64)h);
        return spec_make((f32)(sum[0] * fac), (f32)(sum[1] * fac),
                         (f32)(sum[2] * fac), (f32)(sum[3] * fac));
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        i32 w = l->image.width, h = l->image.height;
        f64 sum_y = 0.0;
        for (i32 y = 0; y < h; ++y)
            for (i32 x = 0; x < w; ++x)
                sum_y += (f64)f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP));
        f32 fac = (f32)((f64)l->scale * 4.0 * PBRT_PI_D * sum_y / (f64)((i64)w * (i64)h));
        return spec_splat(fac) * pbrt_spec_param_sample(&l->spec, swl);
    }

    case PBRT_LIGHT_UNIFORM_INFINITE:
        /* Exact pbrt-v4/ll power: 4 * pi^2 * R^2 * L */
        return spec_splat(4.0f * PBRT_PI * PBRT_PI * l->scene_radius * l->scene_radius * l->scale) *
               pbrt_spec_param_sample(&l->spec, swl);

    case PBRT_LIGHT_IMAGE_INFINITE: {
        /* Exact pbrt-v4/ll power: 4 * pi^2 * R^2 * scale * mean(L) (fixes pavilion-night!) */
        i32 w = l->image.width, h = l->image.height;
        f64 sum[4] = { 0, 0, 0, 0 };
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                Vec3f rgb = vec3(f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_OCTAHEDRAL)),
                                 f32_max(0.0f, cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_OCTAHEDRAL)),
                                 f32_max(0.0f, cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_OCTAHEDRAL)));
                SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
                for (i32 c = 0; c < 4; ++c) sum[c] += (f64)s[c];
            }
        }
        f64 fac = 4.0 * PBRT_PI_D * PBRT_PI_D * (f64)l->scene_radius * (f64)l->scene_radius *
                  (f64)l->scale / (f64)((i64)w * (i64)h);
        return spec_make((f32)(sum[0] * fac), (f32)(sum[1] * fac),
                         (f32)(sum[2] * fac), (f32)(sum[3] * fac));
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        i32 w = l->image.width, h = l->image.height;
        f64 sum[4] = { 0, 0, 0, 0 };
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                Vec2f st = vec2(((f32)x + 0.5f) / (f32)w, ((f32)y + 0.5f) / (f32)h);
                f32 duv_dw = 0.0f;
                (void)portal_render_from_image(l, st, &duv_dw);
                if (!(duv_dw > 0.0f)) continue;
                Vec3f rgb = vec3(f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP)),
                                 f32_max(0.0f, cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP)),
                                 f32_max(0.0f, cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP)));
                SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl) / spec_splat(duv_dw);
                for (i32 c = 0; c < 4; ++c) sum[c] += (f64)s[c];
            }
        }
        f64 fac = (f64)l->scale * (f64)portal_area(l) / (f64)((i64)w * (i64)h);
        return spec_make((f32)(sum[0] * fac), (f32)(sum[1] * fac),
                         (f32)(sum[2] * fac), (f32)(sum[3] * fac));
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        SampledSpectrum L_avg;
        if (l->has_image) {
            i32 w = l->image.width, h = l->image.height;
            f64 sum[4] = { 0, 0, 0, 0 };
            for (i32 y = 0; y < h; ++y) {
                for (i32 x = 0; x < w; ++x) {
                    Vec3f rgb = vec3(f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP)),
                                     f32_max(0.0f, cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP)),
                                     f32_max(0.0f, cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP)));
                    SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
                    for (i32 c = 0; c < 4; ++c) sum[c] += (f64)s[c];
                }
            }
            f64 fac = (f64)l->scale / (f64)((i64)w * (i64)h);
            L_avg = spec_make((f32)(sum[0] * fac), (f32)(sum[1] * fac),
                              (f32)(sum[2] * fac), (f32)(sum[3] * fac));
        } else {
            L_avg = pbrt_spec_param_sample(&l->spec, swl) * spec_splat(l->scale);
        }
        f32 mult = PBRT_PI * (l->two_sided ? 2.0f : 1.0f) * l->shape.area;
        return L_avg * spec_splat(mult);
    }
    }
    return spec_zero();
}

bool pbrt_light_bounds(const PbrtLight *l, PbrtLightBounds *out_bounds) {
    if (!l || !out_bounds) return false;
    switch (l->kind) {
    case PBRT_LIGHT_DISTANT:
    case PBRT_LIGHT_UNIFORM_INFINITE:
    case PBRT_LIGHT_IMAGE_INFINITE:
    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE:
        return false;

    case PBRT_LIGHT_POINT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        f32 phi = 4.0f * PBRT_PI * l->scale * pbrt_spec_param_max_value(&l->spec);
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, vec3(0.0f, 0.0f, 1.0f),
                                             phi, -1.0f, 0.0f, false);
        return true;
    }

    case PBRT_LIGHT_SPOT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f w = v3_norm(xf_vec(&l->render_from_light, vec3(0.0f, 0.0f, 1.0f)));
        f32 phi = 4.0f * PBRT_PI * l->scale * pbrt_spec_param_max_value(&l->spec);
        f32 cos_e = c_cosf(c_safe_acosf(l->cos_total_width) - c_safe_acosf(l->cos_falloff_start));
        if (cos_e == 1.0f && l->cos_total_width != l->cos_falloff_start)
            cos_e = 0.999f;
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, w, phi,
                                             l->cos_falloff_start, cos_e, false);
        return true;
    }

    case PBRT_LIGHT_PROJECTION: {
        i32 w = l->image.width, h = l->image.height;
        f64 sum = 0.0;
        for (i32 y = 0; y < h; ++y)
            for (i32 x = 0; x < w; ++x) {
                f32 r = cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP);
                f32 g = cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP);
                f32 b = cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP);
                sum += (f64)f32_max(r, f32_max(g, b));
            }
        f32 phi = (f32)((f64)l->scale * sum / (f64)((i64)w * (i64)h));
        Vec3f p_corner = vec3(l->proj_screen_bounds.pmax.x, l->proj_screen_bounds.pmax.y, 0.0f);
        Vec3f w_corner = v3_norm(xf_point(&l->proj_light_from_screen, p_corner));
        f32 cos_tw = w_corner.z;
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        Vec3f wd = v3_norm(xf_vec(&l->render_from_light, vec3(0.0f, 0.0f, 1.0f)));
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, wd, phi, 1.0f, cos_tw, false);
        return true;
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        i32 w = l->image.width, h = l->image.height;
        f64 sum_y = 0.0;
        for (i32 y = 0; y < h; ++y)
            for (i32 x = 0; x < w; ++x)
                sum_y += (f64)f32_max(0.0f, cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP));
        f32 phi = (f32)((f64)l->scale * (f64)pbrt_spec_param_max_value(&l->spec) *
                        4.0 * PBRT_PI_D * sum_y / (f64)((i64)w * (i64)h));
        Vec3f p = xf_point(&l->render_from_light, vec3(0.0f, 0.0f, 0.0f));
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, vec3(0.0f, 0.0f, 1.0f),
                                             phi, -1.0f, 0.0f, false);
        return true;
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        f32 phi = 0.0f;
        if (l->has_image) {
            i32 w = l->image.width, h = l->image.height;
            f64 sum = 0.0;
            for (i32 y = 0; y < h; ++y)
                for (i32 x = 0; x < w; ++x)
                    sum += (f64)cimg_pixel_avg(&l->image, x, y);
            phi = (f32)(sum / (f64)((i64)w * (i64)h));
        } else {
            phi = pbrt_spec_param_max_value(&l->spec);
        }
        phi *= l->scale * l->shape.area * PBRT_PI;
        PbrtDirCone nb = pbrt_lshape_normal_bounds(&l->shape);
        *out_bounds = pbrt_light_bounds_make(pbrt_lshape_bounds(&l->shape),
                                             nb.w, phi, nb.cos_theta, 0.0f, l->two_sided);
        return true;
    }
    }
    return false;
}

/* ============================================================================
 * 8. Light Samplers (Uniform, Power AliasTable, Exact pbrt-v4 LightBVH)
 * ============================================================================ */

typedef struct BVHBuildLight {
    i32             light_idx;
    PbrtLightBounds lb;
} BVHBuildLight;

PBRT_INLINE Vec3f lb_centroid(const PbrtLightBounds *lb) {
    return v3_scale(v3_add(lb->bounds.pmin, lb->bounds.pmax), 0.5f);
}

static f32 bvh_evaluate_cost(PbrtLightBounds b, Bounds3f bounds, i32 dim) {
    if (b.phi <= 0.0f) return 0.0f;
    f32 theta_o = c_safe_acosf(b.cos_theta_o);
    f32 theta_e = c_safe_acosf(b.cos_theta_e);
    f32 theta_w = f32_min(theta_o + theta_e, PBRT_PI);
    f32 sin_theta_o = c_safe_sqrtf(1.0f - b.cos_theta_o * b.cos_theta_o);
    f32 M_omega = 2.0f * PBRT_PI * (1.0f - b.cos_theta_o) +
                  PBRT_PI_OVER_2 * (2.0f * theta_w * sin_theta_o -
                                    c_cosf(theta_o - 2.0f * theta_w) -
                                    2.0f * theta_o * sin_theta_o + b.cos_theta_o);
    Vec3f diag = bounds3f_diagonal(bounds);
    f32 dd = v3_comp(diag, dim);
    f32 Kr = (dd > 0.0f) ? (v3_max_comp(diag) / dd) : 1.0f;
    return b.phi * M_omega * Kr * bounds3f_surface_area(b.bounds);
}

static i32 bvh_push_node(PbrtLightSampler *ls, PbrtLightBVHNode node) {
    if (ls->n_nodes >= ls->cap_nodes) {
        i32 ncap = ls->cap_nodes ? ls->cap_nodes * 2 : 16;
        PbrtLightBVHNode *nbuf = (PbrtLightBVHNode *)sys_alloc_aligned(
            (usize)ncap * sizeof(PbrtLightBVHNode), 32);
        if (ls->nodes) {
            memcpy(nbuf, ls->nodes, (usize)ls->n_nodes * sizeof(PbrtLightBVHNode));
            sys_free(ls->nodes);
        }
        ls->nodes = nbuf;
        ls->cap_nodes = ncap;
    }
    i32 idx = ls->n_nodes++;
    ls->nodes[idx] = node;
    return idx;
}

typedef struct BVHBuildRes {
    i32             node_idx;
    PbrtLightBounds lb;
} BVHBuildRes;

static BVHBuildRes bvh_build_rec(PbrtLightSampler *ls, BVHBuildLight *items,
                                 i32 start, i32 end, u32 bit_trail, i32 depth) {
    if (end - start == 1) {
        PbrtCompactLightBounds cb = clb_make(&items[start].lb, ls->all_light_bounds);
        i32 lidx = items[start].light_idx;
        PbrtLightBVHNode leaf = { cb, (u32)lidx, 1u };
        i32 nidx = bvh_push_node(ls, leaf);
        ls->light_bit_trails[lidx] = bit_trail;
        ls->light_bvh_state[lidx] = 1;
        return (BVHBuildRes){ nidx, items[start].lb };
    }

    Bounds3f bounds = bounds3f_empty();
    Bounds3f centroid_bounds = bounds3f_empty();
    for (i32 i = start; i < end; ++i) {
        bounds = bounds3f_union(bounds, items[i].lb.bounds);
        centroid_bounds = bounds3f_union_pt(centroid_bounds, lb_centroid(&items[i].lb));
    }

    constexpr i32 N_BUCKETS = 12;
    f32 min_cost = PBRT_INF;
    i32 min_split_bucket = -1;
    i32 min_split_dim = -1;

    /* Guard bit_trail width (u32 supports depth <= 31): force balanced split if deep */
    if (depth < 28) {
        for (i32 dim = 0; dim < 3; ++dim) {
            if (v3_comp(centroid_bounds.pmax, dim) == v3_comp(centroid_bounds.pmin, dim))
                continue;
            PbrtLightBounds bucket_lb[N_BUCKETS];
            for (i32 b = 0; b < N_BUCKETS; ++b)
                bucket_lb[b] = pbrt_light_bounds_empty();

            for (i32 i = start; i < end; ++i) {
                Vec3f off = bounds3f_offset(centroid_bounds, lb_centroid(&items[i].lb));
                i32 b = (i32)((f32)N_BUCKETS * v3_comp(off, dim));
                b = i32_clamp(b, 0, N_BUCKETS - 1);
                bucket_lb[b] = pbrt_light_bounds_union(bucket_lb[b], items[i].lb);
            }

            f32 cost[N_BUCKETS - 1];
            for (i32 i = 0; i < N_BUCKETS - 1; ++i) {
                PbrtLightBounds b0 = pbrt_light_bounds_empty();
                PbrtLightBounds b1 = pbrt_light_bounds_empty();
                for (i32 j = 0; j <= i; ++j)
                    b0 = pbrt_light_bounds_union(b0, bucket_lb[j]);
                for (i32 j = i + 1; j < N_BUCKETS; ++j)
                    b1 = pbrt_light_bounds_union(b1, bucket_lb[j]);
                cost[i] = bvh_evaluate_cost(b0, bounds, dim) + bvh_evaluate_cost(b1, bounds, dim);
            }

            for (i32 i = 0; i < N_BUCKETS - 1; ++i) {
                if (cost[i] > 0.0f && cost[i] < min_cost) {
                    min_cost = cost[i];
                    min_split_bucket = i;
                    min_split_dim = dim;
                }
            }
        }
    }

    i32 mid;
    if (min_split_dim == -1) {
        mid = (start + end) / 2;
    } else {
        i32 lo = start, hi = end - 1;
        while (lo <= hi) {
            Vec3f off = bounds3f_offset(centroid_bounds, lb_centroid(&items[lo].lb));
            i32 b = i32_clamp((i32)((f32)N_BUCKETS * v3_comp(off, min_split_dim)), 0, N_BUCKETS - 1);
            if (b <= min_split_bucket) {
                ++lo;
            } else {
                BVHBuildLight tmp = items[lo];
                items[lo] = items[hi];
                items[hi] = tmp;
                --hi;
            }
        }
        mid = lo;
        if (mid == start || mid == end)
            mid = (start + end) / 2;
    }

    PbrtLightBVHNode placeholder = {};
    i32 node_idx = bvh_push_node(ls, placeholder);
    BVHBuildRes c0 = bvh_build_rec(ls, items, start, mid, bit_trail, depth + 1);
    BVHBuildRes c1 = bvh_build_rec(ls, items, mid, end, bit_trail | (1u << (u32)depth), depth + 1);

    PbrtLightBounds lb = pbrt_light_bounds_union(c0.lb, c1.lb);
    PbrtCompactLightBounds cb = clb_make(&lb, ls->all_light_bounds);
    ls->nodes[node_idx] = (PbrtLightBVHNode){ cb, (u32)c1.node_idx, 0u };
    return (BVHBuildRes){ node_idx, lb };
}

void pbrt_light_sampler_init(PbrtLightSampler *ls, PbrtLightSamplerKind kind,
                             const PbrtLight *lights, i32 n_lights) {
    memset(ls, 0, sizeof(*ls));
    ls->kind = kind;
    ls->n_lights = n_lights;
    if (n_lights <= 0 || !lights)
        return;

    if (kind == PBRT_LSAMPLER_UNIFORM)
        return;

    if (kind == PBRT_LSAMPLER_POWER) {
        f32 *weights = (f32 *)sys_alloc((usize)n_lights * sizeof(f32));
        SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
        f64 sum = 0.0;
        for (i32 i = 0; i < n_lights; ++i) {
            SampledSpectrum phi = spec_safe_div(pbrt_light_phi(&lights[i], &swl), swl.pdf);
            f32 w = f32_max(0.0f, spec_avg(phi));
            weights[i] = w;
            sum += (f64)w;
        }
        if (sum <= 0.0) {
            for (i32 i = 0; i < n_lights; ++i) weights[i] = 1.0f;
        }
        pbrt_alias_init(&ls->power_alias, weights, n_lights);
        sys_free(weights);
        return;
    }

    /* PBRT_LSAMPLER_BVH */
    ls->all_light_bounds = bounds3f_empty();
    ls->light_bit_trails = (u32 *)sys_alloc_zero((usize)n_lights * sizeof(u32));
    ls->light_bvh_state  = (u8 *)sys_alloc_zero((usize)n_lights * sizeof(u8));
    ls->infinite_lights  = (i32 *)sys_alloc((usize)n_lights * sizeof(i32));
    BVHBuildLight *bvh_lights = (BVHBuildLight *)sys_alloc((usize)n_lights * sizeof(BVHBuildLight));
    i32 n_bvh = 0;

    for (i32 i = 0; i < n_lights; ++i) {
        PbrtLightBounds lb;
        if (!pbrt_light_bounds(&lights[i], &lb)) {
            ls->infinite_lights[ls->n_infinite_lights++] = i;
            ls->light_bvh_state[i] = 2;
        } else if (lb.phi > 0.0f) {
            bvh_lights[n_bvh++] = (BVHBuildLight){ i, lb };
            ls->all_light_bounds = bounds3f_union(ls->all_light_bounds, lb.bounds);
        }
    }

    if (n_bvh > 0)
        (void)bvh_build_rec(ls, bvh_lights, 0, n_bvh, 0u, 0);

    sys_free(bvh_lights);
}

void pbrt_light_sampler_destroy(PbrtLightSampler *ls) {
    if (!ls) return;
    pbrt_alias_destroy(&ls->power_alias);
    sys_free(ls->nodes);
    sys_free(ls->infinite_lights);
    sys_free(ls->light_bit_trails);
    sys_free(ls->light_bvh_state);
    memset(ls, 0, sizeof(*ls));
}

bool pbrt_light_sampler_sample_no_ctx(const PbrtLightSampler *ls, f32 u,
                                      i32 *out_light_idx, f32 *out_pmf) {
    if (!ls || ls->n_lights <= 0) return false;
    u = f32_clamp(u, 0.0f, PBRT_ONE_MINUS_EPS);

    if (ls->kind == PBRT_LSAMPLER_POWER && ls->power_alias.n > 0) {
        f32 pmf = 0.0f;
        i32 idx = pbrt_alias_sample(&ls->power_alias, u, &pmf, nullptr);
        if (out_light_idx) *out_light_idx = idx;
        if (out_pmf) *out_pmf = pmf;
        return idx >= 0;
    }

    i32 idx = i32_min((i32)(u * (f32)ls->n_lights), ls->n_lights - 1);
    if (out_light_idx) *out_light_idx = idx;
    if (out_pmf) *out_pmf = 1.0f / (f32)ls->n_lights;
    return true;
}

f32 pbrt_light_sampler_pmf_no_ctx(const PbrtLightSampler *ls, i32 light_idx) {
    if (!ls || ls->n_lights <= 0 || light_idx < 0 || light_idx >= ls->n_lights)
        return 0.0f;
    if (ls->kind == PBRT_LSAMPLER_POWER && ls->power_alias.n > 0)
        return pbrt_alias_pmf(&ls->power_alias, light_idx);
    return 1.0f / (f32)ls->n_lights;
}

bool pbrt_light_sampler_sample(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx, f32 u,
                               i32 *out_light_idx, f32 *out_pmf) {
    if (!ls || ls->n_lights <= 0) return false;
    if (ls->kind != PBRT_LSAMPLER_BVH)
        return pbrt_light_sampler_sample_no_ctx(ls, u, out_light_idx, out_pmf);

    u = f32_clamp(u, 0.0f, PBRT_ONE_MINUS_EPS);
    f32 denom = (f32)(ls->n_infinite_lights + (ls->n_nodes > 0 ? 1 : 0));
    if (denom <= 0.0f) return false;
    f32 p_inf = (f32)ls->n_infinite_lights / denom;

    if (u < p_inf) {
        f32 u_inf = f32_min(u / p_inf, PBRT_ONE_MINUS_EPS);
        i32 idx = i32_min((i32)(u_inf * (f32)ls->n_infinite_lights), ls->n_infinite_lights - 1);
        if (out_light_idx) *out_light_idx = ls->infinite_lights[idx];
        if (out_pmf) *out_pmf = p_inf / (f32)ls->n_infinite_lights;
        return true;
    }

    if (ls->n_nodes == 0) return false;
    u = f32_min((u - p_inf) / (1.0f - p_inf), PBRT_ONE_MINUS_EPS);
    i32 node_idx = 0;
    f32 pmf = 1.0f - p_inf;

    Vec3f p_rel = v3_sub(ctx.p, ls->all_light_bounds.pmin);
    Vec3f half_diag_scale = v3_scale(bounds3f_diagonal(ls->all_light_bounds), 0.5f / 65535.0f);
    bool has_normal = (v3_len_sq(ctx.ns) > 0.0f);

    for (;;) {
        const PbrtLightBVHNode *node = &ls->nodes[node_idx];
        if (!node->is_leaf) {
            const PbrtLightBVHNode *c0 = &ls->nodes[node_idx + 1];
            const PbrtLightBVHNode *c1 = &ls->nodes[node->child_or_light_index];
            f32 ci0, ci1;
            clb_importance2(&c0->light_bounds, &c1->light_bounds,
                            p_rel, half_diag_scale, ctx.ns, has_normal,
                            &ci0, &ci1);
            f32 sum_w = ci0 + ci1;
            if (!(sum_w > 0.0f))
                return false;
            /* Bit-identical inline 2-element pbrt_sample_discrete */
            f32 up = u * sum_w;
            if (PBRT_UNLIKELY(up == sum_w)) up = pbrt_next_float_down(up);
            if (ci0 > up) {
                f32 node_pmf = ci0 / sum_w;
                if (PBRT_UNLIKELY(!(node_pmf > 0.0f))) return false;
                pmf *= node_pmf;
                u = f32_min(up / ci0, PBRT_ONE_MINUS_EPS);
                node_idx = node_idx + 1;
            } else {
                f32 node_pmf = ci1 / sum_w;
                if (PBRT_UNLIKELY(!(node_pmf > 0.0f))) return false;
                pmf *= node_pmf;
                u = f32_min((up - ci0) / ci1, PBRT_ONE_MINUS_EPS);
                node_idx = (i32)node->child_or_light_index;
            }
        } else {
            if (node_idx == 0 &&
                !(clb_importance(&node->light_bounds, ctx.p, ctx.ns, ls->all_light_bounds) > 0.0f))
                return false;
            if (out_light_idx) *out_light_idx = (i32)node->child_or_light_index;
            if (out_pmf) *out_pmf = pmf;
            return true;
        }
    }
}

f32 pbrt_light_sampler_pmf(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx, i32 light_idx) {
    if (!ls || ls->n_lights <= 0 || light_idx < 0 || light_idx >= ls->n_lights)
        return 0.0f;
    if (ls->kind != PBRT_LSAMPLER_BVH)
        return pbrt_light_sampler_pmf_no_ctx(ls, light_idx);

    u8 state = ls->light_bvh_state[light_idx];
    if (state == 0) return 0.0f;
    f32 denom = (f32)(ls->n_infinite_lights + (ls->n_nodes > 0 ? 1 : 0));
    if (denom <= 0.0f) return 0.0f;
    if (state == 2)
        return 1.0f / denom;

    u32 bit_trail = ls->light_bit_trails[light_idx];
    f32 p_inf = (f32)ls->n_infinite_lights / denom;
    f32 pmf = 1.0f - p_inf;
    i32 node_idx = 0;

    Vec3f p_rel = v3_sub(ctx.p, ls->all_light_bounds.pmin);
    Vec3f half_diag_scale = v3_scale(bounds3f_diagonal(ls->all_light_bounds), 0.5f / 65535.0f);
    bool has_normal = (v3_len_sq(ctx.ns) > 0.0f);

    for (;;) {
        const PbrtLightBVHNode *node = &ls->nodes[node_idx];
        if (node->is_leaf) {
            if (node_idx == 0 &&
                !(clb_importance(&node->light_bounds, ctx.p, ctx.ns, ls->all_light_bounds) > 0.0f))
                return 0.0f;
            return pmf;
        }
        const PbrtLightBVHNode *c0 = &ls->nodes[node_idx + 1];
        const PbrtLightBVHNode *c1 = &ls->nodes[node->child_or_light_index];
        f32 ci[2];
        clb_importance2(&c0->light_bounds, &c1->light_bounds,
                        p_rel, half_diag_scale, ctx.ns, has_normal,
                        &ci[0], &ci[1]);
        u32 bit = bit_trail & 1u;
        f32 sum = ci[0] + ci[1];
        if (!(sum > 0.0f) || !(ci[bit] > 0.0f))
            return 0.0f;
        pmf *= ci[bit] / sum;
        node_idx = bit ? (i32)node->child_or_light_index : (node_idx + 1);
        bit_trail >>= 1;
    }
}
