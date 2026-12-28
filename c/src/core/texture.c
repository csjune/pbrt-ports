/*
 * core/texture.c — C23 PbrtSpectrum, Perlin/FBm Noise, MIPMap, Mappings,
 * Unified PbrtTextureStore, BumpMap & Level-0 NormalMap.
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#include "core/texture.h"

#include "data/tables.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"

/* ============================================================================
 * 1. Reusable PbrtSpectrum Descriptor
 * ============================================================================ */

PbrtSpectrum pbrt_spec_constant(Float c) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_CONSTANT;
    s.scale = PBRT_F(1.0);
    s.constant = c;
    return s;
}

PbrtSpectrum pbrt_spec_rgb_albedo(Vec3f rgb, PbrtColorSpaceId cs_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_RGB_ALBEDO;
    s.scale = PBRT_F(1.0);
    s.rgb.rgb = rgb;
    s.rgb.cs_id = cs_id;
    const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
    s.rgb.poly = pbrt_rgb2spec_lookup(cs, rgb);
    s.rgb.rgb_scale = PBRT_F(1.0);
    s.baked_valid = true;
    return s;
}

PbrtSpectrum pbrt_spec_rgb_unbounded(Vec3f rgb, PbrtColorSpaceId cs_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_RGB_UNBOUNDED;
    s.scale = PBRT_F(1.0);
    s.rgb.rgb = rgb;
    s.rgb.cs_id = cs_id;
    const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
    Vec3f c = { cf_max(PBRT_F(0.0), rgb.x), cf_max(PBRT_F(0.0), rgb.y), cf_max(PBRT_F(0.0), rgb.z) };
    Float m = v3_max_comp(c);
    Float rs = PBRT_F(2.0) * m;
    s.rgb.rgb_scale = rs;
    s.rgb.poly = (rs > PBRT_F(0.0)) ? pbrt_rgb2spec_scaled(cs, c, rs)
                             : (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), -PBRT_INF };
    s.baked_valid = true;
    return s;
}

PbrtSpectrum pbrt_spec_rgb_illuminant(Vec3f rgb, PbrtColorSpaceId cs_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_RGB_ILLUMINANT;
    s.scale = PBRT_F(1.0);
    s.rgb.rgb = rgb;
    s.rgb.cs_id = cs_id;
    const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
    Vec3f c = { cf_max(PBRT_F(0.0), rgb.x), cf_max(PBRT_F(0.0), rgb.y), cf_max(PBRT_F(0.0), rgb.z) };
    Float m = v3_max_comp(c);
    Float rs = PBRT_F(2.0) * m;
    s.rgb.rgb_scale = rs;
    s.rgb.poly = (rs > PBRT_F(0.0)) ? pbrt_rgb2spec_scaled(cs, c, rs)
                             : (RGBSigmoidPoly){ PBRT_F(0.0), PBRT_F(0.0), -PBRT_INF };
    s.baked_valid = true;
    return s;
}

PbrtSpectrum pbrt_spec_blackbody(Float temperature, bool normalize) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_BLACKBODY;
    s.scale = PBRT_F(1.0);
    s.blackbody.temperature = temperature;
    s.blackbody.normalize = normalize;
    return s;
}

PbrtSpectrum pbrt_spec_named(i32 named_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_NAMED;
    s.scale = PBRT_F(1.0);
    s.named.id = named_id;
    return s;
}

PbrtSpectrum pbrt_spec_named_by_name(const char *name) {
    return pbrt_spec_named(pbrt_find_named_spectrum_id(name));
}

PbrtSpectrum pbrt_spec_pwl(const Float *pairs, i32 n_floats, Float scale, bool copy) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_PIECEWISE_LINEAR;
    s.scale = scale;
    s.pwl.n_floats = n_floats;
    if (copy && pairs && n_floats > 0) {
        Float *buf = (Float *)sys_alloc((usize)n_floats * sizeof(Float));
        if (buf) {
            memcpy(buf, pairs, (usize)n_floats * sizeof(Float));
            s.pwl.pairs = buf;
            s.pwl.owns_data = true;
        }
    } else {
        s.pwl.pairs = (Float *)pairs;
        s.pwl.owns_data = false;
    }
    return s;
}

void pbrt_spectrum_destroy(PbrtSpectrum *spec) {
    if (!spec) return;
    if (spec->kind == PBRT_SPEC_PIECEWISE_LINEAR && spec->pwl.owns_data && spec->pwl.pairs) {
        sys_free(spec->pwl.pairs);
        spec->pwl.pairs = nullptr;
        spec->pwl.n_floats = 0;
        spec->pwl.owns_data = false;
    }
}

Float pbrt_spectrum_eval_lambda(const PbrtSpectrum *spec, Float lambda_nm) {
    if (!spec) return PBRT_F(0.0);
    Float sc = spec->scale;
    switch (spec->kind) {
    case PBRT_SPEC_CONSTANT:
        return spec->constant * sc;
    case PBRT_SPEC_RGB_ALBEDO: {
        if (PBRT_LIKELY(spec->baked_valid))
            return pbrt_sigmoid_poly_eval(spec->rgb.poly, lambda_nm) * sc;
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, spec->rgb.rgb);
        return pbrt_sigmoid_poly_eval(p, lambda_nm) * sc;
    }
    case PBRT_SPEC_RGB_UNBOUNDED: {
        if (PBRT_LIKELY(spec->baked_valid)) {
            if (spec->rgb.rgb_scale == PBRT_F(0.0)) return PBRT_F(0.0);
            return spec->rgb.rgb_scale * pbrt_sigmoid_poly_eval(spec->rgb.poly, lambda_nm) * sc;
        }
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        Vec3f c = { cf_max(PBRT_F(0.0), spec->rgb.rgb.x),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.y),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.z) };
        Float m = v3_max_comp(c);
        Float rs = PBRT_F(2.0) * m;
        if (rs == PBRT_F(0.0)) return PBRT_F(0.0);
        RGBSigmoidPoly p = pbrt_rgb2spec_scaled(cs, c, rs);
        return rs * pbrt_sigmoid_poly_eval(p, lambda_nm) * sc;
    }
    case PBRT_SPEC_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        if (PBRT_LIKELY(spec->baked_valid)) {
            if (spec->rgb.rgb_scale == PBRT_F(0.0)) return PBRT_F(0.0);
            Float u = spec->rgb.rgb_scale * pbrt_sigmoid_poly_eval(spec->rgb.poly, lambda_nm);
            Float ill = pbrt_illuminant_eval(cs, lambda_nm);
            return u * ill * sc;
        }
        Vec3f c = { cf_max(PBRT_F(0.0), spec->rgb.rgb.x),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.y),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.z) };
        Float m = v3_max_comp(c);
        Float rs = PBRT_F(2.0) * m;
        if (rs == PBRT_F(0.0)) return PBRT_F(0.0);
        RGBSigmoidPoly p = pbrt_rgb2spec_scaled(cs, c, rs);
        Float u = rs * pbrt_sigmoid_poly_eval(p, lambda_nm);
        Float ill = pbrt_illuminant_eval(cs, lambda_nm);
        return u * ill * sc;
    }
    case PBRT_SPEC_BLACKBODY: {
        Float v = spec->blackbody.normalize
                    ? pbrt_blackbody_norm(lambda_nm, spec->blackbody.temperature)
                    : pbrt_blackbody(lambda_nm, spec->blackbody.temperature);
        return v * sc;
    }
    case PBRT_SPEC_NAMED:
        return pbrt_named_spectrum_eval(spec->named.id, lambda_nm) * sc;
    case PBRT_SPEC_PIECEWISE_LINEAR:
        if (!spec->pwl.pairs || spec->pwl.n_floats < 2) return PBRT_F(0.0);
        return pbrt_eval_pairs_clamped(spec->pwl.pairs, spec->pwl.n_floats, lambda_nm) * sc;
    }
    return PBRT_F(0.0);
}

SampledSpectrum pbrt_spectrum_eval(const PbrtSpectrum *spec, const SampledWavelengths *swl) {
    if (!spec || !swl) return spec_zero();
    Float sc = spec->scale;
    switch (spec->kind) {
    case PBRT_SPEC_CONSTANT:
        return spec_splat(spec->constant * sc);
    case PBRT_SPEC_RGB_ALBEDO: {
        if (PBRT_LIKELY(spec->baked_valid))
            return pbrt_sigmoid_poly_sample(spec->rgb.poly, swl) * sc;
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        return pbrt_rgb_albedo_sample(cs, spec->rgb.rgb, swl) * sc;
    }
    case PBRT_SPEC_RGB_UNBOUNDED: {
        if (PBRT_LIKELY(spec->baked_valid)) {
            if (spec->rgb.rgb_scale == PBRT_F(0.0)) return spec_zero();
            return pbrt_sigmoid_poly_sample(spec->rgb.poly, swl) * (spec->rgb.rgb_scale * sc);
        }
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        return pbrt_rgb_unbounded_sample(cs, spec->rgb.rgb, swl) * sc;
    }
    case PBRT_SPEC_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        if (PBRT_LIKELY(spec->baked_valid)) {
            if (spec->rgb.rgb_scale == PBRT_F(0.0)) return spec_zero();
            SampledSpectrum s = pbrt_sigmoid_poly_sample(spec->rgb.poly, swl) * (spec->rgb.rgb_scale * sc);
            return s * pbrt_illuminant_sample(cs, swl);
        }
        return pbrt_rgb_illuminant_sample(cs, spec->rgb.rgb, swl) * sc;
    }
    case PBRT_SPEC_BLACKBODY:
        return pbrt_blackbody_sample(spec->blackbody.temperature, spec->blackbody.normalize, swl) * sc;
    case PBRT_SPEC_NAMED:
        return pbrt_named_spectrum_sample(spec->named.id, swl) * sc;
    case PBRT_SPEC_PIECEWISE_LINEAR: {
        if (!spec->pwl.pairs || spec->pwl.n_floats < 2) return spec_zero();
        return spec_make(
            pbrt_eval_pairs_clamped(spec->pwl.pairs, spec->pwl.n_floats, swl->lambda[0]) * sc,
            pbrt_eval_pairs_clamped(spec->pwl.pairs, spec->pwl.n_floats, swl->lambda[1]) * sc,
            pbrt_eval_pairs_clamped(spec->pwl.pairs, spec->pwl.n_floats, swl->lambda[2]) * sc,
            pbrt_eval_pairs_clamped(spec->pwl.pairs, spec->pwl.n_floats, swl->lambda[3]) * sc);
    }
    }
    return spec_zero();
}

static Float rgb_poly_max_value(RGBSigmoidPoly p) {
    Float m = cf_max(pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MIN),
                    pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MAX));
    if (p.c0 != PBRT_F(0.0)) {
        Float lam = -p.c1 / (PBRT_F(2.0) * p.c0);
        if (lam >= PBRT_LAMBDA_MIN && lam <= PBRT_LAMBDA_MAX)
            m = cf_max(m, pbrt_sigmoid_poly_eval(p, lam));
    }
    return m;
}

Float pbrt_spectrum_max_value(const PbrtSpectrum *spec) {
    if (!spec) return PBRT_F(0.0);
    Float sc = cf_fabs(spec->scale);
    switch (spec->kind) {
    case PBRT_SPEC_CONSTANT:
        return spec->constant * spec->scale;
    case PBRT_SPEC_RGB_ALBEDO: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, spec->rgb.rgb);
        return rgb_poly_max_value(p) * sc;
    }
    case PBRT_SPEC_RGB_UNBOUNDED: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        Vec3f c = { cf_max(PBRT_F(0.0), spec->rgb.rgb.x),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.y),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.z) };
        Float m = v3_max_comp(c);
        Float rs = PBRT_F(2.0) * m;
        if (rs == PBRT_F(0.0)) return PBRT_F(0.0);
        RGBSigmoidPoly p = pbrt_rgb2spec_scaled(cs, c, rs);
        return rs * rgb_poly_max_value(p) * sc;
    }
    case PBRT_SPEC_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        Vec3f c = { cf_max(PBRT_F(0.0), spec->rgb.rgb.x),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.y),
                    cf_max(PBRT_F(0.0), spec->rgb.rgb.z) };
        Float m = v3_max_comp(c);
        Float rs = PBRT_F(2.0) * m;
        if (rs == PBRT_F(0.0)) return PBRT_F(0.0);
        RGBSigmoidPoly p = pbrt_rgb2spec_scaled(cs, c, rs);
        Float vmax = PBRT_F(0.0);
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            Float lam = PBRT_LAMBDA_MIN + (Float)k;
            Float val = rs * pbrt_sigmoid_poly_eval(p, lam) *
                      pbrt_named_spectrum_eval(cs->illuminant_id, lam);
            if (val > vmax) vmax = val;
        }
        return vmax * sc;
    }
    case PBRT_SPEC_BLACKBODY: {
        if (spec->blackbody.normalize) return sc;
        if (spec->blackbody.temperature <= PBRT_F(0.0)) return PBRT_F(0.0);
        Float peak_lam = PBRT_F(2.8977721e6) / spec->blackbody.temperature;
        peak_lam = cf_clamp(peak_lam, PBRT_LAMBDA_MIN, PBRT_LAMBDA_MAX);
        return pbrt_blackbody(peak_lam, spec->blackbody.temperature) * sc;
    }
    case PBRT_SPEC_NAMED: {
        if (spec->named.id < 0 || spec->named.id >= g_named_spectra_count) return PBRT_F(0.0);
        Float vmax = PBRT_F(0.0);
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            Float v = pbrt_named_spectrum_eval(spec->named.id, PBRT_LAMBDA_MIN + (Float)k);
            if (v > vmax) vmax = v;
        }
        return vmax * sc;
    }
    case PBRT_SPEC_PIECEWISE_LINEAR: {
        if (!spec->pwl.pairs || spec->pwl.n_floats < 2) return PBRT_F(0.0);
        Float vmax = spec->pwl.pairs[1];
        for (i32 i = 3; i < spec->pwl.n_floats; i += 2) {
            if (spec->pwl.pairs[i] > vmax) vmax = spec->pwl.pairs[i];
        }
        return vmax * sc;
    }
    }
    return PBRT_F(0.0);
}

/* ============================================================================
 * 2. Perlin Noise, FBm & Turbulence (Exact pbrt-v4)
 * ============================================================================ */

static const i32 g_noise_perm[512] = {
    151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225,
    140, 36, 103, 30, 69, 142, 8, 99, 37, 240, 21, 10, 23, 190, 6, 148,
    247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32,
    57, 177, 33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175,
    74, 165, 71, 134, 139, 48, 27, 166, 77, 146, 158, 231, 83, 111, 229, 122,
    60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143, 54,
    65, 25, 63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169,
    200, 196, 135, 130, 116, 188, 159, 86, 164, 100, 109, 198, 173, 186, 3, 64,
    52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212,
    207, 206, 59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213,
    119, 248, 152, 2, 44, 154, 163, 70, 221, 153, 101, 155, 167, 43, 172, 9,
    129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104,
    218, 246, 97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241,
    81, 51, 145, 235, 249, 14, 239, 107, 49, 192, 214, 31, 181, 199, 106, 157,
    184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93,
    222, 114, 67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180,
    151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225,
    140, 36, 103, 30, 69, 142, 8, 99, 37, 240, 21, 10, 23, 190, 6, 148,
    247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32,
    57, 177, 33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175,
    74, 165, 71, 134, 139, 48, 27, 166, 77, 146, 158, 231, 83, 111, 229, 122,
    60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143, 54,
    65, 25, 63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169,
    200, 196, 135, 130, 116, 188, 159, 86, 164, 100, 109, 198, 173, 186, 3, 64,
    52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212,
    207, 206, 59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213,
    119, 248, 152, 2, 44, 154, 163, 70, 221, 153, 101, 155, 167, 43, 172, 9,
    129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104,
    218, 246, 97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241,
    81, 51, 145, 235, 249, 14, 239, 107, 49, 192, 214, 31, 181, 199, 106, 157,
    184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93,
    222, 114, 67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180
};

PBRT_INLINE Float noise_grad(i32 x, i32 y, i32 z, Float dx, Float dy, Float dz) {
    i32 h = g_noise_perm[g_noise_perm[g_noise_perm[x] + y] + z] & 15;
    Float u = (h < 8 || h == 12 || h == 13) ? dx : dy;
    Float v = (h < 4 || h == 12 || h == 13) ? dy : dz;
    return ((h & 1) ? -u : u) + ((h & 2) ? -v : v);
}

PBRT_INLINE Float noise_weight(Float t) {
    /* Keep v4's Pow<5>, Pow<4>, Pow<3> order for bump-map differences. */
    Float t2 = t * t, t4 = t2 * t2;
    return 6 * (t4 * t) - 15 * t4 + 10 * (t2 * t);
}

