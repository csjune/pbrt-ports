/*
 * core/bssrdf.c — Exact pbrt-v4 100x64 TabulatedBSSRDF, Cache Pool & Subsurface Presets
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "core/bssrdf.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * Beam Diffusion Multiple & Single Scattering (Exact pbrt-v4)
 * ============================================================================ */

f32 pbrt_beam_diffusion_ms(f32 sigma_s, f32 sigma_a, f32 g, f32 eta, f32 r) {
    const i32 n_samples = 100;
    f64 sigmap_s = (f64)sigma_s * (1.0 - (f64)g);
    f64 sigmap_t = (f64)sigma_a + sigmap_s;
    if (sigmap_t <= 0.0) return 0.0f;
    f64 rhop = sigmap_s / sigmap_t;

    f64 D_g = (2.0 * (f64)sigma_a + sigmap_s) / (3.0 * sigmap_t * sigmap_t);
    f64 sigma_tr = c_safe_sqrt((f64)sigma_a / D_g);

    f64 fm1 = (f64)pbrt_fresnel_moment1(eta);
    f64 fm2 = (f64)pbrt_fresnel_moment2(eta);
    f64 ze = -2.0 * D_g * (1.0 + 3.0 * fm2) / (1.0 - 2.0 * fm1);
    f64 c_phi = 0.25 * (1.0 - 2.0 * fm1);
    f64 c_e = 0.5 * (1.0 - 3.0 * fm2);

    f64 rd = (f64)r;
    f64 r2 = rd * rd;
    f64 inv4pi = 1.0 / (4.0 * PBRT_PI_D);
    f64 Ed = 0.0;

    for (i32 i = 0; i < n_samples; ++i) {
        f64 u = ((f64)i + 0.5) / (f64)n_samples;
        f64 zr = -c_log(1.0 - u) / sigmap_t;
        f64 zv = -zr + 2.0 * ze;
        f64 dr = c_sqrt(r2 + zr * zr);
        f64 dv = c_sqrt(r2 + zv * zv);

        f64 exp_r = c_exp(-sigma_tr * dr);
        f64 exp_v = c_exp(-sigma_tr * dv);
        f64 phi_d = (inv4pi / D_g) * (exp_r / dr - exp_v / dv);
        f64 Edn = inv4pi * (zr * (1.0 + sigma_tr * dr) * exp_r / (dr * dr * dr) -
                            zv * (1.0 + sigma_tr * dv) * exp_v / (dv * dv * dv));
        f64 E = phi_d * c_phi + Edn * c_e;
        f64 kappa = 1.0 - c_exp(-2.0 * sigmap_t * (dr + zr));
        Ed += kappa * rhop * rhop * E;
    }
    return (f32)(Ed / (f64)n_samples);
}

f32 pbrt_beam_diffusion_ss(f32 sigma_s, f32 sigma_a, f32 g, f32 eta, f32 r) {
    f64 sigma_t = (f64)sigma_a + (f64)sigma_s;
    if (sigma_t <= 0.0) return 0.0f;
    f64 rho = (f64)sigma_s / sigma_t;
    f64 rd = (f64)r;
    f64 t_crit = rd * c_safe_sqrt((f64)eta * (f64)eta - 1.0);

    const i32 n_samples = 100;
    f64 Ess = 0.0;
    for (i32 i = 0; i < n_samples; ++i) {
        f64 u = ((f64)i + 0.5) / (f64)n_samples;
        f64 ti = t_crit - c_log(1.0 - u) / sigma_t;
        f64 d = c_sqrt(rd * rd + ti * ti);
        f64 cos_to = ti / d;
        f64 hg = (f64)pbrt_hg_p((f32)cos_to, g);
        f64 fr = (f64)pbrt_fr_dielectric((f32)(-cos_to), eta);
        Ess += rho * c_exp(-sigma_t * (d + t_crit)) / (d * d) *
               hg * (1.0 - fr) * c_fabs(cos_to);
    }
    return (f32)(Ess / (f64)n_samples);
}

typedef struct BSSRDFComputeCtx {
    BSSRDFTable *tbl;
    f32          g;
    f32          eta;
} BSSRDFComputeCtx;

