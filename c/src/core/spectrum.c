/*
 * core/spectrum.c — Hero-Wavelength Spectrum, RGB2Spec (#embed), ColorSpace & PixelSensor
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity (including 17 camera sensors).
 */
#include "core/spectrum.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * Wavelength Sampling & CIE XYZ Conversion
 * ============================================================================ */

SampledWavelengths pbrt_swl_sample_visible(f32 u) {
    SampledWavelengths swl;
    swl.secondary_terminated = false;
    // Stratified 4-wide SIMD sampling using exact identity:
    //   y = 0.85691062 - 1.82750197 * up
    //   lam = 538 - 138.888889 * atanh(y) = 538 - 69.4444445 * log((1 + y) / (1 - y))
    //   0.0072 * (lam - 538) = -atanh(y)  =>  1 / cosh^2(0.0072*(lam-538)) == 1 - y^2 !
    f32x4 up = (f32x4){ u, u + 0.25f, u + 0.50f, u + 0.75f };
    f32x4 v1 = { 1.0f, 1.0f, 1.0f, 1.0f };
    up = (up > v1) ? (up - v1) : up;
    f32x4 y  = (f32x4){ 0.85691062f, 0.85691062f, 0.85691062f, 0.85691062f } -
               (f32x4){ 1.82750197f, 1.82750197f, 1.82750197f, 1.82750197f } * up;
    f32x4 ratio = (v1 + y) / (v1 - y);
    f32x4 lam   = (f32x4){ 538.0f, 538.0f, 538.0f, 538.0f } -
                  (f32x4){ 69.4444445f, 69.4444445f, 69.4444445f, 69.4444445f } * c_fast_log4f(ratio);
    f32x4 pdf_v = (f32x4){ 0.0039398042f, 0.0039398042f, 0.0039398042f, 0.0039398042f } * (v1 - y * y);
    f32x4 lmin  = { PBRT_LAMBDA_MIN, PBRT_LAMBDA_MIN, PBRT_LAMBDA_MIN, PBRT_LAMBDA_MIN };
    f32x4 lmax  = { PBRT_LAMBDA_MAX, PBRT_LAMBDA_MAX, PBRT_LAMBDA_MAX, PBRT_LAMBDA_MAX };
    f32x4 vzero = { 0.0f, 0.0f, 0.0f, 0.0f };
    i32x4 in_rng = (lam >= lmin) & (lam <= lmax);
    swl.lambda = lam;
    swl.pdf    = in_rng ? pdf_v : vzero;
    return swl;
}

SampledWavelengths pbrt_swl_sample_uniform(f32 u, f32 lambda_min, f32 lambda_max) {
    SampledWavelengths swl;
    swl.secondary_terminated = false;
    f32 span = lambda_max - lambda_min;
    f32 l0 = f32_lerp(u, lambda_min, lambda_max);
    f32 delta = span * 0.25f;
    f32 p = 1.0f / span;
    swl.lambda[0] = l0;
    swl.pdf[0] = p;
    for (i32 i = 1; i < 4; ++i) {
        f32 li = swl.lambda[i - 1] + delta;
        if (li > lambda_max) li = lambda_min + (li - lambda_max);
        swl.lambda[i] = li;
        swl.pdf[i] = p;
    }
    return swl;
}

Vec3f pbrt_cie_xyz_eval(f32 lambda_nm) {
    i32 idx = (i32)c_rintf(lambda_nm) - (i32)PBRT_LAMBDA_MIN;
    if (idx < 0 || idx >= PBRT_N_CIE_SAMPLES)
        return (Vec3f){ 0.0f, 0.0f, 0.0f };
    return (Vec3f){ g_spec_CIE_X[idx], g_spec_CIE_Y[idx], g_spec_CIE_Z[idx] };
}

Vec3f pbrt_swl_to_xyz(SampledSpectrum L, const SampledWavelengths *swl) {
    SampledSpectrum Lv = spec_safe_div(L, swl->pdf);
    f32 sx = 0.0f, sy = 0.0f, sz = 0.0f;
    for (i32 i = 0; i < 4; ++i) {
        i32 idx = (i32)c_rintf(swl->lambda[i]) - (i32)PBRT_LAMBDA_MIN;
        if (idx >= 0 && idx < PBRT_N_CIE_SAMPLES) {
            f32 lv = Lv[i];
            sx += g_spec_CIE_X[idx] * lv;
            sy += g_spec_CIE_Y[idx] * lv;
            sz += g_spec_CIE_Z[idx] * lv;
        }
    }
    f32 inv = 0.25f / PBRT_CIE_Y_INTEGRAL;
    return (Vec3f){ sx * inv, sy * inv, sz * inv };
}

f32 pbrt_swl_to_y(SampledSpectrum L, const SampledWavelengths *swl) {
    SampledSpectrum Lv = spec_safe_div(L, swl->pdf);
    f32 sy = 0.0f;
    for (i32 i = 0; i < 4; ++i) {
        i32 idx = (i32)c_rintf(swl->lambda[i]) - (i32)PBRT_LAMBDA_MIN;
        if (idx >= 0 && idx < PBRT_N_CIE_SAMPLES)
            sy += g_spec_CIE_Y[idx] * Lv[i];
    }
    return sy * (0.25f / PBRT_CIE_Y_INTEGRAL);
}

/* ============================================================================
 * Blackbody, Endpoint-Clamped Piecewise Linear, Named Spectra & CIE D
 * ============================================================================ */

static constexpr f64 c_light = 299792458.0;
static constexpr f64 planck_h = 6.62606957e-34;
static constexpr f64 boltzmann_k = 1.3806488e-23;

f32 pbrt_blackbody(f32 lambda_nm, f32 T) {
    if (T <= 0.0f || lambda_nm <= 0.0f) return 0.0f;
    f64 l = (f64)lambda_nm * 1e-9;
    f64 l5 = l * l * l * l * l;
    f64 expo = (planck_h * c_light) / (l * boltzmann_k * (f64)T);
    if (expo > 700.0) return 0.0f;
    f64 Le = (2.0 * planck_h * c_light * c_light) / (l5 * (c_exp(expo) - 1.0));
    return (f32)Le;
}

f32 pbrt_blackbody_norm(f32 lambda_nm, f32 T) {
    if (T <= 0.0f) return 0.0f;
    f32 lambda_max = 2.8977721e-3f / T;
    f32 peak = pbrt_blackbody(lambda_max * 1e9f, T);
    if (peak <= 0.0f) return 0.0f;
    return pbrt_blackbody(lambda_nm, T) / peak;
}

