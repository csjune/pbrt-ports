/*
 * scene/material.c — C23 Complete 13-Material PBRT-v4 System Implementation
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "scene/material.h"

/* ============================================================================
 * Internal Helpers: Named Cu Cache, Roughness -> TR, Spectral Eta, Subsurface
 * ============================================================================ */

static _Atomic i32 g_cu_eta_id = -2;
static _Atomic i32 g_cu_k_id   = -2;

static i32 get_cu_eta_id(void) {
    i32 id = atomic_load_explicit(&g_cu_eta_id, memory_order_relaxed);
    if (PBRT_UNLIKELY(id == -2)) {
        id = pbrt_find_named_spectrum_id("metal-Cu-eta");
        atomic_store_explicit(&g_cu_eta_id, id, memory_order_relaxed);
    }
    return id;
}

static i32 get_cu_k_id(void) {
    i32 id = atomic_load_explicit(&g_cu_k_id, memory_order_relaxed);
    if (PBRT_UNLIKELY(id == -2)) {
        id = pbrt_find_named_spectrum_id("metal-Cu-k");
        atomic_store_explicit(&g_cu_k_id, id, memory_order_relaxed);
    }
    return id;
}

/*
 * Evaluate anisotropic Trowbridge-Reitz microfacet parameters from float textures.
 * Matches pbrt-v4 TrowbridgeReitzDistribution(ax, ay) + RoughnessToAlpha + 1e-4 floor
 * when !EffectivelySmooth() (prevents blowup in D() for extreme anisotropy).
 */
static TrowbridgeReitz eval_tr(const PbrtTextureStore *tex_store, const PbrtTexEvalCtx *ctx,
                               i32 urough_tex, i32 vrough_tex, bool remap_roughness) {
    f32 urough = (urough_tex >= 0 && tex_store)
                 ? pbrt_tex_eval_float(tex_store, urough_tex, ctx)
                 : 0.0f;
    f32 vrough = (vrough_tex >= 0 && tex_store)
                 ? pbrt_tex_eval_float(tex_store, vrough_tex, ctx)
                 : 0.0f;
    if (!c_isfinitef(urough) || urough < 0.0f) urough = 0.0f;
    if (!c_isfinitef(vrough) || vrough < 0.0f) vrough = 0.0f;
    if (remap_roughness) {
        urough = tr_roughness_to_alpha(urough);
        vrough = tr_roughness_to_alpha(vrough);
    }
    TrowbridgeReitz tr = tr_make(urough, vrough);
    if (!tr_is_smooth(tr)) {
        tr.alpha_x = f32_max(tr.alpha_x, 1e-4f);
        tr.alpha_y = f32_max(tr.alpha_y, 1e-4f);
    }
    return tr;
}

/*
 * Evaluate scalar or dispersive spectral IOR at hero wavelength swl->lambda[0].
 * CRITICAL pbrt-v4 parity: if eta_spec is non-constant (e.g. glass-BK7 or PWL),
 * terminates secondary wavelengths on swl!
 */
static f32 eval_eta_spec(const PbrtSpectrum *eta_spec, SampledWavelengths *swl,
                         bool *out_is_dispersive) {
    bool dispersive = (eta_spec && eta_spec->kind != PBRT_SPEC_CONSTANT);
    if (out_is_dispersive) *out_is_dispersive = dispersive;

    f32 sampled_eta = 1.5f;
    if (!eta_spec) {
        sampled_eta = 1.5f;
    } else if (!dispersive) {
        sampled_eta = eta_spec->constant * eta_spec->scale;
    } else {
        f32 lambda0 = swl ? swl->lambda[0] : 550.0f;
        sampled_eta = pbrt_spectrum_eval_lambda(eta_spec, lambda0);
        if (swl) pbrt_swl_terminate_secondary(swl);
    }
    if (!c_isfinitef(sampled_eta) || sampled_eta <= 0.0f)
        sampled_eta = 1.0f;
    return sampled_eta;
}

/*
 * Evaluate conductor (eta, k) either from explicit textures, default Cu, or reflectance remap:
 *   eta = 1, k = 2 * sqrt(R) / sqrt(max(1 - R, 1e-6))   (exact pbrt-v4 / pbrt-ll parity)
 */
static void eval_conductor_eta_k(const PbrtTextureStore *tex_store, const PbrtTexEvalCtx *ctx,
                                 const SampledWavelengths *swl,
                                 i32 eta_tex, i32 k_tex, i32 reflectance_tex,
                                 SampledSpectrum *out_eta, SampledSpectrum *out_k) {
    if (reflectance_tex >= 0 && eta_tex < 0 && k_tex < 0) {
        SampledSpectrum r = tex_store
                            ? pbrt_tex_eval_spectrum(tex_store, reflectance_tex, ctx, swl)
                            : spec_splat(0.5f);
        r = spec_clamp(r, 0.0f, 0.9999f);
        SampledSpectrum one_minus_r = spec_clamp(spec_splat(1.0f) - r, 1e-6f, 1.0f);
        *out_eta = spec_splat(1.0f);
        *out_k   = (spec_sqrt(r) * 2.0f) / spec_sqrt(one_minus_r);
    } else {
        *out_eta = (eta_tex >= 0 && tex_store)
                   ? spec_clamp_zero(pbrt_tex_eval_spectrum(tex_store, eta_tex, ctx, swl))
                   : pbrt_named_spectrum_sample(get_cu_eta_id(), swl);
        *out_k   = (k_tex >= 0 && tex_store)
                   ? spec_clamp_zero(pbrt_tex_eval_spectrum(tex_store, k_tex, ctx, swl))
                   : pbrt_named_spectrum_sample(get_cu_k_id(), swl);
    }
}

static void bake_unbounded_srgb(Vec3f rgb, RGBSigmoidPoly *out_poly, f32 *out_scale) {
    Vec3f cl = { f32_max(0.0f, rgb.x), f32_max(0.0f, rgb.y), f32_max(0.0f, rgb.z) };
    f32 sc = 2.0f * v3_max_comp(cl);
    *out_scale = sc;
    if (sc > 0.0f) {
        const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
        *out_poly = pbrt_rgb2spec_lookup(srgb, v3_scale(cl, 1.0f / sc));
    } else {
        *out_poly = (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
    }
}

static bool try_const_float_tex(const PbrtTextureStore *ts, i32 id, f32 def_val, f32 *out) {
    if (id < 0) {
        *out = def_val;
        return true;
    }
    if (!ts || id >= ts->n_float) {
        *out = def_val;
        return true;
    }
    if (ts->float_texs[id].kind == PBRT_TEX_CONSTANT) {
        *out = ts->float_texs[id].constant;
        return true;
    }
    return false;
}

static bool try_bake_tr(const PbrtTextureStore *ts, i32 urough_tex, i32 vrough_tex,
                        bool remap_roughness, TrowbridgeReitz *out_tr) {
    f32 ur = 0.0f, vr = 0.0f;
    if (!try_const_float_tex(ts, urough_tex, 0.0f, &ur)) return false;
    if (!try_const_float_tex(ts, vrough_tex, 0.0f, &vr)) return false;
    if (!c_isfinitef(ur) || ur < 0.0f) ur = 0.0f;
    if (!c_isfinitef(vr) || vr < 0.0f) vr = 0.0f;
    if (remap_roughness) {
        ur = tr_roughness_to_alpha(ur);
        vr = tr_roughness_to_alpha(vr);
    }
    TrowbridgeReitz tr = tr_make(ur, vr);
    if (!tr_is_smooth(tr)) {
        tr.alpha_x = f32_max(tr.alpha_x, 1e-4f);
        tr.alpha_y = f32_max(tr.alpha_y, 1e-4f);
    }
    *out_tr = tr;
    return true;
}

/* One-time lazy caches for default Wholemilk subsurface & default brown hair */
static _Atomic i32    g_wholemilk_baked = 0;
static RGBSigmoidPoly g_wholemilk_sa_poly, g_wholemilk_ss_poly;
static f32            g_wholemilk_sa_scale, g_wholemilk_ss_scale;

static void ensure_wholemilk_baked(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_wholemilk_baked, memory_order_acquire) == 2))
        return;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_wholemilk_baked, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        bake_unbounded_srgb(vec3(0.0011f, 0.0024f, 0.014f), &g_wholemilk_sa_poly, &g_wholemilk_sa_scale);
        bake_unbounded_srgb(vec3(2.55f, 3.21f, 3.77f), &g_wholemilk_ss_poly, &g_wholemilk_ss_scale);
        atomic_store_explicit(&g_wholemilk_baked, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_wholemilk_baked, memory_order_acquire) != 2) {}
    }
}

