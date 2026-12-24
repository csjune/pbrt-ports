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

Float pbrt_beam_diffusion_ms(Float sigma_s, Float sigma_a, Float g, Float eta, Float r) {
    const i32 n_samples = 100;
    Float sigmap_s = sigma_s * (PBRT_F(1.0) - g);
    Float sigmap_t = sigma_a + sigmap_s;
    if (sigmap_t <= PBRT_F(0.0)) return PBRT_F(0.0);
    Float rhop = sigmap_s / sigmap_t;

    Float D_g = (PBRT_F(2.0) * sigma_a + sigmap_s) / (PBRT_F(3.0) * sigmap_t * sigmap_t);
    Float sigma_tr = cf_safe_sqrt(sigma_a / D_g);

    Float fm1 = pbrt_fresnel_moment1(eta);
    Float fm2 = pbrt_fresnel_moment2(eta);
    Float ze = -PBRT_F(2.0) * D_g * (PBRT_F(1.0) + PBRT_F(3.0) * fm2) / (PBRT_F(1.0) - PBRT_F(2.0) * fm1);
    Float c_phi = PBRT_F(0.25) * (PBRT_F(1.0) - PBRT_F(2.0) * fm1);
    Float c_e = PBRT_F(0.5) * (PBRT_F(1.0) - PBRT_F(3.0) * fm2);

    Float r2 = r * r;
    Float inv4pi = PBRT_INV_4PI;
    Float Ed = PBRT_F(0.0);

    for (i32 i = 0; i < n_samples; ++i) {
        Float u = ((Float)i + PBRT_F(0.5)) / n_samples;
        Float zr = -cf_log(PBRT_F(1.0) - u) / sigmap_t;
        Float zv = -zr + PBRT_F(2.0) * ze;
        Float dr = cf_sqrt(r2 + zr * zr);
        Float dv = cf_sqrt(r2 + zv * zv);

        Float exp_r = pbrt_fast_exp(-sigma_tr * dr);
        Float exp_v = pbrt_fast_exp(-sigma_tr * dv);
        Float phi_d = (inv4pi / D_g) * (exp_r / dr - exp_v / dv);
        Float Edn = inv4pi * (zr * (PBRT_F(1.0) + sigma_tr * dr) * exp_r / (dr * dr * dr) -
                            zv * (PBRT_F(1.0) + sigma_tr * dv) * exp_v / (dv * dv * dv));
        Float E = phi_d * c_phi + Edn * c_e;
        Float kappa = PBRT_F(1.0) - pbrt_fast_exp(-PBRT_F(2.0) * sigmap_t * (dr + zr));
        Ed += kappa * rhop * rhop * E;
    }
    return Ed / n_samples;
}

Float pbrt_beam_diffusion_ss(Float sigma_s, Float sigma_a, Float g, Float eta, Float r) {
    Float sigma_t = sigma_a + sigma_s;
    if (sigma_t <= PBRT_F(0.0)) return PBRT_F(0.0);
    Float rho = sigma_s / sigma_t;
    Float t_crit = r * cf_safe_sqrt(eta * eta - PBRT_F(1.0));

    const i32 n_samples = 100;
    Float Ess = PBRT_F(0.0);
    for (i32 i = 0; i < n_samples; ++i) {
        Float u = ((Float)i + PBRT_F(0.5)) / n_samples;
        Float ti = t_crit - cf_log(PBRT_F(1.0) - u) / sigma_t;
        Float d = cf_sqrt(r * r + ti * ti);
        Float cos_to = ti / d;
        Float hg = pbrt_hg_p(cos_to, g);
        Float fr = pbrt_fr_dielectric(-cos_to, eta);
        Ess += rho * pbrt_fast_exp(-sigma_t * (d + t_crit)) / (d * d) *
               hg * (PBRT_F(1.0) - fr) * cf_fabs(cos_to);
    }
    return Ess / n_samples;
}

typedef struct BSSRDFComputeCtx {
    BSSRDFTable *tbl;
    Float          g;
    Float          eta;
} BSSRDFComputeCtx;

