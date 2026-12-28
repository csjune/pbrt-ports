/*
 * core/sampling.c — Splines, Distributions, Low-Discrepancy & Unified Samplers
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "core/sampling.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* The CPU reference rounds logf(1-u) to FP32 before dividing by the rate.
 * A one-bit change in free flight can reseed the entire shadow segment.
 * Arm logf range reduction and coefficients (see LICENSES). For a valid
 * FP32 variate below 1, x is in [2^-24,1], so no subnormal reduction is needed. */
#ifdef PBRT_FLOAT_AS_DOUBLE
Float pbrt_sample_exponential(Float u, Float rate) {
    return -c_log(1.0 - u) / rate;
}
#else
f32 pbrt_sample_exponential(f32 u, f32 rate) {
    static const struct { f64 inv_c, log_c; } bins[16] = {
        { 0x1.661ec79f8f3bep+0, -0x1.57bf7808caadep-2 },
        { 0x1.571ed4aaf883dp+0, -0x1.2bef0a7c06ddbp-2 },
        { 0x1.49539f0f010bp+0, -0x1.01eae7f513a67p-2 },
        { 0x1.3c995b0b80385p+0, -0x1.b31d8a68224e9p-3 },
        { 0x1.30d190c8864a5p+0, -0x1.6574f0ac07758p-3 },
        { 0x1.25e227b0b8eap+0, -0x1.1aa2bc79c81p-3 },
        { 0x1.1bb4a4a1a343fp+0, -0x1.a4e76ce8c0e5ep-4 },
        { 0x1.12358f08ae5bap+0, -0x1.1973c5a611cccp-4 },
        { 0x1.0953f419900a7p+0, -0x1.252f438e10c1ep-5 },
        { 0x1p+0, 0x0p+0 },
        { 0x1.e608cfd9a47acp-1, 0x1.aa5aa5df25984p-5 },
        { 0x1.ca4b31f026aap-1, 0x1.c5e53aa362eb4p-4 },
        { 0x1.b2036576afce6p-1, 0x1.526e57720db08p-3 },
        { 0x1.9c2d163a1aa2dp-1, 0x1.bc2860d22477p-3 },
        { 0x1.886e6037841edp-1, 0x1.1058bc8a07ee1p-2 },
        { 0x1.767dcf5534862p-1, 0x1.4043057b6ee09p-2 },
    };
    f32 x = 1.0f - u;
    if (!(x > 0 && x <= 1)) return -c_logf(x) / rate;
    u32 bits = f32_to_u32(x);
    u32 offset = bits - 0x3f330000u;
    u32 index = (offset >> 19) & 15u;
    i32 k = (i32)offset >> 23;
    f64 z = u32_to_f32(bits - (offset & 0xff800000u));
    f64 r = c_fma(z, bins[index].inv_c, -1.0);
    f64 base = c_fma((f64)k, 0x1.62e42fefa39efp-1, bins[index].log_c);
    f64 rr = r * r;
    f64 p = c_fma(0x1.5575b0be00b6ap-2, r, -0x1.ffffef20a4123p-2);
    p = c_fma(-0x1.00ea348b88334p-2, rr, p);
    f32 log_x = (f32)c_fma(p, rr, base + r);
    return -log_x / rate;
}
#endif

/* ============================================================================
 * Discrete Sampling
 * ============================================================================ */

i32 pbrt_sample_discrete(const Float *weights, i32 n, Float u, Float *pmf, Float *u_remapped) {
    if (n <= 0) {
        if (pmf) *pmf = PBRT_F(0.0);
        return -1;
    }
    Float sum_w = PBRT_F(0.0);
    for (i32 i = 0; i < n; ++i) sum_w += weights[i];
    if (sum_w <= PBRT_F(0.0)) {
        if (pmf) *pmf = PBRT_F(0.0);
        return -1;
    }

    Float up = u * sum_w;
    if (up == sum_w) up = pbrt_next_float_down(up);

    i32 offset = 0;
    Float sum = PBRT_F(0.0);
    while (sum + weights[offset] <= up) {
        sum += weights[offset++];
        if (offset >= n - 1) break;
    }

    if (pmf) *pmf = weights[offset] / sum_w;
    if (u_remapped)
        *u_remapped = cf_min((up - sum) / weights[offset], PBRT_ONE_MINUS_EPS);
    return offset;
}

/* Last entry <= x in a sorted array of n >= 16 candidates. The caller can
 * narrow the inclusive range with a CDF LUT. Ties must skip zero-mass runs. */
#ifdef PBRT_FLOAT_AS_DOUBLE
PBRT_INLINE i32 last_le_window(const Float *v, i32 n, Float x, usize lo, usize hi) {
    (void)n;
    while (lo < hi) {
        usize mid = lo + (hi - lo + 1) / 2;
        if (v[mid] <= x) lo = mid;
        else hi = mid - 1;
    }
    return (i32)lo;
}
#else
PBRT_INLINE i32 last_le_window(const f32 *v, i32 n, f32 x, usize lo, usize hi) {
    for (usize span = hi - lo; span >= 16; span >>= 1) {
        usize mid = lo + (span + 1) / 2;
        lo = v[mid] <= x ? mid : lo;
    }
    /* The answer is now in [lo, lo+15]. Slide left at the end of the
     * array so both unaligned loads stay in bounds, even for lo == n-1. */
    usize start = usize_min(lo, (usize)n - 16);
    f32x8 a, b;
    __builtin_memcpy(&a, v + start, sizeof(a));
    __builtin_memcpy(&b, v + start + 8, sizeof(b));
#if defined(__AVX__)
    u32 m0 = (u32)__builtin_ia32_movmskps256(__builtin_bit_cast(f32x8, a <= x));
    u32 m1 = (u32)__builtin_ia32_movmskps256(__builtin_bit_cast(f32x8, b <= x));
    i32 count = __builtin_popcount(m0 | (m1 << 8));
#else
    /* Clang vector comparisons produce -1 for each true lane. */
    i32 count = -__builtin_reduce_add((a <= x) + (b <= x));
#endif
    return i32_clamp((i32)start + count - 1, (i32)lo, (i32)hi);
}
#endif

PBRT_INLINE i32 sorted_interval(const Float *nodes, i32 n, Float x) {
    if (n < 17) return (i32)pbrt_find_interval((usize)n, nodes, x);
    return last_le_window(nodes, n - 1, x, 0, (usize)n - 2);
}

/* ============================================================================
 * Catmull-Rom Splines (Exact pbrt-v4 Newton-Bisection)
 * ============================================================================ */

bool pbrt_catmull_rom_weights(const Float *nodes, i32 n, Float x, i32 *offset, Float weights[4]) {
    if (n < 2 || !(x >= nodes[0] && x <= nodes[n - 1]))
        return false;

    i32 idx = sorted_interval(nodes, n, x);
    *offset = idx - 1;
    Float x0 = nodes[idx], x1 = nodes[idx + 1];

    Float t = (x - x0) / (x1 - x0);
    Float t2 = t * t, t3 = t2 * t;

    weights[1] = PBRT_F(2.0) * t3 - PBRT_F(3.0) * t2 + PBRT_F(1.0);
    weights[2] = -PBRT_F(2.0) * t3 + PBRT_F(3.0) * t2;

    if (idx > 0) {
        Float w0 = (t3 - PBRT_F(2.0) * t2 + t) * (x1 - x0) / (x1 - nodes[idx - 1]);
        weights[0] = -w0;
        weights[2] += w0;
    } else {
        Float w0 = t3 - PBRT_F(2.0) * t2 + t;
        weights[0] = PBRT_F(0.0);
        weights[1] -= w0;
        weights[2] += w0;
    }

    if (idx + 2 < n) {
        Float w3 = (t3 - t2) * (x1 - x0) / (nodes[idx + 2] - x0);
        weights[1] -= w3;
        weights[3] = w3;
    } else {
        Float w3 = t3 - t2;
        weights[1] -= w3;
        weights[2] += w3;
        weights[3] = PBRT_F(0.0);
    }
    return true;
}

Float pbrt_catmull_rom_eval(const Float *nodes, const Float *values, i32 n, Float x) {
    if (n < 2 || !(x >= nodes[0] && x <= nodes[n - 1]))
        return PBRT_F(0.0);
    i32 idx = sorted_interval(nodes, n, x);
    Float x0 = nodes[idx], x1 = nodes[idx + 1];
    Float f0 = values[idx], f1 = values[idx + 1];
    Float width = x1 - x0;
    Float d0 = (idx > 0) ? width * (f1 - values[idx - 1]) / (x1 - nodes[idx - 1]) : (f1 - f0);
    Float d1 = (idx + 2 < n) ? width * (values[idx + 2] - f0) / (nodes[idx + 2] - x0) : (f1 - f0);
    Float t = (x - x0) / width;
    Float t2 = t * t, t3 = t2 * t;
    return (PBRT_F(2.0) * t3 - PBRT_F(3.0) * t2 + PBRT_F(1.0)) * f0 + (-PBRT_F(2.0) * t3 + PBRT_F(3.0) * t2) * f1 +
           (t3 - PBRT_F(2.0) * t2 + t) * d0 + (t3 - t2) * d1;
}

Float pbrt_integrate_catmull_rom(const Float *nodes, const Float *f, i32 n, Float *cdf) {
    Float sum = PBRT_F(0.0);
    cdf[0] = PBRT_F(0.0);
    for (i32 i = 0; i < n - 1; ++i) {
        Float x0 = nodes[i], x1 = nodes[i + 1];
        Float f0 = f[i], f1 = f[i + 1];
        Float width = x1 - x0;
        Float d0 = (i > 0) ? width * (f1 - f[i - 1]) / (x1 - nodes[i - 1]) : (f1 - f0);
        Float d1 = (i + 2 < n) ? width * (f[i + 2] - f0) / (nodes[i + 2] - x0) : (f1 - f0);
        sum += width * ((f0 + f1) * PBRT_F(0.5) + (d0 - d1) * (PBRT_F(1.0) / PBRT_F(12.0)));
        cdf[i + 1] = sum;
    }
    return sum;
}

Float pbrt_invert_catmull_rom(const Float *nodes, const Float *f, i32 n, Float u) {
    if (!(u > f[0])) return nodes[0];
    if (!(u < f[n - 1])) return nodes[n - 1];

    i32 i = (i32)pbrt_find_interval((usize)n, f, u);
    Float x0 = nodes[i], x1 = nodes[i + 1];
    Float f0 = f[i], f1 = f[i + 1];
    Float width = x1 - x0;
    Float d0 = (i > 0) ? width * (f1 - f[i - 1]) / (x1 - nodes[i - 1]) : (f1 - f0);
    Float d1 = (i + 2 < n) ? width * (f[i + 2] - f0) / (nodes[i + 2] - x0) : (f1 - f0);

    /* Newton-Bisection on [0, 1] matching pbrt-v4 */
    Float a = PBRT_F(0.0), b = PBRT_F(1.0);
    Float fa = f0 - u;
    Float fb = f1 - u;
    if (cf_fabs(fa) < PBRT_F(1e-6)) return x0;
    if (cf_fabs(fb) < PBRT_F(1e-6)) return x1;
    bool start_neg = fa < PBRT_F(0.0);
    Float t = (fb != fa) ? (-fa / (fb - fa)) : PBRT_F(0.5);

    for (i32 iter = 0; iter < 64; ++iter) {
        if (!(t > a && t < b)) t = PBRT_F(0.5) * (a + b);
        Float t2 = t * t, t3 = t2 * t;
        Float fhat = (PBRT_F(2.0) * t3 - PBRT_F(3.0) * t2 + PBRT_F(1.0)) * f0 + (-PBRT_F(2.0) * t3 + PBRT_F(3.0) * t2) * f1 +
                   (t3 - PBRT_F(2.0) * t2 + t) * d0 + (t3 - t2) * d1;
        Float df = (PBRT_F(6.0) * t2 - PBRT_F(6.0) * t) * f0 + (-PBRT_F(6.0) * t2 + PBRT_F(6.0) * t) * f1 +
                 (PBRT_F(3.0) * t2 - PBRT_F(4.0) * t + PBRT_F(1.0)) * d0 + (PBRT_F(3.0) * t2 - PBRT_F(2.0) * t) * d1;
        Float err = fhat - u;
        if (start_neg == (err < PBRT_F(0.0))) a = t;
        else                           b = t;
        if ((b - a) < PBRT_F(1e-6) || cf_fabs(err) < PBRT_F(1e-6)) break;
        t = (df != PBRT_F(0.0)) ? (t - err / df) : (PBRT_F(0.5) * (a + b));
    }
    return x0 + t * width;
}