SampledSpectrum pbrt_blackbody_cached(f32 T, bool normalize, const SampledWavelengths *swl,
                                      PbrtBlackbodyCache *cache) {
    if (!(T > 0.0f)) return spec_zero();
    if (!cache->ready) {
        f64x4 l = __builtin_convertvector(swl->lambda, f64x4) * 1e-9;
        cache->lambda5 = l * l * l * l * l;
        cache->lambda_k = l * boltzmann_k;
        cache->ready = true;
    }
    f32 scale = 1.0f;
    if (normalize) {
        f32 lambda_max = 2.8977721e-3f / T;
        f32 peak = pbrt_blackbody(lambda_max * 1e9f, T);
        if (!(peak > 0.0f)) return spec_zero();
        scale = 1.0f / peak;
    }
    /* Preserve the scalar exponent cutoff, c_exp and rounding before scale. */
    f64x4 lk = cache->lambda_k;
    f64x4 expo = (planck_h * c_light) / ((lk > 0.0 ? lk : (f64x4)1.0) * (f64)T);
    f64x4 denom;
    for (i32 i = 0; i < 4; ++i)
        denom[i] = (lk[i] > 0.0 && expo[i] <= 700.0) ? c_exp(expo[i]) - 1.0 : 0.0;
    f64x4 d = cache->lambda5 * denom;
    f64x4 le = (2.0 * planck_h * c_light * c_light) / (d > 0.0 ? d : (f64x4)1.0);
    return __builtin_convertvector(d > 0.0 ? le : (f64x4)0.0, f32x4) * scale;
}

SampledSpectrum pbrt_blackbody_sample(f32 T, bool normalize, const SampledWavelengths *swl) {
    PbrtBlackbodyCache cache = {};
    return pbrt_blackbody_cached(T, normalize, swl, &cache);
}

/* Exact PiecewiseLinearSpectrum::FromInterleaved endpoint clamping */
f32 pbrt_eval_pairs_clamped(const f32 *pairs, i32 n_floats, f32 lambda_nm) {
    if (!pairs || n_floats < 2) return 0.0f;
    i32 n = n_floats / 2;
    if (n == 1 || lambda_nm <= pairs[0]) return pairs[1];
    if (lambda_nm >= pairs[2 * (n - 1)]) return pairs[2 * n - 1];

    /* Binary search interval [lo, lo+1] */
    i32 lo = 0, hi = n - 1;
    while (lo + 1 < hi) {
        i32 mid = (lo + hi) >> 1;
        if (pairs[2 * mid] <= lambda_nm) lo = mid;
        else                             hi = mid;
    }
    f32 l0 = pairs[2 * lo], l1 = pairs[2 * (lo + 1)];
    f32 t = (l1 > l0) ? ((lambda_nm - l0) / (l1 - l0)) : 0.0f;
    return f32_lerp(t, pairs[2 * lo + 1], pairs[2 * (lo + 1) + 1]);
}

static SysSpinlock g_named_norm_lock = {0};
static atomic_int  g_named_norm_ready = 0;
static f32         g_named_norm_scales[128];
static f32        *g_named_dense[128];   // 472 pre-scaled f32s for integer-knot spectra (exact linear interp)
static u8         *g_named_hint[128];    // 471 knot-index hints for fractional-knot metal spectra

static void ensure_named_norm_scales(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_named_norm_ready, memory_order_acquire))) return;
    sys_spin_lock(&g_named_norm_lock);
    if (!atomic_load_explicit(&g_named_norm_ready, memory_order_relaxed)) {
        i32 cnt = g_named_spectra_count;
        if (cnt > 128) cnt = 128;
        for (i32 id = 0; id < cnt; ++id) {
            const f32 *pairs = g_named_spectra[id].data;
            i32 nf = g_named_spectra[id].num_floats;
            if (g_named_spectra[id].normalize) {
                f64 ip = 0.0;
                for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                    f32 lam = PBRT_LAMBDA_MIN + (f32)k;
                    f32 v = pbrt_eval_pairs_clamped(pairs, nf, lam);
                    ip += (f64)v * (f64)g_spec_CIE_Y[k];
                }
                g_named_norm_scales[id] = (ip > 0.0) ? (f32)((f64)PBRT_CIE_Y_INTEGRAL / ip) : 1.0f;
            } else {
                g_named_norm_scales[id] = 1.0f;
            }

            // Check if all interior knots in (360, 830) lie on integer wavelengths
            bool int_knots = true;
            i32 n = nf / 2;
            for (i32 j = 0; j < n; ++j) {
                f32 l = pairs[2 * j];
                if (l > PBRT_LAMBDA_MIN && l < PBRT_LAMBDA_MAX && c_fabsf(l - c_rintf(l)) > 1e-4f) {
                    int_knots = false;
                    break;
                }
            }
            if (int_knots) {
                f32 *tbl = (f32 *)sys_alloc(472u * sizeof(f32));
                if (tbl) {
                    f32 sc = g_named_norm_scales[id];
                    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k)
                        tbl[k] = pbrt_eval_pairs_clamped(pairs, nf, PBRT_LAMBDA_MIN + (f32)k) * sc;
                    tbl[471] = tbl[470];
                    g_named_dense[id] = tbl;
                }
            } else if (n > 1 && n <= 255) {
                u8 *hint = (u8 *)sys_alloc((usize)PBRT_N_CIE_SAMPLES);
                if (hint) {
                    i32 lo = 0;
                    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
                        while (lo + 1 < n - 1 && pairs[2 * (lo + 1)] <= lam)
                            ++lo;
                        hint[k] = (u8)lo;
                    }
                    g_named_hint[id] = hint;
                }
            }
        }
        atomic_store_explicit(&g_named_norm_ready, 1, memory_order_release);
    }
    sys_spin_unlock(&g_named_norm_lock);
}

PBRT_INLINE f32 named_eval_ready(i32 id, f32 lambda_nm) {
    if (PBRT_LIKELY(id < 128 && lambda_nm >= PBRT_LAMBDA_MIN && lambda_nm <= PBRT_LAMBDA_MAX)) {
        const f32 *dense = g_named_dense[id];
        if (PBRT_LIKELY(dense != nullptr)) {
            f32 off = lambda_nm - PBRT_LAMBDA_MIN;
            i32 idx = (i32)off;
            f32 frac = off - (f32)idx;
            return c_fmaf(frac, dense[idx + 1] - dense[idx], dense[idx]);
        }
        const u8 *hint = g_named_hint[id];
        if (hint != nullptr) {
            const f32 *pairs = g_named_spectra[id].data;
            i32 n = g_named_spectra[id].num_floats / 2;
            if (lambda_nm <= pairs[0]) return pairs[1] * g_named_norm_scales[id];
            if (lambda_nm >= pairs[2 * (n - 1)]) return pairs[2 * n - 1] * g_named_norm_scales[id];
            i32 lo = (i32)hint[(i32)(lambda_nm - PBRT_LAMBDA_MIN)];
            while (lo + 1 < n - 1 && pairs[2 * (lo + 1)] <= lambda_nm) ++lo;
            f32 l0 = pairs[2 * lo], l1 = pairs[2 * (lo + 1)];
            f32 t = (l1 > l0) ? ((lambda_nm - l0) / (l1 - l0)) : 0.0f;
            return c_fmaf(t, pairs[2 * (lo + 1) + 1] - pairs[2 * lo + 1], pairs[2 * lo + 1]) *
                   g_named_norm_scales[id];
        }
    }
    f32 raw = pbrt_eval_pairs_clamped(g_named_spectra[id].data,
                                      g_named_spectra[id].num_floats, lambda_nm);
    return raw * (id < 128 ? g_named_norm_scales[id] : 1.0f);
}