static void bssrdf_compute_rows(i64 start, i64 end, i32 tid, void *vctx) {
    (void)tid;
    BSSRDFComputeCtx *ctx = (BSSRDFComputeCtx *)vctx;
    BSSRDFTable *t = ctx->tbl;
    for (i64 i = start; i < end; ++i) {
        Float rho = t->rho_samples[i];
        Float *prof_row = &t->profile[i * PBRT_BSSRDF_N_RADIUS];
        Float *cdf_row  = &t->profile_cdf[i * PBRT_BSSRDF_N_RADIUS];
        for (i32 j = 0; j < PBRT_BSSRDF_N_RADIUS; ++j) {
            Float r = t->radius_samples[j];
            prof_row[j] = PBRT_F(2.0) * PBRT_PI * r *
                          (pbrt_beam_diffusion_ss(rho, PBRT_F(1.0) - rho, ctx->g, ctx->eta, r) +
                           pbrt_beam_diffusion_ms(rho, PBRT_F(1.0) - rho, ctx->g, ctx->eta, r));
        }
        t->rho_eff[i] = pbrt_integrate_catmull_rom(t->radius_samples, prof_row,
                                                   PBRT_BSSRDF_N_RADIUS, cdf_row);
    }
}

void pbrt_compute_beam_diffusion_bssrdf(Float g, Float eta, BSSRDFTable *tbl) {
    tbl->g = g;
    tbl->eta = eta;

    tbl->radius_samples[0] = PBRT_F(0.0);
    tbl->radius_samples[1] = PBRT_F(2.5e-3);
    for (i32 i = 2; i < PBRT_BSSRDF_N_RADIUS; ++i)
        tbl->radius_samples[i] = tbl->radius_samples[i - 1] * PBRT_F(1.2);

    Float denom = PBRT_F(1.0) - pbrt_fast_exp(-PBRT_F(8.0));
    for (i32 i = 0; i < PBRT_BSSRDF_N_RHO; ++i)
        tbl->rho_samples[i] = (PBRT_F(1.0) - pbrt_fast_exp(-PBRT_F(8.0) * (Float)i / (PBRT_BSSRDF_N_RHO - 1))) / denom;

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
    Float          g;
    Float          eta;
    BSSRDFTable *tbl;
} BSSRDFCacheEntry;

static SysSpinlock      g_bssrdf_cache_lock = {0};
static atomic_int       g_bssrdf_cache_count = 0;
static BSSRDFCacheEntry g_bssrdf_cache[BSSRDF_CACHE_MAX];

