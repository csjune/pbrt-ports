/*
 * geo/media.c — Participating Media, 3D DDA MajorantGrid, Ratio/Delta Tracking (#535 safe),
 * and PbrtSpecParam Implementation.
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "geo/media.h"
#include "data/tables.h"

/* ============================================================================
 * 1. PbrtSpecParam Implementation
 * ============================================================================ */

PBRT_INLINE const RGBColorSpace *sp_cs(const PbrtSpecParam *sp) {
    return (sp && sp->cs) ? sp->cs : pbrt_colorspace_get(PBRT_CS_SRGB);
}

PBRT_INLINE Float rgb_sigmoid_poly_max(RGBSigmoidPoly p) {
    Float r = cf_max(pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MIN),
                    pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MAX));
    if (p.c0 != PBRT_F(0.0)) {
        Float lam = -p.c1 / (PBRT_F(2.0) * p.c0);
        if (lam >= PBRT_LAMBDA_MIN && lam <= PBRT_LAMBDA_MAX)
            r = cf_max(r, pbrt_sigmoid_poly_eval(p, lam));
    }
    return r;
}

static Float named_spectrum_max_value(i32 id) {
    Float mx = PBRT_F(0.0);
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float v = pbrt_named_spectrum_eval(id, PBRT_LAMBDA_MIN + (Float)k);
        if (v > mx) mx = v;
    }
    return mx;
}

PbrtSpecParam pbrt_spec_param_const(Float v) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_CONSTANT;
    sp.val = v;
    sp.max_val = cf_max(PBRT_F(0.0), v);
    sp.baked_valid = true;
    return sp;
}

PbrtSpecParam pbrt_spec_param_rgb_albedo(const RGBColorSpace *cs, Vec3f rgb) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_RGB_ALBEDO;
    sp.rgb = rgb;
    sp.cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    pbrt_spec_param_bake(&sp);
    return sp;
}

PbrtSpecParam pbrt_spec_param_rgb_unbounded(const RGBColorSpace *cs, Vec3f rgb) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_RGB_UNBOUNDED;
    sp.rgb = rgb;
    sp.cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    pbrt_spec_param_bake(&sp);
    return sp;
}

PbrtSpecParam pbrt_spec_param_rgb_illuminant(const RGBColorSpace *cs, Vec3f rgb) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_RGB_ILLUMINANT;
    sp.rgb = rgb;
    sp.cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    pbrt_spec_param_bake(&sp);
    return sp;
}

PbrtSpecParam pbrt_spec_param_blackbody(Float temp_k) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_BLACKBODY;
    sp.val = temp_k;
    sp.max_val = (temp_k > PBRT_F(0.0)) ? PBRT_F(1.0) : PBRT_F(0.0);
    sp.baked_valid = true;
    return sp;
}

PbrtSpecParam pbrt_spec_param_named(i32 named_id) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_NAMED;
    sp.named_id = named_id;
    pbrt_spec_param_bake(&sp);
    return sp;
}

PbrtSpecParam pbrt_spec_param_named_str(const char *name) {
    i32 id = pbrt_find_named_spectrum_id(name);
    if (id < 0)
        return pbrt_spec_param_const(PBRT_F(0.0));
    return pbrt_spec_param_named(id);
}

PbrtSpecParam pbrt_spec_param_piecewise(const Float *pairs, i32 n_floats, bool copy_data) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_PIECEWISE_LINEAR;
    sp.n_floats = n_floats;
    if (copy_data && pairs && n_floats > 0) {
        Float *buf = (Float *)sys_alloc((usize)n_floats * sizeof(Float));
        memcpy(buf, pairs, (usize)n_floats * sizeof(Float));
        sp.pairs = buf;
        sp.owns_data = true;
    } else {
        sp.pairs = pairs;
        sp.owns_data = false;
    }
    pbrt_spec_param_bake(&sp);
    return sp;
}

void pbrt_spec_param_bake(PbrtSpecParam *sp) {
    if (!sp) return;
    switch (sp->kind) {
    case PBRT_SP_CONSTANT:
        sp->max_val = cf_max(PBRT_F(0.0), sp->val);
        sp->baked_valid = true;
        break;
    case PBRT_SP_RGB_ALBEDO: {
        const RGBColorSpace *cs = sp_cs(sp);
        sp->cs = cs;
        sp->baked_poly = pbrt_rgb2spec_lookup(cs, sp->rgb);
        sp->baked_scale = PBRT_F(1.0);
        sp->max_val = rgb_sigmoid_poly_max(sp->baked_poly);
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_RGB_UNBOUNDED: {
        const RGBColorSpace *cs = sp_cs(sp);
        sp->cs = cs;
        Vec3f cl = { cf_max(PBRT_F(0.0), sp->rgb.x), cf_max(PBRT_F(0.0), sp->rgb.y), cf_max(PBRT_F(0.0), sp->rgb.z) };
        Float m = v3_max_comp(cl);
        Float sc = PBRT_F(2.0) * m;
        sp->baked_scale = sc;
        if (sc > PBRT_F(0.0)) {
            sp->baked_poly = pbrt_rgb2spec_scaled(cs, cl, sc);
            sp->max_val = sc * rgb_sigmoid_poly_max(sp->baked_poly);
        } else {
            sp->baked_poly = (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), -PBRT_INF };
            sp->max_val = PBRT_F(0.0);
        }
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = sp_cs(sp);
        sp->cs = cs;
        Vec3f cl = { cf_max(PBRT_F(0.0), sp->rgb.x), cf_max(PBRT_F(0.0), sp->rgb.y), cf_max(PBRT_F(0.0), sp->rgb.z) };
        Float m = v3_max_comp(cl);
        Float sc = PBRT_F(2.0) * m;
        sp->baked_scale = sc;
        if (sc > PBRT_F(0.0)) {
            sp->baked_poly = pbrt_rgb2spec_scaled(cs, cl, sc);
            Float ill_max = named_spectrum_max_value(cs->illuminant_id);
            sp->max_val = sc * rgb_sigmoid_poly_max(sp->baked_poly) * ill_max;
        } else {
            sp->baked_poly = (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), -PBRT_INF };
            sp->max_val = PBRT_F(0.0);
        }
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_BLACKBODY:
        sp->max_val = (sp->val > PBRT_F(0.0)) ? PBRT_F(1.0) : PBRT_F(0.0);
        sp->baked_valid = true;
        break;
    case PBRT_SP_NAMED:
        sp->max_val = named_spectrum_max_value(sp->named_id);
        sp->baked_valid = true;
        break;
    case PBRT_SP_PIECEWISE_LINEAR: {
        Float mx = PBRT_F(0.0);
        if (sp->pairs && sp->n_floats >= 2) {
            for (i32 i = 1; i < sp->n_floats; i += 2) {
                if (sp->pairs[i] > mx) mx = sp->pairs[i];
            }
        }
        sp->max_val = mx;
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_DENSE: {
        Float mx = PBRT_F(0.0);
        if (sp->dense) {
            for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
                if (sp->dense[k] > mx) mx = sp->dense[k];
            }
        }
        sp->max_val = mx;
        sp->baked_valid = true;
        break;
    }
    }
}

void pbrt_spec_param_destroy(PbrtSpecParam *sp) {
    if (!sp) return;
    if (sp->owns_data) {
        if (sp->kind == PBRT_SP_PIECEWISE_LINEAR && sp->pairs) {
            sys_free((void *)(uintptr_t)sp->pairs);
            sp->pairs = nullptr;
        }
        if (sp->kind == PBRT_SP_DENSE && sp->dense) {
            sys_free(sp->dense);
            sp->dense = nullptr;
        }
        sp->owns_data = false;
    }
}

Float pbrt_spec_param_eval(const PbrtSpecParam *sp, Float lambda_nm) {
    if (!sp) return PBRT_F(0.0);
    switch (sp->kind) {
    case PBRT_SP_CONSTANT:
        return sp->val;
    case PBRT_SP_RGB_ALBEDO:
        if (sp->baked_valid)
            return pbrt_sigmoid_poly_eval(sp->baked_poly, lambda_nm);
        return pbrt_sigmoid_poly_eval(pbrt_rgb2spec_lookup(sp_cs(sp), sp->rgb), lambda_nm);
    case PBRT_SP_RGB_UNBOUNDED:
        if (sp->baked_valid) {
            if (sp->baked_scale <= PBRT_F(0.0)) return PBRT_F(0.0);
            return sp->baked_scale * pbrt_sigmoid_poly_eval(sp->baked_poly, lambda_nm);
        } else {
            Vec3f cl = { cf_max(PBRT_F(0.0), sp->rgb.x), cf_max(PBRT_F(0.0), sp->rgb.y), cf_max(PBRT_F(0.0), sp->rgb.z) };
            Float sc = PBRT_F(2.0) * v3_max_comp(cl);
            if (sc <= PBRT_F(0.0)) return PBRT_F(0.0);
            return sc * pbrt_sigmoid_poly_eval(pbrt_rgb2spec_scaled(sp_cs(sp), cl, sc), lambda_nm);
        }
    case PBRT_SP_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = sp_cs(sp);
        Float ill = pbrt_illuminant_eval(cs, lambda_nm);
        if (sp->baked_valid) {
            if (sp->baked_scale <= PBRT_F(0.0)) return PBRT_F(0.0);
            return sp->baked_scale * pbrt_sigmoid_poly_eval(sp->baked_poly, lambda_nm) * ill;
        }
        Vec3f cl = { cf_max(PBRT_F(0.0), sp->rgb.x), cf_max(PBRT_F(0.0), sp->rgb.y), cf_max(PBRT_F(0.0), sp->rgb.z) };
        Float sc = PBRT_F(2.0) * v3_max_comp(cl);
        if (sc <= PBRT_F(0.0)) return PBRT_F(0.0);
        return sc * pbrt_sigmoid_poly_eval(pbrt_rgb2spec_scaled(cs, cl, sc), lambda_nm) * ill;
    }
    case PBRT_SP_BLACKBODY:
        return pbrt_blackbody_norm(lambda_nm, sp->val);
    case PBRT_SP_NAMED:
        return pbrt_named_spectrum_eval(sp->named_id, lambda_nm);
    case PBRT_SP_PIECEWISE_LINEAR:
        return pbrt_eval_pairs_clamped(sp->pairs, sp->n_floats, lambda_nm);
    case PBRT_SP_DENSE: {
        if (!sp->dense) return PBRT_F(0.0);
        i32 idx = pbrt_spectral_index(lambda_nm);
        if (idx < 0 || idx >= PBRT_N_CIE_SAMPLES) return PBRT_F(0.0);
        return sp->dense[idx];
    }
    }
    return PBRT_F(0.0);
}

SampledSpectrum pbrt_spec_param_sample(const PbrtSpecParam *sp, const SampledWavelengths *swl) {
    if (!sp) return spec_zero();
    switch (sp->kind) {
    case PBRT_SP_CONSTANT:
        return spec_splat(sp->val);
    case PBRT_SP_RGB_ALBEDO:
        if (sp->baked_valid)
            return pbrt_sigmoid_poly_sample(sp->baked_poly, swl);
        return pbrt_rgb_albedo_sample(sp_cs(sp), sp->rgb, swl);
    case PBRT_SP_RGB_UNBOUNDED:
        if (sp->baked_valid) {
            if (sp->baked_scale <= PBRT_F(0.0)) return spec_zero();
            return pbrt_sigmoid_poly_sample(sp->baked_poly, swl) * sp->baked_scale;
        }
        return pbrt_rgb_unbounded_sample(sp_cs(sp), sp->rgb, swl);
    case PBRT_SP_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = sp_cs(sp);
        if (sp->baked_valid) {
            if (sp->baked_scale <= PBRT_F(0.0)) return spec_zero();
            SampledSpectrum u = pbrt_sigmoid_poly_sample(sp->baked_poly, swl) * sp->baked_scale;
            return u * pbrt_illuminant_sample(cs, swl);
        }
        return pbrt_rgb_illuminant_sample(cs, sp->rgb, swl);
    }
    case PBRT_SP_BLACKBODY:
        return pbrt_blackbody_sample(sp->val, true, swl);
    case PBRT_SP_NAMED:
        return pbrt_named_spectrum_sample(sp->named_id, swl);
    case PBRT_SP_PIECEWISE_LINEAR:
        return (SampledSpectrum){
            pbrt_eval_pairs_clamped(sp->pairs, sp->n_floats, swl->lambda[0]),
            pbrt_eval_pairs_clamped(sp->pairs, sp->n_floats, swl->lambda[1]),
            pbrt_eval_pairs_clamped(sp->pairs, sp->n_floats, swl->lambda[2]),
            pbrt_eval_pairs_clamped(sp->pairs, sp->n_floats, swl->lambda[3])
        };
    case PBRT_SP_DENSE:
        return (SampledSpectrum){
            pbrt_spec_param_eval(sp, swl->lambda[0]),
            pbrt_spec_param_eval(sp, swl->lambda[1]),
            pbrt_spec_param_eval(sp, swl->lambda[2]),
            pbrt_spec_param_eval(sp, swl->lambda[3])
        };
    }
    return spec_zero();
}

SampledSpectrum pbrt_spec_param_sample_tabulated(const PbrtSpecParam *sp, const SampledWavelengths *swl) {
    SampledWavelengths bins = {};
    for (i32 i = 0; i < 4; ++i)
        bins.lambda[i] = PBRT_LAMBDA_MIN + (Float)pbrt_spectral_index(swl->lambda[i]);
    SampledSpectrum result = pbrt_spec_param_sample(sp, &bins);
    for (i32 i = 0; i < 4; ++i)
        if (bins.lambda[i] < PBRT_LAMBDA_MIN) result[i] = PBRT_F(0.0);
    return result;
}

Float pbrt_spec_param_max_value(const PbrtSpecParam *sp) {
    if (!sp) return PBRT_F(0.0);
    if (sp->baked_valid) return sp->max_val;
    PbrtSpecParam tmp = *sp;
    tmp.owns_data = false;
    pbrt_spec_param_bake(&tmp);
    return tmp.max_val;
}

Float pbrt_spec_param_to_photometric(const PbrtSpecParam *sp) {
    if (!sp) return PBRT_F(0.0);
    /* Match pbrt-v4 SpectrumToPhotometric: RGBIlluminant integrates illuminant only */
    if (sp->kind == PBRT_SP_RGB_ILLUMINANT) {
        const RGBColorSpace *cs = sp_cs(sp);
        f64 sum = 0.0;
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            Float lam = PBRT_LAMBDA_MIN + (Float)k;
            sum += (f64)pbrt_named_spectrum_eval(cs->illuminant_id, lam) * (f64)g_spec_CIE_Y[k];
        }
        return (Float)sum;
    }
    f64 sum = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float lam = PBRT_LAMBDA_MIN + (Float)k;
        sum += (f64)pbrt_spec_param_eval(sp, lam) * (f64)g_spec_CIE_Y[k];
    }
    return (Float)sum;
}