f32 pbrt_named_spectrum_eval(i32 id, f32 lambda_nm) {
    if (id < 0 || id >= g_named_spectra_count) return 0.0f;
    ensure_named_norm_scales();
    return named_eval_ready(id, lambda_nm);
}

SampledSpectrum pbrt_named_spectrum_sample(i32 id, const SampledWavelengths *swl) {
    if (PBRT_UNLIKELY(id < 0 || id >= g_named_spectra_count)) return spec_zero();
    ensure_named_norm_scales();
    if (PBRT_LIKELY(id < 128)) {
        const f32 *dense = g_named_dense[id];
        if (PBRT_LIKELY(dense != nullptr)) {
            f32 l0 = swl->lambda[0], l1 = swl->lambda[1];
            f32 l2 = swl->lambda[2], l3 = swl->lambda[3];
            if (PBRT_LIKELY(l0 >= PBRT_LAMBDA_MIN && l0 <= PBRT_LAMBDA_MAX &&
                            l1 >= PBRT_LAMBDA_MIN && l1 <= PBRT_LAMBDA_MAX &&
                            l2 >= PBRT_LAMBDA_MIN && l2 <= PBRT_LAMBDA_MAX &&
                            l3 >= PBRT_LAMBDA_MIN && l3 <= PBRT_LAMBDA_MAX)) {
                f32 o0 = l0 - PBRT_LAMBDA_MIN, o1 = l1 - PBRT_LAMBDA_MIN;
                f32 o2 = l2 - PBRT_LAMBDA_MIN, o3 = l3 - PBRT_LAMBDA_MIN;
                i32 i0 = (i32)o0, i1 = (i32)o1, i2 = (i32)o2, i3 = (i32)o3;
                f32x4 d0 = { dense[i0], dense[i1], dense[i2], dense[i3] };
                f32x4 d1 = { dense[i0 + 1], dense[i1 + 1], dense[i2 + 1], dense[i3 + 1] };
                f32x4 fr = { o0 - (f32)i0, o1 - (f32)i1, o2 - (f32)i2, o3 - (f32)i3 };
                return __builtin_elementwise_fma(fr, d1 - d0, d0);
            }
        }
    }
    return (SampledSpectrum){
        named_eval_ready(id, swl->lambda[0]),
        named_eval_ready(id, swl->lambda[1]),
        named_eval_ready(id, swl->lambda[2]),
        named_eval_ready(id, swl->lambda[3])
    };
}

f32 pbrt_cie_d_spectrum(f32 temperature, f32 lambda_nm) {
    f64 cct = (f64)temperature * (1.4388 / 1.4380);
    if (cct < 4000.0) {
        return pbrt_blackbody_norm(lambda_nm, (f32)cct);
    }
    f64 x;
    if (cct <= 7000.0) {
        x = -4.6070e9 / (cct * cct * cct) + 2.9678e6 / (cct * cct) + 0.09911e3 / cct + 0.244063;
    } else {
        x = -2.0064e9 / (cct * cct * cct) + 1.9018e6 / (cct * cct) + 0.24748e3 / cct + 0.237040;
    }
    f64 y = -3.000 * x * x + 2.870 * x - 0.275;
    f64 M = 0.0241 + 0.2562 * x - 0.7341 * y;
    f64 M1 = (-1.3515 - 1.7703 * x + 5.9114 * y) / M;
    f64 M2 = (0.0300 - 31.4424 * x + 30.0717 * y) / M;

    /* CIE S0/S1/S2 table: 107 points from 300..830nm in 5nm steps */
    const i32 n_s = 107;
    if (lambda_nm < g_spec_CIE_S_lambda[0] || lambda_nm > g_spec_CIE_S_lambda[n_s - 1])
        return 0.0f;
    i32 idx = (i32)pbrt_find_interval_f32((usize)n_s, g_spec_CIE_S_lambda, lambda_nm);
    f64 l0 = (f64)g_spec_CIE_S_lambda[idx];
    f64 l1 = (f64)g_spec_CIE_S_lambda[idx + 1];
    f64 t = (l1 > l0) ? (((f64)lambda_nm - l0) / (l1 - l0)) : 0.0;
    f64 s0 = f64_lerp(t, (f64)g_spec_CIE_S0[idx], (f64)g_spec_CIE_S0[idx + 1]);
    f64 s1 = f64_lerp(t, (f64)g_spec_CIE_S1[idx], (f64)g_spec_CIE_S1[idx + 1]);
    f64 s2 = f64_lerp(t, (f64)g_spec_CIE_S2[idx], (f64)g_spec_CIE_S2[idx + 1]);
    f64 val = 0.01 * (s0 + M1 * s1 + M2 * s2);
    return val > 0.0 ? (f32)val : 0.0f;
}

/* ============================================================================
 * RGBColorSpace & 64^3 RGBToSpectrumTable (#embed)
 * ============================================================================ */

static SysSpinlock   g_cs_lock = {0};
static atomic_int    g_cs_ready = 0;
static RGBColorSpace g_colorspaces[4];

static void init_single_colorspace(RGBColorSpace *cs, PbrtColorSpaceId id, const char *name,
                                   Vec2f r, Vec2f g, Vec2f b, const char *illum_name,
                                   const u8 *blob) {
    cs->id = id;
    cs->name = name;
    cs->r = r;
    cs->g = g;
    cs->b = b;
    cs->illuminant_id = pbrt_find_named_spectrum_id(illum_name);
    cs->rgb2spec_blob = blob;

    /* Integrate illuminant against CIE X/Y/Z over [360..830]nm */
    f64 wx = 0.0, wy = 0.0, wz = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        f64 iv = (f64)pbrt_named_spectrum_eval(cs->illuminant_id, lam);
        wx += iv * (f64)g_spec_CIE_X[k];
        wy += iv * (f64)g_spec_CIE_Y[k];
        wz += iv * (f64)g_spec_CIE_Z[k];
    }
    Vec3f W = { (f32)(wx / PBRT_CIE_Y_INTEGRAL),
                (f32)(wy / PBRT_CIE_Y_INTEGRAL),
                (f32)(wz / PBRT_CIE_Y_INTEGRAL) };
    cs->w = pbrt_xyz_to_xy(W);

    Vec3f R = pbrt_xy_to_xyz(r, 1.0f);
    Vec3f G = pbrt_xy_to_xyz(g, 1.0f);
    Vec3f B = pbrt_xy_to_xyz(b, 1.0f);

    Mat3 rgb_mat = {{
        { R.x, G.x, B.x },
        { R.y, G.y, B.y },
        { R.z, G.z, B.z }
    }};
    Mat3 rgb_inv;
    mat3_inverse(rgb_mat, &rgb_inv);
    Vec3f C = mat3_mul_vec(rgb_inv, W);
    Mat3 diag = {{
        { C.x, 0.0f, 0.0f },
        { 0.0f, C.y, 0.0f },
        { 0.0f, 0.0f, C.z }
    }};
    cs->xyz_from_rgb = mat3_mul(rgb_mat, diag);
    mat3_inverse(cs->xyz_from_rgb, &cs->rgb_from_xyz);
}