static Float cr_solve_segment(Float f0, Float f1, Float d0, Float d1, Float u_scaled, Float *out_fhat) {
    Float c2 = PBRT_F(0.5) * d0;
    Float c3 = (PBRT_F(1.0) / PBRT_F(3.0)) * (-PBRT_F(2.0) * d0 - d1) + f1 - f0;
    Float c4 = PBRT_F(0.25) * (d0 + d1) + PBRT_F(0.5) * (f0 - f1);
    Float df2 = -PBRT_F(2.0) * d0 - d1 + PBRT_F(3.0) * (f1 - f0);
    Float df3 = d0 + d1 + PBRT_F(2.0) * (f0 - f1);

    Float a = PBRT_F(0.0), b = PBRT_F(1.0);
    Float fa = -u_scaled;
    Float fb = pbrt_poly4(PBRT_F(1.0), PBRT_F(0.0), f0, c2, c3, c4) - u_scaled;
    if (cf_fabs(fa) < PBRT_F(1e-6)) {
        if (out_fhat) *out_fhat = f0;
        return PBRT_F(0.0);
    }
    if (cf_fabs(fb) < PBRT_F(1e-6)) {
        if (out_fhat) *out_fhat = f1;
        return PBRT_F(1.0);
    }
    bool start_neg = fa < PBRT_F(0.0);
    Float t = (fb != fa) ? (-fa / (fb - fa)) : PBRT_F(0.5);
    Float fhat = f0;

    for (i32 iter = 0; iter < 64; ++iter) {
        if (!(t > a && t < b)) t = PBRT_F(0.5) * (a + b);
        Float Fhat = pbrt_poly4(t, PBRT_F(0.0), f0, c2, c3, c4);
        fhat = pbrt_poly3(t, f0, d0, df2, df3);
        Float err = Fhat - u_scaled;
        if (start_neg == (err < PBRT_F(0.0))) a = t;
        else                           b = t;
        if ((b - a) < PBRT_F(1e-6) || cf_fabs(err) < PBRT_F(1e-6)) break;
        t = (fhat != PBRT_F(0.0)) ? (t - err / fhat) : (PBRT_F(0.5) * (a + b));
    }
    if (out_fhat) *out_fhat = fhat;
    return t;
}

Float pbrt_sample_catmull_rom(const Float *nodes, const Float *f, const Float *cdf, i32 n,
                            Float u, Float *fval, Float *pdf) {
    Float maximum = cdf[n - 1];
    u *= maximum;
    i32 i = (i32)pbrt_find_interval((usize)n, cdf, u);

    Float x0 = nodes[i], x1 = nodes[i + 1];
    Float f0 = f[i], f1 = f[i + 1];
    Float width = x1 - x0;
    Float d0 = (i > 0) ? width * (f1 - f[i - 1]) / (x1 - nodes[i - 1]) : (f1 - f0);
    Float d1 = (i + 2 < n) ? width * (f[i + 2] - f0) / (nodes[i + 2] - x0) : (f1 - f0);
    Float u_scaled = (u - cdf[i]) / width;

    Float fhat = PBRT_F(0.0);
    Float t = cr_solve_segment(f0, f1, d0, d1, u_scaled, &fhat);
    if (fval) *fval = fhat;
    if (pdf) *pdf = (maximum > PBRT_F(0.0)) ? (fhat / maximum) : PBRT_F(0.0);
    return x0 + width * t;
}

static Float cr2d_interp_row(const Float *arr, i32 n2, i32 offset, const Float w[4], i32 idx) {
    Float v = PBRT_F(0.0);
    for (i32 i = 0; i < 4; ++i) {
        if (w[i] != PBRT_F(0.0))
            v += arr[(offset + i) * n2 + idx] * w[i];
    }
    return v;
}

Float pbrt_sample_catmull_rom_2d(const Float *nodes1, i32 n1, const Float *nodes2, i32 n2,
                               const Float *values, const Float *cdf, Float alpha, Float u,
                               Float *fval, Float *pdf) {
    i32 offset = 0;
    Float weights[4];
    if (!pbrt_catmull_rom_weights(nodes1, n1, alpha, &offset, weights)) {
        if (fval) *fval = PBRT_F(0.0);
        if (pdf) *pdf = PBRT_F(0.0);
        return PBRT_F(0.0);
    }

    Float maximum = cr2d_interp_row(cdf, n2, offset, weights, n2 - 1);
    u *= maximum;

    /* Binary search interpolated CDF */
    isize size = (isize)n2 - 2;
    isize first = 1;
    while (size > 0) {
        usize half = (usize)size >> 1;
        usize mid = (usize)first + half;
        if (cr2d_interp_row(cdf, n2, offset, weights, (i32)mid) <= u) {
            first = (isize)mid + 1;
            size -= (isize)half + 1;
        } else {
            size = (isize)half;
        }
    }
    i32 idx = i32_clamp((i32)(first - 1), 0, n2 - 2);

    Float f0 = cr2d_interp_row(values, n2, offset, weights, idx);
    Float f1 = cr2d_interp_row(values, n2, offset, weights, idx + 1);
    Float x0 = nodes2[idx], x1 = nodes2[idx + 1];
    Float width = x1 - x0;

    Float u_scaled = (u - cr2d_interp_row(cdf, n2, offset, weights, idx)) / width;
    Float d0 = (idx > 0)
                 ? width * (f1 - cr2d_interp_row(values, n2, offset, weights, idx - 1)) /
                       (x1 - nodes2[idx - 1])
                 : (f1 - f0);
    Float d1 = (idx + 2 < n2)
                 ? width * (cr2d_interp_row(values, n2, offset, weights, idx + 2) - f0) /
                       (nodes2[idx + 2] - x0)
                 : (f1 - f0);

    Float fhat = PBRT_F(0.0);
    Float t = cr_solve_segment(f0, f1, d0, d1, u_scaled, &fhat);
    if (fval) *fval = fhat;
    if (pdf) *pdf = (maximum > PBRT_F(0.0)) ? (fhat / maximum) : PBRT_F(0.0);
    return x0 + width * t;
}

/* ============================================================================
 * PiecewiseConstant1D & PiecewiseConstant2D
 * ============================================================================ */

#define PBRT_PC1D_LUT_BINS 128

static bool pc1d_use_lut(i32 n) { return n >= 64 && n <= 65535; }

static void pc1d_build(PiecewiseConstant1D *d, const Float *f, i32 n, Float min_val, Float max_val) {
    d->n = n;
    d->min_val = min_val;
    d->max_val = max_val;
    for (i32 i = 0; i < n; ++i) d->func[i] = cf_fabs(f[i]);
    d->cdf[0] = PBRT_F(0.0);
    Float span = max_val - min_val;
    for (i32 i = 1; i <= n; ++i)
        d->cdf[i] = d->cdf[i - 1] + d->func[i - 1] * span / (Float)n;
    d->func_int = d->cdf[n];
    if (d->func_int == PBRT_F(0.0)) {
        for (i32 i = 1; i <= n; ++i) d->cdf[i] = (Float)i / (Float)n;
    } else {
        for (i32 i = 1; i <= n; ++i) d->cdf[i] /= d->func_int;
    }
    if (d->cdf_lut) {
        d->cdf_lut[0] = 0;
        constexpr Float inv_bins = PBRT_F(1.0) / (Float)PBRT_PC1D_LUT_BINS;
        for (i32 b = 1; b < PBRT_PC1D_LUT_BINS; ++b)
            d->cdf_lut[b] = (u16)pbrt_find_interval((usize)(n + 1), d->cdf, (Float)b * inv_bins);
        d->cdf_lut[PBRT_PC1D_LUT_BINS] = (u16)(n - 1);
    }
}

void pbrt_pc1d_init(PiecewiseConstant1D *d, const Float *f, i32 n, Float min_val, Float max_val) {
    d->func = sys_alloc((usize)n * sizeof(Float));
    d->cdf = sys_alloc(((usize)n + 1) * sizeof(Float));
    d->cdf_lut = pc1d_use_lut(n) ? sys_alloc((PBRT_PC1D_LUT_BINS + 1) * sizeof(u16)) : nullptr;
    pc1d_build(d, f, n, min_val, max_val);
}

void pbrt_pc1d_destroy(PiecewiseConstant1D *d) {
    sys_free(d->func);
    sys_free(d->cdf);
    sys_free(d->cdf_lut);
    d->func = nullptr;
    d->cdf = nullptr;
    d->cdf_lut = nullptr;
    d->n = 0;
}

Float pbrt_pc1d_sample(const PiecewiseConstant1D *d, Float u, Float *pdf, i32 *offset) {
    i32 o;
    const Float *cdf = d->cdf;
    if (PBRT_LIKELY(d->cdf_lut != nullptr && u >= PBRT_F(0.0) && u < PBRT_F(1.0))) {
        i32 b = (i32)(u * (Float)PBRT_PC1D_LUT_BINS);
        if (PBRT_UNLIKELY(b >= PBRT_PC1D_LUT_BINS)) b = PBRT_PC1D_LUT_BINS - 1;
        usize lo = d->cdf_lut[b];
        usize hi = d->cdf_lut[b + 1];
        o = last_le_window(cdf, d->n, u, lo, hi);
    } else if (d->n >= 16) {
        o = last_le_window(cdf, d->n, u, 0, (usize)d->n - 1);
    } else {
        o = (i32)pbrt_find_interval((usize)(d->n + 1), cdf, u);
    }
    if (offset) *offset = o;
    Float du = u - cdf[o];
    Float span = cdf[o + 1] - cdf[o];
    if (span > PBRT_F(0.0)) du /= span;
    if (pdf) *pdf = d->func_int > PBRT_F(0.0) ? d->func[o] / d->func_int : PBRT_F(0.0);
    Float t = ((Float)o + du) / (Float)d->n;
    return (1 - t) * d->min_val + t * d->max_val;
}

Float pbrt_pc1d_pdf(const PiecewiseConstant1D *d, Float x) {
    if (x < d->min_val || x > d->max_val || d->func_int == PBRT_F(0.0)) return PBRT_F(0.0);
    i32 o = i32_clamp((i32)((x - d->min_val) / (d->max_val - d->min_val) * (Float)d->n), 0, d->n - 1);
    return d->func[o] / d->func_int;
}

bool pbrt_pc1d_invert(const PiecewiseConstant1D *d, Float x, Float *u_out) {
    if (x < d->min_val || x > d->max_val) return false;
    Float c = (x - d->min_val) / (d->max_val - d->min_val) * (Float)d->n;
    i32 o = i32_clamp((i32)c, 0, d->n - 1);
    Float delta = c - (Float)o;
    *u_out = cf_lerp(delta, d->cdf[o], d->cdf[o + 1]);
    return true;
}

void pbrt_pc2d_init(PiecewiseConstant2D *d, const Float *data, i32 nu, i32 nv, Bounds2f domain) {
    d->domain = domain;
    d->nu = nu;
    d->nv = nv;
    /* One owner for row headers, contiguous float32 CDFs, densities and LUTs. */
    usize rows = (usize)nv, cols = (usize)nu;
    usize lut_stride = pc1d_use_lut(nu) ? PBRT_PC1D_LUT_BINS + 1 : 0;
    d->p_cond_v = sys_alloc(rows * (sizeof(PiecewiseConstant1D) +
                                  (2 * cols + 1) * sizeof(Float) + lut_stride * sizeof(u16)));
    Float *cdf = (Float *)(d->p_cond_v + rows);
    Float *func = cdf + rows * (cols + 1);
    u16 *lut = (u16 *)(func + rows * cols);
    Float *marginal_func = sys_alloc(rows * sizeof(Float));
    for (i32 v = 0; v < nv; ++v) {
        PiecewiseConstant1D *row = &d->p_cond_v[v];
        row->cdf = cdf + v * (cols + 1);
        row->func = func + v * cols;
        row->cdf_lut = lut_stride ? lut + v * lut_stride : nullptr;
        pc1d_build(row, data + v * cols, nu, domain.pmin.x, domain.pmax.x);
        marginal_func[v] = d->p_cond_v[v].func_int;
    }
    pbrt_pc1d_init(&d->p_marginal, marginal_func, nv, domain.pmin.y, domain.pmax.y);
    sys_free(marginal_func);
}