PBRT_INLINE Float smooth_step(Float x, Float a, Float b) {
    if (a == b) return (x < a) ? PBRT_F(0.0) : PBRT_F(1.0);
    Float t = cf_clamp((x - a) / (b - a), PBRT_F(0.0), PBRT_F(1.0));
    return t * t * (PBRT_F(3.0) - PBRT_F(2.0) * t);
}

Float pbrt_noise3(Vec3f p) {
    Float x = cf_fmod(p.x, (Float)(1 << 30));
    Float y = cf_fmod(p.y, (Float)(1 << 30));
    Float z = cf_fmod(p.z, (Float)(1 << 30));
    Float fx = cf_floor(x), fy = cf_floor(y), fz = cf_floor(z);
    i32 ix = (i32)fx, iy = (i32)fy, iz = (i32)fz;
    Float dx = x - fx, dy = y - fy, dz = z - fz;

    ix &= 255;
    iy &= 255;
    iz &= 255;

    Float w000 = noise_grad(ix,     iy,     iz,     dx,        dy,        dz);
    Float w100 = noise_grad(ix + 1, iy,     iz,     dx - PBRT_F(1.0), dy,        dz);
    Float w010 = noise_grad(ix,     iy + 1, iz,     dx,        dy - PBRT_F(1.0), dz);
    Float w110 = noise_grad(ix + 1, iy + 1, iz,     dx - PBRT_F(1.0), dy - PBRT_F(1.0), dz);
    Float w001 = noise_grad(ix,     iy,     iz + 1, dx,        dy,        dz - PBRT_F(1.0));
    Float w101 = noise_grad(ix + 1, iy,     iz + 1, dx - PBRT_F(1.0), dy,        dz - PBRT_F(1.0));
    Float w011 = noise_grad(ix,     iy + 1, iz + 1, dx,        dy - PBRT_F(1.0), dz - PBRT_F(1.0));
    Float w111 = noise_grad(ix + 1, iy + 1, iz + 1, dx - PBRT_F(1.0), dy - PBRT_F(1.0), dz - PBRT_F(1.0));

    Float wx = noise_weight(dx), wy = noise_weight(dy), wz = noise_weight(dz);
    Float x00 = cf_lerp(wx, w000, w100);
    Float x10 = cf_lerp(wx, w010, w110);
    Float x01 = cf_lerp(wx, w001, w101);
    Float x11 = cf_lerp(wx, w011, w111);
    Float y0  = cf_lerp(wy, x00, x10);
    Float y1  = cf_lerp(wy, x01, x11);
    return cf_lerp(wz, y0, y1);
}

Vec3f pbrt_dnoise3(Vec3f p) {
    constexpr Float delta = PBRT_F(0.01);
    Float n = pbrt_noise3(p);
    Float nx = pbrt_noise3(vec3(p.x + delta, p.y, p.z));
    Float ny = pbrt_noise3(vec3(p.x, p.y + delta, p.z));
    Float nz = pbrt_noise3(vec3(p.x, p.y, p.z + delta));
    Float inv = PBRT_F(1.0) / delta;
    return vec3((nx - n) * inv, (ny - n) * inv, (nz - n) * inv);
}

/* v4 Log2 multiplies the rounded natural logarithm by 1/log(2). */
PBRT_INLINE Float noise_octaves(Vec3f dpdx, Vec3f dpdy, i32 max_octaves) {
    Float len2 = cf_max(v3_len_sq(dpdx), v3_len_sq(dpdy));
    if (len2 <= 0) return (Float)max_octaves;
    Float log2_len = cf_log(len2) * PBRT_F(1.4426950408889634);
    return cf_clamp(-1 - log2_len / 2, 0, (Float)max_octaves);
}

Float pbrt_fbm(Vec3f p, Vec3f dpdx, Vec3f dpdy, Float omega, i32 max_octaves) {
    Float n = noise_octaves(dpdx, dpdy, max_octaves);
    i32 n_int = (i32)cf_floor(n);

    Float sum = PBRT_F(0.0), lambda = PBRT_F(1.0), o = PBRT_F(1.0);
    for (i32 i = 0; i < n_int; ++i) {
        sum += o * pbrt_noise3(v3_scale(p, lambda));
        lambda *= 1.99f;
        o *= omega;
    }
    Float n_partial = n - (Float)n_int;
    sum += o * smooth_step(n_partial, 0.3f, 0.7f) * pbrt_noise3(v3_scale(p, lambda));
    return sum;
}

Float pbrt_turbulence(Vec3f p, Vec3f dpdx, Vec3f dpdy, Float omega, i32 max_octaves) {
    Float n = noise_octaves(dpdx, dpdy, max_octaves);
    i32 n_int = (i32)cf_floor(n);

    Float sum = PBRT_F(0.0), lambda = PBRT_F(1.0), o = PBRT_F(1.0);
    for (i32 i = 0; i < n_int; ++i) {
        sum += o * cf_fabs(pbrt_noise3(v3_scale(p, lambda)));
        lambda *= 1.99f;
        o *= omega;
    }
    Float n_partial = n - (Float)n_int;
    sum += o * cf_lerp(smooth_step(n_partial, 0.3f, 0.7f), 0.2f,
                        cf_fabs(pbrt_noise3(v3_scale(p, lambda))));
    for (i32 i = n_int; i < max_octaves; ++i) {
        sum += o * 0.2f;
        o *= omega;
    }
    return sum;
}

/* ============================================================================
 * 3. MIPMap (Power-of-2 Lanczos Resampling + EWA / Trilinear / Bilinear / Point)
 * ============================================================================ */

constexpr i32 MIP_EWA_LUT_SIZE = 128;

/* pbrt-v4 util/mipmap.cpp (Apache-2.0). Keep the rounded FP32 table,
 * rather than regenerating it with the platform exponential at startup. */
static const Float g_ewa_lut[MIP_EWA_LUT_SIZE] = {
    PBRT_F(0.864664733), PBRT_F(0.849040031), PBRT_F(0.83365953), PBRT_F(0.818519294), PBRT_F(0.80361563), PBRT_F(0.788944781),
    PBRT_F(0.774503231), PBRT_F(0.760287285), PBRT_F(0.746293485), PBRT_F(0.732518315), PBRT_F(0.718958378), PBRT_F(0.705610275),
    PBRT_F(0.692470789), PBRT_F(0.679536581), PBRT_F(0.666804492), PBRT_F(0.654271305), PBRT_F(0.641933978), PBRT_F(0.629789352),
    PBRT_F(0.617834508), PBRT_F(0.606066525), PBRT_F(0.594482362), PBRT_F(0.583079159), PBRT_F(0.571854174), PBRT_F(0.560804546),
    PBRT_F(0.549927592), PBRT_F(0.539220572), PBRT_F(0.528680861), PBRT_F(0.518305838), PBRT_F(0.50809288), PBRT_F(0.498039544),
    PBRT_F(0.488143265), PBRT_F(0.478401601), PBRT_F(0.468812168), PBRT_F(0.45937258), PBRT_F(0.450080454), PBRT_F(0.440933526),
    PBRT_F(0.431929469), PBRT_F(0.423066139), PBRT_F(0.414341331), PBRT_F(0.405752778), PBRT_F(0.397298455), PBRT_F(0.388976216),
    PBRT_F(0.380784035), PBRT_F(0.372719884), PBRT_F(0.364781618), PBRT_F(0.356967449), PBRT_F(0.34927541), PBRT_F(0.341703475),
    PBRT_F(0.334249914), PBRT_F(0.32691282), PBRT_F(0.319690347), PBRT_F(0.312580705), PBRT_F(0.305582166), PBRT_F(0.298692942),
    PBRT_F(0.291911423), PBRT_F(0.285235822), PBRT_F(0.278664529), PBRT_F(0.272195935), PBRT_F(0.265828371), PBRT_F(0.259560347),
    PBRT_F(0.253390193), PBRT_F(0.247316495), PBRT_F(0.241337672), PBRT_F(0.235452279), PBRT_F(0.229658857), PBRT_F(0.223955944),
    PBRT_F(0.21834214), PBRT_F(0.212816045), PBRT_F(0.207376286), PBRT_F(0.202021524), PBRT_F(0.196750447), PBRT_F(0.191561714),
    PBRT_F(0.186454013), PBRT_F(0.181426153), PBRT_F(0.176476851), PBRT_F(0.171604887), PBRT_F(0.166809067), PBRT_F(0.162088141),
    PBRT_F(0.157441005), PBRT_F(0.152866468), PBRT_F(0.148363426), PBRT_F(0.143930718), PBRT_F(0.139567271), PBRT_F(0.135272011),
    PBRT_F(0.131043866), PBRT_F(0.126881793), PBRT_F(0.122784719), PBRT_F(0.11875169), PBRT_F(0.114781633), PBRT_F(0.11087364),
    PBRT_F(0.107026696), PBRT_F(0.103239879), PBRT_F(0.0995122194), PBRT_F(0.0958427936), PBRT_F(0.0922307223), PBRT_F(0.0886750817),
    PBRT_F(0.0851749927), PBRT_F(0.0817295909), PBRT_F(0.0783380121), PBRT_F(0.0749994367), PBRT_F(0.0717130303), PBRT_F(0.0684779733),
    PBRT_F(0.0652934611), PBRT_F(0.0621587038), PBRT_F(0.0590728968), PBRT_F(0.0560353249), PBRT_F(0.0530452281), PBRT_F(0.0501018465),
    PBRT_F(0.0472044498), PBRT_F(0.0443523228), PBRT_F(0.0415447652), PBRT_F(0.0387810767), PBRT_F(0.0360605568), PBRT_F(0.0333825648),
    PBRT_F(0.0307464004), PBRT_F(0.0281514227), PBRT_F(0.0255970061), PBRT_F(0.0230824798), PBRT_F(0.0206072628), PBRT_F(0.0181707144),
    PBRT_F(0.0157722086), PBRT_F(0.013411209), PBRT_F(0.0110870898), PBRT_F(0.0087992847), PBRT_F(0.0065472275), PBRT_F(0.00433036685),
    PBRT_F(0.0021481365), PBRT_F(0.0),
};

/* Log2 in pbrt is log(x) * log2(e); the native build contracts the level offset. */
PBRT_INLINE Float mip_level(i32 n_levels, Float width) {
    return cf_fma(cf_log(width), PBRT_F(1.4426950408889634), (Float)(n_levels - 1));
}

static Float sinc_f32(Float x) {
    x = cf_fabs(x);
    if (x < PBRT_F(1e-5)) return PBRT_F(1.0);
    return cf_sin(PBRT_PI * x) / (PBRT_PI * x);
}

static Float windowed_sinc(Float x, Float radius, Float tau) {
    if (cf_fabs(x) > radius) return PBRT_F(0.0);
    return sinc_f32(x) * sinc_f32(x / tau);
}

typedef struct ResampleWeight {
    i32 first_texel;
    Float weight[4];
} ResampleWeight;

static ResampleWeight *compute_resample_weights(i32 old_res, i32 new_res) {
    ResampleWeight *wt = (ResampleWeight *)sys_alloc((usize)new_res * sizeof(ResampleWeight));
    if (!wt) return nullptr;
    constexpr Float filter_width = PBRT_F(2.0);
    for (i32 i = 0; i < new_res; ++i) {
        Float center = ((Float)i + PBRT_F(0.5)) * (Float)old_res / (Float)new_res;
        wt[i].first_texel = (i32)cf_floor((center - filter_width) + PBRT_F(0.5));
        Float sum = PBRT_F(0.0);
        for (i32 j = 0; j < 4; ++j) {
            Float pos = (Float)wt[i].first_texel + (Float)j + PBRT_F(0.5);
            wt[i].weight[j] = windowed_sinc(pos - center, filter_width, PBRT_F(2.0));
            sum += wt[i].weight[j];
        }
        Float inv_sum = (sum != PBRT_F(0.0)) ? (PBRT_F(1.0) / sum) : PBRT_F(0.0);
        for (i32 j = 0; j < 4; ++j)
            wt[i].weight[j] *= inv_sum;
    }
    return wt;
}

static bool wrap_coord_1d(i32 *c, i32 res, PbrtWrapMode wm) {
    if (*c >= 0 && *c < res) return true;
    switch (wm) {
    case PBRT_WRAP_REPEAT:
        *c = pbrt_mod(*c, res);
        return true;
    case PBRT_WRAP_CLAMP:
        *c = i32_clamp(*c, 0, res - 1);
        return true;
    case PBRT_WRAP_BLACK:
        return false;
    case PBRT_WRAP_OCTAHEDRAL:
        /* Handled jointly in wrap_coord_2d */
        *c = i32_clamp(*c, 0, res - 1);
        return true;
    }
    return false;
}

static bool wrap_coord_2d(i32 *x, i32 *y, i32 w, i32 h, PbrtWrapMode wx, PbrtWrapMode wy) {
    if (wx == PBRT_WRAP_OCTAHEDRAL && wy == PBRT_WRAP_OCTAHEDRAL) {
        i32 ix = *x, iy = *y;
        if (ix < 0) {
            ix = -ix - 1;
            iy = h - 1 - iy;
        } else if (ix >= w) {
            ix = 2 * w - 1 - ix;
            iy = h - 1 - iy;
        }
        if (iy < 0) {
            iy = -iy - 1;
            ix = w - 1 - ix;
        } else if (iy >= h) {
            iy = 2 * h - 1 - iy;
            ix = w - 1 - ix;
        }
        *x = i32_clamp(ix, 0, w - 1);
        *y = i32_clamp(iy, 0, h - 1);
        return true;
    }
    return wrap_coord_1d(x, w, wx) && wrap_coord_1d(y, h, wy);
}

PbrtMIPMapOptions pbrt_mipmap_options_default(void) {
    return (PbrtMIPMapOptions){
        .filter_mode = PBRT_FILTER_EWA,
        .wrap_x = PBRT_WRAP_REPEAT,
        .wrap_y = PBRT_WRAP_REPEAT,
        .max_anisotropy = PBRT_F(8.0),
        .scale = PBRT_F(1.0),
        .invert = false,
        .encoding = CIMG_ENC_AUTO,
        .gamma = PBRT_F(0.0),
        .disable_image_textures = false
    };
}

PBRT_INLINE u8 mipmap_encode_u8_linear(Float v) {
    Float cl = cf_clamp(v, PBRT_F(0.0), PBRT_F(1.0));
    return (u8)i32_clamp((i32)cf_floor(cl * PBRT_F(255.0) + PBRT_F(0.5)), 0, 255);
}

/* Exact 8-step bisection against 255 precomputed decode((q + 0.5)/255) thresholds */
PBRT_INLINE u8 mipmap_encode_u8_thresh(Float v, const Float thresh[256]) {
    if (!(v > PBRT_F(0.0))) return 0u;
    if (v >= PBRT_F(1.0))   return 255u;
    i32 lo = 0, hi = 255;
    for (i32 step = 0; step < 8; ++step) {
        i32 mid = (lo + hi) >> 1;
        if (v >= thresh[mid]) lo = mid + 1;
        else                  hi = mid;
    }
    return (u8)lo;
}

static Float g_srgb_u8_lut[256];
static _Atomic i32 g_srgb_tbl_state = 0;

static void ensure_srgb_u8_tables(void) {
    if (PBRT_LIKELY(atomic_load_explicit(&g_srgb_tbl_state, memory_order_acquire) == 2))
        return;
    i32 expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_srgb_tbl_state, &expected, 1,
                                                memory_order_acq_rel, memory_order_acquire)) {
        // The rounded reciprocals change displacement even before interpolation.
        for (i32 i = 0; i < 256; ++i)
            g_srgb_u8_lut[i] = pbrt_srgb_to_linear((Float)i / PBRT_F(255.0));
        atomic_store_explicit(&g_srgb_tbl_state, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_srgb_tbl_state, memory_order_acquire) != 2)
            sys_cpu_relax();
    }
}

// Only explicit gamma encodings use inverse thresholds. For sRGB these
// disagree with v4's forward conversion at half-byte boundaries.
typedef struct MipGammaTable {
    Float thresh[256];
    u8 hint[1024];
} MipGammaTable;

PBRT_INLINE u8 mipmap_encode_srgb(Float v) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    Float encoded = pbrt_linear_to_srgb(v);
#else
    // Same minimax approximation and FMA order as v4 LinearToSRGB.
    Float encoded = 12.92f * v;
    if (v > 0.0031308f) {
        Float x = cf_sqrt(v);
        Float p = cf_fma(x, -0.016202083165206348f, 0.7551545191665577f);
        p = cf_fma(x, p, 2.0041169284241644f);
        p = cf_fma(x, p, 0.7642611304733891f);
        p = cf_fma(x, p, 0.03453868659826638f);
        p = cf_fma(x, p, -0.0016829072605308378f);
        Float q = x + 1.8970238036421054f;
        q = cf_fma(x, q, 0.6085338522168684f);
        q = cf_fma(x, q, 0.03467195408529984f);
        q = cf_fma(x, q, -0.00004375359692957097f);
        q = cf_fma(x, q, 4.178892964897981e-7f);
        encoded = p / q * v;
    }