static void ensure_colorspaces(void) {
    if (atomic_load_explicit(&g_cs_ready, memory_order_acquire)) return;
    sys_spin_lock(&g_cs_lock);
    if (!atomic_load_explicit(&g_cs_ready, memory_order_relaxed)) {
        init_single_colorspace(&g_colorspaces[PBRT_CS_SRGB], PBRT_CS_SRGB, "srgb",
                               vec2(0.64f, 0.33f), vec2(0.30f, 0.60f), vec2(0.15f, 0.06f),
                               "stdillum-D65", g_rgb2spec_srgb);
        init_single_colorspace(&g_colorspaces[PBRT_CS_DCI_P3], PBRT_CS_DCI_P3, "dci-p3",
                               vec2(0.68f, 0.32f), vec2(0.265f, 0.690f), vec2(0.15f, 0.06f),
                               "stdillum-D65", g_rgb2spec_dci_p3);
        init_single_colorspace(&g_colorspaces[PBRT_CS_REC2020], PBRT_CS_REC2020, "rec2020",
                               vec2(0.708f, 0.292f), vec2(0.170f, 0.797f), vec2(0.131f, 0.046f),
                               "stdillum-D65", g_rgb2spec_rec2020);
        init_single_colorspace(&g_colorspaces[PBRT_CS_ACES2065_1], PBRT_CS_ACES2065_1, "aces2065-1",
                               vec2(0.7347f, 0.2653f), vec2(0.0f, 1.0f), vec2(0.0001f, -0.077f),
                               "illum-acesD60", g_rgb2spec_aces2065_1);
        atomic_store_explicit(&g_cs_ready, 1, memory_order_release);
    }
    sys_spin_unlock(&g_cs_lock);
}

const RGBColorSpace *pbrt_colorspace_get(PbrtColorSpaceId id) {
    ensure_colorspaces();
    if ((u32)id > (u32)PBRT_CS_ACES2065_1) id = PBRT_CS_SRGB;
    return &g_colorspaces[id];
}

static bool streq_ci(const char *a, const char *b) {
    if (!a || !b) return false;
    while (*a && *b) {
        char ca = *a++, cb = *b++;
        if (ca >= 'A' && ca <= 'Z') ca = (char)(ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'Z') cb = (char)(cb - 'A' + 'a');
        if (ca != cb) return false;
    }
    return *a == '\0' && *b == '\0';
}

const RGBColorSpace *pbrt_colorspace_find(const char *name) {
    ensure_colorspaces();
    if (!name || streq_ci(name, "srgb")) return &g_colorspaces[PBRT_CS_SRGB];
    if (streq_ci(name, "dci-p3") || streq_ci(name, "dcip3")) return &g_colorspaces[PBRT_CS_DCI_P3];
    if (streq_ci(name, "rec2020")) return &g_colorspaces[PBRT_CS_REC2020];
    if (streq_ci(name, "aces2065-1")) return &g_colorspaces[PBRT_CS_ACES2065_1];
    return &g_colorspaces[PBRT_CS_SRGB];
}

RGBSigmoidPoly pbrt_rgb2spec_lookup(const RGBColorSpace *cs, Vec3f rgb) {
    f32 c[3] = {
        f32_clamp(rgb.x, 0.0f, 1.0f),
        f32_clamp(rgb.y, 0.0f, 1.0f),
        f32_clamp(rgb.z, 0.0f, 1.0f)
    };
    if (c[0] == c[1] && c[1] == c[2]) {
        f32 v = c[0];
        if (v <= 0.0f) return (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
        if (v >= 1.0f) return (RGBSigmoidPoly){ 0.0f, 0.0f,  PBRT_INF };
        return (RGBSigmoidPoly){ 0.0f, 0.0f, (v - 0.5f) / c_sqrtf(v * (1.0f - v)) };
    }

    const u8 *blob = cs->rgb2spec_blob;
    i32 res;
    memcpy(&res, blob, sizeof(i32));
    const f32 *z_nodes = (const f32 *)(blob + 4);
    const f32 *data = (const f32 *)(blob + 4 + (usize)res * sizeof(f32));

    i32 maxc = (c[0] > c[1]) ? ((c[0] > c[2]) ? 0 : 2) : ((c[1] > c[2]) ? 1 : 2);
    f32 z = c[maxc];
    f32 inv_z = (f32)(res - 1) / z;
    i32 c1_idx = (maxc == 2) ? 0 : (maxc + 1);
    i32 c2_idx = (maxc == 0) ? 2 : (maxc - 1);
    f32 x = c[c1_idx] * inv_z;
    f32 y = c[c2_idx] * inv_z;

    i32 xi = i32_min((i32)x, res - 2);
    i32 yi = i32_min((i32)y, res - 2);
    /* Branchless FindInterval: last zi where z_nodes[zi] < z */
    isize sz = (isize)res - 2, first = 1;
    while (sz > 0) {
        isize half = sz >> 1;
        isize mid = first + half;
        bool pred = z_nodes[mid] < z;
        first = pred ? (mid + 1) : first;
        sz    = pred ? (sz - half - 1) : half;
    }
    i32 zi = i32_clamp((i32)(first - 1), 0, res - 2);

    f32 dx = x - (f32)xi;
    f32 dy = y - (f32)yi;
    f32 dz = (z - z_nodes[zi]) / (z_nodes[zi + 1] - z_nodes[zi]);

    /* Layout: data[maxc][z][y][x][3] — 4-wide SIMD trilinear across (c0, c1, c2) */
    usize stride_x = 3;
    usize stride_y = (usize)res * stride_x;
    usize stride_z = (usize)res * stride_y;
    usize stride_c = (usize)res * stride_z;
    const f32 *base = data + (usize)maxc * stride_c +
                      (usize)zi * stride_z + (usize)yi * stride_y + (usize)xi * stride_x;

    const f32 *p000 = base;
    const f32 *p100 = base + stride_x;
    const f32 *p010 = base + stride_y;
    const f32 *p110 = base + stride_y + stride_x;
    const f32 *p001 = base + stride_z;
    const f32 *p101 = base + stride_z + stride_x;
    const f32 *p011 = base + stride_z + stride_y;
    const f32 *p111 = base + stride_z + stride_y + stride_x;

    f32x4 v000 = { p000[0], p000[1], p000[2], 0.0f };
    f32x4 v100 = { p100[0], p100[1], p100[2], 0.0f };
    f32x4 v010 = { p010[0], p010[1], p010[2], 0.0f };
    f32x4 v110 = { p110[0], p110[1], p110[2], 0.0f };
    f32x4 v001 = { p001[0], p001[1], p001[2], 0.0f };
    f32x4 v101 = { p101[0], p101[1], p101[2], 0.0f };
    f32x4 v011 = { p011[0], p011[1], p011[2], 0.0f };
    f32x4 v111 = { p111[0], p111[1], p111[2], 0.0f };

    f32x4 vdx = { dx, dx, dx, 0.0f };
    f32x4 vdy = { dy, dy, dy, 0.0f };
    f32x4 vdz = { dz, dz, dz, 0.0f };

    f32x4 c00 = __builtin_elementwise_fma(vdx, v100 - v000, v000);
    f32x4 c10 = __builtin_elementwise_fma(vdx, v110 - v010, v010);
    f32x4 c01 = __builtin_elementwise_fma(vdx, v101 - v001, v001);
    f32x4 c11 = __builtin_elementwise_fma(vdx, v111 - v011, v011);

    f32x4 c0  = __builtin_elementwise_fma(vdy, c10 - c00, c00);
    f32x4 c1  = __builtin_elementwise_fma(vdy, c11 - c01, c01);
    f32x4 res4 = __builtin_elementwise_fma(vdz, c1 - c0, c0);
    return (RGBSigmoidPoly){ res4[0], res4[1], res4[2] };
}

SampledSpectrum pbrt_rgb_albedo_sample(const RGBColorSpace *cs, Vec3f rgb,
                                       const SampledWavelengths *swl) {
    RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, rgb);
    return pbrt_sigmoid_poly_sample(p, swl);
}