void pbrt_pc2d_destroy(PiecewiseConstant2D *d) {
    sys_free(d->p_cond_v);
    pbrt_pc1d_destroy(&d->p_marginal);
    d->p_cond_v = nullptr;
    d->nu = d->nv = 0;
}

Vec2f pbrt_pc2d_sample(const PiecewiseConstant2D *d, Vec2f u, Float *pdf, Point2i *offset) {
    Float pdf0 = PBRT_F(0.0), pdf1 = PBRT_F(0.0);
    i32 iv = 0, iu = 0;
    Float d1 = pbrt_pc1d_sample(&d->p_marginal, u.y, &pdf1, &iv);
    Float d0 = pbrt_pc1d_sample(&d->p_cond_v[iv], u.x, &pdf0, &iu);
    if (pdf) *pdf = pdf0 * pdf1;
    if (offset) *offset = (Point2i){ iu, iv };
    /* v4 returns the rounded coordinates unchanged, even at a cell boundary. */
    return (Vec2f){ d0, d1 };
}

Float pbrt_pc2d_pdf(const PiecewiseConstant2D *d, Vec2f p) {
    Vec2f pp = bounds2f_offset(d->domain, p);
    if (pp.x < PBRT_F(0.0) || pp.x > PBRT_F(1.0) || pp.y < PBRT_F(0.0) || pp.y > PBRT_F(1.0)) return PBRT_F(0.0);
    if (d->p_marginal.func_int == PBRT_F(0.0)) return PBRT_F(0.0);
    i32 iu = i32_clamp((i32)(pp.x * (Float)d->nu), 0, d->nu - 1);
    i32 iv = i32_clamp((i32)(pp.y * (Float)d->nv), 0, d->nv - 1);
    return d->p_cond_v[iv].func[iu] / d->p_marginal.func_int;
}

bool pbrt_pc2d_invert(const PiecewiseConstant2D *d, Vec2f p, Vec2f *u_out) {
    Float uy = PBRT_F(0.0);
    if (!pbrt_pc1d_invert(&d->p_marginal, p.y, &uy)) return false;
    Vec2f pp = bounds2f_offset(d->domain, p);
    i32 iv = i32_clamp((i32)(pp.y * (Float)d->nv), 0, d->nv - 1);
    Float ux = PBRT_F(0.0);
    if (!pbrt_pc1d_invert(&d->p_cond_v[iv], p.x, &ux)) return false;
    *u_out = (Vec2f){ ux, uy };
    return true;
}

/* ============================================================================
 * AliasTable (Vose's Algorithm, exact pbrt-v4)
 * ============================================================================ */

typedef struct AliasOutcome {
    Float p_hat;
    i32 index;
} AliasOutcome;

void pbrt_alias_init(AliasTable *t, const Float *weights, i32 n) {
    t->n = n;
    t->bins = (AliasBin *)sys_alloc_zero((usize)n * sizeof(AliasBin));
    if (n <= 0) return;

    /* v4 accumulates from a double zero and assigns the result to Float
     * before computing any probability or balancing the work lists. */
    f64 total = 0.0;
    for (i32 i = 0; i < n; ++i) total += (f64)weights[i];
    Float sum = (Float)total;
    if (sum <= 0.0) {
        for (i32 i = 0; i < n; ++i) {
            t->bins[i].p = PBRT_F(1.0) / (Float)n;
            t->bins[i].q = PBRT_F(1.0);
            t->bins[i].alias = -1;
        }
        return;
    }

    /* As in v4, the rounded Float sum is the divisor even on overflow. */
    for (i32 i = 0; i < n; ++i)
        t->bins[i].p = weights[i] / sum;

    AliasOutcome *under = (AliasOutcome *)sys_alloc((usize)n * sizeof(AliasOutcome));
    AliasOutcome *over  = (AliasOutcome *)sys_alloc((usize)n * sizeof(AliasOutcome));
    i32 n_under = 0, n_over = 0;

    for (i32 i = 0; i < n; ++i) {
        Float p_hat = t->bins[i].p * (Float)n;
        if (p_hat < PBRT_F(1.0)) under[n_under++] = (AliasOutcome){ p_hat, i };
        else              over[n_over++]   = (AliasOutcome){ p_hat, i };
    }

    while (n_under > 0 && n_over > 0) {
        AliasOutcome un = under[--n_under];
        AliasOutcome ov = over[--n_over];
        t->bins[un.index].q = un.p_hat;
        t->bins[un.index].alias = ov.index;
        Float p_excess = un.p_hat + ov.p_hat - PBRT_F(1.0);
        if (p_excess < PBRT_F(1.0)) under[n_under++] = (AliasOutcome){ p_excess, ov.index };
        else                 over[n_over++]   = (AliasOutcome){ p_excess, ov.index };
    }

    while (n_over > 0) {
        AliasOutcome ov = over[--n_over];
        t->bins[ov.index].q = PBRT_F(1.0);
        t->bins[ov.index].alias = -1;
    }
    while (n_under > 0) {
        AliasOutcome un = under[--n_under];
        t->bins[un.index].q = PBRT_F(1.0);
        t->bins[un.index].alias = -1;
    }

    sys_free(under);
    sys_free(over);
}

void pbrt_alias_destroy(AliasTable *t) {
    sys_free(t->bins);
    t->bins = nullptr;
    t->n = 0;
}

i32 pbrt_alias_sample(const AliasTable *t, Float u, Float *pmf, Float *u_remapped) {
    /* Use the same rounded product for both the bin and the residual.
     * Contracting only the subtraction can even make the residual negative
     * when u*n rounds up to the next integer. */
    Float scaled = u * (Float)t->n;
    i32 offset = i32_min((i32)scaled, t->n - 1);
    Float up = cf_min(scaled - (Float)offset, PBRT_ONE_MINUS_EPS);
    if (up < t->bins[offset].q) {
        if (pmf) *pmf = t->bins[offset].p;
        if (u_remapped) *u_remapped = cf_min(up / t->bins[offset].q, PBRT_ONE_MINUS_EPS);
        return offset;
    } else {
        i32 alias = t->bins[offset].alias;
        if (alias < 0) alias = offset;
        if (pmf) *pmf = t->bins[alias].p;
        if (u_remapped) {
            Float denom = PBRT_F(1.0) - t->bins[offset].q;
            *u_remapped = denom > PBRT_F(0.0) ? cf_min((up - t->bins[offset].q) / denom, PBRT_ONE_MINUS_EPS) : PBRT_F(0.0);
        }
        return alias;
    }
}

/* ============================================================================
 * PiecewiseLinear2D (dim = 0..3, exact pbrt-v4 for MeasuredBxDF RGL)
 * ============================================================================ */

PBRT_INLINE Float pl2d_lookup2(const PiecewiseLinear2D *pl, const Float *data, u32 size,
                            const Float *w) {
    u32 dp = pl->param_strides[0] * size, dt = pl->param_strides[1] * size;
    if (!dp) return cf_fma(data[0], w[2], data[dt] * w[3]);
    Float a = cf_fma(data[0], w[0], data[dp] * w[1]);
    Float b = cf_fma(data[dt], w[0], data[dt + dp] * w[1]);
    return cf_fma(a, w[2], b * w[3]);
}

PBRT_INLINE Float pl2d_lookup(const PiecewiseLinear2D *pl, const Float *data, u32 i0, u32 size,
                           const Float *w, i32 dim) {
    data += i0;
    if (dim == 0) return data[0];
    if (dim == 1) return cf_fma(data[0], w[0], data[pl->param_strides[0] * size] * w[1]);
    Float a = pl2d_lookup2(pl, data, size, w);
    if (dim == 2) return a;
    Float b = pl2d_lookup2(pl, data + pl->param_strides[2] * size, size, w);
    return cf_fma(a, w[4], b * w[5]);
}

PBRT_INLINE u32 pl2d_axis(const PiecewiseLinear2D *pl, i32 d, Float value, Float *w, bool sampling) {
    if (pl->param_size[d] <= 1) {
        w[0] = PBRT_F(1.0);
        w[1] = PBRT_F(0.0);
        return 0;
    }
    const Float *v = pl->param_values[d];
    u32 idx = (u32)sorted_interval(v, (i32)pl->param_size[d], value);
    Float p0 = v[idx], p1 = v[idx + 1];
    // v4 promotes knots before subtraction in Sample only.
    Float width = sampling ? p1 - p0 : (f32)p1 - (f32)p0;
    f32 t = width > 0 ? (f32)cf_clamp((value - p0) / width, PBRT_F(0.0), PBRT_F(1.0)) : 0.f;
    w[0] = 1.f - t;
    w[1] = t;
    return pl->param_strides[d] * idx;
}

static u32 pl2d_param_weights(const PiecewiseLinear2D *pl, const Float *params, Float pw[6], bool sampling) {
    u32 offset = 0;
    for (i32 d = 0; d < pl->dim; ++d)
        offset += pl2d_axis(pl, d, params[d], &pw[2 * d], sampling);
    return offset;
}

PL2DAngles pbrt_pl2d_angles(const PiecewiseLinear2D *pl, Float phi, Float theta) {
    PL2DAngles a;
    a.offset = pl2d_axis(pl, 0, phi, a.weights, false);
    a.offset += pl2d_axis(pl, 1, theta, a.weights + 2, false);
#ifdef PBRT_FLOAT_AS_DOUBLE
    pl2d_axis(pl, 0, phi, a.sample_weights, true);
    pl2d_axis(pl, 1, theta, a.sample_weights + 2, true);
#endif
    return a;
}