Vec3f pbrt_spec_param_to_xyz(const PbrtSpecParam *sp) {
    if (!sp) return vec3(PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0));
    f64 sx = 0.0, sy = 0.0, sz = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        Float lam = PBRT_LAMBDA_MIN + (Float)k;
        f64 v = (f64)pbrt_spec_param_eval(sp, lam);
        sx += v * (f64)g_spec_CIE_X[k];
        sy += v * (f64)g_spec_CIE_Y[k];
        sz += v * (f64)g_spec_CIE_Z[k];
    }
    f64 inv = 1.0 / (f64)PBRT_CIE_Y_INTEGRAL;
    return vec3((Float)(sx * inv), (Float)(sy * inv), (Float)(sz * inv));
}

/* ============================================================================
 * 2. MajorantGrid & Safe 3D DDA MajorantIterator
 * ============================================================================ */

void pbrt_majorant_grid_init(PbrtMajorantGrid *g, Bounds3f bounds, i32 rx, i32 ry, i32 rz) {
    g->bounds = bounds;
    g->res[0] = rx > 0 ? rx : 1;
    g->res[1] = ry > 0 ? ry : 1;
    g->res[2] = rz > 0 ? rz : 1;
    usize n = (usize)g->res[0] * (usize)g->res[1] * (usize)g->res[2];
    g->voxels = (Float *)sys_alloc_zero(n * sizeof(Float));
}

void pbrt_majorant_grid_destroy(PbrtMajorantGrid *g) {
    if (!g) return;
    sys_free(g->voxels);
    g->voxels = nullptr;
    g->res[0] = g->res[1] = g->res[2] = 0;
}

bool pbrt_bounds_intersect_t(Bounds3f b, Vec3f ro, Vec3f rd, Float ray_tmax,
                             Float *out_t0, Float *out_t1) {
    if (!cf_isfinite(ro.x) || !cf_isfinite(ro.y) || !cf_isfinite(ro.z) ||
        !cf_isfinite(rd.x) || !cf_isfinite(rd.y) || !cf_isfinite(rd.z) ||
        !(ray_tmax > PBRT_F(0.0)) ||
        !(b.pmin.x <= b.pmax.x && b.pmin.y <= b.pmax.y && b.pmin.z <= b.pmax.z) ||
        (rd.x == PBRT_F(0.0) && rd.y == PBRT_F(0.0) && rd.z == PBRT_F(0.0))) {
        return false;
    }

    const Float p0[3] = { b.pmin.x, b.pmin.y, b.pmin.z };
    const Float p1[3] = { b.pmax.x, b.pmax.y, b.pmax.z };
    const Float o[3]  = { ro.x, ro.y, ro.z };
    const Float d[3]  = { rd.x, rd.y, rd.z };

    Float t0 = PBRT_F(0.0);
    Float t1 = ray_tmax;
    for (i32 a = 0; a < 3; ++a) {
        if (d[a] == PBRT_F(0.0)) {
            if (o[a] < p0[a] || o[a] > p1[a])
                return false;
            continue;
        }
        Float inv_d = PBRT_F(1.0) / d[a];
        Float t_near = (p0[a] - o[a]) * inv_d;
        Float t_far  = (p1[a] - o[a]) * inv_d;
        if (cf_isnan(t_near) || cf_isnan(t_far))
            return false;
        if (t_near > t_far) {
            Float tmp = t_near;
            t_near = t_far;
            t_far = tmp;
        }
        /* Conservative slab bound matching pbrt-v4 Bounds3::IntersectP */
        t_far *= PBRT_F(1.0) + PBRT_F(2.0) * pbrt_gamma(3);
        t0 = t_near > t0 ? t_near : t0;
        t1 = t_far  < t1 ? t_far  : t1;
        if (t0 > t1)
            return false;
    }
    if (!(t0 < t1) || !cf_isfinite(t0))
        return false;
    if (out_t0) *out_t0 = t0;
    if (out_t1) *out_t1 = t1;
    return true;
}

void pbrt_homo_maj_iter_init(PbrtRayMajIter *it, Float t_min, Float t_max,
                             SampledSpectrum sigma_maj) {
    memset(it, 0, sizeof(*it));
    it->is_dda = false;
    it->called = !(t_min < t_max);
    it->t_min = t_min;
    it->t_max = t_max;
    it->sigma_t = sigma_maj;
}

void pbrt_dda_maj_iter_init(PbrtRayMajIter *it, Ray ray, Float t_min, Float t_max,
                            const PbrtMajorantGrid *grid, SampledSpectrum sigma_t) {
    memset(it, 0, sizeof(*it));
    it->is_dda = true;
    it->t_min = t_min;
    it->t_max = t_max;
    it->grid = grid;
    it->sigma_t = sigma_t;

    if (!grid || !grid->voxels || !(t_min < t_max)) {
        it->t_min = PBRT_INF;
        it->t_max = -PBRT_INF;
        return;
    }

    Vec3f diag = bounds3f_diagonal(grid->bounds);
    if (!(diag.x > PBRT_F(0.0) && diag.y > PBRT_F(0.0) && diag.z > PBRT_F(0.0))) {
        it->t_min = PBRT_INF;
        it->t_max = -PBRT_INF;
        return;
    }

    Vec3f go = bounds3f_offset(grid->bounds, ray.o);
    Vec3f gd = { ray.d.x / diag.x, ray.d.y / diag.y, ray.d.z / diag.z };
    Vec3f gi = { cf_fma(t_min, gd.x, go.x), cf_fma(t_min, gd.y, go.y), cf_fma(t_min, gd.z, go.z) };

    const Float gi_a[3] = { gi.x, gi.y, gi.z };
    Float gd_a[3] = { gd.x, gd.y, gd.z };

    for (i32 axis = 0; axis < 3; ++axis) {
        i32 res = grid->res[axis];
        Float vpos = cf_floor(gi_a[axis] * (Float)res);
        i32 vidx = cf_isnan(vpos) ? 0 : i32_clamp((i32)vpos, 0, res - 1);
        it->voxel[axis] = vidx;

        if (gd_a[axis] == -PBRT_F(0.0))
            gd_a[axis] = PBRT_F(0.0);

        if (gd_a[axis] == PBRT_F(0.0)) {
            it->delta_t[axis] = PBRT_INF;
            it->next_crossing_t[axis] = PBRT_INF;
            it->step[axis] = 1;
            it->voxel_limit[axis] = res;
        } else if (gd_a[axis] > PBRT_F(0.0)) {
            it->delta_t[axis] = PBRT_F(1.0) / (gd_a[axis] * (Float)res);
            Float next_voxel_pos = (Float)(vidx + 1) / (Float)res;
            it->next_crossing_t[axis] = t_min + (next_voxel_pos - gi_a[axis]) / gd_a[axis];
            it->step[axis] = 1;
            it->voxel_limit[axis] = res;
        } else {
            it->delta_t[axis] = PBRT_F(1.0) / (-gd_a[axis] * (Float)res);
            Float next_voxel_pos = (Float)vidx / (Float)res;
            it->next_crossing_t[axis] = t_min + (next_voxel_pos - gi_a[axis]) / gd_a[axis];
            it->step[axis] = -1;
            it->voxel_limit[axis] = -1;
        }
    }
}

bool pbrt_ray_maj_next(PbrtRayMajIter *it, PbrtRayMajSeg *out_seg) {
    if (!it || !out_seg) return false;
    if (!it->is_dda) {
        if (it->called || !(it->t_min < it->t_max))
            return false;
        it->called = true;
        out_seg->t_min = it->t_min;
        out_seg->t_max = it->t_max;
        out_seg->sigma_maj = it->sigma_t;
        return true;
    }

    if (!(it->t_min < it->t_max))
        return false;

    /* Exact pbrt-v4 Amanatides-Woo DDA axis selection */
    i32 bits = ((it->next_crossing_t[0] < it->next_crossing_t[1]) << 2) +
               ((it->next_crossing_t[0] < it->next_crossing_t[2]) << 1) +
               ((it->next_crossing_t[1] < it->next_crossing_t[2]));
    static const i32 cmp_to_axis[8] = { 2, 1, 2, 1, 2, 2, 0, 0 };
    i32 step_axis = cmp_to_axis[bits];
    Float t_voxel_exit = cf_min(it->t_max, it->next_crossing_t[step_axis]);

    Float max_d = pbrt_majorant_grid_lookup(it->grid, it->voxel[0], it->voxel[1], it->voxel[2]);
    out_seg->t_min = it->t_min;
    out_seg->t_max = t_voxel_exit;
    out_seg->sigma_maj = it->sigma_t * spec_splat(max_d);

    it->t_min = t_voxel_exit;
    if (it->next_crossing_t[step_axis] > it->t_max)
        it->t_min = it->t_max;
    it->voxel[step_axis] += it->step[step_axis];
    if (it->voxel[step_axis] == it->voxel_limit[step_axis])
        it->t_min = it->t_max;
    it->next_crossing_t[step_axis] += it->delta_t[step_axis];
    return true;
}

/* ============================================================================
 * 3. SampledGrid Trilinear Lookups & MaxValue (Exact pbrt-v4)
 * ============================================================================ */

PBRT_INLINE Float grid_f32_at(const Float *vals, i32 nx, i32 ny, i32 nz, i32 x, i32 y, i32 z) {
    if (!vals || x < 0 || x >= nx || y < 0 || y >= ny || z < 0 || z >= nz)
        return PBRT_F(0.0);
    return vals[((usize)z * (usize)ny + (usize)y) * (usize)nx + (usize)x];
}

static Float grid_f32_lookup(const Float *vals, i32 nx, i32 ny, i32 nz, Vec3f p) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return PBRT_F(0.0);
    Float sx = cf_fma(p.x, (Float)nx, -PBRT_F(0.5));
    Float sy = cf_fma(p.y, (Float)ny, -PBRT_F(0.5));
    Float sz = cf_fma(p.z, (Float)nz, -PBRT_F(0.5));
    Float fx = cf_floor(sx), fy = cf_floor(sy), fz = cf_floor(sz);
    if (cf_isnan(fx) || cf_isnan(fy) || cf_isnan(fz))
        return PBRT_F(0.0);
    Float dx = sx - fx, dy = sy - fy, dz = sz - fz;
    i32 ix = (i32)cf_clamp(fx, -PBRT_F(2.0), (Float)nx + PBRT_F(1.0));
    i32 iy = (i32)cf_clamp(fy, -PBRT_F(2.0), (Float)ny + PBRT_F(1.0));
    i32 iz = (i32)cf_clamp(fz, -PBRT_F(2.0), (Float)nz + PBRT_F(1.0));

    /* Fast interior path */
    if ((u32)ix < (u32)(nx - 1) && (u32)iy < (u32)(ny - 1) && (u32)iz < (u32)(nz - 1)) {
        usize stride_z = (usize)nx * (usize)ny;
        usize base = (usize)iz * stride_z + (usize)iy * (usize)nx + (usize)ix;
        Float v000 = vals[base];
        Float v100 = vals[base + 1];
        Float v010 = vals[base + (usize)nx];
        Float v110 = vals[base + (usize)nx + 1];
        Float v001 = vals[base + stride_z];
        Float v101 = vals[base + stride_z + 1];
        Float v011 = vals[base + stride_z + (usize)nx];
        Float v111 = vals[base + stride_z + (usize)nx + 1];
        Float d00 = cf_lerp(dx, v000, v100);
        Float d10 = cf_lerp(dx, v010, v110);
        Float d01 = cf_lerp(dx, v001, v101);
        Float d11 = cf_lerp(dx, v011, v111);
        return cf_lerp(dz, cf_lerp(dy, d00, d10), cf_lerp(dy, d01, d11));
    }

    Float d00 = cf_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy, iz),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy, iz));
    Float d10 = cf_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy + 1, iz),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy + 1, iz));
    Float d01 = cf_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy, iz + 1),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy, iz + 1));
    Float d11 = cf_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy + 1, iz + 1),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy + 1, iz + 1));
    return cf_lerp(dz, cf_lerp(dy, d00, d10), cf_lerp(dy, d01, d11));
}

static Float grid_f32_max_value(const Float *vals, i32 nx, i32 ny, i32 nz, Bounds3f vb) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return PBRT_F(0.0);
    i32 x0 = i32_max((i32)cf_floor(vb.pmin.x * (Float)nx - PBRT_F(0.5)), 0);
    i32 y0 = i32_max((i32)cf_floor(vb.pmin.y * (Float)ny - PBRT_F(0.5)), 0);
    i32 z0 = i32_max((i32)cf_floor(vb.pmin.z * (Float)nz - PBRT_F(0.5)), 0);
    i32 x1 = i32_min((i32)cf_floor(vb.pmax.x * (Float)nx - PBRT_F(0.5)) + 1, nx - 1);
    i32 y1 = i32_min((i32)cf_floor(vb.pmax.y * (Float)ny - PBRT_F(0.5)) + 1, ny - 1);
    i32 z1 = i32_min((i32)cf_floor(vb.pmax.z * (Float)nz - PBRT_F(0.5)) + 1, nz - 1);

    Float mx = PBRT_F(0.0);
    for (i32 z = z0; z <= z1; ++z)
        for (i32 y = y0; y <= y1; ++y)
            for (i32 x = x0; x <= x1; ++x) {
                Float v = grid_f32_at(vals, nx, ny, nz, x, y, z);
                if (v > mx) mx = v;
            }
    return mx;
}

PBRT_INLINE SampledSpectrum baked_voxel_sample(const PbrtBakedRGBVoxel *v,
                                               const SampledWavelengths *swl) {
    if (v->scale <= PBRT_F(0.0)) return spec_zero();
    Float sc = v->scale;
    RGBSigmoidPoly p = v->poly;
    return (SampledSpectrum){
        sc * pbrt_sigmoid_poly_eval(p, swl->lambda[0]),
        sc * pbrt_sigmoid_poly_eval(p, swl->lambda[1]),
        sc * pbrt_sigmoid_poly_eval(p, swl->lambda[2]),
        sc * pbrt_sigmoid_poly_eval(p, swl->lambda[3])
    };
}

PBRT_INLINE SampledSpectrum grid_rgb_at(const PbrtBakedRGBVoxel *vals, i32 nx, i32 ny, i32 nz,
                                        i32 x, i32 y, i32 z, const SampledWavelengths *swl) {
    if (!vals || x < 0 || x >= nx || y < 0 || y >= ny || z < 0 || z >= nz)
        return spec_zero();
    return baked_voxel_sample(&vals[((usize)z * (usize)ny + (usize)y) * (usize)nx + (usize)x], swl);
}

