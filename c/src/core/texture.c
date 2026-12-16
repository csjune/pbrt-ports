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

PbrtSpectrum pbrt_spec_constant(f32 c) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_CONSTANT;
    s.scale = 1.0f;
    s.constant = c;
    return s;
}

PbrtSpectrum pbrt_spec_rgb_albedo(Vec3f rgb, PbrtColorSpaceId cs_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_RGB_ALBEDO;
    s.scale = 1.0f;
    s.rgb.rgb = rgb;
    s.rgb.cs_id = cs_id;
    const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
    s.rgb.poly = pbrt_rgb2spec_lookup(cs, rgb);
    s.rgb.rgb_scale = 1.0f;
    s.baked_valid = true;
    return s;
}

PbrtSpectrum pbrt_spec_rgb_unbounded(Vec3f rgb, PbrtColorSpaceId cs_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_RGB_UNBOUNDED;
    s.scale = 1.0f;
    s.rgb.rgb = rgb;
    s.rgb.cs_id = cs_id;
    const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
    Vec3f c = { f32_max(0.0f, rgb.x), f32_max(0.0f, rgb.y), f32_max(0.0f, rgb.z) };
    f32 m = v3_max_comp(c);
    f32 rs = 2.0f * m;
    s.rgb.rgb_scale = rs;
    s.rgb.poly = (rs > 0.0f) ? pbrt_rgb2spec_lookup(cs, v3_scale(c, 1.0f / rs))
                             : (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
    s.baked_valid = true;
    return s;
}

PbrtSpectrum pbrt_spec_rgb_illuminant(Vec3f rgb, PbrtColorSpaceId cs_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_RGB_ILLUMINANT;
    s.scale = 1.0f;
    s.rgb.rgb = rgb;
    s.rgb.cs_id = cs_id;
    const RGBColorSpace *cs = pbrt_colorspace_get(cs_id);
    Vec3f c = { f32_max(0.0f, rgb.x), f32_max(0.0f, rgb.y), f32_max(0.0f, rgb.z) };
    f32 m = v3_max_comp(c);
    f32 rs = 2.0f * m;
    s.rgb.rgb_scale = rs;
    s.rgb.poly = (rs > 0.0f) ? pbrt_rgb2spec_lookup(cs, v3_scale(c, 1.0f / rs))
                             : (RGBSigmoidPoly){ 0.0f, 0.0f, -PBRT_INF };
    s.baked_valid = true;
    return s;
}

PbrtSpectrum pbrt_spec_blackbody(f32 temperature, bool normalize) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_BLACKBODY;
    s.scale = 1.0f;
    s.blackbody.temperature = temperature;
    s.blackbody.normalize = normalize;
    return s;
}

PbrtSpectrum pbrt_spec_named(i32 named_id) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_NAMED;
    s.scale = 1.0f;
    s.named.id = named_id;
    return s;
}

PbrtSpectrum pbrt_spec_named_by_name(const char *name) {
    return pbrt_spec_named(pbrt_find_named_spectrum_id(name));
}

PbrtSpectrum pbrt_spec_pwl(const f32 *pairs, i32 n_floats, f32 scale, bool copy) {
    PbrtSpectrum s = { 0 };
    s.kind = PBRT_SPEC_PIECEWISE_LINEAR;
    s.scale = scale;
    s.pwl.n_floats = n_floats;
    if (copy && pairs && n_floats > 0) {
        f32 *buf = (f32 *)sys_alloc((usize)n_floats * sizeof(f32));
        if (buf) {
            memcpy(buf, pairs, (usize)n_floats * sizeof(f32));
            s.pwl.pairs = buf;
            s.pwl.owns_data = true;
        }
    } else {
        s.pwl.pairs = (f32 *)pairs;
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

f32 pbrt_spectrum_eval_lambda(const PbrtSpectrum *spec, f32 lambda_nm) {
    if (!spec) return 0.0f;
    f32 sc = spec->scale;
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
            if (spec->rgb.rgb_scale == 0.0f) return 0.0f;
            return spec->rgb.rgb_scale * pbrt_sigmoid_poly_eval(spec->rgb.poly, lambda_nm) * sc;
        }
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        Vec3f c = { f32_max(0.0f, spec->rgb.rgb.x),
                    f32_max(0.0f, spec->rgb.rgb.y),
                    f32_max(0.0f, spec->rgb.rgb.z) };
        f32 m = v3_max_comp(c);
        f32 rs = 2.0f * m;
        if (rs == 0.0f) return 0.0f;
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, v3_scale(c, 1.0f / rs));
        return rs * pbrt_sigmoid_poly_eval(p, lambda_nm) * sc;
    }
    case PBRT_SPEC_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        if (PBRT_LIKELY(spec->baked_valid)) {
            if (spec->rgb.rgb_scale == 0.0f) return 0.0f;
            f32 u = spec->rgb.rgb_scale * pbrt_sigmoid_poly_eval(spec->rgb.poly, lambda_nm);
            f32 ill = pbrt_named_spectrum_eval(cs->illuminant_id, lambda_nm);
            return u * ill * sc;
        }
        Vec3f c = { f32_max(0.0f, spec->rgb.rgb.x),
                    f32_max(0.0f, spec->rgb.rgb.y),
                    f32_max(0.0f, spec->rgb.rgb.z) };
        f32 m = v3_max_comp(c);
        f32 rs = 2.0f * m;
        if (rs == 0.0f) return 0.0f;
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, v3_scale(c, 1.0f / rs));
        f32 u = rs * pbrt_sigmoid_poly_eval(p, lambda_nm);
        f32 ill = pbrt_named_spectrum_eval(cs->illuminant_id, lambda_nm);
        return u * ill * sc;
    }
    case PBRT_SPEC_BLACKBODY: {
        f32 v = spec->blackbody.normalize
                    ? pbrt_blackbody_norm(lambda_nm, spec->blackbody.temperature)
                    : pbrt_blackbody(lambda_nm, spec->blackbody.temperature);
        return v * sc;
    }
    case PBRT_SPEC_NAMED:
        return pbrt_named_spectrum_eval(spec->named.id, lambda_nm) * sc;
    case PBRT_SPEC_PIECEWISE_LINEAR:
        if (!spec->pwl.pairs || spec->pwl.n_floats < 2) return 0.0f;
        return pbrt_eval_pairs_clamped(spec->pwl.pairs, spec->pwl.n_floats, lambda_nm) * sc;
    }
    return 0.0f;
}

SampledSpectrum pbrt_spectrum_eval(const PbrtSpectrum *spec, const SampledWavelengths *swl) {
    if (!spec || !swl) return spec_zero();
    f32 sc = spec->scale;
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
            if (spec->rgb.rgb_scale == 0.0f) return spec_zero();
            return pbrt_sigmoid_poly_sample(spec->rgb.poly, swl) * (spec->rgb.rgb_scale * sc);
        }
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        return pbrt_rgb_unbounded_sample(cs, spec->rgb.rgb, swl) * sc;
    }
    case PBRT_SPEC_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        if (PBRT_LIKELY(spec->baked_valid)) {
            if (spec->rgb.rgb_scale == 0.0f) return spec_zero();
            SampledSpectrum s = pbrt_sigmoid_poly_sample(spec->rgb.poly, swl) * (spec->rgb.rgb_scale * sc);
            return s * pbrt_named_spectrum_sample(cs->illuminant_id, swl);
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

static f32 rgb_poly_max_value(RGBSigmoidPoly p) {
    f32 m = f32_max(pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MIN),
                    pbrt_sigmoid_poly_eval(p, PBRT_LAMBDA_MAX));
    if (p.c0 != 0.0f) {
        f32 lam = -p.c1 / (2.0f * p.c0);
        if (lam >= PBRT_LAMBDA_MIN && lam <= PBRT_LAMBDA_MAX)
            m = f32_max(m, pbrt_sigmoid_poly_eval(p, lam));
    }
    return m;
}

f32 pbrt_spectrum_max_value(const PbrtSpectrum *spec) {
    if (!spec) return 0.0f;
    f32 sc = c_fabsf(spec->scale);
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
        Vec3f c = { f32_max(0.0f, spec->rgb.rgb.x),
                    f32_max(0.0f, spec->rgb.rgb.y),
                    f32_max(0.0f, spec->rgb.rgb.z) };
        f32 m = v3_max_comp(c);
        f32 rs = 2.0f * m;
        if (rs == 0.0f) return 0.0f;
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, v3_scale(c, 1.0f / rs));
        return rs * rgb_poly_max_value(p) * sc;
    }
    case PBRT_SPEC_RGB_ILLUMINANT: {
        const RGBColorSpace *cs = pbrt_colorspace_get(spec->rgb.cs_id);
        Vec3f c = { f32_max(0.0f, spec->rgb.rgb.x),
                    f32_max(0.0f, spec->rgb.rgb.y),
                    f32_max(0.0f, spec->rgb.rgb.z) };
        f32 m = v3_max_comp(c);
        f32 rs = 2.0f * m;
        if (rs == 0.0f) return 0.0f;
        RGBSigmoidPoly p = pbrt_rgb2spec_lookup(cs, v3_scale(c, 1.0f / rs));
        f32 vmax = 0.0f;
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            f32 lam = PBRT_LAMBDA_MIN + (f32)k;
            f32 val = rs * pbrt_sigmoid_poly_eval(p, lam) *
                      pbrt_named_spectrum_eval(cs->illuminant_id, lam);
            if (val > vmax) vmax = val;
        }
        return vmax * sc;
    }
    case PBRT_SPEC_BLACKBODY: {
        if (spec->blackbody.normalize) return sc;
        if (spec->blackbody.temperature <= 0.0f) return 0.0f;
        f32 peak_lam = 2.8977721e6f / spec->blackbody.temperature;
        peak_lam = f32_clamp(peak_lam, PBRT_LAMBDA_MIN, PBRT_LAMBDA_MAX);
        return pbrt_blackbody(peak_lam, spec->blackbody.temperature) * sc;
    }
    case PBRT_SPEC_NAMED: {
        if (spec->named.id < 0 || spec->named.id >= g_named_spectra_count) return 0.0f;
        f32 vmax = 0.0f;
        for (i32 k = 0; k < PBRT_N_CIE_SAMPLES; ++k) {
            f32 v = pbrt_named_spectrum_eval(spec->named.id, PBRT_LAMBDA_MIN + (f32)k);
            if (v > vmax) vmax = v;
        }
        return vmax * sc;
    }
    case PBRT_SPEC_PIECEWISE_LINEAR: {
        if (!spec->pwl.pairs || spec->pwl.n_floats < 2) return 0.0f;
        f32 vmax = spec->pwl.pairs[1];
        for (i32 i = 3; i < spec->pwl.n_floats; i += 2) {
            if (spec->pwl.pairs[i] > vmax) vmax = spec->pwl.pairs[i];
        }
        return vmax * sc;
    }
    }
    return 0.0f;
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

