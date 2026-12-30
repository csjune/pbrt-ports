/*
 * geo/lights.c — Self-Contained Light Shapes, All pbrt-v4 Lights,
 * WindowedPiecewiseConstant2D, Compensated Environment Maps, and Uniform/Power/BVH LightSamplers.
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "geo/lights.h"
#include "geo/shapes.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Spherical Geometry, DirectionCone, OctahedralVector, SmoothStep & WindowedPC2D
 * ============================================================================ */

PbrtDirCone pbrt_dir_cone_union(PbrtDirCone a, PbrtDirCone b) {
    if (pbrt_dir_cone_is_empty(a)) return b;
    if (pbrt_dir_cone_is_empty(b)) return a;

    Float theta_a = cf_safe_acos(a.cos_theta);
    Float theta_b = cf_safe_acos(b.cos_theta);
    Float theta_d = pbrt_angle_between(a.w, b.w);
    if (cf_min(theta_d + theta_b, PBRT_PI) <= theta_a)
        return a;
    if (cf_min(theta_d + theta_a, PBRT_PI) <= theta_b)
        return b;

    Float theta_o = (theta_a + theta_d + theta_b) * PBRT_F(0.5);
    if (theta_o >= PBRT_PI)
        return pbrt_dir_cone_entire_sphere();

    Float theta_r = theta_o - theta_a;
    Vec3f wr = v3_cross(a.w, b.w);
    if (v3_len_sq(wr) == PBRT_F(0.0))
        return pbrt_dir_cone_entire_sphere();
    Transform rot = xf_rotate(pbrt_degrees(theta_r), wr);
    Vec3f w = v3_norm(xf_vec(&rot, a.w));
    return (PbrtDirCone){ w, cf_cos(theta_o) };
}

static void bounds3f_bounding_sphere(Bounds3f b, Vec3f *out_center, Float *out_radius) {
    if (b.pmin.x > b.pmax.x || b.pmin.y > b.pmax.y || b.pmin.z > b.pmax.z ||
        !cf_isfinite(b.pmin.x) || !cf_isfinite(b.pmax.x)) {
        *out_center = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
        *out_radius = PBRT_F(0.0);
        return;
    }
    Vec3f c = v3_scale(v3_add(b.pmin, b.pmax), PBRT_F(0.5));
    Float r = 0;
    if (bounds3f_inside(c, b)) {
        Vec3f diagonal = v3_sub(b.pmax, c);
        r = v3_len(diagonal);
        // A distant light still has a finite endpoint if r squared overflows.
        if (cf_isinf(r) || r < cf_sqrt(PBRT_MIN_NORMAL)) {
            Float scale = pbrt_geometry_scale(v3_max_comp(v3_abs(diagonal)));
            r = v3_len(v3_div(diagonal, scale)) * scale;
        }
    }
    *out_center = c;
    *out_radius = r;
}

PbrtDirCone pbrt_bound_subtended_directions(Bounds3f b, Vec3f p) {
    Vec3f pc;
    Float radius;
    bounds3f_bounding_sphere(b, &pc, &radius);
    Float d2 = v3_dist_sq(p, pc);
    if (d2 < radius * radius)
        return pbrt_dir_cone_entire_sphere();
    if (d2 == PBRT_F(0.0))
        return (PbrtDirCone){ vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(1.0) };
    Vec3f w = v3_norm(v3_sub(pc, p));
    Float sin2_theta_max = (radius * radius) / d2;
    Float cos_theta_max = cf_safe_sqrt(PBRT_F(1.0) - sin2_theta_max);
    return (PbrtDirCone){ w, cos_theta_max };
}

PBRT_INLINE u16 oct_encode_comp(Float f) {
    Float v = cf_clamp((f + PBRT_F(1.0)) * PBRT_F(0.5), PBRT_F(0.0), PBRT_F(1.0)) * PBRT_F(65535.0);
    return (u16)cf_floor(v + PBRT_F(0.5)); /* v4 uses round, not ties-to-even. */
}

PbrtOctVec pbrt_oct_vec_encode(Vec3f v) {
    Float l1 = cf_fabs(v.x) + cf_fabs(v.y) + cf_fabs(v.z);
    if (l1 == PBRT_F(0.0))
        return (PbrtOctVec){ 32768u, 32768u };
    v = vec3(v.x / l1, v.y / l1, v.z / l1);
    if (v.z >= PBRT_F(0.0)) {
        return (PbrtOctVec){ oct_encode_comp(v.x), oct_encode_comp(v.y) };
    }
    Float ox = (PBRT_F(1.0) - cf_fabs(v.y)) * cf_copysign(PBRT_F(1.0), v.x);
    Float oy = (PBRT_F(1.0) - cf_fabs(v.x)) * cf_copysign(PBRT_F(1.0), v.y);
    return (PbrtOctVec){ oct_encode_comp(ox), oct_encode_comp(oy) };
}

/* The stored coordinates are decoded with 65535.f in CPU v4. Convert the
 * decoded fractions to Float only after the binary32 arithmetic, even in FP64. */
PBRT_INLINE float decode_bound_coord(u16 q) {
    return (float)q / 65535.f;
}

Vec3f pbrt_oct_vec_decode(PbrtOctVec ov) {
    Vec3f v;
    v.x = (Float)(-1.f + 2.f * decode_bound_coord(ov.x));
    v.y = (Float)(-1.f + 2.f * decode_bound_coord(ov.y));
    v.z = PBRT_F(1.0) - (cf_fabs(v.x) + cf_fabs(v.y));
    if (v.z < PBRT_F(0.0)) {
        Float xo = v.x;
        v.x = (PBRT_F(1.0) - cf_fabs(v.y)) * cf_copysign(PBRT_F(1.0), xo);
        v.y = (PBRT_F(1.0) - cf_fabs(xo)) * cf_copysign(PBRT_F(1.0), v.y);
    }
    return v3_norm(v);
}

Float pbrt_smoothstep(Float x, Float a, Float b) {
    if (a == b) return (x < a) ? PBRT_F(0.0) : PBRT_F(1.0);
    Float t = cf_clamp((x - a) / (b - a), PBRT_F(0.0), PBRT_F(1.0));
    return t * t * (PBRT_F(3.0) - PBRT_F(2.0) * t);
}

Float pbrt_smoothstep_pdf(Float x, Float a, Float b) {
    if (x < a || x > b || a >= b) return PBRT_F(0.0);
    return (PBRT_F(2.0) / (b - a)) * pbrt_smoothstep(x, a, b);
}

Float pbrt_sample_smoothstep(Float u, Float a, Float b) {
    if (!(a < b)) return a;
    Float x0 = a, x1 = b;
    Float fx0 = -u;
    Float fx1 = PBRT_F(1.0) - u;
    if (cf_fabs(fx0) < 1e-6f) return x0;
    if (cf_fabs(fx1) < 1e-6f) return x1;
    bool start_neg = fx0 < PBRT_F(0.0);
    Float x_mid = x0 + (x1 - x0) * -fx0 / (fx1 - fx0);
    for (i32 iter = 0; iter < 64; ++iter) {
        if (!(x0 < x_mid && x_mid < x1))
            x_mid = PBRT_F(0.5) * (x0 + x1);
        Float t = (x_mid - a) / (b - a);
        Float t2 = t * t;
        Float t3 = t2 * t;
        Float fx = (PBRT_F(2.0) * t3 - t2 * t2) - u;
        Float dfx = pbrt_smoothstep_pdf(x_mid, a, b);
        if (start_neg == (fx < PBRT_F(0.0))) x0 = x_mid;
        else                          x1 = x_mid;
        if ((x1 - x0) < 1e-6f || cf_fabs(fx) < 1e-6f)
            return x_mid;
        x_mid = (dfx != PBRT_F(0.0)) ? (x_mid - fx / dfx) : (PBRT_F(0.5) * (x0 + x1));
    }
    return PBRT_F(0.5) * (x0 + x1);
}

/* ============================================================================
 * SummedAreaTable & WindowedPiecewiseConstant2D (Exact pbrt-v4)
 * ============================================================================ */

void pbrt_sat_init(PbrtSummedAreaTable *sat, const Float *values, i32 nx, i32 ny) {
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

// A normalized k/n can sit a fraction of a texel across the boundary
// when promoted to double. Snap only exact Float encodings of k/n.
static f64 sat_grid_coordinate(Float p, i32 n) {
    f64 q = (f64)p * n;
    if ((n & (n - 1)) != 0) {
        i32 k = (i32)(q + 0.5);
        if (p == (Float)k / n) return k;
    }
    return q;
}

static f64 sat_lookup(const PbrtSummedAreaTable *sat, f64 sx, f64 sy) {
    i32 x0 = (i32)sx, y0 = (i32)sy;
    f64 v00 = sat_lookup_int(sat, x0, y0);
    f64 v10 = sat_lookup_int(sat, x0 + 1, y0);
    f64 v01 = sat_lookup_int(sat, x0, y0 + 1);
    f64 v11 = sat_lookup_int(sat, x0 + 1, y0 + 1);
    f64 dx = sx - (f64)x0, dy = sy - (f64)y0;
    return (1.0 - dx) * (1.0 - dy) * v00 + (1.0 - dx) * dy * v01 +
           dx * (1.0 - dy) * v10 + dx * dy * v11;
}

// Occupied cell indices and fractional coverage at the two ends of an axis.
typedef struct {
    i32 a, b;
    f64 first, last;
} SatSpan;

PBRT_INLINE bool sat_thin(Float lo, Float hi, i32 n, f64 a, f64 b) {
    if (b - a > 2) return false;
    // The first boundary at or above lo starts a full cell only if it fits.
    i32 k = (i32)a;
    if (lo > (Float)k / n) ++k;
    return k >= n || hi < (Float)(k + 1) / n;
}

static SatSpan sat_span(Float lo, Float hi, i32 n, f64 a, f64 b) {
    // Multiplication by n may collapse both endpoints onto a grid line.
    // Resolve the side and the clipped width in the original coordinates.
    i32 i = i32_min((i32)a, n - 1), j = i32_min((i32)b, n - 1);
    if (i > 0 && lo < (Float)i / n) --i;
    else if (i < n - 1 && lo >= (Float)(i + 1) / n) ++i;
    if (j > 0 && hi <= (Float)j / n) --j;
    else if (j < n - 1 && hi > (Float)(j + 1) / n) ++j;

    bool cut_left = lo > (Float)i / n, cut_right = hi < (Float)(j + 1) / n;
    if (i == j) {
        bool thin = cut_left || cut_right;
        return (SatSpan){i, j, thin ? ((f64)hi - lo) * n : 1, 0};
    }
    f64 first = cut_left ? ((f64)((Float)(i + 1) / n) - lo) * n : 1;
    f64 last = cut_right ? ((f64)hi - (Float)j / n) * n : 1;
    return (SatSpan){i, j, first, last};
}

PBRT_INLINE f64 sat_prefix(const PbrtSummedAreaTable *sat, i32 x0, i32 x1, i32 y) {
    return sat_lookup_int(sat, x1, y) - sat_lookup_int(sat, x0, y);
}

// Subtract integer prefixes before weighting narrow strips. Interpolating
// the large cumulative sums first can erase an entire fractional texel.
static f64 sat_strip(const PbrtSummedAreaTable *sat, i32 x0, i32 x1, SatSpan y) {
    f64 a = sat_prefix(sat, x0, x1, y.a);
    f64 b = sat_prefix(sat, x0, x1, y.a + 1);
    f64 s = y.first * (b - a);
    if (y.b > y.a) {
        f64 c = b;
        if (y.b > y.a + 1) {
            c = sat_prefix(sat, x0, x1, y.b);
            s += c - b;
        }
        s += y.last * (sat_prefix(sat, x0, x1, y.b + 1) - c);
    }
    return s;
}

Float pbrt_sat_integral(const PbrtSummedAreaTable *sat, Bounds2f extent) {
    if (!sat || !sat->sum || sat->nx <= 0 || sat->ny <= 0)
        return PBRT_F(0.0);
    Float lx = cf_clamp(extent.pmin.x, 0, 1), hx = cf_clamp(extent.pmax.x, 0, 1);
    Float ly = cf_clamp(extent.pmin.y, 0, 1), hy = cf_clamp(extent.pmax.y, 0, 1);
    if (!(lx < hx && ly < hy)) return 0;
    f64 x0 = sat_grid_coordinate(lx, sat->nx), x1 = sat_grid_coordinate(hx, sat->nx);
    f64 y0 = sat_grid_coordinate(ly, sat->ny), y1 = sat_grid_coordinate(hy, sat->ny);
    f64 area = (f64)sat->nx * sat->ny;
    if (sat_thin(lx, hx, sat->nx, x0, x1) || sat_thin(ly, hy, sat->ny, y0, y1)) {
        SatSpan x = sat_span(lx, hx, sat->nx, x0, x1);
        SatSpan y = sat_span(ly, hy, sat->ny, y0, y1);
        f64 s = x.first * sat_strip(sat, x.a, x.a + 1, y);
        if (x.b > x.a + 1) s += sat_strip(sat, x.a + 1, x.b, y);
        if (x.b > x.a) s += x.last * sat_strip(sat, x.b, x.b + 1, y);
        return (Float)f64_max(s / area, 0);
    }
    f64 s = (sat_lookup(sat, x1, y1) - sat_lookup(sat, x0, y1)) +
            (sat_lookup(sat, x0, y0) - sat_lookup(sat, x1, y0));
    return (Float)f64_max(s / area, 0);
}

void pbrt_wpc2d_init(PbrtWindowedPC2D *w, const Float *func, i32 nx, i32 ny) {
    w->nx = nx;
    w->ny = ny;
    if (nx <= 0 || ny <= 0 || !func) {
        w->func = nullptr;
        w->sat.sum = nullptr;
        w->sat.nx = w->sat.ny = 0;
        return;
    }
    usize n = (usize)nx * (usize)ny;
    w->func = (Float *)sys_alloc(n * sizeof(Float));
    memcpy(w->func, func, n * sizeof(Float));
    pbrt_sat_init(&w->sat, w->func, nx, ny);
}

void pbrt_wpc2d_destroy(PbrtWindowedPC2D *w) {
    if (!w) return;
    pbrt_sat_destroy(&w->sat);
    sys_free(w->func);
    w->func = nullptr;
    w->nx = w->ny = 0;
}

PBRT_INLINE Float wpc2d_eval(const PbrtWindowedPC2D *w, Vec2f p) {
    i32 ix = i32_clamp((i32)(p.x * (Float)w->nx), 0, w->nx - 1);
    i32 iy = i32_clamp((i32)(p.y * (Float)w->ny), 0, w->ny - 1);
    return w->func[(usize)iy * (usize)w->nx + (usize)ix];
}

// Cache the lower endpoint for all the conditional CDF queries.
typedef struct {
    i32 x;
    Float lo;
    f64 y0, bottom;
} SatColumn;

static f64 sat_column_prefix(const PbrtSummedAreaTable *sat, i32 x, f64 sy) {
    i32 j = (i32)sy;
    f64 t = sy - j;
    f64 a = sat_prefix(sat, x, x + 1, j);
    f64 b = sat_prefix(sat, x, x + 1, j + 1);
    return (1 - t) * a + t * b;
}

static Float sat_column_integral(const PbrtSummedAreaTable *sat, const SatColumn *col, Float hi) {
    hi = cf_clamp(hi, 0, 1);
    if (!(col->lo < hi)) return 0;
    f64 y1 = sat_grid_coordinate(hi, sat->ny);
    f64 area = (f64)sat->nx * sat->ny;
    if (sat_thin(col->lo, hi, sat->ny, col->y0, y1)) {
        SatSpan y = sat_span(col->lo, hi, sat->ny, col->y0, y1);
        return (Float)f64_max(sat_strip(sat, col->x, col->x + 1, y) / area, 0);
    }
    f64 s = sat_column_prefix(sat, col->x, y1) - col->bottom;
    return (Float)f64_max(s / area, 0);
}

// A null column selects the x marginal. Otherwise sample y in that column.
PBRT_INLINE bool wpc2d_sample_bisect(const PbrtSummedAreaTable *sat, Bounds2f b,
                                     Float u, Float integral, const SatColumn *column, Float *out) {
    i32 n = !column ? sat->nx : sat->ny;
    Float lo = !column ? b.pmin.x : b.pmin.y;
    Float hi = !column ? b.pmax.x : b.pmax.y;
    Float plo = 0, phi = 1;

    // Split at grid lines so a CDF plateau cannot lead to a dark neighbor.
    i32 first = 0, end = n;
    while (end - first > 1) {
        i32 mid = first + (end - first) / 2;
        Float edge = (Float)mid / n;
        if (edge <= lo) {
            first = mid;
            continue;
        }
        if (edge >= hi) {
            end = mid;
            continue;
        }
        Float f;
        if (!column) {
            Bounds2f bx = b;
            bx.pmax.x = edge;
            f = pbrt_sat_integral(sat, bx) / integral;
        } else {
            f = sat_column_integral(sat, column, edge) / integral;
        }
        if (u == 1 ? f < 1 : f <= u) {
            first = mid;
            lo = edge;
            plo = f;
        } else {
            end = mid;
            hi = edge;
            phi = f;
        }
    }

    // A rounded endpoint may land in another cell. Stay inside the clipped
    // interval and fail if none of its representable coordinates map to first.
    Float t = (u - plo) / (phi - plo);
    Float p = cf_clamp(cf_lerp(t, lo, hi), lo, hi);
    while (p > lo && first < n - 1 && (i32)(p * n) > first) p = pbrt_next_float_down(p);
    while (p < hi && (i32)(p * n) < first) p = pbrt_next_float_up(p);
    if (i32_clamp((i32)(p * n), 0, n - 1) != first) return false;
    *out = p;
    return true;
}

bool pbrt_wpc2d_sample(const PbrtWindowedPC2D *w, Vec2f u, Bounds2f b,
                       Vec2f *out_p, Float *out_pdf) {
    if (!w || !w->func) return false;
    Float b_int = pbrt_sat_integral(&w->sat, b);
    if (!(b_int > PBRT_F(0.0))) return false;

    Vec2f p;
    if (!wpc2d_sample_bisect(&w->sat, b, u.x, b_int, nullptr, &p.x)) return false;

    i32 x = i32_clamp((i32)(p.x * w->nx), 0, w->nx - 1);
    Float lo = cf_clamp(b.pmin.y, 0, 1);
    f64 y0 = sat_grid_coordinate(lo, w->ny);
    SatColumn column = {x, lo, y0, sat_column_prefix(&w->sat, x, y0)};
    Float cond_int = sat_column_integral(&w->sat, &column, b.pmax.y);
    if (!(cond_int > PBRT_F(0.0))) return false;

    if (!wpc2d_sample_bisect(&w->sat, b, u.y, cond_int, &column, &p.y)) return false;
    if (out_p) *out_p = p;
    if (out_pdf) *out_pdf = wpc2d_eval(w, p) / b_int;
    return true;
}

Float pbrt_wpc2d_pdf(const PbrtWindowedPC2D *w, Vec2f p, Bounds2f b) {
    if (!w || !w->func) return PBRT_F(0.0);
    if (p.x < b.pmin.x || p.x > b.pmax.x || p.y < b.pmin.y || p.y > b.pmax.y)
        return PBRT_F(0.0);
    Float func_int = pbrt_sat_integral(&w->sat, b);
    if (!(func_int > PBRT_F(0.0))) return PBRT_F(0.0);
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

/* Keep U8 samples encoded up to the point of use. In FP64 the decoded
 * sRGB table and linear values cannot be stored in float pixels losslessly. */
PBRT_INLINE Float light_image_channel(const CImage *img, usize pixel, i32 c) {
    usize idx = pixel * (usize)img->n_channels + (usize)c;
    if (img->pixels_f32) return img->pixels_f32[idx];
    if (!img->pixels_u8) return 0;
    u8 value = img->pixels_u8[idx];
    if (img->u8_encoding == CIMG_ENC_LINEAR ||
        (img->alpha_linear && c == img->n_channels - 1))
        return value / PBRT_F(255.0);
    if (img->u8_encoding == CIMG_ENC_GAMMA && img->u8_gamma > 0)
        return cf_pow(value / PBRT_F(255.0), img->u8_gamma);
    return pbrt_srgb8_to_linear(value);
}

PBRT_INLINE Float cimg_get_channel(const CImage *img, i32 x, i32 y, i32 c, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0 || img->n_channels <= 0)
        return PBRT_F(0.0);
    if (c < 0) c = 0;
    if (c >= img->n_channels) c = img->n_channels - 1;
    cimg_remap_coords(&x, &y, img->width, img->height, wrap);
    return light_image_channel(img, (usize)y * (usize)img->width + (usize)x, c);
}

static Vec3f cimg_lookup_nearest_rgb(const CImage *img, Vec2f uv, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0)
        return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    i32 xi = (i32)cf_floor(uv.x * (Float)img->width);
    i32 yi = (i32)cf_floor(uv.y * (Float)img->height);
    if (img->n_channels == 1) {
        Float v = cimg_get_channel(img, xi, yi, 0, wrap);
        return vec3(v, v, v);
    }
    return vec3(cimg_get_channel(img, xi, yi, 0, wrap),
                cimg_get_channel(img, xi, yi, 1, wrap),
                cimg_get_channel(img, xi, yi, 2, wrap));
}