static _Atomic i32    g_default_hair_baked = 0;
static RGBSigmoidPoly g_default_hair_poly;
static f32            g_default_hair_scale;

static void ensure_default_hair_baked(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_default_hair_baked, memory_order_acquire) == 2))
        return;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_default_hair_baked, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        Vec3f rgb = { 1.3f * 0.419f, 1.3f * 0.697f, 1.3f * 1.370f };
        bake_unbounded_srgb(rgb, &g_default_hair_poly, &g_default_hair_scale);
        atomic_store_explicit(&g_default_hair_baked, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_default_hair_baked, memory_order_acquire) != 2) {}
    }
}

static void eval_subsurface_sigmas(const PbrtMaterial *m, const PbrtTextureStore *tex_store,
                                   const PbrtTexEvalCtx *ctx, const SampledWavelengths *swl,
                                   const BSSRDFTable *tbl,
                                   SampledSpectrum *out_sigma_a, SampledSpectrum *out_sigma_s) {
    f32 sc = f32_max(0.0f, m->subsurface.scale);
    if (m->subsurface.mode == PBRT_SSS_PRESET && m->subsurface.preset_name[0] != '\0') {
        if (pbrt_subsurface_preset_sample(m->subsurface.preset_name, sc, swl,
                                          out_sigma_a, out_sigma_s)) {
            *out_sigma_a = spec_clamp_zero(*out_sigma_a);
            *out_sigma_s = spec_clamp_zero(*out_sigma_s);
            return;
        }
    } else if (m->subsurface.mode == PBRT_SSS_DIFFUSE) {
        SampledSpectrum mfree = (m->subsurface.mfp_tex >= 0 && tex_store)
                                ? pbrt_tex_eval_spectrum(tex_store, m->subsurface.mfp_tex, ctx, swl)
                                : spec_splat(1.0f);
        mfree = spec_clamp_zero(mfree * sc);
        SampledSpectrum r = (m->subsurface.reflectance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->subsurface.reflectance_tex, ctx, swl)
                            : spec_splat(0.5f);
        r = spec_clamp(r, 0.0f, 1.0f);
        pbrt_subsurface_from_diffuse(tbl, r, mfree, out_sigma_a, out_sigma_s);
        *out_sigma_a = spec_clamp_zero(*out_sigma_a);
        *out_sigma_s = spec_clamp_zero(*out_sigma_s);
        return;
    } else if (m->subsurface.sigma_a_tex >= 0 && m->subsurface.sigma_s_tex >= 0 && tex_store) {
        SampledSpectrum sa = pbrt_tex_eval_spectrum(tex_store, m->subsurface.sigma_a_tex, ctx, swl);
        SampledSpectrum ss = pbrt_tex_eval_spectrum(tex_store, m->subsurface.sigma_s_tex, ctx, swl);
        *out_sigma_a = spec_clamp_zero(sa * sc);
        *out_sigma_s = spec_clamp_zero(ss * sc);
        return;
    }

    /* Fallback: pre-baked pbrt-v4 default Wholemilk (0.0011, 0.0024, 0.014) & (2.55, 3.21, 3.77) * scale */
    ensure_wholemilk_baked();
    *out_sigma_a = spec_clamp_zero(
        pbrt_sigmoid_poly_sample(g_wholemilk_sa_poly, swl) * (g_wholemilk_sa_scale * sc));
    *out_sigma_s = spec_clamp_zero(
        pbrt_sigmoid_poly_sample(g_wholemilk_ss_poly, swl) * (g_wholemilk_ss_scale * sc));
}

static void destroy_material_resources(PbrtMaterial *m) {
    if (!m) return;
    switch (m->kind) {
    case PBRT_MAT_DIELECTRIC:
        pbrt_spectrum_destroy(&m->dielectric.eta_spec);
        break;
    case PBRT_MAT_THIN_DIELECTRIC:
        pbrt_spectrum_destroy(&m->thin_dielectric.eta_spec);
        break;
    case PBRT_MAT_COATED_DIFFUSE:
        pbrt_spectrum_destroy(&m->coated_diffuse.eta_spec);
        break;
    case PBRT_MAT_COATED_CONDUCTOR:
        pbrt_spectrum_destroy(&m->coated_conductor.interface_eta_spec);
        break;
    case PBRT_MAT_MEASURED:
        if (m->measured.owns_data && m->measured.data) {
            pbrt_measured_brdf_destroy(m->measured.data);
            m->measured.data = nullptr;
            m->measured.owns_data = false;
        }
        break;
    default:
        break;
    }
}

/* ============================================================================
 * Store Lifecycle & Material Registration
 * ============================================================================ */

void pbrt_mat_store_init(PbrtMaterialStore *store) {
    if (!store) return;
    memset(store, 0, sizeof(*store));
}

void pbrt_mat_store_destroy(PbrtMaterialStore *store) {
    if (!store) return;
    for (i32 i = 0; i < store->n_materials; ++i)
        destroy_material_resources(&store->materials[i]);
    sys_free(store->materials);
    memset(store, 0, sizeof(*store));
}