static SampledSpectrum grid_rgb_lookup(const PbrtBakedRGBVoxel *vals, i32 nx, i32 ny, i32 nz,
                                       Vec3f p, const SampledWavelengths *swl) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return spec_zero();
    Float sx = cf_fma(p.x, (Float)nx, -PBRT_F(0.5));
    Float sy = cf_fma(p.y, (Float)ny, -PBRT_F(0.5));
    Float sz = cf_fma(p.z, (Float)nz, -PBRT_F(0.5));
    Float fx = cf_floor(sx), fy = cf_floor(sy), fz = cf_floor(sz);
    if (cf_isnan(fx) || cf_isnan(fy) || cf_isnan(fz))
        return spec_zero();
    Float dx = sx - fx, dy = sy - fy, dz = sz - fz;
    i32 ix = (i32)cf_clamp(fx, -PBRT_F(2.0), (Float)nx + PBRT_F(1.0));
    i32 iy = (i32)cf_clamp(fy, -PBRT_F(2.0), (Float)ny + PBRT_F(1.0));
    i32 iz = (i32)cf_clamp(fz, -PBRT_F(2.0), (Float)nz + PBRT_F(1.0));

    SampledSpectrum d00 = spec_lerp(dx, grid_rgb_at(vals, nx, ny, nz, ix, iy, iz, swl),
                                        grid_rgb_at(vals, nx, ny, nz, ix + 1, iy, iz, swl));
    SampledSpectrum d10 = spec_lerp(dx, grid_rgb_at(vals, nx, ny, nz, ix, iy + 1, iz, swl),
                                        grid_rgb_at(vals, nx, ny, nz, ix + 1, iy + 1, iz, swl));
    SampledSpectrum d01 = spec_lerp(dx, grid_rgb_at(vals, nx, ny, nz, ix, iy, iz + 1, swl),
                                        grid_rgb_at(vals, nx, ny, nz, ix + 1, iy, iz + 1, swl));
    SampledSpectrum d11 = spec_lerp(dx, grid_rgb_at(vals, nx, ny, nz, ix, iy + 1, iz + 1, swl),
                                        grid_rgb_at(vals, nx, ny, nz, ix + 1, iy + 1, iz + 1, swl));
    return spec_lerp(dz, spec_lerp(dy, d00, d10), spec_lerp(dy, d01, d11));
}

static Float grid_rgb_max_value(const PbrtBakedRGBVoxel *vals, i32 nx, i32 ny, i32 nz, Bounds3f vb) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return PBRT_F(0.0);
    i32 x0 = i32_max((i32)cf_floor(vb.pmin.x * (Float)nx - PBRT_F(0.5)), 0);
    i32 y0 = i32_max((i32)cf_floor(vb.pmin.y * (Float)ny - PBRT_F(0.5)), 0);
    i32 z0 = i32_max((i32)cf_floor(vb.pmin.z * (Float)nz - PBRT_F(0.5)), 0);
    i32 x1 = i32_min((i32)cf_floor(vb.pmax.x * (Float)nx - PBRT_F(0.5)) + 1, nx - 1);
    i32 y1 = i32_min((i32)cf_floor(vb.pmax.y * (Float)ny - PBRT_F(0.5)) + 1, ny - 1);
    i32 z1 = i32_min((i32)cf_floor(vb.pmax.z * (Float)nz - PBRT_F(0.5)) + 1, nz - 1);

    Float mx = PBRT_F(0.0);
    for (i32 z = z0; z <= z1; ++z)
        for (i32 y = y0; y <= y1; ++y)
            for (i32 x = x0; x <= x1; ++x) {
                const PbrtBakedRGBVoxel *v =
                    &vals[((usize)z * (usize)ny + (usize)y) * (usize)nx + (usize)x];
                if (v->scale > PBRT_F(0.0)) {
                    Float mv = v->scale * rgb_sigmoid_poly_max(v->poly);
                    if (mv > mx) mx = mv;
                }
            }
    return mx;
}

static PbrtBakedRGBVoxel *bake_rgb_grid(const RGBColorSpace *cs, const Vec3f *src, usize n) {
    if (!src || n == 0) return nullptr;
    PbrtBakedRGBVoxel *dst = (PbrtBakedRGBVoxel *)sys_alloc(n * sizeof(PbrtBakedRGBVoxel));
    for (usize i = 0; i < n; ++i) {
        Vec3f cl = { cf_max(PBRT_F(0.0), src[i].x), cf_max(PBRT_F(0.0), src[i].y), cf_max(PBRT_F(0.0), src[i].z) };
        Float m = v3_max_comp(cl);
        Float sc = PBRT_F(2.0) * m;
        dst[i].scale = sc;
        if (sc > PBRT_F(0.0)) {
            dst[i].poly = pbrt_rgb2spec_scaled(cs, cl, sc);
        } else {
            dst[i].poly = (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), -PBRT_INF };
        }
    }
    return dst;
}

/* ============================================================================
 * 4. Measured Subsurface Scattering Presets (47 pbrt-v4 Presets)
 * ============================================================================ */

typedef struct MeasuredSSPreset {
    const char *name;
    Vec3f       sigma_prime_s;
    Vec3f       sigma_a;
} MeasuredSSPreset;

static const MeasuredSSPreset g_medium_presets[] = {
    { "Apple", {PBRT_F(2.29), PBRT_F(2.39), PBRT_F(1.97)}, {PBRT_F(0.0030), PBRT_F(0.0034), PBRT_F(0.046)} },
    { "Chicken1", {PBRT_F(0.15), PBRT_F(0.21), PBRT_F(0.38)}, {PBRT_F(0.015), PBRT_F(0.077), PBRT_F(0.19)} },
    { "Chicken2", {PBRT_F(0.19), PBRT_F(0.25), PBRT_F(0.32)}, {PBRT_F(0.018), PBRT_F(0.088), PBRT_F(0.20)} },
    { "Cream", {PBRT_F(7.38), PBRT_F(5.47), PBRT_F(3.15)}, {PBRT_F(0.0002), PBRT_F(0.0028), PBRT_F(0.0163)} },
    { "Ketchup", {PBRT_F(0.18), PBRT_F(0.07), PBRT_F(0.03)}, {PBRT_F(0.061), PBRT_F(0.97), PBRT_F(1.45)} },
    { "Marble", {PBRT_F(2.19), PBRT_F(2.62), PBRT_F(3.00)}, {PBRT_F(0.0021), PBRT_F(0.0041), PBRT_F(0.0071)} },
    { "Potato", {PBRT_F(0.68), PBRT_F(0.70), PBRT_F(0.55)}, {PBRT_F(0.0024), PBRT_F(0.0090), PBRT_F(0.12)} },
    { "Skimmilk", {PBRT_F(0.70), PBRT_F(1.22), PBRT_F(1.90)}, {PBRT_F(0.0014), PBRT_F(0.0025), PBRT_F(0.0142)} },
    { "Skin1", {PBRT_F(0.74), PBRT_F(0.88), PBRT_F(1.01)}, {PBRT_F(0.032), PBRT_F(0.17), PBRT_F(0.48)} },
    { "Skin2", {PBRT_F(1.09), PBRT_F(1.59), PBRT_F(1.79)}, {PBRT_F(0.013), PBRT_F(0.070), PBRT_F(0.145)} },
    { "Spectralon", {PBRT_F(11.6), PBRT_F(20.4), PBRT_F(14.9)}, {PBRT_F(0.00), PBRT_F(0.00), PBRT_F(0.00)} },
    { "Wholemilk", {PBRT_F(2.55), PBRT_F(3.21), PBRT_F(3.77)}, {PBRT_F(0.0011), PBRT_F(0.0024), PBRT_F(0.014)} },
    { "Lowfat Milk", {PBRT_F(0.89187), PBRT_F(1.5136), PBRT_F(2.532)}, {PBRT_F(0.002875), PBRT_F(0.00575), PBRT_F(0.0115)} },
    { "Reduced Milk", {PBRT_F(2.4858), PBRT_F(3.1669), PBRT_F(4.5214)}, {PBRT_F(0.0025556), PBRT_F(0.0051111), PBRT_F(0.012778)} },
    { "Regular Milk", {PBRT_F(4.5513), PBRT_F(5.8294), PBRT_F(7.136)}, {PBRT_F(0.0015333), PBRT_F(0.0046), PBRT_F(0.019933)} },
    { "Espresso", {PBRT_F(0.72378), PBRT_F(0.84557), PBRT_F(1.0247)}, {PBRT_F(4.7984), PBRT_F(6.5751), PBRT_F(8.8493)} },
    { "Mint Mocha Coffee", {PBRT_F(0.31602), PBRT_F(0.38538), PBRT_F(0.48131)}, {PBRT_F(3.772), PBRT_F(5.8228), PBRT_F(7.82)} },
    { "Lowfat Soy Milk", {PBRT_F(0.30576), PBRT_F(0.34233), PBRT_F(0.61664)}, {PBRT_F(0.0014375), PBRT_F(0.0071875), PBRT_F(0.035937)} },
    { "Regular Soy Milk", {PBRT_F(0.59223), PBRT_F(0.73866), PBRT_F(1.4693)}, {PBRT_F(0.0019167), PBRT_F(0.0095833), PBRT_F(0.065167)} },
    { "Lowfat Chocolate Milk", {PBRT_F(0.64925), PBRT_F(0.83916), PBRT_F(1.1057)}, {PBRT_F(0.0115), PBRT_F(0.0368), PBRT_F(0.1564)} },
    { "Regular Chocolate Milk", {PBRT_F(1.4585), PBRT_F(2.1289), PBRT_F(2.9527)}, {PBRT_F(0.010063), PBRT_F(0.043125), PBRT_F(0.14375)} },
    { "Coke", {PBRT_F(8.9053e-05), PBRT_F(8.372e-05), PBRT_F(0.0)}, {PBRT_F(0.10014), PBRT_F(0.16503), PBRT_F(0.2468)} },
    { "Pepsi", {PBRT_F(6.1697e-05), PBRT_F(4.2564e-05), PBRT_F(0.0)}, {PBRT_F(0.091641), PBRT_F(0.14158), PBRT_F(0.20729)} },
    { "Sprite", {PBRT_F(6.0306e-06), PBRT_F(6.4139e-06), PBRT_F(6.5504e-06)}, {PBRT_F(0.001886), PBRT_F(0.0018308), PBRT_F(0.0020025)} },
    { "Gatorade", {PBRT_F(0.0024574), PBRT_F(0.003007), PBRT_F(0.0037325)}, {PBRT_F(0.024794), PBRT_F(0.019289), PBRT_F(0.008878)} },
    { "Chardonnay", {PBRT_F(1.7982e-05), PBRT_F(1.3758e-05), PBRT_F(1.2023e-05)}, {PBRT_F(0.010782), PBRT_F(0.011855), PBRT_F(0.023997)} },
    { "White Zinfandel", {PBRT_F(1.7501e-05), PBRT_F(1.9069e-05), PBRT_F(1.288e-05)}, {PBRT_F(0.012072), PBRT_F(0.016184), PBRT_F(0.019843)} },
    { "Merlot", {PBRT_F(2.1129e-05), PBRT_F(0.0), PBRT_F(0.0)}, {PBRT_F(0.11632), PBRT_F(0.25191), PBRT_F(0.29434)} },
    { "Budweiser Beer", {PBRT_F(2.4356e-05), PBRT_F(2.4079e-05), PBRT_F(1.0564e-05)}, {PBRT_F(0.011492), PBRT_F(0.024911), PBRT_F(0.057786)} },
    { "Coors Light Beer", {PBRT_F(5.0922e-05), PBRT_F(4.301e-05), PBRT_F(0.0)}, {PBRT_F(0.006164), PBRT_F(0.013984), PBRT_F(0.034983)} },
    { "Clorox", {PBRT_F(0.0024035), PBRT_F(0.0031373), PBRT_F(0.003991)}, {PBRT_F(0.0033542), PBRT_F(0.014892), PBRT_F(0.026297)} },
    { "Apple Juice", {PBRT_F(0.00013612), PBRT_F(0.00015836), PBRT_F(0.000227)}, {PBRT_F(0.012957), PBRT_F(0.023741), PBRT_F(0.052184)} },
    { "Cranberry Juice", {PBRT_F(0.00010402), PBRT_F(0.00011646), PBRT_F(7.8139e-05)}, {PBRT_F(0.039437), PBRT_F(0.094223), PBRT_F(0.12426)} },
    { "Grape Juice", {PBRT_F(5.382e-05), PBRT_F(0.0), PBRT_F(0.0)}, {PBRT_F(0.10404), PBRT_F(0.23958), PBRT_F(0.29325)} },
    { "Ruby Grapefruit Juice", {PBRT_F(0.011002), PBRT_F(0.010927), PBRT_F(0.011036)}, {PBRT_F(0.085867), PBRT_F(0.18314), PBRT_F(0.25262)} },
    { "White Grapefruit Juice", {PBRT_F(0.22826), PBRT_F(0.23998), PBRT_F(0.32748)}, {PBRT_F(0.0138), PBRT_F(0.018831), PBRT_F(0.056781)} },
    { "Shampoo", {PBRT_F(0.0007176), PBRT_F(0.0008303), PBRT_F(0.0009016)}, {PBRT_F(0.014107), PBRT_F(0.045693), PBRT_F(0.061717)} },
    { "Strawberry Shampoo", {PBRT_F(0.00015671), PBRT_F(0.00015947), PBRT_F(1.518e-05)}, {PBRT_F(0.01449), PBRT_F(0.05796), PBRT_F(0.075823)} },
    { "Head & Shoulders Shampoo", {PBRT_F(0.023805), PBRT_F(0.028804), PBRT_F(0.034306)}, {PBRT_F(0.084621), PBRT_F(0.15688), PBRT_F(0.20365)} },
    { "Lemon Tea Powder", {PBRT_F(0.040224), PBRT_F(0.045264), PBRT_F(0.051081)}, {PBRT_F(2.4288), PBRT_F(4.5757), PBRT_F(7.2127)} },
    { "Orange Powder", {PBRT_F(0.00015617), PBRT_F(0.00017482), PBRT_F(0.0001762)}, {PBRT_F(0.001449), PBRT_F(0.003441), PBRT_F(0.007863)} },
    { "Pink Lemonade Powder", {PBRT_F(0.00012103), PBRT_F(0.00013073), PBRT_F(0.00012528)}, {PBRT_F(0.001165), PBRT_F(0.002366), PBRT_F(0.003195)} },
    { "Cappuccino Powder", {PBRT_F(1.8436), PBRT_F(2.5851), PBRT_F(2.1662)}, {PBRT_F(35.844), PBRT_F(49.547), PBRT_F(61.084)} },
    { "Salt Powder", {PBRT_F(0.027333), PBRT_F(0.032451), PBRT_F(0.031979)}, {PBRT_F(0.28415), PBRT_F(0.3257), PBRT_F(0.34148)} },
    { "Sugar Powder", {PBRT_F(0.00022272), PBRT_F(0.00025513), PBRT_F(0.000271)}, {PBRT_F(0.012638), PBRT_F(0.031051), PBRT_F(0.050124)} },
    { "Suisse Mocha Powder", {PBRT_F(2.7979), PBRT_F(3.5452), PBRT_F(4.3365)}, {PBRT_F(17.502), PBRT_F(27.004), PBRT_F(35.433)} },
    { "Pacific Ocean Surface Water", {PBRT_F(0.0001764), PBRT_F(0.00032095), PBRT_F(0.00019617)}, {PBRT_F(0.031845), PBRT_F(0.031324), PBRT_F(0.030147)} }
};