static Float cimg_lookup_nearest_ch0(const CImage *img, Vec2f uv, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0)
        return PBRT_F(0.0);
    i32 xi = (i32)cf_floor(uv.x * (Float)img->width);
    i32 yi = (i32)cf_floor(uv.y * (Float)img->height);
    return cimg_get_channel(img, xi, yi, 0, wrap);
}

static Vec3f cimg_bilerp_rgb(const CImage *img, Vec2f uv, CImgWrapMode wrap) {
    if (!img || img->width <= 0 || img->height <= 0)
        return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    Float x = uv.x * (Float)img->width - PBRT_F(0.5);
    Float y = uv.y * (Float)img->height - PBRT_F(0.5);
    i32 xi = (i32)cf_floor(x), yi = (i32)cf_floor(y);
    Float dx = x - (Float)xi, dy = y - (Float)yi;
    Float omx = PBRT_F(1.0) - dx, omy = PBRT_F(1.0) - dy;
    Float w00 = omx * omy;
    Float w10 = dx * omy;
    Float w01 = omx * dy;
    Float w11 = dx * dy;
    Float out[3];
    for (i32 c = 0; c < 3; ++c) {
        i32 ch = (img->n_channels == 1) ? 0 : c;
        Float v0 = cimg_get_channel(img, xi, yi, ch, wrap);
        Float v1 = cimg_get_channel(img, xi + 1, yi, ch, wrap);
        Float v2 = cimg_get_channel(img, xi, yi + 1, ch, wrap);
        Float v3 = cimg_get_channel(img, xi + 1, yi + 1, ch, wrap);
        out[c] = w00 * v0 + w10 * v1 + w01 * v2 + w11 * v3;
    }
    return vec3(out[0], out[1], out[2]);
}

Float pbrt_light_image_average(const CImage *img, usize pixel) {
    Float r = light_image_channel(img, pixel, 0);
    if (img->n_channels < 3) return r;
    return (r + light_image_channel(img, pixel, 1) + light_image_channel(img, pixel, 2)) / 3;
}

Float pbrt_light_image_mean_luminance(const CImage *img, const RGBColorSpace *cs) {
    usize n = (usize)img->width * (usize)img->height;
    Float sum = 0;
    // Accumulate one channel at a time, in Image::GetChannel order.
    for (usize p = 0; p < n; ++p) {
        if (img->n_channels < 3) sum += light_image_channel(img, p, 0);
        else for (i32 c = 0; c < 3; ++c)
            sum += light_image_channel(img, p, c) * cs->xyz_from_rgb.m[1][c];
    }
    return n ? sum / (Float)n : 0;
}

Float pbrt_light_image_illuminance(const CImage *img, const RGBColorSpace *cs) {
    i32 w = img->width, h = img->height;
    if (w <= 0 || h <= 0) return 0;
    f64 sum = 0;
    for (i32 y = 0; y < h; ++y) {
        Float v = (y + 0.5f) / (Float)h;
        for (i32 x = 0; x < w; ++x) {
            Float u = (x + 0.5f) / (Float)w;
            Float z = pbrt_equal_area_square_to_sphere(vec2(u, v)).z;
            if (z <= 0) continue;
            usize p = (usize)y * (usize)w + (usize)x;
            if (img->n_channels < 3) sum += (f64)light_image_channel(img, p, 0) * z;
            else for (i32 c = 0; c < 3; ++c)
                sum += (f64)light_image_channel(img, p, c) * cs->xyz_from_rgb.m[1][c] * z;
        }
    }
    return (Float)(sum * (4 * PBRT_PI / ((f64)w * h)));
}

bool pbrt_light_goniometric_image(const CImage *src, CImage *dst, Float *sum_y) {
    // GoniometricLight::Create stores the RGB average in the original format
    // before using the Y image for normalization, sampling, and evaluation.
    if (src->width <= 0 || src->height <= 0 || src->n_channels <= 0) return false;
    usize n = (usize)src->width * (usize)src->height;
    bool bytes = src->pixels_u8 && !src->pixels_f32;
    *dst = (CImage){ .width = src->width, .height = src->height, .n_channels = 1,
                    .fmt = bytes ? CIMG_FMT_U8 : src->fmt, .colorspace = src->colorspace,
                    .u8_encoding = src->u8_encoding, .u8_gamma = src->u8_gamma };
    if (bytes) dst->pixels_u8 = sys_alloc(n);
    else dst->pixels_f32 = sys_alloc(n * sizeof(f32));
    if (!dst->pixels_f32 && !dst->pixels_u8) return false;
    *sum_y = 0;
    for (usize p = 0; p < n; ++p) {
        Float y = pbrt_light_image_average(src, p);
        if (!bytes) {
            dst->pixels_f32[p] = src->fmt == CIMG_FMT_HALF ? half_to_f32(f32_to_half((f32)y)) : (f32)y;
        } else if (src->n_channels < 3) {
            dst->pixels_u8[p] = src->pixels_u8[p * (usize)src->n_channels];
        } else if (src->u8_encoding == CIMG_ENC_LINEAR || src->u8_encoding == CIMG_ENC_GAMMA) {
            if (src->u8_encoding == CIMG_ENC_GAMMA && src->u8_gamma > 0)
                y = cf_pow(y, PBRT_F(1.0) / src->u8_gamma);
            dst->pixels_u8[p] = (u8)cf_clamp(255 * y + PBRT_F(0.5), 0, 255);
        } else {
            dst->pixels_u8[p] = pbrt_linear_to_srgb8(y);
        }
        *sum_y += light_image_channel(dst, p, 0);
    }
    return true;
}

PBRT_INLINE Float cimg_pixel_avg(const CImage *img, i32 x, i32 y) {
    if (img->n_channels == 1)
        return cf_max(PBRT_F(0.0), cimg_get_channel(img, x, y, 0, CIMG_WRAP_CLAMP));
    Float r = cf_max(PBRT_F(0.0), cimg_get_channel(img, x, y, 0, CIMG_WRAP_CLAMP));
    Float g = cf_max(PBRT_F(0.0), cimg_get_channel(img, x, y, 1, CIMG_WRAP_CLAMP));
    Float b = cf_max(PBRT_F(0.0), cimg_get_channel(img, x, y, 2, CIMG_WRAP_CLAMP));
    return (r + g + b) / PBRT_F(3.0);
}

/* ============================================================================
 * 3. Self-Contained PbrtLightShape Implementation (Triangle, BLP, Sphere, Disk, Cylinder)
 * ============================================================================ */

constexpr Float PBRT_TRI_MIN_SPH_AREA = PBRT_F(3e-4);
constexpr Float PBRT_TRI_MAX_SPH_AREA = PBRT_F(6.22);
constexpr Float PBRT_BLP_MIN_SPH_AREA = PBRT_F(1e-4);

typedef struct LShapeSample {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec2f uv;
    Float   pdf;
    bool  valid;
} LShapeSample;

typedef struct LShapeHit {
    Vec3f p;
    Vec3f n;
    Vec2f uv;
    Float   t;
    bool  hit;
} LShapeHit;