static void bssrdf_compute_rows(i64 start, i64 end, i32 tid, void *vctx) {
    (void)tid;
    BSSRDFComputeCtx *ctx = (BSSRDFComputeCtx *)vctx;
    BSSRDFTable *t = ctx->tbl;
    for (i64 i = start; i < end; ++i) {
        f32 rho = t->rho_samples[i];
        f32 *prof_row = &t->profile[i * PBRT_BSSRDF_N_RADIUS];
        f32 *cdf_row  = &t->profile_cdf[i * PBRT_BSSRDF_N_RADIUS];
        for (i32 j = 0; j < PBRT_BSSRDF_N_RADIUS; ++j) {
            f32 r = t->radius_samples[j];
            prof_row[j] = 2.0f * PBRT_PI * r *
                          (pbrt_beam_diffusion_ss(rho, 1.0f - rho, ctx->g, ctx->eta, r) +
                           pbrt_beam_diffusion_ms(rho, 1.0f - rho, ctx->g, ctx->eta, r));
        }
        t->rho_eff[i] = pbrt_integrate_catmull_rom(t->radius_samples, prof_row,
                                                   PBRT_BSSRDF_N_RADIUS, cdf_row);
    }
}

void pbrt_compute_beam_diffusion_bssrdf(f32 g, f32 eta, BSSRDFTable *tbl) {
    tbl->g = g;
    tbl->eta = eta;

    tbl->radius_samples[0] = 0.0f;
    tbl->radius_samples[1] = 2.5e-3f;
    for (i32 i = 2; i < PBRT_BSSRDF_N_RADIUS; ++i)
        tbl->radius_samples[i] = tbl->radius_samples[i - 1] * 1.2f;

    f64 denom = 1.0 - c_exp(-8.0);
    for (i32 i = 0; i < PBRT_BSSRDF_N_RHO; ++i) {
        if (i == PBRT_BSSRDF_N_RHO - 1)
            tbl->rho_samples[i] = 1.0f;
        else
            tbl->rho_samples[i] = (f32)((1.0 - c_exp(-8.0 * (f64)i / (f64)(PBRT_BSSRDF_N_RHO - 1))) / denom);
    }

    BSSRDFComputeCtx ctx = { tbl, g, eta };
    if (sys_parallel_nthreads() > 1)
        sys_parallel_for(0, PBRT_BSSRDF_N_RHO, 4, bssrdf_compute_rows, &ctx);
    else
        bssrdf_compute_rows(0, PBRT_BSSRDF_N_RHO, 0, &ctx);
}

/* ============================================================================
 * Thread-Safe Global (g, eta) Table Cache Pool (64 entries)
 * ============================================================================ */

#define BSSRDF_CACHE_MAX 64

typedef struct BSSRDFCacheEntry {
    f32          g;
    f32          eta;
    BSSRDFTable *tbl;
} BSSRDFCacheEntry;

static SysSpinlock      g_bssrdf_cache_lock = {0};
static atomic_int       g_bssrdf_cache_count = 0;
static BSSRDFCacheEntry g_bssrdf_cache[BSSRDF_CACHE_MAX];

const BSSRDFTable *pbrt_bssrdf_table_get(f32 g, f32 eta) {
    /* Lock-free fast read check over published entries */
    i32 count = atomic_load_explicit(&g_bssrdf_cache_count, memory_order_acquire);
    for (i32 i = 0; i < count; ++i) {
        if (c_fabsf(g_bssrdf_cache[i].g - g) < 1e-5f &&
            c_fabsf(g_bssrdf_cache[i].eta - eta) < 1e-5f) {
            return g_bssrdf_cache[i].tbl;
        }
    }

    sys_spin_lock(&g_bssrdf_cache_lock);
    count = atomic_load_explicit(&g_bssrdf_cache_count, memory_order_relaxed);
    for (i32 i = 0; i < count; ++i) {
        if (c_fabsf(g_bssrdf_cache[i].g - g) < 1e-5f &&
            c_fabsf(g_bssrdf_cache[i].eta - eta) < 1e-5f) {
            const BSSRDFTable *found = g_bssrdf_cache[i].tbl;
            sys_spin_unlock(&g_bssrdf_cache_lock);
            return found;
        }
    }

    BSSRDFTable *tbl = (BSSRDFTable *)sys_alloc(sizeof(BSSRDFTable));
    pbrt_compute_beam_diffusion_bssrdf(g, eta, tbl);
    if (count < BSSRDF_CACHE_MAX) {
        g_bssrdf_cache[count].g = g;
        g_bssrdf_cache[count].eta = eta;
        g_bssrdf_cache[count].tbl = tbl;
        atomic_store_explicit(&g_bssrdf_cache_count, count + 1, memory_order_release);
    }
    sys_spin_unlock(&g_bssrdf_cache_lock);
    return tbl;
}