void pbrt_pl2d_init(PiecewiseLinear2D *pl, const Float *data, i32 x_size, i32 y_size,
                    i32 dim, const i32 *param_res, const Float *const *param_values,
                    bool normalize, bool build_cdf) {
    memset(pl, 0, sizeof(*pl));
    pl->dim = dim;
    pl->size_x = x_size;
    pl->size_y = y_size;
    pl->patch_size = (Vec2f){ 1.f / (f32)(x_size - 1), 1.f / (f32)(y_size - 1) };
    pl->inv_patch_size = (Vec2f){ (Float)(x_size - 1), (Float)(y_size - 1) };

    u32 slices = 1;
    for (i32 i = dim - 1; i >= 0; --i) {
        pl->param_size[i] = (u32)param_res[i];
        pl->param_values[i] = (Float *)sys_alloc((usize)param_res[i] * sizeof(Float));
        for (i32 k = 0; k < param_res[i]; ++k) pl->param_values[i][k] = (f32)param_values[i][k];
        pl->param_strides[i] = (param_res[i] > 1) ? slices : 0;
        slices *= pl->param_size[i];
    }

    usize n_values = (usize)x_size * (usize)y_size;
    pl->data = (Float *)sys_alloc((usize)slices * n_values * sizeof(Float));

    if (build_cdf) {
        pl->marginal_cdf = (Float *)sys_alloc((usize)slices * (usize)y_size * sizeof(Float));
        pl->conditional_cdf = (Float *)sys_alloc((usize)slices * n_values * sizeof(Float));

        Float *mcdf = pl->marginal_cdf;
        Float *ccdf = pl->conditional_cdf;
        Float *dout = pl->data;
        const Float *din = data;

        for (u32 s = 0; s < slices; ++s) {
            for (i32 y = 0; y < y_size; ++y) {
                f64 sum = 0.0;
                usize idx = (usize)y * (usize)x_size;
                ccdf[idx] = PBRT_F(0.0);
                for (i32 x = 0; x < x_size - 1; ++x, ++idx) {
                    sum += 0.5 * ((f64)(f32)din[idx] + (f64)(f32)din[idx + 1]);
                    ccdf[idx + 1] = (f32)sum;
                }
            }
            mcdf[0] = PBRT_F(0.0);
            f64 msum = 0.0;
            for (i32 y = 0; y < y_size - 1; ++y) {
                msum += 0.5 * ((f64)ccdf[(usize)(y + 1) * (usize)x_size - 1] +
                               (f64)ccdf[(usize)(y + 2) * (usize)x_size - 1]);
                mcdf[y + 1] = (f32)msum;
            }
            f32 inv_norm = mcdf[y_size - 1] > 0 ? 1.f / (f32)mcdf[y_size - 1] : 0.f;
            for (usize i = 0; i < n_values; ++i) ccdf[i] = (f32)ccdf[i] * inv_norm;
            for (i32 i = 0; i < y_size; ++i) mcdf[i] = (f32)mcdf[i] * inv_norm;
            for (usize i = 0; i < n_values; ++i) dout[i] = (f32)din[i] * inv_norm;

            mcdf += y_size;
            ccdf += n_values;
            dout += n_values;
            din  += n_values;
        }
    } else {
        Float *dout = pl->data;
        const Float *din = data;
        Float hprod = pl->inv_patch_size.x * pl->inv_patch_size.y;
        for (u32 s = 0; s < slices; ++s) {
            f32 norm = (f32)(1.f / hprod);
            if (normalize) {
                f64 sum = 0.0;
                for (i32 y = 0; y < y_size - 1; ++y) {
                    usize idx = (usize)y * (usize)x_size;
                    for (i32 x = 0; x < x_size - 1; ++x, ++idx) {
                        f32 avg = 0.25f * ((f32)din[idx] + (f32)din[idx + 1] +
                                           (f32)din[idx + (usize)x_size] + (f32)din[idx + (usize)x_size + 1]);
                        sum += (f64)avg;
                    }
                }
                norm = sum > 0.0 ? (f32)(1.0 / sum) : 0.f;
            }
            for (usize k = 0; k < n_values; ++k) dout[k] = (f32)din[k] * norm;
            din  += n_values;
            dout += n_values;
        }
    }
}

void pbrt_pl2d_destroy(PiecewiseLinear2D *pl) {
    for (i32 i = 0; i < 3; ++i) {
        sys_free(pl->param_values[i]);
        pl->param_values[i] = nullptr;
    }
    sys_free(pl->data);
    sys_free(pl->marginal_cdf);
    sys_free(pl->conditional_cdf);
    memset(pl, 0, sizeof(*pl));
}

typedef struct PL2DPatch {
    u32 index;
    Float wx[2], wy[2];
} PL2DPatch;

PBRT_INLINE PL2DPatch pl2d_patch(const PiecewiseLinear2D *pl, Vec2f pos) {
    Float px = cf_clamp(pos.x * pl->inv_patch_size.x, PBRT_F(0.0), pl->inv_patch_size.x);
    Float py = cf_clamp(pos.y * pl->inv_patch_size.y, PBRT_F(0.0), pl->inv_patch_size.y);
    i32 ox = i32_min((i32)px, pl->size_x - 2);
    i32 oy = i32_min((i32)py, pl->size_y - 2);
    if (ox < 0) ox = 0;
    if (oy < 0) oy = 0;

    Float w1x = px - (Float)ox, w1y = py - (Float)oy;
    Float w0x = PBRT_F(1.0) - w1x,   w0y = PBRT_F(1.0) - w1y;

    return (PL2DPatch){ (u32)(ox + oy * pl->size_x), {w0x, w1x}, {w0y, w1y} };
}

PBRT_INLINE Float pl2d_eval_impl(const PiecewiseLinear2D *pl, Vec2f pos, i32 dim,
                                  u32 slice_offset, const Float *pw) {
    PL2DPatch patch = pl2d_patch(pl, pos);
    u32 slice_size = (u32)(pl->size_x * pl->size_y);
    u32 index = patch.index + slice_offset * slice_size;

    Float v00 = pl2d_lookup(pl, pl->data, index, slice_size, pw, dim);
    Float v10 = pl2d_lookup(pl, pl->data + 1, index, slice_size, pw, dim);
    Float v01 = pl2d_lookup(pl, pl->data + pl->size_x, index, slice_size, pw, dim);
    Float v11 = pl2d_lookup(pl, pl->data + pl->size_x + 1, index, slice_size, pw, dim);

    Float hprod = pl->inv_patch_size.x * pl->inv_patch_size.y;
    Float a = cf_fma(patch.wx[0], v00, patch.wx[1] * v10);
    Float b = cf_fma(patch.wx[0], v01, patch.wx[1] * v11);
    return (f32)(cf_fma(patch.wy[0], a, patch.wy[1] * b) * hprod);
}

Float pbrt_pl2d_eval(const PiecewiseLinear2D *pl, Vec2f pos, const Float *params) {
    Float pw[6];
    u32 offset = pl2d_param_weights(pl, params, pw, false);
    return pl2d_eval_impl(pl, pos, pl->dim, offset, pw);
}

Float pbrt_pl2d_eval2(const PiecewiseLinear2D *pl, Vec2f pos, const PL2DAngles *angles) {
    return pl2d_eval_impl(pl, pos, 2, angles->offset, angles->weights);
}

PBRT_INLINE PLSample pl2d_sample_impl(const PiecewiseLinear2D *pl, Vec2f u, i32 dim,
                                  u32 slice_offset, const Float *pw) {
    Float sx = cf_clamp(u.x, PBRT_F(1.0) - PBRT_ONE_MINUS_EPS, PBRT_ONE_MINUS_EPS);
    Float sy = cf_clamp(u.y, PBRT_F(1.0) - PBRT_ONE_MINUS_EPS, PBRT_ONE_MINUS_EPS);

    u32 m_off = slice_offset * (u32)pl->size_y;
    /* Binary search marginal CDF: last idx where fetch_marginal(idx) < sy */
    isize sz = (isize)pl->size_y - 2, first = 1;
    while (sz > 0) {
        usize half = (usize)sz >> 1;
        usize mid = (usize)first + half;
        Float mv = (f32)pl2d_lookup(pl, pl->marginal_cdf, m_off + (u32)mid, (u32)pl->size_y, pw, dim);
        if (mv < sy) { first = (isize)mid + 1; sz -= (isize)half + 1; }
        else         { sz = (isize)half; }
    }
    u32 row = (u32)i32_clamp((i32)(first - 1), 0, pl->size_y - 2);
    sy -= (f32)pl2d_lookup(pl, pl->marginal_cdf, m_off + row, (u32)pl->size_y, pw, dim);

    u32 slice_size = (u32)(pl->size_x * pl->size_y);
    u32 off = row * (u32)pl->size_x + (slice_offset * slice_size);

    Float r0 = pl2d_lookup(pl, pl->conditional_cdf, off + (u32)pl->size_x - 1u, slice_size, pw, dim);
    Float r1 = pl2d_lookup(pl, pl->conditional_cdf, off + (u32)(pl->size_x * 2 - 1), slice_size, pw, dim);

    bool is_const = cf_fabs(r0 - r1) < 1e-4f * (r0 + r1);
    sy = is_const ? (PBRT_F(2.0) * sy) : (r0 - cf_safe_sqrt(r0 * r0 - PBRT_F(2.0) * sy * (r0 - r1)));
    Float rden = is_const ? (r0 + r1) : (r0 - r1);
    sy = (rden != PBRT_F(0.0)) ? (sy / rden) : PBRT_F(0.0);

    sx *= (PBRT_F(1.0) - sy) * r0 + sy * r1;

    sz = (isize)pl->size_x - 2; first = 1;
    while (sz > 0) {
        usize half = (usize)sz >> 1;
        usize mid = (usize)first + half;
        Float v0 = (f32)pl2d_lookup(pl, pl->conditional_cdf, off + (u32)mid, slice_size, pw, dim);
        Float v1 = (f32)pl2d_lookup(pl, pl->conditional_cdf + pl->size_x, off + (u32)mid, slice_size, pw, dim);
        if ((f32)((PBRT_F(1.0) - sy) * v0 + sy * v1) < sx) { first = (isize)mid + 1; sz -= (isize)half + 1; }
        else                                 { sz = (isize)half; }
    }
    u32 col = (u32)i32_clamp((i32)(first - 1), 0, pl->size_x - 2);
    {
        Float v0 = (f32)pl2d_lookup(pl, pl->conditional_cdf, off + col, slice_size, pw, dim);
        Float v1 = (f32)pl2d_lookup(pl, pl->conditional_cdf + pl->size_x, off + col, slice_size, pw, dim);
        sx -= (f32)((PBRT_F(1.0) - sy) * v0 + sy * v1);
    }

    off += col;
    Float v00 = pl2d_lookup(pl, pl->data, off, slice_size, pw, dim);
    Float v10 = pl2d_lookup(pl, pl->data + 1, off, slice_size, pw, dim);
    Float v01 = pl2d_lookup(pl, pl->data + pl->size_x, off, slice_size, pw, dim);
    Float v11 = pl2d_lookup(pl, pl->data + pl->size_x + 1, off, slice_size, pw, dim);
    Float c0 = cf_fma(PBRT_F(1.0) - sy, v00, sy * v01);
    Float c1 = cf_fma(PBRT_F(1.0) - sy, v10, sy * v11);

    is_const = cf_fabs(c0 - c1) < 1e-4f * (c0 + c1);
    sx = is_const ? (PBRT_F(2.0) * sx) : (c0 - cf_safe_sqrt(c0 * c0 - PBRT_F(2.0) * sx * (c0 - c1)));
    Float cden = is_const ? (c0 + c1) : (c0 - c1);
    sx = (cden != PBRT_F(0.0)) ? (sx / cden) : PBRT_F(0.0);

    Float hprod = pl->inv_patch_size.x * pl->inv_patch_size.y;
    return (PLSample){
        { ((Float)col + sx) * pl->patch_size.x, ((Float)row + sy) * pl->patch_size.y },
        ((PBRT_F(1.0) - sx) * c0 + sx * c1) * hprod
    };
}

PLSample pbrt_pl2d_sample(const PiecewiseLinear2D *pl, Vec2f u, const Float *params) {
    Float pw[6];
    u32 offset = pl2d_param_weights(pl, params, pw, true);
    return pl2d_sample_impl(pl, u, pl->dim, offset, pw);
}

PLSample pbrt_pl2d_sample2(const PiecewiseLinear2D *pl, Vec2f u, const PL2DAngles *angles) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    return pl2d_sample_impl(pl, u, 2, angles->offset, angles->sample_weights);
#else
    return pl2d_sample_impl(pl, u, 2, angles->offset, angles->weights);
#endif
}