static bool blp_is_rectangle(Vec3f p00, Vec3f p10, Vec3f p01, Vec3f p11) {
    if (v3_dist_sq(p00, p01) == PBRT_F(0.0) || v3_dist_sq(p01, p11) == PBRT_F(0.0) ||
        v3_dist_sq(p11, p10) == PBRT_F(0.0) || v3_dist_sq(p10, p00) == PBRT_F(0.0))
        return false;
    Vec3f cr = v3_cross(v3_sub(p10, p00), v3_sub(p01, p00));
    if (v3_len_sq(cr) == PBRT_F(0.0)) return false;
    Vec3f n = v3_norm(cr);
    if (v3_abs_dot(v3_norm(v3_sub(p11, p00)), n) > PBRT_F(1e-5))
        return false;
    Vec3f pc = v3_scale(v3_add(v3_add(p00, p01), v3_add(p10, p11)), PBRT_F(0.25));
    Float d2[4] = {
        v3_dist_sq(p00, pc), v3_dist_sq(p01, pc),
        v3_dist_sq(p10, pc), v3_dist_sq(p11, pc)
    };
    if (d2[0] <= PBRT_F(0.0)) return false;
    for (i32 i = 1; i < 4; ++i) {
        if (cf_fabs(d2[i] - d2[0]) / d2[0] > PBRT_F(1e-4))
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

    Float k2 = pbrt_diff_of_products(g.x, f.y, g.y, f.x);
    Float k1 = pbrt_diff_of_products(e.x, f.y, e.y, f.x) + pbrt_diff_of_products(h.x, g.y, h.y, g.x);
    Float k0 = pbrt_diff_of_products(h.x, e.y, h.y, e.x);

    if (cf_fabs(k2) < PBRT_F(0.001)) {
        if (k1 == PBRT_F(0.0)) return vec2(PBRT_F(0.0), PBRT_F(0.0));
        if (cf_fabs(e.x * k1 - g.x * k0) < PBRT_F(1e-5)) {
            Float den = e.y * k1 - g.y * k0;
            return vec2(den != PBRT_F(0.0) ? (h.y * k1 + f.y * k0) / den : PBRT_F(0.0), -k0 / k1);
        }
        return vec2((h.x * k1 + f.x * k0) / (e.x * k1 - g.x * k0), -k0 / k1);
    }

    Float v0 = PBRT_F(0.0), v1 = PBRT_F(0.0);
    if (!pbrt_quadratic_f32(k2, k1, k0, &v0, &v1))
        return vec2(PBRT_F(0.0), PBRT_F(0.0));
    Float den0 = e.x + g.x * v0;
    Float u = (den0 != PBRT_F(0.0)) ? ((h.x - f.x * v0) / den0) : -PBRT_F(1.0);
    if (u < PBRT_F(0.0) || u > PBRT_F(1.0) || v0 < PBRT_F(0.0) || v0 > PBRT_F(1.0)) {
        Float den1 = e.x + g.x * v1;
        return vec2(den1 != PBRT_F(0.0) ? (h.x - f.x * v1) / den1 : PBRT_F(0.0), v1);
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
    sh.area = pbrt_triangle_area_from_vertices(p0, p1, p2);
    sh.tri.p0 = p0;
    sh.tri.p1 = p1;
    sh.tri.p2 = p2;
    if (uv3) {
        sh.tri.uv0 = uv3[0];
        sh.tri.uv1 = uv3[1];
        sh.tri.uv2 = uv3[2];
        sh.tri.has_uv = true;
    } else {
        sh.tri.uv0 = vec2(PBRT_F(0.0), PBRT_F(0.0));
        sh.tri.uv1 = vec2(PBRT_F(1.0), PBRT_F(0.0));
        sh.tri.uv2 = vec2(PBRT_F(1.0), PBRT_F(1.0));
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
            Float u = (Float)i / PBRT_F(3.0);
            for (i32 j = 0; j <= 3; ++j) {
                Float v = (Float)j / PBRT_F(3.0);
                pts[i][j] = v3_lerp(u, v3_lerp(v, p00, p01), v3_lerp(v, p10, p11));
            }
        }
        Float area = PBRT_F(0.0);
        for (i32 i = 0; i < 3; ++i)
            for (i32 j = 0; j < 3; ++j)
                area += PBRT_F(0.5) * v3_len(v3_cross(v3_sub(pts[i + 1][j + 1], pts[i][j]),
                                               v3_sub(pts[i + 1][j], pts[i][j + 1])));
        sh.area = area;
    }
    if (uv4) {
        for (i32 i = 0; i < 4; ++i) sh.blp.uv[i] = uv4[i];
        sh.blp.has_uv = true;
    } else {
        sh.blp.uv[0] = vec2(PBRT_F(0.0), PBRT_F(0.0));
        sh.blp.uv[1] = vec2(PBRT_F(1.0), PBRT_F(0.0));
        sh.blp.uv[2] = vec2(PBRT_F(0.0), PBRT_F(1.0));
        sh.blp.uv[3] = vec2(PBRT_F(1.0), PBRT_F(1.0));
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
    Float *vals = (Float *)sys_alloc((usize)w * (usize)h * sizeof(Float));
    /* DiffuseAreaLight::L flips uv.y -> 1 - uv.y, so row y in parametric space maps to h-1-y in image */
    for (i32 y = 0; y < h; ++y) {
        i32 iy = h - 1 - y;
        for (i32 x = 0; x < w; ++x) {
            vals[(usize)y * (usize)w + (usize)x] = cimg_pixel_avg(img, x, iy);
        }
    }
    PiecewiseConstant2D *pc = (PiecewiseConstant2D *)sys_alloc_zero(sizeof(PiecewiseConstant2D));
    pbrt_pc2d_init(pc, vals, w, h, (Bounds2f){ { PBRT_F(0.0), PBRT_F(0.0) }, { PBRT_F(1.0), PBRT_F(1.0) } });
    sys_free(vals);
    sh->blp.emission_distrib = pc;
    sh->blp.owns_distrib = true;
}

PbrtLightShape pbrt_lshape_sphere(Transform render_from_obj, Float radius,
                                  Float zmin, Float zmax, Float phimax_deg,
                                  bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_SPHERE;
    sh.reverse_orientation = reverse_orientation;
    sh.sphere.render_from_obj = render_from_obj;
    sh.sphere.radius = radius;
    Float zlo = cf_clamp(cf_min(zmin, zmax), -radius, radius);
    Float zhi = cf_clamp(cf_max(zmin, zmax), -radius, radius);
    sh.sphere.zmin = zlo;
    sh.sphere.zmax = zhi;
    sh.sphere.theta_zmin = cf_safe_acos(cf_clamp(zlo / radius, -PBRT_F(1.0), PBRT_F(1.0)));
    sh.sphere.theta_zmax = cf_safe_acos(cf_clamp(zhi / radius, -PBRT_F(1.0), PBRT_F(1.0)));
    sh.sphere.phimax = pbrt_radians(cf_clamp(phimax_deg, PBRT_F(0.0), PBRT_F(360.0)));
    sh.area = sh.sphere.phimax * radius * (zhi - zlo);
    return sh;
}

PbrtLightShape pbrt_lshape_disk(Transform render_from_obj, Float height, Float radius,
                                Float inner_radius, Float phimax_deg,
                                bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_DISK;
    sh.reverse_orientation = reverse_orientation;
    sh.disk.render_from_obj = render_from_obj;
    sh.disk.height = height;
    sh.disk.radius = radius;
    sh.disk.inner_radius = cf_clamp(inner_radius, PBRT_F(0.0), radius);
    sh.disk.phimax = pbrt_radians(cf_clamp(phimax_deg, PBRT_F(0.0), PBRT_F(360.0)));
    sh.area = sh.disk.phimax * PBRT_F(0.5) * (radius * radius - sh.disk.inner_radius * sh.disk.inner_radius);
    return sh;
}

PbrtLightShape pbrt_lshape_cylinder(Transform render_from_obj, Float radius,
                                    Float zmin, Float zmax, Float phimax_deg,
                                    bool reverse_orientation) {
    PbrtLightShape sh = {};
    sh.kind = PBRT_LSHAPE_CYLINDER;
    sh.reverse_orientation = reverse_orientation;
    sh.cylinder.render_from_obj = render_from_obj;
    sh.cylinder.radius = radius;
    sh.cylinder.zmin = cf_min(zmin, zmax);
    sh.cylinder.zmax = cf_max(zmin, zmax);
    sh.cylinder.phimax = pbrt_radians(cf_clamp(phimax_deg, PBRT_F(0.0), PBRT_F(360.0)));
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
        Float r = sh->sphere.radius;
        return xf_bounds(&sh->sphere.render_from_obj,
                         (Bounds3f){ { -r, -r, sh->sphere.zmin }, { r, r, sh->sphere.zmax } });
    }
    case PBRT_LSHAPE_DISK: {
        Float r = sh->disk.radius, h = sh->disk.height;
        return xf_bounds(&sh->disk.render_from_obj,
                         (Bounds3f){ { -r, -r, h }, { r, r, h } });
    }
    case PBRT_LSHAPE_CYLINDER: {
        Float r = sh->cylinder.radius;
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
        return pbrt_dir_cone_make(n, PBRT_F(1.0));
    }
    case PBRT_LSHAPE_BLP: {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        if (v3_dist_sq(p00, p10) == PBRT_F(0.0) || v3_dist_sq(p10, p11) == PBRT_F(0.0) ||
            v3_dist_sq(p11, p01) == PBRT_F(0.0) || v3_dist_sq(p01, p00) == PBRT_F(0.0)) {
            Vec3f dpdu = v3_sub(v3_lerp(PBRT_F(0.5), p10, p11), v3_lerp(PBRT_F(0.5), p00, p01));
            Vec3f dpdv = v3_sub(v3_lerp(PBRT_F(0.5), p01, p11), v3_lerp(PBRT_F(0.5), p00, p10));
            Vec3f n = v3_interaction_norm(v3_direction_cross(dpdu, dpdv));
            if (sh->blp.has_n) {
                Vec3f ns = v3_scale(v3_add(v3_add(v3_add(sh->blp.n[0], sh->blp.n[1]),
                                                     sh->blp.n[2]), sh->blp.n[3]), PBRT_F(0.25));
                n = v3_face_forward(n, ns);
            } else if (sh->reverse_orientation) {
                n = v3_neg(n);
            }
            return pbrt_dir_cone_make(n, PBRT_F(1.0));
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
        Vec3f n = v3_norm(v3_add(v3_add(v3_add(n00, n10), n01), n11));
        if (v3_len_sq(n) == PBRT_F(0.0)) return pbrt_dir_cone_entire_sphere();
        Float ct = cf_min(cf_min(v3_dot(n, n00), v3_dot(n, n01)),
                         cf_min(v3_dot(n, n10), v3_dot(n, n11)));
        return pbrt_dir_cone_make(n, cf_clamp(ct, -PBRT_F(1.0), PBRT_F(1.0)));
    }
    case PBRT_LSHAPE_DISK: {
        Vec3f n = xf_normal(&sh->disk.render_from_obj, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)));
        if (sh->reverse_orientation) n = v3_neg(n);
        return pbrt_dir_cone_make(n, PBRT_F(1.0));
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
    PbrtTriHit hit;
    if (!pbrt_intersect_triangle_raw(ray, PBRT_INF, p0, p1, p2, &hit)) return out;
    Float b0 = hit.b0, b1 = hit.b1, b2 = hit.b2, t = hit.t;
    if (!(t > PBRT_F(0.0)) || !cf_isfinite(t)) return out;

    Vec3f n = v3_norm(v3_direction_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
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
    PbrtBLPHit hit;
    if (!pbrt_intersect_blp_raw(ray, PBRT_INF, p00, p10, p01, p11, &hit)) return out;
    Float best_t = hit.t, best_u = hit.uv.x, best_v = hit.uv.y;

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
    Vec3f p_err;
    pbrt_blp_round_point(p00, p10, p01, p11, &p, &p_err);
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
        Vec3f ph = vec3((Float)(ox + cands[k] * dx), (Float)(oy + cands[k] * dy), (Float)(oz + cands[k] * dz));
        Float plen = v3_len(ph);
        if (plen > PBRT_F(0.0)) ph = v3_scale(ph, sh->sphere.radius / plen);
        if (ph.x == PBRT_F(0.0) && ph.y == PBRT_F(0.0)) ph.x = PBRT_F(1e-5) * sh->sphere.radius;
        Float phi = cf_atan2(ph.y, ph.x);
        if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
        if ((sh->sphere.zmin > -sh->sphere.radius && ph.z < sh->sphere.zmin) ||
            (sh->sphere.zmax <  sh->sphere.radius && ph.z > sh->sphere.zmax) ||
            phi > sh->sphere.phimax)
            continue;
        Vec3f n = v3_norm(xf_normal(&sh->sphere.render_from_obj, ph));
        if (sh->reverse_orientation) n = v3_neg(n);
        Float theta = cf_safe_acos(ph.z / sh->sphere.radius);
        Float v_span = sh->sphere.theta_zmax - sh->sphere.theta_zmin;
        out.p = xf_point(&sh->sphere.render_from_obj, ph);
        out.n = n;
        out.uv = vec2(sh->sphere.phimax > PBRT_F(0.0) ? (phi / sh->sphere.phimax) : PBRT_F(0.0),
                      v_span != PBRT_F(0.0) ? ((theta - sh->sphere.theta_zmin) / v_span) : PBRT_F(0.0));
        out.t = (Float)cands[k];
        out.hit = true;
        return out;
    }
    return out;
}

static PbrtSphere lshape_sphere(const PbrtLightShape *sh) {
    return (PbrtSphere){
        .render_from_obj = sh->sphere.render_from_obj,
        .radius = sh->sphere.radius,
        .z_min = sh->sphere.zmin, .z_max = sh->sphere.zmax,
        .theta_z_min = sh->sphere.theta_zmin, .theta_z_max = sh->sphere.theta_zmax,
        .phi_max = sh->sphere.phimax,
        .reverse_orientation = sh->reverse_orientation,
    };
}

static PbrtDisk lshape_disk(const PbrtLightShape *sh) {
    return (PbrtDisk){
        .render_from_obj = sh->disk.render_from_obj,
        .height = sh->disk.height, .radius = sh->disk.radius,
        .inner_radius = sh->disk.inner_radius, .phi_max = sh->disk.phimax,
        .reverse_orientation = sh->reverse_orientation,
    };
}

static LShapeHit lshape_intersect_disk(const PbrtLightShape *sh, Ray ray) {
    PbrtDisk disk = lshape_disk(sh);
    SurfaceInteraction si;
    Float t;
    if (!pbrt_disk_intersect(&disk, ray, PBRT_INF, nullptr, nullptr, -1, 0, &si, &t))
        return (LShapeHit){0};
    return (LShapeHit){si.p, si.n, si.uv, t, true};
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
        Vec3f ph = vec3((Float)(ox + cands[k] * dx), (Float)(oy + cands[k] * dy), (Float)(oz + cands[k] * dz));
        Float hr = cf_sqrt(ph.x * ph.x + ph.y * ph.y);
        if (hr > PBRT_F(0.0)) { ph.x *= sh->cylinder.radius / hr; ph.y *= sh->cylinder.radius / hr; }
        Float phi = cf_atan2(ph.y, ph.x);
        if (phi < PBRT_F(0.0)) phi += PBRT_F(2.0) * PBRT_PI;
        if (ph.z < sh->cylinder.zmin || ph.z > sh->cylinder.zmax || phi > sh->cylinder.phimax)
            continue;
        Vec3f n = v3_norm(xf_normal(&sh->cylinder.render_from_obj, vec3(ph.x, ph.y, PBRT_F(0.0))));
        if (sh->reverse_orientation) n = v3_neg(n);
        Float z_span = sh->cylinder.zmax - sh->cylinder.zmin;
        out.p = xf_point(&sh->cylinder.render_from_obj, ph);
        out.n = n;
        out.uv = vec2(sh->cylinder.phimax > PBRT_F(0.0) ? (phi / sh->cylinder.phimax) : PBRT_F(0.0),
                      z_span > PBRT_F(0.0) ? ((ph.z - sh->cylinder.zmin) / z_span) : PBRT_F(0.0));
        out.t = (Float)cands[k];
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
    if (!sh || sh->area <= PBRT_F(0.0)) return ss;

    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f b = pbrt_sample_uniform_triangle(u);
        Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
        pbrt_triangle_sample_point(p0, p1, p2, b, &ss.p, &ss.p_err);
        Vec3f n = v3_norm(v3_direction_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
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
        ss.pdf = PBRT_F(1.0) / sh->area;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_BLP: {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        Float pdf = PBRT_F(1.0);
        Vec2f uv;
        if (sh->blp.emission_distrib) {
            uv = pbrt_pc2d_sample(sh->blp.emission_distrib, u, &pdf, nullptr);
        } else if (!sh->blp.is_rectangle) {
            Float w[4] = {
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
        Vec3f cr = v3_cross(dpdu, dpdv);
        Float cr_len = v3_len(cr);
        if (cr_len <= PBRT_F(0.0)) return ss;

        Vec3f n = v3_div(cr, cr_len);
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
        ss.p = p;
        pbrt_blp_round_point(p00, p10, p01, p11, &ss.p, &ss.p_err);
        ss.n = n;
        ss.uv = st;
        ss.pdf = pdf / cr_len;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_SPHERE: {
        /* Use Shape::Sample, including v4's full-surface mapping on cuts.
           The clipping parameters still enter the UVs and shape area. */
        PbrtSphere sphere = lshape_sphere(sh);
        PbrtShapeSample s = pbrt_sphere_sample(&sphere, u);
        return (LShapeSample){s.p, s.p_err, s.n, s.uv, s.pdf, s.valid};
    }

    case PBRT_LSHAPE_DISK: {
        PbrtDisk disk = lshape_disk(sh);
        PbrtShapeSample s = pbrt_disk_sample(&disk, u);
        return (LShapeSample){s.p, s.p_err, s.n, s.uv, s.pdf, s.valid};
    }

    case PBRT_LSHAPE_CYLINDER: {
        PbrtCylinder cyl = {
            .render_from_obj = sh->cylinder.render_from_obj,
            .radius = sh->cylinder.radius,
            .z_min = sh->cylinder.zmin, .z_max = sh->cylinder.zmax,
            .phi_max = sh->cylinder.phimax,
            .reverse_orientation = sh->reverse_orientation,
        };
        PbrtShapeSample s = pbrt_cylinder_sample(&cyl, u);
        return (LShapeSample){s.p, s.p_err, s.n, s.uv, s.pdf, s.valid};
    }

    case PBRT_LSHAPE_NONE:
        return ss;
    }
    return ss;
}

static Float lshape_pdf_area(const PbrtLightShape *sh, Vec2f uv_in) {
    if (!sh || sh->area <= PBRT_F(0.0)) return PBRT_F(0.0);
    if (sh->kind == PBRT_LSHAPE_BLP) {
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        Vec2f uv = uv_in;
        if (sh->blp.has_uv)
            uv = invert_bilinear_2d(uv_in, sh->blp.uv);
        Float pdf;
        if (sh->blp.emission_distrib) {
            pdf = pbrt_pc2d_pdf(sh->blp.emission_distrib, uv);
        } else if (!sh->blp.is_rectangle) {
            Float w[4] = {
                v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p01, p00))),
                v3_len(v3_cross(v3_sub(p10, p00), v3_sub(p11, p10))),
                v3_len(v3_cross(v3_sub(p01, p00), v3_sub(p11, p01))),
                v3_len(v3_cross(v3_sub(p11, p10), v3_sub(p11, p01)))
            };
            pdf = pbrt_bilinear_pdf(uv, w);
        } else {
            pdf = PBRT_F(1.0);
        }
        Vec3f pu0 = v3_lerp(uv.y, p00, p01), pu1 = v3_lerp(uv.y, p10, p11);
        Vec3f dpdu = v3_sub(pu1, pu0);
        Vec3f dpdv = v3_sub(v3_lerp(uv.x, p01, p11), v3_lerp(uv.x, p00, p10));
        Float cr_len = v3_len(v3_cross(dpdu, dpdv));
        return cr_len > PBRT_F(0.0) ? (pdf / cr_len) : PBRT_F(0.0);
    }
    return PBRT_F(1.0) / sh->area;
}

static LShapeSample lshape_sample_area_to_solid_angle(const PbrtLightShape *sh,
                                                      PbrtLightSampleCtx ctx, Vec2f u) {
    LShapeSample ss = lshape_sample_area(sh, u);
    if (!ss.valid) return ss;
    Vec3f wi = v3_sub(ss.p, ctx.p);
    Float d2 = v3_len_sq(wi);
    if (d2 == PBRT_F(0.0)) { ss.valid = false; return ss; }
    wi = v3_div(wi, cf_sqrt(d2));
    ss.pdf = pbrt_area_to_solid_angle_pdf(ss.pdf, ss.n, wi, d2);
    ss.valid = ss.pdf > 0;
    return ss;
}

static LShapeSample lshape_sample_from_ctx(const PbrtLightShape *sh,
                                           PbrtLightSampleCtx ctx, Vec2f u) {
    LShapeSample ss = {};
    if (!sh || sh->area <= PBRT_F(0.0)) return ss;

    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
        Vec3f d0 = v3_sub(p0, ctx.p), d1 = v3_sub(p1, ctx.p), d2 = v3_sub(p2, ctx.p);
        if (v3_len_sq(d0) == PBRT_F(0.0) || v3_len_sq(d1) == PBRT_F(0.0) || v3_len_sq(d2) == PBRT_F(0.0))
            return lshape_sample_area_to_solid_angle(sh, ctx, u);
        Vec3f wi0 = v3_norm(d0), wi1 = v3_norm(d1), wi2 = v3_norm(d2);
        Float sa = pbrt_spherical_triangle_area(wi0, wi1, wi2);
        if (sa < PBRT_TRI_MIN_SPH_AREA || sa > PBRT_TRI_MAX_SPH_AREA)
            return lshape_sample_area_to_solid_angle(sh, ctx, u);

        Vec3f verts[3] = {p0, p1, p2};
        Float pdf = PBRT_F(1.0);
        if (v3_len_sq(ctx.ns) > PBRT_F(0.0))
            pdf = pbrt_triangle_cosine_warp(verts, ctx.p, ctx.ns, &u, true);
        Float tri_pdf = PBRT_F(0.0);
        Vec3f b = pbrt_sample_spherical_triangle(verts, ctx.p, u, &tri_pdf);
        if (!(tri_pdf > PBRT_F(0.0))) return ss;
        pdf *= tri_pdf;

        pbrt_triangle_sample_point(p0, p1, p2, b, &ss.p, &ss.p_err);
        Vec3f n = v3_norm(v3_direction_cross(v3_sub(p1, p0), v3_sub(p2, p0)));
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
        Float pdf = PBRT_F(1.0);
        if (v3_len_sq(ctx.ns) > PBRT_F(0.0)) {
            Float w[4] = {
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v00, ctx.ns)),
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v10, ctx.ns)),
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v01, ctx.ns)),
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v11, ctx.ns))
            };
            u = pbrt_sample_bilinear(u, w);
            pdf *= pbrt_bilinear_pdf(u, w);
        }
        Vec3f eu = v3_sub(p10, p00), ev = v3_sub(p01, p00);
        Float quad_pdf = PBRT_F(0.0);
        Vec3f p = pbrt_sample_spherical_rectangle(ctx.p, p00, eu, ev, u, &quad_pdf);
        pdf *= quad_pdf;
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) return ss;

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
        // v4's spherical rectangle sample has no position interval.
        ss.p = p;
        ss.p_err = vec3(0, 0, 0);
        ss.n = n;
        ss.uv = st;
        ss.pdf = pdf;
        ss.valid = true;
        return ss;
    }

    case PBRT_LSHAPE_SPHERE: {
        PbrtSphere sphere = lshape_sphere(sh);
        PbrtShapeSampleContext sc = {ctx.p, ctx.p_err, ctx.n, ctx.ns, ctx.time};
        PbrtShapeSample s = pbrt_sphere_sample_from_ctx(&sphere, &sc, u);
        return (LShapeSample){s.p, s.p_err, s.n, s.uv, s.pdf, s.valid};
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
    Vec3f o = (v3_len_sq(ctx.n) > PBRT_F(0.0))
                  ? pbrt_offset_ray_origin(ctx.p, ctx.p_err, ctx.n, wi)
                  : ctx.p;
    return ray_make(o, wi, ctx.time, -1);
}