f32 pbrt_bssrdf_eval_rho_eff(const BSSRDFTable *tbl, f32 rho) {
    return pbrt_catmull_rom_eval(tbl->rho_samples, tbl->rho_eff, PBRT_BSSRDF_N_RHO, rho);
}

void pbrt_subsurface_from_diffuse(const BSSRDFTable *tbl, SampledSpectrum rho_eff,
                                  SampledSpectrum mfp,
                                  SampledSpectrum *out_sigma_a,
                                  SampledSpectrum *out_sigma_s) {
    SampledSpectrum sa = spec_zero(), ss = spec_zero();
    for (i32 c = 0; c < 4; ++c) {
        f32 rho = pbrt_invert_catmull_rom(tbl->rho_samples, tbl->rho_eff,
                                          PBRT_BSSRDF_N_RHO, rho_eff[c]);
        f32 inv_mfp = (mfp[c] > 0.0f) ? (1.0f / mfp[c]) : 0.0f;
        ss[c] = rho * inv_mfp;
        sa[c] = (1.0f - rho) * inv_mfp;
    }
    if (out_sigma_a) *out_sigma_a = sa;
    if (out_sigma_s) *out_sigma_s = ss;
}

/* ============================================================================
 * Measured Subsurface Presets (All 47 pbrt-v4 presets + Milk alias)
 * ============================================================================ */