SampledSpectrum pbrt_rgb_unbounded_sample(const RGBColorSpace *cs, Vec3f rgb,
                                          const SampledWavelengths *swl) {
    Vec3f clamped = { f32_max(0.0f, rgb.x), f32_max(0.0f, rgb.y), f32_max(0.0f, rgb.z) };
    f32 m = v3_max_comp(clamped);
    f32 scale = 2.0f * m;
    if (scale == 0.0f) return spec_zero();
    RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, v3_scale(clamped, 1.0f / scale));
    return pbrt_sigmoid_poly_sample(p, swl) * scale;
}

SampledSpectrum pbrt_rgb_illuminant_sample(const RGBColorSpace *cs, Vec3f rgb,
                                           const SampledWavelengths *swl) {
    SampledSpectrum u = pbrt_rgb_unbounded_sample(cs, rgb, swl);
    SampledSpectrum ill = pbrt_named_spectrum_sample(cs->illuminant_id, swl);
    return u * ill;
}

/* Bradford Chromatic Adaptation Matrix (exact pbrt-v4 WhiteBalance) */
Mat3 pbrt_white_balance_mat(Vec2f src_white_xy, Vec2f dst_white_xy) {
    static const Mat3 LMS_FROM_XYZ = {{
        {  0.8951f,  0.2664f, -0.1614f },
        { -0.7502f,  1.7135f,  0.0367f },
        {  0.0389f, -0.0685f,  1.0296f }
    }};
    static const Mat3 XYZ_FROM_LMS = {{
        {  0.9869929f, -0.1470543f,  0.1599627f },
        {  0.4323053f,  0.5183603f,  0.0492912f },
        { -0.0085287f,  0.0400428f,  0.9684867f }
    }};
    Vec3f src_xyz = pbrt_xy_to_xyz(src_white_xy, 1.0f);
    Vec3f dst_xyz = pbrt_xy_to_xyz(dst_white_xy, 1.0f);
    Vec3f src_lms = mat3_mul_vec(LMS_FROM_XYZ, src_xyz);
    Vec3f dst_lms = mat3_mul_vec(LMS_FROM_XYZ, dst_xyz);
    Mat3 scale = {{
        { dst_lms.x / src_lms.x, 0.0f, 0.0f },
        { 0.0f, dst_lms.y / src_lms.y, 0.0f },
        { 0.0f, 0.0f, dst_lms.z / src_lms.z }
    }};
    return mat3_mul(XYZ_FROM_LMS, mat3_mul(scale, LMS_FROM_XYZ));
}

/* ============================================================================
 * PixelSensor: 17 Named Camera Sensors + 24 BabelColor ColorChecker Swatches
 * ============================================================================ */

typedef struct SensorDesc {
    const char *name;
    const char *r_name;
    const char *g_name;
    const char *b_name;
} SensorDesc;

static const SensorDesc g_sensor_descs[PBRT_NUM_NAMED_SENSORS] = {
    { "canon_eos_100d",     "canon_eos_100d_r",     "canon_eos_100d_g",     "canon_eos_100d_b" },
    { "canon_eos_1dx_mkii", "canon_eos_1dx_mkii_r", "canon_eos_1dx_mkii_g", "canon_eos_1dx_mkii_b" },
    { "canon_eos_200d",     "canon_eos_200d_r",     "canon_eos_200d_g",     "canon_eos_200d_b" },
    { "canon_eos_200d_mkii","canon_eos_200d_mkii_r","canon_eos_200d_mkii_g","canon_eos_200d_mkii_b" },
    { "canon_eos_5d",       "canon_eos_5d_r",       "canon_eos_5d_g",       "canon_eos_5d_b" },
    { "canon_eos_5d_mkii",  "canon_eos_5d_mkii_r",  "canon_eos_5d_mkii_g",  "canon_eos_5d_mkii_b" },
    { "canon_eos_5d_mkiii", "canon_eos_5d_mkiii_r", "canon_eos_5d_mkiii_g", "canon_eos_5d_mkiii_b" },
    { "canon_eos_5d_mkiv",  "canon_eos_5d_mkiv_r",  "canon_eos_5d_mkiv_g",  "canon_eos_5d_mkiv_b" },
    { "canon_eos_5ds",      "canon_eos_5ds_r",      "canon_eos_5ds_g",      "canon_eos_5ds_b" },
    { "canon_eos_m",        "canon_eos_m_r",        "canon_eos_m_g",        "canon_eos_m_b" },
    { "hasselblad_l1d_20c", "hasselblad_l1d_20c_r", "hasselblad_l1d_20c_g", "hasselblad_l1d_20c_b" },
    { "nikon_d810",         "nikon_d810_r",         "nikon_d810_g",         "nikon_d810_b" },
    { "nikon_d850",         "nikon_d850_r",         "nikon_d850_g",         "nikon_d850_b" },
    { "sony_ilce_6400",     "sony_ilce_6400_r",     "sony_ilce_6400_g",     "sony_ilce_6400_b" },
    { "sony_ilce_7m3",      "sony_ilce_7m3_r",      "sony_ilce_7m3_g",      "sony_ilce_7m3_b" },
    { "sony_ilce_7rm3",     "sony_ilce_7rm3_r",     "sony_ilce_7rm3_g",     "sony_ilce_7rm3_b" },
    { "sony_ilce_9",        "sony_ilce_9_r",        "sony_ilce_9_g",        "sony_ilce_9_b" },
};