static Float lshape_pdf_from_ctx(const PbrtLightShape *sh, PbrtLightSampleCtx ctx, Vec3f wi) {
    if (!sh || sh->area <= PBRT_F(0.0)) return PBRT_F(0.0);

    switch (sh->kind) {
    case PBRT_LSHAPE_TRIANGLE: {
        Vec3f p0 = sh->tri.p0, p1 = sh->tri.p1, p2 = sh->tri.p2;
        Vec3f wi0 = v3_norm(v3_sub(p0, ctx.p));
        Vec3f wi1 = v3_norm(v3_sub(p1, ctx.p));
        Vec3f wi2 = v3_norm(v3_sub(p2, ctx.p));
        Float sa = pbrt_spherical_triangle_area(wi0, wi1, wi2);
        if (sa < PBRT_TRI_MIN_SPH_AREA || sa > PBRT_TRI_MAX_SPH_AREA) {
            LShapeHit hit = lshape_intersect_tri(sh, ctx_spawn_ray(ctx, wi));
            if (!hit.hit) return PBRT_F(0.0);
            return pbrt_area_to_solid_angle_pdf(PBRT_F(1.0) / sh->area, hit.n, wi,
                                                 v3_dist_sq(ctx.p, hit.p));
        }
        Float pdf = PBRT_F(1.0) / sa;
        if (v3_len_sq(ctx.ns) > PBRT_F(0.0)) {
            Vec3f verts[3] = { p0, p1, p2 };
            Vec2f u = pbrt_invert_spherical_triangle_sample(verts, ctx.p, wi);
            pdf *= pbrt_triangle_cosine_warp(verts, ctx.p, ctx.ns, &u, false);
        }
        return cf_isfinite(pdf) ? pdf : PBRT_F(0.0);
    }

    case PBRT_LSHAPE_BLP: {
        LShapeHit hit = lshape_intersect_blp(sh, ctx_spawn_ray(ctx, wi));
        if (!hit.hit) return PBRT_F(0.0);
        Vec3f p00 = sh->blp.p00, p10 = sh->blp.p10, p01 = sh->blp.p01, p11 = sh->blp.p11;
        Vec3f v00 = v3_norm(v3_sub(p00, ctx.p)), v10 = v3_norm(v3_sub(p10, ctx.p));
        Vec3f v01 = v3_norm(v3_sub(p01, ctx.p)), v11 = v3_norm(v3_sub(p11, ctx.p));
        Float sa = pbrt_spherical_quad_area(v00, v10, v11, v01);
        if (!sh->blp.is_rectangle || sh->blp.emission_distrib != nullptr ||
            sa <= PBRT_BLP_MIN_SPH_AREA) {
            Float cos_l = v3_abs_dot_normal(wi, hit.n);
            if (cos_l == PBRT_F(0.0)) return PBRT_F(0.0);
            Float pdf = lshape_pdf_area(sh, hit.uv) * (v3_dist_sq(ctx.p, hit.p) / cos_l);
            return cf_isfinite(pdf) ? pdf : PBRT_F(0.0);
        }
        Float pdf = PBRT_F(1.0) / sa;
        if (v3_len_sq(ctx.ns) > PBRT_F(0.0)) {
            Float w[4] = {
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v00, ctx.ns)),
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v10, ctx.ns)),
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v01, ctx.ns)),
                cf_max(PBRT_F(0.01), v3_abs_dot_normal(v11, ctx.ns))
            };
            Vec2f u = pbrt_invert_spherical_rectangle_sample(ctx.p, p00, v3_sub(p10, p00),
                                                             v3_sub(p01, p00), hit.p);
            pdf *= pbrt_bilinear_pdf(u, w);
        }
        return cf_isfinite(pdf) ? pdf : PBRT_F(0.0);
    }

    case PBRT_LSHAPE_SPHERE: {
        Float r = sh->sphere.radius;
        Vec3f pc = xf_point(&sh->sphere.render_from_obj, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f p_org = (v3_len_sq(ctx.n) > PBRT_F(0.0))
                          ? pbrt_offset_ray_origin(ctx.p, ctx.p_err, ctx.n, v3_sub(pc, ctx.p))
                          : ctx.p;
        if (v3_dist_sq(p_org, pc) <= r * r) {
            LShapeHit hit = lshape_intersect_sphere(sh, ctx_spawn_ray(ctx, wi));
            if (!hit.hit) return PBRT_F(0.0);
            return pbrt_area_to_solid_angle_pdf(PBRT_F(1.0) / sh->area, hit.n, wi,
                                                 v3_dist_sq(ctx.p, hit.p));
        }
        /* Outside sphere: return general cone solid-angle PDF (matches v4 Sphere::PDF) */
        Float sin2_theta_max = (r * r) / v3_dist_sq(ctx.p, pc);
        Float cos_theta_max = cf_safe_sqrt(PBRT_F(1.0) - sin2_theta_max);
        Float one_minus_cos = PBRT_F(1.0) - cos_theta_max;
        if (sin2_theta_max < PBRT_F(0.00068523))
            one_minus_cos = sin2_theta_max * PBRT_F(0.5);
        return one_minus_cos > PBRT_F(0.0) ? (PBRT_F(1.0) / (PBRT_F(2.0) * PBRT_PI * one_minus_cos)) : PBRT_F(0.0);
    }

    case PBRT_LSHAPE_DISK:
    case PBRT_LSHAPE_CYLINDER: {
        LShapeHit hit = lshape_intersect(sh, ctx_spawn_ray(ctx, wi));
        if (!hit.hit) return PBRT_F(0.0);
        return pbrt_area_to_solid_angle_pdf(PBRT_F(1.0) / sh->area, hit.n, wi,
                                             v3_dist_sq(ctx.p, hit.p));
    }

    case PBRT_LSHAPE_NONE:
        return PBRT_F(0.0);
    }
    return PBRT_F(0.0);
}

/* ============================================================================
 * 4. LightBounds & CompactLightBounds (Exact pbrt-v4)
 * ============================================================================ */

PbrtLightBounds pbrt_light_bounds_empty(void) {
    return (PbrtLightBounds){
        bounds3f_empty(), vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)), PBRT_F(0.0), PBRT_F(1.0), PBRT_F(0.0), false
    };
}

PbrtLightBounds pbrt_light_bounds_make(Bounds3f b, Vec3f w, Float phi,
                                       Float cos_theta_o, Float cos_theta_e, bool two_sided) {
    return (PbrtLightBounds){ b, v3_norm(w), phi, cos_theta_o, cos_theta_e, two_sided };
}

PbrtLightBounds pbrt_light_bounds_union(PbrtLightBounds a, PbrtLightBounds b) {
    if (a.phi == PBRT_F(0.0)) return b;
    if (b.phi == PBRT_F(0.0)) return a;
    PbrtDirCone cone = pbrt_dir_cone_union(pbrt_dir_cone_make(a.w, a.cos_theta_o),
                                           pbrt_dir_cone_make(b.w, b.cos_theta_o));
    return pbrt_light_bounds_make(bounds3f_union(a.bounds, b.bounds),
                                  cone.w, a.phi + b.phi,
                                  cone.cos_theta,
                                  cf_min(a.cos_theta_e, b.cos_theta_e),
                                  a.two_sided | b.two_sided);
}

PBRT_INLINE Float cos_sub_clamped(Float sin_a, Float cos_a, Float sin_b, Float cos_b) {
    if (cos_a > cos_b) return PBRT_F(1.0);
    return cos_a * cos_b + sin_a * sin_b;
}

PBRT_INLINE Float sin_sub_clamped(Float sin_a, Float cos_a, Float sin_b, Float cos_b) {
    if (cos_a > cos_b) return PBRT_F(0.0);
    return sin_a * cos_b - cos_a * sin_b;
}

/* A medium has no normal. Squaring a small nonzero normal can underflow. */
PBRT_INLINE bool light_has_receiver_normal(Vec3f n) {
    return n.x != 0 || n.y != 0 || n.z != 0;
}

static Float eval_light_bounds_importance(Bounds3f bounds, Vec3f w, Float phi,
                                        Float cos_theta_o, Float cos_theta_e, bool two_sided,
                                        Vec3f p, Vec3f n) {
    if (!(phi > PBRT_F(0.0))) return PBRT_F(0.0);
    Vec3f pc = v3_scale(v3_add(bounds.pmin, bounds.pmax), PBRT_F(0.5));
    Vec3f diff = v3_sub(p, pc);
    Float raw_d2 = v3_len_sq(diff);
    Float d2 = cf_max(raw_d2, v3_len(bounds3f_diagonal(bounds)) * PBRT_F(0.5));
    if (d2 == PBRT_F(0.0)) d2 = PBRT_F(1e-12);

    Vec3f wi = (raw_d2 > PBRT_F(0.0)) ? v3_div(diff, cf_sqrt(raw_d2)) : vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    Float cos_theta_w = v3_dot(w, wi);
    if (two_sided) cos_theta_w = cf_fabs(cos_theta_w);
    Float sin_theta_w = cf_safe_sqrt(PBRT_F(1.0) - cos_theta_w * cos_theta_w);

    Float cos_theta_b = pbrt_bound_subtended_directions(bounds, p).cos_theta;
    Float sin_theta_b = cf_safe_sqrt(PBRT_F(1.0) - cos_theta_b * cos_theta_b);

    Float sin_theta_o = cf_safe_sqrt(PBRT_F(1.0) - cos_theta_o * cos_theta_o);
    Float cos_theta_x = cos_sub_clamped(sin_theta_w, cos_theta_w, sin_theta_o, cos_theta_o);
    Float sin_theta_x = sin_sub_clamped(sin_theta_w, cos_theta_w, sin_theta_o, cos_theta_o);
    Float cos_thetap = cos_sub_clamped(sin_theta_x, cos_theta_x, sin_theta_b, cos_theta_b);
    if (cos_thetap <= cos_theta_e)
        return PBRT_F(0.0);

    Float importance = cf_min(phi * cos_thetap / d2, PBRT_FLOAT_MAX);
    if (light_has_receiver_normal(n)) {
        Float cos_theta_i = v3_abs_dot_normal(wi, n);
        Float sin_theta_i = cf_safe_sqrt(PBRT_F(1.0) - cos_theta_i * cos_theta_i);
        Float cos_thetap_i = cos_sub_clamped(sin_theta_i, cos_theta_i, sin_theta_b, cos_theta_b);
        importance *= cos_thetap_i;
    }
    return cf_max(importance, PBRT_F(0.0));
}

Float pbrt_light_bounds_importance(const PbrtLightBounds *lb, Vec3f p, Vec3f n) {
    if (!lb) return PBRT_F(0.0);
    return eval_light_bounds_importance(lb->bounds, lb->w, lb->phi,
                                        lb->cos_theta_o, lb->cos_theta_e, lb->two_sided,
                                        p, n);
}

PBRT_INLINE u32 clb_quantize_cos(Float c) {
    c = cf_clamp(c, -PBRT_F(1.0), PBRT_F(1.0));
    Float q = cf_floor(PBRT_F(32767.0) * ((c + PBRT_F(1.0)) * PBRT_F(0.5)));
    return (u32)i32_clamp((i32)q, 0, 32767);
}

PBRT_INLINE Float clb_quantize_bound(Float c, Float mn, Float mx) {
    if (mn == mx) return PBRT_F(0.0);
    return PBRT_F(65535.0) * cf_clamp((c - mn) / (mx - mn), PBRT_F(0.0), PBRT_F(1.0));
}

static PbrtCompactLightBounds clb_make(const PbrtLightBounds *lb, Bounds3f allb) {
    PbrtCompactLightBounds cb = {};
    cb.w = pbrt_oct_vec_encode(v3_norm(lb->w));
    cb.phi = lb->phi;
    cb.q_cos_theta_o = clb_quantize_cos(lb->cos_theta_o);
    cb.q_cos_theta_e = clb_quantize_cos(lb->cos_theta_e);
    cb.two_sided = lb->two_sided ? 1u : 0u;
    const Float lo[3] = { lb->bounds.pmin.x, lb->bounds.pmin.y, lb->bounds.pmin.z };
    const Float hi[3] = { lb->bounds.pmax.x, lb->bounds.pmax.y, lb->bounds.pmax.z };
    const Float alo[3] = { allb.pmin.x, allb.pmin.y, allb.pmin.z };
    const Float ahi[3] = { allb.pmax.x, allb.pmax.y, allb.pmax.z };
    for (i32 c = 0; c < 3; ++c) {
        cb.qb[0][c] = (u16)i32_clamp((i32)cf_floor(clb_quantize_bound(lo[c], alo[c], ahi[c])), 0, 65535);
        cb.qb[1][c] = (u16)i32_clamp((i32)cf_ceil(clb_quantize_bound(hi[c], alo[c], ahi[c])), 0, 65535);
    }
    return cb;
}

PBRT_INLINE Float clb_decode_cos(u32 q) {
    return (Float)(2.f * ((float)q / 32767.f) - 1.f);
}

/* v4 decodes both endpoints in world space, then averages. A center in
 * half-grid units is not equivalent after Float rounding at large offsets. */
PBRT_INLINE Bounds3f clb_bounds(const PbrtCompactLightBounds *cb, Bounds3f allb) {
    return (Bounds3f){
        { cf_lerp((Float)decode_bound_coord(cb->qb[0][0]), allb.pmin.x, allb.pmax.x),
          cf_lerp((Float)decode_bound_coord(cb->qb[0][1]), allb.pmin.y, allb.pmax.y),
          cf_lerp((Float)decode_bound_coord(cb->qb[0][2]), allb.pmin.z, allb.pmax.z) },
        { cf_lerp((Float)decode_bound_coord(cb->qb[1][0]), allb.pmin.x, allb.pmax.x),
          cf_lerp((Float)decode_bound_coord(cb->qb[1][1]), allb.pmin.y, allb.pmax.y),
          cf_lerp((Float)decode_bound_coord(cb->qb[1][2]), allb.pmin.z, allb.pmax.z) }
    };
}

typedef Float LightPair __attribute__((ext_vector_type(2)));
typedef struct LightSiblingPair {
    LightPair cx, cy, cz, rad2, radius;
    LightPair wx, wy, wz;
    LightPair cos_o, sin_o, cos_e, phi;
    LightPair two_sided;
} LightSiblingPair;

static void clb_prepare_siblings(PbrtLightSampler *ls, i32 n_pairs) {
    if (!n_pairs) return;
    ls->siblings = sys_alloc_aligned((usize)n_pairs * sizeof(LightSiblingPair), 64);
    u32 idx = 0;
    for (i32 i = 0; i < ls->n_nodes; ++i) {
        PbrtLightBVHNode *node = &ls->nodes[i];
        if (node->is_leaf) continue;
        node->sibling_index = idx;
        LightSiblingPair *s = &ls->siblings[idx++];
        for (i32 k = 0; k < 2; ++k) {
            const PbrtCompactLightBounds *b =
                &ls->nodes[k ? (i32)node->child_or_light_index : i + 1].light_bounds;
            Bounds3f bounds = clb_bounds(b, ls->all_light_bounds);
            Vec3f center;
            Float r;
            bounds3f_bounding_sphere(bounds, &center, &r);
            s->cx[k] = center.x;
            s->cy[k] = center.y;
            s->cz[k] = center.z;
            /* BoundSubtendedDirections and the distance clamp use different
             * radii once the center has been rounded to Float. */
            s->rad2[k] = r * r;
            s->radius[k] = v3_len(bounds3f_diagonal(bounds)) * PBRT_F(0.5);
            Vec3f w = pbrt_oct_vec_decode(b->w);
            s->wx[k] = w.x;
            s->wy[k] = w.y;
            s->wz[k] = w.z;
            s->cos_o[k] = clb_decode_cos(b->q_cos_theta_o);
            s->cos_e[k] = clb_decode_cos(b->q_cos_theta_e);
            s->phi[k] = b->phi;
            s->two_sided[k] = b->two_sided;
        }
        LightPair sin2 = PBRT_F(1.0) - s->cos_o * s->cos_o;
        s->sin_o = __builtin_elementwise_sqrt(__builtin_elementwise_maxnum(sin2, (LightPair)0));
    }
}

/* Shared by Sample and PMF, including emission cone, subtended angle,
 * two-sided emission, inside-sphere and receiving-normal tests. */
PBRT_INLINE LightPair clb_importance2(const LightSiblingPair *s, Vec3f p,
                                      Vec3f n, bool has_normal) {
    LightPair x = p.x - s->cx, y = p.y - s->cy, z = p.z - s->cz;
    LightPair d2 = x*x + y*y + z*z;
    LightPair safe = d2 > PBRT_F(0.0) ? d2 : (LightPair)PBRT_F(1.0);
    LightPair dist = __builtin_elementwise_sqrt(safe);
    x /= dist;
    y /= dist;
    z /= dist;
    LightPair cw = s->wx*x + s->wy*y + s->wz*z;
    cw = s->two_sided > 0 ? __builtin_elementwise_abs(cw) : cw;
    LightPair zero = 0, one = 1;
    LightPair sin2 = s->rad2 / safe;
    LightPair sw2 = one - cw*cw;
    Float4 sq = { sw2[0], sw2[1], PBRT_F(1.0) - sin2[0], PBRT_F(1.0) - sin2[1] };
    Float4 rt = __builtin_elementwise_sqrt(__builtin_elementwise_maxnum(sq, (Float4)0));
    LightPair sw = rt.xy;
    LightPair cb = d2 < s->rad2 ? -one : rt.zw;
    LightPair sb = __builtin_elementwise_sqrt(__builtin_elementwise_maxnum(one - cb*cb, zero));
    LightPair cx = cw > s->cos_o ? one : cw * s->cos_o + sw * s->sin_o;
    LightPair sx = cw > s->cos_o ? zero : sw * s->cos_o - cw * s->sin_o;
    LightPair cp = cx > cb ? one : cx * cb + sx * sb;
    LightPair cpi = one;
    if (has_normal) {
        // Receiver normals use the compensated dot product, unlike vector axes.
        LightPair ci = {v3_abs_dot_normal(vec3(x[0], y[0], z[0]), n),
                        v3_abs_dot_normal(vec3(x[1], y[1], z[1]), n)};
        LightPair si = __builtin_elementwise_sqrt(__builtin_elementwise_maxnum(one - ci*ci, zero));
        cpi = ci > cb ? one : ci * cb + si * sb;
    }
    LightPair num = ((s->phi > zero) & (cp > s->cos_e) & (cp > zero)) ? s->phi * cp : zero;
    LightPair denom = __builtin_elementwise_maxnum(d2, s->radius);
    // Only the singular zero-extent, coincident case lacks a direction.
    denom = denom > zero ? denom : (LightPair)PBRT_F(1e-12);
    LightPair quotient = __builtin_elementwise_minnum(num / denom, (LightPair)PBRT_FLOAT_MAX);
    LightPair imp = quotient * cpi;
    return imp > zero ? imp : zero;
}