#endif
    return (u8)c_floor((f64)(PBRT_F(255.0) * encoded) + 0.5);
}

PBRT_INLINE u8 mipmap_encode_u8(Float v, const MipGammaTable *gamma) {
    if (!(v > PBRT_F(0.0))) return 0u;
    if (v >= PBRT_F(1.0)) return 255u;
    if (!gamma) return mipmap_encode_srgb(v);
    const Float *thresh = gamma->thresh;
    i32 idx = (i32)(cf_sqrt(v) * PBRT_F(1023.0));
    i32 q = (i32)gamma->hint[idx];
    while (q < 255 && v >= thresh[q]) ++q;
    while (q > 0 && v < thresh[q - 1]) --q;
    return (u8)q;
}

typedef struct MipResampleXCtx {
    const Float            *src;
    const u8             *src_u8;
    const Float            *u8_lut;
    i32                   alpha_ch;
    Float                  *dst;
    const ResampleWeight *weights;
    i32                   src_w, src_h, dst_w;
    i32                   src_nc, dst_nc;
    PbrtWrapMode          wrap_x, wrap_y;
} MipResampleXCtx;

static void mip_resample_x_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    const MipResampleXCtx *c = (const MipResampleXCtx *)raw;
    const i32 sw = c->src_w, sh = c->src_h, dw = c->dst_w;
    const i32 snc = c->src_nc, dnc = c->dst_nc;
    const bool simple_wrap = !(c->wrap_x == PBRT_WRAP_OCTAHEDRAL && c->wrap_y == PBRT_WRAP_OCTAHEDRAL);

    if (simple_wrap && c->src_u8 != nullptr) {
        const Float *lut = c->u8_lut;
        const i32 ach = c->alpha_ch;
        constexpr Float INV255 = PBRT_F(1.0) / PBRT_F(255.0);
        for (i32 y = (i32)y0; y < (i32)y1; ++y) {
            const u8 *srow = c->src_u8 + (usize)y * (usize)sw * (usize)snc;
            Float *drow = c->dst + (usize)y * (usize)dw * (usize)dnc;
            for (i32 x = 0; x < dw; ++x) {
                const ResampleWeight *rw = &c->weights[x];
                i32 ft = rw->first_texel;
                Float w0 = rw->weight[0], w1 = rw->weight[1], w2 = rw->weight[2], w3 = rw->weight[3];
                Float *dst = drow + (usize)x * (usize)dnc;
                if (PBRT_LIKELY(ft >= 0 && ft + 3 < sw)) {
                    const u8 *s0 = srow + (usize)(ft + 0) * (usize)snc;
                    const u8 *s1 = s0 + snc;
                    const u8 *s2 = s1 + snc;
                    const u8 *s3 = s2 + snc;
                    if (dnc == 3 && ach < 0) {
                        dst[0] = w0 * lut[s0[0]] + w1 * lut[s1[0]] + w2 * lut[s2[0]] + w3 * lut[s3[0]];
                        dst[1] = w0 * lut[s0[1]] + w1 * lut[s1[1]] + w2 * lut[s2[1]] + w3 * lut[s3[1]];
                        dst[2] = w0 * lut[s0[2]] + w1 * lut[s1[2]] + w2 * lut[s2[2]] + w3 * lut[s3[2]];
                    } else if (dnc == 4 && ach == 3) {
                        dst[0] = w0 * lut[s0[0]] + w1 * lut[s1[0]] + w2 * lut[s2[0]] + w3 * lut[s3[0]];
                        dst[1] = w0 * lut[s0[1]] + w1 * lut[s1[1]] + w2 * lut[s2[1]] + w3 * lut[s3[1]];
                        dst[2] = w0 * lut[s0[2]] + w1 * lut[s1[2]] + w2 * lut[s2[2]] + w3 * lut[s3[2]];
                        dst[3] = (w0 * (Float)s0[3] + w1 * (Float)s1[3] + w2 * (Float)s2[3] + w3 * (Float)s3[3]) * INV255;
                    } else {
                        for (i32 k = 0; k < dnc; ++k) {
                            Float v0 = (k == ach) ? ((Float)s0[k] * INV255) : lut[s0[k]];
                            Float v1 = (k == ach) ? ((Float)s1[k] * INV255) : lut[s1[k]];
                            Float v2 = (k == ach) ? ((Float)s2[k] * INV255) : lut[s2[k]];
                            Float v3 = (k == ach) ? ((Float)s3[k] * INV255) : lut[s3[k]];
                            dst[k] = w0 * v0 + w1 * v1 + w2 * v2 + w3 * v3;
                        }
                    }
                } else {
                    for (i32 k = 0; k < dnc; ++k) dst[k] = PBRT_F(0.0);
                    for (i32 j = 0; j < 4; ++j) {
                        i32 ox = ft + j;
                        if (!wrap_coord_1d(&ox, sw, c->wrap_x)) continue;
                        const u8 *sp = srow + (usize)ox * (usize)snc;
                        Float w = rw->weight[j];
                        for (i32 k = 0; k < dnc; ++k)
                            dst[k] += w * ((k == ach) ? ((Float)sp[k] * INV255) : lut[sp[k]]);
                    }
                }
            }
        }
        return;
    }

    if (simple_wrap) {
        for (i32 y = (i32)y0; y < (i32)y1; ++y) {
            const Float *srow = c->src + (usize)y * (usize)sw * (usize)snc;
            Float *drow = c->dst + (usize)y * (usize)dw * (usize)dnc;
            for (i32 x = 0; x < dw; ++x) {
                const ResampleWeight *rw = &c->weights[x];
                i32 ft = rw->first_texel;
                Float w0 = rw->weight[0], w1 = rw->weight[1], w2 = rw->weight[2], w3 = rw->weight[3];
                Float *dst = drow + (usize)x * (usize)dnc;
                if (PBRT_LIKELY(ft >= 0 && ft + 3 < sw)) {
                    const Float *s0 = srow + (usize)(ft + 0) * (usize)snc;
                    const Float *s1 = s0 + snc;
                    const Float *s2 = s1 + snc;
                    const Float *s3 = s2 + snc;
                    if (dnc == 3) {
                        dst[0] = w0 * s0[0] + w1 * s1[0] + w2 * s2[0] + w3 * s3[0];
                        dst[1] = w0 * s0[1] + w1 * s1[1] + w2 * s2[1] + w3 * s3[1];
                        dst[2] = w0 * s0[2] + w1 * s1[2] + w2 * s2[2] + w3 * s3[2];
                    } else if (dnc == 4) {
                        dst[0] = w0 * s0[0] + w1 * s1[0] + w2 * s2[0] + w3 * s3[0];
                        dst[1] = w0 * s0[1] + w1 * s1[1] + w2 * s2[1] + w3 * s3[1];
                        dst[2] = w0 * s0[2] + w1 * s1[2] + w2 * s2[2] + w3 * s3[2];
                        dst[3] = w0 * s0[3] + w1 * s1[3] + w2 * s2[3] + w3 * s3[3];
                    } else {
                        for (i32 k = 0; k < dnc; ++k)
                            dst[k] = w0 * s0[k] + w1 * s1[k] + w2 * s2[k] + w3 * s3[k];
                    }
                } else {
                    for (i32 k = 0; k < dnc; ++k) dst[k] = PBRT_F(0.0);
                    for (i32 j = 0; j < 4; ++j) {
                        i32 ox = ft + j;
                        if (!wrap_coord_1d(&ox, sw, c->wrap_x)) continue;
                        const Float *sp = srow + (usize)ox * (usize)snc;
                        Float w = rw->weight[j];
                        for (i32 k = 0; k < dnc; ++k) dst[k] += w * sp[k];
                    }
                }
            }
        }
        return;
    }

    /* Octahedral wrap fallback */
    const Float *lut = c->u8_lut;
    const i32 ach = c->alpha_ch;
    constexpr Float INV255 = PBRT_F(1.0) / PBRT_F(255.0);
    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        for (i32 x = 0; x < dw; ++x) {
            Float *dst = &c->dst[((usize)y * (usize)dw + (usize)x) * (usize)dnc];
            for (i32 k = 0; k < dnc; ++k) dst[k] = PBRT_F(0.0);
            for (i32 j = 0; j < 4; ++j) {
                i32 ox = c->weights[x].first_texel + j;
                i32 oy = y;
                if (!wrap_coord_2d(&ox, &oy, sw, sh, c->wrap_x, c->wrap_y))
                    continue;
                Float w = c->weights[x].weight[j];
                usize off = ((usize)oy * (usize)sw + (usize)ox) * (usize)snc;
                if (c->src_u8) {
                    const u8 *sp = c->src_u8 + off;
                    for (i32 k = 0; k < dnc; ++k)
                        dst[k] += w * ((k == ach) ? ((Float)sp[k] * INV255) : lut[sp[k]]);
                } else {
                    const Float *sp = c->src + off;
                    for (i32 k = 0; k < dnc; ++k) dst[k] += w * sp[k];
                }
            }
        }
    }
}

typedef struct MipResampleYCtx {
    const Float            *src;
    Float                  *dst;
    const ResampleWeight *weights;
    i32                   w, src_h, dst_h, nc;
    PbrtWrapMode          wrap_x, wrap_y;
} MipResampleYCtx;

static void mip_resample_y_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    const MipResampleYCtx *c = (const MipResampleYCtx *)raw;
    const i32 w = c->w, sh = c->src_h, nc = c->nc;
    const usize row_floats = (usize)w * (usize)nc;

    if (PBRT_LIKELY(!(c->wrap_x == PBRT_WRAP_OCTAHEDRAL && c->wrap_y == PBRT_WRAP_OCTAHEDRAL))) {
        for (i32 y = (i32)y0; y < (i32)y1; ++y) {
            const ResampleWeight *rw = &c->weights[y];
            const Float *rows[4];
            Float wts[4];
            for (i32 j = 0; j < 4; ++j) {
                i32 oy = rw->first_texel + j;
                if (wrap_coord_1d(&oy, sh, c->wrap_y)) {
                    rows[j] = c->src + (usize)oy * row_floats;
                    wts[j]  = rw->weight[j];
                } else {
                    rows[j] = c->src;
                    wts[j]  = PBRT_F(0.0);
                }
            }
            const Float *restrict r0 = rows[0], *restrict r1 = rows[1];
            const Float *restrict r2 = rows[2], *restrict r3 = rows[3];
            Float *restrict drow = c->dst + (usize)y * row_floats;
            Float w0 = wts[0], w1 = wts[1], w2 = wts[2], w3 = wts[3];
            for (usize i = 0; i < row_floats; ++i) {
                Float v = w0 * r0[i] + w1 * r1[i] + w2 * r2[i] + w3 * r3[i];
                drow[i] = v > PBRT_F(0.0) ? v : PBRT_F(0.0);
            }
        }
        return;
    }

    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        for (i32 x = 0; x < w; ++x) {
            Float *dst = &c->dst[((usize)y * (usize)w + (usize)x) * (usize)nc];
            for (i32 k = 0; k < nc; ++k) dst[k] = PBRT_F(0.0);
            for (i32 j = 0; j < 4; ++j) {
                i32 ox = x;
                i32 oy = c->weights[y].first_texel + j;
                if (!wrap_coord_2d(&ox, &oy, w, sh, c->wrap_x, c->wrap_y))
                    continue;
                const Float *src = &c->src[((usize)oy * (usize)w + (usize)ox) * (usize)nc];
                Float wgt = c->weights[y].weight[j];
                for (i32 k = 0; k < nc; ++k) dst[k] += wgt * src[k];
            }
            for (i32 k = 0; k < nc; ++k)
                if (dst[k] < PBRT_F(0.0)) dst[k] = PBRT_F(0.0);
        }
    }
}

/* Direct U8 inputs can stay compact until the first reduction. */
PBRT_INLINE Float mip_decode_u8(u8 v, i32 channel, i32 alpha_ch, const Float *lut) {
    return channel == alpha_ch ? (Float)v * (PBRT_F(1.0) / PBRT_F(255.0)) : lut[v];
}

typedef struct MipEncodeCtx {
    const Float      *src;
    i32             src_nc;
    i32             w, h, nc;
    PbrtMIPStorage  storage;
    void           *dst;
    bool            use_linear;
    i32             alpha_ch;
    const MipGammaTable *gamma;
} MipEncodeCtx;

static void mip_encode_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    const MipEncodeCtx *c = (const MipEncodeCtx *)raw;
    const i32 w = c->w, nc = c->nc, snc = c->src_nc;
    if (c->storage == PBRT_MIP_U8) {
        u8 *dst_u8 = (u8 *)c->dst;
        const bool ulin = c->use_linear;
        const i32 ach = c->alpha_ch;
        if (ulin) {
            for (i32 y = (i32)y0; y < (i32)y1; ++y) {
                const Float *srow = c->src + (usize)y * (usize)w * (usize)snc;
                u8 *drow = dst_u8 + (usize)y * (usize)w * (usize)nc;
                if (snc == nc) {
                    usize n = (usize)w * (usize)nc;
                    for (usize i = 0; i < n; ++i)
                        drow[i] = mipmap_encode_u8_linear(srow[i]);
                } else {
                    for (i32 x = 0; x < w; ++x)
                        for (i32 k = 0; k < nc; ++k)
                            drow[(usize)x * (usize)nc + (usize)k] =
                                mipmap_encode_u8_linear(srow[(usize)x * (usize)snc + (usize)k]);
                }
            }
        } else if (ach < 0 && snc == nc) {
            for (i32 y = (i32)y0; y < (i32)y1; ++y) {
                const Float *srow = c->src + (usize)y * (usize)w * (usize)nc;
                u8 *drow = dst_u8 + (usize)y * (usize)w * (usize)nc;
                usize n = (usize)w * (usize)nc;
                for (usize i = 0; i < n; ++i)
                    drow[i] = mipmap_encode_u8(srow[i], c->gamma);
            }
        } else {
            for (i32 y = (i32)y0; y < (i32)y1; ++y) {
                const Float *srow = c->src + (usize)y * (usize)w * (usize)snc;
                u8 *drow = dst_u8 + (usize)y * (usize)w * (usize)nc;
                for (i32 x = 0; x < w; ++x) {
                    const Float *sp = srow + (usize)x * (usize)snc;
                    u8 *dp = drow + (usize)x * (usize)nc;
                    for (i32 k = 0; k < nc; ++k) {
                        dp[k] = (k == ach)
                                    ? mipmap_encode_u8_linear(sp[k])
                                    : mipmap_encode_u8(sp[k], c->gamma);
                    }
                }
            }
        }
    } else if (c->storage == PBRT_MIP_F16) {
        u16 *dst_f16 = (u16 *)c->dst;
        for (i32 y = (i32)y0; y < (i32)y1; ++y) {
            const Float *srow = c->src + (usize)y * (usize)w * (usize)snc;
            u16 *drow = dst_f16 + (usize)y * (usize)w * (usize)nc;
            for (i32 x = 0; x < w; ++x) {
                const Float *sp = srow + (usize)x * (usize)snc;
                u16 *dp = drow + (usize)x * (usize)nc;
                for (i32 k = 0; k < nc; ++k)
                    dp[k] = f32_to_half(sp[k]);
            }
        }
    }
}

typedef struct MipDownsampleCtx {
    const Float *src;
    const u8  *bytes;
    const Float *lut;
    Float       *dst;
    i32        pw, ph, stride, sw, nc, alpha_ch;
} MipDownsampleCtx;

static void mip_downsample_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    const MipDownsampleCtx *c = raw;
    const usize dx = c->pw > 1 ? (usize)c->stride : 0;
    const usize dy = c->ph > 1 ? (usize)c->pw * c->stride : 0;
    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        usize i = 2 * (usize)y * dy;
        Float *out = c->dst + (usize)y * c->sw * c->nc;
        for (i32 x = 0; x < c->sw; ++x, i += 2 * dx) {
            if (c->bytes) {
                const u8 *v = c->bytes + i;
                for (i32 k = 0; k < c->nc; ++k)
                    *out++ = PBRT_F(0.25) * (mip_decode_u8(v[k], k, c->alpha_ch, c->lut) +
                                     mip_decode_u8(v[k + dx], k, c->alpha_ch, c->lut) +
                                     mip_decode_u8(v[k + dy], k, c->alpha_ch, c->lut) +
                                     mip_decode_u8(v[k + dx + dy], k, c->alpha_ch, c->lut));
            } else {
                const Float *v = c->src + i;
                for (i32 k = 0; k < c->nc; ++k)
                    *out++ = PBRT_F(0.25) * (v[k] + v[k + dx] + v[k + dy] + v[k + dx + dy]);
            }
        }
    }
}