static const SubsurfacePreset g_subsurface_presets[] = {
    /* Jensen, Marschner, Levoy, Hanrahan (SIGGRAPH 2001), mm^-1 */
    { "Apple",      { 2.29f,  2.39f,  1.97f }, { 0.0030f, 0.0034f, 0.046f  } },
    { "Chicken1",   { 0.15f,  0.21f,  0.38f }, { 0.015f,  0.077f,  0.19f   } },
    { "Chicken2",   { 0.19f,  0.25f,  0.32f }, { 0.018f,  0.088f,  0.20f   } },
    { "Cream",      { 7.38f,  5.47f,  3.15f }, { 0.0002f, 0.0028f, 0.0163f } },
    { "Ketchup",    { 0.18f,  0.07f,  0.03f }, { 0.061f,  0.97f,   1.45f   } },
    { "Marble",     { 2.19f,  2.62f,  3.00f }, { 0.0021f, 0.0041f, 0.0071f } },
    { "Potato",     { 0.68f,  0.70f,  0.55f }, { 0.0024f, 0.0090f, 0.12f   } },
    { "Skimmilk",   { 0.70f,  1.22f,  1.90f }, { 0.0014f, 0.0025f, 0.0142f } },
    { "Skin1",      { 0.74f,  0.88f,  1.01f }, { 0.032f,  0.17f,   0.48f   } },
    { "Skin2",      { 1.09f,  1.59f,  1.79f }, { 0.013f,  0.070f,  0.145f  } },
    { "Spectralon", { 11.6f,  20.4f,  14.9f }, { 0.00f,   0.00f,   0.00f   } },
    { "Wholemilk",  { 2.55f,  3.21f,  3.77f }, { 0.0011f, 0.0024f, 0.014f  } },
    { "Milk",       { 2.55f,  3.21f,  3.77f }, { 0.0011f, 0.0024f, 0.014f  } },

    /* Narasimhan et al. (SIGGRAPH 2006), mm^-1 */
    { "Lowfat Milk",              { 0.89187f,    1.5136f,     2.532f      }, { 0.002875f,  0.00575f,   0.0115f    } },
    { "Reduced Milk",             { 2.4858f,     3.1669f,     4.5214f     }, { 0.0025556f, 0.0051111f, 0.012778f  } },
    { "Regular Milk",             { 4.5513f,     5.8294f,     7.136f      }, { 0.0015333f, 0.0046f,    0.019933f  } },
    { "Espresso",                 { 0.72378f,    0.84557f,    1.0247f     }, { 4.7984f,    6.5751f,    8.8493f    } },
    { "Mint Mocha Coffee",        { 0.31602f,    0.38538f,    0.48131f    }, { 3.772f,     5.8228f,    7.82f      } },
    { "Lowfat Soy Milk",          { 0.30576f,    0.34233f,    0.61664f    }, { 0.0014375f, 0.0071875f, 0.035937f  } },
    { "Regular Soy Milk",         { 0.59223f,    0.73866f,    1.4693f     }, { 0.0019167f, 0.0095833f, 0.065167f  } },
    { "Lowfat Chocolate Milk",    { 0.64925f,    0.83916f,    1.1057f     }, { 0.0115f,    0.0368f,    0.1564f    } },
    { "Regular Chocolate Milk",   { 1.4585f,     2.1289f,     2.9527f     }, { 0.010063f,  0.043125f,  0.14375f   } },
    { "Coke",                     { 8.9053e-05f, 8.372e-05f,  0.0f        }, { 0.10014f,   0.16503f,   0.2468f    } },
    { "Pepsi",                    { 6.1697e-05f, 4.2564e-05f, 0.0f        }, { 0.091641f,  0.14158f,   0.20729f   } },
    { "Sprite",                   { 6.0306e-06f, 6.4139e-06f, 6.5504e-06f }, { 0.001886f,  0.0018308f, 0.0020025f } },
    { "Gatorade",                 { 0.0024574f,  0.003007f,   0.0037325f  }, { 0.024794f,  0.019289f,  0.008878f  } },
    { "Chardonnay",               { 1.7982e-05f, 1.3758e-05f, 1.2023e-05f }, { 0.010782f,  0.011855f,  0.023997f  } },
    { "White Zinfandel",          { 1.7501e-05f, 1.9069e-05f, 1.288e-05f  }, { 0.012072f,  0.016184f,  0.019843f  } },
    { "Merlot",                   { 2.1129e-05f, 0.0f,        0.0f        }, { 0.11632f,   0.25191f,   0.29434f   } },
    { "Budweiser Beer",           { 2.4356e-05f, 2.4079e-05f, 1.0564e-05f }, { 0.011492f,  0.024911f,  0.057786f  } },
    { "Coors Light Beer",         { 5.0922e-05f, 4.301e-05f,  0.0f        }, { 0.006164f,  0.013984f,  0.034983f  } },
    { "Clorox",                   { 0.0024035f,  0.0031373f,  0.003991f   }, { 0.0033542f, 0.014892f,  0.026297f  } },
    { "Apple Juice",              { 0.00013612f, 0.00015836f, 0.000227f   }, { 0.012957f,  0.023741f,  0.052184f  } },
    { "Cranberry Juice",          { 0.00010402f, 0.00011646f, 7.8139e-05f }, { 0.039437f,  0.094223f,  0.12426f   } },
    { "Grape Juice",              { 5.382e-05f,  0.0f,        0.0f        }, { 0.10404f,   0.23958f,   0.29325f   } },
    { "Ruby Grapefruit Juice",    { 0.011002f,   0.010927f,   0.011036f   }, { 0.085867f,  0.18314f,   0.25262f   } },
    { "White Grapefruit Juice",   { 0.22826f,    0.23998f,    0.32748f    }, { 0.0138f,    0.018831f,  0.056781f  } },
    { "Shampoo",                  { 0.0007176f,  0.0008303f,  0.0009016f  }, { 0.014107f,  0.045693f,  0.061717f  } },
    { "Strawberry Shampoo",       { 0.00015671f, 0.00015947f, 1.518e-05f  }, { 0.01449f,   0.05796f,   0.075823f  } },
    { "Head & Shoulders Shampoo", { 0.023805f,   0.028804f,   0.034306f   }, { 0.084621f,  0.15688f,   0.20365f   } },
    { "Lemon Tea Powder",         { 0.040224f,   0.045264f,   0.051081f   }, { 2.4288f,    4.5757f,    7.2127f    } },
    { "Orange Powder",            { 0.00015617f, 0.00017482f, 0.0001762f  }, { 0.001449f,  0.003441f,  0.007863f  } },
    { "Pink Lemonade Powder",     { 0.00012103f, 0.00013073f, 0.00012528f }, { 0.001165f,  0.002366f,  0.003195f  } },
    { "Cappuccino Powder",        { 1.8436f,     2.5851f,     2.1662f     }, { 35.844f,    49.547f,    61.084f    } },
    { "Salt Powder",              { 0.027333f,   0.032451f,   0.031979f   }, { 0.28415f,   0.3257f,    0.34148f   } },
    { "Sugar Powder",             { 0.00022272f, 0.00025513f, 0.000271f   }, { 0.012638f,  0.031051f,  0.050124f  } },
    { "Suisse Mocha Powder",      { 2.7979f,     3.5452f,     4.3365f     }, { 17.502f,    27.004f,    35.433f    } },
    { "Pacific Ocean Surface Water", { 0.0001764f, 0.00032095f, 0.00019617f }, { 0.031845f, 0.031324f, 0.030147f } }
};

