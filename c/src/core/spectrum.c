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

/* CPU visible sampling only. The FP32 log1p and expm1 reductions follow
 * fdlibm; the expf cubic is from Arm optimized-routines (see LICENSES).
 * The intermediate roundings matter to both the wavelength and its PDF.
 * Do not contract the single-precision polynomial operations. */
#ifdef PBRT_FLOAT_AS_DOUBLE
static Float visible_atanh(Float x) { return c_atanh(x); }
static Float visible_cosh(Float x) { return c_cosh(x); }
#else
static f32 visible_atanh(f32 x) {
#pragma clang fp contract(off)
    f32 a = c_fabsf(x);
    if (!(a < 1.0f)) return c_atanhf(x);
    f32 twice = 2.0f * a;
    f32 arg = a < 0.5f ? twice + twice * a / (1.0f - a) : twice / (1.0f - a);

    /* Reduce 1 + arg = 2^k (1 + f) around sqrt(2), retaining the lost part. */
    f32 k = 0.0f, err = 0.0f, f = arg;
    if (arg >= 0.414213568f) {
        f32 u = 1.0f + arg;
        err = (u >= 2.0f ? 1.0f - (u - arg) : arg - (u - 1.0f)) / u;
        u32 bits = f32_to_u32(u), fraction = bits & 0x7fffffu;
        i32 exponent = fraction >= 0x3504f7u ? 126 : 127;
        k = (f32)((i32)(bits >> 23) - exponent);
        f = u32_to_f32(fraction | ((u32)exponent << 23)) - 1.0f;
    }
    f32 s = f / (2.0f + f), q = s * s, h = 0.5f * f * f;
    f32 p = 0.15313838422f + q * 0.1479819864f;
    p = 0.1818357259f + q * p;
    p = 0.22222198546f + q * p;
    p = 0.2857142985f + q * p;
    p = 0.400000006f + q * p;
    p = 0.66666668653f + q * p;
    f32 tail = s * (h + q * p) + (k * 9.0580006145e-6f + err);
    f32 l = k * 0.69313812256f - ((h - tail) - f);
    return c_copysignf(0.5f * l, x);
}

/* Input is |0.0072 (lambda - 538)| for a wavelength in [360,830] nm.
 * Use expm1 below ln(2)/2, avoiding the cancellation in exp(x)-1. */
static f32 visible_cosh(f32 x) {
#pragma clang fp contract(off)
    x = c_fabsf(x);
    if (x < 0.3465735903f) {
        f32 half = 0.5f * x, q = x * half;
        f32 p = 4.008217729e-6f - q * 2.010992188e-7f;
        p = -7.936508383e-5f + q * p;
        p = 0.001587301609f + q * p;
        p = -0.03333333507f + q * p;
        f32 r = 1.0f + q * p, t = 3.0f - r * half;
        f32 e = q * ((r - t) / (6.0f - x * t));
        f32 m = x - (x * e - q);
        return 1.0f + m * m / (2.0f * (1.0f + m));
    }
    /* expf first rounds to binary32. Its internal range reduction uses
     * binary64, with scale[j] = 2^(j/32) and 16 <= i <= 97. */
    static const f64 scale[32] = {
        0x1.0000000000000p+0, 0x1.059b0d3158574p+0, 0x1.0b5586cf9890fp+0, 0x1.11301d0125b51p+0,
        0x1.172b83c7d517bp+0, 0x1.1d4873168b9aap+0, 0x1.2387a6e756238p+0, 0x1.29e9df51fdee1p+0,
        0x1.306fe0a31b715p+0, 0x1.371a7373aa9cbp+0, 0x1.3dea64c123422p+0, 0x1.44e086061892dp+0,
        0x1.4bfdad5362a27p+0, 0x1.5342b569d4f82p+0, 0x1.5ab07dd485429p+0, 0x1.6247eb03a5585p+0,
        0x1.6a09e667f3bcdp+0, 0x1.71f75e8ec5f74p+0, 0x1.7a11473eb0187p+0, 0x1.82589994cce13p+0,
        0x1.8ace5422aa0dbp+0, 0x1.93737b0cdc5e5p+0, 0x1.9c49182a3f090p+0, 0x1.a5503b23e255dp+0,
        0x1.ae89f995ad3adp+0, 0x1.b7f76f2fb5e47p+0, 0x1.c199bdd85529cp+0, 0x1.cb720dcef9069p+0,
        0x1.d5818dcfba487p+0, 0x1.dfc97337b9b5fp+0, 0x1.ea4afa2a490dap+0, 0x1.f50765b6e4540p+0,
    };
    f64 z = x * 0x1.71547652b82fep+5;
    u32 i = (u32)(z + 0.5);
    f64 r = (z - i) * 0x1p-5;
    f64 a = c_fma(0x1.c6af84b912394p-5, r, 0x1.ebfce50fac4f3p-3);
    f64 b = c_fma(0x1.62e42ff0c52d6p-1, r, 1.0);
    f32 e = (f32)((scale[i & 31] * (1u << (i >> 5))) * c_fma(a, r * r, b));
    return 0.5f * e + 0.5f / e;
}
#endif

SampledWavelengths pbrt_swl_sample_visible(Float u) {
    SampledWavelengths swl;
    swl.secondary_terminated = false;
    for (i32 i = 0; i < PBRT_N_SPECTRUM; ++i) {
        Float up = u + (Float)i / PBRT_N_SPECTRUM;
        if (up > PBRT_F(1.0)) up -= PBRT_F(1.0);
        Float t = cf_fma(-PBRT_F(1.82750197), up, PBRT_F(0.85691062));
        Float lambda = cf_fma(-PBRT_F(138.888889), visible_atanh(t), PBRT_F(538.0));
        swl.lambda[i] = lambda;
        /* The PDF and support test use the rounded wavelength, including
         * the up == 1 lane of PowerLightSampler's fixed packet. */
        if (lambda < PBRT_LAMBDA_MIN || lambda > PBRT_LAMBDA_MAX) {
            swl.pdf[i] = PBRT_F(0.0);
        } else {
            Float ch = visible_cosh(PBRT_F(0.0072) * (lambda - PBRT_F(538.0)));
            swl.pdf[i] = PBRT_F(0.0039398042) / (ch * ch);
        }
    }
    return swl;
}

SampledWavelengths pbrt_swl_sample_uniform(Float u, Float lambda_min, Float lambda_max) {
    SampledWavelengths swl;
    swl.secondary_terminated = false;
    Float span = lambda_max - lambda_min;
    Float l0 = cf_lerp(u, lambda_min, lambda_max);
    Float delta = span * PBRT_F(0.25);
    Float p = PBRT_F(1.0) / span;
    swl.lambda[0] = l0;
    swl.pdf[0] = p;
    for (i32 i = 1; i < 4; ++i) {
        Float li = swl.lambda[i - 1] + delta;
        if (li > lambda_max) li = lambda_min + (li - lambda_max);
        swl.lambda[i] = li;
        swl.pdf[i] = p;
    }
    return swl;
}