void pbrt_mat_store_bake(PbrtMaterialStore *store, const PbrtTextureStore *tex_store) {
    if (!store) return;
    for (i32 i = 0; i < store->n_materials; ++i) {
        PbrtMaterial *m = &store->materials[i];
        switch (m->kind) {
        case PBRT_MAT_CONDUCTOR:
            m->conductor.baked_tr_valid = try_bake_tr(
                tex_store, m->conductor.uroughness_tex, m->conductor.vroughness_tex,
                m->conductor.remap_roughness, &m->conductor.baked_tr);
            break;
        case PBRT_MAT_DIELECTRIC:
            m->dielectric.baked_tr_valid = try_bake_tr(
                tex_store, m->dielectric.uroughness_tex, m->dielectric.vroughness_tex,
                m->dielectric.remap_roughness, &m->dielectric.baked_tr);
            break;
        case PBRT_MAT_COATED_DIFFUSE:
            m->coated_diffuse.baked_tr_valid = try_bake_tr(
                tex_store, m->coated_diffuse.uroughness_tex, m->coated_diffuse.vroughness_tex,
                m->coated_diffuse.remap_roughness, &m->coated_diffuse.baked_tr);
            break;
        case PBRT_MAT_COATED_CONDUCTOR:
            m->coated_conductor.baked_if_tr_valid = try_bake_tr(
                tex_store,
                m->coated_conductor.interface_uroughness_tex,
                m->coated_conductor.interface_vroughness_tex,
                m->coated_conductor.remap_roughness,
                &m->coated_conductor.baked_if_tr);
            m->coated_conductor.baked_cond_tr_valid = try_bake_tr(
                tex_store,
                m->coated_conductor.conductor_uroughness_tex,
                m->coated_conductor.conductor_vroughness_tex,
                m->coated_conductor.remap_roughness,
                &m->coated_conductor.baked_cond_tr);
            break;
        case PBRT_MAT_HAIR: {
            f32 bm = 0.3f, bn = 0.3f, alpha = 2.0f, eta = 1.55f;
            if (try_const_float_tex(tex_store, m->hair.beta_m_tex, 0.3f, &bm) &&
                try_const_float_tex(tex_store, m->hair.beta_n_tex, 0.3f, &bn) &&
                try_const_float_tex(tex_store, m->hair.alpha_tex, 2.0f, &alpha) &&
                try_const_float_tex(tex_store, m->hair.eta_tex, 1.55f, &eta)) {
                m->hair.baked_bm = f32_clamp(bm, 1e-2f, 1.0f);
                m->hair.baked_bn = f32_clamp(bn, 1e-2f, 1.0f);
                m->hair.baked_alpha = alpha;
                m->hair.baked_eta = eta;
                m->hair.baked_params_valid = true;
            }
            if (m->hair.sigma_a_tex < 0 && m->hair.color_tex < 0) {
                f32 ce = 0.0f, cp = 0.0f;
                bool ok_mel = false;
                if (m->hair.eumelanin_tex >= 0 || m->hair.pheomelanin_tex >= 0) {
                    ok_mel = try_const_float_tex(tex_store, m->hair.eumelanin_tex, 0.0f, &ce) &&
                             try_const_float_tex(tex_store, m->hair.pheomelanin_tex, 0.0f, &cp);
                    ce = f32_max(0.0f, ce);
                    cp = f32_max(0.0f, cp);
                } else {
                    ce = 1.3f;
                    cp = 0.0f;
                    ok_mel = true;
                }
                if (ok_mel) {
                    Vec3f rgb = {
                        ce * 0.419f + cp * 0.187f,
                        ce * 0.697f + cp * 0.400f,
                        ce * 1.370f + cp * 1.050f
                    };
                    bake_unbounded_srgb(rgb, &m->hair.baked_sigma_a_poly, &m->hair.baked_sigma_a_scale);
                    m->hair.baked_sigma_a_valid = true;
                }
            }
            break;
        }
        case PBRT_MAT_SUBSURFACE:
            m->subsurface.baked_tr_valid = try_bake_tr(
                tex_store, m->subsurface.uroughness_tex, m->subsurface.vroughness_tex,
                m->subsurface.remap_roughness, &m->subsurface.baked_tr);
            break;
        default:
            break;
        }
    }
}

const PbrtMaterial *pbrt_mat_store_get(const PbrtMaterialStore *store, i32 mat_id) {
    if (!store || mat_id < 0 || mat_id >= store->n_materials) return nullptr;
    return &store->materials[mat_id];
}

PbrtMaterial *pbrt_mat_store_get_mut(PbrtMaterialStore *store, i32 mat_id) {
    if (!store || mat_id < 0 || mat_id >= store->n_materials) return nullptr;
    return &store->materials[mat_id];
}

PbrtMaterial pbrt_mat_default(PbrtMaterialKind kind) {
    PbrtMaterial m;
    memset(&m, 0, sizeof(m));
    m.kind = kind;
    m.has_subsurface = (kind == PBRT_MAT_SUBSURFACE);
    m.normal_map_id = -1;
    m.bump_tex_id = -1;
    m.displacement_tex_id = -1;

    switch (kind) {
    case PBRT_MAT_NONE:
        break;
    case PBRT_MAT_DIFFUSE:
        m.diffuse.reflectance_tex = -1;
        break;
    case PBRT_MAT_DIFFUSE_TRANSMISSION:
        m.diffuse_trans.reflectance_tex = -1;
        m.diffuse_trans.transmittance_tex = -1;
        m.diffuse_trans.scale = 1.0f;
        break;
    case PBRT_MAT_CONDUCTOR:
        m.conductor.eta_tex = -1;
        m.conductor.k_tex = -1;
        m.conductor.reflectance_tex = -1;
        m.conductor.uroughness_tex = -1;
        m.conductor.vroughness_tex = -1;
        m.conductor.remap_roughness = true;
        break;
    case PBRT_MAT_DIELECTRIC:
        m.dielectric.eta_spec = pbrt_spec_constant(1.5f);
        m.dielectric.uroughness_tex = -1;
        m.dielectric.vroughness_tex = -1;
        m.dielectric.remap_roughness = true;
        break;
    case PBRT_MAT_THIN_DIELECTRIC:
        m.thin_dielectric.eta_spec = pbrt_spec_constant(1.5f);
        break;
    case PBRT_MAT_COATED_DIFFUSE:
        m.coated_diffuse.reflectance_tex = -1;
        m.coated_diffuse.uroughness_tex = -1;
        m.coated_diffuse.vroughness_tex = -1;
        m.coated_diffuse.remap_roughness = true;
        m.coated_diffuse.eta_spec = pbrt_spec_constant(1.5f);
        m.coated_diffuse.thickness_tex = -1;
        m.coated_diffuse.albedo_tex = -1;
        m.coated_diffuse.g_tex = -1;
        m.coated_diffuse.max_depth = 10;
        m.coated_diffuse.n_samples = 1;
        m.coated_diffuse.two_sided = true;
        break;
    case PBRT_MAT_COATED_CONDUCTOR:
        m.coated_conductor.interface_uroughness_tex = -1;
        m.coated_conductor.interface_vroughness_tex = -1;
        m.coated_conductor.interface_eta_spec = pbrt_spec_constant(1.5f);
        m.coated_conductor.conductor_uroughness_tex = -1;
        m.coated_conductor.conductor_vroughness_tex = -1;
        m.coated_conductor.conductor_eta_tex = -1;
        m.coated_conductor.conductor_k_tex = -1;
        m.coated_conductor.reflectance_tex = -1;
        m.coated_conductor.remap_roughness = true;
        m.coated_conductor.thickness_tex = -1;
        m.coated_conductor.albedo_tex = -1;
        m.coated_conductor.g_tex = -1;
        m.coated_conductor.max_depth = 10;
        m.coated_conductor.n_samples = 1;
        m.coated_conductor.two_sided = true;
        break;
    case PBRT_MAT_HAIR:
        m.hair.sigma_a_tex = -1;
        m.hair.color_tex = -1;
        m.hair.eumelanin_tex = -1;
        m.hair.pheomelanin_tex = -1;
        m.hair.eta_tex = -1;
        m.hair.beta_m_tex = -1;
        m.hair.beta_n_tex = -1;
        m.hair.alpha_tex = -1;
        break;
    case PBRT_MAT_MEASURED:
        m.measured.data = nullptr;
        m.measured.owns_data = false;
        break;
    case PBRT_MAT_SUBSURFACE:
        m.subsurface.mode = PBRT_SSS_SIGMA;
        m.subsurface.eta = 1.33f;
        m.subsurface.g = 0.0f;
        m.subsurface.scale = 1.0f;
        m.subsurface.uroughness_tex = -1;
        m.subsurface.vroughness_tex = -1;
        m.subsurface.remap_roughness = true;
        m.subsurface.table = nullptr;
        m.subsurface.reflectance_tex = -1;
        m.subsurface.mfp_tex = -1;
        m.subsurface.sigma_a_tex = -1;
        m.subsurface.sigma_s_tex = -1;
        break;
    case PBRT_MAT_MIX:
        m.mix.mat_id[0] = -1;
        m.mix.mat_id[1] = -1;
        m.mix.amount_tex = -1;
        break;
    }
    return m;
}