PBRT_INLINE PLSample pl2d_invert_impl(const PiecewiseLinear2D *pl, Vec2f sample, i32 dim,
                                  u32 slice_offset, const Float *pw) {
    Float sx = cf_clamp(sample.x * pl->inv_patch_size.x, PBRT_F(0.0), pl->inv_patch_size.x);
    Float sy = cf_clamp(sample.y * pl->inv_patch_size.y, PBRT_F(0.0), pl->inv_patch_size.y);
    i32 px = i32_min((i32)sx, pl->size_x - 2);
    i32 py = i32_min((i32)sy, pl->size_y - 2);
    if (px < 0) px = 0;
    if (py < 0) py = 0;
    sx -= (Float)px;
    sy -= (Float)py;

    u32 slice_size = (u32)(pl->size_x * pl->size_y);
    u32 off = (u32)(px + py * pl->size_x) + (slice_offset * slice_size);

    Float v00 = pl2d_lookup(pl, pl->data, off, slice_size, pw, dim);
    Float v10 = pl2d_lookup(pl, pl->data + 1, off, slice_size, pw, dim);
    Float v01 = pl2d_lookup(pl, pl->data + pl->size_x, off, slice_size, pw, dim);
    Float v11 = pl2d_lookup(pl, pl->data + pl->size_x + 1, off, slice_size, pw, dim);

    Float w0x = PBRT_F(1.0) - sx, w0y = PBRT_F(1.0) - sy;
    Float c0 = cf_fma(w0y, v00, sy * v01);
    Float c1 = cf_fma(w0y, v10, sy * v11);
    Float pdf = cf_fma(w0x, c0, sx * c1);

    sx *= c0 + PBRT_F(0.5) * sx * (c1 - c0);
    Float v0 = pl2d_lookup(pl, pl->conditional_cdf, off, slice_size, pw, dim);
    Float v1 = pl2d_lookup(pl, pl->conditional_cdf + pl->size_x, off, slice_size, pw, dim);
    sx += (PBRT_F(1.0) - sy) * v0 + sy * v1;

    u32 row_off = (u32)(py * pl->size_x) + (slice_offset * slice_size);
    Float r0 = pl2d_lookup(pl, pl->conditional_cdf, row_off + (u32)pl->size_x - 1u, slice_size, pw, dim);
    Float r1 = pl2d_lookup(pl, pl->conditional_cdf, row_off + (u32)(pl->size_x * 2 - 1), slice_size, pw, dim);
    Float rinterp = (PBRT_F(1.0) - sy) * r0 + sy * r1;
    sx = (rinterp > PBRT_F(0.0)) ? (sx / rinterp) : PBRT_F(0.0);

    sy *= r0 + PBRT_F(0.5) * sy * (r1 - r0);
    u32 m_off = (u32)py + (slice_offset * (u32)pl->size_y);
    sy += pl2d_lookup(pl, pl->marginal_cdf, m_off, (u32)pl->size_y, pw, dim);

    Float hprod = pl->inv_patch_size.x * pl->inv_patch_size.y;
    return (PLSample){ { sx, sy }, pdf * hprod };
}

PLSample pbrt_pl2d_invert(const PiecewiseLinear2D *pl, Vec2f sample, const Float *params) {
    Float pw[6];
    u32 offset = pl2d_param_weights(pl, params, pw, false);
    return pl2d_invert_impl(pl, sample, pl->dim, offset, pw);
}

PLSample pbrt_pl2d_invert2(const PiecewiseLinear2D *pl, Vec2f sample, const PL2DAngles *angles) {
    return pl2d_invert_impl(pl, sample, 2, angles->offset, angles->weights);
}

/* Process the four corners of one spectral patch together. Keep the scalar
 * interpolation order phi, theta, wavelength, x, y (including FMA rounding). */
PBRT_INLINE Float4 pl2d_corners(const Float *p, i32 width) {
    return (Float4){p[0], p[1], p[width], p[width + 1]};
}

PBRT_INLINE Float4 pl2d_blend(Float4 a, Float4 b, const Float *w) {
    return __builtin_elementwise_fma(a, (Float4)w[0], b * w[1]);
}

PBRT_INLINE Float4 pl2d_angle_corners(const Float *p, i32 width, u32 dp, u32 dt, const Float *w) {
    Float4 a = pl2d_corners(p, width), b = pl2d_corners(p + dt, width);
    if (dp) {
        a = pl2d_blend(a, pl2d_corners(p + dp, width), w);
        b = pl2d_blend(b, pl2d_corners(p + dt + dp, width), w);
    }
    return pl2d_blend(a, b, w + 2);
}

Float4 pbrt_pl2d_eval_spectra(const PiecewiseLinear2D *pl, Vec2f pos,
                             const PL2DAngles *angles, Float4 lambda) {
    PL2DPatch patch = pl2d_patch(pl, pos);
    u32 slice_size = (u32)(pl->size_x * pl->size_y);
    u32 dp = pl->param_strides[0] * slice_size;
    u32 dt = pl->param_strides[1] * slice_size;
    u32 dl = pl->param_strides[2] * slice_size;
    const Float *base = pl->data + patch.index +
                      (usize)angles->offset * pl->param_size[2] * slice_size;
    Float4 corners[4];
    for (i32 i = 0; i < 4; ++i) {
        Float w[2];
        const Float *p = base + pl2d_axis(pl, 2, lambda[i], w, false) * slice_size;
        Float4 a = pl2d_angle_corners(p, pl->size_x, dp, dt, angles->weights);
        Float4 b = pl2d_angle_corners(p + dl, pl->size_x, dp, dt, angles->weights);
        corners[i] = pl2d_blend(a, b, w);
    }
    /* Transpose for spatial interpolation across all four wavelengths. */
    Float4 v[4];
    for (i32 k = 0; k < 4; ++k)
        v[k] = (Float4){corners[0][k], corners[1][k], corners[2][k], corners[3][k]};
    Float4 a = pl2d_blend(v[0], v[1], patch.wx);
    Float4 b = pl2d_blend(v[2], v[3], patch.wx);
    Float4 result = pl2d_blend(a, b, patch.wy) * (pl->inv_patch_size.x * pl->inv_patch_size.y);
    for (int i = 0; i < 4; ++i) result[i] = (f32)result[i];
    return result;
}

/* ============================================================================
 * Low-Discrepancy Primitives
 * ============================================================================ */

PBRT_INLINE u64 mul_hi64(u64 a, u64 b) {
    return (u64)(((__uint128_t)a * b) >> 64);
}

Float pbrt_radical_inverse(i32 base_index, u64 a) {
    if (base_index == 0) {
        constexpr u64 limit = (~0ULL) / 2ULL - 2ULL;
        Float inv_base_m = PBRT_F(1.0);
        u64 rev = 0;
        while (a && rev < limit) {
            rev = (rev << 1) | (a & 1ULL);
            inv_base_m *= PBRT_F(0.5);
            a >>= 1;
        }
        return cf_min((Float)rev * inv_base_m, PBRT_ONE_MINUS_EPS);
    }
    if (base_index == 1 && (a >> 63) == 0ULL) {
        constexpr u64 limit = (~0ULL) / 3ULL - 3ULL;
        constexpr Float inv_base = PBRT_F(1.0) / PBRT_F(3.0);
        Float inv_base_m = PBRT_F(1.0);
        u64 rev = 0;
        while (a && rev < limit) {
            u64 next = mul_hi64(a, 0xaaaaaaaaaaaaaaabULL) >> 1;
            u64 digit = a - next * 3ULL;
            rev = rev * 3ULL + digit;
            inv_base_m *= inv_base;
            a = next;
        }
        return cf_min((Float)rev * inv_base_m, PBRT_ONE_MINUS_EPS);
    }
    u32 base = (u32)g_primes[base_index];
    u64 limit = (~0ULL) / (u64)base - (u64)base;
    Float inv_base = PBRT_F(1.0) / (Float)base;
    Float inv_base_m = PBRT_F(1.0);
    u64 rev = 0;
    while (a && rev < limit) {
        u64 next = a / base;
        u64 digit = a - next * base;
        rev = rev * base + digit;
        inv_base_m *= inv_base;
        a = next;
    }
    return cf_min((Float)rev * inv_base_m, PBRT_ONE_MINUS_EPS);
}

u64 pbrt_inverse_radical_inverse(u64 inverse, i32 base, i32 n_digits) {
    u64 index = 0;
    for (i32 i = 0; i < n_digits; ++i) {
        u64 digit = inverse % (u64)base;
        inverse /= (u64)base;
        index = index * (u64)base + digit;
    }
    return index;
}

Float pbrt_owen_scrambled_radical_inverse(i32 base_index, u64 a, u32 hash) {
    u32 base = (u32)g_primes[base_index];
    u64 limit = (~0ULL) / (u64)base - (u64)base;
    Float inv_base = PBRT_F(1.0) / (Float)base;
    Float inv_base_m = PBRT_F(1.0);
    u64 rev = 0;
    while (PBRT_F(1.0) - inv_base_m < PBRT_F(1.0) && rev < limit) {
        u64 next = a / base;
        u32 digit = (u32)(a - next * base);
        u32 digit_hash = (u32)pbrt_mix_bits((u64)hash ^ rev);
        digit = (u32)pbrt_permutation_element(digit, base, digit_hash);
        rev = rev * base + digit;
        inv_base_m *= inv_base;
        a = next;
    }
    return cf_min(inv_base_m * (Float)rev, PBRT_ONE_MINUS_EPS);
}

PBRT_INLINE u32 fast_owen_from_reversed(u32 v, u32 seed) {
    v ^= v * 0x3d20adeau;
    v += seed;
    v *= (seed >> 16) | 1u;
    v ^= v * 0x05526c56u;
    v ^= v * 0x53a22864u;
    return pbrt_reverse_bits32(v);
}

u32 pbrt_fast_owen_scramble(u32 v, u32 seed) {
    return fast_owen_from_reversed(pbrt_reverse_bits32(v), seed);
}

u32 pbrt_owen_scramble(u32 v, u32 seed) {
    if (seed & 1u) v ^= (1u << 31);
    for (i32 b = 1; b < 32; ++b) {
        u32 mask = (~0u) << (32 - b);
        if (((u32)pbrt_mix_bits((u64)(v & mask) ^ (u64)seed)) & (1u << b))
            v ^= (1u << (31 - b));
    }
    return v;
}

/* Bit-exact O(1) reversed-bit Sobol dim 1 transform (period-32 Sierpinski/SOS mod 2) */
PBRT_INLINE u32 sobol_dim1_reversed(u64 a) {
    u32 u = (u32)a ^ (u32)(a >> 32);
    u ^= (u >> 1) & 0x55555555u;
    u ^= (u >> 2) & 0x33333333u;
    u ^= (u >> 4) & 0x0f0f0f0fu;
    u ^= (u >> 8) & 0x00ff00ffu;
    u ^= (u >> 16);
    return u;
}

PBRT_INLINE Float sobol_randomize_to_f32(u32 v, PbrtRandomizeStrategy strategy, u32 hash) {
    switch (strategy) {
    case PBRT_RAND_NONE:           break;
    case PBRT_RAND_PERMUTE_DIGITS: v ^= hash; break;
    case PBRT_RAND_FAST_OWEN:      v = pbrt_fast_owen_scramble(v, hash); break;
    case PBRT_RAND_OWEN:           v = pbrt_owen_scramble(v, hash); break;
    }
    return cf_min((Float)v * PBRT_F(0x1p-32), PBRT_ONE_MINUS_EPS);
}

Float pbrt_sobol_sample(i64 a, i32 dimension, PbrtRandomizeStrategy strategy, u32 hash) {
    u32 v = 0;
    u64 ua = (u64)a;
    if (dimension == 0) {
        v = pbrt_reverse_bits32((u32)ua);
    } else if (dimension == 1) {
        v = pbrt_reverse_bits32(sobol_dim1_reversed(ua));
    } else {
        ua &= (1ULL << PBRT_SOBOL_MATRIX_SIZE) - 1ULL;
        const u32 *mat = &g_sobol_matrices32[dimension * PBRT_SOBOL_MATRIX_SIZE];
        while (ua != 0ULL) {
            v ^= mat[__builtin_ctzll(ua)];
            ua &= ua - 1ULL;
        }
    }
    return sobol_randomize_to_f32(v, strategy, hash);
}

u64 pbrt_sobol_interval_to_index(u32 m, u64 frame, Point2i p) {
    if (m == 0) return frame;
    u32 m2 = m << 1;
    u64 index = frame << m2;

    constexpr u64 mask52 = (1ULL << 52) - 1ULL;
    const u64 *vdc_m = &g_vdc_sobol_matrices[(m - 1u) * 52u];
    u64 delta = 0;
    u64 f = frame & mask52;
    while (f != 0ULL) {
        delta ^= vdc_m[__builtin_ctzll(f)];
        f &= f - 1ULL;
    }
    const u64 *vdc_inv = &g_vdc_sobol_matrices_inv[(m - 1u) * 52u];
    u64 b = ((((u64)(u32)p.x << m) | (u64)(u32)p.y) ^ delta) & mask52;
    while (b != 0ULL) {
        index ^= vdc_inv[__builtin_ctzll(b)];
        b &= b - 1ULL;
    }
    return index;
}