Vec3f pbrt_cie_xyz_eval(Float lambda_nm) {
    i32 idx = pbrt_spectral_index(lambda_nm);
    if (idx < 0 || idx >= PBRT_N_CIE_SAMPLES)
        return (Vec3f){ PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
    return (Vec3f){ g_spec_CIE_X[idx], g_spec_CIE_Y[idx], g_spec_CIE_Z[idx] };
}

Vec3f pbrt_swl_to_xyz(SampledSpectrum L, const SampledWavelengths *swl) {
    SampledSpectrum Lv = spec_safe_div(L, swl->pdf);
    Float sx = PBRT_F(0.0), sy = PBRT_F(0.0), sz = PBRT_F(0.0);
    for (i32 i = 0; i < 4; ++i) {
        i32 idx = pbrt_spectral_index(swl->lambda[i]);
        if (idx >= 0 && idx < PBRT_N_CIE_SAMPLES) {
            Float lv = Lv[i];
            sx += g_spec_CIE_X[idx] * lv;
            sy += g_spec_CIE_Y[idx] * lv;
            sz += g_spec_CIE_Z[idx] * lv;
        }
    }
    Float inv = PBRT_F(0.25) / PBRT_CIE_Y_INTEGRAL;
    return (Vec3f){ sx * inv, sy * inv, sz * inv };
}

Float pbrt_swl_to_y(SampledSpectrum L, const SampledWavelengths *swl) {
    /* SampledSpectrum::y evaluates the response before SafeDiv. */
    SampledSpectrum weighted = {};
    for (i32 i = 0; i < 4; ++i) {
        i32 idx = pbrt_spectral_index(swl->lambda[i]);
        if (idx >= 0 && idx < PBRT_N_CIE_SAMPLES)
            weighted[i] = g_spec_CIE_Y[idx] * L[i];
    }
    SampledSpectrum terms = spec_safe_div(weighted, swl->pdf);
    Float sy = terms[0] + terms[1] + terms[2] + terms[3];
    return (sy * PBRT_F(0.25)) / PBRT_CIE_Y_INTEGRAL;
}

/* ============================================================================
 * Blackbody, Endpoint-Clamped Piecewise Linear, Named Spectra & CIE D
 * ============================================================================ */

static constexpr Float c_light = PBRT_F(299792458.0);
static constexpr Float planck_h = PBRT_F(6.62606957e-34);
static constexpr Float boltzmann_k = PBRT_F(1.3806488e-23);

/* Same Pow<5> grouping and rounding for scalar and cached emission. */
static Float planck_radiance(Float lambda5, Float lambda_k, Float T) {
    Float arg = (planck_h * c_light) / (lambda_k * T);
    Float denom = lambda5 * (pbrt_fast_exp(arg) - PBRT_F(1.0));
    return denom > PBRT_F(0.0) ? (PBRT_F(2.0) * planck_h * c_light * c_light) / denom : PBRT_F(0.0);
}

Float pbrt_blackbody(Float lambda_nm, Float T) {
    if (!(T > PBRT_F(0.0) && lambda_nm > PBRT_F(0.0))) return PBRT_F(0.0);
    Float l = lambda_nm * PBRT_F(1e-9), l2 = l * l;
    return planck_radiance(l2 * l2 * l, l * boltzmann_k, T);
}

Float pbrt_blackbody_norm(Float lambda_nm, Float T) {
    if (!(T > PBRT_F(0.0))) return PBRT_F(0.0);
    Float lambda_max = PBRT_F(2.8977721e-3) / T;
    Float peak = pbrt_blackbody(lambda_max * PBRT_F(1e9), T);
    return peak > PBRT_F(0.0) ? pbrt_blackbody(lambda_nm, T) * (PBRT_F(1.0) / peak) : PBRT_F(0.0);
}

SampledSpectrum pbrt_blackbody_cached(Float T, bool normalize, const SampledWavelengths *swl,
                                      PbrtBlackbodyCache *cache) {
    if (!(T > PBRT_F(0.0))) return spec_zero();
#ifndef PBRT_FLOAT_AS_DOUBLE
    if (normalize) {
        // Direct normalized Planck formula in nanometers (4-wide SIMD pbrt_fast_exp4, zero peak exp):
        // Le(lam)/Le(lamMax) = (lamMax_nm / lam)^5 * (FastExp(4.9651145935f) - 1) / (FastExp(hc/(kb*T*lam*1e-9)) - 1)
        const f32 lam_max_nm = 2.8977721e6f / T;
        const f32 hc_over_kb_t_nm = 1.43877695998e7f / T;
        const f32x4 lv = swl->lambda;
        const f32x4 vzero = spec_zero();
        const f32x4 vone = spec_splat(1.0f);
        const i32x4 valid = (lv > vzero);
        const f32x4 safe_lv = valid ? lv : vone;
        const f32x4 ratio = spec_splat(lam_max_nm) / safe_lv;
        const f32x4 r2 = ratio * ratio;
        const f32x4 r5 = (r2 * r2) * ratio;
        const f32x4 exp_arg = spec_splat(hc_over_kb_t_nm) / safe_lv;
        const f32x4 denom = pbrt_fast_exp4(exp_arg) - vone;
        const i32x4 good = valid & (denom > vzero) & (denom < spec_splat(__builtin_inff()));
        const f32x4 safe_denom = good ? denom : vone;
        // pbrt_fast_exp(1.43877695998e7f / 2.8977721e6f) - 1.0f so peak matches pbrt_blackbody(lamMax, T) == 1.0f
        const f32x4 le = (r5 * spec_splat(142.33909606933594f)) / safe_denom;
        return good ? le : vzero;
    }
#endif
    if (!cache->ready ||
        cache->cached_lambda[0] != swl->lambda[0] ||
        cache->cached_lambda[1] != swl->lambda[1] ||
        cache->cached_lambda[2] != swl->lambda[2] ||
        cache->cached_lambda[3] != swl->lambda[3]) {
        Float4 l = swl->lambda * PBRT_F(1e-9), l2 = l * l;
        cache->cached_lambda = swl->lambda;
        cache->lambda5 = l2 * l2 * l;
        cache->lambda_k = l * boltzmann_k;
        cache->ready = true;
    }
    Float scale = PBRT_F(1.0);
    if (normalize) {
        Float lambda_max = PBRT_F(2.8977721e-3) / T;
        Float peak = pbrt_blackbody(lambda_max * PBRT_F(1e9), T);
        if (!(peak > PBRT_F(0.0))) return spec_zero();
        scale = PBRT_F(1.0) / peak;
    }
    const Float4 vzero = spec_zero();
    const Float4 vone = spec_splat(PBRT_F(1.0));
    const FloatMask4 lk_pos = (cache->lambda_k > vzero);
    const Float4 safe_lk = lk_pos ? cache->lambda_k : vone;
    const Float4 arg = spec_splat(planck_h * c_light) / (safe_lk * T);
    const Float4 denom = cache->lambda5 * (pbrt_fast_exp4(arg) - vone);
    const FloatMask4 good = lk_pos & (denom > vzero);
    const Float4 safe_denom = good ? denom : vone;
    const Float4 le = good ? (spec_splat(PBRT_F(2.0) * planck_h * c_light * c_light) / safe_denom) : vzero;
    return le * scale;
}

SampledSpectrum pbrt_blackbody_sample(Float T, bool normalize, const SampledWavelengths *swl) {
    PbrtBlackbodyCache cache = {};
    return pbrt_blackbody_cached(T, normalize, swl, &cache);
}

/* Exact PiecewiseLinearSpectrum::FromInterleaved endpoint clamping */
Float pbrt_eval_pairs_clamped(const Float *pairs, i32 n_floats, Float lambda_nm) {
    if (!pairs || n_floats < 2) return PBRT_F(0.0);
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
    Float l0 = pairs[2 * lo], l1 = pairs[2 * (lo + 1)];
    Float t = (l1 > l0) ? ((lambda_nm - l0) / (l1 - l0)) : PBRT_F(0.0);
    return cf_lerp(t, pairs[2 * lo + 1], pairs[2 * (lo + 1) + 1]);
}

static SysSpinlock g_named_norm_lock = {0};
static atomic_int  g_named_norm_ready = 0;
static Float         g_named_norm_scales[128];
static Float        *g_named_dense[128];   // 472 pre-scaled f32s for integer-knot spectra (exact linear interp)
static u8         *g_named_hint[128];    // 471 knot-index hints for fractional-knot metal spectra

static void ensure_named_norm_scales(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_named_norm_ready, memory_order_acquire))) return;
    sys_spin_lock(&g_named_norm_lock);
    if (!atomic_load_explicit(&g_named_norm_ready, memory_order_relaxed)) {
        i32 cnt = g_named_spectra_count;
        if (cnt > 128) cnt = 128;
        for (i32 id = 0; id < cnt; ++id) {
            const Float *pairs = g_named_spectra[id].data;
            i32 nf = g_named_spectra[id].num_floats;
            if (g_named_spectra[id].normalize) {
                Float ip = PBRT_F(0.0);
                for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                    Float lam = PBRT_LAMBDA_MIN + (Float)k;
                    Float v = pbrt_eval_pairs_clamped(pairs, nf, lam);
                    ip += v * g_spec_CIE_Y[k];
                }
                g_named_norm_scales[id] = (ip > PBRT_F(0.0)) ? PBRT_CIE_Y_INTEGRAL / ip : PBRT_F(1.0);
            } else {
                g_named_norm_scales[id] = PBRT_F(1.0);
            }

            // Check if all interior knots in (360, 830) lie on integer wavelengths
            bool int_knots = true;
            i32 n = nf / 2;
            for (i32 j = 0; j < n; ++j) {
                Float l = pairs[2 * j];
                if (l > PBRT_LAMBDA_MIN && l < PBRT_LAMBDA_MAX && cf_fabs(l - cf_rint(l)) > PBRT_F(1e-4)) {
                    int_knots = false;
                    break;
                }
            }
            if (int_knots) {
                Float *tbl = (Float *)sys_alloc(472u * sizeof(Float));
                if (tbl) {
                    Float sc = g_named_norm_scales[id];
                    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k)
                        tbl[k] = pbrt_eval_pairs_clamped(pairs, nf, PBRT_LAMBDA_MIN + (Float)k) * sc;
                    tbl[471] = tbl[470];
                    g_named_dense[id] = tbl;
                }
            } else if (n > 1 && n <= 255) {
                u8 *hint = (u8 *)sys_alloc((usize)PBRT_N_CIE_SAMPLES);
                if (hint) {
                    i32 lo = 0;
                    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                        Float lam = PBRT_LAMBDA_MIN + (Float)k;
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

PBRT_INLINE Float named_eval_ready(i32 id, Float lambda_nm) {
    if (PBRT_LIKELY(id < 128 && lambda_nm >= PBRT_LAMBDA_MIN && lambda_nm <= PBRT_LAMBDA_MAX)) {
        const Float *dense = g_named_dense[id];
        if (PBRT_LIKELY(dense != nullptr)) {
            Float off = lambda_nm - PBRT_LAMBDA_MIN;
            i32 idx = (i32)off;
            Float frac = off - (Float)idx;
            return cf_fma(frac, dense[idx + 1] - dense[idx], dense[idx]);
        }
        const u8 *hint = g_named_hint[id];
        if (hint != nullptr) {
            const Float *pairs = g_named_spectra[id].data;
            i32 n = g_named_spectra[id].num_floats / 2;
            if (lambda_nm <= pairs[0]) return pairs[1] * g_named_norm_scales[id];
            if (lambda_nm >= pairs[2 * (n - 1)]) return pairs[2 * n - 1] * g_named_norm_scales[id];
            i32 lo = (i32)hint[(i32)(lambda_nm - PBRT_LAMBDA_MIN)];
            while (lo + 1 < n - 1 && pairs[2 * (lo + 1)] <= lambda_nm) ++lo;
            Float l0 = pairs[2 * lo], l1 = pairs[2 * (lo + 1)];
            Float t = (l1 > l0) ? ((lambda_nm - l0) / (l1 - l0)) : PBRT_F(0.0);
            return cf_fma(t, pairs[2 * (lo + 1) + 1] - pairs[2 * lo + 1], pairs[2 * lo + 1]) *
                   g_named_norm_scales[id];
        }
    }
    Float raw = pbrt_eval_pairs_clamped(g_named_spectra[id].data,
                                      g_named_spectra[id].num_floats, lambda_nm);
    return raw * (id < 128 ? g_named_norm_scales[id] : PBRT_F(1.0));
}

Float pbrt_named_spectrum_eval(i32 id, Float lambda_nm) {
    if (id < 0 || id >= g_named_spectra_count) return PBRT_F(0.0);
    ensure_named_norm_scales();
    return named_eval_ready(id, lambda_nm);
}

SampledSpectrum pbrt_named_spectrum_sample(i32 id, const SampledWavelengths *swl) {
    if (PBRT_UNLIKELY(id < 0 || id >= g_named_spectra_count)) return spec_zero();
    ensure_named_norm_scales();
    if (PBRT_LIKELY(id < 128)) {
        const Float *dense = g_named_dense[id];
        if (PBRT_LIKELY(dense != nullptr)) {
            Float l0 = swl->lambda[0], l1 = swl->lambda[1];
            Float l2 = swl->lambda[2], l3 = swl->lambda[3];
            if (PBRT_LIKELY(l0 >= PBRT_LAMBDA_MIN && l0 <= PBRT_LAMBDA_MAX &&
                            l1 >= PBRT_LAMBDA_MIN && l1 <= PBRT_LAMBDA_MAX &&
                            l2 >= PBRT_LAMBDA_MIN && l2 <= PBRT_LAMBDA_MAX &&
                            l3 >= PBRT_LAMBDA_MIN && l3 <= PBRT_LAMBDA_MAX)) {
                Float o0 = l0 - PBRT_LAMBDA_MIN, o1 = l1 - PBRT_LAMBDA_MIN;
                Float o2 = l2 - PBRT_LAMBDA_MIN, o3 = l3 - PBRT_LAMBDA_MIN;
                i32 i0 = (i32)o0, i1 = (i32)o1, i2 = (i32)o2, i3 = (i32)o3;
                Float4 d0 = { dense[i0], dense[i1], dense[i2], dense[i3] };
                Float4 d1 = { dense[i0 + 1], dense[i1 + 1], dense[i2 + 1], dense[i3 + 1] };
                Float4 fr = { o0 - (Float)i0, o1 - (Float)i1, o2 - (Float)i2, o3 - (Float)i3 };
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

Float pbrt_cie_d_spectrum(Float temperature, Float lambda_nm) {
    Float cct = temperature * PBRT_F(1.4388) / PBRT_F(1.4380);
    if (cct < PBRT_F(4000.0)) return pbrt_blackbody_norm(lambda_nm, cct);
    Float x;
    if (cct <= PBRT_F(7000.0))
        x = -PBRT_F(4.607) * PBRT_F(1e9) / (cct * cct * cct) + PBRT_F(2.9678) * PBRT_F(1e6) / (cct * cct) +
            PBRT_F(0.09911) * PBRT_F(1e3) / cct + PBRT_F(0.244063);
    else
        x = -PBRT_F(2.0064) * PBRT_F(1e9) / (cct * cct * cct) + PBRT_F(1.9018) * PBRT_F(1e6) / (cct * cct) +
            PBRT_F(0.24748) * PBRT_F(1e3) / cct + PBRT_F(0.23704);
    Float y = -PBRT_F(3.0) * x * x + PBRT_F(2.870) * x - PBRT_F(0.275);
    Float M = PBRT_F(0.0241) + PBRT_F(0.2562) * x - PBRT_F(0.7341) * y;
    Float M1 = (-PBRT_F(1.3515) - PBRT_F(1.7703) * x + PBRT_F(5.9114) * y) / M;
    Float M2 = (PBRT_F(0.0300) - PBRT_F(31.4424) * x + PBRT_F(30.0717) * y) / M;

    /* CIE S0/S1/S2 table: 107 points from 300..830nm in 5nm steps */
    const i32 n_s = 107;
    if (lambda_nm < g_spec_CIE_S_lambda[0] || lambda_nm > g_spec_CIE_S_lambda[n_s - 1])
        return PBRT_F(0.0);
    i32 idx = (i32)pbrt_find_interval((usize)n_s, g_spec_CIE_S_lambda, lambda_nm);
    Float l0 = g_spec_CIE_S_lambda[idx];
    Float l1 = g_spec_CIE_S_lambda[idx + 1];
    Float t = (l1 > l0) ? ((lambda_nm - l0) / (l1 - l0)) : PBRT_F(0.0);
    /* D() forms each knot before interpolating; the final 0.01 literal is double. */
    Float a = (Float)((g_spec_CIE_S0[idx] + M1 * g_spec_CIE_S1[idx] + M2 * g_spec_CIE_S2[idx]) * 0.01);
    ++idx;
    Float b = (Float)((g_spec_CIE_S0[idx] + M1 * g_spec_CIE_S1[idx] + M2 * g_spec_CIE_S2[idx]) * 0.01);
    return cf_lerp(t, a, b);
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
    Float wx = PBRT_F(0.0), wy = PBRT_F(0.0), wz = PBRT_F(0.0);
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float lam = PBRT_LAMBDA_MIN + (Float)k;
        Float iv = pbrt_named_spectrum_eval(cs->illuminant_id, lam);
        wx += iv * g_spec_CIE_X[k];
        wy += iv * g_spec_CIE_Y[k];
        wz += iv * g_spec_CIE_Z[k];
    }
    Vec3f W = { wx / PBRT_CIE_Y_INTEGRAL,
                wy / PBRT_CIE_Y_INTEGRAL,
                wz / PBRT_CIE_Y_INTEGRAL };
    cs->w = pbrt_xyz_to_xy(W);

    Vec3f R = pbrt_xy_to_xyz(r, PBRT_F(1.0));
    Vec3f G = pbrt_xy_to_xyz(g, PBRT_F(1.0));
    Vec3f B = pbrt_xy_to_xyz(b, PBRT_F(1.0));

    Mat3 rgb_mat = {{
        { R.x, G.x, B.x },
        { R.y, G.y, B.y },
        { R.z, G.z, B.z }
    }};
    Mat3 rgb_inv;
    mat3_inverse(rgb_mat, &rgb_inv);
    Vec3f C = mat3_mul_vec(rgb_inv, W);
    Mat3 diag = {{
        { C.x, PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), C.y, PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(0.0), C.z }
    }};
    cs->xyz_from_rgb = mat3_mul(rgb_mat, diag);
    mat3_inverse(cs->xyz_from_rgb, &cs->rgb_from_xyz);
}

static void ensure_colorspaces(void) {
    if (atomic_load_explicit(&g_cs_ready, memory_order_acquire)) return;
    sys_spin_lock(&g_cs_lock);
    if (!atomic_load_explicit(&g_cs_ready, memory_order_relaxed)) {
        init_single_colorspace(&g_colorspaces[PBRT_CS_SRGB], PBRT_CS_SRGB, "srgb",
                               vec2(PBRT_F(0.64), PBRT_F(0.33)), vec2(PBRT_F(0.30), PBRT_F(0.60)), vec2(PBRT_F(0.15), PBRT_F(0.06)),
                               "stdillum-D65", g_rgb2spec_srgb);
        init_single_colorspace(&g_colorspaces[PBRT_CS_DCI_P3], PBRT_CS_DCI_P3, "dci-p3",
                               vec2(PBRT_F(0.68), PBRT_F(0.32)), vec2(PBRT_F(0.265), PBRT_F(0.690)), vec2(PBRT_F(0.15), PBRT_F(0.06)),
                               "stdillum-D65", g_rgb2spec_dci_p3);
        init_single_colorspace(&g_colorspaces[PBRT_CS_REC2020], PBRT_CS_REC2020, "rec2020",
                               vec2(PBRT_F(0.708), PBRT_F(0.292)), vec2(PBRT_F(0.170), PBRT_F(0.797)), vec2(PBRT_F(0.131), PBRT_F(0.046)),
                               "stdillum-D65", g_rgb2spec_rec2020);
        init_single_colorspace(&g_colorspaces[PBRT_CS_ACES2065_1], PBRT_CS_ACES2065_1, "aces2065-1",
                               vec2(PBRT_F(0.7347), PBRT_F(0.2653)), vec2(PBRT_F(0.0), PBRT_F(1.0)), vec2(PBRT_F(0.0001), -PBRT_F(0.077)),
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
    Float c[3] = {
        cf_clamp(rgb.x, PBRT_F(0.0), PBRT_F(1.0)),
        cf_clamp(rgb.y, PBRT_F(0.0), PBRT_F(1.0)),
        cf_clamp(rgb.z, PBRT_F(0.0), PBRT_F(1.0))
    };
    if (c[0] == c[1] && c[1] == c[2]) {
        Float v = c[0];
        if (v <= PBRT_F(0.0)) return (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), -PBRT_INF };
        if (v >= PBRT_F(1.0)) return (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0),  PBRT_INF };
        return (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), (v - PBRT_F(0.5)) / cf_sqrt(v * (PBRT_F(1.0) - v)) };
    }

    const u8 *blob = cs->rgb2spec_blob;
    i32 res;
    memcpy(&res, blob, sizeof(i32));
    const f32 *z_nodes = (const f32 *)(blob + 4);
    const f32 *data = (const f32 *)(blob + 4 + (usize)res * sizeof(f32));

    i32 maxc = (c[0] > c[1]) ? ((c[0] > c[2]) ? 0 : 2) : ((c[1] > c[2]) ? 1 : 2);
    Float z = c[maxc];
    i32 c1_idx = (maxc == 2) ? 0 : (maxc + 1);
    i32 c2_idx = (maxc == 0) ? 2 : (maxc - 1);
    Float x = c[c1_idx] * (Float)(res - 1) / z;
    Float y = c[c2_idx] * (Float)(res - 1) / z;

    i32 xi = i32_min((i32)x, res - 2);
    i32 yi = i32_min((i32)y, res - 2);
    /* Branchless FindInterval: last zi where z_nodes[zi] < z */
    isize sz = (isize)res - 2, first = 1;
    while (sz > 0) {
        isize half = sz >> 1;
        isize mid = first + half;
        bool pred = (Float)z_nodes[mid] < z;
        first = pred ? (mid + 1) : first;
        sz    = pred ? (sz - half - 1) : half;
    }
    i32 zi = i32_clamp((i32)(first - 1), 0, res - 2);

    Float dx = x - (Float)xi;
    Float dy = y - (Float)yi;
    Float dz = (z - (Float)z_nodes[zi]) / ((Float)z_nodes[zi + 1] - (Float)z_nodes[zi]);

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

    Float4 v000 = { p000[0], p000[1], p000[2], PBRT_F(0.0) };
    Float4 v100 = { p100[0], p100[1], p100[2], PBRT_F(0.0) };
    Float4 v010 = { p010[0], p010[1], p010[2], PBRT_F(0.0) };
    Float4 v110 = { p110[0], p110[1], p110[2], PBRT_F(0.0) };
    Float4 v001 = { p001[0], p001[1], p001[2], PBRT_F(0.0) };
    Float4 v101 = { p101[0], p101[1], p101[2], PBRT_F(0.0) };
    Float4 v011 = { p011[0], p011[1], p011[2], PBRT_F(0.0) };
    Float4 v111 = { p111[0], p111[1], p111[2], PBRT_F(0.0) };

    Float4 vdx = { dx, dx, dx, PBRT_F(0.0) };
    Float4 vdy = { dy, dy, dy, PBRT_F(0.0) };
    Float4 vdz = { dz, dz, dz, PBRT_F(0.0) };

    /* Match the CPU table's Lerp: round t*b before fusing (1-t)*a. */
    Float4 c00 = __builtin_elementwise_fma(PBRT_F(1.0) - vdx, v000, vdx * v100);
    Float4 c10 = __builtin_elementwise_fma(PBRT_F(1.0) - vdx, v010, vdx * v110);
    Float4 c01 = __builtin_elementwise_fma(PBRT_F(1.0) - vdx, v001, vdx * v101);
    Float4 c11 = __builtin_elementwise_fma(PBRT_F(1.0) - vdx, v011, vdx * v111);
    Float4 c0 = __builtin_elementwise_fma(PBRT_F(1.0) - vdy, c00, vdy * c10);
    Float4 c1 = __builtin_elementwise_fma(PBRT_F(1.0) - vdy, c01, vdy * c11);
    Float4 res4 = __builtin_elementwise_fma(PBRT_F(1.0) - vdz, c0, vdz * c1);
    return (RGBSigmoidPoly){ res4[0], res4[1], res4[2] };
}

SampledSpectrum pbrt_rgb_albedo_sample(const RGBColorSpace *cs, Vec3f rgb,
                                       const SampledWavelengths *swl) {
    RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, rgb);
    return pbrt_sigmoid_poly_sample(p, swl);
}

SampledSpectrum pbrt_rgb_unbounded_sample(const RGBColorSpace *cs, Vec3f rgb,
                                          const SampledWavelengths *swl) {
    Vec3f clamped = { cf_max(PBRT_F(0.0), rgb.x), cf_max(PBRT_F(0.0), rgb.y), cf_max(PBRT_F(0.0), rgb.z) };
    Float m = v3_max_comp(clamped);
    Float scale = PBRT_F(2.0) * m;
    if (scale == PBRT_F(0.0)) return spec_zero();
    RGBSigmoidPoly p = pbrt_rgb2spec_scaled(cs, clamped, scale);
    return pbrt_sigmoid_poly_sample(p, swl) * scale;
}

Float pbrt_illuminant_eval(const RGBColorSpace *cs, Float lambda_nm) {
    i32 bin = pbrt_spectral_index(lambda_nm);
    return bin < 0 ? PBRT_F(0.0) : pbrt_named_spectrum_eval(cs->illuminant_id, PBRT_LAMBDA_MIN + (Float)bin);
}

SampledSpectrum pbrt_illuminant_sample(const RGBColorSpace *cs, const SampledWavelengths *swl) {
    i32 id = cs->illuminant_id;
    if (id < 0 || id >= g_named_spectra_count) return spec_zero();
    ensure_named_norm_scales();
    const Float *dense = id < 128 ? g_named_dense[id] : nullptr;
    SampledSpectrum ill = {};
    for (i32 i = 0; i < 4; ++i) {
        i32 bin = pbrt_spectral_index(swl->lambda[i]);
        if (bin >= 0)
            ill[i] = dense ? dense[bin] : named_eval_ready(id, PBRT_LAMBDA_MIN + (Float)bin);
    }
    return ill;
}

SampledSpectrum pbrt_rgb_illuminant_sample(const RGBColorSpace *cs, Vec3f rgb,
                                           const SampledWavelengths *swl) {
    SampledSpectrum u = pbrt_rgb_unbounded_sample(cs, rgb, swl);
    SampledSpectrum ill = pbrt_illuminant_sample(cs, swl);
    return u * ill;
}

/* Bradford Chromatic Adaptation Matrix (exact pbrt-v4 WhiteBalance) */
Mat3 pbrt_white_balance_mat(Vec2f src_white_xy, Vec2f dst_white_xy) {
    static const Mat3 LMS_FROM_XYZ = {{
        {  PBRT_F(0.8951),  PBRT_F(0.2664), -PBRT_F(0.1614) },
        { -PBRT_F(0.7502),  PBRT_F(1.7135),  PBRT_F(0.0367) },
        {  PBRT_F(0.0389), -PBRT_F(0.0685),  PBRT_F(1.0296) }
    }};
    static const Mat3 XYZ_FROM_LMS = {{
        {  PBRT_F(0.9869929), -PBRT_F(0.1470543),  PBRT_F(0.1599627) },
        {  PBRT_F(0.4323053),  PBRT_F(0.5183603),  PBRT_F(0.0492912) },
        { -PBRT_F(0.0085287),  PBRT_F(0.0400428),  PBRT_F(0.9684867) }
    }};
    Vec3f src_xyz = pbrt_xy_to_xyz(src_white_xy, PBRT_F(1.0));
    Vec3f dst_xyz = pbrt_xy_to_xyz(dst_white_xy, PBRT_F(1.0));
    Vec3f src_lms = mat3_mul_vec(LMS_FROM_XYZ, src_xyz);
    Vec3f dst_lms = mat3_mul_vec(LMS_FROM_XYZ, dst_xyz);
    Mat3 scale = {{
        { dst_lms.x / src_lms.x, PBRT_F(0.0), PBRT_F(0.0) },
        { PBRT_F(0.0), dst_lms.y / src_lms.y, PBRT_F(0.0) },
        { PBRT_F(0.0), PBRT_F(0.0), dst_lms.z / src_lms.z }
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
static const Float g_swatches[24][36] = {
    { PBRT_F(0.055),PBRT_F(0.058),PBRT_F(0.061),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.062),PBRT_F(0.063),
      PBRT_F(0.065),PBRT_F(0.070),PBRT_F(0.076),PBRT_F(0.079),PBRT_F(0.081),PBRT_F(0.084),PBRT_F(0.091),PBRT_F(0.103),PBRT_F(0.119),PBRT_F(0.134),PBRT_F(0.143),PBRT_F(0.147),
      PBRT_F(0.151),PBRT_F(0.158),PBRT_F(0.168),PBRT_F(0.179),PBRT_F(0.188),PBRT_F(0.190),PBRT_F(0.186),PBRT_F(0.181),PBRT_F(0.182),PBRT_F(0.187),PBRT_F(0.196),PBRT_F(0.209) },
    { PBRT_F(0.117),PBRT_F(0.143),PBRT_F(0.175),PBRT_F(0.191),PBRT_F(0.196),PBRT_F(0.199),PBRT_F(0.204),PBRT_F(0.213),PBRT_F(0.228),PBRT_F(0.251),PBRT_F(0.280),PBRT_F(0.309),
      PBRT_F(0.329),PBRT_F(0.333),PBRT_F(0.315),PBRT_F(0.286),PBRT_F(0.273),PBRT_F(0.276),PBRT_F(0.277),PBRT_F(0.289),PBRT_F(0.339),PBRT_F(0.420),PBRT_F(0.488),PBRT_F(0.525),
      PBRT_F(0.546),PBRT_F(0.562),PBRT_F(0.578),PBRT_F(0.595),PBRT_F(0.612),PBRT_F(0.625),PBRT_F(0.638),PBRT_F(0.656),PBRT_F(0.678),PBRT_F(0.700),PBRT_F(0.717),PBRT_F(0.734) },
    { PBRT_F(0.130),PBRT_F(0.177),PBRT_F(0.251),PBRT_F(0.306),PBRT_F(0.324),PBRT_F(0.330),PBRT_F(0.333),PBRT_F(0.331),PBRT_F(0.323),PBRT_F(0.311),PBRT_F(0.298),PBRT_F(0.285),
      PBRT_F(0.269),PBRT_F(0.250),PBRT_F(0.231),PBRT_F(0.214),PBRT_F(0.199),PBRT_F(0.185),PBRT_F(0.169),PBRT_F(0.157),PBRT_F(0.149),PBRT_F(0.145),PBRT_F(0.142),PBRT_F(0.141),
      PBRT_F(0.141),PBRT_F(0.141),PBRT_F(0.143),PBRT_F(0.147),PBRT_F(0.152),PBRT_F(0.154),PBRT_F(0.150),PBRT_F(0.144),PBRT_F(0.136),PBRT_F(0.132),PBRT_F(0.135),PBRT_F(0.147) },
    { PBRT_F(0.051),PBRT_F(0.054),PBRT_F(0.056),PBRT_F(0.057),PBRT_F(0.058),PBRT_F(0.059),PBRT_F(0.060),PBRT_F(0.061),PBRT_F(0.062),PBRT_F(0.063),PBRT_F(0.065),PBRT_F(0.067),
      PBRT_F(0.075),PBRT_F(0.101),PBRT_F(0.145),PBRT_F(0.178),PBRT_F(0.184),PBRT_F(0.170),PBRT_F(0.149),PBRT_F(0.133),PBRT_F(0.122),PBRT_F(0.115),PBRT_F(0.109),PBRT_F(0.105),
      PBRT_F(0.104),PBRT_F(0.106),PBRT_F(0.109),PBRT_F(0.112),PBRT_F(0.114),PBRT_F(0.114),PBRT_F(0.112),PBRT_F(0.112),PBRT_F(0.115),PBRT_F(0.120),PBRT_F(0.125),PBRT_F(0.130) },
    { PBRT_F(0.144),PBRT_F(0.198),PBRT_F(0.294),PBRT_F(0.375),PBRT_F(0.408),PBRT_F(0.421),PBRT_F(0.426),PBRT_F(0.426),PBRT_F(0.419),PBRT_F(0.403),PBRT_F(0.379),PBRT_F(0.346),
      PBRT_F(0.311),PBRT_F(0.281),PBRT_F(0.254),PBRT_F(0.229),PBRT_F(0.214),PBRT_F(0.208),PBRT_F(0.202),PBRT_F(0.194),PBRT_F(0.193),PBRT_F(0.200),PBRT_F(0.214),PBRT_F(0.230),
      PBRT_F(0.241),PBRT_F(0.254),PBRT_F(0.279),PBRT_F(0.313),PBRT_F(0.348),PBRT_F(0.366),PBRT_F(0.366),PBRT_F(0.359),PBRT_F(0.358),PBRT_F(0.365),PBRT_F(0.377),PBRT_F(0.398) },
    { PBRT_F(0.136),PBRT_F(0.179),PBRT_F(0.247),PBRT_F(0.297),PBRT_F(0.320),PBRT_F(0.337),PBRT_F(0.355),PBRT_F(0.381),PBRT_F(0.419),PBRT_F(0.466),PBRT_F(0.510),PBRT_F(0.546),
      PBRT_F(0.567),PBRT_F(0.574),PBRT_F(0.569),PBRT_F(0.551),PBRT_F(0.524),PBRT_F(0.488),PBRT_F(0.445),PBRT_F(0.400),PBRT_F(0.350),PBRT_F(0.299),PBRT_F(0.252),PBRT_F(0.221),
      PBRT_F(0.204),PBRT_F(0.196),PBRT_F(0.191),PBRT_F(0.188),PBRT_F(0.191),PBRT_F(0.199),PBRT_F(0.212),PBRT_F(0.223),PBRT_F(0.232),PBRT_F(0.233),PBRT_F(0.229),PBRT_F(0.229) },
    { PBRT_F(0.054),PBRT_F(0.054),PBRT_F(0.053),PBRT_F(0.054),PBRT_F(0.054),PBRT_F(0.055),PBRT_F(0.055),PBRT_F(0.055),PBRT_F(0.056),PBRT_F(0.057),PBRT_F(0.058),PBRT_F(0.061),
      PBRT_F(0.068),PBRT_F(0.089),PBRT_F(0.125),PBRT_F(0.154),PBRT_F(0.174),PBRT_F(0.199),PBRT_F(0.248),PBRT_F(0.335),PBRT_F(0.444),PBRT_F(0.538),PBRT_F(0.587),PBRT_F(0.595),
      PBRT_F(0.591),PBRT_F(0.587),PBRT_F(0.584),PBRT_F(0.584),PBRT_F(0.590),PBRT_F(0.603),PBRT_F(0.620),PBRT_F(0.639),PBRT_F(0.655),PBRT_F(0.663),PBRT_F(0.663),PBRT_F(0.667) },
    { PBRT_F(0.122),PBRT_F(0.164),PBRT_F(0.229),PBRT_F(0.286),PBRT_F(0.327),PBRT_F(0.361),PBRT_F(0.388),PBRT_F(0.400),PBRT_F(0.392),PBRT_F(0.362),PBRT_F(0.316),PBRT_F(0.260),
      PBRT_F(0.209),PBRT_F(0.168),PBRT_F(0.138),PBRT_F(0.117),PBRT_F(0.104),PBRT_F(0.096),PBRT_F(0.090),PBRT_F(0.086),PBRT_F(0.084),PBRT_F(0.084),PBRT_F(0.084),PBRT_F(0.084),
      PBRT_F(0.084),PBRT_F(0.085),PBRT_F(0.090),PBRT_F(0.098),PBRT_F(0.109),PBRT_F(0.123),PBRT_F(0.143),PBRT_F(0.169),PBRT_F(0.205),PBRT_F(0.244),PBRT_F(0.287),PBRT_F(0.332) },
    { PBRT_F(0.096),PBRT_F(0.115),PBRT_F(0.131),PBRT_F(0.135),PBRT_F(0.133),PBRT_F(0.132),PBRT_F(0.130),PBRT_F(0.128),PBRT_F(0.125),PBRT_F(0.120),PBRT_F(0.115),PBRT_F(0.110),
      PBRT_F(0.105),PBRT_F(0.100),PBRT_F(0.095),PBRT_F(0.093),PBRT_F(0.092),PBRT_F(0.093),PBRT_F(0.096),PBRT_F(0.108),PBRT_F(0.156),PBRT_F(0.265),PBRT_F(0.399),PBRT_F(0.500),
      PBRT_F(0.556),PBRT_F(0.579),PBRT_F(0.588),PBRT_F(0.591),PBRT_F(0.593),PBRT_F(0.594),PBRT_F(0.598),PBRT_F(0.602),PBRT_F(0.607),PBRT_F(0.609),PBRT_F(0.609),PBRT_F(0.610) },
    { PBRT_F(0.092),PBRT_F(0.116),PBRT_F(0.146),PBRT_F(0.169),PBRT_F(0.178),PBRT_F(0.173),PBRT_F(0.158),PBRT_F(0.139),PBRT_F(0.119),PBRT_F(0.101),PBRT_F(0.087),PBRT_F(0.075),
      PBRT_F(0.066),PBRT_F(0.060),PBRT_F(0.056),PBRT_F(0.053),PBRT_F(0.051),PBRT_F(0.051),PBRT_F(0.052),PBRT_F(0.052),PBRT_F(0.051),PBRT_F(0.052),PBRT_F(0.058),PBRT_F(0.073),
      PBRT_F(0.096),PBRT_F(0.119),PBRT_F(0.141),PBRT_F(0.166),PBRT_F(0.194),PBRT_F(0.227),PBRT_F(0.265),PBRT_F(0.309),PBRT_F(0.355),PBRT_F(0.396),PBRT_F(0.436),PBRT_F(0.478) },
    { PBRT_F(0.061),PBRT_F(0.061),PBRT_F(0.062),PBRT_F(0.063),PBRT_F(0.064),PBRT_F(0.066),PBRT_F(0.069),PBRT_F(0.075),PBRT_F(0.085),PBRT_F(0.105),PBRT_F(0.139),PBRT_F(0.192),
      PBRT_F(0.271),PBRT_F(0.376),PBRT_F(0.476),PBRT_F(0.531),PBRT_F(0.549),PBRT_F(0.546),PBRT_F(0.528),PBRT_F(0.504),PBRT_F(0.471),PBRT_F(0.428),PBRT_F(0.381),PBRT_F(0.347),
      PBRT_F(0.327),PBRT_F(0.318),PBRT_F(0.312),PBRT_F(0.310),PBRT_F(0.314),PBRT_F(0.327),PBRT_F(0.345),PBRT_F(0.363),PBRT_F(0.376),PBRT_F(0.381),PBRT_F(0.378),PBRT_F(0.379) },
    { PBRT_F(0.063),PBRT_F(0.063),PBRT_F(0.063),PBRT_F(0.064),PBRT_F(0.064),PBRT_F(0.064),PBRT_F(0.065),PBRT_F(0.066),PBRT_F(0.067),PBRT_F(0.068),PBRT_F(0.071),PBRT_F(0.076),
      PBRT_F(0.087),PBRT_F(0.125),PBRT_F(0.206),PBRT_F(0.305),PBRT_F(0.383),PBRT_F(0.431),PBRT_F(0.469),PBRT_F(0.518),PBRT_F(0.568),PBRT_F(0.607),PBRT_F(0.628),PBRT_F(0.637),
      PBRT_F(0.640),PBRT_F(0.642),PBRT_F(0.645),PBRT_F(0.648),PBRT_F(0.651),PBRT_F(0.653),PBRT_F(0.657),PBRT_F(0.664),PBRT_F(0.673),PBRT_F(0.680),PBRT_F(0.684),PBRT_F(0.688) },
    { PBRT_F(0.066),PBRT_F(0.079),PBRT_F(0.102),PBRT_F(0.146),PBRT_F(0.200),PBRT_F(0.244),PBRT_F(0.282),PBRT_F(0.309),PBRT_F(0.308),PBRT_F(0.278),PBRT_F(0.231),PBRT_F(0.178),
      PBRT_F(0.130),PBRT_F(0.094),PBRT_F(0.070),PBRT_F(0.054),PBRT_F(0.046),PBRT_F(0.042),PBRT_F(0.039),PBRT_F(0.038),PBRT_F(0.038),PBRT_F(0.038),PBRT_F(0.038),PBRT_F(0.039),
      PBRT_F(0.039),PBRT_F(0.040),PBRT_F(0.041),PBRT_F(0.042),PBRT_F(0.044),PBRT_F(0.045),PBRT_F(0.046),PBRT_F(0.046),PBRT_F(0.048),PBRT_F(0.052),PBRT_F(0.057),PBRT_F(0.065) },
    { PBRT_F(0.052),PBRT_F(0.053),PBRT_F(0.054),PBRT_F(0.055),PBRT_F(0.057),PBRT_F(0.059),PBRT_F(0.061),PBRT_F(0.066),PBRT_F(0.075),PBRT_F(0.093),PBRT_F(0.125),PBRT_F(0.178),
      PBRT_F(0.246),PBRT_F(0.307),PBRT_F(0.337),PBRT_F(0.334),PBRT_F(0.317),PBRT_F(0.293),PBRT_F(0.262),PBRT_F(0.230),PBRT_F(0.198),PBRT_F(0.165),PBRT_F(0.135),PBRT_F(0.115),
      PBRT_F(0.104),PBRT_F(0.098),PBRT_F(0.094),PBRT_F(0.092),PBRT_F(0.093),PBRT_F(0.097),PBRT_F(0.102),PBRT_F(0.108),PBRT_F(0.113),PBRT_F(0.115),PBRT_F(0.114),PBRT_F(0.114) },
    { PBRT_F(0.050),PBRT_F(0.049),PBRT_F(0.048),PBRT_F(0.047),PBRT_F(0.047),PBRT_F(0.047),PBRT_F(0.047),PBRT_F(0.047),PBRT_F(0.046),PBRT_F(0.045),PBRT_F(0.044),PBRT_F(0.044),
      PBRT_F(0.045),PBRT_F(0.046),PBRT_F(0.047),PBRT_F(0.048),PBRT_F(0.049),PBRT_F(0.050),PBRT_F(0.054),PBRT_F(0.060),PBRT_F(0.072),PBRT_F(0.104),PBRT_F(0.178),PBRT_F(0.312),
      PBRT_F(0.467),PBRT_F(0.581),PBRT_F(0.644),PBRT_F(0.675),PBRT_F(0.690),PBRT_F(0.698),PBRT_F(0.706),PBRT_F(0.715),PBRT_F(0.724),PBRT_F(0.730),PBRT_F(0.734),PBRT_F(0.738) },
    { PBRT_F(0.058),PBRT_F(0.054),PBRT_F(0.052),PBRT_F(0.052),PBRT_F(0.053),PBRT_F(0.054),PBRT_F(0.056),PBRT_F(0.059),PBRT_F(0.067),PBRT_F(0.081),PBRT_F(0.107),PBRT_F(0.152),
      PBRT_F(0.225),PBRT_F(0.336),PBRT_F(0.462),PBRT_F(0.559),PBRT_F(0.616),PBRT_F(0.650),PBRT_F(0.672),PBRT_F(0.694),PBRT_F(0.710),PBRT_F(0.723),PBRT_F(0.731),PBRT_F(0.739),
      PBRT_F(0.746),PBRT_F(0.752),PBRT_F(0.758),PBRT_F(0.764),PBRT_F(0.769),PBRT_F(0.771),PBRT_F(0.776),PBRT_F(0.782),PBRT_F(0.790),PBRT_F(0.796),PBRT_F(0.799),PBRT_F(0.804) },
    { PBRT_F(0.145),PBRT_F(0.195),PBRT_F(0.283),PBRT_F(0.346),PBRT_F(0.362),PBRT_F(0.354),PBRT_F(0.334),PBRT_F(0.306),PBRT_F(0.276),PBRT_F(0.248),PBRT_F(0.218),PBRT_F(0.190),
      PBRT_F(0.168),PBRT_F(0.149),PBRT_F(0.127),PBRT_F(0.107),PBRT_F(0.100),PBRT_F(0.102),PBRT_F(0.104),PBRT_F(0.109),PBRT_F(0.137),PBRT_F(0.200),PBRT_F(0.290),PBRT_F(0.400),
      PBRT_F(0.516),PBRT_F(0.615),PBRT_F(0.687),PBRT_F(0.732),PBRT_F(0.760),PBRT_F(0.774),PBRT_F(0.783),PBRT_F(0.793),PBRT_F(0.803),PBRT_F(0.812),PBRT_F(0.817),PBRT_F(0.825) },
    { PBRT_F(0.108),PBRT_F(0.141),PBRT_F(0.192),PBRT_F(0.236),PBRT_F(0.261),PBRT_F(0.286),PBRT_F(0.317),PBRT_F(0.353),PBRT_F(0.390),PBRT_F(0.426),PBRT_F(0.446),PBRT_F(0.444),
      PBRT_F(0.423),PBRT_F(0.385),PBRT_F(0.337),PBRT_F(0.283),PBRT_F(0.231),PBRT_F(0.185),PBRT_F(0.146),PBRT_F(0.118),PBRT_F(0.101),PBRT_F(0.090),PBRT_F(0.082),PBRT_F(0.076),
      PBRT_F(0.074),PBRT_F(0.073),PBRT_F(0.073),PBRT_F(0.074),PBRT_F(0.076),PBRT_F(0.077),PBRT_F(0.076),PBRT_F(0.075),PBRT_F(0.073),PBRT_F(0.072),PBRT_F(0.074),PBRT_F(0.079) },
    { PBRT_F(0.189),PBRT_F(0.255),PBRT_F(0.423),PBRT_F(0.660),PBRT_F(0.811),PBRT_F(0.862),PBRT_F(0.877),PBRT_F(0.884),PBRT_F(0.891),PBRT_F(0.896),PBRT_F(0.899),PBRT_F(0.904),
      PBRT_F(0.907),PBRT_F(0.909),PBRT_F(0.911),PBRT_F(0.910),PBRT_F(0.911),PBRT_F(0.914),PBRT_F(0.913),PBRT_F(0.916),PBRT_F(0.915),PBRT_F(0.916),PBRT_F(0.914),PBRT_F(0.915),
      PBRT_F(0.918),PBRT_F(0.919),PBRT_F(0.921),PBRT_F(0.923),PBRT_F(0.924),PBRT_F(0.922),PBRT_F(0.922),PBRT_F(0.925),PBRT_F(0.927),PBRT_F(0.930),PBRT_F(0.930),PBRT_F(0.933) },
    { PBRT_F(0.171),PBRT_F(0.232),PBRT_F(0.365),PBRT_F(0.507),PBRT_F(0.567),PBRT_F(0.583),PBRT_F(0.588),PBRT_F(0.590),PBRT_F(0.591),PBRT_F(0.590),PBRT_F(0.588),PBRT_F(0.588),
      PBRT_F(0.589),PBRT_F(0.589),PBRT_F(0.591),PBRT_F(0.590),PBRT_F(0.590),PBRT_F(0.590),PBRT_F(0.589),PBRT_F(0.591),PBRT_F(0.590),PBRT_F(0.590),PBRT_F(0.587),PBRT_F(0.585),
      PBRT_F(0.583),PBRT_F(0.580),PBRT_F(0.578),PBRT_F(0.576),PBRT_F(0.574),PBRT_F(0.572),PBRT_F(0.571),PBRT_F(0.569),PBRT_F(0.568),PBRT_F(0.568),PBRT_F(0.566),PBRT_F(0.566) },
    { PBRT_F(0.144),PBRT_F(0.192),PBRT_F(0.272),PBRT_F(0.331),PBRT_F(0.350),PBRT_F(0.357),PBRT_F(0.361),PBRT_F(0.363),PBRT_F(0.363),PBRT_F(0.361),PBRT_F(0.359),PBRT_F(0.358),
      PBRT_F(0.358),PBRT_F(0.359),PBRT_F(0.360),PBRT_F(0.360),PBRT_F(0.361),PBRT_F(0.361),PBRT_F(0.360),PBRT_F(0.362),PBRT_F(0.362),PBRT_F(0.361),PBRT_F(0.359),PBRT_F(0.358),
      PBRT_F(0.355),PBRT_F(0.352),PBRT_F(0.350),PBRT_F(0.348),PBRT_F(0.345),PBRT_F(0.343),PBRT_F(0.340),PBRT_F(0.338),PBRT_F(0.335),PBRT_F(0.334),PBRT_F(0.332),PBRT_F(0.331) },
    { PBRT_F(0.105),PBRT_F(0.131),PBRT_F(0.163),PBRT_F(0.180),PBRT_F(0.186),PBRT_F(0.190),PBRT_F(0.193),PBRT_F(0.194),PBRT_F(0.194),PBRT_F(0.192),PBRT_F(0.191),PBRT_F(0.191),
      PBRT_F(0.191),PBRT_F(0.192),PBRT_F(0.192),PBRT_F(0.192),PBRT_F(0.192),PBRT_F(0.192),PBRT_F(0.192),PBRT_F(0.193),PBRT_F(0.192),PBRT_F(0.192),PBRT_F(0.191),PBRT_F(0.189),
      PBRT_F(0.188),PBRT_F(0.186),PBRT_F(0.184),PBRT_F(0.182),PBRT_F(0.181),PBRT_F(0.179),PBRT_F(0.178),PBRT_F(0.176),PBRT_F(0.174),PBRT_F(0.173),PBRT_F(0.172),PBRT_F(0.171) },
    { PBRT_F(0.068),PBRT_F(0.077),PBRT_F(0.084),PBRT_F(0.087),PBRT_F(0.089),PBRT_F(0.090),PBRT_F(0.092),PBRT_F(0.092),PBRT_F(0.091),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),
      PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.090),PBRT_F(0.089),PBRT_F(0.089),PBRT_F(0.088),
      PBRT_F(0.087),PBRT_F(0.086),PBRT_F(0.086),PBRT_F(0.085),PBRT_F(0.084),PBRT_F(0.084),PBRT_F(0.083),PBRT_F(0.083),PBRT_F(0.082),PBRT_F(0.081),PBRT_F(0.081),PBRT_F(0.081) },
    { PBRT_F(0.031),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.033),PBRT_F(0.033),PBRT_F(0.033),PBRT_F(0.033),PBRT_F(0.033),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),
      PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),
      PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.032),PBRT_F(0.033) }
};