bool pbrt_medium_get_scattering_preset(const char *name, PbrtSpecParam *out_sigma_a,
                                       PbrtSpecParam *out_sigma_s) {
    if (!name) return false;
    const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
    for (usize i = 0; i < ARRAY_LEN(g_medium_presets); ++i) {
        if (strcmp(name, g_medium_presets[i].name) == 0) {
            if (out_sigma_a) *out_sigma_a = pbrt_spec_param_rgb_unbounded(srgb, g_medium_presets[i].sigma_a);
            if (out_sigma_s) *out_sigma_s = pbrt_spec_param_rgb_unbounded(srgb, g_medium_presets[i].sigma_prime_s);
            return true;
        }
    }
    return false;
}

/* ============================================================================
 * 5. Medium Constructors & Destructor
 * ============================================================================ */

static bool spec_param_is_achromatic(const PbrtSpecParam *sp, Float *out_val) {
    if (!sp) {
        if (out_val) *out_val = PBRT_F(0.0);
        return true;
    }
    if (sp->kind == PBRT_SP_CONSTANT) {
        if (out_val) *out_val = sp->val;
        return true;
    }
    const Float *values;
    i32 count, stride;
    if (sp->kind == PBRT_SP_PIECEWISE_LINEAR && sp->pairs &&
        sp->n_floats >= 2 && sp->n_floats % 2 == 0) {
        values = sp->pairs + 1;
        count = sp->n_floats / 2;
        stride = 2;
    } else if (sp->kind == PBRT_SP_DENSE && sp->dense) {
        values = sp->dense;
        count = PBRT_N_CIE_SAMPLES;
        stride = 1;
    } else {
        return false;
    }
    if (!cf_isfinite(values[0]) || values[0] < PBRT_F(0.0)) return false;
    for (i32 i = 1; i < count; ++i)
        if (values[i * stride] != values[0]) return false;
    if (out_val) *out_val = values[0];
    return true;
}

static void medium_detect_achromatic(PbrtMedium *m) {
    Float sa_v = PBRT_F(0.0), ss_v = PBRT_F(0.0);
    if (spec_param_is_achromatic(&m->sigma_a, &sa_v) &&
        spec_param_is_achromatic(&m->sigma_s, &ss_v)) {
        m->is_achromatic  = true;
        m->sigma_a_achrom = sa_v;
        m->sigma_s_achrom = ss_v;
    } else {
        m->is_achromatic  = false;
        m->sigma_a_achrom = PBRT_F(0.0);
        m->sigma_s_achrom = PBRT_F(0.0);
    }
}

void pbrt_medium_init_homogeneous(PbrtMedium *m, PbrtSpecParam sigma_a, PbrtSpecParam sigma_s,
                                  Float sigma_scale, PbrtSpecParam Le, Float le_scale, Float g) {
    memset(m, 0, sizeof(*m));
    m->kind = PBRT_MEDIUM_HOMOGENEOUS;
    m->render_from_medium = xf_identity();
    m->sigma_a = sigma_a;
    m->sigma_s = sigma_s;
    m->Le = Le;
    pbrt_spec_param_bake(&m->sigma_a);
    pbrt_spec_param_bake(&m->sigma_s);
    pbrt_spec_param_bake(&m->Le);
    medium_detect_achromatic(m);
    m->sigma_scale = sigma_scale;
    m->le_scale = le_scale;
    m->g = g;
    m->is_emissive = (le_scale > PBRT_F(0.0)) && (pbrt_spec_param_max_value(&m->Le) > PBRT_F(0.0));
}

void pbrt_medium_init_uniform_grid(PbrtMedium *m, Transform render_from_medium, Bounds3f bounds,
                                   PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float sigma_scale,
                                   Float g, i32 nx, i32 ny, i32 nz, const Float *density,
                                   const Float *temperature, Float temp_offset, Float temp_scale,
                                   PbrtSpecParam Le, const Float *le_scale_grid,
                                   i32 le_nx, i32 le_ny, i32 le_nz, Float le_scale,
                                   i32 maj_res) {
    memset(m, 0, sizeof(*m));
    m->kind = PBRT_MEDIUM_UNIFORM_GRID;
    m->render_from_medium = render_from_medium;
    m->bounds = bounds;
    m->sigma_a = sigma_a;
    m->sigma_s = sigma_s;
    m->Le = Le;
    pbrt_spec_param_bake(&m->sigma_a);
    pbrt_spec_param_bake(&m->sigma_s);
    pbrt_spec_param_bake(&m->Le);
    medium_detect_achromatic(m);
    m->sigma_scale = sigma_scale;
    m->le_scale = le_scale;
    m->g = g;
    m->temperature_offset = temp_offset;
    m->temperature_scale = temp_scale;
    m->nx = nx > 0 ? nx : 1;
    m->ny = ny > 0 ? ny : 1;
    m->nz = nz > 0 ? nz : 1;

    usize nvox = (usize)m->nx * (usize)m->ny * (usize)m->nz;
    if (density) {
        m->density_grid = (Float *)sys_alloc(nvox * sizeof(Float));
        memcpy(m->density_grid, density, nvox * sizeof(Float));
    }
    if (temperature) {
        m->temperature_grid = (Float *)sys_alloc(nvox * sizeof(Float));
        memcpy(m->temperature_grid, temperature, nvox * sizeof(Float));
    }
    if (le_scale_grid && le_nx > 0 && le_ny > 0 && le_nz > 0) {
        usize nle = (usize)le_nx * (usize)le_ny * (usize)le_nz;
        m->le_scale_grid = (Float *)sys_alloc(nle * sizeof(Float));
        memcpy(m->le_scale_grid, le_scale_grid, nle * sizeof(Float));
        m->le_nx = le_nx;
        m->le_ny = le_ny;
        m->le_nz = le_nz;
    }

    m->is_emissive = (m->temperature_grid != nullptr) ||
                     ((le_scale > PBRT_F(0.0)) && (pbrt_spec_param_max_value(&m->Le) > PBRT_F(0.0)));

    i32 mr = maj_res > 0 ? maj_res : 16;
    pbrt_majorant_grid_init(&m->majorant_grid, bounds, mr, mr, mr);
    for (i32 z = 0; z < mr; ++z)
        for (i32 y = 0; y < mr; ++y)
            for (i32 x = 0; x < mr; ++x) {
                Bounds3f vb = pbrt_majorant_grid_voxel_bounds(&m->majorant_grid, x, y, z);
                Float mv = grid_f32_max_value(m->density_grid, m->nx, m->ny, m->nz, vb);
                pbrt_majorant_grid_set(&m->majorant_grid, x, y, z, mv);
            }
}

bool pbrt_medium_init_nanovdb(PbrtMedium *m, Transform render_from_medium,
                              CNanoVdbGrid *density_grid, bool owns_density,
                              CNanoVdbGrid *temperature_grid, bool owns_temperature,
                              PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float sigma_scale,
                              Float g, Float le_scale, Float temp_offset, Float temp_scale) {
    memset(m, 0, sizeof(*m));
    if (!density_grid)
        return false;

    m->kind = PBRT_MEDIUM_NANOVDB;
    m->render_from_medium = render_from_medium;
    m->sigma_a = sigma_a;
    m->sigma_s = sigma_s;
    pbrt_spec_param_bake(&m->sigma_a);
    pbrt_spec_param_bake(&m->sigma_s);
    medium_detect_achromatic(m);
    m->sigma_scale = sigma_scale;
    m->le_scale = le_scale;
    m->g = g;
    m->temperature_offset = temp_offset;
    m->temperature_scale = temp_scale;

    m->nvdb_density = density_grid;
    m->owns_nvdb_density = owns_density;
    m->nvdb_temperature = temperature_grid;
    m->owns_nvdb_temperature = owns_temperature;
    m->is_emissive = (temperature_grid != nullptr) && (le_scale > PBRT_F(0.0));

    f32 dmin[3], dmax[3];
    c_nanovdb_world_bounds(density_grid, dmin, dmax);
    Bounds3f d_bounds = { { (Float)dmin[0], (Float)dmin[1], (Float)dmin[2] },
                          { (Float)dmax[0], (Float)dmax[1], (Float)dmax[2] } };
    Bounds3f u_bounds = d_bounds;

    bool expanded = false;
    if (temperature_grid) {
        f32 tmin[3], tmax[3];
        c_nanovdb_world_bounds(temperature_grid, tmin, tmax);
        Bounds3f t_bounds = { { (Float)tmin[0], (Float)tmin[1], (Float)tmin[2] },
                              { (Float)tmax[0], (Float)tmax[1], (Float)tmax[2] } };
        u_bounds = bounds3f_union(d_bounds, t_bounds);
        expanded = (u_bounds.pmin.x != d_bounds.pmin.x || u_bounds.pmin.y != d_bounds.pmin.y ||
                    u_bounds.pmin.z != d_bounds.pmin.z || u_bounds.pmax.x != d_bounds.pmax.x ||
                    u_bounds.pmax.y != d_bounds.pmax.y || u_bounds.pmax.z != d_bounds.pmax.z);
    }

    m->bounds = u_bounds;
    constexpr i32 RES = 64;
    pbrt_majorant_grid_init(&m->majorant_grid, u_bounds, RES, RES, RES);

    if (!expanded) {
#ifdef PBRT_FLOAT_AS_DOUBLE
        usize n_vox = (usize)RES * (usize)RES * (usize)RES;
        f32 *tmp32 = (f32 *)sys_alloc_zero(n_vox * sizeof(f32));
        c_nanovdb_build_majorant(density_grid, RES, RES, RES, tmp32);
        for (usize i = 0; i < n_vox; ++i) m->majorant_grid.voxels[i] = (Float)tmp32[i];
        sys_free(tmp32);
#else
        c_nanovdb_build_majorant(density_grid, RES, RES, RES, m->majorant_grid.voxels);
#endif
    } else {
        /* Build 64^3 majorant over density bounds via c_nanovdb_build_majorant, then conservatively
         * remap onto union bounds so every cell intersecting density_bounds bounds all overlapping cells. */
        usize n_vox = (usize)RES * (usize)RES * (usize)RES;
        f32 *tmp = (f32 *)sys_alloc_zero(n_vox * sizeof(f32));
        c_nanovdb_build_majorant(density_grid, RES, RES, RES, tmp);
        Vec3f d_diag = bounds3f_diagonal(d_bounds);
        bool valid_d = (d_diag.x > PBRT_F(0.0) && d_diag.y > PBRT_F(0.0) && d_diag.z > PBRT_F(0.0));
        for (i32 z = 0; z < RES; ++z) {
            Float wz0 = cf_lerp((Float)z / (Float)RES, u_bounds.pmin.z, u_bounds.pmax.z);
            Float wz1 = cf_lerp((Float)(z + 1) / (Float)RES, u_bounds.pmin.z, u_bounds.pmax.z);
            for (i32 y = 0; y < RES; ++y) {
                Float wy0 = cf_lerp((Float)y / (Float)RES, u_bounds.pmin.y, u_bounds.pmax.y);
                Float wy1 = cf_lerp((Float)(y + 1) / (Float)RES, u_bounds.pmin.y, u_bounds.pmax.y);
                for (i32 x = 0; x < RES; ++x) {
                    Float wx0 = cf_lerp((Float)x / (Float)RES, u_bounds.pmin.x, u_bounds.pmax.x);
                    Float wx1 = cf_lerp((Float)(x + 1) / (Float)RES, u_bounds.pmin.x, u_bounds.pmax.x);
                    if (!valid_d || wx1 < d_bounds.pmin.x || wx0 > d_bounds.pmax.x ||
                        wy1 < d_bounds.pmin.y || wy0 > d_bounds.pmax.y ||
                        wz1 < d_bounds.pmin.z || wz0 > d_bounds.pmax.z) {
                        continue;
                    }
                    i32 tx0 = i32_clamp((i32)cf_floor((wx0 - d_bounds.pmin.x) / d_diag.x * (Float)RES), 0, RES - 1);
                    i32 tx1 = i32_clamp((i32)cf_floor((wx1 - d_bounds.pmin.x) / d_diag.x * (Float)RES), 0, RES - 1);
                    i32 ty0 = i32_clamp((i32)cf_floor((wy0 - d_bounds.pmin.y) / d_diag.y * (Float)RES), 0, RES - 1);
                    i32 ty1 = i32_clamp((i32)cf_floor((wy1 - d_bounds.pmin.y) / d_diag.y * (Float)RES), 0, RES - 1);
                    i32 tz0 = i32_clamp((i32)cf_floor((wz0 - d_bounds.pmin.z) / d_diag.z * (Float)RES), 0, RES - 1);
                    i32 tz1 = i32_clamp((i32)cf_floor((wz1 - d_bounds.pmin.z) / d_diag.z * (Float)RES), 0, RES - 1);
                    Float mx = PBRT_F(0.0);
                    for (i32 tz = tz0; tz <= tz1; ++tz)
                        for (i32 ty = ty0; ty <= ty1; ++ty)
                            for (i32 tx = tx0; tx <= tx1; ++tx) {
                                Float v = tmp[(usize)tx + (usize)RES * ((usize)ty + (usize)RES * (usize)tz)];
                                if (v > mx) mx = v;
                            }
                    pbrt_majorant_grid_set(&m->majorant_grid, x, y, z, mx);
                }
            }
        }
        sys_free(tmp);
    }
    Vec3f diag = bounds3f_diagonal(u_bounds);
    if (m->is_achromatic && m->majorant_grid.voxels &&
        diag.x > 0 && diag.y > 0 && diag.z > 0 &&
        cf_isfinite(diag.x) && cf_isfinite(diag.y) && cf_isfinite(diag.z)) {
        Float sa = m->sigma_a_achrom * sigma_scale;
        Float ss = m->sigma_s_achrom * sigma_scale;
        Float st = sa + ss, ratio = (m->sigma_a_achrom + m->sigma_s_achrom) * sigma_scale;
        Float inv = st > 0 ? PBRT_F(1.0) / st : PBRT_F(0.0);
        m->tracking = (PbrtNvdbTracking){
            .density = density_grid, .voxels = m->majorant_grid.voxels,
            .bounds = u_bounds, .inv_diag = { PBRT_F(1.0) / diag.x, PBRT_F(1.0) / diag.y, PBRT_F(1.0) / diag.z },
            .medium_from_render = render_from_medium.m_inv, .g = g,
            .st_delta = st, .p_abs = sa * inv, .p_sca = ss * inv,
            .st_ratio = ratio
        };
    }
    return true;
}