/* 24 BabelColor ColorChecker swatch reflectances at 380..730nm in 10nm steps (36 values each) */
static const f32 g_swatches[24][36] = {
    { 0.055f,0.058f,0.061f,0.062f,0.062f,0.062f,0.062f,0.062f,0.062f,0.062f,0.062f,0.063f,
      0.065f,0.070f,0.076f,0.079f,0.081f,0.084f,0.091f,0.103f,0.119f,0.134f,0.143f,0.147f,
      0.151f,0.158f,0.168f,0.179f,0.188f,0.190f,0.186f,0.181f,0.182f,0.187f,0.196f,0.209f },
    { 0.117f,0.143f,0.175f,0.191f,0.196f,0.199f,0.204f,0.213f,0.228f,0.251f,0.280f,0.309f,
      0.329f,0.333f,0.315f,0.286f,0.273f,0.276f,0.277f,0.289f,0.339f,0.420f,0.488f,0.525f,
      0.546f,0.562f,0.578f,0.595f,0.612f,0.625f,0.638f,0.656f,0.678f,0.700f,0.717f,0.734f },
    { 0.130f,0.177f,0.251f,0.306f,0.324f,0.330f,0.333f,0.331f,0.323f,0.311f,0.298f,0.285f,
      0.269f,0.250f,0.231f,0.214f,0.199f,0.185f,0.169f,0.157f,0.149f,0.145f,0.142f,0.141f,
      0.141f,0.141f,0.143f,0.147f,0.152f,0.154f,0.150f,0.144f,0.136f,0.132f,0.135f,0.147f },
    { 0.051f,0.054f,0.056f,0.057f,0.058f,0.059f,0.060f,0.061f,0.062f,0.063f,0.065f,0.067f,
      0.075f,0.101f,0.145f,0.178f,0.184f,0.170f,0.149f,0.133f,0.122f,0.115f,0.109f,0.105f,
      0.104f,0.106f,0.109f,0.112f,0.114f,0.114f,0.112f,0.112f,0.115f,0.120f,0.125f,0.130f },
    { 0.144f,0.198f,0.294f,0.375f,0.408f,0.421f,0.426f,0.426f,0.419f,0.403f,0.379f,0.346f,
      0.311f,0.281f,0.254f,0.229f,0.214f,0.208f,0.202f,0.194f,0.193f,0.200f,0.214f,0.230f,
      0.241f,0.254f,0.279f,0.313f,0.348f,0.366f,0.366f,0.359f,0.358f,0.365f,0.377f,0.398f },
    { 0.136f,0.179f,0.247f,0.297f,0.320f,0.337f,0.355f,0.381f,0.419f,0.466f,0.510f,0.546f,
      0.567f,0.574f,0.569f,0.551f,0.524f,0.488f,0.445f,0.400f,0.350f,0.299f,0.252f,0.221f,
      0.204f,0.196f,0.191f,0.188f,0.191f,0.199f,0.212f,0.223f,0.232f,0.233f,0.229f,0.229f },
    { 0.054f,0.054f,0.053f,0.054f,0.054f,0.055f,0.055f,0.055f,0.056f,0.057f,0.058f,0.061f,
      0.068f,0.089f,0.125f,0.154f,0.174f,0.199f,0.248f,0.335f,0.444f,0.538f,0.587f,0.595f,
      0.591f,0.587f,0.584f,0.584f,0.590f,0.603f,0.620f,0.639f,0.655f,0.663f,0.663f,0.667f },
    { 0.122f,0.164f,0.229f,0.286f,0.327f,0.361f,0.388f,0.400f,0.392f,0.362f,0.316f,0.260f,
      0.209f,0.168f,0.138f,0.117f,0.104f,0.096f,0.090f,0.086f,0.084f,0.084f,0.084f,0.084f,
      0.084f,0.085f,0.090f,0.098f,0.109f,0.123f,0.143f,0.169f,0.205f,0.244f,0.287f,0.332f },
    { 0.096f,0.115f,0.131f,0.135f,0.133f,0.132f,0.130f,0.128f,0.125f,0.120f,0.115f,0.110f,
      0.105f,0.100f,0.095f,0.093f,0.092f,0.093f,0.096f,0.108f,0.156f,0.265f,0.399f,0.500f,
      0.556f,0.579f,0.588f,0.591f,0.593f,0.594f,0.598f,0.602f,0.607f,0.609f,0.609f,0.610f },
    { 0.092f,0.116f,0.146f,0.169f,0.178f,0.173f,0.158f,0.139f,0.119f,0.101f,0.087f,0.075f,
      0.066f,0.060f,0.056f,0.053f,0.051f,0.051f,0.052f,0.052f,0.051f,0.052f,0.058f,0.073f,
      0.096f,0.119f,0.141f,0.166f,0.194f,0.227f,0.265f,0.309f,0.355f,0.396f,0.436f,0.478f },
    { 0.061f,0.061f,0.062f,0.063f,0.064f,0.066f,0.069f,0.075f,0.085f,0.105f,0.139f,0.192f,
      0.271f,0.376f,0.476f,0.531f,0.549f,0.546f,0.528f,0.504f,0.471f,0.428f,0.381f,0.347f,
      0.327f,0.318f,0.312f,0.310f,0.314f,0.327f,0.345f,0.363f,0.376f,0.381f,0.378f,0.379f },
    { 0.063f,0.063f,0.063f,0.064f,0.064f,0.064f,0.065f,0.066f,0.067f,0.068f,0.071f,0.076f,
      0.087f,0.125f,0.206f,0.305f,0.383f,0.431f,0.469f,0.518f,0.568f,0.607f,0.628f,0.637f,
      0.640f,0.642f,0.645f,0.648f,0.651f,0.653f,0.657f,0.664f,0.673f,0.680f,0.684f,0.688f },
    { 0.066f,0.079f,0.102f,0.146f,0.200f,0.244f,0.282f,0.309f,0.308f,0.278f,0.231f,0.178f,
      0.130f,0.094f,0.070f,0.054f,0.046f,0.042f,0.039f,0.038f,0.038f,0.038f,0.038f,0.039f,
      0.039f,0.040f,0.041f,0.042f,0.044f,0.045f,0.046f,0.046f,0.048f,0.052f,0.057f,0.065f },
    { 0.052f,0.053f,0.054f,0.055f,0.057f,0.059f,0.061f,0.066f,0.075f,0.093f,0.125f,0.178f,
      0.246f,0.307f,0.337f,0.334f,0.317f,0.293f,0.262f,0.230f,0.198f,0.165f,0.135f,0.115f,
      0.104f,0.098f,0.094f,0.092f,0.093f,0.097f,0.102f,0.108f,0.113f,0.115f,0.114f,0.114f },
    { 0.050f,0.049f,0.048f,0.047f,0.047f,0.047f,0.047f,0.047f,0.046f,0.045f,0.044f,0.044f,
      0.045f,0.046f,0.047f,0.048f,0.049f,0.050f,0.054f,0.060f,0.072f,0.104f,0.178f,0.312f,
      0.467f,0.581f,0.644f,0.675f,0.690f,0.698f,0.706f,0.715f,0.724f,0.730f,0.734f,0.738f },
    { 0.058f,0.054f,0.052f,0.052f,0.053f,0.054f,0.056f,0.059f,0.067f,0.081f,0.107f,0.152f,
      0.225f,0.336f,0.462f,0.559f,0.616f,0.650f,0.672f,0.694f,0.710f,0.723f,0.731f,0.739f,
      0.746f,0.752f,0.758f,0.764f,0.769f,0.771f,0.776f,0.782f,0.790f,0.796f,0.799f,0.804f },
    { 0.145f,0.195f,0.283f,0.346f,0.362f,0.354f,0.334f,0.306f,0.276f,0.248f,0.218f,0.190f,
      0.168f,0.149f,0.127f,0.107f,0.100f,0.102f,0.104f,0.109f,0.137f,0.200f,0.290f,0.400f,
      0.516f,0.615f,0.687f,0.732f,0.760f,0.774f,0.783f,0.793f,0.803f,0.812f,0.817f,0.825f },
    { 0.108f,0.141f,0.192f,0.236f,0.261f,0.286f,0.317f,0.353f,0.390f,0.426f,0.446f,0.444f,
      0.423f,0.385f,0.337f,0.283f,0.231f,0.185f,0.146f,0.118f,0.101f,0.090f,0.082f,0.076f,
      0.074f,0.073f,0.073f,0.074f,0.076f,0.077f,0.076f,0.075f,0.073f,0.072f,0.074f,0.079f },
    { 0.189f,0.255f,0.423f,0.660f,0.811f,0.862f,0.877f,0.884f,0.891f,0.896f,0.899f,0.904f,
      0.907f,0.909f,0.911f,0.910f,0.911f,0.914f,0.913f,0.916f,0.915f,0.916f,0.914f,0.915f,
      0.918f,0.919f,0.921f,0.923f,0.924f,0.922f,0.922f,0.925f,0.927f,0.930f,0.930f,0.933f },
    { 0.171f,0.232f,0.365f,0.507f,0.567f,0.583f,0.588f,0.590f,0.591f,0.590f,0.588f,0.588f,
      0.589f,0.589f,0.591f,0.590f,0.590f,0.590f,0.589f,0.591f,0.590f,0.590f,0.587f,0.585f,
      0.583f,0.580f,0.578f,0.576f,0.574f,0.572f,0.571f,0.569f,0.568f,0.568f,0.566f,0.566f },
    { 0.144f,0.192f,0.272f,0.331f,0.350f,0.357f,0.361f,0.363f,0.363f,0.361f,0.359f,0.358f,
      0.358f,0.359f,0.360f,0.360f,0.361f,0.361f,0.360f,0.362f,0.362f,0.361f,0.359f,0.358f,
      0.355f,0.352f,0.350f,0.348f,0.345f,0.343f,0.340f,0.338f,0.335f,0.334f,0.332f,0.331f },
    { 0.105f,0.131f,0.163f,0.180f,0.186f,0.190f,0.193f,0.194f,0.194f,0.192f,0.191f,0.191f,
      0.191f,0.192f,0.192f,0.192f,0.192f,0.192f,0.192f,0.193f,0.192f,0.192f,0.191f,0.189f,
      0.188f,0.186f,0.184f,0.182f,0.181f,0.179f,0.178f,0.176f,0.174f,0.173f,0.172f,0.171f },
    { 0.068f,0.077f,0.084f,0.087f,0.089f,0.090f,0.092f,0.092f,0.091f,0.090f,0.090f,0.090f,
      0.090f,0.090f,0.090f,0.090f,0.090f,0.090f,0.090f,0.090f,0.090f,0.089f,0.089f,0.088f,
      0.087f,0.086f,0.086f,0.085f,0.084f,0.084f,0.083f,0.083f,0.082f,0.081f,0.081f,0.081f },
    { 0.031f,0.032f,0.032f,0.033f,0.033f,0.033f,0.033f,0.033f,0.032f,0.032f,0.032f,0.032f,
      0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,
      0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.032f,0.033f }
};