i32 pbrt_mat_store_add(PbrtMaterialStore *store, PbrtMaterial mat) {
    if (!store) return -1;

    /* Finalize derived properties & BSSRDF table cache */
    if (mat.kind == PBRT_MAT_SUBSURFACE) {
        mat.has_subsurface = true;
        if (!(mat.subsurface.eta > 0.0f) || !c_isfinitef(mat.subsurface.eta))
            mat.subsurface.eta = 1.33f;
        if (mat.subsurface.mode == PBRT_SSS_PRESET) {
            /* Exact pbrt-v4: database stores reduced scattering coefficients -> enforce g=0 */
            mat.subsurface.g = 0.0f;
        } else {
            mat.subsurface.g = f32_clamp(mat.subsurface.g, -0.999f, 0.999f);
        }
        if (!mat.subsurface.table) {
            mat.subsurface.table = pbrt_bssrdf_table_get(mat.subsurface.g, mat.subsurface.eta);
        }
    } else if (mat.kind == PBRT_MAT_MIX) {
        mat.has_subsurface = pbrt_material_has_subsurface(store, mat.mix.mat_id[0]) ||
                             pbrt_material_has_subsurface(store, mat.mix.mat_id[1]);
    } else {
        mat.has_subsurface = false;
    }

    if (store->n_materials >= store->cap_materials) {
        i32 new_cap = store->cap_materials > 0 ? store->cap_materials * 2 : 32;
        PbrtMaterial *new_arr = (PbrtMaterial *)sys_realloc(
            store->materials, (usize)new_cap * sizeof(PbrtMaterial));
        if (!new_arr) return -1;
        store->materials = new_arr;
        store->cap_materials = new_cap;
    }
    i32 id = store->n_materials++;
    store->materials[id] = mat;
    return id;
}

void pbrt_mat_set_maps(PbrtMaterialStore *store, i32 mat_id,
                       i32 normal_map_id, i32 bump_tex_id, i32 displacement_tex_id) {
    PbrtMaterial *m = pbrt_mat_store_get_mut(store, mat_id);
    if (!m) return;
    m->normal_map_id = normal_map_id;
    m->bump_tex_id = bump_tex_id;
    m->displacement_tex_id = displacement_tex_id;
}

bool pbrt_material_kind_from_name(const char *name, PbrtMaterialKind *out_kind) {
    if (!out_kind) return false;
    if (!name || name[0] == '\0' || c_streq(name, "interface") || c_streq(name, "none")) {
        *out_kind = PBRT_MAT_NONE;
        return true;
    }
    if (c_streq(name, "diffuse"))             { *out_kind = PBRT_MAT_DIFFUSE; return true; }
    if (c_streq(name, "diffusetransmission")) { *out_kind = PBRT_MAT_DIFFUSE_TRANSMISSION; return true; }
    if (c_streq(name, "conductor"))           { *out_kind = PBRT_MAT_CONDUCTOR; return true; }
    if (c_streq(name, "dielectric"))          { *out_kind = PBRT_MAT_DIELECTRIC; return true; }
    if (c_streq(name, "thindielectric"))      { *out_kind = PBRT_MAT_THIN_DIELECTRIC; return true; }
    if (c_streq(name, "coateddiffuse"))       { *out_kind = PBRT_MAT_COATED_DIFFUSE; return true; }
    if (c_streq(name, "coatedconductor"))     { *out_kind = PBRT_MAT_COATED_CONDUCTOR; return true; }
    if (c_streq(name, "hair"))                { *out_kind = PBRT_MAT_HAIR; return true; }
    if (c_streq(name, "measured"))            { *out_kind = PBRT_MAT_MEASURED; return true; }
    if (c_streq(name, "subsurface"))          { *out_kind = PBRT_MAT_SUBSURFACE; return true; }
    if (c_streq(name, "mix"))                 { *out_kind = PBRT_MAT_MIX; return true; }
    return false;
}

/* --- Typed Registration Constructors --- */

i32 pbrt_mat_add_interface(PbrtMaterialStore *s) {
    return pbrt_mat_store_add(s, pbrt_mat_default(PBRT_MAT_NONE));
}