bool pbrt_medium_init_nanovdb_file(PbrtMedium *m, Transform render_from_medium,
                                   const char *filename, const char *density_name,
                                   const char *temperature_name,
                                   PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, Float sigma_scale,
                                   Float g, Float le_scale, Float temp_offset, Float temp_scale) {
    if (!filename) return false;
    const char *dname = (density_name && density_name[0]) ? density_name : "density";
    const char *tname = (temperature_name && temperature_name[0]) ? temperature_name : "temperature";
    CNanoVdbGrid *dg = c_nanovdb_load(filename, dname);
    if (!dg) return false;
    CNanoVdbGrid *tg = c_nanovdb_load(filename, tname);
    if (!pbrt_medium_init_nanovdb(m, render_from_medium, dg, true, tg, true,
                                  sigma_a, sigma_s, sigma_scale, g, le_scale,
                                  temp_offset, temp_scale)) {
        c_nanovdb_free(dg);
        c_nanovdb_free(tg);
        return false;
    }
    return true;
}

void pbrt_medium_init_rgb_grid(PbrtMedium *m, Transform render_from_medium, Bounds3f bounds,
                               const RGBColorSpace *cs, i32 nx, i32 ny, i32 nz,
                               const Vec3f *sigma_a_rgb, const Vec3f *sigma_s_rgb, Float sigma_scale,
                               const Vec3f *le_rgb, Float le_scale, Float g, i32 maj_res) {
    memset(m, 0, sizeof(*m));
    m->kind = PBRT_MEDIUM_RGB_GRID;
    m->render_from_medium = render_from_medium;
    m->bounds = bounds;
    m->rgb_cs = cs ? cs : pbrt_colorspace_get(PBRT_CS_SRGB);
    m->sigma_scale = sigma_scale;
    m->le_scale = le_scale;
    m->g = g;
    m->nx = nx > 0 ? nx : 1;
    m->ny = ny > 0 ? ny : 1;
    m->nz = nz > 0 ? nz : 1;

    usize nvox = (usize)m->nx * (usize)m->ny * (usize)m->nz;
    if (sigma_a_rgb)
        m->rgb_sigma_a = bake_rgb_grid(m->rgb_cs, sigma_a_rgb, nvox);
    if (sigma_s_rgb)
        m->rgb_sigma_s = bake_rgb_grid(m->rgb_cs, sigma_s_rgb, nvox);
    if (le_rgb)
        m->rgb_le = bake_rgb_grid(m->rgb_cs, le_rgb, nvox);

    m->is_emissive = (m->rgb_le != nullptr) && (le_scale > PBRT_F(0.0));

    i32 mr = maj_res > 0 ? maj_res : 16;
    pbrt_majorant_grid_init(&m->majorant_grid, bounds, mr, mr, mr);
    for (i32 z = 0; z < mr; ++z)
        for (i32 y = 0; y < mr; ++y)
            for (i32 x = 0; x < mr; ++x) {
                Bounds3f vb = pbrt_majorant_grid_voxel_bounds(&m->majorant_grid, x, y, z);
                Float ma = m->rgb_sigma_a ? grid_rgb_max_value(m->rgb_sigma_a, m->nx, m->ny, m->nz, vb) : PBRT_F(1.0);
                Float ms = m->rgb_sigma_s ? grid_rgb_max_value(m->rgb_sigma_s, m->nx, m->ny, m->nz, vb) : PBRT_F(1.0);
                pbrt_majorant_grid_set(&m->majorant_grid, x, y, z, sigma_scale * (ma + ms));
            }
}

void pbrt_medium_destroy(PbrtMedium *m) {
    if (!m) return;
    pbrt_spec_param_destroy(&m->sigma_a);
    pbrt_spec_param_destroy(&m->sigma_s);
    pbrt_spec_param_destroy(&m->Le);
    pbrt_majorant_grid_destroy(&m->majorant_grid);
    sys_free(m->density_grid);
    sys_free(m->temperature_grid);
    sys_free(m->le_scale_grid);
    if (m->owns_nvdb_density && m->nvdb_density)
        c_nanovdb_free(m->nvdb_density);
    if (m->owns_nvdb_temperature && m->nvdb_temperature)
        c_nanovdb_free(m->nvdb_temperature);
    sys_free(m->rgb_sigma_a);
    sys_free(m->rgb_sigma_s);
    sys_free(m->rgb_le);
    memset(m, 0, sizeof(*m));
}

/* ============================================================================
 * 6. Medium Queries: SamplePoint, SampleRay, SampleT_maj (#535 Safe)
 * ============================================================================ */

PbrtMediumProps pbrt_medium_sample_point(const PbrtMedium *m, Vec3f p,
                                         const SampledWavelengths *swl) {
    PbrtMediumProps out = { spec_zero(), spec_zero(), spec_zero(), PBRT_F(0.0) };
    if (!m) return out;
    out.g = m->g;

    switch (m->kind) {
    case PBRT_MEDIUM_HOMOGENEOUS: {
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        out.sigma_a = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
        out.sigma_s = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
        if (m->is_emissive)
            out.Le = pbrt_spec_param_sample_tabulated(&m->Le, swl) * spec_splat(m->le_scale);
        return out;
    }

    case PBRT_MEDIUM_UNIFORM_GRID: {
        Vec3f pm = xf_inv_point(&m->render_from_medium, p);
        Vec3f po = bounds3f_offset(m->bounds, pm);
        Float d = grid_f32_lookup(m->density_grid, m->nx, m->ny, m->nz, po);
        if (d < PBRT_F(0.0)) d = PBRT_F(0.0);
        SampledSpectrum sc = spec_splat(m->sigma_scale * d);
        out.sigma_a = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
        out.sigma_s = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;

        if (m->is_emissive) {
            Float scale = m->le_scale_grid
                            ? grid_f32_lookup(m->le_scale_grid, m->le_nx, m->le_ny, m->le_nz, po) * m->le_scale
                            : m->le_scale;
            if (scale > PBRT_F(0.0)) {
                if (m->temperature_grid) {
                    Float temp = grid_f32_lookup(m->temperature_grid, m->nx, m->ny, m->nz, po);
                    temp = (temp - m->temperature_offset) * m->temperature_scale;
                    if (temp > PBRT_F(100.0))
                        out.Le = spec_splat(scale) * pbrt_blackbody_sample(temp, true, swl);
                } else {
                    out.Le = spec_splat(scale) * pbrt_spec_param_sample_tabulated(&m->Le, swl);
                }
            }
        }
        return out;
    }

    case PBRT_MEDIUM_NANOVDB: {
        Vec3f pm = xf_inv_point(&m->render_from_medium, p);
        f32 pw[3] = { (f32)pm.x, (f32)pm.y, (f32)pm.z };
        Float d = m->nvdb_density ? (Float)c_nanovdb_sample_world(m->nvdb_density, pw) : PBRT_F(0.0);
        if (d < PBRT_F(0.0)) d = PBRT_F(0.0);
        if (d > PBRT_F(0.0)) {
            SampledSpectrum sc = spec_splat(m->sigma_scale * d);
            out.sigma_a = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
            out.sigma_s = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
        }
        if (m->nvdb_temperature && m->le_scale > PBRT_F(0.0)) {
            Float temp = (Float)c_nanovdb_sample_world(m->nvdb_temperature, pw);
            temp = (temp - m->temperature_offset) * m->temperature_scale;
            if (temp > PBRT_F(100.0))
                out.Le = spec_splat(m->le_scale) * pbrt_blackbody_sample(temp, true, swl);
        }
        return out;
    }

    case PBRT_MEDIUM_RGB_GRID: {
        Vec3f pm = xf_inv_point(&m->render_from_medium, p);
        Vec3f po = bounds3f_offset(m->bounds, pm);
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        out.sigma_a = sc * (m->rgb_sigma_a
                                ? grid_rgb_lookup(m->rgb_sigma_a, m->nx, m->ny, m->nz, po, swl)
                                : spec_splat(PBRT_F(1.0)));
        out.sigma_s = sc * (m->rgb_sigma_s
                                ? grid_rgb_lookup(m->rgb_sigma_s, m->nx, m->ny, m->nz, po, swl)
                                : spec_splat(PBRT_F(1.0)));
        if (m->rgb_le && m->le_scale > PBRT_F(0.0)) {
            const RGBColorSpace *cs = m->rgb_cs ? m->rgb_cs : pbrt_colorspace_get(PBRT_CS_SRGB);
            SampledSpectrum raw = grid_rgb_lookup(m->rgb_le, m->nx, m->ny, m->nz, po, swl);
            out.Le = spec_splat(m->le_scale) * raw * pbrt_illuminant_sample(cs, swl);
        }
        return out;
    }
    }
    return out;
}

void pbrt_medium_sample_ray(const PbrtMedium *m, Ray ray, Float t_max,
                            const SampledWavelengths *swl, PbrtRayMajIter *out_iter) {
    if (!m || !out_iter) {
        if (out_iter) pbrt_homo_maj_iter_init(out_iter, PBRT_INF, -PBRT_INF, spec_zero());
        return;
    }

    switch (m->kind) {
    case PBRT_MEDIUM_HOMOGENEOUS: {
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        SampledSpectrum sa = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
        SampledSpectrum ss = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
        pbrt_homo_maj_iter_init(out_iter, PBRT_F(0.0), t_max, sa + ss);
        return;
    }

    case PBRT_MEDIUM_UNIFORM_GRID:
    case PBRT_MEDIUM_NANOVDB: {
        Ray ray_m = xf_inv_ray_tmax(&m->render_from_medium, ray, &t_max);
        Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
        if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1)) {
            pbrt_homo_maj_iter_init(out_iter, PBRT_INF, -PBRT_INF, spec_zero());
            return;
        }
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        SampledSpectrum sa = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
        SampledSpectrum ss = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
        pbrt_dda_maj_iter_init(out_iter, ray_m, t0, t1, &m->majorant_grid, sa + ss);
        return;
    }

    case PBRT_MEDIUM_RGB_GRID: {
        Ray ray_m = xf_inv_ray_tmax(&m->render_from_medium, ray, &t_max);
        Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
        if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1)) {
            pbrt_homo_maj_iter_init(out_iter, PBRT_INF, -PBRT_INF, spec_zero());
            return;
        }
        pbrt_dda_maj_iter_init(out_iter, ray_m, t0, t1, &m->majorant_grid, spec_splat(PBRT_F(1.0)));
        return;
    }
    }
}

PBRT_INLINE SampledSpectrum safe_exp_neg_tau(Float dt, SampledSpectrum sigma) {
    if (!(dt > PBRT_F(0.0))) return spec_splat(PBRT_F(1.0));
    if (cf_isinf(dt)) dt = PBRT_FLOAT_MAX;
    /* #535 guard: avoid 0 * Inf = NaN and NaN propagation */
    SampledSpectrum arg = {
        (sigma[0] > PBRT_F(0.0)) ? (-dt * sigma[0]) : PBRT_F(0.0),
        (sigma[1] > PBRT_F(0.0)) ? (-dt * sigma[1]) : PBRT_F(0.0),
        (sigma[2] > PBRT_F(0.0)) ? (-dt * sigma[2]) : PBRT_F(0.0),
        (sigma[3] > PBRT_F(0.0)) ? (-dt * sigma[3]) : PBRT_F(0.0)
    };
    return pbrt_fast_exp4(arg);
}

PBRT_INLINE bool nvdb_spec_all_finite(SampledSpectrum s) {
    return cf_isfinite(s[0]) && cf_isfinite(s[1]) && cf_isfinite(s[2]) && cf_isfinite(s[3]);
}

PBRT_INLINE bool nvdb_spec_is_valid_radiance(SampledSpectrum s) {
    return nvdb_spec_all_finite(s) && !spec_has_nan(s);
}