static f64 eval_swatch_clamped(i32 swatch_idx, f32 lambda_nm) {
    if (lambda_nm <= 380.0f) return (f64)g_swatches[swatch_idx][0];
    if (lambda_nm >= 730.0f) return (f64)g_swatches[swatch_idx][35];
    f32 pos = (lambda_nm - 380.0f) * 0.1f;
    i32 i0 = (i32)pos;
    if (i0 >= 35) return (f64)g_swatches[swatch_idx][35];
    f64 t = (f64)(pos - (f32)i0);
    return f64_lerp(t, (f64)g_swatches[swatch_idx][i0], (f64)g_swatches[swatch_idx][i0 + 1]);
}

i32 pbrt_find_sensor_id(const char *sensor_name) {
    if (!sensor_name || sensor_name[0] == '\0' || streq_ci(sensor_name, "cie1931"))
        return 0;
    for (i32 i = 0; i < PBRT_NUM_NAMED_SENSORS; ++i) {
        if (streq_ci(sensor_name, g_sensor_descs[i].name))
            return i + 1;
    }
    return -1;
}

const char *pbrt_sensor_name(i32 sensor_id) {
    if (sensor_id == 0) return "cie1931";
    if (sensor_id >= 1 && sensor_id <= PBRT_NUM_NAMED_SENSORS)
        return g_sensor_descs[sensor_id - 1].name;
    return nullptr;
}