PBRT_INLINE Float clb_importance(const PbrtCompactLightBounds *cb, Vec3f p, Vec3f n, Bounds3f allb) {
    Bounds3f b = clb_bounds(cb, allb);
    Float cos_o = clb_decode_cos(cb->q_cos_theta_o);
    Float cos_e = clb_decode_cos(cb->q_cos_theta_e);
    Vec3f w = pbrt_oct_vec_decode(cb->w);
    return eval_light_bounds_importance(b, w, cb->phi, cos_o, cos_e, cb->two_sided != 0, p, n);
}

/* ============================================================================
 * 5. Portal Helper Functions (Exact pbrt-v4)
 * ============================================================================ */

// For a unit w this avoids cancellation in (1 - x²)(1 - y²) / z.
static Float portal_jacobian(Vec3f w) {
    Float xy = w.x * w.y;
    return (PBRT_PI * PBRT_PI) * (w.z + xy * xy / w.z);
}

static bool portal_image_from_render(const PbrtLight *l, Vec3f w_render,
                                     Vec2f *out_uv, Float *out_duv_dw) {
    Vec3f w = frame_to_local(l->portal_frame, w_render);
    if (w.z <= PBRT_F(0.0)) return false;
    if (out_duv_dw)
        *out_duv_dw = portal_jacobian(w);
    Float alpha = cf_atan2(w.x, w.z);
    Float beta  = cf_atan2(w.y, w.z);
    if (out_uv) {
        *out_uv = vec2(cf_clamp((alpha + PBRT_PI_OVER_2) / PBRT_PI, PBRT_F(0.0), PBRT_F(1.0)),
                       cf_clamp((beta + PBRT_PI_OVER_2) / PBRT_PI, PBRT_F(0.0), PBRT_F(1.0)));
    }
    return true;
}

static Vec3f portal_render_from_image(const PbrtLight *l, Vec2f uv, Float *out_duv_dw) {
    Float alpha = -PBRT_PI_OVER_2 + uv.x * PBRT_PI;
    Float beta  = -PBRT_PI_OVER_2 + uv.y * PBRT_PI;
    // The FP32 half-pi constant rounds above the pole, FP64 just below.
    Float end = sizeof(Float) == 4 ? pbrt_next_float_down(PBRT_PI_OVER_2) : PBRT_PI_OVER_2;
    Float x = cf_tan(cf_clamp(alpha, -end, end)), y = cf_tan(cf_clamp(beta, -end, end));
    Vec3f w = v3_norm(vec3(x, y, PBRT_F(1.0)));
    if (out_duv_dw)
        *out_duv_dw = (w.z > PBRT_F(0.0)) ? portal_jacobian(w) : PBRT_F(0.0);
    return frame_from_local(l->portal_frame, w);
}

/* TwoSum for p + (-o), component by component. Preserve the residual when
 * a distant disk makes two distinct portal corners round to the same offset. */
static Vec3f portal_offset_cross(Ray ray, Vec3f p) {
    Vec3f offset = v3_sub(p, ray.o), delta = v3_sub(offset, p);
    Vec3f residual = v3_add(v3_sub(p, v3_sub(offset, delta)), v3_sub(v3_neg(ray.o), delta));
    Vec3f w = v3_neg(ray.d);
    return v3_add(v3_cross(w, offset), v3_cross(w, residual));
}

/* Test both pairs of edges without dividing by the grazing direction.
 * The emission disk can be inside the portal, so a negative t is valid. */
static bool portal_contains_emission_line(const PbrtLight *l, Ray ray) {
    Vec3f d = frame_to_local(l->portal_frame, v3_neg(ray.d));
    if (!(d.z > 0)) return false;
    Vec3f a = frame_to_local(l->portal_frame, v3_sub(l->portal[0], ray.o));
    Vec3f b = frame_to_local(l->portal_frame, v3_sub(l->portal[2], ray.o));
    Float width = cf_min(cf_fabs(a.x - b.x), cf_fabs(a.y - b.y));
    Float extent = v3_max_comp(v3_abs(a)) + v3_max_comp(v3_abs(b));
    if (width <= cf_sqrt(pbrt_gamma(8)) * extent) {
        /* Form the edge determinants before projection loses precision. */
        Vec3f ca = portal_offset_cross(ray, l->portal[0]);
        Vec3f cb = portal_offset_cross(ray, l->portal[2]);
        for (i32 i = 0; i < 2; ++i) {
            Vec3f axis = i == 0 ? l->portal_frame.x : l->portal_frame.y;
            Vec3f n = v3_cross(axis, l->portal_frame.z);
            Float v0 = v3_dot(ca, n), v1 = v3_dot(cb, n);
            if (!((v0 <= 0 && v1 >= 0) || (v1 <= 0 && v0 >= 0))) return false;
        }
        return true;
    }
    for (i32 i = 0; i < 2; ++i) {
        Float v0 = pbrt_diff_of_products(v3_comp(d, i), a.z, v3_comp(a, i), d.z);
        Float v1 = pbrt_diff_of_products(v3_comp(d, i), b.z, v3_comp(b, i), d.z);
        if (!((v0 <= 0 && v1 >= 0) || (v1 <= 0 && v0 >= 0))) return false;
    }
    return true;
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

/* A sampled direction must project back into the window and the same texel.
   PDF_Li uses wi directly, while Le and PDF_Le normalize their ray. */
static bool portal_near_edge(Float p, Float lo, Float hi, i32 n, Float error) {
    Float t = p * n, f = t - cf_floor(t);
    return cf_min(p - lo, hi - p) <= error || cf_min(f, 1 - f) <= error * n;
}

static i32 portal_miss(Float p, Float a, Float b, Float lo, Float hi, i32 n) {
    Float cell = cf_min(cf_floor(p * n), n - 1);
    Float q = cf_min(a, b), r = cf_max(a, b);
    if (q < lo || q * n < cell) return -1;
    if (r > hi || (cell < n - 1 && r * n >= cell + 1)) return 1;
    return 0;
}

static Float portal_retry(Float p, Float a, Float b, Float lo, Float hi, i32 n,
                          i32 miss, Float pole, i32 k) {
    Float cell = cf_min(cf_floor(p * n), n - 1);
    Float center = PBRT_F(0.5) * (cf_max(lo, cell / n) + cf_min(hi, (cell + 1) / n));
    // The midpoint of a one-ULP overlap can round into the adjacent texel.
    while (center > p && cf_floor(center * n) > cell) center = pbrt_next_float_down(center);
    while (center < p && cf_floor(center * n) < cell) center = pbrt_next_float_up(center);
    // At a pole, rounding the dominant component of a rotated direction can
    // erase the other coordinate. Move inward only after a failed projection.
    if (p < pole && p < center) return cf_min(center, pole);
    if (p > 1 - pole && p > center) return cf_max(center, 1 - pole);
    if (!miss) return p;
    if (k == 6) {
        Float mid = PBRT_F(0.5) * (lo + hi);
        return cf_floor(mid * n) == cell ? mid : center;
    }
    if (k >= 7) {
        Float neighbor = k == 7 ? lo : hi;
        if (cf_floor(neighbor * n) != cell)
            neighbor = k == 7 ? pbrt_next_float_down(center) : pbrt_next_float_up(center);
        return neighbor >= lo && neighbor <= hi && cf_floor(neighbor * n) == cell ? neighbor : center;
    }
    Float q = miss < 0 ? cf_min(a, b) : cf_max(a, b);
    Float corrected = p + (p - q);
    return miss < 0 ? cf_min(center, pbrt_next_float_up(corrected))
                    : cf_max(center, pbrt_next_float_down(corrected));
}

static bool portal_reproject(const PbrtLight *l, Bounds2f b, Vec2f *uv, Vec3f *wi,
                             Float *jac, bool emitted) {
    const i32 nx = l->image.width, ny = l->image.height;
    Float error = pbrt_gamma(8) + cf_fabs(v3_dot(l->portal_frame.x, l->portal_frame.y));
    Float z = v3_dot(l->portal_frame.z, *wi);
    if (z > 0 && !portal_near_edge(uv->x, b.pmin.x, b.pmax.x, nx, error / z) &&
                 !portal_near_edge(uv->y, b.pmin.y, b.pmax.y, ny, error / z))
        return true;

    // After six residual steps, try the midpoint and both ends of a narrow
    // overlap, without changing the selected texel or its probability.
    for (i32 k = 0; k <= 9; ++k) {
        Vec2f a = *uv, r = *uv;
        Float direct_jac = 0, ray_jac = 0;
        bool valid = portal_image_from_render(l, *wi, &a, &direct_jac);
        Float len = v3_len(*wi);
        if (len == 1) {
            r = a;
            ray_jac = direct_jac;
        } else
            valid &= portal_image_from_render(l, v3_div(*wi, len), &r, &ray_jac);
        i32 mx = portal_miss(uv->x, a.x, r.x, b.pmin.x, b.pmax.x, nx);
        i32 my = portal_miss(uv->y, a.y, r.y, b.pmin.y, b.pmax.y, ny);
        if (valid && !mx && !my) {
            if (k) *jac = emitted ? ray_jac : direct_jac;
            return true;
        }
        if (k == 9) break;
        Float px = valid && !my ? 0 : error * ny;
        Float py = valid && !mx ? 0 : error * nx;
        Vec2f next = vec2(portal_retry(uv->x, a.x, r.x, b.pmin.x, b.pmax.x, nx, mx, px, k),
                          portal_retry(uv->y, a.y, r.y, b.pmin.y, b.pmax.y, ny, my, py, k));
        if (next.x == uv->x && next.y == uv->y) {
            if (k < 6) k = 5;
            continue;
        }
        *uv = next;
        *wi = portal_render_from_image(l, *uv, jac);
    }
    return false;
}


static Float portal_area(const PbrtLight *l) {
    return v3_len(v3_sub(l->portal[1], l->portal[0])) *
           v3_len(v3_sub(l->portal[3], l->portal[0]));
}

/* ============================================================================
 * 6. Light Constructors & Destructor
 * ============================================================================ */

void pbrt_light_init_point(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                           Float scale, i32 medium_id) {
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
                             Float scale) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_DISTANT;
    l->type = PBRT_LTYPE_DELTA_DIRECTION;
    l->render_from_light = render_from_light;
    l->spec = L;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = PBRT_F(1.0);
    l->alpha_tex_id = -1;
}

void pbrt_light_init_spot(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                          Float scale, Float total_width_deg, Float falloff_start_deg, i32 medium_id) {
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
    l->cos_total_width = cf_cos(pbrt_radians(total_width_deg));
    l->cos_falloff_start = cf_cos(pbrt_radians(falloff_start_deg));
    l->alpha_tex_id = -1;
}

PBRT_INLINE Float projection_jacobian(const PbrtLight *l, i32 x, i32 y) {
    // The reference forms these raster fractions in float, even in FP64.
    Vec2f uv = vec2((x + 0.5f) / l->image.width, (y + 0.5f) / l->image.height);
    Vec2f ps = bounds2f_lerp(l->proj_screen_bounds, uv);
    Vec3f wl = v3_norm(xf_point(&l->proj_light_from_screen, vec3(ps.x, ps.y, 0)));
    return wl.z * wl.z * wl.z;
}

Float pbrt_light_projection_power(const PbrtLight *l) {
    const CImage *img = &l->image;
    Float sum = 0;
    for (i32 y = 0; y < img->height; ++y) {
        for (i32 x = 0; x < img->width; ++x) {
            usize p = (usize)y * img->width + x;
            Float dwdA = projection_jacobian(l, x, y);
            if (img->n_channels < 3) sum += light_image_channel(img, p, 0) * dwdA;
            else for (i32 c = 0; c < 3; ++c)
                sum += light_image_channel(img, p, c) * l->image_cs->xyz_from_rgb.m[1][c] * dwdA;
        }
    }
    return l->proj_area * sum / (Float)((usize)img->width * img->height);
}

bool pbrt_light_init_projection(PbrtLight *l, Transform render_from_light,
                                CImage image, bool owns_image, const RGBColorSpace *cs,
                                Float scale, Float fov_deg, i32 medium_id) {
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

    Float aspect = (Float)image.width / (Float)image.height;
    if (aspect > PBRT_F(1.0))
        l->proj_screen_bounds = (Bounds2f){ { -aspect, -PBRT_F(1.0) }, { aspect, PBRT_F(1.0) } };
    else
        l->proj_screen_bounds = (Bounds2f){ { -PBRT_F(1.0), -PBRT_F(1.0) / aspect }, { PBRT_F(1.0), PBRT_F(1.0) / aspect } };
    l->proj_screen_from_light = xf_perspective(fov_deg, l->proj_hither, 1e30f);
    l->proj_light_from_screen = xf_invert(l->proj_screen_from_light);
    Float opposite = cf_tan(pbrt_radians(fov_deg) * PBRT_F(0.5));
    l->proj_area = PBRT_F(4.0) * (opposite * opposite) * (aspect > PBRT_F(1.0) ? aspect : (PBRT_F(1.0) / aspect));

    i32 w = image.width, h = image.height;
    Float *d = (Float *)sys_alloc((usize)w * (usize)h * sizeof(Float));
    for (i32 y = 0; y < h; ++y) {
        for (i32 x = 0; x < w; ++x) {
            Float dwdA = projection_jacobian(l, x, y);
            d[(usize)y * (usize)w + (usize)x] = cimg_pixel_avg(&l->image, x, y) * dwdA;
        }
    }
    pbrt_pc2d_init(&l->distrib, d, w, h, l->proj_screen_bounds);
    l->has_distrib = true;
    sys_free(d);
    return true;
}

bool pbrt_light_init_goniometric(PbrtLight *l, Transform render_from_light, PbrtSpecParam I,
                                 Float scale, CImage image, bool owns_image, i32 medium_id) {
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
    Float *d = (Float *)sys_alloc((usize)w * (usize)h * sizeof(Float));
    for (i32 y = 0; y < h; ++y)
        for (i32 x = 0; x < w; ++x)
            d[(usize)y * (usize)w + (usize)x] = cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP));
    pbrt_pc2d_init(&l->distrib, d, w, h, (Bounds2f){ { PBRT_F(0.0), PBRT_F(0.0) }, { PBRT_F(1.0), PBRT_F(1.0) } });
    l->has_distrib = true;
    sys_free(d);
    return true;
}

void pbrt_light_init_uniform_infinite(PbrtLight *l, Transform render_from_light,
                                      PbrtSpecParam L, Float scale) {
    memset(l, 0, sizeof(*l));
    l->kind = PBRT_LIGHT_UNIFORM_INFINITE;
    l->type = PBRT_LTYPE_INFINITE;
    l->render_from_light = render_from_light;
    l->spec = L;
    pbrt_spec_param_bake(&l->spec);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = PBRT_F(1.0);
    l->alpha_tex_id = -1;
}

bool pbrt_light_init_image_infinite(PbrtLight *l, Transform render_from_light,
                                    CImage image, bool owns_image, const RGBColorSpace *cs,
                                    Float scale) {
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
    l->scene_radius = PBRT_F(1.0);
    l->alpha_tex_id = -1;

    i32 w = image.width, h = image.height;
    usize npix = (usize)w * (usize)h;
    Float *d = (Float *)sys_alloc(npix * sizeof(Float));
    f64 sum = 0.0;
    for (i32 y = 0; y < h; ++y) {
        for (i32 x = 0; x < w; ++x) {
            Float v = cimg_pixel_avg(&l->image, x, y);
            d[(usize)y * (usize)w + (usize)x] = v;
            sum += (f64)v;
        }
    }
    Bounds2f dom = { { PBRT_F(0.0), PBRT_F(0.0) }, { PBRT_F(1.0), PBRT_F(1.0) } };
    pbrt_pc2d_init(&l->distrib, d, w, h, dom);
    l->has_distrib = true;

    /* CRITICAL pbrt-v4/ll parity fix: compensated distribution max(0, L(u,v) - avg_L) */
    Float avg = (Float)(sum / (f64)npix);
    bool any_pos = false;
    for (usize i = 0; i < npix; ++i) {
        Float cv = d[i] - avg;
        if (cv > PBRT_F(0.0)) {
            d[i] = cv;
            any_pos = true;
        } else {
            d[i] = PBRT_F(0.0);
        }
    }
    if (!any_pos) {
        for (usize i = 0; i < npix; ++i) d[i] = PBRT_F(1.0);
    }
    pbrt_pc2d_init(&l->compensated_distrib, d, w, h, dom);
    l->has_comp_distrib = true;
    sys_free(d);
    return true;
}

typedef struct PortalResampleCtx {
    PbrtLight    *l;
    const CImage *eq_img;
    Float          *dist_vals;
    i32           w, h;
} PortalResampleCtx;