SampledSpectrum pbrt_nvdb_sample_t_maj_shadow(const PbrtMedium *m, Ray ray, Float t_max,
                                              Float u, PbrtRNG *rng,
                                              const SampledWavelengths *swl,
                                              CNanoVdbAccessor *acc_d_cache,
                                              SampledSpectrum *io_T_ray,
                                              SampledSpectrum *io_r_l,
                                              SampledSpectrum *io_r_u) {
    if (!m || !m->nvdb_density) return spec_splat(PBRT_F(1.0));

    Vec3f d = ray.d;
    Float dir_len = cf_sqrt(cf_fma(d.z, d.z, cf_fma(d.x, d.x, d.y * d.y)));
    if (!(dir_len > PBRT_F(0.0)) || !cf_isfinite(dir_len) || !(t_max > PBRT_F(0.0)))
        return spec_splat(PBRT_F(1.0));

    t_max = cf_isinf(t_max) ? PBRT_INF : (t_max * dir_len);
    ray.d = v3_div(d, dir_len);

    Ray ray_m = xf_inv_ray_tmax(&m->render_from_medium, ray, &t_max);
    Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
    if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1))
        return spec_splat(PBRT_F(1.0));

    SampledSpectrum sa_base, ss_base;
    if (m->is_achromatic) {
        sa_base = spec_splat(m->sigma_a_achrom * m->sigma_scale);
        ss_base = spec_splat(m->sigma_s_achrom * m->sigma_scale);
    } else {
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        sa_base = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
        ss_base = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
    }

    PbrtRayMajIter iter;
    pbrt_dda_maj_iter_init(&iter, ray_m, t0, t1, &m->majorant_grid, sa_base + ss_base);
    CNanoVdbAccessor acc_d_local;
    CNanoVdbAccessor *acc_d = acc_d_cache ? acc_d_cache : &acc_d_local;
    if (acc_d == &acc_d_local || acc_d->grid != m->nvdb_density)
        c_nanovdb_accessor_init(acc_d, m->nvdb_density);

    SampledSpectrum T_ray = *io_T_ray;
    SampledSpectrum r_l   = *io_r_l;
    SampledSpectrum r_u   = *io_r_u;
    SampledSpectrum T_maj = spec_splat(PBRT_F(1.0));
    PbrtRayMajSeg seg;

    while (pbrt_ray_maj_next(&iter, &seg)) {
        if (!(seg.sigma_maj[0] > PBRT_F(0.0))) {
            T_maj *= safe_exp_neg_tau(seg.t_max - seg.t_min, seg.sigma_maj);
            continue;
        }

        Float t_min = seg.t_min;
        for (;;) {
            Float t = t_min + pbrt_sample_exponential(u, seg.sigma_maj[0]);
            u = pbrt_rng_float(rng);

            if (t < seg.t_max) {
                T_maj *= safe_exp_neg_tau(t - t_min, seg.sigma_maj);
                Float pdf = T_maj[0] * seg.sigma_maj[0];
                if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
                    *io_T_ray = spec_zero();
                    *io_r_l = r_l;
                    *io_r_u = r_u;
                    return spec_splat(PBRT_F(1.0));
                }

                Vec3f p = vec3(cf_fma(t, ray.d.x, ray.o.x), cf_fma(t, ray.d.y, ray.o.y),
                               cf_fma(t, ray.d.z, ray.o.z));
                Vec3f pm = xf_inv_point(&m->render_from_medium, p);
                f32 pw[3] = { (f32)pm.x, (f32)pm.y, (f32)pm.z };
                f32 pi[3];
                c_nanovdb_world_to_index(m->nvdb_density, pw, pi);
                Float dv = (Float)c_nanovdb_sample_index_acc_fast(acc_d, pi[0], pi[1], pi[2]);

                SampledSpectrum sigma_n;
                if (dv > PBRT_F(0.0)) {
                    SampledSpectrum vd = spec_splat(dv);
                    sigma_n = spec_clamp_zero(seg.sigma_maj - (sa_base * vd) - (ss_base * vd));
                } else {
                    sigma_n = spec_clamp_zero(seg.sigma_maj);
                }

                SampledSpectrum vpdf = spec_splat(pdf);
                T_ray = (T_ray * T_maj * sigma_n) / vpdf;
                r_l   = (r_l * T_maj * seg.sigma_maj) / vpdf;
                r_u   = (r_u * T_maj * sigma_n) / vpdf;

                Float avg_r = spec_avg(r_l + r_u);
                if (!(avg_r > PBRT_F(0.0)) || !cf_isfinite(avg_r) ||
                    !nvdb_spec_all_finite(T_ray) || !nvdb_spec_all_finite(r_l) || !nvdb_spec_all_finite(r_u)) {
                    *io_T_ray = spec_zero();
                    *io_r_l = r_l;
                    *io_r_u = r_u;
                    return spec_splat(PBRT_F(1.0));
                }

                SampledSpectrum Tr = T_ray / spec_splat(avg_r);
                if (spec_max_comp(Tr) < PBRT_F(0.05)) {
                    constexpr Float q = PBRT_F(0.75);
                    if (pbrt_rng_float(rng) < q) {
                        T_ray = spec_zero();
                    } else {
                        T_ray = T_ray / spec_splat(PBRT_F(1.0) - q);
                    }
                }

                if (!spec_any_nonzero(T_ray)) {
                    *io_T_ray = T_ray;
                    *io_r_l = r_l;
                    *io_r_u = r_u;
                    return spec_splat(PBRT_F(1.0));
                }
                T_maj = spec_splat(PBRT_F(1.0));
                t_min = t;
            } else {
                T_maj *= safe_exp_neg_tau(seg.t_max - t_min, seg.sigma_maj);
                break;
            }
        }
    }

    *io_T_ray = T_ray;
    *io_r_l = r_l;
    *io_r_u = r_u;
    return T_maj;
}

PbrtNvdbStepStatus pbrt_nvdb_sample_t_maj_volpath(const PbrtMedium *m, Ray ray, Float t_max,
                                                  Float u, PbrtRNG *rng,
                                                  const SampledWavelengths *swl,
                                                  CNanoVdbAccessor *acc_d_cache,
                                                  CNanoVdbAccessor *acc_t_cache,
                                                  i32 depth, i32 max_depth,
                                                  SampledSpectrum *io_L,
                                                  SampledSpectrum *io_beta,
                                                  SampledSpectrum *io_r_u,
                                                  SampledSpectrum *io_r_l,
                                                  SampledSpectrum *out_T_maj,
                                                  Vec3f *out_p_scatter,
                                                  SampledSpectrum *out_sigma_s,
                                                  Float *out_g) {
    if (!m || !m->nvdb_density) {
        *out_T_maj = spec_splat(PBRT_F(1.0));
        return PBRT_NVDB_STEP_ESCAPED;
    }

    Vec3f d = ray.d;
    Float dir_len = cf_sqrt(cf_fma(d.z, d.z, cf_fma(d.x, d.x, d.y * d.y)));
    if (!(dir_len > PBRT_F(0.0)) || !cf_isfinite(dir_len) || !(t_max > PBRT_F(0.0))) {
        *out_T_maj = spec_splat(PBRT_F(1.0));
        return PBRT_NVDB_STEP_ESCAPED;
    }

    t_max = cf_isinf(t_max) ? PBRT_INF : (t_max * dir_len);
    ray.d = v3_div(d, dir_len);

    Ray ray_m = xf_inv_ray_tmax(&m->render_from_medium, ray, &t_max);
    Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
    if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1)) {
        *out_T_maj = spec_splat(PBRT_F(1.0));
        return PBRT_NVDB_STEP_ESCAPED;
    }

    SampledSpectrum sa_base, ss_base;
    if (m->is_achromatic) {
        sa_base = spec_splat(m->sigma_a_achrom * m->sigma_scale);
        ss_base = spec_splat(m->sigma_s_achrom * m->sigma_scale);
    } else {
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        sa_base = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
        ss_base = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
    }

    PbrtRayMajIter iter;
    pbrt_dda_maj_iter_init(&iter, ray_m, t0, t1, &m->majorant_grid, sa_base + ss_base);
    CNanoVdbAccessor acc_d_local;
    CNanoVdbAccessor *acc_d = acc_d_cache ? acc_d_cache : &acc_d_local;
    if (acc_d == &acc_d_local || acc_d->grid != m->nvdb_density)
        c_nanovdb_accessor_init(acc_d, m->nvdb_density);

    bool has_em = (m->nvdb_temperature != nullptr && m->le_scale > PBRT_F(0.0));
    CNanoVdbAccessor acc_t_local;
    CNanoVdbAccessor *acc_t = acc_t_cache ? acc_t_cache : &acc_t_local;
    PbrtBlackbodyCache bb_cache = {};
    if (has_em && (acc_t == &acc_t_local || acc_t->grid != m->nvdb_temperature))
        c_nanovdb_accessor_init(acc_t, m->nvdb_temperature);

    SampledSpectrum beta = *io_beta;
    SampledSpectrum r_u  = *io_r_u;
    SampledSpectrum r_l  = *io_r_l;
    SampledSpectrum T_maj = spec_splat(PBRT_F(1.0));
    PbrtRayMajSeg seg;

    while (pbrt_ray_maj_next(&iter, &seg)) {
        if (!(seg.sigma_maj[0] > PBRT_F(0.0))) {
            T_maj *= safe_exp_neg_tau(seg.t_max - seg.t_min, seg.sigma_maj);
            continue;
        }

        Float t_min = seg.t_min;
        for (;;) {
            Float t = t_min + pbrt_sample_exponential(u, seg.sigma_maj[0]);
            u = pbrt_rng_float(rng);

            if (t < seg.t_max) {
                T_maj *= safe_exp_neg_tau(t - t_min, seg.sigma_maj);
                if (!spec_any_nonzero(beta) ||
                    !(seg.sigma_maj[0] > PBRT_F(0.0)) || !cf_isfinite(seg.sigma_maj[0]) ||
                    !(T_maj[0] > PBRT_F(0.0)) || !cf_isfinite(T_maj[0])) {
                    *io_beta = beta;
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    return PBRT_NVDB_STEP_TERMINATED;
                }

                Vec3f p = vec3(cf_fma(t, ray.d.x, ray.o.x), cf_fma(t, ray.d.y, ray.o.y),
                               cf_fma(t, ray.d.z, ray.o.z));
                Vec3f pm = xf_inv_point(&m->render_from_medium, p);
                f32 pw[3] = { (f32)pm.x, (f32)pm.y, (f32)pm.z };
                f32 pi[3];
                c_nanovdb_world_to_index(m->nvdb_density, pw, pi);
                Float dv = (Float)c_nanovdb_sample_index_acc_fast(acc_d, pi[0], pi[1], pi[2]);

                SampledSpectrum sa = spec_zero(), ss = spec_zero();
                if (dv > PBRT_F(0.0)) {
                    SampledSpectrum vd = spec_splat(dv);
                    sa = sa_base * vd;
                    ss = ss_base * vd;
                }

                if (has_em && depth < max_depth) {
                    f32 ti[3];
                    c_nanovdb_world_to_index(m->nvdb_temperature, pw, ti);
                    Float temp = (Float)c_nanovdb_sample_index_acc_fast(acc_t, ti[0], ti[1], ti[2]);
                    temp = (temp - m->temperature_offset) * m->temperature_scale;
                    if (temp > PBRT_F(100.0)) {
                        SampledSpectrum le = spec_splat(m->le_scale) *
                                             pbrt_blackbody_cached(temp, true, swl, &bb_cache);
                        if (spec_any_nonzero(le)) {
                            Float pdf_e = seg.sigma_maj[0] * T_maj[0];
                            if (pdf_e > PBRT_F(0.0) && cf_isfinite(pdf_e)) {
                                SampledSpectrum vpdf = spec_splat(pdf_e);
                                SampledSpectrum betap = (beta * T_maj) / vpdf;
                                SampledSpectrum r_e   = (r_u * seg.sigma_maj * T_maj) / vpdf;
                                Float r_e_avg = spec_avg(r_e);
                                if (r_e_avg > PBRT_F(0.0) && cf_isfinite(r_e_avg)) {
                                    SampledSpectrum em = (betap * sa * le) / spec_splat(r_e_avg);
                                    if (nvdb_spec_is_valid_radiance(em))
                                        *io_L = *io_L + em;
                                }
                            }
                        }
                    }
                }

                Float p_absorb  = cf_max(PBRT_F(0.0), sa[0] / seg.sigma_maj[0]);
                Float p_scatter = cf_max(PBRT_F(0.0), ss[0] / seg.sigma_maj[0]);
                Float p_null    = cf_max(PBRT_F(0.0), PBRT_F(1.0) - p_absorb - p_scatter);
                Float p_sum     = p_absorb + p_scatter + p_null;
                if (!(p_sum > PBRT_F(0.0)) || !cf_isfinite(p_sum)) {
                    *io_beta = beta;
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    return PBRT_NVDB_STEP_TERMINATED;
                }

                Float um = pbrt_rng_float(rng) * p_sum;
                if (um < p_absorb) {
                    *io_beta = beta;
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    return PBRT_NVDB_STEP_TERMINATED;
                }
                if (um < p_absorb + p_scatter) {
                    *io_beta = beta;
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    *out_T_maj = T_maj;
                    *out_p_scatter = p;
                    *out_sigma_s = ss;
                    *out_g = m->g;
                    return PBRT_NVDB_STEP_SCATTERED;
                }

                /* Null scattering */
                SampledSpectrum sigma_n = spec_clamp_zero(seg.sigma_maj - sa - ss);
                Float pdf = T_maj[0] * sigma_n[0];
                if (!(pdf > PBRT_F(0.0)) || !cf_isfinite(pdf)) {
                    *io_beta = spec_zero();
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    *out_T_maj = spec_splat(PBRT_F(1.0));
                    return PBRT_NVDB_STEP_ESCAPED;
                }
                SampledSpectrum vpdf = spec_splat(pdf);
                beta = (beta * T_maj * sigma_n) / vpdf;
                r_u  = (r_u * T_maj * sigma_n) / vpdf;
                r_l  = (r_l * T_maj * seg.sigma_maj) / vpdf;
                if (!nvdb_spec_all_finite(beta) || !nvdb_spec_all_finite(r_u) || !nvdb_spec_all_finite(r_l)) {
                    *io_beta = spec_zero();
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    *out_T_maj = spec_splat(PBRT_F(1.0));
                    return PBRT_NVDB_STEP_ESCAPED;
                }
                if (!spec_any_nonzero(beta) || !spec_any_nonzero(r_u)) {
                    *io_beta = beta;
                    *io_r_u = r_u;
                    *io_r_l = r_l;
                    *out_T_maj = spec_splat(PBRT_F(1.0));
                    return PBRT_NVDB_STEP_ESCAPED;
                }
                T_maj = spec_splat(PBRT_F(1.0));
                t_min = t;
            } else {
                T_maj *= safe_exp_neg_tau(seg.t_max - t_min, seg.sigma_maj);
                break;
            }
        }
    }

    *io_beta = beta;
    *io_r_u = r_u;
    *io_r_l = r_l;
    *out_T_maj = T_maj;
    return PBRT_NVDB_STEP_ESCAPED;
}