static bool preset_eq_ci(const char *a, const char *b) {
    if (!a || !b) return false;
    while (*a && *b) {
        char ca = *a++, cb = *b++;
        if (ca >= 'A' && ca <= 'Z') ca = (char)(ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'Z') cb = (char)(cb - 'A' + 'a');
        if (ca != cb) return false;
    }
    return *a == '\0' && *b == '\0';
}

const SubsurfacePreset *pbrt_find_subsurface_preset(const char *name) {
    if (!name) return nullptr;
    for (usize i = 0; i < ARRAY_LEN(g_subsurface_presets); ++i) {
        if (preset_eq_ci(name, g_subsurface_presets[i].name))
            return &g_subsurface_presets[i];
    }
    return nullptr;
}

bool pbrt_subsurface_preset_sample(const char *name, f32 scale, const SampledWavelengths *swl,
                                   SampledSpectrum *out_sigma_a, SampledSpectrum *out_sigma_s) {
    const SubsurfacePreset *p = pbrt_find_subsurface_preset(name);
    if (!p) return false;
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    SampledSpectrum sa = pbrt_rgb_unbounded_sample(srgb, p->sigma_a, swl) * scale;
    SampledSpectrum ss = pbrt_rgb_unbounded_sample(srgb, p->sigma_prime_s, swl) * scale;
    if (out_sigma_a) *out_sigma_a = sa;
    if (out_sigma_s) *out_sigma_s = ss;
    return true;
}

/* ============================================================================
 * TabulatedBSSRDF Eval, PDF & Sampling
 * ============================================================================ */

void pbrt_bssrdf_init(TabulatedBSSRDF *b, Vec3f po, Vec3f ns, Vec3f wo, f32 eta,
                      SampledSpectrum sigma_a, SampledSpectrum sigma_s,
                      const BSSRDFTable *tbl) {
    b->po = po;
    b->wo = wo;
    b->ns = ns;
    b->eta = eta;
    b->sigma_t = sigma_a + sigma_s;
    b->rho = spec_safe_div(sigma_s, b->sigma_t);
    b->table = tbl;
    for (i32 i = 0; i < 4; ++i) {
        f32 *w = b->rho_weights[i];
        b->rho_eff[i] = 0.0f;
        if (!pbrt_catmull_rom_weights(tbl->rho_samples, PBRT_BSSRDF_N_RHO,
                                      b->rho[i], &b->rho_offset[i], w)) {
            b->rho_offset[i] = -2; /* First valid interval starts at -1. */
            continue;
        }
        for (i32 j = 0; j < 4; ++j)
            if (w[j] != 0.0f)
                b->rho_eff[i] += tbl->rho_eff[b->rho_offset[i] + j] * w[j];
    }
}

/* Keep the original two multiplication orders: profile evaluation groups
 * the weights, whereas the PDF weights the table entry by rho first. */