bool pbrt_pixel_sensor_init(PixelSensor *s, const char *sensor_name,
                            const RGBColorSpace *out_cs, f32 wb_temp,
                            f32 imaging_ratio) {
    if (!out_cs) out_cs = pbrt_colorspace_get(PBRT_CS_SRGB);
    i32 sid = pbrt_find_sensor_id(sensor_name);
    if (sid < 0) return false;

    s->sensor_id = sid;
    s->imaging_ratio = imaging_ratio;

    if (sid == 0) {
        /* CIE 1931 XYZ observer */
        memcpy(s->r_lut, g_spec_CIE_X, sizeof(s->r_lut));
        memcpy(s->g_lut, g_spec_CIE_Y, sizeof(s->g_lut));
        memcpy(s->b_lut, g_spec_CIE_Z, sizeof(s->b_lut));

        if (wb_temp > 0.0f) {
            f64 wx = 0.0, wy = 0.0, wz = 0.0;
            for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                f32 lam = PBRT_LAMBDA_MIN + (f32)k;
                f64 d = (f64)pbrt_cie_d_spectrum(wb_temp, lam);
                wx += d * (f64)g_spec_CIE_X[k];
                wy += d * (f64)g_spec_CIE_Y[k];
                wz += d * (f64)g_spec_CIE_Z[k];
            }
            Vec3f src_xyz = { (f32)(wx / PBRT_CIE_Y_INTEGRAL),
                              (f32)(wy / PBRT_CIE_Y_INTEGRAL),
                              (f32)(wz / PBRT_CIE_Y_INTEGRAL) };
            s->xyz_from_sensor_rgb = pbrt_white_balance_mat(pbrt_xyz_to_xy(src_xyz), out_cs->w);
        } else {
            s->xyz_from_sensor_rgb = mat3_identity();
        }
        return true;
    }

    /* Named camera sensor: build 471-entry clamped LUTs over [360..830]nm */
    const SensorDesc *desc = &g_sensor_descs[sid - 1];
    i32 nfr = 0, nfg = 0, nfb = 0, dummy = 0;
    const f32 *rp = pbrt_find_named_spectrum(desc->r_name, &nfr, &dummy);
    const f32 *gp = pbrt_find_named_spectrum(desc->g_name, &nfg, &dummy);
    const f32 *bp = pbrt_find_named_spectrum(desc->b_name, &nfb, &dummy);
    if (!rp || !gp || !bp) return false;

    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        s->r_lut[k] = pbrt_eval_pairs_clamped(rp, nfr, lam);
        s->g_lut[k] = pbrt_eval_pairs_clamped(gp, nfg, lam);
        s->b_lut[k] = pbrt_eval_pairs_clamped(bp, nfb, lam);
    }

    f32 temp = (wb_temp > 0.0f) ? wb_temp : 6500.0f;

    /* Precompute sensorIllum = D(temp) and outIllum over [360..830]nm */
    f64 sensor_illum[PBRT_N_CIE_SAMPLES];
    f64 out_illum[PBRT_N_CIE_SAMPLES];
    f64 sensor_white_g = 0.0;
    f64 sensor_white_y = 0.0;
    f64 out_white_y = 0.0;

    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        sensor_illum[k] = (f64)pbrt_cie_d_spectrum(temp, lam);
        out_illum[k] = (f64)pbrt_named_spectrum_eval(out_cs->illuminant_id, lam);
        sensor_white_g += sensor_illum[k] * (f64)s->g_lut[k];
        sensor_white_y += sensor_illum[k] * (f64)g_spec_CIE_Y[k];
        out_white_y += out_illum[k] * (f64)g_spec_CIE_Y[k];
    }

    /* Project all 24 ColorChecker swatches over full [360..830]nm with [380..730]nm clamping */
    f64 A[24][3];
    f64 B[24][3];
    f64 y_scale = (sensor_white_y / sensor_white_g) / out_white_y;

    for (i32 sw = 0; sw < 24; ++sw) {
        f64 cr = 0.0, cg = 0.0, cb = 0.0;
        f64 ox = 0.0, oy = 0.0, oz = 0.0;
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            f32 lam = PBRT_LAMBDA_MIN + (f32)k;
            f64 refl = eval_swatch_clamped(sw, lam);
            f64 rs = refl * sensor_illum[k];
            f64 ro = refl * out_illum[k];
            cr += rs * (f64)s->r_lut[k];
            cg += rs * (f64)s->g_lut[k];
            cb += rs * (f64)s->b_lut[k];
            ox += ro * (f64)g_spec_CIE_X[k];
            oy += ro * (f64)g_spec_CIE_Y[k];
            oz += ro * (f64)g_spec_CIE_Z[k];
        }
        A[sw][0] = cr / sensor_white_g;
        A[sw][1] = cg / sensor_white_g;
        A[sw][2] = cb / sensor_white_g;
        B[sw][0] = ox * y_scale;
        B[sw][1] = oy * y_scale;
        B[sw][2] = oz * y_scale;
    }

    /* Linear least squares in f64: M = Transpose(Inverse(A^T A) * (A^T B)) */
    Mat3d AtA = {{{0}}}, AtB = {{{0}}};
    for (i32 i = 0; i < 3; ++i) {
        for (i32 j = 0; j < 3; ++j) {
            f64 s_ata = 0.0, s_atb = 0.0;
            for (i32 r = 0; r < 24; ++r) {
                s_ata += A[r][i] * A[r][j];
                s_atb += A[r][i] * B[r][j];
            }
            AtA.m[i][j] = s_ata;
            AtB.m[i][j] = s_atb;
        }
    }
    Mat3d AtA_inv;
    if (!mat3d_inverse(AtA, &AtA_inv)) {
        s->xyz_from_sensor_rgb = mat3_identity();
        return false;
    }
    Mat3d Mt = mat3d_mul(AtA_inv, AtB);
    for (i32 i = 0; i < 3; ++i)
        for (i32 j = 0; j < 3; ++j)
            s->xyz_from_sensor_rgb.m[i][j] = (f32)Mt.m[j][i];

    return true;
}

Vec3f pbrt_pixel_sensor_to_sensor_rgb(const PixelSensor *s, SampledSpectrum L,
                                      const SampledWavelengths *swl) {
    SampledSpectrum Lv = spec_safe_div(L, swl->pdf);
    f32 sr = 0.0f, sg = 0.0f, sb = 0.0f;
    for (i32 i = 0; i < 4; ++i) {
        i32 idx = (i32)c_rintf(swl->lambda[i]) - (i32)PBRT_LAMBDA_MIN;
        if (idx >= 0 && idx < PBRT_N_CIE_SAMPLES) {
            f32 lv = Lv[i];
            sr += s->r_lut[idx] * lv;
            sg += s->g_lut[idx] * lv;
            sb += s->b_lut[idx] * lv;
        }
    }
    f32 k = 0.25f * s->imaging_ratio;
    return (Vec3f){ sr * k, sg * k, sb * k };
}

Vec3f pbrt_pixel_sensor_to_output_rgb(const PixelSensor *s, const RGBColorSpace *out_cs,
                                      Vec3f sensor_rgb) {
    Vec3f xyz = mat3_mul_vec(s->xyz_from_sensor_rgb, sensor_rgb);
    return mat3_mul_vec(out_cs->rgb_from_xyz, xyz);
}