SampledSpectrum pbrt_sample_t_maj(const PbrtMedium *m, Ray ray, Float t_max,
                                  Float u, PbrtRNG *rng,
                                  const SampledWavelengths *swl,
                                  PbrtSampleTMajCb cb, void *ctx) {
    if (!m || !cb) return spec_splat(PBRT_F(1.0));

    // SampleT_maj's rounded collision position seeds the direct-light RNG.
    Vec3f d = ray.d;
    Float dir_len = cf_sqrt(cf_fma(d.z, d.z, cf_fma(d.x, d.x, d.y * d.y)));
    if (!(dir_len > PBRT_F(0.0)) || !cf_isfinite(dir_len) || !(t_max > PBRT_F(0.0)))
        return spec_splat(PBRT_F(1.0));

    t_max = cf_isinf(t_max) ? PBRT_INF : (t_max * dir_len);
    ray.d = v3_div(d, dir_len);

    /* Hoist medium-space ray, base spectra, and NanoVDB ReadAccessors ONCE per ray */
    bool is_nvdb = (m->kind == PBRT_MEDIUM_NANOVDB);
    CNanoVdbAccessor acc_d = {};
    CNanoVdbAccessor acc_t = {};
    PbrtBlackbodyCache bb_cache = {};
    SampledSpectrum sa_base = spec_zero(), ss_base = spec_zero();
    PbrtRayMajIter iter;

    if (is_nvdb) {
        Ray ray_m = xf_inv_ray_tmax(&m->render_from_medium, ray, &t_max);
        Float t0 = PBRT_F(0.0), t1 = PBRT_F(0.0);
        if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1))
            return spec_splat(PBRT_F(1.0));
        if (m->is_achromatic) {
            sa_base = spec_splat(m->sigma_a_achrom * m->sigma_scale);
            ss_base = spec_splat(m->sigma_s_achrom * m->sigma_scale);
        } else {
            SampledSpectrum sc = spec_splat(m->sigma_scale);
            sa_base = pbrt_spec_param_sample_tabulated(&m->sigma_a, swl) * sc;
            ss_base = pbrt_spec_param_sample_tabulated(&m->sigma_s, swl) * sc;
        }
        pbrt_dda_maj_iter_init(&iter, ray_m, t0, t1, &m->majorant_grid, sa_base + ss_base);
        if (m->nvdb_density)
            c_nanovdb_accessor_init(&acc_d, m->nvdb_density);
        if (m->nvdb_temperature && m->le_scale > PBRT_F(0.0))
            c_nanovdb_accessor_init(&acc_t, m->nvdb_temperature);
    } else {
        pbrt_medium_sample_ray(m, ray, t_max, swl, &iter);
    }

    SampledSpectrum T_maj = spec_splat(PBRT_F(1.0));
    PbrtRayMajSeg seg;
    while (pbrt_ray_maj_next(&iter, &seg)) {
        /* #535 guard: zero, negative, or NaN hero majorant skips exponential sampling.
         * Zero-length segments with positive majorant still consume one RNG draw
         * matching pbrt-v4 SampleT_maj. */
        if (!(seg.sigma_maj[0] > PBRT_F(0.0))) {
            T_maj *= safe_exp_neg_tau(seg.t_max - seg.t_min, seg.sigma_maj);
            continue;
        }

        Float t_min = seg.t_min;
        for (;;) {
            /* Like SampleT_maj, consume the next variate even when the
               sampled distance rounds back to t_min. Never inflate dt. */
            Float t = t_min + pbrt_sample_exponential(u, seg.sigma_maj[0]);
            u = pbrt_rng_float(rng);

            if (t < seg.t_max) {
                T_maj *= safe_exp_neg_tau(t - t_min, seg.sigma_maj);
                // The next shadow seed hashes this point, including the rounded
                // addition to the nonzero origin after a scattering event.
                Vec3f p = vec3(cf_fma(t, ray.d.x, ray.o.x), cf_fma(t, ray.d.y, ray.o.y),
                               cf_fma(t, ray.d.z, ray.o.z));
                PbrtMediumProps mp;
                if (is_nvdb) {
                    mp.sigma_a = spec_zero();
                    mp.sigma_s = spec_zero();
                    mp.Le      = spec_zero();
                    mp.g       = m->g;
                    Vec3f pm = xf_inv_point(&m->render_from_medium, p);
                    f32 pw[3] = { (f32)pm.x, (f32)pm.y, (f32)pm.z };
                    if (m->nvdb_density) {
                        f32 pi[3];
                        c_nanovdb_world_to_index(m->nvdb_density, pw, pi);
                        Float d = (Float)c_nanovdb_sample_index_acc_fast(&acc_d, pi[0], pi[1], pi[2]);
                        if (d > PBRT_F(0.0)) {
                            SampledSpectrum vd = spec_splat(d);
                            mp.sigma_a = sa_base * vd;
                            mp.sigma_s = ss_base * vd;
                        }
                    }
                    if (m->nvdb_temperature && m->le_scale > PBRT_F(0.0)) {
                        f32 ti[3];
                        c_nanovdb_world_to_index(m->nvdb_temperature, pw, ti);
                        Float temp = (Float)c_nanovdb_sample_index_acc_fast(&acc_t, ti[0], ti[1], ti[2]);
                        temp = (temp - m->temperature_offset) * m->temperature_scale;
                        if (temp > PBRT_F(100.0))
                            mp.Le = spec_splat(m->le_scale) * pbrt_blackbody_cached(temp, true, swl, &bb_cache);
                    }
                } else {
                    mp = pbrt_medium_sample_point(m, p, swl);
                }
                if (!cb(p, mp, seg.sigma_maj, T_maj, ctx))
                    return spec_splat(PBRT_F(1.0));
                T_maj = spec_splat(PBRT_F(1.0));
                t_min = t;
            } else {
                T_maj *= safe_exp_neg_tau(seg.t_max - t_min, seg.sigma_maj);
                break;
            }
        }
    }
    return T_maj;
}

/* ============================================================================
 * 6b. Fused Achromatic NanoVDB Ratio-Tracking & Delta-Tracking Fast Paths
 * ============================================================================ */

typedef struct NvdbDDA {
    Float t0, t1;
    i32 vox[3], step[3], lim[3];
    Float next_t[3], delta_t[3], origin[3], direction[3];
    isize stride[3], index;
} NvdbDDA;

/* The NanoVDB constructor always builds a 64^3 majorant (also for the
 * temperature union). Preserve the scalar FMA boundaries and XYZ tie order. */
static PBRT_NOINLINE bool nvdb_dda_init(const PbrtNvdbTracking *tr, const PbrtTrackingRay *ray,
                                         NvdbDDA *dda, Vec3f *emit_o, Vec3f *emit_d) {
    Vec3f o = mat4_apply_point(&tr->medium_from_render, ray->o);
    Vec3f d = mat4_apply_vec(&tr->medium_from_render, ray->d);
    if (!pbrt_bounds_intersect_t(tr->bounds, o, d, ray->t_max, &dda->t0, &dda->t1))
        return false;
    if (emit_o) {
        *emit_o = o;
        *emit_d = d;
    }
    Vec3f lo = tr->bounds.pmin, inv = tr->inv_diag;
#ifdef PBRT_FLOAT_AS_DOUBLE
    Float4 inv_diag = { inv.x, inv.y, inv.z, 0.0 };
    Float4 go = (Float4){ o.x - lo.x, o.y - lo.y, o.z - lo.z, 0.0 } * inv_diag;
    Float4 gd = (Float4){ d.x, d.y, d.z, 0.0 } * inv_diag;
    Float4 gi = __builtin_elementwise_fma((Float4)dda->t0, gd, go);
    Float4 gv = __builtin_elementwise_floor(gi * 64.0);
    i32 vox[3];
    for (i32 a = 0; a < 3; ++a) {
        i32 vi = (i32)f64_clamp(gv[a], 0.0, 63.0);
        vox[a] = vi < 0 ? 0 : (vi > 63 ? 63 : vi);
        bool positive = gd[a] > 0.0, zero = gd[a] == 0.0;
        Float reciprocal = 1.0 / (zero ? 1.0 : gd[a]);
        Float edge = (Float)(vox[a] + (i32)positive) * (1.0 / 64.0);
        Float next = c_fma(edge - gi[a], reciprocal, dda->t0);
        Float delta = c_fabs(reciprocal) * (1.0 / 64.0);
        dda->vox[a] = vox[a];
        dda->step[a] = zero ? 0 : (positive ? 1 : -1);
        dda->lim[a] = positive ? 64 : -1;
        dda->next_t[a] = zero ? PBRT_INF : next;
        dda->delta_t[a] = zero ? PBRT_INF : delta;
        dda->stride[a] = dda->step[a] * (1 << (6*a));
    }
    dda->index = vox[0] + 64 * vox[1] + 4096 * vox[2];
    f32 o_f32[3] = { (f32)o.x, (f32)o.y, (f32)o.z };
    f32 d_f32[3] = { (f32)d.x, (f32)d.y, (f32)d.z };
    f32 orig_f32[3], dir_f32[3];
    c_nanovdb_world_to_index(tr->density, o_f32, orig_f32);
    c_nanovdb_world_to_index_dir(tr->density, d_f32, dir_f32);
    for (i32 a = 0; a < 3; ++a) { dda->origin[a] = orig_f32[a]; dda->direction[a] = dir_f32[a]; }
#else
    Float4 inv_diag = { inv.x, inv.y, inv.z, 0 };
    Float4 go = (Float4){ o.x - lo.x, o.y - lo.y, o.z - lo.z, 0 } * inv_diag;
    Float4 gd = (Float4){ d.x, d.y, d.z, 0 } * inv_diag;
    Float4 gi = __builtin_elementwise_fma((Float4)dda->t0, gd, go);
    i32x4 vox = __builtin_convertvector(__builtin_elementwise_floor(gi * PBRT_F(64.0)), i32x4);
    vox = vox < 0 ? (i32x4)0 : (vox > 63 ? (i32x4)63 : vox);
    i32x4 positive = gd > PBRT_F(0.0), zero = gd == PBRT_F(0.0);
    Float4 reciprocal = PBRT_F(1.0) / (zero ? (Float4)PBRT_F(1.0) : gd);
    Float4 edge = __builtin_convertvector(vox - positive, Float4) * (PBRT_F(1.0) / PBRT_F(64.0));
    Float4 next = __builtin_elementwise_fma(edge - gi, reciprocal, (Float4)dda->t0);
    Float4 delta = __builtin_elementwise_abs(reciprocal) * (PBRT_F(1.0) / PBRT_F(64.0));
    for (i32 a = 0; a < 3; ++a) {
        dda->vox[a] = vox[a];
        dda->step[a] = zero[a] ? 0 : (positive[a] ? 1 : -1);
        dda->lim[a] = positive[a] ? 64 : -1;
        dda->next_t[a] = zero[a] ? PBRT_INF : next[a];
        dda->delta_t[a] = zero[a] ? PBRT_INF : delta[a];
        dda->stride[a] = dda->step[a] * (1 << (6*a));
    }
    dda->index = vox[0] + 64 * vox[1] + 4096 * vox[2];
    c_nanovdb_world_to_index(tr->density, (Float[3]){o.x, o.y, o.z}, dda->origin);
    c_nanovdb_world_to_index_dir(tr->density, (Float[3]){d.x, d.y, d.z}, dda->direction);
#endif
    return true;
}

PBRT_INLINE bool nvdb_advance(NvdbDDA *it, Float *exit) {
    const Float *t = it->next_t;
    i32 axis = t[0] < t[1] ? (t[0] < t[2] ? 0 : 2) : (t[1] < t[2] ? 1 : 2);
    Float nt = t[axis];
    *exit = cf_min(it->t1, nt);
    it->vox[axis] += it->step[axis];
    it->index += it->stride[axis];
    it->next_t[axis] += it->delta_t[axis];
    return nt >= it->t1 || it->vox[axis] == it->lim[axis];
}

PBRT_NOINLINE void pbrt_nvdb_ratio(const PbrtNvdbTracking *tr, const PbrtTrackingRay *ray,
                                    PbrtRNG *restrict rng, CNanoVdbAccessor *restrict acc_d,
                                    SampledSpectrum *io_Tr, const SampledSpectrum *io_r_l,
                                    SampledSpectrum *io_r_u) {
    Float st_sc = tr->st_ratio;
    if (!(st_sc > PBRT_F(0.0)) || !cf_isfinite(st_sc) || !(ray->t_max > 0)) return;
    Float tr0_max = spec_max_comp(*io_Tr);
    if (!(tr0_max > PBRT_F(0.0)) || spec_has_nan(*io_Tr)) {
        *io_Tr = spec_zero();
        return;
    }
    bool has_mis = (io_r_l != nullptr && io_r_u != nullptr);
    Float rl0_avg = has_mis ? spec_avg(*io_r_l) : PBRT_F(1.0);
    Float ru0_avg = has_mis ? spec_avg(*io_r_u) : PBRT_F(0.0);
    if (has_mis && (spec_has_nan(*io_r_l) || spec_has_nan(*io_r_u))) {
        *io_Tr = spec_zero();
        return;
    }

    NvdbDDA dda;
    if (!nvdb_dda_init(tr, ray, &dda, nullptr, nullptr)) return;
    Float cur_tmin = dda.t0;
    Float tr_scale = PBRT_F(1.0);
    Float ru_scale = PBRT_F(1.0);
    bool rr_safe = (rl0_avg + ru0_avg > PBRT_F(0.0)) && (tr0_max >= PBRT_F(0.05) * (rl0_avg + ru0_avg));
    Float u = pbrt_rng_float(rng);

    while (cur_tmin < dda.t1) {
        Float maj_d = tr->voxels[dda.index], t_exit;
        bool stop = nvdb_advance(&dda, &t_exit);

        if (maj_d > PBRT_F(0.0) && cur_tmin < t_exit) {
            Float maj = maj_d * st_sc;
            if (PBRT_LIKELY(maj > PBRT_F(0.0) && cf_isfinite(maj))) {
                Float inv_maj_d = PBRT_F(1.0) / maj_d;
                Float t_cur = cur_tmin;
                for (;;) {
                    Float t_next = t_cur + pbrt_sample_exponential(u, maj);
                    u = pbrt_rng_float(rng);
                    if (!(t_next < t_exit))
                        break;

                    Float ix = cf_fma(t_next, dda.direction[0], dda.origin[0]);
                    Float iy = cf_fma(t_next, dda.direction[1], dda.origin[1]);
                    Float iz = cf_fma(t_next, dda.direction[2], dda.origin[2]);
                    Float d  = c_nanovdb_sample_index_acc_fast(acc_d, ix, iy, iz);
                    if (d <= PBRT_F(0.0) && PBRT_LIKELY(rr_safe)) {
                        t_cur = t_next;
                        continue;
                    }
                    if (d > PBRT_F(0.0)) {
                        Float sn_d = maj_d - d;
                        if (!(sn_d > PBRT_F(0.0))) {
                            *io_Tr = spec_zero();
                            if (has_mis) *io_r_u = spec_zero();
                            return;
                        }
                        Float ratio = sn_d * inv_maj_d;
                        tr_scale *= ratio;
                        ru_scale *= ratio;
                    }

                    Float avg_w = rl0_avg + ru0_avg * ru_scale;
                    if (PBRT_UNLIKELY(!(avg_w > PBRT_F(0.0)) || !(tr_scale > PBRT_F(0.0)) || !cf_isfinite(tr_scale))) {
                        *io_Tr = spec_zero();
                        if (has_mis) *io_r_u = spec_zero();
                        return;
                    }
                    if (PBRT_UNLIKELY(tr0_max * tr_scale < PBRT_F(0.05) * avg_w)) {
                        if (pbrt_rng_float(rng) < PBRT_F(0.75)) {
                            *io_Tr = spec_zero();
                            if (has_mis) *io_r_u = spec_zero();
                            return;
                        }
                        tr_scale *= PBRT_F(4.0);
                        rr_safe = (tr0_max * tr_scale >= PBRT_F(0.05) * avg_w);
                    } else {
                        rr_safe = true;
                    }
                    t_cur = t_next;
                }
            }
        }

        if (stop) break;
        cur_tmin = t_exit;
    }

    *io_Tr = (*io_Tr) * spec_splat(tr_scale);
    if (has_mis)
        *io_r_u = (*io_r_u) * spec_splat(ru_scale);
    return;
}