i32 pbrt_mat_add_diffuse(PbrtMaterialStore *s, i32 reflectance_tex) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_DIFFUSE);
    m.diffuse.reflectance_tex = reflectance_tex;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_diffuse_transmission(PbrtMaterialStore *s, i32 reflectance_tex,
                                      i32 transmittance_tex, f32 scale) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_DIFFUSE_TRANSMISSION);
    m.diffuse_trans.reflectance_tex = reflectance_tex;
    m.diffuse_trans.transmittance_tex = transmittance_tex;
    m.diffuse_trans.scale = scale;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_conductor(PbrtMaterialStore *s, i32 eta_tex, i32 k_tex, i32 reflectance_tex,
                           i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_CONDUCTOR);
    m.conductor.eta_tex = eta_tex;
    m.conductor.k_tex = k_tex;
    m.conductor.reflectance_tex = reflectance_tex;
    m.conductor.uroughness_tex = uroughness_tex;
    m.conductor.vroughness_tex = vroughness_tex;
    m.conductor.remap_roughness = remap_roughness;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_dielectric(PbrtMaterialStore *s, PbrtSpectrum eta_spec,
                            i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_DIELECTRIC);
    m.dielectric.eta_spec = eta_spec;
    m.dielectric.uroughness_tex = uroughness_tex;
    m.dielectric.vroughness_tex = vroughness_tex;
    m.dielectric.remap_roughness = remap_roughness;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_thin_dielectric(PbrtMaterialStore *s, PbrtSpectrum eta_spec) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_THIN_DIELECTRIC);
    m.thin_dielectric.eta_spec = eta_spec;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_coated_diffuse(PbrtMaterialStore *s, i32 reflectance_tex,
                                i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness,
                                PbrtSpectrum eta_spec, i32 thickness_tex, i32 albedo_tex,
                                i32 g_tex, i32 max_depth, i32 n_samples, bool two_sided) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_COATED_DIFFUSE);
    m.coated_diffuse.reflectance_tex = reflectance_tex;
    m.coated_diffuse.uroughness_tex = uroughness_tex;
    m.coated_diffuse.vroughness_tex = vroughness_tex;
    m.coated_diffuse.remap_roughness = remap_roughness;
    m.coated_diffuse.eta_spec = eta_spec;
    m.coated_diffuse.thickness_tex = thickness_tex;
    m.coated_diffuse.albedo_tex = albedo_tex;
    m.coated_diffuse.g_tex = g_tex;
    m.coated_diffuse.max_depth = max_depth > 0 ? max_depth : 10;
    m.coated_diffuse.n_samples = n_samples > 0 ? n_samples : 1;
    m.coated_diffuse.two_sided = two_sided;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_coated_conductor(PbrtMaterialStore *s,
                                  i32 interface_uroughness_tex, i32 interface_vroughness_tex,
                                  PbrtSpectrum interface_eta_spec,
                                  i32 conductor_uroughness_tex, i32 conductor_vroughness_tex,
                                  i32 conductor_eta_tex, i32 conductor_k_tex, i32 reflectance_tex,
                                  bool remap_roughness, i32 thickness_tex, i32 albedo_tex,
                                  i32 g_tex, i32 max_depth, i32 n_samples, bool two_sided) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_COATED_CONDUCTOR);
    m.coated_conductor.interface_uroughness_tex = interface_uroughness_tex;
    m.coated_conductor.interface_vroughness_tex = interface_vroughness_tex;
    m.coated_conductor.interface_eta_spec = interface_eta_spec;
    m.coated_conductor.conductor_uroughness_tex = conductor_uroughness_tex;
    m.coated_conductor.conductor_vroughness_tex = conductor_vroughness_tex;
    m.coated_conductor.conductor_eta_tex = conductor_eta_tex;
    m.coated_conductor.conductor_k_tex = conductor_k_tex;
    m.coated_conductor.reflectance_tex = reflectance_tex;
    m.coated_conductor.remap_roughness = remap_roughness;
    m.coated_conductor.thickness_tex = thickness_tex;
    m.coated_conductor.albedo_tex = albedo_tex;
    m.coated_conductor.g_tex = g_tex;
    m.coated_conductor.max_depth = max_depth > 0 ? max_depth : 10;
    m.coated_conductor.n_samples = n_samples > 0 ? n_samples : 1;
    m.coated_conductor.two_sided = two_sided;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_hair(PbrtMaterialStore *s, i32 sigma_a_tex, i32 color_tex,
                      i32 eumelanin_tex, i32 pheomelanin_tex,
                      i32 eta_tex, i32 beta_m_tex, i32 beta_n_tex, i32 alpha_tex) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_HAIR);
    m.hair.sigma_a_tex = sigma_a_tex;
    m.hair.color_tex = color_tex;
    m.hair.eumelanin_tex = eumelanin_tex;
    m.hair.pheomelanin_tex = pheomelanin_tex;
    m.hair.eta_tex = eta_tex;
    m.hair.beta_m_tex = beta_m_tex;
    m.hair.beta_n_tex = beta_n_tex;
    m.hair.alpha_tex = alpha_tex;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_measured(PbrtMaterialStore *s, MeasuredBxDFData *data, bool owns_data) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_MEASURED);
    m.measured.data = data;
    m.measured.owns_data = owns_data;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_subsurface_preset(PbrtMaterialStore *s, const char *preset_name,
                                   f32 scale, f32 eta,
                                   i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_SUBSURFACE);
    m.subsurface.mode = PBRT_SSS_PRESET;
    m.subsurface.scale = scale;
    m.subsurface.eta = (eta > 0.0f) ? eta : 1.33f;
    m.subsurface.g = 0.0f;
    m.subsurface.uroughness_tex = uroughness_tex;
    m.subsurface.vroughness_tex = vroughness_tex;
    m.subsurface.remap_roughness = remap_roughness;
    if (preset_name) {
        usize n = strlen(preset_name);
        if (n >= sizeof(m.subsurface.preset_name))
            n = sizeof(m.subsurface.preset_name) - 1;
        memcpy(m.subsurface.preset_name, preset_name, n);
        m.subsurface.preset_name[n] = '\0';
    }
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_subsurface_diffuse(PbrtMaterialStore *s, i32 reflectance_tex, i32 mfp_tex,
                                    f32 scale, f32 g, f32 eta,
                                    i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_SUBSURFACE);
    m.subsurface.mode = PBRT_SSS_DIFFUSE;
    m.subsurface.reflectance_tex = reflectance_tex;
    m.subsurface.mfp_tex = mfp_tex;
    m.subsurface.scale = scale;
    m.subsurface.g = g;
    m.subsurface.eta = (eta > 0.0f) ? eta : 1.33f;
    m.subsurface.uroughness_tex = uroughness_tex;
    m.subsurface.vroughness_tex = vroughness_tex;
    m.subsurface.remap_roughness = remap_roughness;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_subsurface_sigma(PbrtMaterialStore *s, i32 sigma_a_tex, i32 sigma_s_tex,
                                  f32 scale, f32 g, f32 eta,
                                  i32 uroughness_tex, i32 vroughness_tex, bool remap_roughness) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_SUBSURFACE);
    m.subsurface.mode = PBRT_SSS_SIGMA;
    m.subsurface.sigma_a_tex = sigma_a_tex;
    m.subsurface.sigma_s_tex = sigma_s_tex;
    m.subsurface.scale = scale;
    m.subsurface.g = g;
    m.subsurface.eta = (eta > 0.0f) ? eta : 1.33f;
    m.subsurface.uroughness_tex = uroughness_tex;
    m.subsurface.vroughness_tex = vroughness_tex;
    m.subsurface.remap_roughness = remap_roughness;
    return pbrt_mat_store_add(s, m);
}

i32 pbrt_mat_add_mix(PbrtMaterialStore *s, i32 mat0, i32 mat1, i32 amount_tex) {
    PbrtMaterial m = pbrt_mat_default(PBRT_MAT_MIX);
    m.mix.mat_id[0] = mat0;
    m.mix.mat_id[1] = mat1;
    m.mix.amount_tex = amount_tex;
    return pbrt_mat_store_add(s, m);
}

/* ============================================================================
 * Mix Resolution, Bump/Normal, BSDF, BSSRDF & GBuffer AOV Albedo
 * ============================================================================ */

f32 pbrt_material_mix_hash(Vec3f p, Vec3f wo, i32 mat0, i32 mat1) {
    struct {
        f32 px, py, pz;
        f32 wx, wy, wz;
        i32 m0, m1;
    } key = {
        p.x + 0.0f, p.y + 0.0f, p.z + 0.0f,
        wo.x + 0.0f, wo.y + 0.0f, wo.z + 0.0f,
        mat0, mat1
    };
    u64 h = pbrt_murmur_hash64a(&key, sizeof(key), 0);
    return f32_min((f32)(u32)h * 0x1p-32f, PBRT_ONE_MINUS_EPS);
}

