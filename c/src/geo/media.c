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

PBRT_INLINE f32 rgb_sigmoid_poly_max(RGBSigmoidPoly p) {
    f32 r = f32_max(pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MIN),
                    pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MAX));
    if (p.c0 != 0.0f) {
        f32 lam = -p.c1 / (2.0f * p.c0);
        if (lam >= PBRT_LAMBDA_MIN && lam <= PBRT_LAMBDA_MAX)
            r = f32_max(r, pbrt_sigmoid_poly_eval(p, lam));
    }
    return r;
}

static f32 named_spectrum_max_value(i32 id) {
    f32 mx = 0.0f;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 v = pbrt_named_spectrum_eval(id, PBRT_LAMBDA_MIN + (f32)k);
        if (v > mx) mx = v;
    }
    return mx;
}

PbrtSpecParam pbrt_spec_param_const(f32 v) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_CONSTANT;
    sp.val = v;
    sp.max_val = f32_max(0.0f, v);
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

PbrtSpecParam pbrt_spec_param_blackbody(f32 temp_k) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_BLACKBODY;
    sp.val = temp_k;
    sp.max_val = (temp_k > 0.0f) ? 1.0f : 0.0f;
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
        return pbrt_spec_param_const(0.0f);
    return pbrt_spec_param_named(id);
}

PbrtSpecParam pbrt_spec_param_piecewise(const f32 *pairs, i32 n_floats, bool copy_data) {
    PbrtSpecParam sp = {};
    sp.kind = PBRT_SP_PIECEWISE_LINEAR;
    sp.n_floats = n_floats;
    if (copy_data && pairs && n_floats > 0) {
        f32 *buf = (f32 *)sys_alloc((usize)n_floats * sizeof(f32));
        memcpy(buf, pairs, (usize)n_floats * sizeof(f32));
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
        sp->max_val = f32_max(0.0f, sp->val);
        sp->baked_valid = true;
        break;
    case PBRT_SP_RGB_ALBEDO: {
        const RGBColorSpace *cs = sp_cs(sp);
        sp->cs = cs;
        sp->baked_poly = pbrt_rgb2spec_lookup(cs, sp->rgb);
        sp->baked_scale = 1.0f;
        sp->max_val = rgb_sigmoid_poly_max(sp->baked_poly);
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_RGB_UNBOUNDED: {
        const RGBColorSpace *cs = sp_cs(sp);
        sp->cs = cs;
        Vec3f cl = { f32_max(0.0f, sp->rgb.x), f32_max(0.0f, sp->rgb.y), f32_max(0.0f, sp->rgb.z) };
        f32 m = v3_max_comp(cl);
        f32 sc = 2.0f * m;
        sp->baked_scale = sc;
        if (sc > 0.0f) {
            sp->baked_poly = pbrt_rgb2spec_lookup(cs, v3_scale(cl, 1.0f / sc));
            sp->max_val = sc * rgb_sigmoid_poly_max(sp->baked_poly);
        } else {
            sp->baked_poly = (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
            sp->max_val = 0.0f;
        }
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = sp_cs(sp);
        sp->cs = cs;
        Vec3f cl = { f32_max(0.0f, sp->rgb.x), f32_max(0.0f, sp->rgb.y), f32_max(0.0f, sp->rgb.z) };
        f32 m = v3_max_comp(cl);
        f32 sc = 2.0f * m;
        sp->baked_scale = sc;
        if (sc > 0.0f) {
            sp->baked_poly = pbrt_rgb2spec_lookup(cs, v3_scale(cl, 1.0f / sc));
            f32 ill_max = named_spectrum_max_value(cs->illuminant_id);
            sp->max_val = sc * rgb_sigmoid_poly_max(sp->baked_poly) * ill_max;
        } else {
            sp->baked_poly = (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
            sp->max_val = 0.0f;
        }
        sp->baked_valid = true;
        break;
    }
    case PBRT_SP_BLACKBODY:
        sp->max_val = (sp->val > 0.0f) ? 1.0f : 0.0f;
        sp->baked_valid = true;
        break;
    case PBRT_SP_NAMED:
        sp->max_val = named_spectrum_max_value(sp->named_id);
        sp->baked_valid = true;
        break;
    case PBRT_SP_PIECEWISE_LINEAR: {
        f32 mx = 0.0f;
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
        f32 mx = 0.0f;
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

f32 pbrt_spec_param_eval(const PbrtSpecParam *sp, f32 lambda_nm) {
    if (!sp) return 0.0f;
    switch (sp->kind) {
    case PBRT_SP_CONSTANT:
        return sp->val;
    case PBRT_SP_RGB_ALBEDO:
        if (sp->baked_valid)
            return pbrt_sigmoid_poly_eval(sp->baked_poly, lambda_nm);
        return pbrt_sigmoid_poly_eval(pbrt_rgb2spec_lookup(sp_cs(sp), sp->rgb), lambda_nm);
    case PBRT_SP_RGB_UNBOUNDED:
        if (sp->baked_valid) {
            if (sp->baked_scale <= 0.0f) return 0.0f;
            return sp->baked_scale * pbrt_sigmoid_poly_eval(sp->baked_poly, lambda_nm);
        } else {
            Vec3f cl = { f32_max(0.0f, sp->rgb.x), f32_max(0.0f, sp->rgb.y), f32_max(0.0f, sp->rgb.z) };
            f32 sc = 2.0f * v3_max_comp(cl);
            if (sc <= 0.0f) return 0.0f;
            return sc * pbrt_sigmoid_poly_eval(pbrt_rgb2spec_lookup(sp_cs(sp), v3_scale(cl, 1.0f / sc)), lambda_nm);
        }
    case PBRT_SP_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = sp_cs(sp);
        f32 ill = pbrt_named_spectrum_eval(cs->illuminant_id, lambda_nm);
        if (sp->baked_valid) {
            if (sp->baked_scale <= 0.0f) return 0.0f;
            return sp->baked_scale * pbrt_sigmoid_poly_eval(sp->baked_poly, lambda_nm) * ill;
        }
        Vec3f cl = { f32_max(0.0f, sp->rgb.x), f32_max(0.0f, sp->rgb.y), f32_max(0.0f, sp->rgb.z) };
        f32 sc = 2.0f * v3_max_comp(cl);
        if (sc <= 0.0f) return 0.0f;
        return sc * pbrt_sigmoid_poly_eval(pbrt_rgb2spec_lookup(cs, v3_scale(cl, 1.0f / sc)), lambda_nm) * ill;
    }
    case PBRT_SP_BLACKBODY:
        return pbrt_blackbody_norm(lambda_nm, sp->val);
    case PBRT_SP_NAMED:
        return pbrt_named_spectrum_eval(sp->named_id, lambda_nm);
    case PBRT_SP_PIECEWISE_LINEAR:
        return pbrt_eval_pairs_clamped(sp->pairs, sp->n_floats, lambda_nm);
    case PBRT_SP_DENSE: {
        if (!sp->dense) return 0.0f;
        i32 idx = (i32)c_rintf(lambda_nm) - (i32)PBRT_LAMBDA_MIN;
        if (idx < 0 || idx >= PBRT_N_CIE_SAMPLES) return 0.0f;
        return sp->dense[idx];
    }
    }
    return 0.0f;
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
            if (sp->baked_scale <= 0.0f) return spec_zero();
            return pbrt_sigmoid_poly_sample(sp->baked_poly, swl) * sp->baked_scale;
        }
        return pbrt_rgb_unbounded_sample(sp_cs(sp), sp->rgb, swl);
    case PBRT_SP_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = sp_cs(sp);
        if (sp->baked_valid) {
            if (sp->baked_scale <= 0.0f) return spec_zero();
            SampledSpectrum u = pbrt_sigmoid_poly_sample(sp->baked_poly, swl) * sp->baked_scale;
            return u * pbrt_named_spectrum_sample(cs->illuminant_id, swl);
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

f32 pbrt_spec_param_max_value(const PbrtSpecParam *sp) {
    if (!sp) return 0.0f;
    if (sp->baked_valid) return sp->max_val;
    PbrtSpecParam tmp = *sp;
    tmp.owns_data = false;
    pbrt_spec_param_bake(&tmp);
    return tmp.max_val;
}

f32 pbrt_spec_param_to_photometric(const PbrtSpecParam *sp) {
    if (!sp) return 0.0f;
    /* Match pbrt-v4 SpectrumToPhotometric: RGBIlluminant integrates illuminant only */
    if (sp->kind == PBRT_SP_RGB_ILLUMINANT) {
        const RGBColorSpace *cs = sp_cs(sp);
        f64 sum = 0.0;
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            f32 lam = PBRT_LAMBDA_MIN + (f32)k;
            sum += (f64)pbrt_named_spectrum_eval(cs->illuminant_id, lam) * (f64)g_spec_CIE_Y[k];
        }
        return (f32)sum;
    }
    f64 sum = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        sum += (f64)pbrt_spec_param_eval(sp, lam) * (f64)g_spec_CIE_Y[k];
    }
    return (f32)sum;
}

Vec3f pbrt_spec_param_to_xyz(const PbrtSpecParam *sp) {
    if (!sp) return vec3(0.0f, 0.0f, 0.0f);
    f64 sx = 0.0, sy = 0.0, sz = 0.0;
    for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
        f32 lam = PBRT_LAMBDA_MIN + (f32)k;
        f64 v = (f64)pbrt_spec_param_eval(sp, lam);
        sx += v * (f64)g_spec_CIE_X[k];
        sy += v * (f64)g_spec_CIE_Y[k];
        sz += v * (f64)g_spec_CIE_Z[k];
    }
    f64 inv = 1.0 / (f64)PBRT_CIE_Y_INTEGRAL;
    return vec3((f32)(sx * inv), (f32)(sy * inv), (f32)(sz * inv));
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
    g->voxels = (f32 *)sys_alloc_zero(n * sizeof(f32));
}

void pbrt_majorant_grid_destroy(PbrtMajorantGrid *g) {
    if (!g) return;
    sys_free(g->voxels);
    g->voxels = nullptr;
    g->res[0] = g->res[1] = g->res[2] = 0;
}

bool pbrt_bounds_intersect_t(Bounds3f b, Vec3f ro, Vec3f rd, f32 ray_tmax,
                             f32 *out_t0, f32 *out_t1) {
    if (!c_isfinitef(ro.x) || !c_isfinitef(ro.y) || !c_isfinitef(ro.z) ||
        !c_isfinitef(rd.x) || !c_isfinitef(rd.y) || !c_isfinitef(rd.z) ||
        !(ray_tmax > 0.0f) ||
        !(b.pmin.x <= b.pmax.x && b.pmin.y <= b.pmax.y && b.pmin.z <= b.pmax.z) ||
        (rd.x == 0.0f && rd.y == 0.0f && rd.z == 0.0f)) {
        return false;
    }

    const f32 p0[3] = { b.pmin.x, b.pmin.y, b.pmin.z };
    const f32 p1[3] = { b.pmax.x, b.pmax.y, b.pmax.z };
    const f32 o[3]  = { ro.x, ro.y, ro.z };
    const f32 d[3]  = { rd.x, rd.y, rd.z };

    f32 t0 = 0.0f;
    f32 t1 = ray_tmax;
    for (i32 a = 0; a < 3; ++a) {
        if (d[a] == 0.0f) {
            if (o[a] < p0[a] || o[a] > p1[a])
                return false;
            continue;
        }
        f32 inv_d = 1.0f / d[a];
        f32 t_near = (p0[a] - o[a]) * inv_d;
        f32 t_far  = (p1[a] - o[a]) * inv_d;
        if (c_isnanf(t_near) || c_isnanf(t_far))
            return false;
        if (t_near > t_far) {
            f32 tmp = t_near;
            t_near = t_far;
            t_far = tmp;
        }
        /* Conservative slab bound matching pbrt-v4 Bounds3::IntersectP */
        t_far *= 1.0f + 2.0f * pbrt_gamma(3);
        t0 = t_near > t0 ? t_near : t0;
        t1 = t_far  < t1 ? t_far  : t1;
        if (t0 > t1)
            return false;
    }
    if (!(t0 < t1) || !c_isfinitef(t0))
        return false;
    if (out_t0) *out_t0 = t0;
    if (out_t1) *out_t1 = t1;
    return true;
}

void pbrt_homo_maj_iter_init(PbrtRayMajIter *it, f32 t_min, f32 t_max,
                             SampledSpectrum sigma_maj) {
    memset(it, 0, sizeof(*it));
    it->is_dda = false;
    it->called = !(t_min < t_max);
    it->t_min = t_min;
    it->t_max = t_max;
    it->sigma_t = sigma_maj;
}

void pbrt_dda_maj_iter_init(PbrtRayMajIter *it, Ray ray, f32 t_min, f32 t_max,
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
    if (!(diag.x > 0.0f && diag.y > 0.0f && diag.z > 0.0f)) {
        it->t_min = PBRT_INF;
        it->t_max = -PBRT_INF;
        return;
    }

    Vec3f go = bounds3f_offset(grid->bounds, ray.o);
    Vec3f gd = { ray.d.x / diag.x, ray.d.y / diag.y, ray.d.z / diag.z };
    Vec3f gi = v3_add(go, v3_scale(gd, t_min));

    const f32 gi_a[3] = { gi.x, gi.y, gi.z };
    f32 gd_a[3] = { gd.x, gd.y, gd.z };

    for (i32 axis = 0; axis < 3; ++axis) {
        i32 res = grid->res[axis];
        f32 vpos = c_floorf(gi_a[axis] * (f32)res);
        i32 vidx = c_isnanf(vpos) ? 0 : i32_clamp((i32)vpos, 0, res - 1);
        it->voxel[axis] = vidx;

        if (gd_a[axis] == -0.0f)
            gd_a[axis] = 0.0f;

        if (gd_a[axis] == 0.0f) {
            it->delta_t[axis] = PBRT_INF;
            it->next_crossing_t[axis] = PBRT_INF;
            it->step[axis] = 1;
            it->voxel_limit[axis] = res;
        } else if (gd_a[axis] > 0.0f) {
            it->delta_t[axis] = 1.0f / (gd_a[axis] * (f32)res);
            f32 next_voxel_pos = (f32)(vidx + 1) / (f32)res;
            it->next_crossing_t[axis] = t_min + (next_voxel_pos - gi_a[axis]) / gd_a[axis];
            it->step[axis] = 1;
            it->voxel_limit[axis] = res;
        } else {
            it->delta_t[axis] = 1.0f / (-gd_a[axis] * (f32)res);
            f32 next_voxel_pos = (f32)vidx / (f32)res;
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
    f32 t_voxel_exit = f32_min(it->t_max, it->next_crossing_t[step_axis]);

    f32 max_d = pbrt_majorant_grid_lookup(it->grid, it->voxel[0], it->voxel[1], it->voxel[2]);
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

PBRT_INLINE f32 grid_f32_at(const f32 *vals, i32 nx, i32 ny, i32 nz, i32 x, i32 y, i32 z) {
    if (!vals || x < 0 || x >= nx || y < 0 || y >= ny || z < 0 || z >= nz)
        return 0.0f;
    return vals[((usize)z * (usize)ny + (usize)y) * (usize)nx + (usize)x];
}

static f32 grid_f32_lookup(const f32 *vals, i32 nx, i32 ny, i32 nz, Vec3f p) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return 0.0f;
    f32 sx = c_fmaf(p.x, (f32)nx, -0.5f);
    f32 sy = c_fmaf(p.y, (f32)ny, -0.5f);
    f32 sz = c_fmaf(p.z, (f32)nz, -0.5f);
    f32 fx = c_floorf(sx), fy = c_floorf(sy), fz = c_floorf(sz);
    if (c_isnanf(fx) || c_isnanf(fy) || c_isnanf(fz))
        return 0.0f;
    f32 dx = sx - fx, dy = sy - fy, dz = sz - fz;
    i32 ix = (i32)f32_clamp(fx, -2.0f, (f32)nx + 1.0f);
    i32 iy = (i32)f32_clamp(fy, -2.0f, (f32)ny + 1.0f);
    i32 iz = (i32)f32_clamp(fz, -2.0f, (f32)nz + 1.0f);

    /* Fast interior path */
    if ((u32)ix < (u32)(nx - 1) && (u32)iy < (u32)(ny - 1) && (u32)iz < (u32)(nz - 1)) {
        usize stride_z = (usize)nx * (usize)ny;
        usize base = (usize)iz * stride_z + (usize)iy * (usize)nx + (usize)ix;
        f32 v000 = vals[base];
        f32 v100 = vals[base + 1];
        f32 v010 = vals[base + (usize)nx];
        f32 v110 = vals[base + (usize)nx + 1];
        f32 v001 = vals[base + stride_z];
        f32 v101 = vals[base + stride_z + 1];
        f32 v011 = vals[base + stride_z + (usize)nx];
        f32 v111 = vals[base + stride_z + (usize)nx + 1];
        f32 d00 = f32_lerp(dx, v000, v100);
        f32 d10 = f32_lerp(dx, v010, v110);
        f32 d01 = f32_lerp(dx, v001, v101);
        f32 d11 = f32_lerp(dx, v011, v111);
        return f32_lerp(dz, f32_lerp(dy, d00, d10), f32_lerp(dy, d01, d11));
    }

    f32 d00 = f32_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy, iz),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy, iz));
    f32 d10 = f32_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy + 1, iz),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy + 1, iz));
    f32 d01 = f32_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy, iz + 1),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy, iz + 1));
    f32 d11 = f32_lerp(dx, grid_f32_at(vals, nx, ny, nz, ix, iy + 1, iz + 1),
                           grid_f32_at(vals, nx, ny, nz, ix + 1, iy + 1, iz + 1));
    return f32_lerp(dz, f32_lerp(dy, d00, d10), f32_lerp(dy, d01, d11));
}