Vec2f pbrt_get_pmj02bn_sample(i32 set_index, i32 sample_index) {
    i32 s = pbrt_mod(set_index, PBRT_PMJ02BN_SETS);
    i32 i = pbrt_mod(sample_index, PBRT_PMJ02BN_SAMPLES);
    usize off = ((usize)s * PBRT_PMJ02BN_SAMPLES + (usize)i) * 2u;
    /* Double-precision scaling matches pbrt-v4 for exact pixel sample sorting */
    return (Vec2f){
        (Float)((f64)g_pmj02_samples[off]     * 0x1p-32),
        (Float)((f64)g_pmj02_samples[off + 1] * 0x1p-32)
    };
}

Float pbrt_blue_noise(i32 texture_index, Point2i p) {
    i32 t = pbrt_mod(texture_index, PBRT_BLUENOISE_COUNT);
    i32 x = pbrt_mod(p.x, PBRT_BLUENOISE_RES);
    i32 y = pbrt_mod(p.y, PBRT_BLUENOISE_RES);
    usize idx = ((usize)t * PBRT_BLUENOISE_RES + (usize)x) * PBRT_BLUENOISE_RES + (usize)y;
    return (Float)g_bluenoise_textures[idx] / PBRT_F(65535.0);
}

/* ============================================================================
 * Halton Digit Permutations (cached for seed 0, dynamically built otherwise)
 * ============================================================================ */

static SysSpinlock g_halton_perm_lock = {0};
static PbrtDigitPermTable g_halton_perm_seed0;
static atomic_int g_halton_perm_seed0_ready = 0;

/* Lazily-initialized lock-free bit-reversed Sobol matrix & seed-0 dimension hash cache */
static u32x8 g_sobol_matrices32_rev[PBRT_SOBOL_DIMENSIONS / 8][PBRT_SOBOL_MATRIX_SIZE];
static u32x8 g_sobol_seed0[PBRT_SOBOL_DIMENSIONS / 8];
static atomic_int g_sobol_rev_state = 0;
static u64 g_dim_hash_seed0[1024];
static atomic_int g_dim_hash_state = 0;

static void ensure_sobol_rev_table(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_sobol_rev_state, memory_order_acquire) == 2))
        return;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_sobol_rev_state, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        for (i32 d = 0; d < PBRT_SOBOL_DIMENSIONS; ++d) {
            g_sobol_seed0[d / 8][d % 8] = (u32)pbrt_hash_i32_2(d, 0);
            for (i32 b = 0; b < PBRT_SOBOL_MATRIX_SIZE; ++b)
                g_sobol_matrices32_rev[d / 8][b][d % 8] =
                    pbrt_reverse_bits32(g_sobol_matrices32[d * PBRT_SOBOL_MATRIX_SIZE + b]);
        }
        atomic_store_explicit(&g_sobol_rev_state, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_sobol_rev_state, memory_order_acquire) != 2)
            sys_cpu_relax();
    }
}

/* One set-bit walk per eight dimensions. Reversal distributes over XOR,
 * so the transposed table already supplies FastOwen's reversed input. */
static PBRT_NOINLINE void sobol_fill_block(PbrtSampler *s, i32 block) {
    const u32x8 *mat = g_sobol_matrices32_rev[block];
    u32x8 v = 0, seed = g_sobol_seed0[block];
    if (PBRT_UNLIKELY(s->seed != 0))
        for (i32 lane = 0; lane < 8; ++lane)
            seed[lane] = (u32)pbrt_hash_i32_2(block * 8 + lane, s->seed);
    for (i32 i = 0; i < s->sobol_n_bits; ++i)
        v ^= mat[s->sobol_bits[i]];
    v ^= v * 0x3d20adeau;
    v += seed;
    v *= (seed >> 16) | 1u;
    v ^= v * 0x05526c56u;
    v ^= v * 0x53a22864u;
    v = __builtin_elementwise_bitreverse(v);
    __builtin_memcpy(s->sobol_values, &v, sizeof(v));
    s->sobol_block = block;
}

PBRT_INLINE Float sobol_fast_dim(PbrtSampler *s, i32 dim) {
    if (s->sobol_block != dim / 8) sobol_fill_block(s, dim / 8);
    return cf_min((Float)s->sobol_values[dim % 8] * PBRT_F(0x1p-32), PBRT_ONE_MINUS_EPS);
}

static void ensure_dim_hash_seed0(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_dim_hash_state, memory_order_acquire) == 2))
        return;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_dim_hash_state, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        for (i32 d = 0; d < 1024; ++d)
            g_dim_hash_seed0[d] = pbrt_hash_i32_2(d, 0);
        atomic_store_explicit(&g_dim_hash_state, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_dim_hash_state, memory_order_acquire) != 2)
            sys_cpu_relax();
    }
}

PBRT_INLINE u64 sampler_dim_hash(i32 dim, i32 seed) {
    if (PBRT_LIKELY(seed == 0 && (u32)dim < 1024u))
        return g_dim_hash_seed0[dim];
    return pbrt_hash_i32_2(dim, seed);
}

static void build_digit_perm_table(PbrtDigitPermTable *tbl, i32 seed) {
    tbl->seed = seed;
    usize total_perms = 0;
    usize total_tail  = 0;
    for (i32 p = 0; p < PBRT_PRIME_TABLE_SIZE; ++p) {
        u32 base = (u32)g_primes[p];
        i32 nd = 0;
        Float inv_base = PBRT_F(1.0) / (Float)base;
        Float inv_base_m = PBRT_F(1.0);
        while (PBRT_F(1.0) - (Float)(base - 1u) * inv_base_m < PBRT_F(1.0)) {
            ++nd;
            inv_base_m *= inv_base;
        }
        tbl->offsets[p] = (i32)total_perms;
        tbl->n_digits[p] = nd;
        tbl->inv_base_n[p] = inv_base_m;
        total_perms += (usize)nd * (usize)base;

        /* Precompute division-free magic multiplier for unsigned 63-bit division by base */
        i32 shift = pbrt_log2_int(base);
        tbl->div_shift[p] = (u8)shift;
        if ((base & (base - 1u)) == 0u) {
            tbl->div_mult[p] = 0ULL;
        } else {
            u64 rem = 1ULL << shift, q = 0;
            for (i32 bit = 63; bit >= 0; --bit) {
                rem = (rem << 1) | (((u64)(base - 1u) >> bit) & 1ULL);
                if (rem >= (u64)base) {
                    rem -= (u64)base;
                    q |= 1ULL << bit;
                }
            }
            tbl->div_mult[p] = q;
        }

        /* Check if base^(nd - 1) <= limit for bit-exact zero-tail early exit */
        u64 limit = (~0ULL) / (u64)base - (u64)base;
        bool safe = true;
        u64 max_before_last = 1ULL;
        for (i32 i = 0; i < nd - 1; ++i) {
            if (max_before_last > limit / (u64)base) {
                safe = false;
                break;
            }
            max_before_last *= (u64)base;
        }
        if (safe && max_before_last > limit) safe = false;
        tbl->tail_safe[p] = (u8)safe;
        tbl->tail_offsets[p] = safe ? (i32)total_tail : -1;
        if (safe) total_tail += (usize)(nd + 1);
    }

    tbl->perms = (u16 *)sys_alloc(total_perms * sizeof(u16));
    tbl->base_pow_rem = (u64 *)sys_alloc(total_tail * sizeof(u64));
    tbl->zero_tail    = (u64 *)sys_alloc(total_tail * sizeof(u64));

    for (i32 p = 0; p < PBRT_PRIME_TABLE_SIZE; ++p) {
        i32 base = g_primes[p];
        i32 nd = tbl->n_digits[p];
        u16 *dst = tbl->perms + tbl->offsets[p];
        for (i32 d = 0; d < nd; ++d) {
            u64 dseed = pbrt_hash_i32_3(base, d, seed);
            for (i32 v = 0; v < base; ++v)
                dst[d * base + v] = (u16)pbrt_permutation_element((u32)v, (u32)base, (u32)dseed);
        }
        if (tbl->tail_safe[p]) {
            u64 *bpr = tbl->base_pow_rem + tbl->tail_offsets[p];
            u64 *zt  = tbl->zero_tail    + tbl->tail_offsets[p];
            bpr[nd] = 1ULL;
            zt[nd]  = 0ULL;
            for (i32 k = nd - 1; k >= 0; --k) {
                bpr[k] = bpr[k + 1] * (u64)base;
                zt[k]  = (u64)dst[k * base] * bpr[k + 1] + zt[k + 1];
            }
        }
    }
}

PBRT_INLINE Float halton_scrambled_radical_inverse(i32 base_index, u64 a, const PbrtDigitPermTable *tbl) {
    u32 base = (u32)g_primes[base_index];
    const u16 *perms = tbl->perms + tbl->offsets[base_index];
    i32 n_digits = tbl->n_digits[base_index];

    if (PBRT_LIKELY(tbl->tail_safe[base_index] && (a >> 63) == 0ULL)) {
        i32 toff = tbl->tail_offsets[base_index];
        const u64 *bpr = tbl->base_pow_rem + toff;
        const u64 *zt  = tbl->zero_tail    + toff;
        Float inv_base_n = tbl->inv_base_n[base_index];
        if (a == 0ULL)
            return cf_min(inv_base_n * (Float)zt[0], PBRT_ONE_MINUS_EPS);

        u64 rev = 0;
        i32 digit_idx = 0;
        u64 mult  = tbl->div_mult[base_index];
        u32 shift = tbl->div_shift[base_index];
        if (mult == 0ULL) {
            u64 mask = (1ULL << shift) - 1ULL;
            while (a && digit_idx < n_digits) {
                u32 dv = (u32)(a & mask);
                rev = (rev << shift) + (u64)perms[digit_idx * (i32)base + (i32)dv];
                a >>= shift;
                ++digit_idx;
            }
        } else {
            while (a && digit_idx < n_digits) {
                u64 next = mul_hi64(a, mult) >> shift;
                u32 dv = (u32)(a - next * (u64)base);
                rev = rev * (u64)base + (u64)perms[digit_idx * (i32)base + (i32)dv];
                a = next;
                ++digit_idx;
            }
        }
        if (digit_idx < n_digits)
            rev = rev * bpr[digit_idx] + zt[digit_idx];
        return cf_min(inv_base_n * (Float)rev, PBRT_ONE_MINUS_EPS);
    }

    u64 limit = (~0ULL) / (u64)base - (u64)base;
    Float inv_base = PBRT_F(1.0) / (Float)base;
    Float inv_base_m = PBRT_F(1.0);
    u64 rev = 0;
    i32 digit_idx = 0;
    while (PBRT_F(1.0) - (Float)(base - 1u) * inv_base_m < PBRT_F(1.0) && rev < limit && digit_idx < n_digits) {
        u64 next = a / base;
        u32 dv = (u32)(a - next * base);
        rev = rev * base + (u64)perms[digit_idx * (i32)base + (i32)dv];
        inv_base_m *= inv_base;
        ++digit_idx;
        a = next;
    }
    return cf_min(inv_base_m * (Float)rev, PBRT_ONE_MINUS_EPS);
}

static void extended_gcd(u64 a, u64 b, i64 *x, i64 *y) {
    if (b == 0) {
        *x = 1;
        *y = 0;
        return;
    }
    i64 d = (i64)(a / b), xp, yp;
    extended_gcd(b, a % b, &xp, &yp);
    *x = yp;
    *y = xp - d * yp;
}

static i32 multiplicative_inverse(i64 a, i64 n) {
    i64 x, y;
    extended_gcd((u64)a, (u64)n, &x, &y);
    return (i32)pbrt_mod_i64(x, n);
}

/* ============================================================================
 * Unified PbrtSampler Implementation
 * ============================================================================ */