i32 pbrt_material_resolve_mix(const PbrtMaterialStore *store,
                              const PbrtTextureStore *tex_store,
                              i32 mat_id,
                              const SurfaceInteraction *si,
                              f32 u_mix) {
    if (!store) return mat_id;

    bool use_hash = !(u_mix >= 0.0f && c_isfinitef(u_mix));
    f32 u_cur = use_hash ? 0.0f : f32_min(u_mix, PBRT_ONE_MINUS_EPS);

    PbrtTexEvalCtx ctx;
    if (si) ctx = pbrt_tex_ctx_from_si(si);
    else    memset(&ctx, 0, sizeof(ctx));

    i32 cur = mat_id;
    for (i32 depth = 0; depth < 32; ++depth) {
        const PbrtMaterial *m = pbrt_mat_store_get(store, cur);
        if (!m || m->kind != PBRT_MAT_MIX) return cur;

        f32 amt = (m->mix.amount_tex >= 0 && tex_store)
                  ? pbrt_tex_eval_float(tex_store, m->mix.amount_tex, &ctx)
                  : 0.5f;
        if (!c_isfinitef(amt)) amt = 0.5f;
        amt = f32_clamp(amt, 0.0f, 1.0f);

        if (amt <= 0.0f) {
            cur = m->mix.mat_id[0];
        } else if (amt >= 1.0f) {
            cur = m->mix.mat_id[1];
        } else {
            f32 u = use_hash
                    ? pbrt_material_mix_hash(si ? si->p : vec3(0.0f, 0.0f, 0.0f),
                                             si ? si->wo : vec3(0.0f, 0.0f, 1.0f),
                                             m->mix.mat_id[0], m->mix.mat_id[1])
                    : u_cur;
            if (amt < u) {
                cur = m->mix.mat_id[0];
                if (!use_hash) {
                    u_cur = f32_clamp((u_cur - amt) / (1.0f - amt), 0.0f, PBRT_ONE_MINUS_EPS);
                }
            } else {
                cur = m->mix.mat_id[1];
                if (!use_hash) {
                    u_cur = f32_clamp(u_cur / amt, 0.0f, PBRT_ONE_MINUS_EPS);
                }
            }
        }
    }
    return cur;
}

void pbrt_material_apply_bump_or_normal(const PbrtMaterialStore *store,
                                        const PbrtTextureStore *tex_store,
                                        i32 mat_id,
                                        SurfaceInteraction *si) {
    if (!store || !tex_store || !si) return;
    const PbrtMaterial *m = pbrt_mat_store_get(store, mat_id);
    if (!m || m->kind == PBRT_MAT_NONE || m->kind == PBRT_MAT_MIX || m->kind == PBRT_MAT_HAIR)
        return;

    if (m->normal_map_id >= 0) {
        const PbrtMIPMap *mm = pbrt_tex_store_get_mipmap(tex_store, m->normal_map_id);
        if (mm) pbrt_normal_map(mm, si);
    } else if (m->bump_tex_id >= 0) {
        pbrt_bump_map(tex_store, m->bump_tex_id, si);
    } else if (m->displacement_tex_id >= 0) {
        pbrt_bump_map(tex_store, m->displacement_tex_id, si);
    }
}

bool pbrt_material_get_bssrdf(const PbrtMaterialStore *store,
                              const PbrtTextureStore *tex_store,
                              i32 mat_id,
                              const SurfaceInteraction *si,
                              const SampledWavelengths *swl,
                              TabulatedBSSRDF *out_bssrdf) {
    if (!store || !si || !swl || !out_bssrdf) return false;
    const PbrtMaterial *m = pbrt_mat_store_get(store, mat_id);
    if (!m || m->kind != PBRT_MAT_SUBSURFACE) return false;

    const BSSRDFTable *tbl = m->subsurface.table
                             ? m->subsurface.table
                             : pbrt_bssrdf_table_get(m->subsurface.g, m->subsurface.eta);
    if (!tbl) return false;

    PbrtTexEvalCtx ctx = pbrt_tex_ctx_from_si(si);
    SampledSpectrum sig_a, sig_s;
    eval_subsurface_sigmas(m, tex_store, &ctx, swl, tbl, &sig_a, &sig_s);

    Vec3f ns = v3_norm(si->shading.n);
    if (v3_len_sq(ns) < 1e-12f) ns = v3_norm(si->n);
    pbrt_bssrdf_init(out_bssrdf, si->p, ns, si->wo, m->subsurface.eta, sig_a, sig_s, tbl);
    return true;
}