static void portal_resample_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    PortalResampleCtx *c = (PortalResampleCtx *)raw;
    PbrtLight *l = c->l;
    const CImage *eq = c->eq_img;
    i32 w = c->w, h = c->h;
    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        Float v = (y + 0.5f) / h;
        for (i32 x = 0; x < w; ++x) {
            Float u = (x + 0.5f) / w;
            Float duv_dw = PBRT_F(0.0);
            Vec3f wr = portal_render_from_image(l, vec2(u, v), &duv_dw);
            Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, wr));
            Vec2f uv_eq = pbrt_equal_area_sphere_to_square(wl);
            Vec3f rgb = cimg_bilerp_rgb(eq, uv_eq, CIMG_WRAP_OCTAHEDRAL);
            usize p_idx = (usize)y * (usize)w + (usize)x;
            f32 *dst = l->image.pixels_f32 + p_idx * 3;
            dst[0] = (f32)rgb.x;
            dst[1] = (f32)rgb.y;
            dst[2] = (f32)rgb.z;
            c->dist_vals[p_idx] = pbrt_light_image_average(&l->image, p_idx) * duv_dw;
        }
    }
}

bool pbrt_light_init_portal_infinite(PbrtLight *l, Transform render_from_light,
                                     const CImage *equal_area_image, const RGBColorSpace *cs,
                                     Float scale, const Vec3f portal[4]) {
    memset(l, 0, sizeof(*l));
    if (!equal_area_image || equal_area_image->width <= 0 || equal_area_image->height <= 0 || !portal)
        return false;

    l->kind = PBRT_LIGHT_PORTAL_IMAGE_INFINITE;
    l->type = PBRT_LTYPE_INFINITE;
    l->render_from_light = render_from_light;
    l->image_cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    l->scale = scale;
    l->medium_id = -1;
    l->scene_radius = PBRT_F(1.0);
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

    Float *d = (Float *)sys_alloc((usize)w * (usize)h * sizeof(Float));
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
                                  const RGBColorSpace *image_cs, Float scale,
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
    Float r;
    bounds3f_bounding_sphere(scene_bounds, &c, &r);
    if (!(r > PBRT_F(0.0)) || !cf_isfinite(r)) {
        c = vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
        r = PBRT_F(1.0);
    }
    l->scene_center = c;
    l->scene_radius = r;
}

static bool area_alpha_masked(const PbrtLight *l, Vec3f p, Vec2f uv,
                              PbrtLightAlphaFn alpha_fn, void *alpha_ctx) {
    if (l->alpha_tex_id < 0 || !alpha_fn) return false;
    Float a = alpha_fn(alpha_ctx, l->alpha_tex_id, uv, l->shape.face_index);
    if (a >= PBRT_F(1.0)) return false;
    if (a <= PBRT_F(0.0)) return true;
    /* Canonicalize -0.0f before hashing */
    Vec3f pc = { p.x + PBRT_F(0.0), p.y + PBRT_F(0.0), p.z + PBRT_F(0.0) };
    u64 h = pbrt_murmur_hash64a(&pc, sizeof(pc), 0);
    Float u = cf_min((Float)(h >> 40) * PBRT_F(0x1p-24), PBRT_ONE_MINUS_EPS);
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
    rgb = v3_max(rgb, vec3_splat(PBRT_F(0.0)));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

static SampledSpectrum gonio_eval_i(const PbrtLight *l, Vec3f w, const SampledWavelengths *swl) {
    Vec2f uv = pbrt_equal_area_sphere_to_square(w);
    Float v = cf_max(PBRT_F(0.0), cimg_lookup_nearest_ch0(&l->image, uv, CIMG_WRAP_OCTAHEDRAL));
    return spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl) * spec_splat(v);
}

static SampledSpectrum spot_eval_i(const PbrtLight *l, Vec3f w, const SampledWavelengths *swl) {
    Float falloff = pbrt_smoothstep(w.z, l->cos_total_width, l->cos_falloff_start);
    if (falloff <= PBRT_F(0.0)) return spec_zero();
    return spec_splat(falloff * l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
}

static SampledSpectrum image_inf_le(const PbrtLight *l, Vec2f uv, const SampledWavelengths *swl) {
    Vec3f rgb = cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_OCTAHEDRAL);
    rgb = v3_max(rgb, vec3_splat(PBRT_F(0.0)));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

static SampledSpectrum image_inf_sample_le(const PbrtLight *l, Vec2f uv, Point2i cell,
                                           const SampledWavelengths *swl) {
    const CImage *im = &l->image;
    /* Inversion can round onto the next texel or an octahedral seam. */
    if (PBRT_UNLIKELY(!im->pixels_f32 || im->n_channels < 3 ||
                      (i32)cf_floor(uv.x * im->width) != cell.x ||
                      (i32)cf_floor(uv.y * im->height) != cell.y))
        return image_inf_le(l, uv, swl);
    const f32 *p = im->pixels_f32 + ((usize)cell.y * im->width + cell.x) * im->n_channels;
    Vec3f rgb = v3_max(vec3(p[0], p[1], p[2]), vec3_splat(PBRT_F(0.0)));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

static SampledSpectrum portal_image_lookup(const PbrtLight *l, Vec2f uv, const SampledWavelengths *swl) {
    Vec3f rgb = cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_CLAMP);
    rgb = v3_max(rgb, vec3_splat(PBRT_F(0.0)));
    return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
}

SampledSpectrum pbrt_light_le(const PbrtLight *l, Ray ray, const SampledWavelengths *swl) {
    if (!l) return spec_zero();
    switch (l->kind) {
    case PBRT_LIGHT_UNIFORM_INFINITE:
        return spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);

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
    if (!l->two_sided && v3_dot_normal(w, n) < PBRT_F(0.0))
        return spec_zero();
    if (area_alpha_masked(l, p, uv, alpha_fn, alpha_ctx))
        return spec_zero();
    if (l->has_image) {
        Vec2f uv_flip = vec2(uv.x, PBRT_F(1.0) - uv.y);
        Vec3f rgb = cimg_bilerp_rgb(&l->image, uv_flip, CIMG_WRAP_CLAMP);
        rgb = v3_max(rgb, vec3_splat(PBRT_F(0.0)));
        return spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
    }
    return spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
}

/* CPU v4 rounds wi * (2 * sceneRadius) before adding the reference. */
PBRT_INLINE Vec3f infinite_light_point(Vec3f ref, Vec3f wi, Float scene_radius) {
    Float r2 = PBRT_F(2.0) * scene_radius;
    return v3_add(ref, v3_scale(wi, r2));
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
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f d = v3_sub(p, ctx.p);
        Float d2 = v3_len_sq(d);
        if (d2 == PBRT_F(0.0)) return out;
        out.wi = v3_div(d, cf_sqrt(d2));
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl) / spec_splat(d2);
        out.pdf = PBRT_F(1.0);
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DISTANT: {
        Vec3f wi = v3_norm(xf_vec(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))));
        out.wi = wi;
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
        out.pdf = PBRT_F(1.0);
        out.p_light = infinite_light_point(ctx.p, wi, l->scene_radius);
        out.medium_id = -1;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_SPOT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f d = v3_sub(p, ctx.p);
        Float d2 = v3_len_sq(d);
        if (d2 == PBRT_F(0.0)) return out;
        Vec3f wi = v3_div(d, cf_sqrt(d2));
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, v3_neg(wi)));
        SampledSpectrum Li = spot_eval_i(l, wl, swl) / spec_splat(d2);
        if (spec_is_zero(Li)) return out;
        out.L = Li;
        out.wi = wi;
        out.pdf = PBRT_F(1.0);
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PROJECTION: {
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f d = v3_sub(p, ctx.p);
        Float d2 = v3_len_sq(d);
        if (d2 == PBRT_F(0.0)) return out;
        Vec3f wi = v3_div(d, cf_sqrt(d2));
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, v3_neg(wi)));
        SampledSpectrum Li = proj_eval_i(l, wl, swl) / spec_splat(d2);
        if (spec_is_zero(Li)) return out;
        out.L = Li;
        out.wi = wi;
        out.pdf = PBRT_F(1.0);
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f d = v3_sub(p, ctx.p);
        Float d2 = v3_len_sq(d);
        if (d2 == PBRT_F(0.0)) return out;
        Vec3f wi = v3_div(d, cf_sqrt(d2));
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, v3_neg(wi)));
        SampledSpectrum Li = gonio_eval_i(l, wl, swl) / spec_splat(d2);
        out.L = Li;
        out.wi = wi;
        out.pdf = PBRT_F(1.0);
        out.p_light = p;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_UNIFORM_INFINITE: {
        if (allow_incomplete_pdf)
            return out;
        Vec3f wi = pbrt_sample_uniform_sphere(u);
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
        out.wi = wi;
        out.pdf = pbrt_uniform_sphere_pdf();
        out.p_light = infinite_light_point(ctx.p, wi, l->scene_radius);
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_IMAGE_INFINITE: {
        const PiecewiseConstant2D *dist = allow_incomplete_pdf ? &l->compensated_distrib : &l->distrib;
        Float map_pdf = PBRT_F(0.0);
        Point2i cell;
        Vec2f uv = pbrt_pc2d_sample(dist, u, &map_pdf, &cell);
        if (!(map_pdf > PBRT_F(0.0))) return out;
        Vec3f wl = pbrt_equal_area_square_to_sphere(uv);
        Vec3f wi = xf_vec(&l->render_from_light, wl);
        out.L = image_inf_sample_le(l, uv, cell, swl);
        out.wi = wi;
        out.pdf = map_pdf / (PBRT_F(4.0) * PBRT_PI);
        out.p_light = infinite_light_point(ctx.p, wi, l->scene_radius);
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        Bounds2f b;
        if (!portal_image_bounds(l, ctx.p, &b))
            return out;
        Vec2f uv;
        Float map_pdf = PBRT_F(0.0);
        if (!pbrt_wpc2d_sample(&l->portal_distrib, u, b, &uv, &map_pdf))
            return out;
        Float duv_dw = PBRT_F(0.0);
        Vec3f wi = portal_render_from_image(l, uv, &duv_dw);
        if (!portal_reproject(l, b, &uv, &wi, &duv_dw, false)) return out;
        if (!(duv_dw > PBRT_F(0.0))) return out;
        Float pdf = map_pdf / duv_dw;
        if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) return out;
        out.L = portal_image_lookup(l, uv, swl);
        out.wi = wi;
        out.pdf = pdf;
        out.p_light = infinite_light_point(ctx.p, wi, l->scene_radius);
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        LShapeSample ss = lshape_sample_from_ctx(&l->shape, ctx, u);
        if (!ss.valid || !(ss.pdf > PBRT_F(0.0)))
            return out;
        Vec3f d = v3_sub(ss.p, ctx.p);
        Float d2 = v3_len_sq(d);
        if (d2 == PBRT_F(0.0)) return out;
        if (area_alpha_masked(l, ss.p, ss.uv, alpha_fn, alpha_ctx))
            return out;
        Vec3f wi = v3_div(d, cf_sqrt(d2));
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

static Float portal_direction_pdf(const PbrtLight *l, Vec3f ref, Vec3f wi) {
    Float duv_dw;
    Vec2f uv;
    Bounds2f b;
    // PDF_Li receives a unit direction. Renormalizing it perturbs the
    // projected Jacobian, especially near the edge of the portal.
    if (!portal_image_from_render(l, wi, &uv, &duv_dw) || !(duv_dw > PBRT_F(0.0)) ||
        !portal_image_bounds(l, ref, &b))
        return PBRT_F(0.0);
    return pbrt_wpc2d_pdf(&l->portal_distrib, uv, b) / duv_dw;
}

Float pbrt_light_infinite_origin_pdf(const PbrtLight *l, Vec3f origin, Vec3f wi) {
    /* All infinite lights emit from the full map. The emitted ray points
     * into the scene, opposite to the direction towards the light. */
    if (l && l->type == PBRT_LTYPE_INFINITE) {
        Float pdf_dir;
        pbrt_light_pdf_le_inf(l, ray_make(vec3(0, 0, 0), v3_neg(wi), 0, -1), nullptr, &pdf_dir);
        return pdf_dir;
    }
    return pbrt_light_pdf_li(l, pbrt_light_ctx_point(origin, PBRT_F(0.0)), wi, false);
}

Float pbrt_light_pdf_li(const PbrtLight *l, PbrtLightSampleCtx ctx, Vec3f wi,
                      bool allow_incomplete_pdf) {
    if (!l) return PBRT_F(0.0);
    switch (l->kind) {
    case PBRT_LIGHT_POINT:
    case PBRT_LIGHT_DISTANT:
    case PBRT_LIGHT_SPOT:
    case PBRT_LIGHT_PROJECTION:
    case PBRT_LIGHT_GONIOMETRIC:
        return PBRT_F(0.0);

    case PBRT_LIGHT_UNIFORM_INFINITE:
        return allow_incomplete_pdf ? PBRT_F(0.0) : pbrt_uniform_sphere_pdf();

    case PBRT_LIGHT_IMAGE_INFINITE: {
        /* v4 queries the PDF with the transformed direction. Renormalizing
         * here can move a texel lookup across a boundary. */
        Vec3f wl = xf_inv_vec(&l->render_from_light, wi);
        Vec2f uv = pbrt_equal_area_sphere_to_square(wl);
        const PiecewiseConstant2D *dist = allow_incomplete_pdf ? &l->compensated_distrib : &l->distrib;
        return pbrt_pc2d_pdf(dist, uv) / (PBRT_F(4.0) * PBRT_PI);
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE:
        return portal_direction_pdf(l, ctx.p, wi);

    case PBRT_LIGHT_DIFFUSE_AREA:
        return lshape_pdf_from_ctx(&l->shape, ctx, wi);
    }
    return PBRT_F(0.0);
}

PbrtLightLeSample pbrt_light_sample_le(const PbrtLight *l, Vec2f u1, Vec2f u2,
                                       const SampledWavelengths *swl, Float time,
                                       PbrtLightAlphaFn alpha_fn, void *alpha_ctx) {
    PbrtLightLeSample out = {};
    if (!l) return out;

    switch (l->kind) {
    case PBRT_LIGHT_POINT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f w = pbrt_sample_uniform_sphere(u1);
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
        out.ray = ray_make(p, w, time, l->medium_id);
        out.p_light = p;
        out.pdf_pos = PBRT_F(1.0);
        out.pdf_dir = pbrt_uniform_sphere_pdf();
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_DISTANT: {
        Vec3f w = v3_norm(xf_vec(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))));
        Frame wf = frame_from_z(w);
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u1);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, PBRT_F(0.0))), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(w, l->scene_radius));
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
        out.ray = ray_make(ro, v3_neg(w), time, -1);
        out.p_light = ro;
        out.pdf_pos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
        out.pdf_dir = PBRT_F(1.0);
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_SPOT: {
        Float p_sec[2] = { PBRT_F(1.0) - l->cos_falloff_start, (l->cos_falloff_start - l->cos_total_width) * PBRT_F(0.5) };
        Float sec_pdf = PBRT_F(0.0);
        i32 sec = pbrt_sample_discrete(p_sec, 2, u2.x, &sec_pdf, nullptr);
        if (sec < 0 || sec_pdf <= PBRT_F(0.0)) return out;

        Vec3f wl;
        Float pdf_dir = PBRT_F(0.0);
        if (sec == 0) {
            wl = pbrt_sample_uniform_cone(u1, l->cos_falloff_start);
            pdf_dir = pbrt_uniform_cone_pdf(l->cos_falloff_start) * sec_pdf;
        } else {
            Float ct = pbrt_sample_smoothstep(u1.x, l->cos_total_width, l->cos_falloff_start);
            Float st = cf_safe_sqrt(PBRT_F(1.0) - ct * ct);
            Float phi = u1.y * PBRT_F(2.0) * PBRT_PI;
            wl = pbrt_spherical_direction(st, ct, phi);
            pdf_dir = pbrt_smoothstep_pdf(ct, l->cos_total_width, l->cos_falloff_start) *
                      sec_pdf / (PBRT_F(2.0) * PBRT_PI);
        }
        if (!(pdf_dir > PBRT_F(0.0))) return out;
        Ray r_local = ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), wl, time, l->medium_id);
        Ray r_world = xf_ray(&l->render_from_light, r_local);
        out.L = spot_eval_i(l, wl, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = PBRT_F(1.0);
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PROJECTION: {
        Float pdf = PBRT_F(0.0);
        Vec2f ps = pbrt_pc2d_sample(&l->distrib, u1, &pdf, nullptr);
        if (!(pdf > PBRT_F(0.0))) return out;
        Vec3f w = v3_norm(xf_point(&l->proj_light_from_screen, vec3(ps.x, ps.y, PBRT_F(0.0))));
        Float ct = w.z;
        if (!(ct > PBRT_F(0.0))) return out;
        Float pdf_dir = pdf * bounds2f_area(l->proj_screen_bounds) / (l->proj_area * (ct * ct * ct));
        Vec2f uv = bounds2f_offset(l->proj_screen_bounds, ps);
        Vec3f rgb = v3_max(cimg_lookup_nearest_rgb(&l->image, uv, CIMG_WRAP_CLAMP), vec3_splat(PBRT_F(0.0)));
        Ray r_world = xf_ray(&l->render_from_light, ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), w, time, l->medium_id));
        out.L = spec_splat(l->scale) * pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = PBRT_F(1.0);
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        Float pdf = PBRT_F(0.0);
        Vec2f uv = pbrt_pc2d_sample(&l->distrib, u1, &pdf, nullptr);
        if (!(pdf > PBRT_F(0.0))) return out;
        Vec3f wl = pbrt_equal_area_square_to_sphere(uv);
        Float pdf_dir = pdf / (PBRT_F(4.0) * PBRT_PI);
        Ray r_world = xf_ray(&l->render_from_light, ray_make(vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)), wl, time, l->medium_id));
        out.L = gonio_eval_i(l, wl, swl);
        out.ray = r_world;
        out.p_light = r_world.o;
        out.pdf_pos = PBRT_F(1.0);
        out.pdf_dir = pdf_dir;
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_UNIFORM_INFINITE: {
        Vec3f w = pbrt_sample_uniform_sphere(u1);
        Frame wf = frame_from_z(v3_neg(w));
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u2);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, PBRT_F(0.0))), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(v3_neg(w), l->scene_radius));
        out.L = spec_splat(l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);
        out.ray = ray_make(ro, w, time, -1);
        out.p_light = ro;
        out.pdf_pos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
        out.pdf_dir = pbrt_uniform_sphere_pdf();
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_IMAGE_INFINITE: {
        Float map_pdf = PBRT_F(0.0);
        Point2i cell;
        Vec2f uv = pbrt_pc2d_sample(&l->distrib, u1, &map_pdf, &cell);
        if (!(map_pdf > PBRT_F(0.0))) return out;
        Vec3f wl = pbrt_equal_area_square_to_sphere(uv);
        Vec3f w = v3_neg(xf_vec(&l->render_from_light, wl));
        Frame wf = frame_from_z(v3_neg(w));
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u2);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, PBRT_F(0.0))), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(v3_neg(w), l->scene_radius));
        out.L = image_inf_sample_le(l, uv, cell, swl);
        out.ray = ray_make(ro, w, time, -1);
        out.p_light = ro;
        out.pdf_pos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
        out.pdf_dir = map_pdf / (PBRT_F(4.0) * PBRT_PI);
        out.valid = true;
        return out;
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        Float map_pdf = PBRT_F(0.0);
        Vec2f uv;
        Bounds2f full = { { PBRT_F(0.0), PBRT_F(0.0) }, { PBRT_F(1.0), PBRT_F(1.0) } };
        if (!pbrt_wpc2d_sample(&l->portal_distrib, u1, full, &uv, &map_pdf))
            return out;
        Float duv_dw = PBRT_F(0.0);
        Vec3f to_light = portal_render_from_image(l, uv, &duv_dw);
        if (!portal_reproject(l, full, &uv, &to_light, &duv_dw, true)) return out;
        Vec3f w = v3_neg(to_light);
        if (!(duv_dw > PBRT_F(0.0))) return out;
        Frame wf = frame_from_z(v3_neg(w));
        Vec2f cd = pbrt_sample_uniform_disk_concentric(u2);
        Vec3f p_disk = v3_add(l->scene_center,
                              v3_scale(frame_from_local(wf, vec3(cd.x, cd.y, PBRT_F(0.0))), l->scene_radius));
        Vec3f ro = v3_add(p_disk, v3_scale(v3_neg(w), l->scene_radius));
        out.ray = ray_make(ro, w, time, -1);
        out.L = portal_contains_emission_line(l, out.ray) ? portal_image_lookup(l, uv, swl) : spec_zero();
        out.p_light = ro;
        out.pdf_pos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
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
        Float pdf_dir;
        if (l->two_sided) {
            if (u2.x < PBRT_F(0.5)) {
                u2.x = cf_min(u2.x * PBRT_F(2.0), PBRT_ONE_MINUS_EPS);
                w_loc = pbrt_sample_cosine_hemisphere(u2);
            } else {
                u2.x = cf_min((u2.x - PBRT_F(0.5)) * PBRT_F(2.0), PBRT_ONE_MINUS_EPS);
                w_loc = pbrt_sample_cosine_hemisphere(u2);
                w_loc.z = -w_loc.z;
            }
            pdf_dir = pbrt_cosine_hemisphere_pdf(cf_fabs(w_loc.z)) * PBRT_F(0.5);
        } else {
            w_loc = pbrt_sample_cosine_hemisphere(u2);
            pdf_dir = pbrt_cosine_hemisphere_pdf(w_loc.z);
        }
        if (!(pdf_dir > PBRT_F(0.0))) return out;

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
                           Float *out_pdf_pos, Float *out_pdf_dir) {
    if (!l) {
        if (out_pdf_pos) *out_pdf_pos = PBRT_F(0.0);
        if (out_pdf_dir) *out_pdf_dir = PBRT_F(0.0);
        return;
    }
    if (l->kind != PBRT_LIGHT_DIFFUSE_AREA) {
        pbrt_light_pdf_le_inf(l, ray_make(p, w, PBRT_F(0.0), l->medium_id), out_pdf_pos, out_pdf_dir);
        return;
    }
    Float ppos = lshape_pdf_area(&l->shape, uv);
    Float pdir = l->two_sided
                   ? (pbrt_cosine_hemisphere_pdf(v3_abs_dot_normal(w, n)) * PBRT_F(0.5))
                   : pbrt_cosine_hemisphere_pdf(cf_max(PBRT_F(0.0), v3_dot_normal(w, n)));
    if (out_pdf_pos) *out_pdf_pos = ppos;
    if (out_pdf_dir) *out_pdf_dir = pdir;
}