PBRT_INLINE PbrtMIPLevel mip_make_level(i32 w, i32 h, void *ptr) {
    PbrtMIPLevel lv = { 0 };
    lv.width   = w;
    lv.height  = h;
    lv.is_pow2 = (w > 0 && h > 0 && ((u32)w & ((u32)w - 1u)) == 0u &&
                  ((u32)h & ((u32)h - 1u)) == 0u);
    lv.mask_x  = (u32)(w - 1);
    lv.mask_y  = (u32)(h - 1);
    lv.data    = (Float *)ptr;
    return lv;
}

static bool mipmap_init_from_image_impl(PbrtMIPMap *mm, CImage *img, PbrtMIPMapOptions opt,
                                        bool take_ownership) {
    if (!mm || !img || (!img->pixels_f32 && !img->pixels_u8) ||
        img->width <= 0 || img->height <= 0 || img->n_channels <= 0)
        return false;

    memset(mm, 0, sizeof(*mm));

    i32 nc = i32_clamp(img->n_channels, 1, 4);
    mm->n_channels = nc;
    mm->orig_width = img->width;
    mm->orig_height = img->height;
    mm->filter_mode = opt.filter_mode;
    mm->wrap_x = opt.wrap_x;
    mm->wrap_y = opt.wrap_y;
    mm->colorspace = (PbrtColorSpaceId)img->colorspace;
    mm->max_anisotropy = opt.max_anisotropy > PBRT_F(0.0) ? opt.max_anisotropy : PBRT_F(8.0);
    mm->scale = opt.scale;
    mm->invert = opt.invert;
    mm->has_alpha = img->has_alpha || (nc == 4) || (nc == 2);
    mm->alpha_linear = img->alpha_linear;

    PbrtMIPStorage storage = PBRT_MIP_F32;
    if (img->fmt == CIMG_FMT_U8)
        storage = PBRT_MIP_U8;
    else if (img->fmt == CIMG_FMT_HALF)
        storage = PBRT_MIP_F16;
    mm->storage = storage;

    bool use_linear = (opt.encoding == CIMG_ENC_LINEAR);
    bool use_gamma  = (opt.encoding == CIMG_ENC_GAMMA && opt.gamma > PBRT_F(0.0) && cf_isfinite(opt.gamma));
    mm->alpha_ch    = (img->alpha_linear && (nc == 4 || nc == 2)) ? (i8)(nc - 1) : (i8)-1;

    MipGammaTable gamma_table;
    const MipGammaTable *gamma = use_gamma ? &gamma_table : NULL;
    if (storage == PBRT_MIP_U8) {
        if (!use_linear && !use_gamma) {
            ensure_srgb_u8_tables();
            memcpy(mm->u8_lut, g_srgb_u8_lut, sizeof(mm->u8_lut));
        } else {
            for (i32 i = 0; i < 256; ++i) {
                Float u = (Float)i * (PBRT_F(1.0) / PBRT_F(255.0));
                if (use_linear) {
                    // LinearColorEncoding::ToLinear uses byte / 255.f even in FP64.
                    mm->u8_lut[i] = (Float)((f32)i / 255.f);
                } else {
                    mm->u8_lut[i] = (i == 0) ? PBRT_F(0.0) : ((i == 255) ? PBRT_F(1.0) : cf_pow(u, opt.gamma));
                }
            }
            if (use_gamma) {
                for (i32 i = 0; i < 255; ++i) {
                    Float u = ((Float)i + PBRT_F(0.5)) * (PBRT_F(1.0) / PBRT_F(255.0));
                    gamma_table.thresh[i] = cf_pow(u, opt.gamma);
                }
                gamma_table.thresh[255] = PBRT_F(2.0);
                constexpr Float inv_1023 = PBRT_F(1.0) / PBRT_F(1023.0);
                for (i32 i = 0; i < 1024; ++i) {
                    Float t = (Float)i * inv_1023;
                    gamma_table.hint[i] = mipmap_encode_u8_thresh(t * t, gamma_table.thresh);
                }
            }
        }
    }

    // v4 NormalMap reads the original Image. Resizing even level zero
    // moves texel centers and changes the tangent-space normal.
    i32 w0 = opt.normal_map ? img->width : (i32)pbrt_round_up_pow2((u32)img->width);
    i32 h0 = opt.normal_map ? img->height : (i32)pbrt_round_up_pow2((u32)img->height);
    usize elem_size = (storage == PBRT_MIP_U8) ? sizeof(u8)
                    : (storage == PBRT_MIP_F16 ? sizeof(u16) : sizeof(Float));

    /* Build level 0 (resample via Lanczos if non-power-of-2; encode directly into compact storage) */
    Float *img_float_conv = nullptr;
#ifdef PBRT_FLOAT_AS_DOUBLE
    if (img->pixels_f32) {
        usize total_src = (usize)img->width * (usize)img->height * (usize)img->n_channels;
        img_float_conv = (Float *)sys_alloc(total_src * sizeof(Float));
        if (!img_float_conv) return false;
        for (usize i = 0; i < total_src; ++i)
            img_float_conv[i] = (Float)img->pixels_f32[i];
    }
    const Float *img_pixels_float = img_float_conv;
#else
    const Float *img_pixels_float = img->pixels_f32;
#endif
    const Float *lv0_src_f32 = img_pixels_float;
    const u8  *lv0_src_u8  = (storage == PBRT_MIP_U8 && img->pixels_u8 && !img->pixels_f32)
                                 ? img->pixels_u8
                                 : nullptr;
    i32 lv0_src_nc = img->n_channels;
    Float *resampled_f32 = nullptr;
    void *level0_ptr = nullptr;

    if (w0 != img->width || h0 != img->height) {
        const bool is_oct = (opt.wrap_x == PBRT_WRAP_OCTAHEDRAL && opt.wrap_y == PBRT_WRAP_OCTAHEDRAL);
        const bool do_x = (w0 != img->width) || is_oct || (img->n_channels != nc);
        const bool do_y = (h0 != img->height) || is_oct;

        Float *tmp = nullptr;
        if (do_x) {
            ResampleWeight *s_weights = compute_resample_weights(img->width, w0);
            tmp = (Float *)sys_alloc((usize)w0 * (usize)img->height * (usize)nc * sizeof(Float));
            if (!s_weights || !tmp) {
                sys_free(s_weights);
                sys_free(tmp);
                sys_free(img_float_conv);
                return false;
            }
            MipResampleXCtx rx_ctx = {
                img_pixels_float, lv0_src_u8, mm->u8_lut, (i32)mm->alpha_ch,
                tmp, s_weights, img->width, img->height, w0,
                img->n_channels, nc, opt.wrap_x, opt.wrap_y
            };
            if (img->height >= 64 && sys_parallel_nthreads() > 1)
                sys_parallel_for(0, img->height, 8, mip_resample_x_rows, &rx_ctx);
            else
                mip_resample_x_rows(0, img->height, 0, &rx_ctx);
            sys_free(s_weights);
        }

        if (do_y) {
            ResampleWeight *t_weights = compute_resample_weights(img->height, h0);
            if (!t_weights) {
                sys_free(tmp);
                sys_free(img_float_conv);
                return false;
            }
            if (!do_x && lv0_src_u8) {
                // A vertical-only resize still needs linear pixels before filtering.
                usize count = (usize)w0 * img->height * nc;
                tmp = sys_alloc(count * sizeof(Float));
                if (!tmp) {
                    sys_free(t_weights);
                    sys_free(img_float_conv);
                    return false;
                }
                for (usize i = 0; i < count; ++i)
                    tmp[i] = mip_decode_u8(lv0_src_u8[i], (i32)(i % nc), mm->alpha_ch, mm->u8_lut);
            }
            resampled_f32 = (Float *)sys_alloc((usize)w0 * (usize)h0 * (usize)nc * sizeof(Float));
            if (!resampled_f32) {
                sys_free(t_weights);
                sys_free(tmp);
                sys_free(img_float_conv);
                return false;
            }
            MipResampleYCtx ry_ctx = {
                tmp ? tmp : img_pixels_float, resampled_f32, t_weights,
                w0, img->height, h0, nc, opt.wrap_x, opt.wrap_y
            };
            if (h0 >= 64 && sys_parallel_nthreads() > 1)
                sys_parallel_for(0, h0, 8, mip_resample_y_rows, &ry_ctx);
            else
                mip_resample_y_rows(0, h0, 0, &ry_ctx);
            sys_free(t_weights);
            sys_free(tmp);
            lv0_src_f32 = resampled_f32;
            lv0_src_u8  = nullptr;
            lv0_src_nc  = nc;
        } else {
            /* Only X resampled: clamp negative Lanczos ringing before reduction. */
            usize total = (usize)w0 * (usize)h0 * (usize)nc;
            for (usize i = 0; i < total; ++i)
                if (tmp[i] < PBRT_F(0.0)) tmp[i] = PBRT_F(0.0);
            resampled_f32 = tmp;
            lv0_src_f32 = resampled_f32;
            lv0_src_u8  = nullptr;
            lv0_src_nc  = nc;
        }
    }

    if (storage == PBRT_MIP_F32) {
        if (resampled_f32) {
            level0_ptr = resampled_f32;
            resampled_f32 = nullptr;
        } else if (img_float_conv && lv0_src_f32 == img_float_conv && lv0_src_nc == nc) {
            level0_ptr = img_float_conv;
            img_float_conv = nullptr;
        } else if (take_ownership && lv0_src_nc == nc && img_pixels_float == lv0_src_f32 && !img_float_conv) {
            level0_ptr = img->pixels_f32;
            img->pixels_f32 = nullptr;
        } else {
            Float *buf = (Float *)sys_alloc((usize)w0 * (usize)h0 * (usize)nc * sizeof(Float));
            if (!buf) { sys_free(img_float_conv); return false; }
            if (lv0_src_nc == nc) {
                memcpy(buf, lv0_src_f32, (usize)w0 * (usize)h0 * (usize)nc * sizeof(Float));
            } else {
                usize npix = (usize)w0 * (usize)h0;
                for (usize i = 0; i < npix; ++i)
                    for (i32 c = 0; c < nc; ++c)
                        buf[i * (usize)nc + (usize)c] = lv0_src_f32[i * (usize)lv0_src_nc + (usize)c];
            }
            level0_ptr = buf;
        }
    } else if (storage == PBRT_MIP_U8 && lv0_src_u8 != nullptr) {
        /* Direct u8 power-of-2 fast path: zero f32 expansion, zero copy when transferring ownership! */
        if (take_ownership && lv0_src_nc == nc && img->pixels_u8 == lv0_src_u8) {
            level0_ptr = img->pixels_u8;
            img->pixels_u8 = nullptr;
        } else {
            usize nbytes = (usize)w0 * (usize)h0 * (usize)nc;
            u8 *buf = (u8 *)sys_alloc(nbytes);
            if (!buf) { sys_free(img_float_conv); return false; }
            if (lv0_src_nc == nc) {
                memcpy(buf, lv0_src_u8, nbytes);
            } else {
                usize npix = (usize)w0 * (usize)h0;
                for (usize i = 0; i < npix; ++i)
                    for (i32 c = 0; c < nc; ++c)
                        buf[i * (usize)nc + (usize)c] = lv0_src_u8[i * (usize)lv0_src_nc + (usize)c];
            }
            level0_ptr = buf;
        }
    } else {
        level0_ptr = sys_alloc((usize)w0 * (usize)h0 * (usize)nc * elem_size);
        if (!level0_ptr) {
            sys_free(resampled_f32);
            sys_free(img_float_conv);
            return false;
        }
        MipEncodeCtx ectx = {
            lv0_src_f32, lv0_src_nc, w0, h0, nc, storage, level0_ptr,
            use_linear, (i32)mm->alpha_ch, gamma
        };
        if (h0 >= 64 && sys_parallel_nthreads() > 1)
            sys_parallel_for(0, h0, 8, mip_encode_rows, &ectx);
        else
            mip_encode_rows(0, h0, 0, &ectx);
    }
    Float *scratch = resampled_f32;
    if (storage != PBRT_MIP_F32 && lv0_src_f32 == img_float_conv && img_float_conv) {
        scratch = img_float_conv;
        img_float_conv = nullptr;
    }
    sys_free(img_float_conv);

    i32 n_levels = opt.normal_map ? 1 : 1 + pbrt_log2_int((u32)i32_max(w0, h0));
    mm->levels = (PbrtMIPLevel *)sys_alloc_zero((usize)n_levels * sizeof(PbrtMIPLevel));
    if (!mm->levels) {
        sys_free(scratch);
        sys_free(level0_ptr);
        return false;
    }
    mm->n_levels = n_levels;
    mm->levels[0] = mip_make_level(w0, h0, level0_ptr);

    // Keep unquantized pixels for the next level only. Stored U8/Half values
    // must never feed back into the box filter (Image::GeneratePyramid).
    const Float *src = storage == PBRT_MIP_F32 ? level0_ptr : lv0_src_f32;
    i32 stride = storage == PBRT_MIP_F32 ? nc : lv0_src_nc;
    for (i32 lv = 1; lv < n_levels; ++lv) {
        const PbrtMIPLevel *prev = &mm->levels[lv - 1];
        i32 sw = i32_max(1, prev->width / 2);
        i32 sh = i32_max(1, prev->height / 2);
        usize count = (usize)sw * sh * nc;
        Float *next = sys_alloc(count * sizeof(Float));
        if (!next) {
            sys_free(scratch);
            pbrt_mipmap_destroy(mm);
            return false;
        }
        MipDownsampleCtx dctx = { src, lv0_src_u8, mm->u8_lut, next, prev->width,
                                  prev->height, stride, sw, nc, mm->alpha_ch };
        bool parallel = sh >= 64 && sys_parallel_nthreads() > 1;
        if (parallel)
            sys_parallel_for(0, sh, 8, mip_downsample_rows, &dctx);
        else
            mip_downsample_rows(0, sh, 0, &dctx);
        sys_free(scratch);
        src = next;
        stride = nc;
        lv0_src_u8 = nullptr;
        void *cur = next;
        if (storage != PBRT_MIP_F32) {
            scratch = next;
            cur = sys_alloc(count * elem_size);
            if (!cur) {
                sys_free(scratch);
                pbrt_mipmap_destroy(mm);
                return false;
            }
            MipEncodeCtx ectx = { next, nc, sw, sh, nc, storage, cur, use_linear,
                                  mm->alpha_ch, gamma };
            if (parallel)
                sys_parallel_for(0, sh, 8, mip_encode_rows, &ectx);
            else
                mip_encode_rows(0, sh, 0, &ectx);
        }
        mm->levels[lv] = mip_make_level(sw, sh, cur);
    }
    sys_free(scratch);
    if (opt.disable_image_textures && mm->n_levels > 1) {
        i32 top = mm->n_levels - 1;
        for (i32 lv = 0; lv < top; ++lv)
            sys_free(mm->levels[lv].data);
        mm->levels[0] = mm->levels[top];
        mm->n_levels = 1;
    }
    return true;
}

bool pbrt_mipmap_init_from_image(PbrtMIPMap *mm, const CImage *img, PbrtMIPMapOptions opt) {
    return mipmap_init_from_image_impl(mm, (CImage *)img, opt, false);
}

bool pbrt_mipmap_init_from_image_consume(PbrtMIPMap *mm, CImage *img, PbrtMIPMapOptions opt) {
    return mipmap_init_from_image_impl(mm, img, opt, true);
}

bool pbrt_mipmap_init_from_file(PbrtMIPMap *mm, const char *path, PbrtMIPMapOptions opt) {
    CImage img = { 0 };
    if (!c_image_read_compact(path, opt.encoding, opt.gamma, &img))
        return false;
    bool ok = pbrt_mipmap_init_from_image_consume(mm, &img, opt);
    c_image_free(&img);
    return ok;
}

void pbrt_mipmap_destroy(PbrtMIPMap *mm) {
    if (!mm) return;
    if (mm->levels) {
        for (i32 i = 0; i < mm->n_levels; ++i)
            sys_free(mm->levels[i].data);
        sys_free(mm->levels);
    }
    memset(mm, 0, sizeof(*mm));
}

PBRT_INLINE void mipmap_fetch_texel(const PbrtMIPMap *mm, i32 level, i32 x, i32 y, Float out[4]) {
    const PbrtMIPLevel *lv = &mm->levels[level];
    if (PBRT_LIKELY(lv->is_pow2 && mm->wrap_x == PBRT_WRAP_REPEAT && mm->wrap_y == PBRT_WRAP_REPEAT)) {
        x = (i32)((u32)x & lv->mask_x);
        y = (i32)((u32)y & lv->mask_y);
    } else if (!wrap_coord_2d(&x, &y, lv->width, lv->height, mm->wrap_x, mm->wrap_y)) {
        out[0] = out[1] = out[2] = out[3] = PBRT_F(0.0);
        return;
    }
    const i32 nc = mm->n_channels;
    const usize base = ((usize)y * (usize)lv->width + (usize)x) * (usize)nc;
    if (mm->storage == PBRT_MIP_U8) {
        const u8 *src = lv->data_u8 + base;
        const Float *lut = mm->u8_lut;
        const i32 ach = (i32)mm->alpha_ch;
        for (i32 c = 0; c < nc; ++c)
            out[c] = (c == ach) ? ((Float)src[c] * (PBRT_F(1.0) / PBRT_F(255.0))) : lut[src[c]];
    } else if (mm->storage == PBRT_MIP_F16) {
        const u16 *src = lv->data_f16 + base;
        for (i32 c = 0; c < nc; ++c)
            out[c] = half_to_f32(src[c]);
    } else {
        const Float *src = lv->data + base;
        for (i32 c = 0; c < nc; ++c)
            out[c] = src[c];
    }
    for (i32 c = nc; c < 4; ++c) out[c] = (c == 3) ? PBRT_F(1.0) : out[0];
}