bool pbrt_material_eval_bsdf(const PbrtMaterialStore *store,
                             const PbrtTextureStore *tex_store,
                             i32 mat_id,
                             SurfaceInteraction *si,
                             SampledWavelengths *swl,
                             bool allow_multiple_lobes,
                             f32 u_mix,
                             PbrtBSDF *out_bsdf,
                             TabulatedBSSRDF *out_bssrdf,
                             bool *out_has_bssrdf) {
    (void)allow_multiple_lobes;
    if (out_has_bssrdf) *out_has_bssrdf = false;
    if (out_bsdf) memset(out_bsdf, 0, sizeof(*out_bsdf));

    if (!store || !si || !swl) return false;

    /* 1. Recursively resolve nested MixMaterial */
    i32 resolved_id = pbrt_material_resolve_mix(store, tex_store, mat_id, si, u_mix);
    si->material_id = resolved_id;

    const PbrtMaterial *m = pbrt_mat_store_get(store, resolved_id);
    if (!m || m->kind == PBRT_MAT_NONE || m->kind == PBRT_MAT_MIX)
        return false;

    /* 2. Apply NormalMap or BumpMap / Displacement before evaluating BSDF */
    pbrt_material_apply_bump_or_normal(store, tex_store, resolved_id, si);

    PbrtTexEvalCtx ctx = pbrt_tex_ctx_from_si(si);
    PbrtBxDF bxdf = { .kind = PBRT_BXDF_KIND_NONE };

    switch (m->kind) {
    case PBRT_MAT_DIFFUSE: {
        SampledSpectrum r = (m->diffuse.reflectance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->diffuse.reflectance_tex, &ctx, swl)
                            : spec_splat(0.5f);
        r = spec_clamp(r, 0.0f, 1.0f);
        bxdf = pbrt_bxdf_diffuse(r);
        break;
    }

    case PBRT_MAT_DIFFUSE_TRANSMISSION: {
        f32 sc = f32_max(0.0f, m->diffuse_trans.scale);
        SampledSpectrum r = (m->diffuse_trans.reflectance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->diffuse_trans.reflectance_tex, &ctx, swl)
                            : spec_splat(0.25f);
        SampledSpectrum t = (m->diffuse_trans.transmittance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->diffuse_trans.transmittance_tex, &ctx, swl)
                            : spec_splat(0.25f);
        r = spec_clamp(r * sc, 0.0f, 1.0f);
        t = spec_clamp(t * sc, 0.0f, 1.0f);
        bxdf = pbrt_bxdf_diffuse_trans(r, t, 1.0f);
        break;
    }

    case PBRT_MAT_CONDUCTOR: {
        SampledSpectrum etas, ks;
        eval_conductor_eta_k(tex_store, &ctx, swl,
                             m->conductor.eta_tex, m->conductor.k_tex,
                             m->conductor.reflectance_tex, &etas, &ks);
        TrowbridgeReitz tr = m->conductor.baked_tr_valid
                             ? m->conductor.baked_tr
                             : eval_tr(tex_store, &ctx,
                                       m->conductor.uroughness_tex, m->conductor.vroughness_tex,
                                       m->conductor.remap_roughness);
        bxdf = pbrt_bxdf_conductor(tr, etas, ks);
        break;
    }

    case PBRT_MAT_DIELECTRIC: {
        bool is_disp = false;
        f32 eta = eval_eta_spec(&m->dielectric.eta_spec, swl, &is_disp);
        TrowbridgeReitz tr = m->dielectric.baked_tr_valid
                             ? m->dielectric.baked_tr
                             : eval_tr(tex_store, &ctx,
                                       m->dielectric.uroughness_tex, m->dielectric.vroughness_tex,
                                       m->dielectric.remap_roughness);
        bxdf = pbrt_bxdf_dielectric(eta, tr);
        bxdf.dielectric.is_dispersive = is_disp;
        break;
    }

    case PBRT_MAT_THIN_DIELECTRIC: {
        bool is_disp = false;
        f32 eta = eval_eta_spec(&m->thin_dielectric.eta_spec, swl, &is_disp);
        bxdf = pbrt_bxdf_thin_dielectric(eta);
        bxdf.thin_dielectric.is_dispersive = is_disp;
        break;
    }

    case PBRT_MAT_COATED_DIFFUSE: {
        SampledSpectrum r = (m->coated_diffuse.reflectance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->coated_diffuse.reflectance_tex, &ctx, swl)
                            : spec_splat(0.5f);
        r = spec_clamp(r, 0.0f, 1.0f);

        TrowbridgeReitz top_tr = m->coated_diffuse.baked_tr_valid
                                 ? m->coated_diffuse.baked_tr
                                 : eval_tr(tex_store, &ctx,
                                           m->coated_diffuse.uroughness_tex,
                                           m->coated_diffuse.vroughness_tex,
                                           m->coated_diffuse.remap_roughness);
        f32 eta = eval_eta_spec(&m->coated_diffuse.eta_spec, swl, nullptr);

        f32 thick = (m->coated_diffuse.thickness_tex >= 0 && tex_store)
                    ? pbrt_tex_eval_float(tex_store, m->coated_diffuse.thickness_tex, &ctx)
                    : 0.01f;
        SampledSpectrum albedo = (m->coated_diffuse.albedo_tex >= 0 && tex_store)
                                 ? pbrt_tex_eval_spectrum(tex_store, m->coated_diffuse.albedo_tex, &ctx, swl)
                                 : spec_zero();
        albedo = spec_clamp(albedo, 0.0f, 1.0f);
        f32 g = (m->coated_diffuse.g_tex >= 0 && tex_store)
                ? pbrt_tex_eval_float(tex_store, m->coated_diffuse.g_tex, &ctx)
                : 0.0f;
        g = f32_clamp(g, -1.0f, 1.0f);

        bxdf = pbrt_bxdf_coated_diffuse(top_tr, eta, r, thick, albedo, g,
                                        m->coated_diffuse.max_depth,
                                        m->coated_diffuse.n_samples,
                                        m->coated_diffuse.two_sided);
        break;
    }

    case PBRT_MAT_COATED_CONDUCTOR: {
        TrowbridgeReitz if_tr = m->coated_conductor.baked_if_tr_valid
                                ? m->coated_conductor.baked_if_tr
                                : eval_tr(tex_store, &ctx,
                                          m->coated_conductor.interface_uroughness_tex,
                                          m->coated_conductor.interface_vroughness_tex,
                                          m->coated_conductor.remap_roughness);
        f32 ieta = eval_eta_spec(&m->coated_conductor.interface_eta_spec, swl, nullptr);

        SampledSpectrum ce, ck;
        eval_conductor_eta_k(tex_store, &ctx, swl,
                             m->coated_conductor.conductor_eta_tex,
                             m->coated_conductor.conductor_k_tex,
                             m->coated_conductor.reflectance_tex, &ce, &ck);
        /* Relative complex IOR inside dielectric coating (v4/src/pbrt/materials.cpp:375-376) */
        f32 inv_ieta = 1.0f / ieta;
        ce = ce * inv_ieta;
        ck = ck * inv_ieta;

        TrowbridgeReitz cond_tr = m->coated_conductor.baked_cond_tr_valid
                                  ? m->coated_conductor.baked_cond_tr
                                  : eval_tr(tex_store, &ctx,
                                            m->coated_conductor.conductor_uroughness_tex,
                                            m->coated_conductor.conductor_vroughness_tex,
                                            m->coated_conductor.remap_roughness);
        f32 thick = (m->coated_conductor.thickness_tex >= 0 && tex_store)
                    ? pbrt_tex_eval_float(tex_store, m->coated_conductor.thickness_tex, &ctx)
                    : 0.01f;
        SampledSpectrum albedo = (m->coated_conductor.albedo_tex >= 0 && tex_store)
                                 ? pbrt_tex_eval_spectrum(tex_store, m->coated_conductor.albedo_tex, &ctx, swl)
                                 : spec_zero();
        albedo = spec_clamp(albedo, 0.0f, 1.0f);
        f32 g = (m->coated_conductor.g_tex >= 0 && tex_store)
                ? pbrt_tex_eval_float(tex_store, m->coated_conductor.g_tex, &ctx)
                : 0.0f;
        g = f32_clamp(g, -1.0f, 1.0f);

        bxdf = pbrt_bxdf_coated_conductor(if_tr, ieta, cond_tr, ce, ck, thick, albedo, g,
                                          m->coated_conductor.max_depth,
                                          m->coated_conductor.n_samples,
                                          m->coated_conductor.two_sided);
        break;
    }

    case PBRT_MAT_HAIR: {
        f32 bm, bn, alpha, eta;
        if (m->hair.baked_params_valid) {
            bm    = m->hair.baked_bm;
            bn    = m->hair.baked_bn;
            alpha = m->hair.baked_alpha;
            eta   = m->hair.baked_eta;
        } else {
            bm = (m->hair.beta_m_tex >= 0 && tex_store)
                 ? pbrt_tex_eval_float(tex_store, m->hair.beta_m_tex, &ctx)
                 : 0.3f;
            bn = (m->hair.beta_n_tex >= 0 && tex_store)
                 ? pbrt_tex_eval_float(tex_store, m->hair.beta_n_tex, &ctx)
                 : 0.3f;
            bm = f32_clamp(bm, 1e-2f, 1.0f);
            bn = f32_clamp(bn, 1e-2f, 1.0f);
            alpha = (m->hair.alpha_tex >= 0 && tex_store)
                    ? pbrt_tex_eval_float(tex_store, m->hair.alpha_tex, &ctx)
                    : 2.0f;
            eta = (m->hair.eta_tex >= 0 && tex_store)
                  ? pbrt_tex_eval_float(tex_store, m->hair.eta_tex, &ctx)
                  : 1.55f;
        }

        SampledSpectrum sig_a;
        if (m->hair.baked_sigma_a_valid) {
            sig_a = (m->hair.baked_sigma_a_scale > 0.0f)
                    ? (pbrt_sigmoid_poly_sample(m->hair.baked_sigma_a_poly, swl) *
                       m->hair.baked_sigma_a_scale)
                    : spec_zero();
        } else if (m->hair.sigma_a_tex >= 0 && tex_store) {
            sig_a = spec_clamp_zero(pbrt_tex_eval_spectrum(tex_store, m->hair.sigma_a_tex, &ctx, swl));
        } else if (m->hair.color_tex >= 0 && tex_store) {
            SampledSpectrum c = spec_clamp(
                pbrt_tex_eval_spectrum(tex_store, m->hair.color_tex, &ctx, swl), 0.0f, 1.0f);
            sig_a = pbrt_hair_sigma_a_from_reflectance(c, bn);
        } else if (m->hair.eumelanin_tex >= 0 || m->hair.pheomelanin_tex >= 0) {
            f32 ce = (m->hair.eumelanin_tex >= 0 && tex_store)
                     ? f32_max(0.0f, pbrt_tex_eval_float(tex_store, m->hair.eumelanin_tex, &ctx))
                     : 0.0f;
            f32 cp = (m->hair.pheomelanin_tex >= 0 && tex_store)
                     ? f32_max(0.0f, pbrt_tex_eval_float(tex_store, m->hair.pheomelanin_tex, &ctx))
                     : 0.0f;
            sig_a = pbrt_hair_sigma_a_from_concentration(ce, cp, swl);
        } else {
            /* Pre-baked default brown-ish hair (ce = 1.3, cp = 0.0) matching pbrt-v4 */
            ensure_default_hair_baked();
            sig_a = pbrt_sigmoid_poly_sample(g_default_hair_poly, swl) * g_default_hair_scale;
        }

        f32 h = -1.0f + 2.0f * si->uv.y;
        bxdf = pbrt_bxdf_hair(h, eta, sig_a, bm, bn, alpha);
        break;
    }

    case PBRT_MAT_MEASURED: {
        if (!m->measured.data) return false;
        bxdf = pbrt_bxdf_measured(m->measured.data, swl);
        break;
    }

    case PBRT_MAT_SUBSURFACE: {
        TrowbridgeReitz tr = m->subsurface.baked_tr_valid
                             ? m->subsurface.baked_tr
                             : eval_tr(tex_store, &ctx,
                                       m->subsurface.uroughness_tex,
                                       m->subsurface.vroughness_tex,
                                       m->subsurface.remap_roughness);
        bxdf = pbrt_bxdf_dielectric(m->subsurface.eta, tr);

        if (out_bssrdf) {
            bool ok_sss = pbrt_material_get_bssrdf(store, tex_store, resolved_id, si, swl, out_bssrdf);
            if (out_has_bssrdf) *out_has_bssrdf = ok_sss;
        } else if (out_has_bssrdf) {
            *out_has_bssrdf = true;
        }
        break;
    }

    default:
        return false;
    }

    if (out_bsdf) {
        *out_bsdf = pbrt_bsdf_from_si(si, bxdf);
    }
    return true;
}