void pbrt_light_pdf_le_inf(const PbrtLight *l, Ray ray,
                           Float *out_pdf_pos, Float *out_pdf_dir) {
    Float ppos = PBRT_F(0.0), pdir = PBRT_F(0.0);
    if (!l) {
        if (out_pdf_pos) *out_pdf_pos = PBRT_F(0.0);
        if (out_pdf_dir) *out_pdf_dir = PBRT_F(0.0);
        return;
    }

    switch (l->kind) {
    case PBRT_LIGHT_POINT:
        ppos = PBRT_F(0.0);
        pdir = pbrt_uniform_sphere_pdf();
        break;
    case PBRT_LIGHT_DISTANT:
        // CPU DistantLight::PDF_Le multiplies left to right even though SampleLe squares the radius first.
        ppos = PBRT_F(1.0) / (PBRT_PI * l->scene_radius * l->scene_radius);
        pdir = PBRT_F(0.0);
        break;
    case PBRT_LIGHT_SPOT: {
        Float p[2] = { PBRT_F(1.0) - l->cos_falloff_start, (l->cos_falloff_start - l->cos_total_width) * PBRT_F(0.5) };
        Float psum = p[0] + p[1];
        Float ct = xf_inv_vec(&l->render_from_light, ray.d).z;
        ppos = PBRT_F(0.0);
        if (psum > PBRT_F(0.0)) {
            if (ct >= l->cos_falloff_start)
                pdir = pbrt_uniform_cone_pdf(l->cos_falloff_start) * p[0] / psum;
            else
                pdir = pbrt_smoothstep_pdf(ct, l->cos_total_width, l->cos_falloff_start) *
                       p[1] / (psum * (PBRT_F(2.0) * PBRT_PI));
        }
        break;
    }
    case PBRT_LIGHT_PROJECTION: {
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, ray.d));
        ppos = PBRT_F(0.0);
        if (wl.z >= l->proj_hither) {
            Vec3f ps = xf_point(&l->proj_screen_from_light, wl);
            if (ps.x >= l->proj_screen_bounds.pmin.x && ps.x <= l->proj_screen_bounds.pmax.x &&
                ps.y >= l->proj_screen_bounds.pmin.y && ps.y <= l->proj_screen_bounds.pmax.y) {
                Float ct = wl.z;
                pdir = pbrt_pc2d_pdf(&l->distrib, vec2(ps.x, ps.y)) *
                       bounds2f_area(l->proj_screen_bounds) / (l->proj_area * (ct * ct * ct));
            }
        }
        break;
    }
    case PBRT_LIGHT_GONIOMETRIC: {
        Vec3f wl = v3_norm(xf_inv_vec(&l->render_from_light, ray.d));
        ppos = PBRT_F(0.0);
        pdir = pbrt_pc2d_pdf(&l->distrib, pbrt_equal_area_sphere_to_square(wl)) / (PBRT_F(4.0) * PBRT_PI);
        break;
    }
    case PBRT_LIGHT_UNIFORM_INFINITE:
        ppos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
        pdir = pbrt_uniform_sphere_pdf();
        break;
    case PBRT_LIGHT_IMAGE_INFINITE: {
        Vec3f wl = v3_neg(xf_inv_vec(&l->render_from_light, ray.d));
        ppos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
        pdir = pbrt_pc2d_pdf(&l->distrib, pbrt_equal_area_sphere_to_square(wl)) / (PBRT_F(4.0) * PBRT_PI);
        break;
    }
    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        Vec3f w = v3_neg(v3_norm(ray.d));
        Float duv_dw = PBRT_F(0.0);
        Vec2f uv;
        if (portal_image_from_render(l, w, &uv, &duv_dw) && duv_dw > PBRT_F(0.0)) {
            Bounds2f full = { { PBRT_F(0.0), PBRT_F(0.0) }, { PBRT_F(1.0), PBRT_F(1.0) } };
            ppos = PBRT_F(1.0) / (PBRT_PI * (l->scene_radius * l->scene_radius));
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

/* Match the Float scan order in v4 Phi(), including division after the sum.
 * These values determine the light PMF, not just a radiometric estimate. */
SampledSpectrum pbrt_light_phi(const PbrtLight *l, const SampledWavelengths *swl) {
    if (!l) return spec_zero();
    switch (l->kind) {
    case PBRT_LIGHT_POINT:
        return spec_splat(PBRT_F(4.0) * PBRT_PI * l->scale) * pbrt_spec_param_sample_tabulated(&l->spec, swl);

    case PBRT_LIGHT_DISTANT:
        return pbrt_spec_param_sample_tabulated(&l->spec, swl) * spec_splat(l->scale) *
               spec_splat(PBRT_PI) * spec_splat(l->scene_radius * l->scene_radius);

    case PBRT_LIGHT_SPOT: {
        Float k = (PBRT_F(1.0) - l->cos_falloff_start) + (l->cos_falloff_start - l->cos_total_width) * PBRT_F(0.5);
        return pbrt_spec_param_sample_tabulated(&l->spec, swl) * spec_splat(l->scale) *
               spec_splat(PBRT_F(2.0)) * spec_splat(PBRT_PI) * spec_splat(k);
    }

    case PBRT_LIGHT_PROJECTION: {
        i32 w = l->image.width, h = l->image.height;
        SampledSpectrum sum = spec_zero();
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                Float dwdA = projection_jacobian(l, x, y);
                Vec3f rgb = vec3(cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP)),
                                 cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP)),
                                 cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP)));
                SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl) * spec_splat(dwdA);
                sum += s;
            }
        }
        return sum * spec_splat(l->scale * l->proj_area) /
               spec_splat((Float)((i64)w * h));
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        i32 w = l->image.width, h = l->image.height;
        Float sum_y = PBRT_F(0.0);
        for (i32 y = 0; y < h; ++y)
            for (i32 x = 0; x < w; ++x)
                sum_y += cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP);
        return pbrt_spec_param_sample_tabulated(&l->spec, swl) * spec_splat(l->scale) *
               spec_splat(PBRT_F(4.0)) * spec_splat(PBRT_PI) * spec_splat(sum_y) /
               spec_splat((Float)((i64)w * h));
    }

    case PBRT_LIGHT_UNIFORM_INFINITE:
        /* Exact pbrt-v4/ll power: 4 * pi^2 * R^2 * L */
        return spec_splat(PBRT_F(4.0) * PBRT_PI * PBRT_PI * (l->scene_radius * l->scene_radius) * l->scale) *
               pbrt_spec_param_sample_tabulated(&l->spec, swl);

    case PBRT_LIGHT_IMAGE_INFINITE: {
        /* Exact pbrt-v4/ll power: 4 * pi^2 * R^2 * scale * mean(L) (fixes pavilion-night!) */
        i32 w = l->image.width, h = l->image.height;
        SampledSpectrum sum = spec_zero();
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                Vec3f rgb = vec3(cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_OCTAHEDRAL)),
                                 cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_OCTAHEDRAL)),
                                 cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_OCTAHEDRAL)));
                SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
                sum += s;
            }
        }
        return sum * spec_splat(PBRT_F(4.0) * PBRT_PI * PBRT_PI * (l->scene_radius * l->scene_radius) * l->scale) /
               spec_splat((Float)((i64)w * h));
    }

    case PBRT_LIGHT_PORTAL_IMAGE_INFINITE: {
        i32 w = l->image.width, h = l->image.height;
        SampledSpectrum sum = spec_zero();
        for (i32 y = 0; y < h; ++y) {
            for (i32 x = 0; x < w; ++x) {
                Vec2f st = vec2((x + 0.5f) / w, (y + 0.5f) / h);
                Float duv_dw = PBRT_F(0.0);
                (void)portal_render_from_image(l, st, &duv_dw);
                if (!(duv_dw > PBRT_F(0.0))) continue;
                Vec3f rgb = vec3(cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP)),
                                 cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP)),
                                 cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP)));
                SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl) / spec_splat(duv_dw);
                sum += s;
            }
        }
        return sum * spec_splat(l->scale * portal_area(l)) /
               spec_splat((Float)((i64)w * h));
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        SampledSpectrum L_avg;
        if (l->has_image) {
            i32 w = l->image.width, h = l->image.height;
            SampledSpectrum sum = spec_zero();
            for (i32 y = 0; y < h; ++y) {
                for (i32 x = 0; x < w; ++x) {
                    Vec3f rgb = vec3(cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP)),
                                     cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP)),
                                     cf_max(PBRT_F(0.0), cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP)));
                    SampledSpectrum s = pbrt_rgb_illuminant_sample(l->image_cs, rgb, swl);
                    sum += s;
                }
            }
            L_avg = sum * spec_splat(l->scale / (Float)((i64)w * h));
        } else {
            L_avg = pbrt_spec_param_sample_tabulated(&l->spec, swl) * spec_splat(l->scale);
        }
        Float mult = PBRT_PI * (l->two_sided ? PBRT_F(2.0) : PBRT_F(1.0)) * l->shape.area;
        return L_avg * spec_splat(mult);
    }
    }
    return spec_zero();
}

/* LightBase::LookupSpectrum samples fixed emitters at every integer nm.
 * MaxValue on the source spectrum can overestimate that maximum (e.g. a
 * blackbody peaking outside the visible range, or separated RGB/D65 peaks).
 * This is evaluated during light sampler construction, never per bounce. */
static Float light_emission_peak(const PbrtSpecParam *sp) {
    if (sp->kind == PBRT_SP_CONSTANT || sp->kind == PBRT_SP_DENSE)
        return pbrt_spec_param_max_value(sp);
    Float peak = PBRT_F(0.0);
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k)
        peak = cf_max(peak, pbrt_spec_param_eval(sp, PBRT_LAMBDA_MIN + (Float)k));
    return peak;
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
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Float phi = PBRT_F(4.0) * PBRT_PI * l->scale * light_emission_peak(&l->spec);
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)),
                                             phi, -PBRT_F(1.0), cf_cos(PBRT_PI_OVER_2), false);
        return true;
    }

    case PBRT_LIGHT_SPOT: {
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f w = v3_norm(xf_vec(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))));
        Float phi = l->scale * light_emission_peak(&l->spec) * PBRT_F(4.0) * PBRT_PI;
        Float cos_e = cf_cos(cf_safe_acos(l->cos_total_width) - cf_safe_acos(l->cos_falloff_start));
        if (cos_e == PBRT_F(1.0) && l->cos_total_width != l->cos_falloff_start)
            cos_e = PBRT_F(0.999);
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, w, phi,
                                             l->cos_falloff_start, cos_e, false);
        return true;
    }

    case PBRT_LIGHT_PROJECTION: {
        i32 w = l->image.width, h = l->image.height;
        Float sum = PBRT_F(0.0);
        for (i32 y = 0; y < h; ++y)
            for (i32 x = 0; x < w; ++x) {
                Float r = cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP);
                Float g = cimg_get_channel(&l->image, x, y, 1, CIMG_WRAP_CLAMP);
                Float b = cimg_get_channel(&l->image, x, y, 2, CIMG_WRAP_CLAMP);
                sum += cf_max(r, cf_max(g, b));
            }
        Float phi = l->scale * sum / (Float)((i64)w * h);
        Vec3f p_corner = vec3(l->proj_screen_bounds.pmax.x, l->proj_screen_bounds.pmax.y, PBRT_F(0.0));
        Vec3f w_corner = v3_norm(xf_point(&l->proj_light_from_screen, p_corner));
        Float cos_tw = w_corner.z;
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        Vec3f wd = v3_norm(xf_vec(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0))));
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, wd, phi, PBRT_F(1.0), cos_tw, false);
        return true;
    }

    case PBRT_LIGHT_GONIOMETRIC: {
        i32 w = l->image.width, h = l->image.height;
        Float sum_y = PBRT_F(0.0);
        for (i32 y = 0; y < h; ++y)
            for (i32 x = 0; x < w; ++x)
                sum_y += cimg_get_channel(&l->image, x, y, 0, CIMG_WRAP_CLAMP);
        Float phi = l->scale * light_emission_peak(&l->spec) * PBRT_F(4.0) * PBRT_PI * sum_y /
                  (Float)((i64)w * h);
        Vec3f p = xf_point(&l->render_from_light, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0)));
        *out_bounds = pbrt_light_bounds_make((Bounds3f){ p, p }, vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(1.0)),
                                             phi, -PBRT_F(1.0), cf_cos(PBRT_PI_OVER_2), false);
        return true;
    }

    case PBRT_LIGHT_DIFFUSE_AREA: {
        Float phi = PBRT_F(0.0);
        if (l->has_image) {
            i32 w = l->image.width, h = l->image.height;
            /* DiffuseAreaLight::Bounds adds channels individually, not
             * per-texel averages. Single-channel inputs replicate gray. */
            for (i32 y = 0; y < h; ++y)
                for (i32 x = 0; x < w; ++x)
                    for (i32 c = 0; c < 3; ++c)
                        phi += cimg_get_channel(&l->image, x, y, l->image.n_channels == 1 ? 0 : c,
                                                CIMG_WRAP_CLAMP);
            phi /= (Float)(3 * (i64)w * h);
        } else {
            phi = light_emission_peak(&l->spec);
        }
        phi *= l->scale * l->shape.area * PBRT_PI;
        PbrtDirCone nb = pbrt_lshape_normal_bounds(&l->shape);
        *out_bounds = pbrt_light_bounds_make(pbrt_lshape_bounds(&l->shape),
                                             nb.w, phi, nb.cos_theta, cf_cos(PBRT_PI_OVER_2), l->two_sided);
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
    return v3_scale(v3_add(lb->bounds.pmin, lb->bounds.pmax), PBRT_F(0.5));
}