bool pbrt_medium_nvdb_ratio_track_achrom_acc(const PbrtMedium *m, Ray ray, Float t_max,
                                             PbrtRNG *rng,
                                             CNanoVdbAccessor *acc_d_cache,
                                             SampledSpectrum *io_Tr,
                                             SampledSpectrum *io_r_l,
                                             SampledSpectrum *io_r_u) {
    if (!m || !m->tracking.density || !rng || !io_Tr) return false;
    CNanoVdbAccessor local;
    if (!acc_d_cache) acc_d_cache = &local;
    if (acc_d_cache == &local || acc_d_cache->grid != m->tracking.density)
        c_nanovdb_accessor_init(acc_d_cache, m->tracking.density);
    PbrtTrackingRay seg = pbrt_tracking_ray(ray, t_max);
    pbrt_nvdb_ratio(&m->tracking, &seg, rng, acc_d_cache, io_Tr, io_r_l, io_r_u);
    return true;
}

bool pbrt_medium_nvdb_ratio_track_achrom(const PbrtMedium *m, Ray ray, Float t_max,
                                         PbrtRNG *rng,
                                         SampledSpectrum *io_Tr,
                                         SampledSpectrum *io_r_l,
                                         SampledSpectrum *io_r_u) {
    return pbrt_medium_nvdb_ratio_track_achrom_acc(m, ray, t_max, rng, nullptr,
                                                   io_Tr, io_r_l, io_r_u);
}

/* Instantiate the same event loop with no temperature state in the ordinary
 * kernel. The next distance variate is consumed even on a cell exit. */
PBRT_INLINE i32 nvdb_delta_impl(const PbrtNvdbTracking *tr, const PbrtTrackingRay *ray,
                                Float u, PbrtRNG *restrict rng, CNanoVdbAccessor *restrict acc_d,
                                PbrtTrackingHit *restrict hit, const PbrtMedium *emit,
                                CNanoVdbAccessor *acc_t, PbrtBlackbodyCache *bb_cache,
                                const SampledWavelengths *swl,
                                SampledSpectrum beta, Float emit_base, SampledSpectrum *io_L) {
    hit->rl_scale = PBRT_F(1.0);
    Float st_sc = tr->st_delta;
    if (!(st_sc > 0) || !cf_isfinite(st_sc)) return 0;
    Vec3f o, d;
    NvdbDDA dda;
    if (!nvdb_dda_init(tr, ray, &dda, emit ? &o : nullptr, emit ? &d : nullptr)) return 0;
    Float o_tidx[3], d_tidx[3];
    if (emit) {
        f32 o_f32[3] = { (f32)o.x, (f32)o.y, (f32)o.z };
        f32 d_f32[3] = { (f32)d.x, (f32)d.y, (f32)d.z };
        f32 oi[3], di[3];
        c_nanovdb_world_to_index(emit->nvdb_temperature, o_f32, oi);
        c_nanovdb_world_to_index_dir(emit->nvdb_temperature, d_f32, di);
        for (i32 a = 0; a < 3; ++a) { o_tidx[a] = oi[a]; d_tidx[a] = di[a]; }
    }
    Float p_abs_fac = tr->p_abs, p_sca_fac = tr->p_sca;
    Float cur_tmin = dda.t0, rl_scale = PBRT_F(1.0);
    while (cur_tmin < dda.t1) {
        Float maj_d = tr->voxels[dda.index], t_exit;
        bool stop = nvdb_advance(&dda, &t_exit);

        if (maj_d > PBRT_F(0.0) && cur_tmin < t_exit) {
            Float maj = maj_d * st_sc;
            if (PBRT_LIKELY(maj > PBRT_F(0.0) && cf_isfinite(maj))) {
                Float inv_maj_d = PBRT_F(1.0) / maj_d;
                Float t_cur = cur_tmin;
                for (;;) {
                    Float t_next = t_cur + pbrt_sample_exponential(u, maj);
                    u = pbrt_rng_float(rng);
                    if (!(t_next < t_exit))
                        break;

                    Float ix = cf_fma(t_next, dda.direction[0], dda.origin[0]);
                    Float iy = cf_fma(t_next, dda.direction[1], dda.origin[1]);
                    Float iz = cf_fma(t_next, dda.direction[2], dda.origin[2]);
                    Float d  = c_nanovdb_sample_index_acc_fast(acc_d, ix, iy, iz);
                    if (d <= PBRT_F(0.0)) {
                        /* Pure null-scatter in empty sub-region: sigma_n == sigma_maj -> rl unchanged */
                        t_cur = t_next;
                        continue;
                    }

                    Float u_ev   = pbrt_rng_float(rng);
                    Float d_norm = d * inv_maj_d;
                    Float p_abs  = p_abs_fac * d_norm;
                    Float p_sca  = p_sca_fac * d_norm;

                    if (PBRT_UNLIKELY(emit && p_abs > PBRT_F(0.0))) {
                        Float tx = cf_fma(t_next, d_tidx[0], o_tidx[0]);
                        Float ty = cf_fma(t_next, d_tidx[1], o_tidx[1]);
                        Float tz = cf_fma(t_next, d_tidx[2], o_tidx[2]);
                        Float temp = c_nanovdb_sample_index_acc_fast(acc_t, tx, ty, tz);
                        temp = (temp - emit->temperature_offset) * emit->temperature_scale;
                        if (temp > PBRT_F(100.0)) {
                            SampledSpectrum bb = pbrt_blackbody_cached(temp, true, swl, bb_cache);
                            *io_L = *io_L + beta * bb * spec_splat(p_abs * emit_base);
                        }
                    }

                    Float p_as = p_abs + p_sca;
                    if (PBRT_LIKELY(p_as <= PBRT_F(1.0))) {
                        if (u_ev < p_abs)
                            return 2;
                        if (u_ev < p_as) {
                            if (!(p_sca > PBRT_F(0.0)))
                                return 2;
                            hit->t = t_next * ray->inv_length;
                            hit->rl_scale = rl_scale;
                            return 1;
                        }
                    } else {
                        /* Rare trilinear overshoot above majorant: p_null == 0, normalize over p_as */
                        Float up = u_ev * p_as;
                        if (up < p_abs)
                            return 2;
                        if (!(p_sca > PBRT_F(0.0)))
                            return 2;
                        hit->t = t_next * ray->inv_length;
                        hit->rl_scale = rl_scale;
                        return 1;
                    }

                    /* Null scatter */
                    Float sn_d = maj_d - d;
                    if (!(sn_d > PBRT_F(0.0)))
                        return 2;
                    rl_scale *= maj_d / sn_d;
                    if (!cf_isfinite(rl_scale))
                        return 2;
                    t_cur = t_next;
                }
            }
        }

        if (stop) break;
        cur_tmin = t_exit;
    }

    hit->rl_scale = rl_scale;
    return 0;
}

PBRT_NOINLINE i32 pbrt_nvdb_delta(const PbrtNvdbTracking *tr, const PbrtTrackingRay *ray,
                                   Float u, PbrtRNG *restrict rng, CNanoVdbAccessor *restrict acc,
                                   PbrtTrackingHit *restrict hit) {
    return nvdb_delta_impl(tr, ray, u, rng, acc, hit, nullptr, nullptr, nullptr, nullptr,
                           spec_zero(), 0, nullptr);
}

i32 pbrt_medium_nvdb_delta_track_achrom_acc(const PbrtMedium *m, Ray ray, Float t_max,
                                            Float u_init, PbrtRNG *rng,
                                            CNanoVdbAccessor *acc_d_cache,
                                            CNanoVdbAccessor *acc_t_cache,
                                            PbrtBlackbodyCache *bb_cache,
                                            const SampledWavelengths *swl,
                                            bool allow_emit,
                                            SampledSpectrum beta,
                                            Float inv_ru_avg,
                                            SampledSpectrum *io_L,
                                            Float *out_t,
                                            Float *out_rl_scale,
                                            Float *out_g) {
    if (!m || !m->tracking.density || !rng) return -1;
    PbrtTrackingRay seg = pbrt_tracking_ray(ray, t_max);
    CNanoVdbAccessor local_d, local_t;
    if (!acc_d_cache) acc_d_cache = &local_d;
    if (acc_d_cache == &local_d || acc_d_cache->grid != m->tracking.density)
        c_nanovdb_accessor_init(acc_d_cache, m->tracking.density);
    PbrtTrackingHit hit;
    i32 rc;
    if (allow_emit && m->is_emissive && m->nvdb_temperature &&
        m->le_scale > 0 && m->sigma_a_achrom * m->sigma_scale > 0 && swl && io_L &&
        inv_ru_avg > 0 && cf_isfinite(inv_ru_avg)) {
        if (!acc_t_cache) acc_t_cache = &local_t;
        if (acc_t_cache == &local_t || acc_t_cache->grid != m->nvdb_temperature)
            c_nanovdb_accessor_init(acc_t_cache, m->nvdb_temperature);
        rc = nvdb_delta_impl(&m->tracking, &seg, u_init, rng, acc_d_cache, &hit, m,
                             acc_t_cache, bb_cache, swl, beta, m->le_scale * inv_ru_avg, io_L);
    } else {
        rc = pbrt_nvdb_delta(&m->tracking, &seg, u_init, rng, acc_d_cache, &hit);
    }
    if (rc == 1) {
        if (out_t) *out_t = hit.t;
        if (out_g) *out_g = m->g;
    }
    if (rc != 2 && out_rl_scale) *out_rl_scale = hit.rl_scale;
    return rc;
}

i32 pbrt_medium_nvdb_delta_track_achrom(const PbrtMedium *m, Ray ray, Float t_max,
                                        Float u_init, PbrtRNG *rng,
                                        const SampledWavelengths *swl,
                                        bool allow_emit,
                                        SampledSpectrum beta,
                                        Float inv_ru_avg,
                                        SampledSpectrum *io_L,
                                        Float *out_t,
                                        Float *out_rl_scale,
                                        Float *out_g) {
    PbrtBlackbodyCache bb_cache = {};
    return pbrt_medium_nvdb_delta_track_achrom_acc(m, ray, t_max, u_init, rng,
                                                   nullptr, nullptr, &bb_cache, swl, allow_emit,
                                                   beta, inv_ru_avg, io_L,
                                                   out_t, out_rl_scale, out_g);
}

typedef struct RatioTrackCtx {
    SampledSpectrum Tr;
    SampledSpectrum inv_w;
    PbrtRNG        *rng;
} RatioTrackCtx;

static bool ratio_track_cb(Vec3f p, PbrtMediumProps mp,
                           SampledSpectrum sigma_maj, SampledSpectrum T_maj,
                           void *raw) {
    (void)p;
    RatioTrackCtx *st = (RatioTrackCtx *)raw;
    /* #535 guard: NaN-safe <= 0 check + direct fdiv without reciprocal overflow */
    Float pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > PBRT_F(0.0)) || cf_isinf(pdf)) {
        st->Tr = spec_zero();
        return false;
    }

    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    SampledSpectrum vpdf = spec_splat(pdf);
    st->Tr = (st->Tr * T_maj * sigma_n) / vpdf;
    st->inv_w = (st->inv_w * T_maj * sigma_maj) / vpdf;

    /* Russian roulette matching pbrt-v4 */
    Float w_avg = spec_avg(st->inv_w);
    if (!(w_avg > PBRT_F(0.0)) || spec_is_zero(st->Tr) || spec_has_nan(st->Tr) || spec_has_nan(st->inv_w)) {
        st->Tr = spec_zero();
        return false;
    }
    SampledSpectrum est = st->Tr / spec_splat(w_avg);
    if (spec_max_comp(est) < PBRT_F(0.05)) {
        constexpr Float q = PBRT_F(0.75);
        if (pbrt_rng_float(st->rng) < q) {
            st->Tr = spec_zero();
            return false;
        }
        st->Tr /= spec_splat(PBRT_F(1.0) - q);
    }
    return true;
}

SampledSpectrum pbrt_medium_tr_ratio(const PbrtMedium *m, Ray ray, Float t_max,
                                     PbrtRNG *rng, const SampledWavelengths *swl) {
    if (!m || !rng || !swl) return spec_splat(PBRT_F(1.0));
    RatioTrackCtx st = { spec_splat(PBRT_F(1.0)), spec_splat(PBRT_F(1.0)), rng };
    Float u0 = pbrt_rng_float(rng);
    SampledSpectrum T_rem = pbrt_sample_t_maj(m, ray, t_max, u0, rng, swl, ratio_track_cb, &st);
    if (!(T_rem[0] > PBRT_F(0.0))) {
        st.Tr = spec_zero();
    } else {
        SampledSpectrum vt0 = spec_splat(T_rem[0]);
        st.Tr = (st.Tr * T_rem) / vt0;
        st.inv_w = (st.inv_w * T_rem) / vt0;
    }
    Float w_avg = spec_avg(st.inv_w);
    if (!(w_avg > PBRT_F(0.0)) || spec_has_nan(st.Tr))
        return spec_zero();
    return st.Tr / spec_splat(w_avg);
}

/* ============================================================================
 * 7. PbrtMediumStore
 * ============================================================================ */

void pbrt_medium_store_init(PbrtMediumStore *s) {
    s->items = nullptr;
    s->count = 0;
    s->cap = 0;
}

void pbrt_medium_store_destroy(PbrtMediumStore *s) {
    if (!s) return;
    for (i32 i = 0; i < s->count; ++i)
        pbrt_medium_destroy(&s->items[i]);
    sys_free(s->items);
    s->items = nullptr;
    s->count = 0;
    s->cap = 0;
}

i32 pbrt_medium_store_add(PbrtMediumStore *s, PbrtMedium m) {
    if (s->count >= s->cap) {
        i32 ncap = s->cap ? s->cap * 2 : 8;
        s->items = (PbrtMedium *)sys_realloc(s->items, (usize)ncap * sizeof(PbrtMedium));
        s->cap = ncap;
    }
    i32 id = s->count++;
    s->items[id] = m;
    return id;
}

PbrtMedium *pbrt_medium_store_get(PbrtMediumStore *s, i32 id) {
    if (!s || id < 0 || id >= s->count) return nullptr;
    return &s->items[id];
}

const PbrtMedium *pbrt_medium_store_get_const(const PbrtMediumStore *s, i32 id) {
    if (!s || id < 0 || id >= s->count) return nullptr;
    return &s->items[id];
}