/* ch >= 0 requests exactly one stored component. The shared LOD and
 * footprint calculations retain the same rounding as full-color filtering. */
PBRT_INLINE Float mipmap_fetch_one(const PbrtMIPMap *mm, const PbrtMIPLevel *lv,
                                 i32 x, i32 y, i32 ch, bool raw_alpha) {
    if (lv->is_pow2 && mm->wrap_x == PBRT_WRAP_REPEAT && mm->wrap_y == PBRT_WRAP_REPEAT) {
        x = (u32)x & lv->mask_x;
        y = (u32)y & lv->mask_y;
    } else if (!wrap_coord_2d(&x, &y, lv->width, lv->height, mm->wrap_x, mm->wrap_y)) {
        return PBRT_F(0.0);
    }
    usize i = ((usize)y * lv->width + x) * mm->n_channels + ch;
    if (mm->storage == PBRT_MIP_U8) {
        u8 v = lv->data_u8[i];
        if (raw_alpha) return (Float)v;
        return ch == mm->alpha_ch ? (Float)v * (PBRT_F(1.0) / PBRT_F(255.0)) : mm->u8_lut[v];
    }
    return mm->storage == PBRT_MIP_F16 ? half_to_f32(lv->data_f16[i]) : lv->data[i];
}

PBRT_INLINE void mipmap_fetch_filtered(const PbrtMIPMap *mm, i32 ch, i32 level,
                                       i32 x, i32 y, Float out[4]) {
    if (ch >= 0) out[0] = mipmap_fetch_one(mm, &mm->levels[level], x, y, ch, false);
    else mipmap_fetch_texel(mm, level, x, y, out);
}

static inline Float bilerp4_fma(Float w00, Float w10, Float w01, Float w11, Float v0, Float v1, Float v2, Float v3) {
    return cf_fma(w11, v3, cf_fma(w01, v2, cf_fma(w00, v0, w10 * v1)));
}

static inline Float bilerp_reference(Float w00, Float w10, Float w01, Float w11, Float v0, Float v1, Float v2, Float v3) {
    // Match Image::BilerpChannel, including the rounding of displacement.
    return w00 * v0 + w10 * v1 + w01 * v2 + w11 * v3;
}

static void mipmap_bilerp_level(const PbrtMIPMap *mm, i32 ch, i32 level, Vec2f st, bool scalar_texture, Float out[4]) {
    const PbrtMIPLevel *lv = &mm->levels[level];
    Float s = st.x * (Float)lv->width - PBRT_F(0.5);
    Float t = st.y * (Float)lv->height - PBRT_F(0.5);
    Float fs = cf_floor(s), ft = cf_floor(t);
    i32 is = (i32)fs, it = (i32)ft;
    Float ds = s - fs, dt = t - ft;

    Float omx = PBRT_F(1.0) - ds, omy = PBRT_F(1.0) - dt;
    Float w00 = omx * omy;
    Float w10 = ds * omy;
    Float w01 = omx * dt;
    Float w11 = ds * dt;

    if (scalar_texture || ch >= 0) {
        /* Bilerp<Float> interpolates RGB before averaging and uses alpha
         * for RGBA. Keep explicit channel and spectrum lookups separate. */
        i32 first = scalar_texture ? (mm->n_channels == 4 ? 3 : 0) : ch;
        i32 count = scalar_texture && mm->n_channels == 3 ? 3 : 1;
        bool raw_alpha = !scalar_texture && ch == 3 && mm->alpha_ch == 3 && mm->storage == PBRT_MIP_U8 &&
                         lv->is_pow2 && mm->wrap_x == PBRT_WRAP_REPEAT && mm->wrap_y == PBRT_WRAP_REPEAT;
        bool reference_order = scalar_texture || (mm->storage == PBRT_MIP_U8 && mm->n_channels == 1);
        Float sum = PBRT_F(0.0);
        for (i32 i = first; i < first + count; ++i) {
            Float a = mipmap_fetch_one(mm, lv, is,     it,     i, raw_alpha);
            Float b = mipmap_fetch_one(mm, lv, is + 1, it,     i, raw_alpha);
            Float c = mipmap_fetch_one(mm, lv, is,     it + 1, i, raw_alpha);
            Float d = mipmap_fetch_one(mm, lv, is + 1, it + 1, i, raw_alpha);
            sum += reference_order ? bilerp_reference(w00, w10, w01, w11, a, b, c, d)
                                   : bilerp4_fma(w00, w10, w01, w11, a, b, c, d);
        }
        Float v = count == 3 ? sum / PBRT_F(3.0) : sum;
        out[0] = raw_alpha ? v * (PBRT_F(1.0) / PBRT_F(255.0)) : v;
        return;
    }

    if (PBRT_LIKELY(lv->is_pow2 && mm->wrap_x == PBRT_WRAP_REPEAT && mm->wrap_y == PBRT_WRAP_REPEAT &&
                    mm->storage == PBRT_MIP_U8)) {
        u32 x0 = (u32)is & lv->mask_x;
        u32 x1 = (u32)(is + 1) & lv->mask_x;
        u32 y0 = (u32)it & lv->mask_y;
        u32 y1 = (u32)(it + 1) & lv->mask_y;
        const usize w = (usize)lv->width;
        const Float *lut = mm->u8_lut;
        const i32 nc = mm->n_channels;
        if (PBRT_LIKELY(nc == 3)) {
            const u8 *r0 = lv->data_u8 + (usize)y0 * w * 3u;
            const u8 *r1 = lv->data_u8 + (usize)y1 * w * 3u;
            const u8 *p00 = r0 + (usize)x0 * 3u;
            const u8 *p10 = r0 + (usize)x1 * 3u;
            const u8 *p01 = r1 + (usize)x0 * 3u;
            const u8 *p11 = r1 + (usize)x1 * 3u;
            out[0] = bilerp4_fma(w00, w10, w01, w11, lut[p00[0]], lut[p10[0]], lut[p01[0]], lut[p11[0]]);
            out[1] = bilerp4_fma(w00, w10, w01, w11, lut[p00[1]], lut[p10[1]], lut[p01[1]], lut[p11[1]]);
            out[2] = bilerp4_fma(w00, w10, w01, w11, lut[p00[2]], lut[p10[2]], lut[p01[2]], lut[p11[2]]);
            out[3] = PBRT_F(1.0);
            return;
        }
        if (nc == 4) {
            const u8 *r0 = lv->data_u8 + (usize)y0 * w * 4u;
            const u8 *r1 = lv->data_u8 + (usize)y1 * w * 4u;
            const u8 *p00 = r0 + (usize)x0 * 4u;
            const u8 *p10 = r0 + (usize)x1 * 4u;
            const u8 *p01 = r1 + (usize)x0 * 4u;
            const u8 *p11 = r1 + (usize)x1 * 4u;
            out[0] = bilerp4_fma(w00, w10, w01, w11, lut[p00[0]], lut[p10[0]], lut[p01[0]], lut[p11[0]]);
            out[1] = bilerp4_fma(w00, w10, w01, w11, lut[p00[1]], lut[p10[1]], lut[p01[1]], lut[p11[1]]);
            out[2] = bilerp4_fma(w00, w10, w01, w11, lut[p00[2]], lut[p10[2]], lut[p01[2]], lut[p11[2]]);
            out[3] = (mm->alpha_ch == 3)
                         ? (bilerp4_fma(w00, w10, w01, w11, (Float)p00[3], (Float)p10[3], (Float)p01[3], (Float)p11[3]) * (PBRT_F(1.0) / PBRT_F(255.0)))
                         : bilerp4_fma(w00, w10, w01, w11, lut[p00[3]], lut[p10[3]], lut[p01[3]], lut[p11[3]]);
            return;
        }
        if (nc == 1) {
            const u8 *r0 = lv->data_u8 + (usize)y0 * w;
            const u8 *r1 = lv->data_u8 + (usize)y1 * w;
            Float v = bilerp_reference(w00, w10, w01, w11, lut[r0[x0]], lut[r0[x1]], lut[r1[x0]], lut[r1[x1]]);
            out[0] = out[1] = out[2] = v;
            out[3] = PBRT_F(1.0);
            return;
        }
    }

    Float t00[4], t10[4], t01[4], t11[4];
    mipmap_fetch_texel(mm, level, is,     it,     t00);
    mipmap_fetch_texel(mm, level, is + 1, it,     t10);
    mipmap_fetch_texel(mm, level, is,     it + 1, t01);
    mipmap_fetch_texel(mm, level, is + 1, it + 1, t11);

    for (i32 c = 0; c < 4; ++c)
        out[c] = mm->storage == PBRT_MIP_U8 && mm->n_channels == 1 && c != 3
                     ? bilerp_reference(w00, w10, w01, w11, t00[c], t10[c], t01[c], t11[c])
                     : bilerp4_fma(w00, w10, w01, w11, t00[c], t10[c], t01[c], t11[c]);
}

static i32 round_texel_index(Float x) {
    if (!cf_isfinite(x)) return 0;
    Float r = (x >= PBRT_F(0.0)) ? cf_floor(x + PBRT_F(0.5)) : cf_ceil(x - PBRT_F(0.5));
    if (r >= (Float)INT32_MAX) return INT32_MAX;
    if (r <= (Float)INT32_MIN) return INT32_MIN;
    return (i32)r;
}

static void mipmap_point_level(const PbrtMIPMap *mm, i32 ch, i32 level, Vec2f st, Float out[4]) {
    const PbrtMIPLevel *lv = &mm->levels[level];
    i32 is = round_texel_index(st.x * (Float)lv->width - PBRT_F(0.5));
    i32 it = round_texel_index(st.y * (Float)lv->height - PBRT_F(0.5));
    mipmap_fetch_filtered(mm, ch, level, is, it, out);
}

static void mipmap_ewa_level(const PbrtMIPMap *mm, i32 ch, i32 level, Vec2f st, Vec2f dst0, Vec2f dst1,
                             Float out[4]) {
    /* Keep v4's Float rounding between terms: contracting the quadratic
     * changes the selected weight for oblique footprints. */
#pragma STDC FP_CONTRACT OFF
    if (level >= mm->n_levels) {
        mipmap_fetch_filtered(mm, ch, mm->n_levels - 1, 0, 0, out);
        return;
    }
    const PbrtMIPLevel *lv = &mm->levels[level];
    Float s = st.x * (Float)lv->width - PBRT_F(0.5);
    Float t = st.y * (Float)lv->height - PBRT_F(0.5);
    Float d0x = dst0.x * (Float)lv->width;
    Float d0y = dst0.y * (Float)lv->height;
    Float d1x = dst1.x * (Float)lv->width;
    Float d1y = dst1.y * (Float)lv->height;

    Float A = d0y * d0y + d1y * d1y + PBRT_F(1.0);
    Float B = -PBRT_F(2.0) * (d0x * d0y + d1x * d1y);
    Float C = d0x * d0x + d1x * d1x + PBRT_F(1.0);
    Float det = A * C - B * B * PBRT_F(0.25);
    if (det <= PBRT_F(0.0) || !cf_isfinite(det)) {
        mipmap_bilerp_level(mm, ch, level, st, false, out);
        return;
    }
    Float inv_f = PBRT_F(1.0) / det;
    A *= inv_f;
    B *= inv_f;
    C *= inv_f;

    Float d = -B * B + PBRT_F(4.0) * A * C;
    if (!(d > PBRT_F(0.0)) || !cf_isfinite(d)) {
        mipmap_bilerp_level(mm, ch, level, st, false, out);
        return;
    }
    Float inv_d = PBRT_F(1.0) / d;
    Float u_sqrt = PBRT_F(2.0) * inv_d * cf_safe_sqrt(d * C);
    Float v_sqrt = PBRT_F(2.0) * inv_d * cf_safe_sqrt(A * d);
    i32 s0 = (i32)cf_ceil(s - u_sqrt);
    i32 s1 = (i32)cf_floor(s + u_sqrt);
    i32 t0 = (i32)cf_ceil(t - v_sqrt);
    i32 t1 = (i32)cf_floor(t + v_sqrt);

    Float sum[4] = { PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0), PBRT_F(0.0) };
    Float sum_wts = PBRT_F(0.0);
    if (PBRT_LIKELY(lv->is_pow2 && mm->wrap_x == PBRT_WRAP_REPEAT && mm->wrap_y == PBRT_WRAP_REPEAT &&
                    mm->storage == PBRT_MIP_U8 && mm->n_channels == 3)) {
        const u32 mx = lv->mask_x, my = lv->mask_y;
        const usize w3 = (usize)lv->width * 3u;
        const Float *lut = mm->u8_lut;
        Float s0_c = PBRT_F(0.0), s1_c = PBRT_F(0.0), s2_c = PBRT_F(0.0);
        for (i32 it = t0; it <= t1; ++it) {
            Float tt = (Float)it - t;
            const u8 *row = lv->data_u8 + (usize)((u32)it & my) * w3;
            for (i32 is = s0; is <= s1; ++is) {
                Float ss = (Float)is - s;
                Float r2 = A * (ss * ss) + B * ss * tt + C * (tt * tt);
                if (r2 < PBRT_F(1.0)) {
                    i32 idx = i32_clamp((i32)(r2 * (Float)MIP_EWA_LUT_SIZE), 0, MIP_EWA_LUT_SIZE - 1);
                    Float wt = g_ewa_lut[idx];
                    const u8 *p = row + (usize)((u32)is & mx) * 3u;
                    if (ch >= 0) {
                        s0_c += wt * lut[p[ch]];
                    } else {
                        s0_c += wt * lut[p[0]];
                        s1_c += wt * lut[p[1]];
                        s2_c += wt * lut[p[2]];
                    }
                    sum_wts += wt;
                }
            }
        }
        if (sum_wts > PBRT_F(0.0)) {
            out[0] = s0_c / sum_wts;
            out[1] = s1_c / sum_wts;
            out[2] = s2_c / sum_wts;
            out[3] = PBRT_F(1.0);
        } else {
            mipmap_bilerp_level(mm, ch, level, st, false, out);
        }
        return;
    }

    for (i32 it = t0; it <= t1; ++it) {
        Float tt = (Float)it - t;
        for (i32 is = s0; is <= s1; ++is) {
            Float ss = (Float)is - s;
            Float r2 = A * (ss * ss) + B * ss * tt + C * (tt * tt);
            if (r2 < PBRT_F(1.0)) {
                i32 idx = i32_clamp((i32)(r2 * (Float)MIP_EWA_LUT_SIZE), 0, MIP_EWA_LUT_SIZE - 1);
                Float wt = g_ewa_lut[idx];
                if (ch >= 0) {
                    sum[0] += wt * mipmap_fetch_one(mm, lv, is, it, ch, false);
                } else {
                    Float tex[4];
                    mipmap_fetch_texel(mm, level, is, it, tex);
                    for (i32 c = 0; c < 4; ++c) sum[c] += wt * tex[c];
                }
                sum_wts += wt;
            }
        }
    }
    if (sum_wts > PBRT_F(0.0)) {
        for (i32 c = 0; c < 4; ++c) out[c] = sum[c] / sum_wts;
    } else {
        mipmap_bilerp_level(mm, ch, level, st, false, out);
    }
}