void pbrt_sampler_init(PbrtSampler *s, PbrtSamplerKind kind, i32 spp, Point2i full_res,
                       PbrtRandomizeStrategy randomize, i32 seed) {
    memset(s, 0, sizeof(*s));
    s->kind = kind;
    s->randomize = randomize;
    s->spp = spp < 1 ? 1 : spp;
    s->seed = seed;
    s->full_res = (Point2i){ full_res.x < 1 ? 1 : full_res.x, full_res.y < 1 ? 1 : full_res.y };
    s->rng = pbrt_rng_default();
    s->cached_pixel = (Point2i){ INT32_MIN, INT32_MIN };
    s->sobol_index = -1;
    s->sobol_block = -1;

    if (kind == PBRT_SAMPLER_HALTON) {
        for (i32 i = 0; i < 2; ++i) {
            i32 base = (i == 0) ? 2 : 3;
            i32 res_i = (i == 0) ? s->full_res.x : s->full_res.y;
            i32 limit = i32_min(res_i, PBRT_MAX_HALTON_RESOLUTION);
            i32 scale = 1, exp = 0;
            while (scale < limit) {
                scale *= base;
                ++exp;
            }
            if (i == 0) { s->base_scales.x = scale; s->base_exponents.x = exp; }
            else        { s->base_scales.y = scale; s->base_exponents.y = exp; }
        }
        s->mult_inverse[0] = multiplicative_inverse(s->base_scales.y, s->base_scales.x);
        s->mult_inverse[1] = multiplicative_inverse(s->base_scales.x, s->base_scales.y);

        if (randomize == PBRT_RAND_PERMUTE_DIGITS) {
            if (seed == 0) {
                if (atomic_load_explicit(&g_halton_perm_seed0_ready, memory_order_acquire) == 0) {
                    sys_spin_lock(&g_halton_perm_lock);
                    if (atomic_load_explicit(&g_halton_perm_seed0_ready, memory_order_relaxed) == 0) {
                        build_digit_perm_table(&g_halton_perm_seed0, 0);
                        atomic_store_explicit(&g_halton_perm_seed0_ready, 1, memory_order_release);
                    }
                    sys_spin_unlock(&g_halton_perm_lock);
                }
                s->digit_perms = &g_halton_perm_seed0;
                s->owns_digit_perms = false;
            } else {
                PbrtDigitPermTable *tbl = (PbrtDigitPermTable *)sys_alloc(sizeof(PbrtDigitPermTable));
                build_digit_perm_table(tbl, seed);
                s->digit_perms = tbl;
                s->owns_digit_perms = true;
            }
        }
    } else if (kind == PBRT_SAMPLER_SOBOL) {
        ensure_sobol_rev_table();
        ensure_dim_hash_seed0();
        u32 mres = (u32)i32_max(s->full_res.x, s->full_res.y);
        u32 sc = pbrt_round_up_pow2(mres);
        s->sobol_scale = (i32)sc;
        s->sobol_log2_scale = pbrt_log2_int(sc);
    } else if (kind == PBRT_SAMPLER_ZSOBOL) {
        ensure_dim_hash_seed0();
        u32 spp_u = (u32)s->spp;
        s->zsobol_log2_spp = pbrt_log2_int(spp_u);
        u32 res = pbrt_round_up_pow2((u32)i32_max(s->full_res.x, s->full_res.y));
        s->zsobol_pixel_digits = pbrt_log2_int(res);
    } else if (kind == PBRT_SAMPLER_PMJ02BN) {
        i32 clamped_spp = i32_min(s->spp, PBRT_PMJ02BN_SAMPLES);
        s->spp = clamped_spp;
        i32 shift = pbrt_log4_int(PBRT_PMJ02BN_SAMPLES) - pbrt_log4_int(pbrt_round_up_pow4((u32)clamped_spp));
        if (shift < 0) shift = 0;
        s->pmj_tile_size = 1 << shift;
        i32 n_tiles = s->pmj_tile_size * s->pmj_tile_size;
        usize n_pix_samples = (usize)n_tiles * (usize)clamped_spp;
        s->pmj_pixel_samples = (Vec2f *)sys_alloc_zero(n_pix_samples * sizeof(Vec2f));
        s->owns_pmj_samples = true;

        i32 *n_stored = (i32 *)sys_alloc_zero((usize)n_tiles * sizeof(i32));
        for (i32 i = 0; i < PBRT_PMJ02BN_SAMPLES; ++i) {
            Vec2f p = pbrt_get_pmj02bn_sample(0, i);
            p.x *= (Float)s->pmj_tile_size;
            p.y *= (Float)s->pmj_tile_size;
            i32 ix = i32_clamp((i32)p.x, 0, s->pmj_tile_size - 1);
            i32 iy = i32_clamp((i32)p.y, 0, s->pmj_tile_size - 1);
            i32 poff = ix + iy * s->pmj_tile_size;
            if (n_stored[poff] == clamped_spp) continue;
            i32 soff = poff * clamped_spp + n_stored[poff];
            s->pmj_pixel_samples[soff] = (Vec2f){ p.x - cf_floor(p.x), p.y - cf_floor(p.y) };
            ++n_stored[poff];
        }
        sys_free(n_stored);
    } else if (kind == PBRT_SAMPLER_STRATIFIED) {
        i32 side = (i32)cf_sqrt((Float)s->spp);
        if (side < 1) side = 1;
        s->strat_x = side;
        s->strat_y = (s->spp + side - 1) / side;
        s->spp = s->strat_x * s->strat_y;
        s->strat_jitter = true;
    }
}

void pbrt_sampler_init_stratified(PbrtSampler *s, i32 x_samples, i32 y_samples,
                                  bool jitter, i32 seed) {
    memset(s, 0, sizeof(*s));
    s->kind = PBRT_SAMPLER_STRATIFIED;
    s->strat_x = x_samples < 1 ? 1 : x_samples;
    s->strat_y = y_samples < 1 ? 1 : y_samples;
    s->spp = s->strat_x * s->strat_y;
    s->strat_jitter = jitter;
    s->seed = seed;
    s->rng = pbrt_rng_default();
    s->cached_pixel = (Point2i){ INT32_MIN, INT32_MIN };
    s->sobol_index = -1;
    s->sobol_block = -1;
}

void pbrt_sampler_clone(PbrtSampler *dst, const PbrtSampler *src) {
    *dst = *src;
    dst->owns_digit_perms = false;
    dst->owns_pmj_samples = false;
    dst->cached_pixel = (Point2i){ INT32_MIN, INT32_MIN };
    dst->sobol_index = -1;
    dst->sobol_block = -1;
    dst->zsobol_valid = 0;
}

void pbrt_sampler_destroy(PbrtSampler *s) {
    if (s->owns_digit_perms && s->digit_perms) {
        sys_free(s->digit_perms->perms);
        sys_free(s->digit_perms->base_pow_rem);
        sys_free(s->digit_perms->zero_tail);
        sys_free((void *)s->digit_perms);
    }
    if (s->owns_pmj_samples && s->pmj_pixel_samples) {
        sys_free(s->pmj_pixel_samples);
    }
    s->digit_perms = nullptr;
    s->pmj_pixel_samples = nullptr;
    s->owns_digit_perms = false;
    s->owns_pmj_samples = false;
}

void pbrt_sampler_start_pixel(PbrtSampler *s, Point2i p, i32 sample_index, i32 dim) {
    s->pixel = p;
    s->sample_index = sample_index;
    bool same_pixel = (p.x == s->cached_pixel.x && p.y == s->cached_pixel.y);

    switch (s->kind) {
    case PBRT_SAMPLER_INDEPENDENT:
    case PBRT_SAMPLER_STRATIFIED:
        s->dimension = dim;
        if (!same_pixel) {
            s->cached_pixel = p;
            s->cached_pixel_meta = pbrt_hash_i32_3(p.x, p.y, s->seed);
        }
        /* RNG::SetSequence(sequence) derives the PCG offset from the same
         * 12-byte pixel/seed key. The default state is for an unseeded RNG. */
        pbrt_rng_set_sequence(&s->rng, s->cached_pixel_meta, pbrt_mix_bits(s->cached_pixel_meta));
        /* The sample stride counts RNG words. Each FP64 variate consumes two. */
        pbrt_rng_advance(&s->rng, (i64)sample_index * 65536LL +
                         (i64)dim * (i64)(sizeof(Float) / sizeof(u32)));
        break;

    case PBRT_SAMPLER_HALTON: {
        i32 stride = s->base_scales.x * s->base_scales.y;
        if (!same_pixel) {
            s->cached_pixel = p;
            u64 base_idx = 0;
            if (stride > 1) {
                i32 pmx = pbrt_mod(p.x, PBRT_MAX_HALTON_RESOLUTION);
                i32 pmy = pbrt_mod(p.y, PBRT_MAX_HALTON_RESOLUTION);
                u64 d0 = pbrt_inverse_radical_inverse((u64)pmx, 2, s->base_exponents.x);
                u64 d1 = pbrt_inverse_radical_inverse((u64)pmy, 3, s->base_exponents.y);
                u64 h = d0 * (u64)(stride / s->base_scales.x) * (u64)s->mult_inverse[0] +
                        d1 * (u64)(stride / s->base_scales.y) * (u64)s->mult_inverse[1];
                base_idx = h % (u64)stride;
            }
            s->cached_pixel_meta = base_idx;
        }
        s->halton_index = (i64)s->cached_pixel_meta + (i64)sample_index * (i64)stride;
        s->dimension = i32_max(2, dim);
        break;
    }

    case PBRT_SAMPLER_SOBOL: {
        s->dimension = i32_max(2, dim);
        u64 sidx = pbrt_sobol_interval_to_index((u32)s->sobol_log2_scale, (u64)sample_index, p);
        s->sobol_index = (i64)sidx;
        s->sobol_block = -1;
        u64 ua = sidx & ((1ULL << PBRT_SOBOL_MATRIX_SIZE) - 1ULL);
        i32 nb = 0;
        while (ua != 0ULL) {
            s->sobol_bits[nb++] = (u8)__builtin_ctzll(ua);
            ua &= ua - 1ULL;
        }
        s->sobol_n_bits = nb;
        break;
    }

    case PBRT_SAMPLER_PADDED_SOBOL:
        s->dimension = dim;
        break;

    case PBRT_SAMPLER_ZSOBOL: {
        s->dimension = dim;
        if (!same_pixel) {
            s->cached_pixel = p;
            s->cached_pixel_meta = pbrt_encode_morton2((u32)p.x, (u32)p.y) << s->zsobol_log2_spp;
        }
        s->zsobol_morton = s->cached_pixel_meta | (u64)(u32)sample_index;
        break;
    }

    case PBRT_SAMPLER_PMJ02BN:
        s->dimension = i32_max(2, dim);
        break;
    }
}

/* A base-4 digit's permutation only depends on the higher digits and dimension. */
PBRT_INLINE u64 zsobol_permute_digits(u64 value, i32 count, u64 salt) {
#define PACK4(a, b, c, d) ((u8)((a) | ((b) << 2) | ((c) << 4) | ((d) << 6)))
    static const u8 perm_packed[24] = {
        PACK4(0,1,2,3), PACK4(0,1,3,2), PACK4(0,2,1,3), PACK4(0,2,3,1),
        PACK4(0,3,2,1), PACK4(0,3,1,2), PACK4(1,0,2,3), PACK4(1,0,3,2),
        PACK4(1,2,0,3), PACK4(1,2,3,0), PACK4(1,3,2,0), PACK4(1,3,0,2),
        PACK4(2,1,0,3), PACK4(2,1,3,0), PACK4(2,0,1,3), PACK4(2,0,3,1),
        PACK4(2,3,0,1), PACK4(2,3,1,0), PACK4(3,1,2,0), PACK4(3,1,0,2),
        PACK4(3,2,1,0), PACK4(3,2,0,1), PACK4(3,0,2,1), PACK4(3,0,1,2)
    };
#undef PACK4
    u64 result = 0;
    #pragma clang loop unroll_count(4)
    for (i32 i = 0; i < count; ++i) {
        u32 digit = (value >> (2 * i)) & 3u;
        u64 higher = value >> (2 * i + 2);
        u32 perm = (pbrt_mix_bits(higher ^ salt) >> 24) % 24u;
        result |= (u64)((perm_packed[perm] >> (2 * digit)) & 3u) << (2 * i);
    }
    return result;
}