PBRT_INLINE f32 noise_grad(i32 x, i32 y, i32 z, f32 dx, f32 dy, f32 dz) {
    i32 h = g_noise_perm[g_noise_perm[g_noise_perm[x] + y] + z] & 15;
    f32 u = (h < 8 || h == 12 || h == 13) ? dx : dy;
    f32 v = (h < 4 || h == 12 || h == 13) ? dy : dz;
    return ((h & 1) ? -u : u) + ((h & 2) ? -v : v);
}

PBRT_INLINE f32 noise_weight(f32 t) {
    f32 t3 = t * t * t;
    return t3 * (t * (t * 6.0f - 15.0f) + 10.0f);
}

PBRT_INLINE f32 smooth_step(f32 x, f32 a, f32 b) {
    if (a == b) return (x < a) ? 0.0f : 1.0f;
    f32 t = f32_clamp((x - a) / (b - a), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

f32 pbrt_noise3(Vec3f p) {
    f32 x = c_fmodf(p.x, (f32)(1 << 30));
    f32 y = c_fmodf(p.y, (f32)(1 << 30));
    f32 z = c_fmodf(p.z, (f32)(1 << 30));
    f32 fx = c_floorf(x), fy = c_floorf(y), fz = c_floorf(z);
    i32 ix = (i32)fx, iy = (i32)fy, iz = (i32)fz;
    f32 dx = x - fx, dy = y - fy, dz = z - fz;

    ix &= 255;
    iy &= 255;
    iz &= 255;

    f32 w000 = noise_grad(ix,     iy,     iz,     dx,        dy,        dz);
    f32 w100 = noise_grad(ix + 1, iy,     iz,     dx - 1.0f, dy,        dz);
    f32 w010 = noise_grad(ix,     iy + 1, iz,     dx,        dy - 1.0f, dz);
    f32 w110 = noise_grad(ix + 1, iy + 1, iz,     dx - 1.0f, dy - 1.0f, dz);
    f32 w001 = noise_grad(ix,     iy,     iz + 1, dx,        dy,        dz - 1.0f);
    f32 w101 = noise_grad(ix + 1, iy,     iz + 1, dx - 1.0f, dy,        dz - 1.0f);
    f32 w011 = noise_grad(ix,     iy + 1, iz + 1, dx,        dy - 1.0f, dz - 1.0f);
    f32 w111 = noise_grad(ix + 1, iy + 1, iz + 1, dx - 1.0f, dy - 1.0f, dz - 1.0f);

    f32 wx = noise_weight(dx), wy = noise_weight(dy), wz = noise_weight(dz);
    f32 x00 = f32_lerp(wx, w000, w100);
    f32 x10 = f32_lerp(wx, w010, w110);
    f32 x01 = f32_lerp(wx, w001, w101);
    f32 x11 = f32_lerp(wx, w011, w111);
    f32 y0  = f32_lerp(wy, x00, x10);
    f32 y1  = f32_lerp(wy, x01, x11);
    return f32_lerp(wz, y0, y1);
}

Vec3f pbrt_dnoise3(Vec3f p) {
    constexpr f32 delta = 0.01f;
    f32 n = pbrt_noise3(p);
    f32 nx = pbrt_noise3(vec3(p.x + delta, p.y, p.z));
    f32 ny = pbrt_noise3(vec3(p.x, p.y + delta, p.z));
    f32 nz = pbrt_noise3(vec3(p.x, p.y, p.z + delta));
    f32 inv = 1.0f / delta;
    return vec3((nx - n) * inv, (ny - n) * inv, (nz - n) * inv);
}

f32 pbrt_fbm(Vec3f p, Vec3f dpdx, Vec3f dpdy, f32 omega, i32 max_octaves) {
    f32 len2 = f32_max(v3_len_sq(dpdx), v3_len_sq(dpdy));
    f32 n = (len2 > 0.0f)
                ? f32_clamp(-1.0f - 0.5f * c_log2f(len2), 0.0f, (f32)max_octaves)
                : (f32)max_octaves;
    i32 n_int = (i32)c_floorf(n);

    f32 sum = 0.0f, lambda = 1.0f, o = 1.0f;
    for (i32 i = 0; i < n_int; ++i) {
        sum += o * pbrt_noise3(v3_scale(p, lambda));
        lambda *= 1.99f;
        o *= omega;
    }
    f32 n_partial = n - (f32)n_int;
    sum += o * smooth_step(n_partial, 0.3f, 0.7f) * pbrt_noise3(v3_scale(p, lambda));
    return sum;
}

f32 pbrt_turbulence(Vec3f p, Vec3f dpdx, Vec3f dpdy, f32 omega, i32 max_octaves) {
    f32 len2 = f32_max(v3_len_sq(dpdx), v3_len_sq(dpdy));
    f32 n = (len2 > 0.0f)
                ? f32_clamp(-1.0f - 0.5f * c_log2f(len2), 0.0f, (f32)max_octaves)
                : (f32)max_octaves;
    i32 n_int = (i32)c_floorf(n);

    f32 sum = 0.0f, lambda = 1.0f, o = 1.0f;
    for (i32 i = 0; i < n_int; ++i) {
        sum += o * c_fabsf(pbrt_noise3(v3_scale(p, lambda)));
        lambda *= 1.99f;
        o *= omega;
    }
    f32 n_partial = n - (f32)n_int;
    sum += o * f32_lerp(smooth_step(n_partial, 0.3f, 0.7f), 0.2f,
                        c_fabsf(pbrt_noise3(v3_scale(p, lambda))));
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

static f32 g_ewa_lut[MIP_EWA_LUT_SIZE];
static _Atomic i32 g_ewa_lut_ready = 0;

static void ensure_ewa_lut(void) {
    if (atomic_load_explicit(&g_ewa_lut_ready, memory_order_acquire)) return;
    constexpr f32 alpha = 2.0f;
    f32 exp_neg_a = c_expf(-alpha);
    for (i32 i = 0; i < MIP_EWA_LUT_SIZE; ++i) {
        f32 r2 = (f32)i / (f32)(MIP_EWA_LUT_SIZE - 1);
        g_ewa_lut[i] = c_expf(-alpha * r2) - exp_neg_a;
    }
    atomic_store_explicit(&g_ewa_lut_ready, 1, memory_order_release);
}

static f32 sinc_f32(f32 x) {
    x = c_fabsf(x);
    if (x < 1e-5f) return 1.0f;
    return c_sinf(PBRT_PI * x) / (PBRT_PI * x);
}

static f32 windowed_sinc(f32 x, f32 radius, f32 tau) {
    if (c_fabsf(x) > radius) return 0.0f;
    return sinc_f32(x) * sinc_f32(x / tau);
}

typedef struct ResampleWeight {
    i32 first_texel;
    f32 weight[4];
} ResampleWeight;

static ResampleWeight *compute_resample_weights(i32 old_res, i32 new_res) {
    ResampleWeight *wt = (ResampleWeight *)sys_alloc((usize)new_res * sizeof(ResampleWeight));
    if (!wt) return nullptr;
    constexpr f32 filter_width = 2.0f;
    for (i32 i = 0; i < new_res; ++i) {
        f32 center = ((f32)i + 0.5f) * (f32)old_res / (f32)new_res;
        wt[i].first_texel = (i32)c_floorf((center - filter_width) + 0.5f);
        f32 sum = 0.0f;
        for (i32 j = 0; j < 4; ++j) {
            f32 pos = (f32)wt[i].first_texel + (f32)j + 0.5f;
            wt[i].weight[j] = windowed_sinc(pos - center, filter_width, 2.0f);
            sum += wt[i].weight[j];
        }
        f32 inv_sum = (sum != 0.0f) ? (1.0f / sum) : 0.0f;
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
        .max_anisotropy = 8.0f,
        .scale = 1.0f,
        .invert = false,
        .encoding = CIMG_ENC_AUTO,
        .gamma = 0.0f
    };
}

PBRT_INLINE u8 mipmap_encode_u8_linear(f32 v) {
    f32 cl = f32_clamp(v, 0.0f, 1.0f);
    return (u8)i32_clamp((i32)c_floorf(cl * 255.0f + 0.5f), 0, 255);
}

/* Exact 8-step bisection against 255 precomputed decode((q + 0.5)/255) thresholds:
 * bit-identical to floor(encode(v) * 255 + 0.5) with zero powf() calls! */
PBRT_INLINE u8 mipmap_encode_u8_thresh(f32 v, const f32 thresh[256]) {
    if (!(v > 0.0f)) return 0u;
    if (v >= 1.0f)   return 255u;
    i32 lo = 0, hi = 255;
    for (i32 step = 0; step < 8; ++step) {
        i32 mid = (lo + hi) >> 1;
        if (v >= thresh[mid]) lo = mid + 1;
        else                  hi = mid;
    }
    return (u8)lo;
}

typedef struct MipResampleXCtx {
    const f32            *src;
    f32                  *dst;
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
    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        for (i32 x = 0; x < dw; ++x) {
            f32 *dst = &c->dst[((usize)y * (usize)dw + (usize)x) * (usize)dnc];
            for (i32 k = 0; k < dnc; ++k) dst[k] = 0.0f;
            for (i32 j = 0; j < 4; ++j) {
                i32 ox = c->weights[x].first_texel + j;
                i32 oy = y;
                if (!wrap_coord_2d(&ox, &oy, sw, sh, c->wrap_x, c->wrap_y))
                    continue;
                const f32 *src = &c->src[((usize)oy * (usize)sw + (usize)ox) * (usize)snc];
                f32 w = c->weights[x].weight[j];
                for (i32 k = 0; k < dnc; ++k) dst[k] += w * src[k];
            }
        }
    }
}

typedef struct MipResampleYCtx {
    const f32            *src;
    f32                  *dst;
    const ResampleWeight *weights;
    i32                   w, src_h, dst_h, nc;
    PbrtWrapMode          wrap_x, wrap_y;
} MipResampleYCtx;

static void mip_resample_y_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    const MipResampleYCtx *c = (const MipResampleYCtx *)raw;
    const i32 w = c->w, sh = c->src_h, nc = c->nc;
    for (i32 y = (i32)y0; y < (i32)y1; ++y) {
        for (i32 x = 0; x < w; ++x) {
            f32 *dst = &c->dst[((usize)y * (usize)w + (usize)x) * (usize)nc];
            for (i32 k = 0; k < nc; ++k) dst[k] = 0.0f;
            for (i32 j = 0; j < 4; ++j) {
                i32 ox = x;
                i32 oy = c->weights[y].first_texel + j;
                if (!wrap_coord_2d(&ox, &oy, w, sh, c->wrap_x, c->wrap_y))
                    continue;
                const f32 *src = &c->src[((usize)oy * (usize)w + (usize)ox) * (usize)nc];
                f32 wgt = c->weights[y].weight[j];
                for (i32 k = 0; k < nc; ++k) dst[k] += wgt * src[k];
            }
            for (i32 k = 0; k < nc; ++k)
                if (dst[k] < 0.0f) dst[k] = 0.0f;
        }
    }
}

typedef struct MipEncodeLv0Ctx {
    const f32      *src;
    i32             src_nc;
    i32             w, h, nc;
    PbrtMIPStorage  storage;
    void           *dst;
    bool            use_linear;
    i32             alpha_ch;
    const f32      *thresh;
} MipEncodeLv0Ctx;

static void mip_encode_lv0_rows(i64 y0, i64 y1, i32 tid, void *raw) {
    (void)tid;
    const MipEncodeLv0Ctx *c = (const MipEncodeLv0Ctx *)raw;
    const i32 w = c->w, nc = c->nc, snc = c->src_nc;
    if (c->storage == PBRT_MIP_U8) {
        u8 *dst_u8 = (u8 *)c->dst;
        const bool ulin = c->use_linear;
        const i32 ach = c->alpha_ch;
        const f32 *thr = c->thresh;
        for (i32 y = (i32)y0; y < (i32)y1; ++y) {
            const f32 *srow = c->src + (usize)y * (usize)w * (usize)snc;
            u8 *drow = dst_u8 + (usize)y * (usize)w * (usize)nc;
            for (i32 x = 0; x < w; ++x) {
                const f32 *sp = srow + (usize)x * (usize)snc;
                u8 *dp = drow + (usize)x * (usize)nc;
                for (i32 k = 0; k < nc; ++k) {
                    dp[k] = (k == ach || ulin)
                                ? mipmap_encode_u8_linear(sp[k])
                                : mipmap_encode_u8_thresh(sp[k], thr);
                }
            }
        }
    } else if (c->storage == PBRT_MIP_F16) {
        u16 *dst_f16 = (u16 *)c->dst;
        for (i32 y = (i32)y0; y < (i32)y1; ++y) {
            const f32 *srow = c->src + (usize)y * (usize)w * (usize)snc;
            u16 *drow = dst_f16 + (usize)y * (usize)w * (usize)nc;
            for (i32 x = 0; x < w; ++x) {
                const f32 *sp = srow + (usize)x * (usize)snc;
                u16 *dp = drow + (usize)x * (usize)nc;
                for (i32 k = 0; k < nc; ++k)
                    dp[k] = f32_to_half(sp[k]);
            }
        }
    }
}

typedef struct MipDownsampleCtx {
    const PbrtMIPLevel *prev;
    void               *dst;
    i32                 sw, sh, nc;
    PbrtMIPStorage      storage;
    const f32          *u8_lut;
    const f32          *u8_thresh;
    bool                use_linear;
    i32                 alpha_ch;
} MipDownsampleCtx;

static void mip_downsample_rows(i64 y0_row, i64 y1_row, i32 tid, void *raw) {
    (void)tid;
    const MipDownsampleCtx *c = (const MipDownsampleCtx *)raw;
    const PbrtMIPLevel *prev = c->prev;
    const i32 pw = prev->width, ph = prev->height;
    const i32 sw = c->sw, nc = c->nc;

    if (c->storage == PBRT_MIP_U8) {
        const u8 *src = prev->data_u8;
        u8 *dst = (u8 *)c->dst;
        const f32 *lut = c->u8_lut;
        const f32 *thr = c->u8_thresh;
        const bool ulin = c->use_linear;
        const i32 ach = c->alpha_ch;
        for (i32 y = (i32)y0_row; y < (i32)y1_row; ++y) {
            i32 py0 = i32_min(2 * y, ph - 1);
            i32 py1 = i32_min(2 * y + 1, ph - 1);
            const u8 *r0 = src + (usize)py0 * (usize)pw * (usize)nc;
            const u8 *r1 = src + (usize)py1 * (usize)pw * (usize)nc;
            u8 *dr = dst + (usize)y * (usize)sw * (usize)nc;
            for (i32 x = 0; x < sw; ++x) {
                i32 px0 = i32_min(2 * x, pw - 1);
                i32 px1 = i32_min(2 * x + 1, pw - 1);
                const u8 *p00 = r0 + (usize)px0 * (usize)nc;
                const u8 *p10 = r0 + (usize)px1 * (usize)nc;
                const u8 *p01 = r1 + (usize)px0 * (usize)nc;
                const u8 *p11 = r1 + (usize)px1 * (usize)nc;
                u8 *dp = dr + (usize)x * (usize)nc;
                for (i32 k = 0; k < nc; ++k) {
                    if (k == ach) {
                        dp[k] = (u8)(((u32)p00[k] + (u32)p10[k] + (u32)p01[k] + (u32)p11[k] + 2u) >> 2);
                    } else if (ulin) {
                        dp[k] = (u8)(((u32)p00[k] + (u32)p10[k] + (u32)p01[k] + (u32)p11[k] + 2u) >> 2);
                    } else {
                        f32 avg = 0.25f * (lut[p00[k]] + lut[p10[k]] + lut[p01[k]] + lut[p11[k]]);
                        dp[k] = mipmap_encode_u8_thresh(avg, thr);
                    }
                }
            }
        }
    } else if (c->storage == PBRT_MIP_F16) {
        const u16 *src = prev->data_f16;
        u16 *dst = (u16 *)c->dst;
        for (i32 y = (i32)y0_row; y < (i32)y1_row; ++y) {
            i32 py0 = i32_min(2 * y, ph - 1);
            i32 py1 = i32_min(2 * y + 1, ph - 1);
            const u16 *r0 = src + (usize)py0 * (usize)pw * (usize)nc;
            const u16 *r1 = src + (usize)py1 * (usize)pw * (usize)nc;
            u16 *dr = dst + (usize)y * (usize)sw * (usize)nc;
            for (i32 x = 0; x < sw; ++x) {
                i32 px0 = i32_min(2 * x, pw - 1);
                i32 px1 = i32_min(2 * x + 1, pw - 1);
                const u16 *p00 = r0 + (usize)px0 * (usize)nc;
                const u16 *p10 = r0 + (usize)px1 * (usize)nc;
                const u16 *p01 = r1 + (usize)px0 * (usize)nc;
                const u16 *p11 = r1 + (usize)px1 * (usize)nc;
                u16 *dp = dr + (usize)x * (usize)nc;
                for (i32 k = 0; k < nc; ++k) {
                    f32 avg = 0.25f * (half_to_f32(p00[k]) + half_to_f32(p10[k]) +
                                       half_to_f32(p01[k]) + half_to_f32(p11[k]));
                    dp[k] = f32_to_half(avg);
                }
            }
        }
    } else {
        const f32 *src = prev->data;
        f32 *dst = (f32 *)c->dst;
        for (i32 y = (i32)y0_row; y < (i32)y1_row; ++y) {
            i32 py0 = i32_min(2 * y, ph - 1);
            i32 py1 = i32_min(2 * y + 1, ph - 1);
            const f32 *r0 = src + (usize)py0 * (usize)pw * (usize)nc;
            const f32 *r1 = src + (usize)py1 * (usize)pw * (usize)nc;
            f32 *dr = dst + (usize)y * (usize)sw * (usize)nc;
            for (i32 x = 0; x < sw; ++x) {
                i32 px0 = i32_min(2 * x, pw - 1);
                i32 px1 = i32_min(2 * x + 1, pw - 1);
                const f32 *p00 = r0 + (usize)px0 * (usize)nc;
                const f32 *p10 = r0 + (usize)px1 * (usize)nc;
                const f32 *p01 = r1 + (usize)px0 * (usize)nc;
                const f32 *p11 = r1 + (usize)px1 * (usize)nc;
                f32 *dp = dr + (usize)x * (usize)nc;
                for (i32 k = 0; k < nc; ++k)
                    dp[k] = 0.25f * (p00[k] + p10[k] + p01[k] + p11[k]);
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
    lv.data    = (f32 *)ptr;
    return lv;
}

bool pbrt_mipmap_init_from_image(PbrtMIPMap *mm, const CImage *img, PbrtMIPMapOptions opt) {
    if (!mm || !img || !img->pixels_f32 || img->width <= 0 || img->height <= 0 || img->n_channels <= 0)
        return false;

    ensure_ewa_lut();
    memset(mm, 0, sizeof(*mm));

    i32 nc = i32_clamp(img->n_channels, 1, 4);
    mm->n_channels = nc;
    mm->orig_width = img->width;
    mm->orig_height = img->height;
    mm->filter_mode = opt.filter_mode;
    mm->wrap_x = opt.wrap_x;
    mm->wrap_y = opt.wrap_y;
    mm->colorspace = (PbrtColorSpaceId)img->colorspace;
    mm->max_anisotropy = opt.max_anisotropy > 0.0f ? opt.max_anisotropy : 8.0f;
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
    bool use_gamma  = (opt.encoding == CIMG_ENC_GAMMA && opt.gamma > 0.0f && c_isfinitef(opt.gamma));
    mm->alpha_ch    = (img->alpha_linear && (nc == 4 || nc == 2)) ? (i8)(nc - 1) : (i8)-1;

    f32 u8_thresh[256];
    if (storage == PBRT_MIP_U8) {
        for (i32 i = 0; i < 256; ++i) {
            f32 u = (f32)i * (1.0f / 255.0f);
            if (use_linear) {
                mm->u8_lut[i] = u;
            } else if (use_gamma) {
                mm->u8_lut[i] = (i == 0) ? 0.0f : ((i == 255) ? 1.0f : c_powf(u, opt.gamma));
            } else {
                mm->u8_lut[i] = (u <= 0.04045f)
                                    ? (u * (1.0f / 12.92f))
                                    : c_powf((u + 0.055f) * (1.0f / 1.055f), 2.4f);
            }
        }
        for (i32 i = 0; i < 255; ++i) {
            f32 u = ((f32)i + 0.5f) * (1.0f / 255.0f);
            if (use_linear) {
                u8_thresh[i] = u;
            } else if (use_gamma) {
                u8_thresh[i] = c_powf(u, opt.gamma);
            } else {
                u8_thresh[i] = (u <= 0.04045f)
                                   ? (u * (1.0f / 12.92f))
                                   : c_powf((u + 0.055f) * (1.0f / 1.055f), 2.4f);
            }
        }
        u8_thresh[255] = 2.0f;
    }

    i32 w0 = (i32)pbrt_round_up_pow2((u32)img->width);
    i32 h0 = (i32)pbrt_round_up_pow2((u32)img->height);
    usize elem_size = (storage == PBRT_MIP_U8) ? sizeof(u8)
                    : (storage == PBRT_MIP_F16 ? sizeof(u16) : sizeof(f32));

    /* Build level 0 (resample via Lanczos if non-power-of-2; encode directly into compact storage) */
    const f32 *lv0_src_f32 = img->pixels_f32;
    i32 lv0_src_nc = img->n_channels;
    f32 *resampled_f32 = nullptr;

    if (w0 != img->width || h0 != img->height) {
        ResampleWeight *s_weights = compute_resample_weights(img->width, w0);
        f32 *tmp = (f32 *)sys_alloc((usize)w0 * (usize)img->height * (usize)nc * sizeof(f32));
        if (!s_weights || !tmp) {
            sys_free(s_weights);
            sys_free(tmp);
            return false;
        }
        MipResampleXCtx rx_ctx = {
            img->pixels_f32, tmp, s_weights, img->width, img->height, w0,
            img->n_channels, nc, opt.wrap_x, opt.wrap_y
        };
        if (img->height >= 64 && sys_parallel_nthreads() > 1)
            sys_parallel_for(0, img->height, 8, mip_resample_x_rows, &rx_ctx);
        else
            mip_resample_x_rows(0, img->height, 0, &rx_ctx);
        sys_free(s_weights);

        ResampleWeight *t_weights = compute_resample_weights(img->height, h0);
        resampled_f32 = (f32 *)sys_alloc((usize)w0 * (usize)h0 * (usize)nc * sizeof(f32));
        if (!t_weights || !resampled_f32) {
            sys_free(t_weights);
            sys_free(resampled_f32);
            sys_free(tmp);
            return false;
        }
        MipResampleYCtx ry_ctx = {
            tmp, resampled_f32, t_weights, w0, img->height, h0, nc, opt.wrap_x, opt.wrap_y
        };
        if (h0 >= 64 && sys_parallel_nthreads() > 1)
            sys_parallel_for(0, h0, 8, mip_resample_y_rows, &ry_ctx);
        else
            mip_resample_y_rows(0, h0, 0, &ry_ctx);
        sys_free(t_weights);
        sys_free(tmp);

        lv0_src_f32 = resampled_f32;
        lv0_src_nc  = nc;
    }

    void *level0_ptr = nullptr;
    if (storage == PBRT_MIP_F32) {
        if (resampled_f32) {
            level0_ptr = resampled_f32;
            resampled_f32 = nullptr;
        } else {
            f32 *buf = (f32 *)sys_alloc((usize)w0 * (usize)h0 * (usize)nc * sizeof(f32));
            if (!buf) return false;
            if (lv0_src_nc == nc) {
                memcpy(buf, lv0_src_f32, (usize)w0 * (usize)h0 * (usize)nc * sizeof(f32));
            } else {
                usize npix = (usize)w0 * (usize)h0;
                for (usize i = 0; i < npix; ++i)
                    for (i32 c = 0; c < nc; ++c)
                        buf[i * (usize)nc + (usize)c] = lv0_src_f32[i * (usize)lv0_src_nc + (usize)c];
            }
            level0_ptr = buf;
        }
    } else {
        level0_ptr = sys_alloc((usize)w0 * (usize)h0 * (usize)nc * elem_size);
        if (!level0_ptr) {
            sys_free(resampled_f32);
            return false;
        }
        MipEncodeLv0Ctx ectx = {
            lv0_src_f32, lv0_src_nc, w0, h0, nc, storage, level0_ptr,
            use_linear, (i32)mm->alpha_ch, u8_thresh
        };
        if (h0 >= 64 && sys_parallel_nthreads() > 1)
            sys_parallel_for(0, h0, 8, mip_encode_lv0_rows, &ectx);
        else
            mip_encode_lv0_rows(0, h0, 0, &ectx);
        sys_free(resampled_f32);
        resampled_f32 = nullptr;
    }

    i32 n_levels = 1 + pbrt_log2_int((u32)i32_max(w0, h0));
    mm->levels = (PbrtMIPLevel *)sys_alloc_zero((usize)n_levels * sizeof(PbrtMIPLevel));
    if (!mm->levels) {
        sys_free(level0_ptr);
        return false;
    }
    mm->n_levels = n_levels;
    mm->levels[0] = mip_make_level(w0, h0, level0_ptr);

    /* Build compact 2x2 box-filtered pyramid down to 1x1 (parallelized over rows when sh >= 64) */
    for (i32 lv = 1; lv < n_levels; ++lv) {
        const PbrtMIPLevel *prev = &mm->levels[lv - 1];
        i32 sw = i32_max(1, prev->width / 2);
        i32 sh = i32_max(1, prev->height / 2);
        void *cur = sys_alloc((usize)sw * (usize)sh * (usize)nc * elem_size);
        if (!cur) {
            pbrt_mipmap_destroy(mm);
            return false;
        }
        MipDownsampleCtx dctx = {
            prev, cur, sw, sh, nc, storage, mm->u8_lut, u8_thresh, use_linear, (i32)mm->alpha_ch
        };
        if (sh >= 64 && sys_parallel_nthreads() > 1)
            sys_parallel_for(0, sh, 8, mip_downsample_rows, &dctx);
        else
            mip_downsample_rows(0, sh, 0, &dctx);
        mm->levels[lv] = mip_make_level(sw, sh, cur);
    }

    return true;
}

bool pbrt_mipmap_init_from_file(PbrtMIPMap *mm, const char *path, PbrtMIPMapOptions opt) {
    CImage img = { 0 };
    if (!c_image_read(path, opt.encoding, opt.gamma, &img))
        return false;
    bool ok = pbrt_mipmap_init_from_image(mm, &img, opt);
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

PBRT_INLINE void mipmap_fetch_texel(const PbrtMIPMap *mm, i32 level, i32 x, i32 y, f32 out[4]) {
    const PbrtMIPLevel *lv = &mm->levels[level];
    if (PBRT_LIKELY(lv->is_pow2 && mm->wrap_x == PBRT_WRAP_REPEAT && mm->wrap_y == PBRT_WRAP_REPEAT)) {
        x = (i32)((u32)x & lv->mask_x);
        y = (i32)((u32)y & lv->mask_y);
    } else if (!wrap_coord_2d(&x, &y, lv->width, lv->height, mm->wrap_x, mm->wrap_y)) {
        out[0] = out[1] = out[2] = out[3] = 0.0f;
        return;
    }
    const i32 nc = mm->n_channels;
    const usize base = ((usize)y * (usize)lv->width + (usize)x) * (usize)nc;
    if (mm->storage == PBRT_MIP_U8) {
        const u8 *src = lv->data_u8 + base;
        const f32 *lut = mm->u8_lut;
        const i32 ach = (i32)mm->alpha_ch;
        for (i32 c = 0; c < nc; ++c)
            out[c] = (c == ach) ? ((f32)src[c] * (1.0f / 255.0f)) : lut[src[c]];
    } else if (mm->storage == PBRT_MIP_F16) {
        const u16 *src = lv->data_f16 + base;
        for (i32 c = 0; c < nc; ++c)
            out[c] = half_to_f32(src[c]);
    } else {
        const f32 *src = lv->data + base;
        for (i32 c = 0; c < nc; ++c)
            out[c] = src[c];
    }
    for (i32 c = nc; c < 4; ++c) out[c] = (c == 3) ? 1.0f : out[0];
}

static void mipmap_bilerp_level(const PbrtMIPMap *mm, i32 level, Vec2f st, f32 out[4]) {
    const PbrtMIPLevel *lv = &mm->levels[level];
    f32 s = st.x * (f32)lv->width - 0.5f;
    f32 t = st.y * (f32)lv->height - 0.5f;
    f32 fs = c_floorf(s), ft = c_floorf(t);
    i32 is = (i32)fs, it = (i32)ft;
    f32 ds = s - fs, dt = t - ft;

    f32 t00[4], t10[4], t01[4], t11[4];
    mipmap_fetch_texel(mm, level, is,     it,     t00);
    mipmap_fetch_texel(mm, level, is + 1, it,     t10);
    mipmap_fetch_texel(mm, level, is,     it + 1, t01);
    mipmap_fetch_texel(mm, level, is + 1, it + 1, t11);

    f32 w00 = (1.0f - ds) * (1.0f - dt);
    f32 w10 = ds * (1.0f - dt);
    f32 w01 = (1.0f - ds) * dt;
    f32 w11 = ds * dt;
    for (i32 c = 0; c < 4; ++c)
        out[c] = w00 * t00[c] + w10 * t10[c] + w01 * t01[c] + w11 * t11[c];
}

static void mipmap_point_level(const PbrtMIPMap *mm, i32 level, Vec2f st, f32 out[4]) {
    const PbrtMIPLevel *lv = &mm->levels[level];
    i32 is = (i32)c_floorf(st.x * (f32)lv->width);
    i32 it = (i32)c_floorf(st.y * (f32)lv->height);
    mipmap_fetch_texel(mm, level, is, it, out);
}

static void mipmap_ewa_level(const PbrtMIPMap *mm, i32 level, Vec2f st, Vec2f dst0, Vec2f dst1,
                             f32 out[4]) {
    if (level >= mm->n_levels - 1) {
        mipmap_fetch_texel(mm, mm->n_levels - 1, 0, 0, out);
        return;
    }
    const PbrtMIPLevel *lv = &mm->levels[level];
    f32 s = st.x * (f32)lv->width - 0.5f;
    f32 t = st.y * (f32)lv->height - 0.5f;
    f32 d0x = dst0.x * (f32)lv->width;
    f32 d0y = dst0.y * (f32)lv->height;
    f32 d1x = dst1.x * (f32)lv->width;
    f32 d1y = dst1.y * (f32)lv->height;

    f32 A = d0y * d0y + d1y * d1y + 1.0f;
    f32 B = -2.0f * (d0x * d0y + d1x * d1y);
    f32 C = d0x * d0x + d1x * d1x + 1.0f;
    f32 det = A * C - B * B * 0.25f;
    if (det <= 0.0f || !c_isfinitef(det)) {
        mipmap_bilerp_level(mm, level, st, out);
        return;
    }
    f32 inv_f = 1.0f / det;
    A *= inv_f;
    B *= inv_f;
    C *= inv_f;

    f32 inv_d = 1.0f / (-B * B + 4.0f * A * C);
    f32 u_sqrt = c_safe_sqrtf(4.0f * C * inv_d);
    f32 v_sqrt = c_safe_sqrtf(4.0f * A * inv_d);
    i32 s0 = (i32)c_ceilf(s - u_sqrt);
    i32 s1 = (i32)c_floorf(s + u_sqrt);
    i32 t0 = (i32)c_ceilf(t - v_sqrt);
    i32 t1 = (i32)c_floorf(t + v_sqrt);

    /* Guard against degenerate huge footprints */
    if ((i64)(s1 - s0 + 1) * (i64)(t1 - t0 + 1) > 4096) {
        mipmap_bilerp_level(mm, level, st, out);
        return;
    }

    f32 sum[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
    f32 sum_wts = 0.0f;
    for (i32 it = t0; it <= t1; ++it) {
        f32 tt = (f32)it - t;
        for (i32 is = s0; is <= s1; ++is) {
            f32 ss = (f32)is - s;
            f32 r2 = A * ss * ss + B * ss * tt + C * tt * tt;
            if (r2 < 1.0f) {
                i32 idx = i32_clamp((i32)(r2 * (f32)MIP_EWA_LUT_SIZE), 0, MIP_EWA_LUT_SIZE - 1);
                f32 wt = g_ewa_lut[idx];
                f32 tex[4];
                mipmap_fetch_texel(mm, level, is, it, tex);
                for (i32 c = 0; c < 4; ++c) sum[c] += wt * tex[c];
                sum_wts += wt;
            }
        }
    }
    if (sum_wts > 0.0f) {
        f32 inv_w = 1.0f / sum_wts;
        for (i32 c = 0; c < 4; ++c) out[c] = sum[c] * inv_w;
    } else {
        mipmap_bilerp_level(mm, level, st, out);
    }
}

static void mipmap_lookup_raw(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, f32 out[4]) {
    if (!mm || !mm->levels || mm->n_levels <= 0) {
        out[0] = out[1] = out[2] = 0.0f;
        out[3] = 1.0f;
        return;
    }

    if (mm->filter_mode != PBRT_FILTER_EWA) {
        /* Exact pbrt-v4 MIPMap::Filter non-EWA level selection (factor of 2 * max derivative) */
        f32 width = 2.0f * f32_max(f32_max(c_fabsf(dst0.x), c_fabsf(dst0.y)),
                                   f32_max(c_fabsf(dst1.x), c_fabsf(dst1.y)));
        f32 level = (f32)(mm->n_levels - 1) + c_log2f(f32_max(width, 1e-8f));
        if (level >= (f32)(mm->n_levels - 1)) {
            mipmap_fetch_texel(mm, mm->n_levels - 1, 0, 0, out);
            return;
        }
        i32 i_level = i32_max(0, (i32)c_floorf(level));
        if (mm->filter_mode == PBRT_FILTER_POINT) {
            mipmap_point_level(mm, i_level, st, out);
        } else if (mm->filter_mode == PBRT_FILTER_BILINEAR) {
            mipmap_bilerp_level(mm, i_level, st, out);
        } else {
            /* PBRT_FILTER_TRILINEAR */
            if (i_level == 0) {
                mipmap_bilerp_level(mm, 0, st, out);
            } else {
                f32 delta = level - (f32)i_level;
                f32 a[4], b[4];
                mipmap_bilerp_level(mm, i_level, st, a);
                mipmap_bilerp_level(mm, i_level + 1, st, b);
                for (i32 c = 0; c < 4; ++c) out[c] = f32_lerp(delta, a[c], b[c]);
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
    f32 major_len = v2_len(dst0);
    f32 minor_len = v2_len(dst1);
    if (minor_len * mm->max_anisotropy < major_len && minor_len > 0.0f) {
        f32 scale = major_len / (minor_len * mm->max_anisotropy);
        dst1 = v2_scale(dst1, scale);
        minor_len *= scale;
    }
    if (minor_len == 0.0f) {
        mipmap_bilerp_level(mm, 0, st, out);
        return;
    }
    f32 lod = f32_max(0.0f, (f32)(mm->n_levels - 1) + c_log2f(minor_len));
    i32 i_lod = (i32)c_floorf(lod);
    if (i_lod >= mm->n_levels - 1) {
        mipmap_fetch_texel(mm, mm->n_levels - 1, 0, 0, out);
        return;
    }
    f32 delta = lod - (f32)i_lod;
    if (delta == 0.0f) {
        mipmap_ewa_level(mm, i_lod, st, dst0, dst1, out);
        return;
    }
    f32 a[4], b[4];
    mipmap_ewa_level(mm, i_lod, st, dst0, dst1, a);
    mipmap_ewa_level(mm, i_lod + 1, st, dst0, dst1, b);
    for (i32 c = 0; c < 4; ++c) out[c] = f32_lerp(delta, a[c], b[c]);
}

PBRT_INLINE f32 apply_scale_invert(f32 v, f32 scale, bool invert) {
    v *= scale;
    return invert ? f32_max(0.0f, 1.0f - v) : v;
}

void pbrt_mipmap_lookup_rgba(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, f32 out[4]) {
    mipmap_lookup_raw(mm, st, dst0, dst1, out);
    if (!mm) return;
    if (mm->n_channels == 1) {
        f32 v = apply_scale_invert(out[0], mm->scale, mm->invert);
        out[0] = out[1] = out[2] = v;
        out[3] = 1.0f;
    } else if (mm->n_channels == 2) {
        f32 v = apply_scale_invert(out[0], mm->scale, mm->invert);
        f32 a = out[1];
        out[0] = out[1] = out[2] = v;
        out[3] = a;
    } else {
        for (i32 c = 0; c < 3; ++c)
            out[c] = apply_scale_invert(out[c], mm->scale, mm->invert);
        /* Preserve linear alpha in out[3] (1.0 for 3-ch) */
    }
}

Vec3f pbrt_mipmap_lookup_rgb(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1) {
    f32 rgba[4];
    pbrt_mipmap_lookup_rgba(mm, st, dst0, dst1, rgba);
    return vec3(rgba[0], rgba[1], rgba[2]);
}

f32 pbrt_mipmap_lookup_float(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1) {
    f32 rgba[4];
    pbrt_mipmap_lookup_rgba(mm, st, dst0, dst1, rgba);
    if (!mm) return 0.0f;
    if (mm->n_channels == 4) return apply_scale_invert(rgba[3], mm->scale, mm->invert);
    if (mm->n_channels <= 2) return rgba[0];
    return (rgba[0] + rgba[1] + rgba[2]) * (1.0f / 3.0f);
}

f32 pbrt_mipmap_lookup_channel(const PbrtMIPMap *mm, Vec2f st, Vec2f dst0, Vec2f dst1, i32 ch) {
    f32 rgba[4];
    mipmap_lookup_raw(mm, st, dst0, dst1, rgba);
    if (!mm) return 0.0f;
    if (ch == PBRT_TEX_CH_AUTO) {
        if (mm->n_channels == 4)
            return apply_scale_invert(rgba[3], mm->scale, mm->invert);
        if (mm->n_channels <= 2)
            return apply_scale_invert(rgba[0], mm->scale, mm->invert);
        f32 avg = (rgba[0] + rgba[1] + rgba[2]) * (1.0f / 3.0f);
        return apply_scale_invert(avg, mm->scale, mm->invert);
    }
    if (ch == PBRT_TEX_CH_Y) {
        if (mm->n_channels <= 2)
            return apply_scale_invert(rgba[0], mm->scale, mm->invert);
        f32 lum = 0.212671f * rgba[0] + 0.715160f * rgba[1] + 0.072169f * rgba[2];
        return apply_scale_invert(lum, mm->scale, mm->invert);
    }
    if (ch == PBRT_TEX_CH_A) {
        if (mm->n_channels == 4) return rgba[3];
        if (mm->n_channels == 2) return rgba[1];
        if (mm->n_channels == 1) return apply_scale_invert(rgba[0], mm->scale, mm->invert);
        return 1.0f;
    }
    if (ch >= 0 && ch < 3) {
        f32 v = (ch < mm->n_channels) ? rgba[ch] : rgba[0];
        return apply_scale_invert(v, mm->scale, mm->invert);
    }
    return 0.0f;
}

f32 pbrt_mipmap_lookup_alpha(const PbrtMIPMap *mm, Vec2f st) {
    if (!mm || !mm->levels || mm->n_levels <= 0) return 1.0f;
    f32 raw[4];
    mipmap_bilerp_level(mm, 0, st, raw);
    if (mm->n_channels == 4) return raw[3];
    if (mm->n_channels == 2) return raw[1];
    if (mm->n_channels == 1) return apply_scale_invert(raw[0], mm->scale, mm->invert);
    f32 avg = (raw[0] + raw[1] + raw[2]) * (1.0f / 3.0f);
    return apply_scale_invert(avg, mm->scale, mm->invert);
}

/* CRITICAL parity fix: direct level-0 Bilerp lookup (NEVER MIP-blurred) for normal maps! */
Vec3f pbrt_mipmap_lookup_normal(const PbrtMIPMap *mm, Vec2f st) {
    if (!mm || !mm->levels || mm->n_levels <= 0) return vec3(0.5f, 0.5f, 1.0f);
    f32 raw[4];
    mipmap_bilerp_level(mm, 0, st, raw);
    return vec3(raw[0], raw[1], raw[2]);
}

/* ============================================================================
 * 4. Texture Coordinate Mappings (2D & 3D)
 * ============================================================================ */

PbrtTexMapping2D pbrt_map2d_uv(f32 su, f32 sv, f32 du, f32 dv) {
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

PbrtTexMapping2D pbrt_map2d_planar(Vec3f vs, Vec3f vt, f32 ds, f32 dt) {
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

static Vec2f map_spherical_pt(const Transform *xf, Vec3f p) {
    Vec3f v = v3_norm(xf_point(xf, p));
    f32 theta = pbrt_spherical_theta(v);
    f32 phi = pbrt_spherical_phi(v);
    return vec2(theta * PBRT_INV_PI, phi * PBRT_INV_2PI);
}

static Vec2f map_cylindrical_pt(const Transform *xf, Vec3f p) {
    Vec3f pt = xf_point(xf, p);
    return vec2((PBRT_PI + c_atan2f(pt.y, pt.x)) * PBRT_INV_2PI, pt.z);
}

void pbrt_map2d_eval(const PbrtTexMapping2D *m, const PbrtTexEvalCtx *ctx,
                     Vec2f *st, Vec2f *dstdx, Vec2f *dstdy) {
    switch (m->kind) {
    case PBRT_MAP2D_UV:
        *st = vec2(m->su * ctx->uv.x + m->du, m->sv * ctx->uv.y + m->dv);
        *dstdx = vec2(m->su * ctx->dudx, m->sv * ctx->dvdx);
        *dstdy = vec2(m->su * ctx->dudy, m->sv * ctx->dvdy);
        return;
    case PBRT_MAP2D_SPHERICAL: {
        constexpr f32 delta = 0.1f;
        Vec2f p0 = map_spherical_pt(&m->texture_from_render, ctx->p);
        Vec2f px = map_spherical_pt(&m->texture_from_render,
                                    v3_add(ctx->p, v3_scale(ctx->dpdx, delta)));
        Vec2f py = map_spherical_pt(&m->texture_from_render,
                                    v3_add(ctx->p, v3_scale(ctx->dpdy, delta)));
        Vec2f dx = v2_scale(v2_sub(px, p0), 1.0f / delta);
        Vec2f dy = v2_scale(v2_sub(py, p0), 1.0f / delta);
        if (dx.y > 0.5f) dx.y = 1.0f - dx.y;
        else if (dx.y < -0.5f) dx.y = -(dx.y + 1.0f);
        if (dy.y > 0.5f) dy.y = 1.0f - dy.y;
        else if (dy.y < -0.5f) dy.y = -(dy.y + 1.0f);
        *st = p0;
        *dstdx = dx;
        *dstdy = dy;
        return;
    }
    case PBRT_MAP2D_CYLINDRICAL: {
        constexpr f32 delta = 0.01f;
        Vec2f p0 = map_cylindrical_pt(&m->texture_from_render, ctx->p);
        Vec2f px = map_cylindrical_pt(&m->texture_from_render,
                                      v3_add(ctx->p, v3_scale(ctx->dpdx, delta)));
        Vec2f py = map_cylindrical_pt(&m->texture_from_render,
                                      v3_add(ctx->p, v3_scale(ctx->dpdy, delta)));
        Vec2f dx = v2_scale(v2_sub(px, p0), 1.0f / delta);
        Vec2f dy = v2_scale(v2_sub(py, p0), 1.0f / delta);
        if (dx.x > 0.5f) dx.x = 1.0f - dx.x;
        else if (dx.x < -0.5f) dx.x = -(dx.x + 1.0f);
        if (dy.x > 0.5f) dy.x = 1.0f - dy.x;
        else if (dy.x < -0.5f) dy.x = -(dy.x + 1.0f);
        *st = p0;
        *dstdx = dx;
        *dstdy = dy;
        return;
    }
    case PBRT_MAP2D_PLANAR:
        *st = vec2(m->ds + v3_dot(ctx->p, m->vs), m->dt + v3_dot(ctx->p, m->vt));
        *dstdx = vec2(v3_dot(ctx->dpdx, m->vs), v3_dot(ctx->dpdx, m->vt));
        *dstdy = vec2(v3_dot(ctx->dpdy, m->vs), v3_dot(ctx->dpdy, m->vt));
        return;
    }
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
i32 pbrt_tex_add_float_constant(PbrtTextureStore *s, f32 val) {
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
                              f32 v00, f32 v01, f32 v10, f32 v11) {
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

i32 pbrt_tex_add_float_fbm(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega) {
    PbrtFloatTex t = { .kind = PBRT_TEX_FBM, .noise = { map3d, octaves, omega } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_wrinkled(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega) {
    PbrtFloatTex t = { .kind = PBRT_TEX_WRINKLED, .noise = { map3d, octaves, omega } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_windy(PbrtTextureStore *s, PbrtTexMapping3D map3d) {
    PbrtFloatTex t = { .kind = PBRT_TEX_WINDY, .windy = { map3d } };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_marble(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                              i32 octaves, f32 omega, f32 scale, f32 variation) {
    PbrtFloatTex t = {
        .kind = PBRT_TEX_MARBLE,
        .marble = { map3d, octaves, omega, scale, variation }
    };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_imagemap(PbrtTextureStore *s, PbrtTexMapping2D map2d, i32 mipmap_id,
                                PbrtTexChannel channel, f32 scale, bool invert) {
    PbrtFloatTex t = {
        .kind = PBRT_TEX_IMAGEMAP,
        .imagemap = { map2d, mipmap_id, channel, scale, invert }
    };
    return push_float_tex(s, t);
}

i32 pbrt_tex_add_float_ptex(PbrtTextureStore *s, i32 ptex_id, f32 scale) {
    PbrtFloatTex t = { .kind = PBRT_TEX_PTEX, .ptex = { ptex_id, scale } };
    return push_float_tex(s, t);
}

/* Spectrum texture constructors */
i32 pbrt_tex_add_spec_constant(PbrtTextureStore *s, PbrtSpectrum spec) {
    PbrtSpecTex t = { .kind = PBRT_TEX_CONSTANT, .constant = spec };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_scale(PbrtTextureStore *s, i32 scale_float_id, i32 spec_tex_id) {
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

i32 pbrt_tex_add_spec_fbm(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega) {
    PbrtSpecTex t = { .kind = PBRT_TEX_FBM, .noise = { map3d, octaves, omega } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_wrinkled(PbrtTextureStore *s, PbrtTexMapping3D map3d, i32 octaves, f32 omega) {
    PbrtSpecTex t = { .kind = PBRT_TEX_WRINKLED, .noise = { map3d, octaves, omega } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_windy(PbrtTextureStore *s, PbrtTexMapping3D map3d) {
    PbrtSpecTex t = { .kind = PBRT_TEX_WINDY, .windy = { map3d } };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_marble(PbrtTextureStore *s, PbrtTexMapping3D map3d,
                             i32 octaves, f32 omega, f32 scale, f32 variation) {
    PbrtSpecTex t = {
        .kind = PBRT_TEX_MARBLE,
        .marble = { map3d, octaves, omega, scale, variation }
    };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_imagemap(PbrtTextureStore *s, PbrtTexMapping2D map2d, i32 mipmap_id,
                               PbrtRGBSpecType spec_type, f32 scale, bool invert) {
    PbrtSpecTex t = {
        .kind = PBRT_TEX_IMAGEMAP,
        .imagemap = { map2d, mipmap_id, spec_type, scale, invert }
    };
    return push_spec_tex(s, t);
}

i32 pbrt_tex_add_spec_ptex(PbrtTextureStore *s, i32 ptex_id, PbrtRGBSpecType spec_type,
                           PbrtColorSpaceId cs_id, f32 scale) {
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
static i32 safe_floor_parity(f32 x) {
    f32 m = c_fmodf(c_floorf(x), 2.0f);
    if (m < 0.0f) m += 2.0f;
    return (m >= 0.5f) ? 1 : 0;
}

static f32 checker_d(f32 x) {
    f32 y = x * 0.5f - c_floorf(x * 0.5f) - 0.5f;
    return x * 0.5f + y * (1.0f - 2.0f * c_fabsf(y));
}

static f32 checker_bf(f32 x, f32 r) {
    if (r <= 0.0f || !c_isfinitef(r) || c_floorf(x - r) == c_floorf(x + r))
        return (f32)(1 - 2 * safe_floor_parity(x));
    return (checker_d(x + r) - 2.0f * checker_d(x) + checker_d(x - r)) / (r * r);
}

static f32 eval_checker_weight(bool is_3d, PbrtCheckerAA aa, const PbrtTexMapping2D *map2d,
                               const PbrtTexMapping3D *map3d, const PbrtTexEvalCtx *ctx) {
    if (!is_3d) {
        Vec2f st, dstdx, dstdy;
        pbrt_map2d_eval(map2d, ctx, &st, &dstdx, &dstdy);
        if (aa == PBRT_CHECKER_AA_NONE) {
            return (f32)((safe_floor_parity(st.x) + safe_floor_parity(st.y)) & 1);
        }
        f32 ds = 1.5f * f32_max(c_fabsf(dstdx.x), c_fabsf(dstdy.x));
        f32 dt = 1.5f * f32_max(c_fabsf(dstdx.y), c_fabsf(dstdy.y));
        return 0.5f - 0.5f * checker_bf(st.x, ds) * checker_bf(st.y, dt);
    } else {
        Vec3f p, dpdx, dpdy;
        pbrt_map3d_eval(map3d, ctx, &p, &dpdx, &dpdy);
        f32 dx = 1.5f * f32_max(c_fabsf(dpdx.x), c_fabsf(dpdy.x));
        f32 dy = 1.5f * f32_max(c_fabsf(dpdx.y), c_fabsf(dpdy.y));
        f32 dz = 1.5f * f32_max(c_fabsf(dpdx.z), c_fabsf(dpdy.z));
        return 0.5f - 0.5f * checker_bf(p.x, dx) *
                             checker_bf(p.y, dy) *
                             checker_bf(p.z, dz);
    }
}

static bool inside_polka_dot(Vec2f st) {
    f32 s_cell = c_floorf(st.x + 0.5f);
    f32 t_cell = c_floorf(st.y + 0.5f);
    if (pbrt_noise3(vec3(s_cell + 0.5f, t_cell + 0.5f, 0.5f)) > 0.0f) {
        constexpr f32 radius = 0.35f;
        constexpr f32 max_shift = 0.5f - radius;
        f32 s_center = s_cell + max_shift * pbrt_noise3(vec3(s_cell + 1.5f, t_cell + 2.8f, 0.5f));
        f32 t_center = t_cell + max_shift * pbrt_noise3(vec3(s_cell + 4.5f, t_cell + 9.8f, 0.5f));
        Vec2f d = vec2(st.x - s_center, st.y - t_center);
        if (v2_len_sq(d) < radius * radius) return true;
    }
    return false;
}

static Vec3f eval_marble_rgb(const PbrtTexMapping3D *map3d, i32 octaves, f32 omega,
                             f32 scale, f32 variation, const PbrtTexEvalCtx *ctx) {
    static const Vec3f colors[9] = {
        { 0.58f, 0.58f, 0.60f }, { 0.58f, 0.58f, 0.60f }, { 0.58f, 0.58f, 0.60f },
        { 0.50f, 0.50f, 0.50f }, { 0.60f, 0.59f, 0.58f }, { 0.58f, 0.58f, 0.60f },
        { 0.58f, 0.58f, 0.60f }, { 0.20f, 0.20f, 0.33f }, { 0.58f, 0.58f, 0.60f }
    };
    Vec3f p, dpdx, dpdy;
    pbrt_map3d_eval(map3d, ctx, &p, &dpdx, &dpdy);
    p = v3_scale(p, scale);
    f32 marble = p.y + variation * pbrt_fbm(p, v3_scale(dpdx, scale), v3_scale(dpdy, scale),
                                            omega, octaves);
    f32 t = 0.5f + 0.5f * c_sinf(marble);
    constexpr i32 n_seg = 6;
    i32 first = i32_clamp((i32)c_floorf(t * (f32)n_seg), 0, n_seg - 1);
    t = f32_clamp(t * (f32)n_seg - (f32)first, 0.0f, 1.0f);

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
    return v3_scale(v3_lerp(t, q0, q1), 1.5f);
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

f32 pbrt_tex_eval_float(const PbrtTextureStore *store, i32 tex_id, const PbrtTexEvalCtx *ctx) {
    if (!store || !ctx || tex_id < 0 || tex_id >= store->n_float) return 0.0f;
    const PbrtFloatTex *t = &store->float_texs[tex_id];
    switch (t->kind) {
    case PBRT_TEX_CONSTANT:
        return t->constant;
    case PBRT_TEX_SCALE: {
        f32 b = pbrt_tex_eval_float(store, t->scale.tex_b, ctx);
        if (b == 0.0f) return 0.0f;
        return pbrt_tex_eval_float(store, t->scale.tex_a, ctx) * b;
    }
    case PBRT_TEX_MIX: {
        f32 amt = pbrt_tex_eval_float(store, t->mix.amount, ctx);
        f32 v1 = (amt != 1.0f) ? pbrt_tex_eval_float(store, t->mix.tex1, ctx) : 0.0f;
        f32 v2 = (amt != 0.0f) ? pbrt_tex_eval_float(store, t->mix.tex2, ctx) : 0.0f;
        return (1.0f - amt) * v1 + amt * v2;
    }
    case PBRT_TEX_DIRECTION_MIX: {
        f32 amt = v3_abs_dot(ctx->n, t->dir_mix.dir);
        f32 v1 = (amt != 0.0f) ? pbrt_tex_eval_float(store, t->dir_mix.tex1, ctx) : 0.0f;
        f32 v2 = (amt != 1.0f) ? pbrt_tex_eval_float(store, t->dir_mix.tex2, ctx) : 0.0f;
        return amt * v1 + (1.0f - amt) * v2;
    }
    case PBRT_TEX_BILERP: {
        Vec2f st, dx, dy;
        pbrt_map2d_eval(&t->bilerp.map2d, ctx, &st, &dx, &dy);
        return (1.0f - st.x) * (1.0f - st.y) * t->bilerp.v00 +
               (1.0f - st.x) * st.y * t->bilerp.v01 +
               st.x * (1.0f - st.y) * t->bilerp.v10 +
               st.x * st.y * t->bilerp.v11;
    }
    case PBRT_TEX_CHECKERBOARD: {
        f32 w = eval_checker_weight(t->checker.is_3d, t->checker.aa,
                                    &t->checker.map2d, &t->checker.map3d, ctx);
        f32 v1 = (w != 1.0f) ? pbrt_tex_eval_float(store, t->checker.tex1, ctx) : 0.0f;
        f32 v2 = (w != 0.0f) ? pbrt_tex_eval_float(store, t->checker.tex2, ctx) : 0.0f;
        return (1.0f - w) * v1 + w * v2;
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
        f32 wind_strength = pbrt_fbm(v3_scale(p, 0.1f), v3_scale(dpdx, 0.1f),
                                     v3_scale(dpdy, 0.1f), 0.5f, 3);
        f32 wave_height = pbrt_fbm(p, dpdx, dpdy, 0.5f, 6);
        return c_fabsf(wind_strength) * wave_height;
    }
    case PBRT_TEX_MARBLE: {
        Vec3f rgb = eval_marble_rgb(&t->marble.map3d, t->marble.octaves, t->marble.omega,
                                    t->marble.scale, t->marble.variation, ctx);
        return 0.212671f * rgb.x + 0.715160f * rgb.y + 0.072169f * rgb.z;
    }
    case PBRT_TEX_IMAGEMAP: {
        const PbrtMIPMap *mm = pbrt_tex_store_get_mipmap(store, t->imagemap.mipmap_id);
        if (!mm) return 0.0f;
        Vec2f st, dst0, dst1;
        pbrt_map2d_eval(&t->imagemap.map2d, ctx, &st, &dst0, &dst1);
        /* Flip V coordinate and negate V derivatives to match image-space top-left origin */
        st.y = 1.0f - st.y;
        dst0.y = -dst0.y;
        dst1.y = -dst1.y;
        f32 v = pbrt_mipmap_lookup_channel(mm, st, dst0, dst1, (i32)t->imagemap.channel);
        return apply_scale_invert(v, t->imagemap.scale, t->imagemap.invert);
    }
    case PBRT_TEX_PTEX: {
        if (t->ptex.ptex_id < 0 || t->ptex.ptex_id >= store->n_ptexs) return 0.0f;
        const CPtexTexture *ptx = store->ptexs[t->ptex.ptex_id];
        if (!ptx) return 0.0f;
        f32 rgba[4] = { 0.0f, 0.0f, 0.0f, 1.0f };
        c_ptex_eval(ptx, ctx->face_index, ctx->uv.x, ctx->uv.y,
                    ctx->dudx, ctx->dvdx, ctx->dudy, ctx->dvdy, rgba);
        i32 nc = c_ptex_num_channels(ptx);
        f32 val = (nc == 1) ? rgba[0] : ((rgba[0] + rgba[1] + rgba[2]) * (1.0f / 3.0f));
        return val * t->ptex.scale;
    }
    }
    return 0.0f;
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
        f32 sc = pbrt_tex_eval_float(store, t->scale.scale_float_id, ctx);
        if (sc == 0.0f) return spec_zero();
        return pbrt_tex_eval_spectrum(store, t->scale.spec_tex_id, ctx, swl) * sc;
    }
    case PBRT_TEX_MIX: {
        f32 amt = pbrt_tex_eval_float(store, t->mix.amount, ctx);
        SampledSpectrum s1 = (amt != 1.0f)
                                 ? pbrt_tex_eval_spectrum(store, t->mix.tex1, ctx, swl)
                                 : spec_zero();
        SampledSpectrum s2 = (amt != 0.0f)
                                 ? pbrt_tex_eval_spectrum(store, t->mix.tex2, ctx, swl)
                                 : spec_zero();
        return s1 * (1.0f - amt) + s2 * amt;
    }
    case PBRT_TEX_DIRECTION_MIX: {
        f32 amt = v3_abs_dot(ctx->n, t->dir_mix.dir);
        SampledSpectrum s1 = (amt != 0.0f)
                                 ? pbrt_tex_eval_spectrum(store, t->dir_mix.tex1, ctx, swl)
                                 : spec_zero();
        SampledSpectrum s2 = (amt != 1.0f)
                                 ? pbrt_tex_eval_spectrum(store, t->dir_mix.tex2, ctx, swl)
                                 : spec_zero();
        return s1 * amt + s2 * (1.0f - amt);
    }
    case PBRT_TEX_BILERP: {
        Vec2f st, dx, dy;
        pbrt_map2d_eval(&t->bilerp.map2d, ctx, &st, &dx, &dy);
        SampledSpectrum s00 = pbrt_tex_eval_spectrum(store, t->bilerp.t00, ctx, swl);
        SampledSpectrum s01 = pbrt_tex_eval_spectrum(store, t->bilerp.t01, ctx, swl);
        SampledSpectrum s10 = pbrt_tex_eval_spectrum(store, t->bilerp.t10, ctx, swl);
        SampledSpectrum s11 = pbrt_tex_eval_spectrum(store, t->bilerp.t11, ctx, swl);
        return s00 * ((1.0f - st.x) * (1.0f - st.y)) +
               s01 * ((1.0f - st.x) * st.y) +
               s10 * (st.x * (1.0f - st.y)) +
               s11 * (st.x * st.y);
    }
    case PBRT_TEX_CHECKERBOARD: {
        f32 w = eval_checker_weight(t->checker.is_3d, t->checker.aa,
                                    &t->checker.map2d, &t->checker.map3d, ctx);
        SampledSpectrum s1 = (w != 1.0f)
                                 ? pbrt_tex_eval_spectrum(store, t->checker.tex1, ctx, swl)
                                 : spec_zero();
        SampledSpectrum s2 = (w != 0.0f)
                                 ? pbrt_tex_eval_spectrum(store, t->checker.tex2, ctx, swl)
                                 : spec_zero();
        return s1 * (1.0f - w) + s2 * w;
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
        f32 wind_strength = pbrt_fbm(v3_scale(p, 0.1f), v3_scale(dpdx, 0.1f),
                                     v3_scale(dpdy, 0.1f), 0.5f, 3);
        f32 wave_height = pbrt_fbm(p, dpdx, dpdy, 0.5f, 6);
        return spec_splat(c_fabsf(wind_strength) * wave_height);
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
        st.y = 1.0f - st.y;
        dst0.y = -dst0.y;
        dst1.y = -dst1.y;
        if (mm->n_channels <= 2) {
            f32 v = pbrt_mipmap_lookup_float(mm, st, dst0, dst1);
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
        c_ptex_eval(ptx, ctx->face_index, ctx->uv.x, ctx->uv.y,
                    ctx->dudx, ctx->dvdx, ctx->dudy, ctx->dvdy, rgba);
        i32 nc = c_ptex_num_channels(ptx);
        if (nc == 1) return spec_splat(rgba[0] * t->ptex.scale);
        Vec3f rgb = v3_scale(vec3(rgba[0], rgba[1], rgba[2]), t->ptex.scale);
        const RGBColorSpace *cs = pbrt_colorspace_get(t->ptex.cs_id);
        return rgb_to_sampled_spec(cs, rgb, t->ptex.spec_type, swl);
    }
    }
    return spec_zero();
}

f32 pbrt_tex_eval_alpha(void *store_ctx, i32 alpha_tex_id, Vec2f uv, i32 face_index) {
    const PbrtTextureStore *store = (const PbrtTextureStore *)store_ctx;
    if (!store || alpha_tex_id < 0 || alpha_tex_id >= store->n_float) return 1.0f;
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
    f32 du = 0.5f * (c_fabsf(si->dudx) + c_fabsf(si->dudy));
    if (!(du > 0.0f) || !c_isfinitef(du)) du = 0.0005f;

    f32 dv = 0.5f * (c_fabsf(si->dvdx) + c_fabsf(si->dvdy));
    if (!(dv > 0.0f) || !c_isfinitef(dv)) dv = 0.0005f;

    PbrtTexEvalCtx u_ctx = base_ctx;
    u_ctx.p = v3_add(si->p, v3_scale(si->shading.dpdu, du));
    u_ctx.uv = vec2(si->uv.x + du, si->uv.y);

    PbrtTexEvalCtx v_ctx = base_ctx;
    v_ctx.p = v3_add(si->p, v3_scale(si->shading.dpdv, dv));
    v_ctx.uv = vec2(si->uv.x, si->uv.y + dv);

    f32 displace = pbrt_tex_eval_float(store, bump_tex_id, &base_ctx);
    f32 u_displace = pbrt_tex_eval_float(store, bump_tex_id, &u_ctx);
    f32 v_displace = pbrt_tex_eval_float(store, bump_tex_id, &v_ctx);

    Vec3f ns = v3_norm(si->shading.n);
    if (v3_len_sq(ns) == 0.0f) ns = v3_norm(si->n);

    /* Project shading tangents orthogonal to smooth shading normal so flat bump preserves shading.n */
    Vec3f base_dpdu = si->shading.dpdu;
    Vec3f base_dpdv = si->shading.dpdv;
    Vec3f p_du = v3_gram_schmidt(base_dpdu, ns);
    Vec3f p_dv = v3_gram_schmidt(base_dpdv, ns);
    if (v3_len_sq(v3_cross(p_du, p_dv)) > 1e-18f) {
        base_dpdu = p_du;
        base_dpdv = p_dv;
    }

    Vec3f dpdu = v3_add(v3_add(base_dpdu, v3_scale(ns, (u_displace - displace) / du)),
                        v3_scale(si->shading.dndu, displace));
    Vec3f dpdv = v3_add(v3_add(base_dpdv, v3_scale(ns, (v_displace - displace) / dv)),
                        v3_scale(si->shading.dndv, displace));

    Vec3f new_n = v3_cross(dpdu, dpdv);
    f32 n_len2 = v3_len_sq(new_n);
    if (n_len2 > 1e-24f) {
        new_n = v3_scale(new_n, 1.0f / c_sqrtf(n_len2));
        new_n = v3_face_forward(new_n, si->n);
        si->shading.n = new_n;
        si->shading.dpdu = dpdu;
        si->shading.dpdv = dpdv;
    }
}

void pbrt_normal_map(const PbrtMIPMap *normal_map, SurfaceInteraction *si) {
    if (!normal_map || !si) return;

    /* CRITICAL parity fix: direct level-0 Bilerp at (u, 1 - v), NEVER MIP-blurred! */
    Vec3f c = pbrt_mipmap_lookup_normal(normal_map, vec2(si->uv.x, 1.0f - si->uv.y));
    Vec3f ns_local = vec3(2.0f * c.x - 1.0f, 2.0f * c.y - 1.0f, 2.0f * c.z - 1.0f);
    if (v3_len_sq(ns_local) < 1e-12f) return;
    ns_local = v3_norm(ns_local);

    Vec3f ns_in = v3_norm(si->shading.n);
    if (v3_len_sq(ns_in) == 0.0f) ns_in = v3_norm(si->n);

    Vec3f u_tan = v3_gram_schmidt(si->shading.dpdu, ns_in);
    Frame f;
    if (v3_len_sq(u_tan) > 1e-12f) {
        u_tan = v3_norm(u_tan);
        f = frame_from_xz(u_tan, ns_in);
    } else {
        f = frame_from_z(ns_in);
    }

    Vec3f ns_world = v3_norm(frame_from_local(f, ns_local));
    ns_world = v3_face_forward(ns_world, si->n);

    f32 dpdu_len = v3_len(si->shading.dpdu);
    f32 dpdv_len = v3_len(si->shading.dpdv);
    Vec3f new_dpdu = v3_gram_schmidt(si->shading.dpdu, ns_world);
    if (v3_len_sq(new_dpdu) > 1e-12f) {
        new_dpdu = v3_scale(v3_norm(new_dpdu), dpdu_len > 0.0f ? dpdu_len : 1.0f);
    } else {
        Frame nf = frame_from_z(ns_world);
        new_dpdu = v3_scale(nf.x, dpdu_len > 0.0f ? dpdu_len : 1.0f);
    }
    Vec3f new_dpdv = v3_cross(ns_world, new_dpdu);
    if (v3_len_sq(new_dpdv) > 1e-12f)
        new_dpdv = v3_scale(v3_norm(new_dpdv), dpdv_len > 0.0f ? dpdv_len : 1.0f);

    si->shading.n = ns_world;
    si->shading.dpdu = new_dpdu;
    si->shading.dpdv = new_dpdv;
}