static void mipmap_lookup_raw(const PbrtMIPMap *mm, i32 ch, Vec2f st, Vec2f dst0, Vec2f dst1, bool scalar_texture, Float out[4]) {
    if (!mm || !mm->levels || mm->n_levels <= 0) {
        out[0] = out[1] = out[2] = PBRT_F(0.0);
        out[3] = PBRT_F(1.0);
        return;
    }

    if (mm->filter_mode != PBRT_FILTER_EWA) {
        /* Exact pbrt-v4 MIPMap::Filter non-EWA level selection (factor of 2 * max derivative) */
        Float width = PBRT_F(2.0) * cf_max(cf_max(cf_fabs(dst0.x), cf_fabs(dst0.y)),
                                   cf_max(cf_fabs(dst1.x), cf_fabs(dst1.y)));
        Float level = mip_level(mm->n_levels, cf_max(width, PBRT_F(1e-8)));
        if (level >= (Float)(mm->n_levels - 1)) {
            mipmap_fetch_filtered(mm, ch, mm->n_levels - 1, 0, 0, out);
            return;
        }
        i32 i_level = i32_max(0, (i32)cf_floor(level));
        if (mm->filter_mode == PBRT_FILTER_POINT) {
            mipmap_point_level(mm, ch, i_level, st, out);
        } else if (mm->filter_mode == PBRT_FILTER_BILINEAR) {
            mipmap_bilerp_level(mm, ch, i_level, st, scalar_texture, out);
        } else {
            /* PBRT_FILTER_TRILINEAR */
            if (!(level > PBRT_F(0.0))) {
                mipmap_bilerp_level(mm, ch, 0, st, scalar_texture, out);
            } else {
                Float delta = level - (Float)i_level;
                Float a[4], b[4];
                mipmap_bilerp_level(mm, ch, i_level, st, scalar_texture, a);
                mipmap_bilerp_level(mm, ch, i_level + 1, st, scalar_texture, b);
                for (i32 c = 0; c < (ch >= 0 ? 1 : 4); ++c) out[c] = cf_lerp(delta, a[c], b[c]);
            }
        }
        return;
    }

    /* PBRT_FILTER_EWA */
    if (v2_len_sq(dst0) < v2_len_sq(dst1)) {
        Vec2f tmp = dst0;
        dst0 = dst1;
        dst1 = tmp;
    }
    Float major_len = v2_len(dst0);
    Float minor_len = v2_len(dst1);
    if (minor_len * mm->max_anisotropy < major_len && minor_len > PBRT_F(0.0)) {
        Float scale = major_len / (minor_len * mm->max_anisotropy);
        dst1 = v2_scale(dst1, scale);
        minor_len *= scale;
    }
    if (minor_len == PBRT_F(0.0)) {
        mipmap_bilerp_level(mm, ch, 0, st, scalar_texture, out);
        return;
    }
    Float lod = cf_max(PBRT_F(0.0), mip_level(mm->n_levels, minor_len));
    i32 i_lod = (i32)cf_floor(lod);
    if (i_lod >= mm->n_levels) {
        mipmap_fetch_filtered(mm, ch, mm->n_levels - 1, 0, 0, out);
        return;
    }
    Float delta = lod - (Float)i_lod;
    Float a[4], b[4];
    mipmap_ewa_level(mm, ch, i_lod, st, dst0, dst1, a);
    mipmap_ewa_level(mm, ch, i_lod + 1, st, dst0, dst1, b);
    for (i32 c = 0; c < (ch >= 0 ? 1 : 4); ++c) out[c] = cf_lerp(delta, a[c], b[c]);
}

PBRT_INLINE Float apply_scale_invert(Float v, Float scale, bool invert) {
    v *= scale;
    return invert ? cf_max(PBRT_F(0.0), PBRT_F(1.0) - v) : v;
}

void pbrt_mipmap_lookup_rgba(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, Float out[4]) {
    mipmap_lookup_raw(mm, -1, st, dst0, dst1, false, out);
    if (!mm) return;
    if (mm->n_channels == 1) {
        Float v = apply_scale_invert(out[0], mm->scale, mm->invert);
        out[0] = out[1] = out[2] = v;
        out[3] = PBRT_F(1.0);
    } else if (mm->n_channels == 2) {
        Float v = apply_scale_invert(out[0], mm->scale, mm->invert);
        Float a = out[1];
        out[0] = out[1] = out[2] = v;
        out[3] = a;
    } else {
        for (i32 c = 0; c < 3; ++c)
            out[c] = apply_scale_invert(out[c], mm->scale, mm->invert);
        /* Preserve linear alpha in out[3] (1.0 for 3-ch) */
    }
}

Vec3f pbrt_mipmap_lookup_rgb(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1) {
    Float rgba[4];
    pbrt_mipmap_lookup_rgba(mm, st, dst0, dst1, rgba);
    return vec3(rgba[0], rgba[1], rgba[2]);
}

Float pbrt_mipmap_lookup_float(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1) {
    if (!mm) return PBRT_F(0.0);
    if (mm->n_channels != 3)
        return pbrt_mipmap_lookup_channel(mm, st, dst0, dst1, PBRT_TEX_CH_AUTO);
    Float rgba[4];
    pbrt_mipmap_lookup_rgba(mm, st, dst0, dst1, rgba);
    return (rgba[0] + rgba[1] + rgba[2]) * (PBRT_F(1.0) / PBRT_F(3.0));
}

Float pbrt_mipmap_lookup_channel(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, i32 ch) {
    if (!mm) return PBRT_F(0.0);
    i32 nc = mm->n_channels;
    Float tex[4];
    if ((ch == PBRT_TEX_CH_AUTO && nc == 3) || (ch == PBRT_TEX_CH_Y && nc >= 3)) {
        mipmap_lookup_raw(mm, -1, st, dst0, dst1, false, tex);
        Float v = ch == PBRT_TEX_CH_Y ? PBRT_F(0.212671) * tex[0] + PBRT_F(0.715160) * tex[1] + PBRT_F(0.072169) * tex[2]
                                    : (tex[0] + tex[1] + tex[2]) * (PBRT_F(1.0) / PBRT_F(3.0));
        return apply_scale_invert(v, mm->scale, mm->invert);
    }
    bool alpha = ch == PBRT_TEX_CH_A && nc > 1;
    if (alpha && nc == 3) return PBRT_F(1.0);
    if (ch < PBRT_TEX_CH_AUTO || ch > PBRT_TEX_CH_Y) return PBRT_F(0.0);
    if (alpha) ch = nc - 1;
    else if (ch == PBRT_TEX_CH_AUTO) ch = nc == 4 ? 3 : 0;
    else if (ch >= nc) ch = 0;
    mipmap_lookup_raw(mm, ch, st, dst0, dst1, false, tex);
    return alpha ? tex[0] : apply_scale_invert(tex[0], mm->scale, mm->invert);
}

Float pbrt_mipmap_lookup_alpha(const PbrtMIPMap *mm, Vec2f st) {
    if (!mm || !mm->levels || mm->n_levels <= 0) return PBRT_F(1.0);
    Float raw[4];
    i32 nc = mm->n_channels;
    mipmap_bilerp_level(mm, nc == 3 ? -1 : nc - 1, 0, st, false, raw);
    if (nc == 4 || nc == 2) return raw[0];
    Float v = nc == 1 ? raw[0] : (raw[0] + raw[1] + raw[2]) * (PBRT_F(1.0) / PBRT_F(3.0));
    return apply_scale_invert(v, mm->scale, mm->invert);
}

/* CRITICAL parity fix: direct level-0 Bilerp lookup (NEVER MIP-blurred) for normal maps! */
Vec3f pbrt_mipmap_lookup_normal(const PbrtMIPMap *mm, Vec2f st) {
    if (!mm || !mm->levels || mm->n_levels <= 0) return vec3(PBRT_F(0.5), PBRT_F(0.5), PBRT_F(1.0));
    /* NormalMap uses Image::BilerpChannel, not a fused MIP filter. */
    const PbrtMIPLevel *lv = &mm->levels[0];
    Float x = st.x * (Float)lv->width - PBRT_F(0.5);
    Float y = st.y * (Float)lv->height - PBRT_F(0.5);
    i32 ix = (i32)cf_floor(x), iy = (i32)cf_floor(y);
    Float dx = x - (Float)ix, dy = y - (Float)iy;
    Float sx = PBRT_F(1.0) - dx, sy = PBRT_F(1.0) - dy;
    Float a[4], b[4], c[4], d[4], rgb[3];
    mipmap_fetch_texel(mm, 0, ix, iy, a);
    mipmap_fetch_texel(mm, 0, ix + 1, iy, b);
    mipmap_fetch_texel(mm, 0, ix, iy + 1, c);
    mipmap_fetch_texel(mm, 0, ix + 1, iy + 1, d);
    for (i32 i = 0; i < 3; ++i)
        rgb[i] = sx * sy * a[i] + dx * sy * b[i] + sx * dy * c[i] + dx * dy * d[i];
    return vec3(rgb[0], rgb[1], rgb[2]);
}

/* ============================================================================
 * 4. Texture Coordinate Mappings (2D & 3D)
 * ============================================================================ */

PbrtTexMapping2D pbrt_map2d_uv(Float su, Float sv, Float du, Float dv) {
    return (PbrtTexMapping2D){
        .kind = PBRT_MAP2D_UV,
        .su = su, .sv = sv, .du = du, .dv = dv,
        .texture_from_render = xf_identity()
    };
}

PbrtTexMapping2D pbrt_map2d_spherical(Transform texture_from_render) {
    return (PbrtTexMapping2D){
        .kind = PBRT_MAP2D_SPHERICAL,
        .texture_from_render = texture_from_render
    };
}

PbrtTexMapping2D pbrt_map2d_cylindrical(Transform texture_from_render) {
    return (PbrtTexMapping2D){
        .kind = PBRT_MAP2D_CYLINDRICAL,
        .texture_from_render = texture_from_render
    };
}

PbrtTexMapping2D pbrt_map2d_planar(Vec3f vs, Vec3f vt, Float ds, Float dt) {
    return (PbrtTexMapping2D){
        .kind = PBRT_MAP2D_PLANAR,
        .texture_from_render = xf_identity(),
        .vs = vs, .vt = vt, .ds = ds, .dt = dt
    };
}

PbrtTexMapping3D pbrt_map3d_identity(void) {
    return (PbrtTexMapping3D){ .is_identity = true, .texture_from_render = xf_identity() };
}

PbrtTexMapping3D pbrt_map3d_transform(Transform texture_from_render) {
    return (PbrtTexMapping3D){ .is_identity = false, .texture_from_render = texture_from_render };
}

void pbrt_map2d_eval(const PbrtTexMapping2D *m, const PbrtTexEvalCtx *ctx,
                     Vec2f *st, Vec2f *dstdx, Vec2f *dstdy) {
    if (m->kind == PBRT_MAP2D_UV) {
        *st = vec2(m->su * ctx->uv.x + m->du, m->sv * ctx->uv.y + m->dv);
        *dstdx = vec2(m->su * ctx->dudx, m->sv * ctx->dvdx);
        *dstdy = vec2(m->su * ctx->dudy, m->sv * ctx->dvdy);
        return;
    }

    Vec3f p = xf_point(&m->texture_from_render, ctx->p);
    Vec3f dx = xf_vec(&m->texture_from_render, ctx->dpdx);
    Vec3f dy = xf_vec(&m->texture_from_render, ctx->dpdy);
    Vec3f ds, dt;
    if (m->kind == PBRT_MAP2D_PLANAR) {
        ds = m->vs;
        dt = m->vt;
        *st = vec2(m->ds + v3_dot(p, ds), m->dt + v3_dot(p, dt));
    } else {
        /* Differentiate the angle in texture space, including across its seam.
         * The azimuth is undefined on the axis, where its derivative is zeroed. */
        Float r2 = p.x * p.x + p.y * p.y;
        Float denom = 2 * PBRT_PI * r2;
        ds = r2 > 0 ? vec3(-p.y / denom, p.x / denom, 0) : vec3(0, 0, 0);
        if (m->kind == PBRT_MAP2D_CYLINDRICAL) {
            *st = vec2((PBRT_PI + cf_atan2(p.y, p.x)) * PBRT_INV_2PI, p.z);
            dt = vec3(0, 0, 1);
        } else {
            /* v4 orders coordinates as theta/phi and gradients as azimuth/elevation. */
            Vec3f v = v3_norm(p);
            *st = vec2(pbrt_spherical_theta(v) * PBRT_INV_PI,
                       pbrt_spherical_phi(v) * PBRT_INV_2PI);
            dt = vec3(0, 0, 0);
            if (r2 > 0) {
                Float r = cf_sqrt(r2);
                Float scale = PBRT_F(1.0) / (PBRT_PI * (r2 + p.z * p.z));
                dt = v3_scale(vec3(p.x * p.z / r, p.y * p.z / r, -r), scale);
            }
        }
    }
    *dstdx = vec2(v3_dot(ds, dx), v3_dot(dt, dx));
    *dstdy = vec2(v3_dot(ds, dy), v3_dot(dt, dy));
}

void pbrt_map3d_eval(const PbrtTexMapping3D *m, const PbrtTexEvalCtx *ctx,
                     Vec3f *p, Vec3f *dpdx, Vec3f *dpdy) {
    if (m->is_identity) {
        *p = ctx->p;
        *dpdx = ctx->dpdx;
        *dpdy = ctx->dpdy;
    } else {
        *p = xf_point(&m->texture_from_render, ctx->p);
        *dpdx = xf_vec(&m->texture_from_render, ctx->dpdx);
        *dpdy = xf_vec(&m->texture_from_render, ctx->dpdy);
    }
}

/* ============================================================================
 * 5. Unified PbrtTextureStore Management & Constructors
 * ============================================================================ */

void pbrt_tex_store_init(PbrtTextureStore *store) {
    memset(store, 0, sizeof(*store));
}

void pbrt_tex_store_destroy(PbrtTextureStore *store) {
    if (!store) return;
    for (i32 i = 0; i < store->n_spec; ++i) {
        if (store->spec_texs[i].kind == PBRT_TEX_CONSTANT)
            pbrt_spectrum_destroy(&store->spec_texs[i].constant);
    }
    for (i32 i = 0; i < store->n_mipmaps; ++i)
        pbrt_mipmap_destroy(&store->mipmaps[i]);
    for (i32 i = 0; i < store->n_ptexs; ++i)
        if (store->ptexs[i]) c_ptex_close(store->ptexs[i]);

    sys_free(store->float_texs);
    sys_free(store->spec_texs);
    sys_free(store->mipmaps);
    sys_free(store->ptexs);
    memset(store, 0, sizeof(*store));
}

static i32 push_float_tex(PbrtTextureStore *s, PbrtFloatTex tex) {
    if (s->n_float == s->cap_float) {
        i32 ncap = s->cap_float ? s->cap_float * 2 : 32;
        PbrtFloatTex *nb = (PbrtFloatTex *)sys_realloc(s->float_texs, (usize)ncap * sizeof(*nb));
        if (!nb) return -1;
        s->float_texs = nb;
        s->cap_float = ncap;
    }
    i32 id = s->n_float++;
    s->float_texs[id] = tex;
    return id;
}

static i32 push_spec_tex(PbrtTextureStore *s, PbrtSpecTex tex) {
    if (s->n_spec == s->cap_spec) {
        i32 ncap = s->cap_spec ? s->cap_spec * 2 : 32;
        PbrtSpecTex *nb = (PbrtSpecTex *)sys_realloc(s->spec_texs, (usize)ncap * sizeof(*nb));
        if (!nb) return -1;
        s->spec_texs = nb;
        s->cap_spec = ncap;
    }
    i32 id = s->n_spec++;
    s->spec_texs[id] = tex;
    return id;
}

i32 pbrt_tex_store_add_mipmap(PbrtTextureStore *store, PbrtMIPMap mm) {
    if (store->n_mipmaps == store->cap_mipmaps) {
        i32 ncap = store->cap_mipmaps ? store->cap_mipmaps * 2 : 16;
        PbrtMIPMap *nb = (PbrtMIPMap *)sys_realloc(store->mipmaps, (usize)ncap * sizeof(*nb));
        if (!nb) return -1;
        store->mipmaps = nb;
        store->cap_mipmaps = ncap;
    }
    i32 id = store->n_mipmaps++;
    store->mipmaps[id] = mm;
    return id;
}

i32 pbrt_tex_store_load_mipmap(PbrtTextureStore *store, const char *path, PbrtMIPMapOptions opt) {
    PbrtMIPMap mm;
    if (!pbrt_mipmap_init_from_file(&mm, path, opt)) return -1;
    i32 id = pbrt_tex_store_add_mipmap(store, mm);
    if (id < 0) pbrt_mipmap_destroy(&mm);
    return id;
}

i32 pbrt_tex_store_load_ptex(PbrtTextureStore *store, const char *path) {
    CPtexTexture *ptx = c_ptex_open(path);
    if (!ptx) return -1;
    if (store->n_ptexs == store->cap_ptexs) {
        i32 ncap = store->cap_ptexs ? store->cap_ptexs * 2 : 8;
        CPtexTexture **nb =
            (CPtexTexture **)sys_realloc(store->ptexs, (usize)ncap * sizeof(*nb));
        if (!nb) {
            c_ptex_close(ptx);
            return -1;
        }
        store->ptexs = nb;
        store->cap_ptexs = ncap;
    }
    i32 id = store->n_ptexs++;
    store->ptexs[id] = ptx;
    return id;
}

const PbrtMIPMap *pbrt_tex_store_get_mipmap(const PbrtTextureStore *store, i32 mipmap_id) {
    if (!store || mipmap_id < 0 || mipmap_id >= store->n_mipmaps) return nullptr;
    return &store->mipmaps[mipmap_id];
}