const BSSRDFTable *pbrt_bssrdf_table_get(Float g, Float eta) {
    /* Lock-free fast read check over published entries */
    i32 count = atomic_load_explicit(&g_bssrdf_cache_count, memory_order_acquire);
    for (i32 i = 0; i < count; ++i) {
        if (cf_fabs(g_bssrdf_cache[i].g - g) < PBRT_F(1e-5) &&
            cf_fabs(g_bssrdf_cache[i].eta - eta) < PBRT_F(1e-5)) {
            return g_bssrdf_cache[i].tbl;
        }
    }

    sys_spin_lock(&g_bssrdf_cache_lock);
    count = atomic_load_explicit(&g_bssrdf_cache_count, memory_order_relaxed);
    for (i32 i = 0; i < count; ++i) {
        if (cf_fabs(g_bssrdf_cache[i].g - g) < PBRT_F(1e-5) &&
            cf_fabs(g_bssrdf_cache[i].eta - eta) < PBRT_F(1e-5)) {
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

Float pbrt_bssrdf_eval_rho_eff(const BSSRDFTable *tbl, Float rho) {
    return pbrt_catmull_rom_eval(tbl->rho_samples, tbl->rho_eff, PBRT_BSSRDF_N_RHO, rho);
}

void pbrt_subsurface_from_diffuse(const BSSRDFTable *tbl, SampledSpectrum rho_eff,
                                  SampledSpectrum mfp,
                                  SampledSpectrum *out_sigma_a,
                                  SampledSpectrum *out_sigma_s) {
    SampledSpectrum sa = spec_zero(), ss = spec_zero();
    for (i32 c = 0; c < 4; ++c) {
        Float rho = pbrt_invert_catmull_rom(tbl->rho_samples, tbl->rho_eff,
                                          PBRT_BSSRDF_N_RHO, rho_eff[c]);
        Float inv_mfp = (mfp[c] > PBRT_F(0.0)) ? (PBRT_F(1.0) / mfp[c]) : PBRT_F(0.0);
        ss[c] = rho * inv_mfp;
        sa[c] = (PBRT_F(1.0) - rho) * inv_mfp;
    }
    if (out_sigma_a) *out_sigma_a = sa;
    if (out_sigma_s) *out_sigma_s = ss;
}

/* ============================================================================
 * Measured Subsurface Presets (All 47 pbrt-v4 presets + Milk alias)
 * ============================================================================ */

static const SubsurfacePreset g_subsurface_presets[] = {
    /* Jensen, Marschner, Levoy, Hanrahan (SIGGRAPH 2001), mm^-1 */
    { "Apple",      { PBRT_F(2.29),  PBRT_F(2.39),  PBRT_F(1.97) }, { PBRT_F(0.0030), PBRT_F(0.0034), PBRT_F(0.046)  } },
    { "Chicken1",   { PBRT_F(0.15),  PBRT_F(0.21),  PBRT_F(0.38) }, { PBRT_F(0.015),  PBRT_F(0.077),  PBRT_F(0.19)   } },
    { "Chicken2",   { PBRT_F(0.19),  PBRT_F(0.25),  PBRT_F(0.32) }, { PBRT_F(0.018),  PBRT_F(0.088),  PBRT_F(0.20)   } },
    { "Cream",      { PBRT_F(7.38),  PBRT_F(5.47),  PBRT_F(3.15) }, { PBRT_F(0.0002), PBRT_F(0.0028), PBRT_F(0.0163) } },
    { "Ketchup",    { PBRT_F(0.18),  PBRT_F(0.07),  PBRT_F(0.03) }, { PBRT_F(0.061),  PBRT_F(0.97),   PBRT_F(1.45)   } },
    { "Marble",     { PBRT_F(2.19),  PBRT_F(2.62),  PBRT_F(3.00) }, { PBRT_F(0.0021), PBRT_F(0.0041), PBRT_F(0.0071) } },
    { "Potato",     { PBRT_F(0.68),  PBRT_F(0.70),  PBRT_F(0.55) }, { PBRT_F(0.0024), PBRT_F(0.0090), PBRT_F(0.12)   } },
    { "Skimmilk",   { PBRT_F(0.70),  PBRT_F(1.22),  PBRT_F(1.90) }, { PBRT_F(0.0014), PBRT_F(0.0025), PBRT_F(0.0142) } },
    { "Skin1",      { PBRT_F(0.74),  PBRT_F(0.88),  PBRT_F(1.01) }, { PBRT_F(0.032),  PBRT_F(0.17),   PBRT_F(0.48)   } },
    { "Skin2",      { PBRT_F(1.09),  PBRT_F(1.59),  PBRT_F(1.79) }, { PBRT_F(0.013),  PBRT_F(0.070),  PBRT_F(0.145)  } },
    { "Spectralon", { PBRT_F(11.6),  PBRT_F(20.4),  PBRT_F(14.9) }, { PBRT_F(0.00),   PBRT_F(0.00),   PBRT_F(0.00)   } },
    { "Wholemilk",  { PBRT_F(2.55),  PBRT_F(3.21),  PBRT_F(3.77) }, { PBRT_F(0.0011), PBRT_F(0.0024), PBRT_F(0.014)  } },
    { "Milk",       { PBRT_F(2.55),  PBRT_F(3.21),  PBRT_F(3.77) }, { PBRT_F(0.0011), PBRT_F(0.0024), PBRT_F(0.014)  } },

    /* Narasimhan et al. (SIGGRAPH 2006), mm^-1 */
    { "Lowfat Milk",              { PBRT_F(0.89187),    PBRT_F(1.5136),     PBRT_F(2.532)      }, { PBRT_F(0.002875),  PBRT_F(0.00575),   PBRT_F(0.0115)    } },
    { "Reduced Milk",             { PBRT_F(2.4858),     PBRT_F(3.1669),     PBRT_F(4.5214)     }, { PBRT_F(0.0025556), PBRT_F(0.0051111), PBRT_F(0.012778)  } },
    { "Regular Milk",             { PBRT_F(4.5513),     PBRT_F(5.8294),     PBRT_F(7.136)      }, { PBRT_F(0.0015333), PBRT_F(0.0046),    PBRT_F(0.019933)  } },
    { "Espresso",                 { PBRT_F(0.72378),    PBRT_F(0.84557),    PBRT_F(1.0247)     }, { PBRT_F(4.7984),    PBRT_F(6.5751),    PBRT_F(8.8493)    } },
    { "Mint Mocha Coffee",        { PBRT_F(0.31602),    PBRT_F(0.38538),    PBRT_F(0.48131)    }, { PBRT_F(3.772),     PBRT_F(5.8228),    PBRT_F(7.82)      } },
    { "Lowfat Soy Milk",          { PBRT_F(0.30576),    PBRT_F(0.34233),    PBRT_F(0.61664)    }, { PBRT_F(0.0014375), PBRT_F(0.0071875), PBRT_F(0.035937)  } },
    { "Regular Soy Milk",         { PBRT_F(0.59223),    PBRT_F(0.73866),    PBRT_F(1.4693)     }, { PBRT_F(0.0019167), PBRT_F(0.0095833), PBRT_F(0.065167)  } },
    { "Lowfat Chocolate Milk",    { PBRT_F(0.64925),    PBRT_F(0.83916),    PBRT_F(1.1057)     }, { PBRT_F(0.0115),    PBRT_F(0.0368),    PBRT_F(0.1564)    } },
    { "Regular Chocolate Milk",   { PBRT_F(1.4585),     PBRT_F(2.1289),     PBRT_F(2.9527)     }, { PBRT_F(0.010063),  PBRT_F(0.043125),  PBRT_F(0.14375)   } },
    { "Coke",                     { PBRT_F(8.9053e-05), PBRT_F(8.372e-05),  PBRT_F(0.0)        }, { PBRT_F(0.10014),   PBRT_F(0.16503),   PBRT_F(0.2468)    } },
    { "Pepsi",                    { PBRT_F(6.1697e-05), PBRT_F(4.2564e-05), PBRT_F(0.0)        }, { PBRT_F(0.091641),  PBRT_F(0.14158),   PBRT_F(0.20729)   } },
    { "Sprite",                   { PBRT_F(6.0306e-06), PBRT_F(6.4139e-06), PBRT_F(6.5504e-06) }, { PBRT_F(0.001886),  PBRT_F(0.0018308), PBRT_F(0.0020025) } },
    { "Gatorade",                 { PBRT_F(0.0024574),  PBRT_F(0.003007),   PBRT_F(0.0037325)  }, { PBRT_F(0.024794),  PBRT_F(0.019289),  PBRT_F(0.008878)  } },
    { "Chardonnay",               { PBRT_F(1.7982e-05), PBRT_F(1.3758e-05), PBRT_F(1.2023e-05) }, { PBRT_F(0.010782),  PBRT_F(0.011855),  PBRT_F(0.023997)  } },
    { "White Zinfandel",          { PBRT_F(1.7501e-05), PBRT_F(1.9069e-05), PBRT_F(1.288e-05)  }, { PBRT_F(0.012072),  PBRT_F(0.016184),  PBRT_F(0.019843)  } },
    { "Merlot",                   { PBRT_F(2.1129e-05), PBRT_F(0.0),        PBRT_F(0.0)        }, { PBRT_F(0.11632),   PBRT_F(0.25191),   PBRT_F(0.29434)   } },
    { "Budweiser Beer",           { PBRT_F(2.4356e-05), PBRT_F(2.4079e-05), PBRT_F(1.0564e-05) }, { PBRT_F(0.011492),  PBRT_F(0.024911),  PBRT_F(0.057786)  } },
    { "Coors Light Beer",         { PBRT_F(5.0922e-05), PBRT_F(4.301e-05),  PBRT_F(0.0)        }, { PBRT_F(0.006164),  PBRT_F(0.013984),  PBRT_F(0.034983)  } },
    { "Clorox",                   { PBRT_F(0.0024035),  PBRT_F(0.0031373),  PBRT_F(0.003991)   }, { PBRT_F(0.0033542), PBRT_F(0.014892),  PBRT_F(0.026297)  } },
    { "Apple Juice",              { PBRT_F(0.00013612), PBRT_F(0.00015836), PBRT_F(0.000227)   }, { PBRT_F(0.012957),  PBRT_F(0.023741),  PBRT_F(0.052184)  } },
    { "Cranberry Juice",          { PBRT_F(0.00010402), PBRT_F(0.00011646), PBRT_F(7.8139e-05) }, { PBRT_F(0.039437),  PBRT_F(0.094223),  PBRT_F(0.12426)   } },
    { "Grape Juice",              { PBRT_F(5.382e-05),  PBRT_F(0.0),        PBRT_F(0.0)        }, { PBRT_F(0.10404),   PBRT_F(0.23958),   PBRT_F(0.29325)   } },
    { "Ruby Grapefruit Juice",    { PBRT_F(0.011002),   PBRT_F(0.010927),   PBRT_F(0.011036)   }, { PBRT_F(0.085867),  PBRT_F(0.18314),   PBRT_F(0.25262)   } },
    { "White Grapefruit Juice",   { PBRT_F(0.22826),    PBRT_F(0.23998),    PBRT_F(0.32748)    }, { PBRT_F(0.0138),    PBRT_F(0.018831),  PBRT_F(0.056781)  } },
    { "Shampoo",                  { PBRT_F(0.0007176),  PBRT_F(0.0008303),  PBRT_F(0.0009016)  }, { PBRT_F(0.014107),  PBRT_F(0.045693),  PBRT_F(0.061717)  } },
    { "Strawberry Shampoo",       { PBRT_F(0.00015671), PBRT_F(0.00015947), PBRT_F(1.518e-05)  }, { PBRT_F(0.01449),   PBRT_F(0.05796),   PBRT_F(0.075823)  } },
    { "Head & Shoulders Shampoo", { PBRT_F(0.023805),   PBRT_F(0.028804),   PBRT_F(0.034306)   }, { PBRT_F(0.084621),  PBRT_F(0.15688),   PBRT_F(0.20365)   } },
    { "Lemon Tea Powder",         { PBRT_F(0.040224),   PBRT_F(0.045264),   PBRT_F(0.051081)   }, { PBRT_F(2.4288),    PBRT_F(4.5757),    PBRT_F(7.2127)    } },
    { "Orange Powder",            { PBRT_F(0.00015617), PBRT_F(0.00017482), PBRT_F(0.0001762)  }, { PBRT_F(0.001449),  PBRT_F(0.003441),  PBRT_F(0.007863)  } },
    { "Pink Lemonade Powder",     { PBRT_F(0.00012103), PBRT_F(0.00013073), PBRT_F(0.00012528) }, { PBRT_F(0.001165),  PBRT_F(0.002366),  PBRT_F(0.003195)  } },
    { "Cappuccino Powder",        { PBRT_F(1.8436),     PBRT_F(2.5851),     PBRT_F(2.1662)     }, { PBRT_F(35.844),    PBRT_F(49.547),    PBRT_F(61.084)    } },
    { "Salt Powder",              { PBRT_F(0.027333),   PBRT_F(0.032451),   PBRT_F(0.031979)   }, { PBRT_F(0.28415),   PBRT_F(0.3257),    PBRT_F(0.34148)   } },
    { "Sugar Powder",             { PBRT_F(0.00022272), PBRT_F(0.00025513), PBRT_F(0.000271)   }, { PBRT_F(0.012638),  PBRT_F(0.031051),  PBRT_F(0.050124)  } },
    { "Suisse Mocha Powder",      { PBRT_F(2.7979),     PBRT_F(3.5452),     PBRT_F(4.3365)     }, { PBRT_F(17.502),    PBRT_F(27.004),    PBRT_F(35.433)    } },
    { "Pacific Ocean Surface Water", { PBRT_F(0.0001764), PBRT_F(0.00032095), PBRT_F(0.00019617) }, { PBRT_F(0.031845), PBRT_F(0.031324), PBRT_F(0.030147) } }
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

bool pbrt_subsurface_preset_sample(const char *name, Float scale, const SampledWavelengths *swl,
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

void pbrt_bssrdf_init(TabulatedBSSRDF *b, Vec3f po, Vec3f ns, Vec3f wo, Float eta,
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
        Float *w = b->rho_weights[i];
        b->rho_eff[i] = PBRT_F(0.0);
        if (!pbrt_catmull_rom_weights(tbl->rho_samples, PBRT_BSSRDF_N_RHO,
                                      b->rho[i], &b->rho_offset[i], w)) {
            b->rho_offset[i] = -2; /* First valid interval starts at -1. */
            continue;
        }
        for (i32 j = 0; j < 4; ++j)
            if (w[j] != PBRT_F(0.0))
                b->rho_eff[i] += tbl->rho_eff[b->rho_offset[i] + j] * w[j];
    }
}

/* Keep the original two multiplication orders: profile evaluation groups
 * the weights, whereas the PDF weights the table entry by rho first. */
PBRT_INLINE Float bssrdf_profile(const TabulatedBSSRDF *b, i32 i, Float r_opt, bool pdf) {
    const BSSRDFTable *t = b->table;
    i32 rho_off = b->rho_offset[i], rad_off;
    const Float *rho_w = b->rho_weights[i];
    Float rad_w[4];
    if (rho_off == -2 ||
        !pbrt_catmull_rom_weights(t->radius_samples, PBRT_BSSRDF_N_RADIUS, r_opt, &rad_off, rad_w))
        return PBRT_F(0.0);

    /* At the ends of the table an offset can be -1 and the corresponding
     * weight is exactly zero. Only use the branch-free 4x4 stencil when
     * all of its taps are active. Preserve the scalar accumulation order. */
    Float4 rw, dw;
    __builtin_memcpy(&rw, rho_w, sizeof(rw));
    __builtin_memcpy(&dw, rad_w, sizeof(dw));
    Float sr = PBRT_F(0.0);
    if (PBRT_LIKELY(__builtin_reduce_and((rw != PBRT_F(0.0)) & (dw != PBRT_F(0.0))))) {
        #pragma clang loop unroll(full)
        for (i32 j = 0; j < 4; ++j) {
            const Float *row = &t->profile[(rho_off + j) * PBRT_BSSRDF_N_RADIUS + rad_off];
            #pragma clang loop unroll(full)
            for (i32 k = 0; k < 4; ++k) {
                if (pdf) sr += row[k] * rho_w[j] * rad_w[k];
                else     sr += (rho_w[j] * rad_w[k]) * row[k];
            }
        }
    } else {
        for (i32 j = 0; j < 4; ++j) {
            if (rho_w[j] == PBRT_F(0.0)) continue;
            const Float *row = &t->profile[(rho_off + j) * PBRT_BSSRDF_N_RADIUS];
            for (i32 k = 0; k < 4; ++k) {
                if (pdf) {
                    if (rad_w[k] != PBRT_F(0.0)) sr += row[rad_off + k] * rho_w[j] * rad_w[k];
                } else {
                    Float w = rho_w[j] * rad_w[k];
                    if (w != PBRT_F(0.0)) sr += w * row[rad_off + k];
                }
            }
        }
    }
    if (r_opt != PBRT_F(0.0)) sr /= (PBRT_F(2.0) * PBRT_PI * r_opt);
    return sr;
}

SampledSpectrum pbrt_bssrdf_eval_sr(const TabulatedBSSRDF *b, Float r) {
    SampledSpectrum sr_out;
    for (i32 i = 0; i < 4; ++i)
        sr_out[i] = bssrdf_profile(b, i, r * b->sigma_t[i], false);
    return spec_clamp_zero(sr_out * (b->sigma_t * b->sigma_t));
}

SampledSpectrum pbrt_bssrdf_eval_sp(const TabulatedBSSRDF *b, Vec3f pi) {
    return pbrt_bssrdf_eval_sr(b, v3_dist(b->po, pi));
}

SampledSpectrum pbrt_bssrdf_pdf_sr(const TabulatedBSSRDF *b, Float r) {
    SampledSpectrum pdf = spec_zero();
    for (i32 i = 0; i < 4; ++i) {
        if (b->rho_eff[i] > PBRT_F(0.0)) {
            Float sr = bssrdf_profile(b, i, r * b->sigma_t[i], true);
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

    Float r_proj[3] = {
        cf_sqrt(dl.y * dl.y + dl.z * dl.z),
        cf_sqrt(dl.z * dl.z + dl.x * dl.x),
        cf_sqrt(dl.x * dl.x + dl.y * dl.y)
    };
    Float n_abs[3] = { cf_fabs(nl.x), cf_fabs(nl.y), cf_fabs(nl.z) };
    const Float axis_prob[3] = { PBRT_F(0.25), PBRT_F(0.25), PBRT_F(0.5) };

    SampledSpectrum pdf = spec_zero();
    for (i32 axis = 0; axis < 3; ++axis)
        pdf = pdf + pbrt_bssrdf_pdf_sr(b, r_proj[axis]) * (n_abs[axis] * axis_prob[axis]);
    return pdf;
}

bool pbrt_bssrdf_sample_sr(const TabulatedBSSRDF *b, Float u, Float *out_r) {
    if (b->sigma_t[0] <= PBRT_F(0.0)) return false;
    const BSSRDFTable *t = b->table;
    Float r_opt = pbrt_sample_catmull_rom_2d(t->rho_samples, PBRT_BSSRDF_N_RHO,
                                           t->radius_samples, PBRT_BSSRDF_N_RADIUS,
                                           t->profile, t->profile_cdf,
                                           b->rho[0], u, nullptr, nullptr);
    *out_r = r_opt / b->sigma_t[0];
    return true;
}

bool pbrt_bssrdf_sample_probe_segment(const TabulatedBSSRDF *b, Float u1, Vec2f u2,
                                      Vec3f *out_p0, Vec3f *out_p1) {
    /* Exact pbrt-v4 axis selection matching Frame::FromX / FromY / FromZ */
    Vec3f vx, vy, vz;
    Frame f;
    if (u1 < PBRT_F(0.25)) {
        pbrt_coordinate_system(b->ns, &vy, &vz);
        f = (Frame){ b->ns, vy, vz };
    } else if (u1 < PBRT_F(0.5)) {
        pbrt_coordinate_system(b->ns, &vz, &vx);
        f = (Frame){ vx, b->ns, vz };
    } else {
        f = frame_from_z(b->ns);
    }

    Float r = PBRT_F(0.0), r_max = PBRT_F(0.0);
    if (!pbrt_bssrdf_sample_sr(b, u2.x, &r)) return false;
    if (!pbrt_bssrdf_sample_sr(b, PBRT_F(0.999), &r_max)) return false;
    if (r >= r_max) return false;

    Float l = PBRT_F(2.0) * cf_sqrt(r_max * r_max - r * r);
    Float phi = PBRT_F(2.0) * PBRT_PI * u2.y;
    Float sp, cp;
    cf_sincos(phi, &sp, &cp);

    Vec3f radial = v3_scale(v3_add(v3_scale(f.x, cp), v3_scale(f.y, sp)), r);
    Vec3f p0 = v3_sub(v3_add(b->po, radial), v3_scale(f.z, PBRT_F(0.5) * l));
    Vec3f p1 = v3_add(p0, v3_scale(f.z, l));

    *out_p0 = p0;
    *out_p1 = p1;
    return true;
}

bool pbrt_bssrdf_sample_sp(const TabulatedBSSRDF *b, Float u1, Vec2f u2, PbrtSampler *sampler,
                           PbrtBSSRDFProbeFn probe_fn, void *probe_ctx,
                           BSSRDFSample *out_sample) {
    memset(out_sample, 0, sizeof(*out_sample));
    if (!probe_fn) return false;

    Vec3f p0, p1;
    if (!pbrt_bssrdf_sample_probe_segment(b, u1, u2, &p0, &p1))
        return false;

    BSSRDFProbeHit *h = &out_sample->hit;
    // CPU VolPath consumes a new dimension only after SampleSp succeeds.
    // CPU Wavefront instead seeds IntersectOneRandom from the endpoints.
    const Vec3f endpoints[] = {p0, p1};
    u64 seed = sampler ? pbrt_mix_bits(Float_to_bits(pbrt_sampler_get_1d(sampler)))
                       : pbrt_murmur_hash64a(endpoints, sizeof(endpoints), 0);
    u64 n_hits = probe_fn(probe_ctx, p0, p1, h, seed);
    if (!n_hits) return false;

    out_sample->Sp = pbrt_bssrdf_eval_sp(b, h->p);
    out_sample->pdf = pbrt_bssrdf_pdf_sp(b, h->p, h->n);
    out_sample->reservoir_pdf = PBRT_F(1.0) / (Float)n_hits;
    out_sample->Sw = pbrt_bxdf_normalized_fresnel(b->eta);
    out_sample->valid = true;
    return true;
}