PBRT_INLINE f32 bssrdf_profile(const TabulatedBSSRDF *b, i32 i, f32 r_opt, bool pdf) {
    const BSSRDFTable *t = b->table;
    i32 rho_off = b->rho_offset[i], rad_off;
    const f32 *rho_w = b->rho_weights[i];
    f32 rad_w[4];
    if (rho_off == -2 ||
        !pbrt_catmull_rom_weights(t->radius_samples, PBRT_BSSRDF_N_RADIUS, r_opt, &rad_off, rad_w))
        return 0.0f;

    /* At the ends of the table an offset can be -1 and the corresponding
     * weight is exactly zero. Only use the branch-free 4x4 stencil when
     * all of its taps are active. Preserve the scalar accumulation order. */
    f32x4 rw, dw;
    __builtin_memcpy(&rw, rho_w, sizeof(rw));
    __builtin_memcpy(&dw, rad_w, sizeof(dw));
    f32 sr = 0.0f;
    if (PBRT_LIKELY(__builtin_reduce_and((rw != 0.0f) & (dw != 0.0f)))) {
        #pragma clang loop unroll(full)
        for (i32 j = 0; j < 4; ++j) {
            const f32 *row = &t->profile[(rho_off + j) * PBRT_BSSRDF_N_RADIUS + rad_off];
            #pragma clang loop unroll(full)
            for (i32 k = 0; k < 4; ++k) {
                if (pdf) sr += row[k] * rho_w[j] * rad_w[k];
                else     sr += (rho_w[j] * rad_w[k]) * row[k];
            }
        }
    } else {
        for (i32 j = 0; j < 4; ++j) {
            if (rho_w[j] == 0.0f) continue;
            const f32 *row = &t->profile[(rho_off + j) * PBRT_BSSRDF_N_RADIUS];
            for (i32 k = 0; k < 4; ++k) {
                if (pdf) {
                    if (rad_w[k] != 0.0f) sr += row[rad_off + k] * rho_w[j] * rad_w[k];
                } else {
                    f32 w = rho_w[j] * rad_w[k];
                    if (w != 0.0f) sr += w * row[rad_off + k];
                }
            }
        }
    }
    if (r_opt != 0.0f) sr /= (2.0f * PBRT_PI * r_opt);
    return sr;
}

SampledSpectrum pbrt_bssrdf_eval_sr(const TabulatedBSSRDF *b, f32 r) {
    SampledSpectrum sr_out;
    for (i32 i = 0; i < 4; ++i)
        sr_out[i] = bssrdf_profile(b, i, r * b->sigma_t[i], false);
    return spec_clamp_zero(sr_out * (b->sigma_t * b->sigma_t));
}

SampledSpectrum pbrt_bssrdf_eval_sp(const TabulatedBSSRDF *b, Vec3f pi) {
    return pbrt_bssrdf_eval_sr(b, v3_dist(b->po, pi));
}

SampledSpectrum pbrt_bssrdf_pdf_sr(const TabulatedBSSRDF *b, f32 r) {
    SampledSpectrum pdf = spec_zero();
    for (i32 i = 0; i < 4; ++i) {
        if (b->rho_eff[i] > 0.0f) {
            f32 sr = bssrdf_profile(b, i, r * b->sigma_t[i], true);
            pdf[i] = sr * b->sigma_t[i] * b->sigma_t[i] / b->rho_eff[i];
        }
    }
    return spec_clamp_zero(pdf);
}

SampledSpectrum pbrt_bssrdf_pdf_sp(const TabulatedBSSRDF *b, Vec3f pi, Vec3f ni) {
    Vec3f d = v3_sub(pi, b->po);
    Frame f = frame_from_z(b->ns);
    Vec3f dl = frame_to_local(f, d);
    Vec3f nl = frame_to_local(f, ni);

    f32 r_proj[3] = {
        c_sqrtf(dl.y * dl.y + dl.z * dl.z),
        c_sqrtf(dl.z * dl.z + dl.x * dl.x),
        c_sqrtf(dl.x * dl.x + dl.y * dl.y)
    };
    f32 n_abs[3] = { c_fabsf(nl.x), c_fabsf(nl.y), c_fabsf(nl.z) };
    const f32 axis_prob[3] = { 0.25f, 0.25f, 0.5f };

    SampledSpectrum pdf = spec_zero();
    for (i32 axis = 0; axis < 3; ++axis)
        pdf = pdf + pbrt_bssrdf_pdf_sr(b, r_proj[axis]) * (n_abs[axis] * axis_prob[axis]);
    return pdf;
}