static Float bvh_evaluate_cost(PbrtLightBounds b, Bounds3f bounds, i32 dim) {
    if (b.phi <= PBRT_F(0.0)) return PBRT_F(0.0);
    Float theta_o = cf_safe_acos(b.cos_theta_o);
    Float theta_e = cf_safe_acos(b.cos_theta_e);
    Float theta_w = cf_min(theta_o + theta_e, PBRT_PI);
    Float sin_theta_o = cf_safe_sqrt(PBRT_F(1.0) - b.cos_theta_o * b.cos_theta_o);
    Float M_omega = PBRT_F(2.0) * PBRT_PI * (PBRT_F(1.0) - b.cos_theta_o) +
                  PBRT_PI_OVER_2 * (PBRT_F(2.0) * theta_w * sin_theta_o -
                                    cf_cos(theta_o - PBRT_F(2.0) * theta_w) -
                                    PBRT_F(2.0) * theta_o * sin_theta_o + b.cos_theta_o);
    Vec3f diag = bounds3f_diagonal(bounds);
    Float dd = v3_comp(diag, dim);
    Float Kr = (dd > PBRT_F(0.0)) ? (v3_max_comp(diag) / dd) : PBRT_F(1.0);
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

static constexpr i32 LIGHT_BUCKETS = 12;

/* Use the same Float offset for both the histogram and partition. */
PBRT_INLINE i32 light_bucket(Bounds3f centroids, const BVHBuildLight *item, i32 dim) {
    Vec3f offset = bounds3f_offset(centroids, lb_centroid(&item->lb));
    return i32_clamp((i32)((Float)LIGHT_BUCKETS * v3_comp(offset, dim)), 0, LIGHT_BUCKETS - 1);
}

static BVHBuildRes bvh_build_rec(PbrtLightSampler *ls, BVHBuildLight *items,
                                 i32 start, i32 end, u64 bit_trail, i32 depth) {
    if (end - start == 1) {
        PbrtCompactLightBounds cb = clb_make(&items[start].lb, ls->all_light_bounds);
        i32 lidx = items[start].light_idx;
        PbrtLightBVHNode leaf = { cb, (u32)lidx, 1u, 0 };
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

    Float min_cost = PBRT_INF;
    i32 min_split_bucket = -1;
    i32 min_split_dim = -1;

    /* At depth 30, balancing i32 light counts needs at most 31 more bits. */
    if (depth < 30) {
        for (i32 dim = 0; dim < 3; ++dim) {
            if (v3_comp(centroid_bounds.pmax, dim) == v3_comp(centroid_bounds.pmin, dim))
                continue;
            PbrtLightBounds bucket_lb[LIGHT_BUCKETS];
            for (i32 b = 0; b < LIGHT_BUCKETS; ++b)
                bucket_lb[b] = pbrt_light_bounds_empty();

            for (i32 i = start; i < end; ++i) {
                i32 b = light_bucket(centroid_bounds, &items[i], dim);
                bucket_lb[b] = pbrt_light_bounds_union(bucket_lb[b], items[i].lb);
            }

            /* v4 accumulates bucket 0, but compares splits only at 1..10. */
            for (i32 i = 1; i < LIGHT_BUCKETS - 1; ++i) {
                PbrtLightBounds b0 = pbrt_light_bounds_empty();
                PbrtLightBounds b1 = pbrt_light_bounds_empty();
                for (i32 j = 0; j <= i; ++j)
                    b0 = pbrt_light_bounds_union(b0, bucket_lb[j]);
                for (i32 j = i + 1; j < LIGHT_BUCKETS; ++j)
                    b1 = pbrt_light_bounds_union(b1, bucket_lb[j]);
                Float cost = bvh_evaluate_cost(b0, bounds, dim) + bvh_evaluate_cost(b1, bounds, dim);
                if (cost > PBRT_F(0.0) && cost < min_cost) {
                    min_cost = cost;
                    min_split_bucket = i;
                    min_split_dim = dim;
                }
            }
        }
    }

    i32 mid;
    if (min_split_dim == -1) {
        mid = start + (end - start) / 2;
    } else {
        /* Match the two-ended std::partition used for v4. Moving an item
         * already on its correct side changes subsequent equal splits. */
        i32 lo = start, hi = end;
        while (lo < hi) {
            while (lo < hi && light_bucket(centroid_bounds, &items[lo], min_split_dim) <= min_split_bucket)
                ++lo;
            while (lo < hi && light_bucket(centroid_bounds, &items[hi - 1], min_split_dim) > min_split_bucket)
                --hi;
            if (lo == hi) break;
            BVHBuildLight tmp = items[lo];
            items[lo++] = items[--hi];
            items[hi] = tmp;
        }
        mid = lo;
        if (mid == start || mid == end)
            mid = start + (end - start) / 2;
    }

    PbrtLightBVHNode placeholder = {};
    i32 node_idx = bvh_push_node(ls, placeholder);
    BVHBuildRes c0 = bvh_build_rec(ls, items, start, mid, bit_trail, depth + 1);
    BVHBuildRes c1 = bvh_build_rec(ls, items, mid, end, bit_trail | (1ull << (u32)depth), depth + 1);

    PbrtLightBounds lb = pbrt_light_bounds_union(c0.lb, c1.lb);
    PbrtCompactLightBounds cb = clb_make(&lb, ls->all_light_bounds);
    ls->nodes[node_idx] = (PbrtLightBVHNode){ cb, (u32)c1.node_idx, 0u, 0 };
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
        Float *weights = (Float *)sys_alloc((usize)n_lights * sizeof(Float));
        SampledWavelengths swl = pbrt_swl_sample_visible(PBRT_F(0.5));
        Float sum = PBRT_F(0.0);
        for (i32 i = 0; i < n_lights; ++i) {
            SampledSpectrum phi = spec_safe_div(pbrt_light_phi(&lights[i], &swl), swl.pdf);
            Float w = cf_max(PBRT_F(0.0), spec_avg(phi));
            weights[i] = w;
            sum += w;
        }
        if (sum == PBRT_F(0.0)) {
            for (i32 i = 0; i < n_lights; ++i) weights[i] = PBRT_F(1.0);
        }
        pbrt_alias_init(&ls->power_alias, weights, n_lights);
        sys_free(weights);
        return;
    }

    /* Both spatial samplers split off the infinite lights. */
    bool exhaustive = kind == PBRT_LSAMPLER_EXHAUSTIVE;
    ls->all_light_bounds = bounds3f_empty();
    if (!exhaustive) ls->light_bit_trails = (u64 *)sys_alloc_zero((usize)n_lights * sizeof(u64));
    ls->light_bvh_state  = (u8 *)sys_alloc_zero((usize)n_lights * sizeof(u8));
    ls->infinite_lights  = (i32 *)sys_alloc((usize)n_lights * sizeof(i32));
    BVHBuildLight *bvh_lights = (BVHBuildLight *)sys_alloc((usize)n_lights * sizeof(BVHBuildLight));
    i32 n_bvh = 0;

    for (i32 i = 0; i < n_lights; ++i) {
        PbrtLightBounds lb;
        if (!pbrt_light_bounds(&lights[i], &lb)) {
            ls->infinite_lights[ls->n_infinite_lights++] = i;
            ls->light_bvh_state[i] = 2;
        } else if (exhaustive || lb.phi > PBRT_F(0.0)) {
            bvh_lights[n_bvh++] = (BVHBuildLight){ i, lb };
            ls->all_light_bounds = bounds3f_union(ls->all_light_bounds, lb.bounds);
        }
    }

    if (exhaustive) {
        ls->bounded = bvh_lights;
        return;
    }
    if (n_bvh > 0) {
        (void)bvh_build_rec(ls, bvh_lights, 0, n_bvh, 0u, 0);
        clb_prepare_siblings(ls, n_bvh - 1);
    }

    sys_free(bvh_lights);
}

void pbrt_light_sampler_destroy(PbrtLightSampler *ls) {
    if (!ls) return;
    pbrt_alias_destroy(&ls->power_alias);
    sys_free(ls->bounded);
    sys_free(ls->nodes);
    sys_free(ls->siblings);
    sys_free(ls->infinite_lights);
    sys_free(ls->light_bit_trails);
    sys_free(ls->light_bvh_state);
    memset(ls, 0, sizeof(*ls));
}

bool pbrt_light_sampler_sample_no_ctx(const PbrtLightSampler *ls, Float u,
                                      i32 *out_light_idx, Float *out_pmf) {
    if (!ls || ls->n_lights <= 0) return false;
    u = cf_clamp(u, PBRT_F(0.0), PBRT_ONE_MINUS_EPS);

    if (ls->kind == PBRT_LSAMPLER_POWER && ls->power_alias.n > 0) {
        Float pmf = PBRT_F(0.0);
        i32 idx = pbrt_alias_sample(&ls->power_alias, u, &pmf, nullptr);
        if (out_light_idx) *out_light_idx = idx;
        if (out_pmf) *out_pmf = pmf;
        return idx >= 0;
    }

    i32 idx = i32_min((i32)(u * (Float)ls->n_lights), ls->n_lights - 1);
    if (out_light_idx) *out_light_idx = idx;
    if (out_pmf) *out_pmf = pbrt_uniform_light_pmf(ls->n_lights);
    return true;
}

Float pbrt_light_sampler_pmf_no_ctx(const PbrtLightSampler *ls, i32 light_idx) {
    if (!ls || ls->n_lights <= 0 || light_idx < 0 || light_idx >= ls->n_lights)
        return PBRT_F(0.0);
    if (ls->kind == PBRT_LSAMPLER_POWER && ls->power_alias.n > 0)
        return pbrt_alias_pmf(&ls->power_alias, light_idx);
    return pbrt_uniform_light_pmf(ls->n_lights);
}

/* WeightedReservoirSampler in v4. A black light still consumes a draw.
 * For a PMF lookup, sum exactly the same weights without advancing any RNG. */
static Float exhaustive_probability(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx,
                                  i32 *index, PbrtRNG *rng) {
    Float sum = PBRT_F(0.0), selected = PBRT_F(0.0);
    for (i32 i = 0; i < ls->n_lights - ls->n_infinite_lights; ++i) {
        const BVHBuildLight *l = &ls->bounded[i];
        Float w = pbrt_light_bounds_importance(&l->lb, ctx.p, ctx.n);
        sum += w;
        if (rng) {
            Float u = pbrt_rng_float(rng);
            if (sum > PBRT_F(0.0) && u < w / sum) {
                *index = l->light_idx;
                selected = w;
            }
        } else if (l->light_idx == *index) {
            selected = w;
        }
    }
    return sum > PBRT_F(0.0) ? selected / sum : PBRT_F(0.0);
}

bool pbrt_light_sampler_sample(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx, Float u,
                               i32 *out_light_idx, Float *out_pmf) {
    if (!ls || ls->n_lights <= 0) return false;
    bool exhaustive = ls->kind == PBRT_LSAMPLER_EXHAUSTIVE;
    if (!exhaustive && ls->kind != PBRT_LSAMPLER_BVH)
        return pbrt_light_sampler_sample_no_ctx(ls, u, out_light_idx, out_pmf);

    u = cf_clamp(u, PBRT_F(0.0), PBRT_ONE_MINUS_EPS);
    bool bounded = exhaustive ? ls->n_lights > ls->n_infinite_lights : ls->n_nodes > 0;
    Float denom = (Float)(ls->n_infinite_lights + (bounded ? 1 : 0));
    if (denom <= PBRT_F(0.0)) return false;
    Float p_inf = (Float)ls->n_infinite_lights / denom;

    if (u < p_inf) {
        Float u_inf = cf_min(u / p_inf, PBRT_ONE_MINUS_EPS);
        i32 idx = i32_min((i32)(u_inf * (Float)ls->n_infinite_lights), ls->n_infinite_lights - 1);
        if (out_light_idx) *out_light_idx = ls->infinite_lights[idx];
        if (out_pmf) *out_pmf = p_inf / (Float)ls->n_infinite_lights;
        return true;
    }

    if (!bounded) return false;
    u = cf_min((u - p_inf) / (PBRT_F(1.0) - p_inf), PBRT_ONE_MINUS_EPS);
    if (exhaustive) {
        u64 seed = pbrt_mix_bits(Float_to_bits(u));
        PbrtRNG rng = pbrt_rng_make(seed, pbrt_mix_bits(seed));
        i32 id = -1;
        Float q = exhaustive_probability(ls, ctx, &id, &rng);
        if (id < 0) return false;
        if (out_light_idx) *out_light_idx = id;
        if (out_pmf) *out_pmf = (PBRT_F(1.0) - p_inf) * q;
        return true;
    }
    i32 node_idx = 0;
    Float pmf = PBRT_F(1.0) - p_inf;

    bool has_normal = light_has_receiver_normal(ctx.ns);

    for (;;) {
        const PbrtLightBVHNode *node = &ls->nodes[node_idx];
        if (!node->is_leaf) {
            LightPair ci = clb_importance2(&ls->siblings[node->sibling_index],
                                           ctx.p, ctx.ns, has_normal);
            Float ci0 = ci[0], ci1 = ci[1];
            Float sum_w = ci0 + ci1;
            if (PBRT_UNLIKELY(cf_isinf(sum_w))) {
                ci0 *= PBRT_F(0.5);
                ci1 *= PBRT_F(0.5);
                sum_w = ci0 + ci1;
            }
            if (!(sum_w > PBRT_F(0.0)))
                return false;
            /* Bit-identical inline 2-element pbrt_sample_discrete */
            Float up = u * sum_w;
            if (PBRT_UNLIKELY(up == sum_w)) up = pbrt_next_float_down(up);
            if (ci0 > up) {
                Float node_pmf = ci0 / sum_w;
                if (PBRT_UNLIKELY(!(node_pmf > PBRT_F(0.0)))) return false;
                pmf *= node_pmf;
                u = cf_min(up / ci0, PBRT_ONE_MINUS_EPS);
                node_idx = node_idx + 1;
            } else {
                Float node_pmf = ci1 / sum_w;
                if (PBRT_UNLIKELY(!(node_pmf > PBRT_F(0.0)))) return false;
                pmf *= node_pmf;
                u = cf_min((up - ci0) / ci1, PBRT_ONE_MINUS_EPS);
                node_idx = (i32)node->child_or_light_index;
            }
        } else {
            if (node_idx == 0 &&
                !(clb_importance(&node->light_bounds, ctx.p, ctx.ns, ls->all_light_bounds) > PBRT_F(0.0)))
                return false;
            if (out_light_idx) *out_light_idx = (i32)node->child_or_light_index;
            if (out_pmf) *out_pmf = pmf;
            return true;
        }
    }
}

Float pbrt_light_sampler_pmf(const PbrtLightSampler *ls, PbrtLightSampleCtx ctx, i32 light_idx) {
    if (!ls || ls->n_lights <= 0 || light_idx < 0 || light_idx >= ls->n_lights)
        return PBRT_F(0.0);
    if (ls->kind == PBRT_LSAMPLER_EXHAUSTIVE) {
        i32 ni = ls->n_infinite_lights;
        Float denom = (Float)(ni + (ls->n_lights > ni ? 1 : 0));
        Float p_inf = (Float)ni / denom;
        if (ls->light_bvh_state[light_idx] == 2)
            return p_inf / (Float)ni;
        Float q = exhaustive_probability(ls, ctx, &light_idx, nullptr);
        /* v4 uses a double literal in the PMF (but not in Sample). */
        return (Float)(q * (1.0 - p_inf));
    }
    if (ls->kind != PBRT_LSAMPLER_BVH)
        return pbrt_light_sampler_pmf_no_ctx(ls, light_idx);

    u8 state = ls->light_bvh_state[light_idx];
    if (state == 0) return PBRT_F(0.0);
    Float denom = (Float)(ls->n_infinite_lights + (ls->n_nodes > 0 ? 1 : 0));
    if (denom <= PBRT_F(0.0)) return PBRT_F(0.0);
    Float p_inf = (Float)ls->n_infinite_lights / denom;
    if (state == 2)
        return p_inf / (Float)ls->n_infinite_lights;

    u64 bit_trail = ls->light_bit_trails[light_idx];
    Float pmf = PBRT_F(1.0) - p_inf;
    i32 node_idx = 0;

    bool has_normal = light_has_receiver_normal(ctx.ns);

    for (;;) {
        const PbrtLightBVHNode *node = &ls->nodes[node_idx];
        if (node->is_leaf) {
            if (node_idx == 0 &&
                !(clb_importance(&node->light_bounds, ctx.p, ctx.ns, ls->all_light_bounds) > PBRT_F(0.0)))
                return PBRT_F(0.0);
            return pmf;
        }
        LightPair ci = clb_importance2(&ls->siblings[node->sibling_index],
                                       ctx.p, ctx.ns, has_normal);
        u32 bit = bit_trail & 1u;
        Float ci0 = ci[0], ci1 = ci[1];
        Float sum = ci0 + ci1;
        if (PBRT_UNLIKELY(cf_isinf(sum))) {
            ci0 *= PBRT_F(0.5);
            ci1 *= PBRT_F(0.5);
            sum = ci0 + ci1;
        }
        Float cib = bit ? ci1 : ci0;
        if (!(sum > PBRT_F(0.0)) || !(cib > PBRT_F(0.0)))
            return PBRT_F(0.0);
        pmf *= cib / sum;
        node_idx = bit ? (i32)node->child_or_light_index : (node_idx + 1);
        bit_trail >>= 1;
    }
}