/* Float texture constructors */
i32 pbrt_tex_add_float_constant(PbrtTextureStore *s, Float val) {
    PbrtFloatTex t = { .kind = PBRT_TEX_CONSTANT, .constant = val };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_scale(PbrtTextureStore *s, i32 tex_a, i32 tex_b) {
    PbrtFloatTex t = { .kind = PBRT_TEX_SCALE, .scale = { tex_a, tex_b } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_mix(PbrtTextureStore *s, i32 tex1, i32 tex2, i32 amount_id) {
    PbrtFloatTex t = { .kind = PBRT_TEX_MIX, .mix = { tex1, tex2, amount_id } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_directionmix(PbrtTextureStore *s, i32 tex1, i32 tex2, Vec3f dir) {
    PbrtFloatTex t = { .kind = PBRT_TEX_DIRECTION_MIX, .dir_mix = { tex1, tex2, v3_norm(dir) } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_bilerp(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                              Float v00, Float v01, Float v10, Float v11) {
    PbrtFloatTex t = { .kind = PBRT_TEX_BILERP, .bilerp = { map2d, v00, v01, v10, v11 } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_checkerboard2d(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                                      i32 tex1, i32 tex2, PbrtCheckerAA aa) {
    PbrtFloatTex t = { .kind = PBRT_TEX_CHECKERBOARD };
    t.checker.is_3d = false;
    t.checker.aa = aa;
    t.checker.map2d = map2d;
    t.checker.tex1 = tex1;
    t.checker.tex2 = tex2;
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_checkerboard3d(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                                      i32 tex1, i32 tex2) {
    PbrtFloatTex t = { .kind = PBRT_TEX_CHECKERBOARD };
    t.checker.is_3d = true;
    t.checker.aa = PBRT_CHECKER_AA_CLOSED_FORM;
    t.checker.map3d = map3d;
    t.checker.tex1 = tex1;
    t.checker.tex2 = tex2;
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_dots(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                            i32 inside_id, i32 outside_id) {
    PbrtFloatTex t = { .kind = PBRT_TEX_DOTS, .dots = { map2d, inside_id, outside_id } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_fbm(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, Float omega) {
    PbrtFloatTex t = { .kind = PBRT_TEX_FBM, .noise = { map3d, octaves, omega } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_wrinkled(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, Float omega) {
    PbrtFloatTex t = { .kind = PBRT_TEX_WRINKLED, .noise = { map3d, octaves, omega } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_windy(PbrtTextureStore *s, PbrtTexMapping3D map3d) {
    PbrtFloatTex t = { .kind = PBRT_TEX_WINDY, .windy = { map3d } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_marble(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                              i32 octaves, Float omega, Float scale, Float variation) {
    PbrtFloatTex t = {
        .kind = PBRT_TEX_MARBLE,
        .marble = { map3d, octaves, omega, scale, variation }
    };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_imagemap(PbrtTextureStore *s, PbrtTexMapping2D map2d, i32 mipmap_id,
                                PbrtTexChannel channel, Float scale, bool invert) {
    PbrtFloatTex t = {
        .kind = PBRT_TEX_IMAGEMAP,
        .imagemap = { map2d, mipmap_id, channel, scale, invert }
    };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_ptex(PbrtTextureStore *s, i32 ptex_id, Float scale) {
    PbrtFloatTex t = { .kind = PBRT_TEX_PTEX, .ptex = { ptex_id, scale } };
    return push_float_tex(s, t);
}

/* Spectrum texture constructors */
i32 pbrt_tex_add_spec_constant(PbrtTextureStore *s, PbrtSpectrum spec) {
    PbrtSpecTex t = { .kind = PBRT_TEX_CONSTANT, .constant = spec };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_scale(PbrtTextureStore *s, i32 scale_float_id, i32 spec_tex_id) {
    // SpectrumScaledTexture::Create folds a constant into a copy of the
    // image. Scaling filtered RGB must precede nonlinear spectral conversion.
    if (scale_float_id >= 0 && scale_float_id < s->n_float &&
        spec_tex_id >= 0 && spec_tex_id < s->n_spec &&
        s->float_texs[scale_float_id].kind == PBRT_TEX_CONSTANT &&
        s->spec_texs[spec_tex_id].kind == PBRT_TEX_IMAGEMAP) {
        PbrtSpecTex image = s->spec_texs[spec_tex_id];
        image.imagemap.scale *= s->float_texs[scale_float_id].constant;
        return push_spec_tex(s, image);
    }
    PbrtSpecTex t = { .kind = PBRT_TEX_SCALE, .scale = { scale_float_id, spec_tex_id } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_mix(PbrtTextureStore *s, i32 tex1, i32 tex2, i32 amount_float_id) {
    PbrtSpecTex t = { .kind = PBRT_TEX_MIX, .mix = { tex1, tex2, amount_float_id } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_directionmix(PbrtTextureStore *s, i32 tex1, i32 tex2, Vec3f dir) {
    PbrtSpecTex t = { .kind = PBRT_TEX_DIRECTION_MIX, .dir_mix = { tex1, tex2, v3_norm(dir) } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_bilerp(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                             i32 t00, i32 t01, i32 t10, i32 t11) {
    PbrtSpecTex t = { .kind = PBRT_TEX_BILERP, .bilerp = { map2d, t00, t01, t10, t11 } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_checkerboard2d(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                                     i32 tex1, i32 tex2, PbrtCheckerAA aa) {
    PbrtSpecTex t = { .kind = PBRT_TEX_CHECKERBOARD };
    t.checker.is_3d = false;
    t.checker.aa = aa;
    t.checker.map2d = map2d;
    t.checker.tex1 = tex1;
    t.checker.tex2 = tex2;
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_checkerboard3d(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                                     i32 tex1, i32 tex2) {
    PbrtSpecTex t = { .kind = PBRT_TEX_CHECKERBOARD };
    t.checker.is_3d = true;
    t.checker.aa = PBRT_CHECKER_AA_CLOSED_FORM;
    t.checker.map3d = map3d;
    t.checker.tex1 = tex1;
    t.checker.tex2 = tex2;
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_dots(PbrtTextureStore *s, PbrtTexMapping2D map2d,
                           i32 inside_id, i32 outside_id) {
    PbrtSpecTex t = { .kind = PBRT_TEX_DOTS, .dots = { map2d, inside_id, outside_id } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_fbm(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, Float omega) {
    PbrtSpecTex t = { .kind = PBRT_TEX_FBM, .noise = { map3d, octaves, omega } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_wrinkled(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, Float omega) {
    PbrtSpecTex t = { .kind = PBRT_TEX_WRINKLED, .noise = { map3d, octaves, omega } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_windy(PbrtTextureStore *s, PbrtTexMapping3D map3d) {
    PbrtSpecTex t = { .kind = PBRT_TEX_WINDY, .windy = { map3d } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_marble(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                             i32 octaves, Float omega, Float scale, Float variation) {
    PbrtSpecTex t = {
        .kind = PBRT_TEX_MARBLE,
        .marble = { map3d, octaves, omega, scale, variation }
    };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_imagemap(PbrtTextureStore *s, PbrtTexMapping2D map2d, i32 mipmap_id,
                               PbrtRGBSpecType spec_type, Float scale, bool invert) {
    PbrtSpecTex t = {
        .kind = PBRT_TEX_IMAGEMAP,
        .imagemap = { map2d, mipmap_id, spec_type, scale, invert }
    };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_ptex(PbrtTextureStore *s, i32 ptex_id, PbrtRGBSpecType spec_type,
                           PbrtColorSpaceId cs_id, Float scale) {
    PbrtSpecTex t = {
        .kind = PBRT_TEX_PTEX,
        .ptex = { ptex_id, spec_type, cs_id, scale }
    };
    return push_spec_tex(s, t);
}

/* ============================================================================
 * 6. Procedural Helpers & Texture Evaluation
 * ============================================================================ */

/* Exact pbrt-v4 closed-form triangle-filtered checkerboard weight in [0, 1] */
static i32 safe_floor_parity(Float x) {
    Float m = cf_fmod(cf_floor(x), PBRT_F(2.0));
    if (m < PBRT_F(0.0)) m += PBRT_F(2.0);
    return (m >= PBRT_F(0.5)) ? 1 : 0;
}

static Float checker_d(Float x) {
    Float y = x * PBRT_F(0.5) - cf_floor(x * PBRT_F(0.5)) - PBRT_F(0.5);
    return x * PBRT_F(0.5) + y * (PBRT_F(1.0) - PBRT_F(2.0) * cf_fabs(y));
}

static Float checker_bf(Float x, Float r) {
    if (r <= PBRT_F(0.0) || !cf_isfinite(r) || cf_floor(x - r) == cf_floor(x + r))
        return (Float)(1 - 2 * safe_floor_parity(x));
    return (checker_d(x + r) - PBRT_F(2.0) * checker_d(x) + checker_d(x - r)) / (r * r);
}

static Float eval_checker_weight(bool is_3d, PbrtCheckerAA aa, const PbrtTexMapping2D *map2d,
                               const PbrtTexMapping3D *map3d, const PbrtTexEvalCtx *ctx) {
    if (!is_3d) {
        Vec2f st, dstdx, dstdy;
        pbrt_map2d_eval(map2d, ctx, &st, &dstdx, &dstdy);
        if (aa == PBRT_CHECKER_AA_NONE) {
            return (Float)((safe_floor_parity(st.x) + safe_floor_parity(st.y)) & 1);
        }
        Float ds = PBRT_F(1.5) * cf_max(cf_fabs(dstdx.x), cf_fabs(dstdy.x));
        Float dt = PBRT_F(1.5) * cf_max(cf_fabs(dstdx.y), cf_fabs(dstdy.y));
        return PBRT_F(0.5) - PBRT_F(0.5) * checker_bf(st.x, ds) * checker_bf(st.y, dt);
    } else {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(map3d, ctx, &p, &dpdx, &dpdy);
        Float dx = PBRT_F(1.5) * cf_max(cf_fabs(dpdx.x), cf_fabs(dpdy.x));
        Float dy = PBRT_F(1.5) * cf_max(cf_fabs(dpdx.y), cf_fabs(dpdy.y));
        Float dz = PBRT_F(1.5) * cf_max(cf_fabs(dpdx.z), cf_fabs(dpdy.z));
        return PBRT_F(0.5) - PBRT_F(0.5) * checker_bf(p.x, dx) *
                             checker_bf(p.y, dy) *
                             checker_bf(p.z, dz);
    }
}

static bool inside_polka_dot(Vec2f st) {
    Float s_cell = cf_floor(st.x + PBRT_F(0.5));
    Float t_cell = cf_floor(st.y + PBRT_F(0.5));
    if (pbrt_noise3(vec3(s_cell + PBRT_F(0.5), t_cell + PBRT_F(0.5), PBRT_F(0.5))) > PBRT_F(0.0)) {
        constexpr Float radius = PBRT_F(0.35);
        constexpr Float max_shift = PBRT_F(0.5) - radius;
        Float s_center = s_cell + max_shift * pbrt_noise3(vec3(s_cell + PBRT_F(1.5), t_cell + PBRT_F(2.8), PBRT_F(0.5)));
        Float t_center = t_cell + max_shift * pbrt_noise3(vec3(s_cell + PBRT_F(4.5), t_cell + PBRT_F(9.8), PBRT_F(0.5)));
        Vec2f d = vec2(st.x - s_center, st.y - t_center);
        if (v2_len_sq(d) < radius * radius) return true;
    }
    return false;
}

static Vec3f eval_marble_rgb(const PbrtTexMapping3D *map3d, i32 octaves, Float omega,
                             Float scale, Float variation, const PbrtTexEvalCtx *ctx) {
    static const Vec3f colors[9] = {
        { PBRT_F(0.58), PBRT_F(0.58), PBRT_F(0.60) }, { PBRT_F(0.58), PBRT_F(0.58), PBRT_F(0.60) }, { PBRT_F(0.58), PBRT_F(0.58), PBRT_F(0.60) },
        { PBRT_F(0.50), PBRT_F(0.50), PBRT_F(0.50) }, { PBRT_F(0.60), PBRT_F(0.59), PBRT_F(0.58) }, { PBRT_F(0.58), PBRT_F(0.58), PBRT_F(0.60) },
        { PBRT_F(0.58), PBRT_F(0.58), PBRT_F(0.60) }, { PBRT_F(0.20), PBRT_F(0.20), PBRT_F(0.33) }, { PBRT_F(0.58), PBRT_F(0.58), PBRT_F(0.60) }
    };
    Vec3f p, dpdx, dpdy;
    pbrt_map3d_eval(map3d, ctx, &p, &dpdx, &dpdy);
    p = v3_scale(p, scale);
    Float marble = p.y + variation * pbrt_fbm(p, v3_scale(dpdx, scale), v3_scale(dpdy, scale),
                                            omega, octaves);
    Float t = PBRT_F(0.5) + PBRT_F(0.5) * cf_sin(marble);
    constexpr i32 n_seg = 6;
    i32 first = i32_clamp((i32)cf_floor(t * (Float)n_seg), 0, n_seg - 1);
    t = cf_clamp(t * (Float)n_seg - (Float)first, PBRT_F(0.0), PBRT_F(1.0));

    /* Cubic Bezier evaluation over colors[first .. first+3] */
    Vec3f c0 = colors[first + 0];
    Vec3f c1 = colors[first + 1];
    Vec3f c2 = colors[first + 2];
    Vec3f c3 = colors[first + 3];
    Vec3f p01 = v3_lerp(t, c0, c1);
    Vec3f p12 = v3_lerp(t, c1, c2);
    Vec3f p23 = v3_lerp(t, c2, c3);
    Vec3f q0  = v3_lerp(t, p01, p12);
    Vec3f q1  = v3_lerp(t, p12, p23);
    return v3_scale(v3_lerp(t, q0, q1), PBRT_F(1.5));
}

static SampledSpectrum rgb_to_sampled_spec(const RGBColorSpace *cs, Vec3f rgb,
                                           PbrtRGBSpecType stype,
                                           const SampledWavelengths *swl) {
    switch (stype) {
    case PBRT_RGB_SPEC_ALBEDO:
        return pbrt_rgb_albedo_sample(cs, rgb, swl);
    case PBRT_RGB_SPEC_UNBOUNDED:
        return pbrt_rgb_unbounded_sample(cs, rgb, swl);
    case PBRT_RGB_SPEC_ILLUMINANT:
        return pbrt_rgb_illuminant_sample(cs, rgb, swl);
    }
    return pbrt_rgb_albedo_sample(cs, rgb, swl);
}

Float pbrt_tex_eval_float(const PbrtTextureStore *store, i32 tex_id, const PbrtTexEvalCtx *ctx) {
    if (!store || !ctx || tex_id < 0 || tex_id >= store->n_float) return PBRT_F(0.0);
    const PbrtFloatTex *t = &store->float_texs[tex_id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return t->constant;
    case PBRT_TEX_SCALE: {
        Float b = pbrt_tex_eval_float(store, t->scale.tex_b, ctx);
        if (b == PBRT_F(0.0)) return PBRT_F(0.0);
        return pbrt_tex_eval_float(store, t->scale.tex_a, ctx) * b;
    }
    case PBRT_TEX_MIX: {
        Float amt = pbrt_tex_eval_float(store, t->mix.amount, ctx);
        Float v1 = (amt != PBRT_F(1.0)) ? pbrt_tex_eval_float(store, t->mix.tex1, ctx) : PBRT_F(0.0);
        Float v2 = (amt != PBRT_F(0.0)) ? pbrt_tex_eval_float(store, t->mix.tex2, ctx) : PBRT_F(0.0);
        return (PBRT_F(1.0) - amt) * v1 + amt * v2;
    }
    case PBRT_TEX_DIRECTION_MIX: {
        Float amt = v3_abs_dot(ctx->n, t->dir_mix.dir);
        Float v1 = (amt != PBRT_F(0.0)) ? pbrt_tex_eval_float(store, t->dir_mix.tex1, ctx) : PBRT_F(0.0);
        Float v2 = (amt != PBRT_F(1.0)) ? pbrt_tex_eval_float(store, t->dir_mix.tex2, ctx) : PBRT_F(0.0);
        return amt * v1 + (PBRT_F(1.0) - amt) * v2;
    }
    case PBRT_TEX_BILERP: {
        Vec2f st, dx, dy;
        pbrt_map2d_eval(&t->bilerp.map2d, ctx, &st, &dx, &dy);
        return (PBRT_F(1.0) - st.x) * (PBRT_F(1.0) - st.y) * t->bilerp.v00 +
               (PBRT_F(1.0) - st.x) * st.y * t->bilerp.v01 +
               st.x * (PBRT_F(1.0) - st.y) * t->bilerp.v10 +
               st.x * st.y * t->bilerp.v11;
    }
    case PBRT_TEX_CHECKERBOARD: {
        Float w = eval_checker_weight(t->checker.is_3d, t->checker.aa,
                                    &t->checker.map2d, &t->checker.map3d, ctx);
        Float v1 = (w != PBRT_F(1.0)) ? pbrt_tex_eval_float(store, t->checker.tex1, ctx) : PBRT_F(0.0);
        Float v2 = (w != PBRT_F(0.0)) ? pbrt_tex_eval_float(store, t->checker.tex2, ctx) : PBRT_F(0.0);
        return (PBRT_F(1.0) - w) * v1 + w * v2;
    }
    case PBRT_TEX_DOTS: {
        Vec2f st, dx, dy;
        pbrt_map2d_eval(&t->dots.map2d, ctx, &st, &dx, &dy);
        return inside_polka_dot(st)
                   ? pbrt_tex_eval_float(store, t->dots.inside, ctx)
                   : pbrt_tex_eval_float(store, t->dots.outside, ctx);
    }
    case PBRT_TEX_FBM: {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(&t->noise.map3d, ctx, &p, &dpdx, &dpdy);
        return pbrt_fbm(p, dpdx, dpdy, t->noise.omega, t->noise.octaves);
    }
    case PBRT_TEX_WRINKLED: {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(&t->noise.map3d, ctx, &p, &dpdx, &dpdy);
        return pbrt_turbulence(p, dpdx, dpdy, t->noise.omega, t->noise.octaves);
    }
    case PBRT_TEX_WINDY: {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(&t->windy.map3d, ctx, &p, &dpdx, &dpdy);
        Float wind_strength = pbrt_fbm(v3_scale(p, 0.1f), v3_scale(dpdx, 0.1f),
                                     v3_scale(dpdy, 0.1f), PBRT_F(0.5), 3);
        Float wave_height = pbrt_fbm(p, dpdx, dpdy, PBRT_F(0.5), 6);
        return cf_fabs(wind_strength) * wave_height;
    }
    case PBRT_TEX_MARBLE: {
        Vec3f rgb = eval_marble_rgb(&t->marble.map3d, t->marble.octaves, t->marble.omega,
                                    t->marble.scale, t->marble.variation, ctx);
        return PBRT_F(0.212671) * rgb.x + PBRT_F(0.715160) * rgb.y + PBRT_F(0.072169) * rgb.z;
    }
    case PBRT_TEX_IMAGEMAP: {
        const PbrtMIPMap *mm = pbrt_tex_store_get_mipmap(store, t->imagemap.mipmap_id);
        if (!mm) return PBRT_F(0.0);
        Vec2f st, dst0, dst1;
        pbrt_map2d_eval(&t->imagemap.map2d, ctx, &st, &dst0, &dst1);
        /* Flip V coordinate and negate V derivatives to match image-space top-left origin */
        st.y = PBRT_F(1.0) - st.y;
        dst0.y = -dst0.y;
        dst1.y = -dst1.y;
        Float v;
        // v4 FloatImageTexture uses one filter for every material parameter.
        if (t->imagemap.channel == PBRT_TEX_CH_AUTO) {
            Float raw[4];
            mipmap_lookup_raw(mm, 0, st, dst0, dst1, true, raw);
            v = apply_scale_invert(raw[0], mm->scale, mm->invert);
        } else
            v = pbrt_mipmap_lookup_channel(mm, st, dst0, dst1, (i32)t->imagemap.channel);
        return apply_scale_invert(v, t->imagemap.scale, t->imagemap.invert);
    }
    case PBRT_TEX_PTEX: {
        if (t->ptex.ptex_id < 0 || t->ptex.ptex_id >= store->n_ptexs) return PBRT_F(0.0);
        const CPtexTexture *ptx = store->ptexs[t->ptex.ptex_id];
        if (!ptx) return PBRT_F(0.0);
        f32 rgba[4] = { 0.0f, 0.0f, 0.0f, 1.0f };
        c_ptex_eval(ptx, ctx->face_index, (f32)ctx->uv.x, (f32)ctx->uv.y,
                    (f32)ctx->dudx, (f32)ctx->dvdx, (f32)ctx->dudy, (f32)ctx->dvdy, rgba);
        i32 nc = c_ptex_num_channels(ptx);
        Float val = (nc == 1) ? (Float)rgba[0] : (((Float)rgba[0] + (Float)rgba[1] + (Float)rgba[2]) * (PBRT_F(1.0) / PBRT_F(3.0)));
        return val * t->ptex.scale;
    }
    }
    return PBRT_F(0.0);
}

SampledSpectrum pbrt_tex_eval_spectrum(const PbrtTextureStore *store, i32 tex_id,
                                       const PbrtTexEvalCtx *ctx,
                                       const SampledWavelengths *swl) {
    if (!store || !ctx || !swl || tex_id < 0 || tex_id >= store->n_spec) return spec_zero();
    const PbrtSpecTex *t = &store->spec_texs[tex_id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return pbrt_spectrum_eval(&t->constant, swl);
    case PBRT_TEX_SCALE: {
        Float sc = pbrt_tex_eval_float(store, t->scale.scale_float_id, ctx);
        if (sc == PBRT_F(0.0)) return spec_zero();
        return pbrt_tex_eval_spectrum(store, t->scale.spec_tex_id, ctx, swl) * sc;
    }
    case PBRT_TEX_MIX: {
        Float amt = pbrt_tex_eval_float(store, t->mix.amount, ctx);
        SampledSpectrum s1 = (amt != PBRT_F(1.0))
                                 ? pbrt_tex_eval_spectrum(store, t->mix.tex1, ctx, swl)
                                 : spec_zero();
        SampledSpectrum s2 = (amt != PBRT_F(0.0))
                                 ? pbrt_tex_eval_spectrum(store, t->mix.tex2, ctx, swl)
                                 : spec_zero();
        return s1 * (PBRT_F(1.0) - amt) + s2 * amt;
    }
    case PBRT_TEX_DIRECTION_MIX: {
        Float amt = v3_abs_dot(ctx->n, t->dir_mix.dir);
        SampledSpectrum s1 = (amt != PBRT_F(0.0))
                                 ? pbrt_tex_eval_spectrum(store, t->dir_mix.tex1, ctx, swl)
                                 : spec_zero();
        SampledSpectrum s2 = (amt != PBRT_F(1.0))
                                 ? pbrt_tex_eval_spectrum(store, t->dir_mix.tex2, ctx, swl)
                                 : spec_zero();
        return s1 * amt + s2 * (PBRT_F(1.0) - amt);
    }
    case PBRT_TEX_BILERP: {
        Vec2f st, dx, dy;
        pbrt_map2d_eval(&t->bilerp.map2d, ctx, &st, &dx, &dy);
        SampledSpectrum s00 = pbrt_tex_eval_spectrum(store, t->bilerp.t00, ctx, swl);
        SampledSpectrum s01 = pbrt_tex_eval_spectrum(store, t->bilerp.t01, ctx, swl);
        SampledSpectrum s10 = pbrt_tex_eval_spectrum(store, t->bilerp.t10, ctx, swl);
        SampledSpectrum s11 = pbrt_tex_eval_spectrum(store, t->bilerp.t11, ctx, swl);
        return s00 * ((PBRT_F(1.0) - st.x) * (PBRT_F(1.0) - st.y)) +
               s01 * ((PBRT_F(1.0) - st.x) * st.y) +
               s10 * (st.x * (PBRT_F(1.0) - st.y)) +
               s11 * (st.x * st.y);
    }
    case PBRT_TEX_CHECKERBOARD: {
        Float w = eval_checker_weight(t->checker.is_3d, t->checker.aa,
                                    &t->checker.map2d, &t->checker.map3d, ctx);
        SampledSpectrum s1 = (w != PBRT_F(1.0))
                                 ? pbrt_tex_eval_spectrum(store, t->checker.tex1, ctx, swl)
                                 : spec_zero();
        SampledSpectrum s2 = (w != PBRT_F(0.0))
                                 ? pbrt_tex_eval_spectrum(store, t->checker.tex2, ctx, swl)
                                 : spec_zero();
        return s1 * (PBRT_F(1.0) - w) + s2 * w;
    }
    case PBRT_TEX_DOTS: {
        Vec2f st, dx, dy;
        pbrt_map2d_eval(&t->dots.map2d, ctx, &st, &dx, &dy);
        return inside_polka_dot(st)
                   ? pbrt_tex_eval_spectrum(store, t->dots.inside, ctx, swl)
                   : pbrt_tex_eval_spectrum(store, t->dots.outside, ctx, swl);
    }
    case PBRT_TEX_FBM: {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(&t->noise.map3d, ctx, &p, &dpdx, &dpdy);
        return spec_splat(pbrt_fbm(p, dpdx, dpdy, t->noise.omega, t->noise.octaves));
    }
    case PBRT_TEX_WRINKLED: {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(&t->noise.map3d, ctx, &p, &dpdx, &dpdy);
        return spec_splat(pbrt_turbulence(p, dpdx, dpdy, t->noise.omega, t->noise.octaves));
    }
    case PBRT_TEX_WINDY: {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(&t->windy.map3d, ctx, &p, &dpdx, &dpdy);
        Float wind_strength = pbrt_fbm(v3_scale(p, 0.1f), v3_scale(dpdx, 0.1f),
                                     v3_scale(dpdy, 0.1f), PBRT_F(0.5), 3);
        Float wave_height = pbrt_fbm(p, dpdx, dpdy, PBRT_F(0.5), 6);
        return spec_splat(cf_fabs(wind_strength) * wave_height);
    }
    case PBRT_TEX_MARBLE: {
        Vec3f rgb = eval_marble_rgb(&t->marble.map3d, t->marble.octaves, t->marble.omega,
                                    t->marble.scale, t->marble.variation, ctx);
        const RGBColorSpace *srgb = pbrt_colorspace_get(PBRT_CS_SRGB);
        return pbrt_rgb_albedo_sample(srgb, rgb, swl);
    }
    case PBRT_TEX_IMAGEMAP: {
        const PbrtMIPMap *mm = pbrt_tex_store_get_mipmap(store, t->imagemap.mipmap_id);
        if (!mm) return spec_zero();
        Vec2f st, dst0, dst1;
        pbrt_map2d_eval(&t->imagemap.map2d, ctx, &st, &dst0, &dst1);
        st.y = PBRT_F(1.0) - st.y;
        dst0.y = -dst0.y;
        dst1.y = -dst1.y;
        if (mm->n_channels <= 2) {
            Float v = pbrt_mipmap_lookup_float(mm, st, dst0, dst1);
            v = apply_scale_invert(v, t->imagemap.scale, t->imagemap.invert);
            return spec_splat(v);
        }
        Vec3f rgb = pbrt_mipmap_lookup_rgb(mm, st, dst0, dst1);
        rgb.x = apply_scale_invert(rgb.x, t->imagemap.scale, t->imagemap.invert);
        rgb.y = apply_scale_invert(rgb.y, t->imagemap.scale, t->imagemap.invert);
        rgb.z = apply_scale_invert(rgb.z, t->imagemap.scale, t->imagemap.invert);
        const RGBColorSpace *cs = pbrt_colorspace_get(mm->colorspace);
        return rgb_to_sampled_spec(cs, rgb, t->imagemap.spec_type, swl);
    }
    case PBRT_TEX_PTEX: {
        if (t->ptex.ptex_id < 0 || t->ptex.ptex_id >= store->n_ptexs) return spec_zero();
        const CPtexTexture *ptx = store->ptexs[t->ptex.ptex_id];
        if (!ptx) return spec_zero();
        f32 rgba[4] = { 0.0f, 0.0f, 0.0f, 1.0f };
        c_ptex_eval(ptx, ctx->face_index, (f32)ctx->uv.x, (f32)ctx->uv.y,
                    (f32)ctx->dudx, (f32)ctx->dvdx, (f32)ctx->dudy, (f32)ctx->dvdy, rgba);
        i32 nc = c_ptex_num_channels(ptx);
        if (nc == 1) return spec_splat((Float)rgba[0] * t->ptex.scale);
        Vec3f rgb = v3_scale(vec3((Float)rgba[0], (Float)rgba[1], (Float)rgba[2]), t->ptex.scale);
        const RGBColorSpace *cs = pbrt_colorspace_get(t->ptex.cs_id);
        return rgb_to_sampled_spec(cs, rgb, t->ptex.spec_type, swl);
    }
    }
    return spec_zero();
}

Float pbrt_tex_eval_alpha(void *store_ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index) {
    const PbrtTextureStore *store = (const PbrtTextureStore *)store_ctx;
    if (!store || alpha_tex_id < 0 || alpha_tex_id >= store->n_float) return PBRT_F(1.0);
    PbrtTexEvalCtx ctx = {
        .uv = uv,
        .face_index = face_index
    };
    return pbrt_tex_eval_float(store, alpha_tex_id, &ctx);
}

/* ============================================================================
 * 7. BumpMap (Ray-Differential Finite Difference) & NormalMap (Level-0 Bilerp)
 * ============================================================================ */

void pbrt_bump_map(const PbrtTextureStore *store, i32 bump_tex_id, SurfaceInteraction *si) {
    if (!store || !si || bump_tex_id < 0 || bump_tex_id >= store->n_float) return;

    PbrtTexEvalCtx base_ctx = pbrt_tex_ctx_from_si(si);

    /* Ray-differential finite-difference step matching v4 Bump() & ll parity fix */
    Float du = PBRT_F(0.5) * (cf_fabs(si->dudx) + cf_fabs(si->dudy));
    if (!(du > PBRT_F(0.0)) || !cf_isfinite(du)) du = PBRT_F(0.0005);

    Float dv = PBRT_F(0.5) * (cf_fabs(si->dvdx) + cf_fabs(si->dvdy));
    if (!(dv > PBRT_F(0.0)) || !cf_isfinite(dv)) dv = PBRT_F(0.0005);

    PbrtTexEvalCtx u_ctx = base_ctx;
    u_ctx.p = v3_add(si->p, v3_scale(si->shading.dpdu, du));
    u_ctx.uv = vec2(si->uv.x + du, si->uv.y);

    PbrtTexEvalCtx v_ctx = base_ctx;
    v_ctx.p = v3_add(si->p, v3_scale(si->shading.dpdv, dv));
    v_ctx.uv = vec2(si->uv.x, si->uv.y + dv);

    Float displace = pbrt_tex_eval_float(store, bump_tex_id, &base_ctx);
    Float u_displace = pbrt_tex_eval_float(store, bump_tex_id, &u_ctx);
    Float v_displace = pbrt_tex_eval_float(store, bump_tex_id, &v_ctx);

    /* BumpMap starts with the supplied derivatives, not their projections. */
    Vec3f ns = si->shading.n;
    Vec3f base_dpdu = si->shading.dpdu;
    Vec3f base_dpdv = si->shading.dpdv;
    Vec3f dpdu = v3_add(v3_add(base_dpdu, v3_scale(ns, (u_displace - displace) / du)),
                        v3_scale(si->shading.dndu, displace));
    Vec3f dpdv = v3_add(v3_add(base_dpdv, v3_scale(ns, (v_displace - displace) / dv)),
                        v3_scale(si->shading.dndv, displace));

    Vec3f new_n = v3_cross(dpdu, dpdv);
    Float n_len2 = v3_len_sq(new_n);
    if (n_len2 > PBRT_F(0.0)) {
        new_n = v3_div(new_n, cf_sqrt(n_len2));
        if (v3_dot_normal(new_n, si->n) < PBRT_F(0.0)) new_n = v3_neg(new_n);
        si->shading.n = new_n;
        si->shading.dpdu = dpdu;
        si->shading.dpdv = dpdv;
    }
}

void pbrt_normal_map(const PbrtMIPMap *normal_map, SurfaceInteraction *si) {
    if (!normal_map || !si) return;

    /* CRITICAL parity fix: direct level-0 Bilerp at (u, 1 - v), NEVER MIP-blurred! */
    Vec3f c = pbrt_mipmap_lookup_normal(normal_map, vec2(si->uv.x, PBRT_F(1.0) - si->uv.y));
    Vec3f ns_local = vec3(PBRT_F(2.0) * c.x - PBRT_F(1.0), PBRT_F(2.0) * c.y - PBRT_F(1.0), PBRT_F(2.0) * c.z - PBRT_F(1.0));
    ns_local = v3_norm(ns_local);

    /* v4 NormalMap: use the input tangent as-is, without projecting it
     * against n or normalizing the transformed normal a second time. */
    Vec3f u = si->shading.dpdu;
    Frame f = frame_from_xz(v3_norm(u), si->shading.n);
    Vec3f ns = v3_add(v3_add(v3_scale(f.x, ns_local.x), v3_scale(f.y, ns_local.y)),
                      v3_scale(f.z, ns_local.z));
    Vec3f du = v3_scale(v3_norm(v3_gram_schmidt(u, ns)), v3_len(u));
    Vec3f dv = v3_scale(v3_norm(v3_cross(ns, du)), v3_len(si->shading.dpdv));
    Vec3f n = v3_norm(v3_cross(du, dv));
    if (v3_len_sq(n) == PBRT_F(0.0)) return;
    si->shading.n = v3_dot_normal(n, si->n) < PBRT_F(0.0) ? v3_neg(n) : n;
    si->shading.dpdu = du;
    si->shading.dpdv = dv;
}