bool pbrt_bssrdf_sample_sr(const TabulatedBSSRDF *b, f32 u, f32 *out_r) {
    if (b->sigma_t[0] <= 0.0f) return false;
    const BSSRDFTable *t = b->table;
    f32 r_opt = pbrt_sample_catmull_rom_2d(t->rho_samples, PBRT_BSSRDF_N_RHO,
                                           t->radius_samples, PBRT_BSSRDF_N_RADIUS,
                                           t->profile, t->profile_cdf,
                                           b->rho[0], u, nullptr, nullptr);
    *out_r = r_opt / b->sigma_t[0];
    return true;
}

bool pbrt_bssrdf_sample_probe_segment(const TabulatedBSSRDF *b, f32 u1, Vec2f u2,
                                      Vec3f *out_p0, Vec3f *out_p1, f32 *out_u1_remapped) {
    /* Exact pbrt-v4 axis selection matching Frame::FromX / FromY / FromZ */
    Vec3f vx, vy, vz;
    Frame f;
    f32 u1_rem = 0.0f;
    if (u1 < 0.25f) {
        pbrt_coordinate_system(b->ns, &vy, &vz);
        f = (Frame){ b->ns, vy, vz };
        u1_rem = u1 * 4.0f;
    } else if (u1 < 0.5f) {
        pbrt_coordinate_system(b->ns, &vz, &vx);
        f = (Frame){ vx, b->ns, vz };
        u1_rem = (u1 - 0.25f) * 4.0f;
    } else {
        f = frame_from_z(b->ns);
        u1_rem = (u1 - 0.5f) * 2.0f;
    }

    f32 r = 0.0f, r_max = 0.0f;
    if (!pbrt_bssrdf_sample_sr(b, u2.x, &r)) return false;
    if (!pbrt_bssrdf_sample_sr(b, 0.999f, &r_max)) return false;
    if (r >= r_max) return false;

    f32 l = 2.0f * c_sqrtf(r_max * r_max - r * r);
    f32 phi = 2.0f * PBRT_PI * u2.y;
    f32 sp, cp;
    c_sincosf(phi, &sp, &cp);

    Vec3f radial = v3_add(v3_scale(f.x, r * cp), v3_scale(f.y, r * sp));
    Vec3f p0 = v3_sub(v3_add(b->po, radial), v3_scale(f.z, 0.5f * l));
    Vec3f p1 = v3_add(p0, v3_scale(f.z, l));

    *out_p0 = p0;
    *out_p1 = p1;
    if (out_u1_remapped) *out_u1_remapped = f32_min(u1_rem, PBRT_ONE_MINUS_EPS);
    return true;
}

bool pbrt_bssrdf_sample_sp(const TabulatedBSSRDF *b, f32 u1, Vec2f u2,
                           PbrtBSSRDFProbeFn probe_fn, void *probe_ctx,
                           BSSRDFSample *out_sample) {
    memset(out_sample, 0, sizeof(*out_sample));
    if (!probe_fn) return false;

    Vec3f p0, p1;
    f32 u1_rem = 0.0f;
    if (!pbrt_bssrdf_sample_probe_segment(b, u1, u2, &p0, &p1, &u1_rem))
        return false;

    BSSRDFProbeHit *h = &out_sample->hit;
    u64 n_hits = probe_fn(probe_ctx, p0, p1, h, u1_rem);
    if (!n_hits) return false;

    out_sample->Sp = pbrt_bssrdf_eval_sp(b, h->p);
    out_sample->pdf = pbrt_bssrdf_pdf_sp(b, h->p, h->n) * (1.0f / (f32)n_hits);
    out_sample->Sw = pbrt_bxdf_normalized_fresnel(b->eta);
    out_sample->valid = true;
    return true;
}