static f32 grid_f32_max_value(const f32 *vals, i32 nx, i32 ny, i32 nz, Bounds3f vb) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return 0.0f;
    i32 x0 = i32_max((i32)c_floorf(vb.pmin.x * (f32)nx - 0.5f), 0);
    i32 y0 = i32_max((i32)c_floorf(vb.pmin.y * (f32)ny - 0.5f), 0);
    i32 z0 = i32_max((i32)c_floorf(vb.pmin.z * (f32)nz - 0.5f), 0);
    i32 x1 = i32_min((i32)c_floorf(vb.pmax.x * (f32)nx - 0.5f) + 1, nx - 1);
    i32 y1 = i32_min((i32)c_floorf(vb.pmax.y * (f32)ny - 0.5f) + 1, ny - 1);
    i32 z1 = i32_min((i32)c_floorf(vb.pmax.z * (f32)nz - 0.5f) + 1, nz - 1);

    f32 mx = 0.0f;
    for (i32 z = z0; z <= z1; ++z)
        for (i32 y = y0; y <= y1; ++y)
            for (i32 x = x0; x <= x1; ++x) {
                f32 v = grid_f32_at(vals, nx, ny, nz, x, y, z);
                if (v > mx) mx = v;
            }
    return mx;
}

PBRT_INLINE SampledSpectrum baked_voxel_sample(const PbrtBakedRGBVoxel *v,
                                               const SampledWavelengths *swl) {
    if (v->scale <= 0.0f) return spec_zero();
    f32 sc = v->scale;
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
    f32 sx = c_fmaf(p.x, (f32)nx, -0.5f);
    f32 sy = c_fmaf(p.y, (f32)ny, -0.5f);
    f32 sz = c_fmaf(p.z, (f32)nz, -0.5f);
    f32 fx = c_floorf(sx), fy = c_floorf(sy), fz = c_floorf(sz);
    if (c_isnanf(fx) || c_isnanf(fy) || c_isnanf(fz))
        return spec_zero();
    f32 dx = sx - fx, dy = sy - fy, dz = sz - fz;
    i32 ix = (i32)f32_clamp(fx, -2.0f, (f32)nx + 1.0f);
    i32 iy = (i32)f32_clamp(fy, -2.0f, (f32)ny + 1.0f);
    i32 iz = (i32)f32_clamp(fz, -2.0f, (f32)nz + 1.0f);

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

static f32 grid_rgb_max_value(const PbrtBakedRGBVoxel *vals, i32 nx, i32 ny, i32 nz, Bounds3f vb) {
    if (!vals || nx <= 0 || ny <= 0 || nz <= 0)
        return 0.0f;
    i32 x0 = i32_max((i32)c_floorf(vb.pmin.x * (f32)nx - 0.5f), 0);
    i32 y0 = i32_max((i32)c_floorf(vb.pmin.y * (f32)ny - 0.5f), 0);
    i32 z0 = i32_max((i32)c_floorf(vb.pmin.z * (f32)nz - 0.5f), 0);
    i32 x1 = i32_min((i32)c_floorf(vb.pmax.x * (f32)nx - 0.5f) + 1, nx - 1);
    i32 y1 = i32_min((i32)c_floorf(vb.pmax.y * (f32)ny - 0.5f) + 1, ny - 1);
    i32 z1 = i32_min((i32)c_floorf(vb.pmax.z * (f32)nz - 0.5f) + 1, nz - 1);

    f32 mx = 0.0f;
    for (i32 z = z0; z <= z1; ++z)
        for (i32 y = y0; y <= y1; ++y)
            for (i32 x = x0; x <= x1; ++x) {
                const PbrtBakedRGBVoxel *v =
                    &vals[((usize)z * (usize)ny + (usize)y) * (usize)nx + (usize)x];
                if (v->scale > 0.0f) {
                    f32 mv = v->scale * rgb_sigmoid_poly_max(v->poly);
                    if (mv > mx) mx = mv;
                }
            }
    return mx;
}

static PbrtBakedRGBVoxel *bake_rgb_grid(const RGBColorSpace *cs, const Vec3f *src, usize n) {
    if (!src || n == 0) return nullptr;
    PbrtBakedRGBVoxel *dst = (PbrtBakedRGBVoxel *)sys_alloc(n * sizeof(PbrtBakedRGBVoxel));
    for (usize i = 0; i < n; ++i) {
        Vec3f cl = { f32_max(0.0f, src[i].x), f32_max(0.0f, src[i].y), f32_max(0.0f, src[i].z) };
        f32 m = v3_max_comp(cl);
        f32 sc = 2.0f * m;
        dst[i].scale = sc;
        if (sc > 0.0f) {
            dst[i].poly = pbrt_rgb2spec_lookup(cs, v3_scale(cl, 1.0f / sc));
        } else {
            dst[i].poly = (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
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
    { "Apple", {2.29f, 2.39f, 1.97f}, {0.0030f, 0.0034f, 0.046f} },
    { "Chicken1", {0.15f, 0.21f, 0.38f}, {0.015f, 0.077f, 0.19f} },
    { "Chicken2", {0.19f, 0.25f, 0.32f}, {0.018f, 0.088f, 0.20f} },
    { "Cream", {7.38f, 5.47f, 3.15f}, {0.0002f, 0.0028f, 0.0163f} },
    { "Ketchup", {0.18f, 0.07f, 0.03f}, {0.061f, 0.97f, 1.45f} },
    { "Marble", {2.19f, 2.62f, 3.00f}, {0.0021f, 0.0041f, 0.0071f} },
    { "Potato", {0.68f, 0.70f, 0.55f}, {0.0024f, 0.0090f, 0.12f} },
    { "Skimmilk", {0.70f, 1.22f, 1.90f}, {0.0014f, 0.0025f, 0.0142f} },
    { "Skin1", {0.74f, 0.88f, 1.01f}, {0.032f, 0.17f, 0.48f} },
    { "Skin2", {1.09f, 1.59f, 1.79f}, {0.013f, 0.070f, 0.145f} },
    { "Spectralon", {11.6f, 20.4f, 14.9f}, {0.00f, 0.00f, 0.00f} },
    { "Wholemilk", {2.55f, 3.21f, 3.77f}, {0.0011f, 0.0024f, 0.014f} },
    { "Lowfat Milk", {0.89187f, 1.5136f, 2.532f}, {0.002875f, 0.00575f, 0.0115f} },
    { "Reduced Milk", {2.4858f, 3.1669f, 4.5214f}, {0.0025556f, 0.0051111f, 0.012778f} },
    { "Regular Milk", {4.5513f, 5.8294f, 7.136f}, {0.0015333f, 0.0046f, 0.019933f} },
    { "Espresso", {0.72378f, 0.84557f, 1.0247f}, {4.7984f, 6.5751f, 8.8493f} },
    { "Mint Mocha Coffee", {0.31602f, 0.38538f, 0.48131f}, {3.772f, 5.8228f, 7.82f} },
    { "Lowfat Soy Milk", {0.30576f, 0.34233f, 0.61664f}, {0.0014375f, 0.0071875f, 0.035937f} },
    { "Regular Soy Milk", {0.59223f, 0.73866f, 1.4693f}, {0.0019167f, 0.0095833f, 0.065167f} },
    { "Lowfat Chocolate Milk", {0.64925f, 0.83916f, 1.1057f}, {0.0115f, 0.0368f, 0.1564f} },
    { "Regular Chocolate Milk", {1.4585f, 2.1289f, 2.9527f}, {0.010063f, 0.043125f, 0.14375f} },
    { "Coke", {8.9053e-05f, 8.372e-05f, 0.0f}, {0.10014f, 0.16503f, 0.2468f} },
    { "Pepsi", {6.1697e-05f, 4.2564e-05f, 0.0f}, {0.091641f, 0.14158f, 0.20729f} },
    { "Sprite", {6.0306e-06f, 6.4139e-06f, 6.5504e-06f}, {0.001886f, 0.0018308f, 0.0020025f} },
    { "Gatorade", {0.0024574f, 0.003007f, 0.0037325f}, {0.024794f, 0.019289f, 0.008878f} },
    { "Chardonnay", {1.7982e-05f, 1.3758e-05f, 1.2023e-05f}, {0.010782f, 0.011855f, 0.023997f} },
    { "White Zinfandel", {1.7501e-05f, 1.9069e-05f, 1.288e-05f}, {0.012072f, 0.016184f, 0.019843f} },
    { "Merlot", {2.1129e-05f, 0.0f, 0.0f}, {0.11632f, 0.25191f, 0.29434f} },
    { "Budweiser Beer", {2.4356e-05f, 2.4079e-05f, 1.0564e-05f}, {0.011492f, 0.024911f, 0.057786f} },
    { "Coors Light Beer", {5.0922e-05f, 4.301e-05f, 0.0f}, {0.006164f, 0.013984f, 0.034983f} },
    { "Clorox", {0.0024035f, 0.0031373f, 0.003991f}, {0.0033542f, 0.014892f, 0.026297f} },
    { "Apple Juice", {0.00013612f, 0.00015836f, 0.000227f}, {0.012957f, 0.023741f, 0.052184f} },
    { "Cranberry Juice", {0.00010402f, 0.00011646f, 7.8139e-05f}, {0.039437f, 0.094223f, 0.12426f} },
    { "Grape Juice", {5.382e-05f, 0.0f, 0.0f}, {0.10404f, 0.23958f, 0.29325f} },
    { "Ruby Grapefruit Juice", {0.011002f, 0.010927f, 0.011036f}, {0.085867f, 0.18314f, 0.25262f} },
    { "White Grapefruit Juice", {0.22826f, 0.23998f, 0.32748f}, {0.0138f, 0.018831f, 0.056781f} },
    { "Shampoo", {0.0007176f, 0.0008303f, 0.0009016f}, {0.014107f, 0.045693f, 0.061717f} },
    { "Strawberry Shampoo", {0.00015671f, 0.00015947f, 1.518e-05f}, {0.01449f, 0.05796f, 0.075823f} },
    { "Head & Shoulders Shampoo", {0.023805f, 0.028804f, 0.034306f}, {0.084621f, 0.15688f, 0.20365f} },
    { "Lemon Tea Powder", {0.040224f, 0.045264f, 0.051081f}, {2.4288f, 4.5757f, 7.2127f} },
    { "Orange Powder", {0.00015617f, 0.00017482f, 0.0001762f}, {0.001449f, 0.003441f, 0.007863f} },
    { "Pink Lemonade Powder", {0.00012103f, 0.00013073f, 0.00012528f}, {0.001165f, 0.002366f, 0.003195f} },
    { "Cappuccino Powder", {1.8436f, 2.5851f, 2.1662f}, {35.844f, 49.547f, 61.084f} },
    { "Salt Powder", {0.027333f, 0.032451f, 0.031979f}, {0.28415f, 0.3257f, 0.34148f} },
    { "Sugar Powder", {0.00022272f, 0.00025513f, 0.000271f}, {0.012638f, 0.031051f, 0.050124f} },
    { "Suisse Mocha Powder", {2.7979f, 3.5452f, 4.3365f}, {17.502f, 27.004f, 35.433f} },
    { "Pacific Ocean Surface Water", {0.0001764f, 0.00032095f, 0.00019617f}, {0.031845f, 0.031324f, 0.030147f} }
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

static bool spec_param_is_achromatic(const PbrtSpecParam *sp, f32 *out_val) {
    if (!sp) {
        if (out_val) *out_val = 0.0f;
        return true;
    }
    if (sp->kind == PBRT_SP_CONSTANT) {
        if (out_val) *out_val = sp->val;
        return true;
    }
    if (sp->kind == PBRT_SP_BLACKBODY)
        return false;

    f32 mn = PBRT_INF, mx = -PBRT_INF;
    for (i32 i = 0; i < 16; ++i) {
        f32 lam = 360.0f + (f32)i * ((830.0f - 360.0f) / 15.0f);
        f32 v = pbrt_spec_param_eval(sp, lam);
        if (!c_isfinitef(v) || v < 0.0f) return false;
        if (v < mn) mn = v;
        if (v > mx) mx = v;
    }
    if (mx == 0.0f) {
        if (out_val) *out_val = 0.0f;
        return true;
    }
    if ((mx - mn) <= 1e-4f * mx) {
        if (out_val) *out_val = 0.5f * (mn + mx);
        return true;
    }
    return false;
}

static void medium_detect_achromatic(PbrtMedium *m) {
    f32 sa_v = 0.0f, ss_v = 0.0f;
    if (spec_param_is_achromatic(&m->sigma_a, &sa_v) &&
        spec_param_is_achromatic(&m->sigma_s, &ss_v)) {
        m->is_achromatic  = true;
        m->sigma_a_achrom = sa_v;
        m->sigma_s_achrom = ss_v;
    } else {
        m->is_achromatic  = false;
        m->sigma_a_achrom = 0.0f;
        m->sigma_s_achrom = 0.0f;
    }
}

void pbrt_medium_init_homogeneous(PbrtMedium *m, PbrtSpecParam sigma_a, PbrtSpecParam sigma_s,
                                  f32 sigma_scale, PbrtSpecParam Le, f32 le_scale, f32 g) {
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
    m->is_emissive = (le_scale > 0.0f) && (pbrt_spec_param_max_value(&m->Le) > 0.0f);
}

void pbrt_medium_init_uniform_grid(PbrtMedium *m, Transform render_from_medium, Bounds3f bounds,
                                   PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, f32 sigma_scale,
                                   f32 g, i32 nx, i32 ny, i32 nz, const f32 *density,
                                   const f32 *temperature, f32 temp_offset, f32 temp_scale,
                                   PbrtSpecParam Le, const f32 *le_scale_grid,
                                   i32 le_nx, i32 le_ny, i32 le_nz, f32 le_scale,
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
        m->density_grid = (f32 *)sys_alloc(nvox * sizeof(f32));
        memcpy(m->density_grid, density, nvox * sizeof(f32));
    }
    if (temperature) {
        m->temperature_grid = (f32 *)sys_alloc(nvox * sizeof(f32));
        memcpy(m->temperature_grid, temperature, nvox * sizeof(f32));
    }
    if (le_scale_grid && le_nx > 0 && le_ny > 0 && le_nz > 0) {
        usize nle = (usize)le_nx * (usize)le_ny * (usize)le_nz;
        m->le_scale_grid = (f32 *)sys_alloc(nle * sizeof(f32));
        memcpy(m->le_scale_grid, le_scale_grid, nle * sizeof(f32));
        m->le_nx = le_nx;
        m->le_ny = le_ny;
        m->le_nz = le_nz;
    }

    m->is_emissive = (m->temperature_grid != nullptr) ||
                     ((le_scale > 0.0f) && (pbrt_spec_param_max_value(&m->Le) > 0.0f));

    i32 mr = maj_res > 0 ? maj_res : 16;
    pbrt_majorant_grid_init(&m->majorant_grid, bounds, mr, mr, mr);
    for (i32 z = 0; z < mr; ++z)
        for (i32 y = 0; y < mr; ++y)
            for (i32 x = 0; x < mr; ++x) {
                Bounds3f vb = pbrt_majorant_grid_voxel_bounds(&m->majorant_grid, x, y, z);
                f32 mv = grid_f32_max_value(m->density_grid, m->nx, m->ny, m->nz, vb);
                pbrt_majorant_grid_set(&m->majorant_grid, x, y, z, mv);
            }
}

bool pbrt_medium_init_nanovdb(PbrtMedium *m, Transform render_from_medium,
                              CNanoVdbGrid *density_grid, bool owns_density,
                              CNanoVdbGrid *temperature_grid, bool owns_temperature,
                              PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, f32 sigma_scale,
                              f32 g, f32 le_scale, f32 temp_offset, f32 temp_scale) {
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
    m->is_emissive = (temperature_grid != nullptr) && (le_scale > 0.0f);

    f32 dmin[3], dmax[3];
    c_nanovdb_world_bounds(density_grid, dmin, dmax);
    Bounds3f d_bounds = { { dmin[0], dmin[1], dmin[2] }, { dmax[0], dmax[1], dmax[2] } };
    Bounds3f u_bounds = d_bounds;

    bool expanded = false;
    if (temperature_grid) {
        f32 tmin[3], tmax[3];
        c_nanovdb_world_bounds(temperature_grid, tmin, tmax);
        Bounds3f t_bounds = { { tmin[0], tmin[1], tmin[2] }, { tmax[0], tmax[1], tmax[2] } };
        u_bounds = bounds3f_union(d_bounds, t_bounds);
        expanded = (u_bounds.pmin.x != d_bounds.pmin.x || u_bounds.pmin.y != d_bounds.pmin.y ||
                    u_bounds.pmin.z != d_bounds.pmin.z || u_bounds.pmax.x != d_bounds.pmax.x ||
                    u_bounds.pmax.y != d_bounds.pmax.y || u_bounds.pmax.z != d_bounds.pmax.z);
    }

    m->bounds = u_bounds;
    constexpr i32 RES = 64;
    pbrt_majorant_grid_init(&m->majorant_grid, u_bounds, RES, RES, RES);

    if (!expanded) {
        c_nanovdb_build_majorant(density_grid, RES, RES, RES, m->majorant_grid.voxels);
    } else {
        /* Build 64^3 majorant over density bounds via c_nanovdb_build_majorant, then conservatively
         * remap onto union bounds so every cell intersecting density_bounds bounds all overlapping cells. */
        f32 *tmp = (f32 *)sys_alloc_zero((usize)RES * (usize)RES * (usize)RES * sizeof(f32));
        c_nanovdb_build_majorant(density_grid, RES, RES, RES, tmp);
        Vec3f d_diag = bounds3f_diagonal(d_bounds);
        bool valid_d = (d_diag.x > 0.0f && d_diag.y > 0.0f && d_diag.z > 0.0f);
        for (i32 z = 0; z < RES; ++z) {
            f32 wz0 = f32_lerp((f32)z / (f32)RES, u_bounds.pmin.z, u_bounds.pmax.z);
            f32 wz1 = f32_lerp((f32)(z + 1) / (f32)RES, u_bounds.pmin.z, u_bounds.pmax.z);
            for (i32 y = 0; y < RES; ++y) {
                f32 wy0 = f32_lerp((f32)y / (f32)RES, u_bounds.pmin.y, u_bounds.pmax.y);
                f32 wy1 = f32_lerp((f32)(y + 1) / (f32)RES, u_bounds.pmin.y, u_bounds.pmax.y);
                for (i32 x = 0; x < RES; ++x) {
                    f32 wx0 = f32_lerp((f32)x / (f32)RES, u_bounds.pmin.x, u_bounds.pmax.x);
                    f32 wx1 = f32_lerp((f32)(x + 1) / (f32)RES, u_bounds.pmin.x, u_bounds.pmax.x);
                    if (!valid_d || wx1 < d_bounds.pmin.x || wx0 > d_bounds.pmax.x ||
                        wy1 < d_bounds.pmin.y || wy0 > d_bounds.pmax.y ||
                        wz1 < d_bounds.pmin.z || wz0 > d_bounds.pmax.z) {
                        continue;
                    }
                    i32 tx0 = i32_clamp((i32)c_floorf((wx0 - d_bounds.pmin.x) / d_diag.x * (f32)RES), 0, RES - 1);
                    i32 tx1 = i32_clamp((i32)c_floorf((wx1 - d_bounds.pmin.x) / d_diag.x * (f32)RES), 0, RES - 1);
                    i32 ty0 = i32_clamp((i32)c_floorf((wy0 - d_bounds.pmin.y) / d_diag.y * (f32)RES), 0, RES - 1);
                    i32 ty1 = i32_clamp((i32)c_floorf((wy1 - d_bounds.pmin.y) / d_diag.y * (f32)RES), 0, RES - 1);
                    i32 tz0 = i32_clamp((i32)c_floorf((wz0 - d_bounds.pmin.z) / d_diag.z * (f32)RES), 0, RES - 1);
                    i32 tz1 = i32_clamp((i32)c_floorf((wz1 - d_bounds.pmin.z) / d_diag.z * (f32)RES), 0, RES - 1);
                    f32 mx = 0.0f;
                    for (i32 tz = tz0; tz <= tz1; ++tz)
                        for (i32 ty = ty0; ty <= ty1; ++ty)
                            for (i32 tx = tx0; tx <= tx1; ++tx) {
                                f32 v = tmp[(usize)tx + (usize)RES * ((usize)ty + (usize)RES * (usize)tz)];
                                if (v > mx) mx = v;
                            }
                    pbrt_majorant_grid_set(&m->majorant_grid, x, y, z, mx);
                }
            }
        }
        sys_free(tmp);
    }
    return true;
}

bool pbrt_medium_init_nanovdb_file(PbrtMedium *m, Transform render_from_medium,
                                   const char *filename, const char *density_name,
                                   const char *temperature_name,
                                   PbrtSpecParam sigma_a, PbrtSpecParam sigma_s, f32 sigma_scale,
                                   f32 g, f32 le_scale, f32 temp_offset, f32 temp_scale) {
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
                               const Vec3f *sigma_a_rgb, const Vec3f *sigma_s_rgb, f32 sigma_scale,
                               const Vec3f *le_rgb, f32 le_scale, f32 g, i32 maj_res) {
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

    m->is_emissive = (m->rgb_le != nullptr) && (le_scale > 0.0f);

    i32 mr = maj_res > 0 ? maj_res : 16;
    pbrt_majorant_grid_init(&m->majorant_grid, bounds, mr, mr, mr);
    for (i32 z = 0; z < mr; ++z)
        for (i32 y = 0; y < mr; ++y)
            for (i32 x = 0; x < mr; ++x) {
                Bounds3f vb = pbrt_majorant_grid_voxel_bounds(&m->majorant_grid, x, y, z);
                f32 ma = m->rgb_sigma_a ? grid_rgb_max_value(m->rgb_sigma_a, m->nx, m->ny, m->nz, vb) : 1.0f;
                f32 ms = m->rgb_sigma_s ? grid_rgb_max_value(m->rgb_sigma_s, m->nx, m->ny, m->nz, vb) : 1.0f;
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
    PbrtMediumProps out = { spec_zero(), spec_zero(), spec_zero(), 0.0f };
    if (!m) return out;
    out.g = m->g;

    switch (m->kind) {
    case PBRT_MEDIUM_HOMOGENEOUS: {
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        out.sigma_a = pbrt_spec_param_sample(&m->sigma_a, swl) * sc;
        out.sigma_s = pbrt_spec_param_sample(&m->sigma_s, swl) * sc;
        if (m->is_emissive)
            out.Le = pbrt_spec_param_sample(&m->Le, swl) * spec_splat(m->le_scale);
        return out;
    }

    case PBRT_MEDIUM_UNIFORM_GRID: {
        Vec3f pm = xf_inv_point(&m->render_from_medium, p);
        Vec3f po = bounds3f_offset(m->bounds, pm);
        f32 d = grid_f32_lookup(m->density_grid, m->nx, m->ny, m->nz, po);
        if (d < 0.0f) d = 0.0f;
        SampledSpectrum sc = spec_splat(m->sigma_scale * d);
        out.sigma_a = pbrt_spec_param_sample(&m->sigma_a, swl) * sc;
        out.sigma_s = pbrt_spec_param_sample(&m->sigma_s, swl) * sc;

        if (m->is_emissive) {
            f32 scale = m->le_scale_grid
                            ? grid_f32_lookup(m->le_scale_grid, m->le_nx, m->le_ny, m->le_nz, po) * m->le_scale
                            : m->le_scale;
            if (scale > 0.0f) {
                if (m->temperature_grid) {
                    f32 temp = grid_f32_lookup(m->temperature_grid, m->nx, m->ny, m->nz, po);
                    temp = (temp - m->temperature_offset) * m->temperature_scale;
                    if (temp > 100.0f)
                        out.Le = spec_splat(scale) * pbrt_blackbody_sample(temp, true, swl);
                } else {
                    out.Le = spec_splat(scale) * pbrt_spec_param_sample(&m->Le, swl);
                }
            }
        }
        return out;
    }

    case PBRT_MEDIUM_NANOVDB: {
        Vec3f pm = xf_inv_point(&m->render_from_medium, p);
        f32 pw[3] = { pm.x, pm.y, pm.z };
        f32 d = m->nvdb_density ? c_nanovdb_sample_world(m->nvdb_density, pw) : 0.0f;
        if (d < 0.0f) d = 0.0f;
        if (d > 0.0f) {
            SampledSpectrum sc = spec_splat(m->sigma_scale * d);
            out.sigma_a = pbrt_spec_param_sample(&m->sigma_a, swl) * sc;
            out.sigma_s = pbrt_spec_param_sample(&m->sigma_s, swl) * sc;
        }
        if (m->nvdb_temperature && m->le_scale > 0.0f) {
            f32 temp = c_nanovdb_sample_world(m->nvdb_temperature, pw);
            temp = (temp - m->temperature_offset) * m->temperature_scale;
            if (temp > 100.0f)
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
                                : spec_splat(1.0f));
        out.sigma_s = sc * (m->rgb_sigma_s
                                ? grid_rgb_lookup(m->rgb_sigma_s, m->nx, m->ny, m->nz, po, swl)
                                : spec_splat(1.0f));
        if (m->rgb_le && m->le_scale > 0.0f) {
            const RGBColorSpace *cs = m->rgb_cs ? m->rgb_cs : pbrt_colorspace_get(PBRT_CS_SRGB);
            SampledSpectrum raw = grid_rgb_lookup(m->rgb_le, m->nx, m->ny, m->nz, po, swl);
            out.Le = spec_splat(m->le_scale) * raw * pbrt_named_spectrum_sample(cs->illuminant_id, swl);
        }
        return out;
    }
    }
    return out;
}

void pbrt_medium_sample_ray(const PbrtMedium *m, Ray ray, f32 t_max,
                            const SampledWavelengths *swl, PbrtRayMajIter *out_iter) {
    if (!m || !out_iter) {
        if (out_iter) pbrt_homo_maj_iter_init(out_iter, PBRT_INF, -PBRT_INF, spec_zero());
        return;
    }

    switch (m->kind) {
    case PBRT_MEDIUM_HOMOGENEOUS: {
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        SampledSpectrum sa = pbrt_spec_param_sample(&m->sigma_a, swl) * sc;
        SampledSpectrum ss = pbrt_spec_param_sample(&m->sigma_s, swl) * sc;
        pbrt_homo_maj_iter_init(out_iter, 0.0f, t_max, sa + ss);
        return;
    }

    case PBRT_MEDIUM_UNIFORM_GRID:
    case PBRT_MEDIUM_NANOVDB: {
        Ray ray_m = xf_inv_ray(&m->render_from_medium, ray);
        f32 t0 = 0.0f, t1 = 0.0f;
        if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1)) {
            pbrt_homo_maj_iter_init(out_iter, PBRT_INF, -PBRT_INF, spec_zero());
            return;
        }
        SampledSpectrum sc = spec_splat(m->sigma_scale);
        SampledSpectrum sa = pbrt_spec_param_sample(&m->sigma_a, swl) * sc;
        SampledSpectrum ss = pbrt_spec_param_sample(&m->sigma_s, swl) * sc;
        pbrt_dda_maj_iter_init(out_iter, ray_m, t0, t1, &m->majorant_grid, sa + ss);
        return;
    }

    case PBRT_MEDIUM_RGB_GRID: {
        Ray ray_m = xf_inv_ray(&m->render_from_medium, ray);
        f32 t0 = 0.0f, t1 = 0.0f;
        if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1)) {
            pbrt_homo_maj_iter_init(out_iter, PBRT_INF, -PBRT_INF, spec_zero());
            return;
        }
        pbrt_dda_maj_iter_init(out_iter, ray_m, t0, t1, &m->majorant_grid, spec_splat(1.0f));
        return;
    }
    }
}

PBRT_INLINE SampledSpectrum safe_exp_neg_tau(f32 dt, SampledSpectrum sigma) {
    if (!(dt > 0.0f)) return spec_splat(1.0f);
    if (c_isinff(dt)) dt = PBRT_FLOAT_MAX;
    /* #535 guard: avoid 0 * Inf = NaN and NaN propagation */
    SampledSpectrum arg = {
        (sigma[0] > 0.0f) ? (-dt * sigma[0]) : 0.0f,
        (sigma[1] > 0.0f) ? (-dt * sigma[1]) : 0.0f,
        (sigma[2] > 0.0f) ? (-dt * sigma[2]) : 0.0f,
        (sigma[3] > 0.0f) ? (-dt * sigma[3]) : 0.0f
    };
    return spec_fast_exp(arg);
}

SampledSpectrum pbrt_sample_t_maj(const PbrtMedium *m, Ray ray, f32 t_max,
                                  f32 u, PbrtRNG *rng,
                                  const SampledWavelengths *swl,
                                  PbrtSampleTMajCb cb, void *ctx) {
    if (!m || !cb) return spec_splat(1.0f);

    f32 dir_len = v3_len(ray.d);
    if (!(dir_len > 0.0f) || !c_isfinitef(dir_len) || !(t_max > 0.0f))
        return spec_splat(1.0f);

    t_max = c_isinff(t_max) ? PBRT_INF : (t_max * dir_len);
    ray.d = v3_scale(ray.d, 1.0f / dir_len);

    /* Hoist medium-space ray, base spectra, and NanoVDB ReadAccessors ONCE per ray */
    bool is_nvdb = (m->kind == PBRT_MEDIUM_NANOVDB);
    CNanoVdbAccessor acc_d = {};
    CNanoVdbAccessor acc_t = {};
    f32 o_didx[3] = { 0.0f, 0.0f, 0.0f }, d_didx[3] = { 0.0f, 0.0f, 0.0f };
    f32 o_tidx[3] = { 0.0f, 0.0f, 0.0f }, d_tidx[3] = { 0.0f, 0.0f, 0.0f };
    SampledSpectrum sa_base = spec_zero(), ss_base = spec_zero();
    PbrtRayMajIter iter;

    if (is_nvdb) {
        Ray ray_m = xf_inv_ray(&m->render_from_medium, ray);
        f32 t0 = 0.0f, t1 = 0.0f;
        if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1))
            return spec_splat(1.0f);
        if (m->is_achromatic) {
            sa_base = spec_splat(m->sigma_a_achrom * m->sigma_scale);
            ss_base = spec_splat(m->sigma_s_achrom * m->sigma_scale);
        } else {
            SampledSpectrum sc = spec_splat(m->sigma_scale);
            sa_base = pbrt_spec_param_sample(&m->sigma_a, swl) * sc;
            ss_base = pbrt_spec_param_sample(&m->sigma_s, swl) * sc;
        }
        pbrt_dda_maj_iter_init(&iter, ray_m, t0, t1, &m->majorant_grid, sa_base + ss_base);
        f32 ow[3] = { ray_m.o.x, ray_m.o.y, ray_m.o.z };
        f32 dw[3] = { ray_m.d.x, ray_m.d.y, ray_m.d.z };
        if (m->nvdb_density) {
            c_nanovdb_accessor_init(&acc_d, m->nvdb_density);
            c_nanovdb_world_to_index(m->nvdb_density, ow, o_didx);
            c_nanovdb_world_to_index_dir(m->nvdb_density, dw, d_didx);
        }
        if (m->nvdb_temperature && m->le_scale > 0.0f) {
            c_nanovdb_accessor_init(&acc_t, m->nvdb_temperature);
            c_nanovdb_world_to_index(m->nvdb_temperature, ow, o_tidx);
            c_nanovdb_world_to_index_dir(m->nvdb_temperature, dw, d_tidx);
        }
    } else {
        pbrt_medium_sample_ray(m, ray, t_max, swl, &iter);
    }

    SampledSpectrum T_maj = spec_splat(1.0f);
    PbrtRayMajSeg seg;
    while (pbrt_ray_maj_next(&iter, &seg)) {
        if (!(seg.t_max > seg.t_min))
            continue;

        /* #535 guard: zero, negative, or NaN hero majorant skips exponential sampling */
        if (!(seg.sigma_maj[0] > 0.0f)) {
            T_maj *= safe_exp_neg_tau(seg.t_max - seg.t_min, seg.sigma_maj);
            continue;
        }

        f32 t_min = seg.t_min;
        for (;;) {
            /* #535 guard: direct fdiv (-log(1-u) / sigma_maj[0]) avoids reciprocal overflow */
            f32 u_c = (u >= 0.0f) ? f32_min(u, PBRT_ONE_MINUS_EPS) : 0.0f;
            f32 dt_exp = -c_logf(1.0f - u_c) / seg.sigma_maj[0];
            f32 t = t_min + dt_exp;
            if (t == t_min && dt_exp > 0.0f)
                t = pbrt_next_float_up(t_min);
            u = pbrt_rng_f32(rng);

            if (t < seg.t_max) {
                T_maj *= safe_exp_neg_tau(t - t_min, seg.sigma_maj);
                /* #535 guard: if T_maj[0] underflowed to 0 or NaN, terminate cleanly */
                if (!(T_maj[0] > 0.0f))
                    return spec_zero();
                Vec3f p = ray_at(ray, t);
                PbrtMediumProps mp;
                if (is_nvdb) {
                    mp.sigma_a = spec_zero();
                    mp.sigma_s = spec_zero();
                    mp.Le      = spec_zero();
                    mp.g       = m->g;
                    if (m->nvdb_density) {
                        f32 ix = c_fmaf(t, d_didx[0], o_didx[0]);
                        f32 iy = c_fmaf(t, d_didx[1], o_didx[1]);
                        f32 iz = c_fmaf(t, d_didx[2], o_didx[2]);
                        f32 d  = c_nanovdb_sample_index_acc(&acc_d, ix, iy, iz);
                        if (d > 0.0f) {
                            SampledSpectrum vd = spec_splat(d);
                            mp.sigma_a = sa_base * vd;
                            mp.sigma_s = ss_base * vd;
                        }
                    }
                    if (m->nvdb_temperature && m->le_scale > 0.0f) {
                        f32 tx = c_fmaf(t, d_tidx[0], o_tidx[0]);
                        f32 ty = c_fmaf(t, d_tidx[1], o_tidx[1]);
                        f32 tz = c_fmaf(t, d_tidx[2], o_tidx[2]);
                        f32 temp = c_nanovdb_sample_index_acc(&acc_t, tx, ty, tz);
                        temp = (temp - m->temperature_offset) * m->temperature_scale;
                        if (temp > 100.0f)
                            mp.Le = spec_splat(m->le_scale) * pbrt_blackbody_sample(temp, true, swl);
                    }
                } else {
                    mp = pbrt_medium_sample_point(m, p, swl);
                }
                if (!cb(p, mp, seg.sigma_maj, T_maj, ctx))
                    return spec_splat(1.0f);
                T_maj = spec_splat(1.0f);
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

/* Branchless positive-normal -log(1 - u) for u in [0, 1 - eps] (zero divs, max err < 2.7e-6) */
PBRT_INLINE f32 nvdb_fast_neg_log1m(f32 u) {
    f32 x = 1.0f - f32_min(f32_max(u, 0.0f), PBRT_ONE_MINUS_EPS);
    u32 bits = f32_to_u32(x);
    i32 e0   = (i32)(bits >> 23) - 127;
    u32 mb0  = (bits & 0x007FFFFFu) | 0x3F800000u;
    bool ge  = (mb0 >= 0x3FB504F3u);
    i32 e    = e0 + (i32)ge;
    u32 mb   = mb0 - (ge ? 0x00800000u : 0u);
    f32 m    = u32_to_f32(mb);
    f32 f    = m - 1.0f;
    f32 f2   = f * f;
    f32 f4   = f2 * f2;
    f32 q01  = c_fmaf(f, -0.24953630f, 0.33331335f);
    f32 q23  = c_fmaf(f, -0.18328801f, 0.20191112f);
    f32 q03  = c_fmaf(q23, f2, q01);
    f32 q    = c_fmaf(f4, 0.12941428f, q03);
    f32 lm   = c_fmaf(f2, c_fmaf(f, q, -0.5f), f);
    f32 neg  = -c_fmaf((f32)e, 0.69314718056f, lm);
    return neg > 0.0f ? neg : 0.0f;
}

bool pbrt_medium_nvdb_ratio_track_achrom_acc(const PbrtMedium *m, Ray ray, f32 t_max,
                                             PbrtRNG *rng,
                                             CNanoVdbAccessor *acc_d_cache,
                                             SampledSpectrum *io_Tr,
                                             SampledSpectrum *io_r_l,
                                             SampledSpectrum *io_r_u) {
    if (!m || m->kind != PBRT_MEDIUM_NANOVDB || !m->is_achromatic ||
        !m->nvdb_density || !m->majorant_grid.voxels || !rng || !io_Tr)
        return false;

    f32 dir_len = v3_len(ray.d);
    if (!(dir_len > 0.0f) || !c_isfinitef(dir_len) || !(t_max > 0.0f))
        return true;

    f32 st_sc = (m->sigma_a_achrom + m->sigma_s_achrom) * m->sigma_scale;
    if (!(st_sc > 0.0f) || !c_isfinitef(st_sc))
        return true;

    f32 tr0_max = spec_max_comp(*io_Tr);
    if (!(tr0_max > 0.0f) || spec_has_nan(*io_Tr)) {
        *io_Tr = spec_zero();
        return true;
    }
    bool has_mis = (io_r_l != nullptr && io_r_u != nullptr);
    f32 rl0_avg = has_mis ? spec_avg(*io_r_l) : 1.0f;
    f32 ru0_avg = has_mis ? spec_avg(*io_r_u) : 0.0f;
    if (has_mis && (spec_has_nan(*io_r_l) || spec_has_nan(*io_r_u))) {
        *io_Tr = spec_zero();
        return true;
    }

    t_max = c_isinff(t_max) ? PBRT_INF : (t_max * dir_len);
    ray.d = v3_scale(ray.d, 1.0f / dir_len);

    Ray ray_m = xf_inv_ray(&m->render_from_medium, ray);
    f32 t0 = 0.0f, t1 = 0.0f;
    if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max, &t0, &t1))
        return true;

    Vec3f diag = bounds3f_diagonal(m->bounds);
    if (!(diag.x > 0.0f && diag.y > 0.0f && diag.z > 0.0f))
        return true;

    /* Setup register-resident 3D DDA over majorant grid */
    const i32 rx = m->majorant_grid.res[0];
    const i32 ry = m->majorant_grid.res[1];
    const i32 rz = m->majorant_grid.res[2];
    const f32 *maj_voxels = m->majorant_grid.voxels;

    f32 inv_diag[3] = { 1.0f / diag.x, 1.0f / diag.y, 1.0f / diag.z };
    f32 go[3] = {
        (ray_m.o.x - m->bounds.pmin.x) * inv_diag[0],
        (ray_m.o.y - m->bounds.pmin.y) * inv_diag[1],
        (ray_m.o.z - m->bounds.pmin.z) * inv_diag[2]
    };
    f32 gd[3] = {
        ray_m.d.x * inv_diag[0],
        ray_m.d.y * inv_diag[1],
        ray_m.d.z * inv_diag[2]
    };
    f32 gi[3] = {
        c_fmaf(t0, gd[0], go[0]),
        c_fmaf(t0, gd[1], go[1]),
        c_fmaf(t0, gd[2], go[2])
    };

    const bool is64 = (rx == 64 && ry == 64 && rz == 64);
    i32 res_arr[3] = { rx, ry, rz };
    i32 vox[3], step[3], lim[3];
    f32 next_t[3], delta_t[3];
    for (i32 a = 0; a < 3; ++a) {
        f32 inv_r = is64 ? (1.0f / 64.0f) : (1.0f / (f32)res_arr[a]);
        vox[a] = i32_clamp((i32)c_floorf(gi[a] * (f32)res_arr[a]), 0, res_arr[a] - 1);
        if (gd[a] == 0.0f) {
            delta_t[a] = PBRT_INF;
            next_t[a]  = PBRT_INF;
            step[a]    = 0;
            lim[a]     = -1;
        } else if (gd[a] > 0.0f) {
            f32 inv_gd = 1.0f / gd[a];
            delta_t[a] = inv_r * inv_gd;
            next_t[a]  = c_fmaf((f32)(vox[a] + 1) * inv_r - gi[a], inv_gd, t0);
            step[a]    = 1;
            lim[a]     = res_arr[a];
        } else {
            f32 inv_gd = 1.0f / gd[a];
            delta_t[a] = -inv_r * inv_gd;
            next_t[a]  = c_fmaf((f32)vox[a] * inv_r - gi[a], inv_gd, t0);
            step[a]    = -1;
            lim[a]     = -1;
        }
    }

    /* Setup affine ray-to-index stepping + persistent or stack ReadAccessor */
    f32 ow[3] = { ray_m.o.x, ray_m.o.y, ray_m.o.z };
    f32 dw[3] = { ray_m.d.x, ray_m.d.y, ray_m.d.z };
    f32 o_idx[3], d_idx[3];
    c_nanovdb_world_to_index(m->nvdb_density, ow, o_idx);
    c_nanovdb_world_to_index_dir(m->nvdb_density, dw, d_idx);
    CNanoVdbAccessor acc_local;
    CNanoVdbAccessor *acc_d = acc_d_cache ? acc_d_cache : &acc_local;
    if (PBRT_UNLIKELY(!acc_d_cache || acc_d->grid != m->nvdb_density))
        c_nanovdb_accessor_init(acc_d, m->nvdb_density);

    f32 inv_st   = 1.0f / st_sc;
    f32 cur_tmin = t0;
    f32 tr_scale = 1.0f;
    f32 ru_scale = 1.0f;
    bool rr_safe = (rl0_avg + ru0_avg > 0.0f) && (tr0_max >= 0.05f * (rl0_avg + ru0_avg));
    f32 u = pbrt_rng_f32(rng);

    const isize stride[3] = {
        (isize)step[0],
        is64 ? ((isize)step[1] << 6)  : ((isize)step[1] * (isize)rx),
        is64 ? ((isize)step[2] << 12) : ((isize)step[2] * (isize)rx * (isize)ry)
    };
    isize vox_idx = is64
        ? ((isize)vox[0] | ((isize)vox[1] << 6) | ((isize)vox[2] << 12))
        : ((isize)vox[0] + (isize)rx * ((isize)vox[1] + (isize)ry * (isize)vox[2]));

    while (cur_tmin < t1) {
        i32 axis = (next_t[0] < next_t[1])
                       ? ((next_t[0] < next_t[2]) ? 0 : 2)
                       : ((next_t[1] < next_t[2]) ? 1 : 2);
        f32 nt = next_t[axis];
        f32 t_exit = f32_min(t1, nt);

        f32 maj_d = maj_voxels[vox_idx];

        /* Advance DDA state */
        vox[axis] += step[axis];
        vox_idx   += stride[axis];
        next_t[axis] += delta_t[axis];
        bool stop = (nt >= t1) || (vox[axis] == lim[axis]);

        if (maj_d > 0.0f && cur_tmin < t_exit) {
            f32 maj = maj_d * st_sc;
            if (PBRT_LIKELY(maj > 0.0f && c_isfinitef(maj))) {
                f32 inv_maj_d = 1.0f / maj_d;
                f32 inv_maj   = inv_maj_d * inv_st;
                bool use_inv  = c_isfinitef(inv_maj);
                f32 t_cur = cur_tmin;
                for (;;) {
                    f32 neg_log = nvdb_fast_neg_log1m(u);
                    f32 dt_exp  = use_inv ? (neg_log * inv_maj) : (neg_log / maj);
                    f32 t_next  = t_cur + dt_exp;
                    if (PBRT_UNLIKELY(t_next == t_cur && dt_exp > 0.0f))
                        t_next = pbrt_next_float_up(t_cur);
                    u = pbrt_rng_f32(rng);
                    if (!(t_next < t_exit))
                        break;

                    f32 ix = c_fmaf(t_next, d_idx[0], o_idx[0]);
                    f32 iy = c_fmaf(t_next, d_idx[1], o_idx[1]);
                    f32 iz = c_fmaf(t_next, d_idx[2], o_idx[2]);
                    f32 d  = c_nanovdb_sample_index_acc_fast(acc_d, ix, iy, iz);
                    if (d <= 0.0f && PBRT_LIKELY(rr_safe)) {
                        t_cur = t_next;
                        continue;
                    }
                    if (d > 0.0f) {
                        f32 sn_d = maj_d - d;
                        if (!(sn_d > 0.0f)) {
                            *io_Tr = spec_zero();
                            if (has_mis) *io_r_u = spec_zero();
                            return true;
                        }
                        f32 ratio = sn_d * inv_maj_d;
                        tr_scale *= ratio;
                        ru_scale *= ratio;
                    }

                    f32 avg_w = rl0_avg + ru0_avg * ru_scale;
                    if (PBRT_UNLIKELY(!(avg_w > 0.0f) || !(tr_scale > 0.0f) || !c_isfinitef(tr_scale))) {
                        *io_Tr = spec_zero();
                        if (has_mis) *io_r_u = spec_zero();
                        return true;
                    }
                    if (PBRT_UNLIKELY(tr0_max * tr_scale < 0.05f * avg_w)) {
                        if (pbrt_rng_f32(rng) < 0.75f) {
                            *io_Tr = spec_zero();
                            if (has_mis) *io_r_u = spec_zero();
                            return true;
                        }
                        tr_scale *= 4.0f;
                        rr_safe = (tr0_max * tr_scale >= 0.05f * avg_w);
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
    return true;
}

bool pbrt_medium_nvdb_ratio_track_achrom(const PbrtMedium *m, Ray ray, f32 t_max,
                                         PbrtRNG *rng,
                                         SampledSpectrum *io_Tr,
                                         SampledSpectrum *io_r_l,
                                         SampledSpectrum *io_r_u) {
    return pbrt_medium_nvdb_ratio_track_achrom_acc(m, ray, t_max, rng, nullptr,
                                                   io_Tr, io_r_l, io_r_u);
}

i32 pbrt_medium_nvdb_delta_track_achrom_acc(const PbrtMedium *m, Ray ray, f32 t_max,
                                            f32 u_init, PbrtRNG *rng,
                                            CNanoVdbAccessor *acc_d_cache,
                                            CNanoVdbAccessor *acc_t_cache,
                                            const SampledWavelengths *swl,
                                            bool allow_emit,
                                            SampledSpectrum beta,
                                            f32 inv_ru_avg,
                                            SampledSpectrum *io_L,
                                            f32 *out_t,
                                            f32 *out_rl_scale,
                                            f32 *out_g) {
    if (!m || m->kind != PBRT_MEDIUM_NANOVDB || !m->is_achromatic ||
        !m->nvdb_density || !m->majorant_grid.voxels || !rng)
        return -1;

    f32 dir_len = v3_len(ray.d);
    if (!(dir_len > 0.0f) || !c_isfinitef(dir_len) || !(t_max > 0.0f)) {
        if (out_rl_scale) *out_rl_scale = 1.0f;
        return 0;
    }

    f32 sa_sc = m->sigma_a_achrom * m->sigma_scale;
    f32 ss_sc = m->sigma_s_achrom * m->sigma_scale;
    f32 st_sc = sa_sc + ss_sc;
    if (!(st_sc > 0.0f) || !c_isfinitef(st_sc)) {
        if (out_rl_scale) *out_rl_scale = 1.0f;
        return 0;
    }

    f32 inv_dir_len = 1.0f / dir_len;
    f32 t_max_norm  = c_isinff(t_max) ? PBRT_INF : (t_max * dir_len);
    Ray rn = ray;
    rn.d = v3_scale(ray.d, inv_dir_len);

    Ray ray_m = xf_inv_ray(&m->render_from_medium, rn);
    f32 t0 = 0.0f, t1 = 0.0f;
    if (!pbrt_bounds_intersect_t(m->bounds, ray_m.o, ray_m.d, t_max_norm, &t0, &t1)) {
        if (out_rl_scale) *out_rl_scale = 1.0f;
        return 0;
    }

    Vec3f diag = bounds3f_diagonal(m->bounds);
    if (!(diag.x > 0.0f && diag.y > 0.0f && diag.z > 0.0f)) {
        if (out_rl_scale) *out_rl_scale = 1.0f;
        return 0;
    }

    const i32 rx = m->majorant_grid.res[0];
    const i32 ry = m->majorant_grid.res[1];
    const i32 rz = m->majorant_grid.res[2];
    const f32 *maj_voxels = m->majorant_grid.voxels;

    f32 inv_diag[3] = { 1.0f / diag.x, 1.0f / diag.y, 1.0f / diag.z };
    f32 go[3] = {
        (ray_m.o.x - m->bounds.pmin.x) * inv_diag[0],
        (ray_m.o.y - m->bounds.pmin.y) * inv_diag[1],
        (ray_m.o.z - m->bounds.pmin.z) * inv_diag[2]
    };
    f32 gd[3] = {
        ray_m.d.x * inv_diag[0],
        ray_m.d.y * inv_diag[1],
        ray_m.d.z * inv_diag[2]
    };
    f32 gi[3] = {
        c_fmaf(t0, gd[0], go[0]),
        c_fmaf(t0, gd[1], go[1]),
        c_fmaf(t0, gd[2], go[2])
    };

    const bool is64 = (rx == 64 && ry == 64 && rz == 64);
    i32 res_arr[3] = { rx, ry, rz };
    i32 vox[3], step[3], lim[3];
    f32 next_t[3], delta_t[3];
    for (i32 a = 0; a < 3; ++a) {
        f32 inv_r = is64 ? (1.0f / 64.0f) : (1.0f / (f32)res_arr[a]);
        vox[a] = i32_clamp((i32)c_floorf(gi[a] * (f32)res_arr[a]), 0, res_arr[a] - 1);
        if (gd[a] == 0.0f) {
            delta_t[a] = PBRT_INF;
            next_t[a]  = PBRT_INF;
            step[a]    = 0;
            lim[a]     = -1;
        } else if (gd[a] > 0.0f) {
            f32 inv_gd = 1.0f / gd[a];
            delta_t[a] = inv_r * inv_gd;
            next_t[a]  = c_fmaf((f32)(vox[a] + 1) * inv_r - gi[a], inv_gd, t0);
            step[a]    = 1;
            lim[a]     = res_arr[a];
        } else {
            f32 inv_gd = 1.0f / gd[a];
            delta_t[a] = -inv_r * inv_gd;
            next_t[a]  = c_fmaf((f32)vox[a] * inv_r - gi[a], inv_gd, t0);
            step[a]    = -1;
            lim[a]     = -1;
        }
    }

    f32 ow[3] = { ray_m.o.x, ray_m.o.y, ray_m.o.z };
    f32 dw[3] = { ray_m.d.x, ray_m.d.y, ray_m.d.z };
    f32 o_didx[3], d_didx[3];
    c_nanovdb_world_to_index(m->nvdb_density, ow, o_didx);
    c_nanovdb_world_to_index_dir(m->nvdb_density, dw, d_didx);
    CNanoVdbAccessor acc_d_local;
    CNanoVdbAccessor *acc_d = acc_d_cache ? acc_d_cache : &acc_d_local;
    if (PBRT_UNLIKELY(!acc_d_cache || acc_d->grid != m->nvdb_density))
        c_nanovdb_accessor_init(acc_d, m->nvdb_density);

    bool do_emit = allow_emit && m->is_emissive && m->nvdb_temperature &&
                   (m->le_scale > 0.0f) && (sa_sc > 0.0f) && swl && io_L &&
                   (inv_ru_avg > 0.0f) && c_isfinitef(inv_ru_avg);
    f32 o_tidx[3] = { 0.0f, 0.0f, 0.0f }, d_tidx[3] = { 0.0f, 0.0f, 0.0f };
    CNanoVdbAccessor acc_t_local;
    CNanoVdbAccessor *acc_t = acc_t_cache ? acc_t_cache : &acc_t_local;
    if (do_emit) {
        c_nanovdb_world_to_index(m->nvdb_temperature, ow, o_tidx);
        c_nanovdb_world_to_index_dir(m->nvdb_temperature, dw, d_tidx);
        if (PBRT_UNLIKELY(!acc_t_cache || acc_t->grid != m->nvdb_temperature))
            c_nanovdb_accessor_init(acc_t, m->nvdb_temperature);
    }

    f32 inv_st    = 1.0f / st_sc;
    f32 p_abs_fac = sa_sc * inv_st;
    f32 p_sca_fac = ss_sc * inv_st;
    f32 emit_base = m->le_scale * inv_ru_avg;

    f32 cur_tmin = t0;
    f32 rl_scale = 1.0f;
    f32 u = u_init;

    const isize stride[3] = {
        (isize)step[0],
        is64 ? ((isize)step[1] << 6)  : ((isize)step[1] * (isize)rx),
        is64 ? ((isize)step[2] << 12) : ((isize)step[2] * (isize)rx * (isize)ry)
    };
    isize vox_idx = is64
        ? ((isize)vox[0] | ((isize)vox[1] << 6) | ((isize)vox[2] << 12))
        : ((isize)vox[0] + (isize)rx * ((isize)vox[1] + (isize)ry * (isize)vox[2]));

    while (cur_tmin < t1) {
        i32 axis = (next_t[0] < next_t[1])
                       ? ((next_t[0] < next_t[2]) ? 0 : 2)
                       : ((next_t[1] < next_t[2]) ? 1 : 2);
        f32 nt = next_t[axis];
        f32 t_exit = f32_min(t1, nt);

        f32 maj_d = maj_voxels[vox_idx];

        vox[axis] += step[axis];
        vox_idx   += stride[axis];
        next_t[axis] += delta_t[axis];
        bool stop = (nt >= t1) || (vox[axis] == lim[axis]);

        if (maj_d > 0.0f && cur_tmin < t_exit) {
            f32 maj = maj_d * st_sc;
            if (PBRT_LIKELY(maj > 0.0f && c_isfinitef(maj))) {
                f32 inv_maj_d = 1.0f / maj_d;
                f32 inv_maj   = inv_maj_d * inv_st;
                bool use_inv  = c_isfinitef(inv_maj);
                f32 t_cur = cur_tmin;
                for (;;) {
                    f32 neg_log = nvdb_fast_neg_log1m(u);
                    f32 dt_exp  = use_inv ? (neg_log * inv_maj) : (neg_log / maj);
                    f32 t_next  = t_cur + dt_exp;
                    if (PBRT_UNLIKELY(t_next == t_cur && dt_exp > 0.0f))
                        t_next = pbrt_next_float_up(t_cur);
                    u = pbrt_rng_f32(rng);
                    if (!(t_next < t_exit))
                        break;

                    f32 ix = c_fmaf(t_next, d_didx[0], o_didx[0]);
                    f32 iy = c_fmaf(t_next, d_didx[1], o_didx[1]);
                    f32 iz = c_fmaf(t_next, d_didx[2], o_didx[2]);
                    f32 d  = c_nanovdb_sample_index_acc_fast(acc_d, ix, iy, iz);
                    if (d <= 0.0f) {
                        /* Pure null-scatter in empty sub-region: sigma_n == sigma_maj -> rl unchanged */
                        t_cur = t_next;
                        continue;
                    }

                    f32 u_ev   = pbrt_rng_f32(rng);
                    f32 d_norm = d * inv_maj_d;
                    f32 p_abs  = p_abs_fac * d_norm;
                    f32 p_sca  = p_sca_fac * d_norm;

                    if (PBRT_UNLIKELY(do_emit && p_abs > 0.0f)) {
                        f32 tx = c_fmaf(t_next, d_tidx[0], o_tidx[0]);
                        f32 ty = c_fmaf(t_next, d_tidx[1], o_tidx[1]);
                        f32 tz = c_fmaf(t_next, d_tidx[2], o_tidx[2]);
                        f32 temp = c_nanovdb_sample_index_acc_fast(acc_t, tx, ty, tz);
                        temp = (temp - m->temperature_offset) * m->temperature_scale;
                        if (temp > 100.0f) {
                            SampledSpectrum bb = pbrt_blackbody_sample(temp, true, swl);
                            *io_L = *io_L + beta * bb * spec_splat(p_abs * emit_base);
                        }
                    }

                    f32 p_as = p_abs + p_sca;
                    if (PBRT_LIKELY(p_as <= 1.0f)) {
                        if (u_ev < p_abs)
                            return 2;
                        if (u_ev < p_as) {
                            if (!(p_sca > 0.0f))
                                return 2;
                            if (out_t) *out_t = t_next * inv_dir_len;
                            if (out_rl_scale) *out_rl_scale = rl_scale;
                            if (out_g) *out_g = m->g;
                            return 1;
                        }
                    } else {
                        /* Rare trilinear overshoot above majorant: p_null == 0, normalize over p_as */
                        f32 up = u_ev * p_as;
                        if (up < p_abs)
                            return 2;
                        if (!(p_sca > 0.0f))
                            return 2;
                        if (out_t) *out_t = t_next * inv_dir_len;
                        if (out_rl_scale) *out_rl_scale = rl_scale;
                        if (out_g) *out_g = m->g;
                        return 1;
                    }

                    /* Null scatter */
                    f32 sn_d = maj_d - d;
                    if (!(sn_d > 0.0f))
                        return 2;
                    rl_scale *= maj_d / sn_d;
                    if (!c_isfinitef(rl_scale))
                        return 2;
                    t_cur = t_next;
                }
            }
        }

        if (stop) break;
        cur_tmin = t_exit;
    }

    if (out_rl_scale) *out_rl_scale = rl_scale;
    return 0;
}

i32 pbrt_medium_nvdb_delta_track_achrom(const PbrtMedium *m, Ray ray, f32 t_max,
                                        f32 u_init, PbrtRNG *rng,
                                        const SampledWavelengths *swl,
                                        bool allow_emit,
                                        SampledSpectrum beta,
                                        f32 inv_ru_avg,
                                        SampledSpectrum *io_L,
                                        f32 *out_t,
                                        f32 *out_rl_scale,
                                        f32 *out_g) {
    return pbrt_medium_nvdb_delta_track_achrom_acc(m, ray, t_max, u_init, rng,
                                                   nullptr, nullptr, swl, allow_emit,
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
    f32 pdf = T_maj[0] * sigma_maj[0];
    if (!(pdf > 0.0f) || c_isinff(pdf)) {
        st->Tr = spec_zero();
        return false;
    }

    SampledSpectrum sigma_n = spec_clamp_zero(sigma_maj - mp.sigma_a - mp.sigma_s);
    SampledSpectrum vpdf = spec_splat(pdf);
    st->Tr = (st->Tr * T_maj * sigma_n) / vpdf;
    st->inv_w = (st->inv_w * T_maj * sigma_maj) / vpdf;

    /* Russian roulette matching pbrt-v4 */
    f32 w_avg = spec_avg(st->inv_w);
    if (!(w_avg > 0.0f) || spec_is_zero(st->Tr) || spec_has_nan(st->Tr) || spec_has_nan(st->inv_w)) {
        st->Tr = spec_zero();
        return false;
    }
    SampledSpectrum est = st->Tr / spec_splat(w_avg);
    if (spec_max_comp(est) < 0.05f) {
        constexpr f32 q = 0.75f;
        if (pbrt_rng_f32(st->rng) < q) {
            st->Tr = spec_zero();
            return false;
        }
        st->Tr /= spec_splat(1.0f - q);
    }
    return true;
}

SampledSpectrum pbrt_medium_tr_ratio(const PbrtMedium *m, Ray ray, f32 t_max,
                                     PbrtRNG *rng, const SampledWavelengths *swl) {
    if (!m || !rng || !swl) return spec_splat(1.0f);
    if (m->kind == PBRT_MEDIUM_NANOVDB && m->is_achromatic) {
        SampledSpectrum Tr = spec_splat(1.0f);
        if (pbrt_medium_nvdb_ratio_track_achrom(m, ray, t_max, rng, &Tr, nullptr, nullptr))
            return Tr;
    }
    RatioTrackCtx st = { spec_splat(1.0f), spec_splat(1.0f), rng };
    f32 u0 = pbrt_rng_f32(rng);
    SampledSpectrum T_rem = pbrt_sample_t_maj(m, ray, t_max, u0, rng, swl, ratio_track_cb, &st);
    if (!(T_rem[0] > 0.0f)) {
        st.Tr = spec_zero();
    } else {
        SampledSpectrum vt0 = spec_splat(T_rem[0]);
        st.Tr = (st.Tr * T_rem) / vt0;
        st.inv_w = (st.inv_w * T_rem) / vt0;
    }
    f32 w_avg = spec_avg(st.inv_w);
    if (!(w_avg > 0.0f) || spec_has_nan(st.Tr))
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