bool pbrt_material_is_transparent(const PbrtMaterialStore *store, i32 mat_id) {
    const PbrtMaterial *m = pbrt_mat_store_get(store, mat_id);
    return (!m || m->kind == PBRT_MAT_NONE);
}

bool pbrt_material_has_subsurface(const PbrtMaterialStore *store, i32 mat_id) {
    const PbrtMaterial *m = pbrt_mat_store_get(store, mat_id);
    return m ? m->has_subsurface : false;
}

SampledSpectrum pbrt_material_eval_albedo(const PbrtMaterialStore *store,
                                          const PbrtTextureStore *tex_store,
                                          i32 mat_id,
                                          const SurfaceInteraction *si,
                                          const SampledWavelengths *swl) {
    if (!store || !si || !swl) return spec_zero();

    i32 resolved_id = pbrt_material_resolve_mix(store, tex_store, mat_id, si, -1.0f);
    const PbrtMaterial *m = pbrt_mat_store_get(store, resolved_id);
    if (!m || m->kind == PBRT_MAT_NONE || m->kind == PBRT_MAT_MIX)
        return spec_zero();

    /* Fast exact analytical path for Diffuse & DiffuseTransmission */
    if (m->kind == PBRT_MAT_DIFFUSE) {
        PbrtTexEvalCtx ctx = pbrt_tex_ctx_from_si(si);
        SampledSpectrum r = (m->diffuse.reflectance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->diffuse.reflectance_tex, &ctx, swl)
                            : spec_splat(0.5f);
        return spec_clamp(r, 0.0f, 1.0f);
    }
    if (m->kind == PBRT_MAT_DIFFUSE_TRANSMISSION) {
        PbrtTexEvalCtx ctx = pbrt_tex_ctx_from_si(si);
        f32 sc = f32_max(0.0f, m->diffuse_trans.scale);
        SampledSpectrum r = (m->diffuse_trans.reflectance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->diffuse_trans.reflectance_tex, &ctx, swl)
                            : spec_splat(0.25f);
        SampledSpectrum t = (m->diffuse_trans.transmittance_tex >= 0 && tex_store)
                            ? pbrt_tex_eval_spectrum(tex_store, m->diffuse_trans.transmittance_tex, &ctx, swl)
                            : spec_splat(0.25f);
        return spec_clamp(r * sc, 0.0f, 1.0f) + spec_clamp(t * sc, 0.0f, 1.0f);
    }

    /* Exact pbrt-v4 16-sample BSDF::rho estimator (operates on local copies, never mutates si/swl) */
    static const f32 uc_rho[16] = {
        0.75741637f, 0.37870818f, 0.7083487f,  0.18935409f,
        0.9149363f,  0.35417435f, 0.5990858f,  0.09467703f,
        0.8578725f,  0.45746812f, 0.686759f,   0.17708716f,
        0.9674518f,  0.2995429f,  0.5083201f,  0.047338516f
    };
    static const Vec2f u_rho[16] = {
        { 0.855985f, 0.570367f }, { 0.381823f, 0.851844f },
        { 0.285328f, 0.764262f }, { 0.733380f, 0.114073f },
        { 0.542663f, 0.344465f }, { 0.127274f, 0.414848f },
        { 0.964700f, 0.947162f }, { 0.594089f, 0.643463f },
        { 0.095109f, 0.170369f }, { 0.825444f, 0.263359f },
        { 0.429467f, 0.454469f }, { 0.244460f, 0.816459f },
        { 0.756135f, 0.731258f }, { 0.516165f, 0.152852f },
        { 0.180888f, 0.214174f }, { 0.898579f, 0.503897f }
    };

    SurfaceInteraction local_si = *si;
    SampledWavelengths local_swl = *swl;
    PbrtBSDF bsdf;
    if (!pbrt_material_eval_bsdf(store, tex_store, resolved_id, &local_si, &local_swl,
                                 true, -1.0f, &bsdf, nullptr, nullptr)) {
        return spec_zero();
    }

    Vec3f wo_eval = (v3_len_sq(local_si.wo) > 1e-12f) ? local_si.wo : bsdf.shading_frame.z;
    return pbrt_bsdf_rho(&bsdf, wo_eval, uc_rho, u_rho, 16);
}