static u64 zsobol_get_sample_index(PbrtSampler *s) {
    u32 dim = (u32)s->dimension;
    u64 salt = 0x55555555u * dim;
    i32 bits = s->zsobol_log2_spp;
    u64 morton = s->zsobol_morton;
    /* Key on the actual Morton prefix: wavefront can restore the index directly,
     * and a non-power-of-two sample count can spill into the pixel digits. */
    u64 key = morton >> bits;
    u64 prefix;
    if (PBRT_LIKELY(dim < ARRAY_LEN(s->zsobol_prefix) && bits > 0)) {
        if (key != s->zsobol_prefix_key) {
            s->zsobol_prefix_key = key;
            s->zsobol_valid = 0;
        }
        u64 bit = 1ULL << dim;
        if (!(s->zsobol_valid & bit)) {
            s->zsobol_prefix[dim] = zsobol_permute_digits(key, s->zsobol_pixel_digits, salt);
            s->zsobol_valid |= bit;
        }
        prefix = s->zsobol_prefix[dim];
    } else {
        prefix = zsobol_permute_digits(key, s->zsobol_pixel_digits, salt);
    }
    /* The low sample digits still hash the entire higher Morton prefix. */
    i32 odd = bits & 1;
    u64 idx = (prefix << bits) | (zsobol_permute_digits(morton >> odd, bits / 2, salt) << odd);
    if (odd) idx |= (morton ^ pbrt_mix_bits((morton >> 1) ^ salt)) & 1ULL;
    return idx;
}

static Float halton_sample_dim(const PbrtSampler *s, i32 dim) {
    if (s->randomize == PBRT_RAND_NONE)
        return pbrt_radical_inverse(dim, (u64)s->halton_index);
    if (s->randomize == PBRT_RAND_PERMUTE_DIGITS && s->digit_perms)
        return halton_scrambled_radical_inverse(dim, (u64)s->halton_index, s->digit_perms);
    u32 h = (u32)pbrt_mix_bits((u64)(1 + (dim << 4)));
    return pbrt_owen_scrambled_radical_inverse(dim, (u64)s->halton_index, h);
}

Float pbrt_sampler_get_1d(PbrtSampler *s) {
    switch (s->kind) {
    case PBRT_SAMPLER_INDEPENDENT:
        return pbrt_rng_float(&s->rng);

    case PBRT_SAMPLER_STRATIFIED: {
        u64 h = pbrt_hash_i32_4(s->pixel.x, s->pixel.y, s->dimension, s->seed);
        i32 stratum = pbrt_permutation_element((u32)s->sample_index, (u32)s->spp, (u32)h);
        ++s->dimension;
        Float delta = s->strat_jitter ? pbrt_rng_float(&s->rng) : PBRT_F(0.5);
        return cf_min(((Float)stratum + delta) / (Float)s->spp, PBRT_ONE_MINUS_EPS);
    }

    case PBRT_SAMPLER_HALTON:
        if (s->dimension >= PBRT_PRIME_TABLE_SIZE) s->dimension = 2;
        return halton_sample_dim(s, s->dimension++);

    case PBRT_SAMPLER_SOBOL: {
        if (s->dimension >= PBRT_SOBOL_DIMENSIONS) s->dimension = 2;
        i32 dim = s->dimension++;
        if (PBRT_LIKELY(s->randomize == PBRT_RAND_FAST_OWEN))
            return sobol_fast_dim(s, dim);
        u32 h = (u32)sampler_dim_hash(dim, s->seed);
        i32 nb = s->sobol_n_bits;
        const u8 *bits = s->sobol_bits;
        const u32 *mat = &g_sobol_matrices32[dim * PBRT_SOBOL_MATRIX_SIZE];
        u32 v = 0;
        for (i32 i = 0; i < nb; ++i)
            v ^= mat[bits[i]];
        return sobol_randomize_to_f32(v, s->randomize, h);
    }

    case PBRT_SAMPLER_PADDED_SOBOL: {
        u64 h = pbrt_hash_i32_4(s->pixel.x, s->pixel.y, s->dimension, s->seed);
        i32 idx = pbrt_permutation_element((u32)s->sample_index, (u32)s->spp, (u32)h);
        ++s->dimension;
        return pbrt_sobol_sample((i64)idx, 0, s->randomize, (u32)(h >> 32));
    }

    case PBRT_SAMPLER_ZSOBOL: {
        u64 sidx = zsobol_get_sample_index(s);
        ++s->dimension;
        u32 h = (u32)sampler_dim_hash(s->dimension, s->seed);
        if (PBRT_LIKELY(s->randomize == PBRT_RAND_FAST_OWEN)) {
            u32 v = fast_owen_from_reversed((u32)sidx, h);
            return cf_min((Float)v * PBRT_F(0x1p-32), PBRT_ONE_MINUS_EPS);
        }
        return pbrt_sobol_sample((i64)sidx, 0, s->randomize, h);
    }

    case PBRT_SAMPLER_PMJ02BN: {
        u64 h = pbrt_hash_i32_4(s->pixel.x, s->pixel.y, s->dimension, s->seed);
        i32 idx = pbrt_permutation_element((u32)s->sample_index, (u32)s->spp, (u32)h);
        Float delta = pbrt_blue_noise(s->dimension, s->pixel);
        ++s->dimension;
        return cf_min(((Float)idx + delta) / (Float)s->spp, PBRT_ONE_MINUS_EPS);
    }
    }
    return PBRT_F(0.0);
}

Vec2f pbrt_sampler_get_2d(PbrtSampler *s) {
    switch (s->kind) {
    case PBRT_SAMPLER_INDEPENDENT: {
        Float x = pbrt_rng_float(&s->rng);
        Float y = pbrt_rng_float(&s->rng);
        return (Vec2f){ x, y };
    }

    case PBRT_SAMPLER_STRATIFIED: {
        u64 h = pbrt_hash_i32_4(s->pixel.x, s->pixel.y, s->dimension, s->seed);
        i32 stratum = pbrt_permutation_element((u32)s->sample_index, (u32)s->spp, (u32)h);
        s->dimension += 2;
        i32 sx = stratum % s->strat_x;
        i32 sy = stratum / s->strat_x;
        Float dx = s->strat_jitter ? pbrt_rng_float(&s->rng) : PBRT_F(0.5);
        Float dy = s->strat_jitter ? pbrt_rng_float(&s->rng) : PBRT_F(0.5);
        return (Vec2f){
            cf_min(((Float)sx + dx) / (Float)s->strat_x, PBRT_ONE_MINUS_EPS),
            cf_min(((Float)sy + dy) / (Float)s->strat_y, PBRT_ONE_MINUS_EPS)
        };
    }

    case PBRT_SAMPLER_HALTON: {
        if (s->dimension + 1 >= PBRT_PRIME_TABLE_SIZE) s->dimension = 2;
        i32 dim = s->dimension;
        s->dimension += 2;
        return (Vec2f){ halton_sample_dim(s, dim), halton_sample_dim(s, dim + 1) };
    }

    case PBRT_SAMPLER_SOBOL: {
        if (s->dimension + 1 >= PBRT_SOBOL_DIMENSIONS) s->dimension = 2;
        i32 d0 = s->dimension;
        s->dimension += 2;
        if (PBRT_LIKELY(s->randomize == PBRT_RAND_FAST_OWEN)) {
            Float x = sobol_fast_dim(s, d0);
            return (Vec2f){ x, sobol_fast_dim(s, d0 + 1) };
        }
        u32 h0 = (u32)sampler_dim_hash(d0, s->seed);
        u32 h1 = (u32)sampler_dim_hash(d0 + 1, s->seed);
        i32 nb = s->sobol_n_bits;
        const u8 *bits = s->sobol_bits;
        const u32 *m0 = &g_sobol_matrices32[d0 * PBRT_SOBOL_MATRIX_SIZE];
        const u32 *m1 = m0 + PBRT_SOBOL_MATRIX_SIZE;
        u32 v0 = 0, v1 = 0;
        for (i32 i = 0; i < nb; ++i) {
            u32 b = bits[i];
            v0 ^= m0[b];
            v1 ^= m1[b];
        }
        return (Vec2f){
            sobol_randomize_to_f32(v0, s->randomize, h0),
            sobol_randomize_to_f32(v1, s->randomize, h1)
        };
    }

    case PBRT_SAMPLER_PADDED_SOBOL: {
        u64 h = pbrt_hash_i32_4(s->pixel.x, s->pixel.y, s->dimension, s->seed);
        i32 idx = pbrt_permutation_element((u32)s->sample_index, (u32)s->spp, (u32)h);
        s->dimension += 2;
        return (Vec2f){
            pbrt_sobol_sample((i64)idx, 0, s->randomize, (u32)h),
            pbrt_sobol_sample((i64)idx, 1, s->randomize, (u32)(h >> 32))
        };
    }

    case PBRT_SAMPLER_ZSOBOL: {
        u64 sidx = zsobol_get_sample_index(s);
        s->dimension += 2;
        u64 bits = sampler_dim_hash(s->dimension, s->seed);
        if (PBRT_LIKELY(s->randomize == PBRT_RAND_FAST_OWEN)) {
            u32 v0 = fast_owen_from_reversed((u32)sidx, (u32)bits);
            u32 v1 = fast_owen_from_reversed(sobol_dim1_reversed(sidx), (u32)(bits >> 32));
            return (Vec2f){
                cf_min((Float)v0 * PBRT_F(0x1p-32), PBRT_ONE_MINUS_EPS),
                cf_min((Float)v1 * PBRT_F(0x1p-32), PBRT_ONE_MINUS_EPS)
            };
        }
        return (Vec2f){
            pbrt_sobol_sample((i64)sidx, 0, s->randomize, (u32)bits),
            pbrt_sobol_sample((i64)sidx, 1, s->randomize, (u32)(bits >> 32))
        };
    }

    case PBRT_SAMPLER_PMJ02BN: {
        i32 idx = s->sample_index;
        i32 inst = s->dimension / 2;
        if (inst >= PBRT_PMJ02BN_SETS) {
            u64 h = pbrt_hash_i32_4(s->pixel.x, s->pixel.y, s->dimension, s->seed);
            idx = pbrt_permutation_element((u32)s->sample_index, (u32)s->spp, (u32)h);
        }
        Vec2f u = pbrt_get_pmj02bn_sample(inst, idx);
        u.x += pbrt_blue_noise(s->dimension, s->pixel);
        u.y += pbrt_blue_noise(s->dimension + 1, s->pixel);
        if (u.x >= PBRT_F(1.0)) u.x -= PBRT_F(1.0);
        if (u.y >= PBRT_F(1.0)) u.y -= PBRT_F(1.0);
        s->dimension += 2;
        return (Vec2f){ cf_min(u.x, PBRT_ONE_MINUS_EPS), cf_min(u.y, PBRT_ONE_MINUS_EPS) };
    }
    }
    return (Vec2f){ PBRT_F(0.0), PBRT_F(0.0) };
}

Vec2f pbrt_sampler_get_pixel_2d(PbrtSampler *s) {
    switch (s->kind) {
    case PBRT_SAMPLER_HALTON:
        return (Vec2f){
            pbrt_radical_inverse(0, (u64)s->halton_index >> s->base_exponents.x),
            pbrt_radical_inverse(1, (u64)s->halton_index / (u64)s->base_scales.y)
        };

    case PBRT_SAMPLER_SOBOL: {
        Float ux = pbrt_sobol_sample(s->sobol_index, 0, PBRT_RAND_NONE, 0);
        Float uy = pbrt_sobol_sample(s->sobol_index, 1, PBRT_RAND_NONE, 0);
        return (Vec2f){
            cf_clamp(ux * (Float)s->sobol_scale - (Float)s->pixel.x, PBRT_F(0.0), PBRT_ONE_MINUS_EPS),
            cf_clamp(uy * (Float)s->sobol_scale - (Float)s->pixel.y, PBRT_F(0.0), PBRT_ONE_MINUS_EPS)
        };
    }

    case PBRT_SAMPLER_PMJ02BN: {
        i32 px = pbrt_mod(s->pixel.x, s->pmj_tile_size);
        i32 py = pbrt_mod(s->pixel.y, s->pmj_tile_size);
        i32 off = (px + py * s->pmj_tile_size) * s->spp + (s->sample_index % s->spp);
        return s->pmj_pixel_samples[off];
    }

    default:
        return pbrt_sampler_get_2d(s);
    }
}