static Float eval_swatch_clamped(i32 swatch_idx, Float lambda_nm) {
    if (lambda_nm <= PBRT_F(380.0)) return g_swatches[swatch_idx][0];
    if (lambda_nm >= PBRT_F(730.0)) return g_swatches[swatch_idx][35];
    Float pos = (lambda_nm - PBRT_F(380.0)) * PBRT_F(0.1);
    i32 i0 = (i32)pos;
    if (i0 >= 35) return g_swatches[swatch_idx][35];
    Float t = pos - (Float)i0;
    return cf_lerp(t, g_swatches[swatch_idx][i0], g_swatches[swatch_idx][i0 + 1]);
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
                            const RGBColorSpace *out_cs, Float wb_temp,
                            Float imaging_ratio) {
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

        if (wb_temp > PBRT_F(0.0)) {
            Float wx = PBRT_F(0.0), wy = PBRT_F(0.0), wz = PBRT_F(0.0);
            for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                Float lam = PBRT_LAMBDA_MIN + (Float)k;
                Float d = pbrt_cie_d_spectrum(wb_temp, lam);
                wx += d * g_spec_CIE_X[k];
                wy += d * g_spec_CIE_Y[k];
                wz += d * g_spec_CIE_Z[k];
            }
            Vec3f src_xyz = { wx / PBRT_CIE_Y_INTEGRAL,
                              wy / PBRT_CIE_Y_INTEGRAL,
                              wz / PBRT_CIE_Y_INTEGRAL };
            s->xyz_from_sensor_rgb = pbrt_white_balance_mat(pbrt_xyz_to_xy(src_xyz), out_cs->w);
        } else {
            s->xyz_from_sensor_rgb = mat3_identity();
        }
        return true;
    }

    /* Named camera sensor: build 471-entry clamped LUTs over [360..830]nm */
    const SensorDesc *desc = &g_sensor_descs[sid - 1];
    i32 nfr = 0, nfg = 0, nfb = 0, dummy = 0;
    const Float *rp = pbrt_find_named_spectrum(desc->r_name, &nfr, &dummy);
    const Float *gp = pbrt_find_named_spectrum(desc->g_name, &nfg, &dummy);
    const Float *bp = pbrt_find_named_spectrum(desc->b_name, &nfb, &dummy);
    if (!rp || !gp || !bp) return false;

    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float lam = PBRT_LAMBDA_MIN + (Float)k;
        s->r_lut[k] = pbrt_eval_pairs_clamped(rp, nfr, lam);
        s->g_lut[k] = pbrt_eval_pairs_clamped(gp, nfg, lam);
        s->b_lut[k] = pbrt_eval_pairs_clamped(bp, nfb, lam);
    }

    Float temp = (wb_temp > PBRT_F(0.0)) ? wb_temp : PBRT_F(6500.0);

    /* Precompute sensorIllum = D(temp) and outIllum over [360..830]nm */
    Float sensor_illum[PBRT_N_CIE_SAMPLES];
    Float out_illum[PBRT_N_CIE_SAMPLES];
    Float sensor_white_g = PBRT_F(0.0);
    Float sensor_white_y = PBRT_F(0.0);
    Float out_white_y = PBRT_F(0.0);

    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float lam = PBRT_LAMBDA_MIN + (Float)k;
        sensor_illum[k] = pbrt_cie_d_spectrum(temp, lam);
        out_illum[k] = pbrt_named_spectrum_eval(out_cs->illuminant_id, lam);
        sensor_white_g += sensor_illum[k] * s->g_lut[k];
        sensor_white_y += sensor_illum[k] * g_spec_CIE_Y[k];
        out_white_y += out_illum[k] * g_spec_CIE_Y[k];
    }

    /* Project all 24 ColorChecker swatches over full [360..830]nm with [380..730]nm clamping */
    Float A[24][3];
    Float B[24][3];
    if (!(sensor_white_g > PBRT_F(0.0) && out_white_y > PBRT_F(0.0))) return false;
    Float y_scale = sensor_white_y / sensor_white_g;

    for (i32 sw = 0; sw < 24; ++sw) {
        Float cr = PBRT_F(0.0), cg = PBRT_F(0.0), cb = PBRT_F(0.0);
        Float ox = PBRT_F(0.0), oy = PBRT_F(0.0), oz = PBRT_F(0.0);
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            Float lam = PBRT_LAMBDA_MIN + (Float)k;
            Float refl = eval_swatch_clamped(sw, lam);
            cr += s->r_lut[k] * refl * sensor_illum[k];
            cg += s->g_lut[k] * refl * sensor_illum[k];
            cb += s->b_lut[k] * refl * sensor_illum[k];
            ox += g_spec_CIE_X[k] * refl * out_illum[k];
            oy += g_spec_CIE_Y[k] * refl * out_illum[k];
            oz += g_spec_CIE_Z[k] * refl * out_illum[k];
        }
        A[sw][0] = cr / sensor_white_g;
        A[sw][1] = cg / sensor_white_g;
        A[sw][2] = cb / sensor_white_g;
        B[sw][0] = (ox / out_white_y) * y_scale;
        B[sw][1] = (oy / out_white_y) * y_scale;
        B[sw][2] = (oz / out_white_y) * y_scale;
    }

    /* Linear least squares in f32: M = Transpose(Inverse(A^T A) * (A^T B)) */
    Mat3 AtA = {{{0}}}, AtB = {{{0}}};
    for (i32 i = 0; i < 3; ++i) {
        for (i32 j = 0; j < 3; ++j) {
            Float s_ata = PBRT_F(0.0), s_atb = PBRT_F(0.0);
            for (i32 r = 0; r < 24; ++r) {
                s_ata += A[r][i] * A[r][j];
                s_atb += A[r][i] * B[r][j];
            }
            AtA.m[i][j] = s_ata;
            AtB.m[i][j] = s_atb;
        }
    }
    Mat3 AtA_inv;
    if (!mat3_inverse(AtA, &AtA_inv)) {
        s->xyz_from_sensor_rgb = mat3_identity();
        return false;
    }
    Mat3 Mt = mat3_mul(AtA_inv, AtB);
    for (i32 i = 0; i < 3; ++i)
        for (i32 j = 0; j < 3; ++j)
            s->xyz_from_sensor_rgb.m[i][j] = Mt.m[j][i];

    return true;
}

Vec3f pbrt_pixel_sensor_to_sensor_rgb(const PixelSensor *s, SampledSpectrum L,
                                      const SampledWavelengths *swl) {
    SampledSpectrum Lv = spec_safe_div(L, swl->pdf);
    Float sr = PBRT_F(0.0), sg = PBRT_F(0.0), sb = PBRT_F(0.0);
    for (i32 i = 0; i < 4; ++i) {
        i32 idx = pbrt_spectral_index(swl->lambda[i]);
        if (idx >= 0 && idx < PBRT_N_CIE_SAMPLES) {
            Float lv = Lv[i];
            sr += s->r_lut[idx] * lv;
            sg += s->g_lut[idx] * lv;
            sb += s->b_lut[idx] * lv;
        }
    }
    Float k = PBRT_F(0.25) * s->imaging_ratio;
    return (Vec3f){ sr * k, sg * k, sb * k };
}

Vec3f pbrt_pixel_sensor_to_output_rgb(const PixelSensor *s, const RGBColorSpace *out_cs,
                                      Vec3f sensor_rgb) {
    Vec3f xyz = mat3_mul_vec(s->xyz_from_sensor_rgb, sensor_rgb);
    return mat3_mul_vec(out_cs->rgb_from_xyz, xyz);
}
