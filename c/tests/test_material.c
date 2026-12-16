/*
 * tests/test_material.c — Zero-CRT Unit & Parity Tests for P4-M Materials System
 *
 * Verifies PbrtBSDF + all 13 PBRT-v4 materials + all 19-scene parity fixes:
 *   1. PbrtBSDF shading frame round-trip, world-space f/pdf/sample_f, Regularize
 *   2. Interface (PBRT_MAT_NONE / "none" / "") transparency & null BSDF
 *   3. Diffuse (default 0.5 + textured reflectance + clamping)
 *   4. DiffuseTransmission (CRITICAL default 0.25/0.25 + scale clamp + RT flags)
 *   5. Conductor (default Cu, explicit eta/k, CRITICAL reflectance->k remap, aniso TR)
 *   6. Dielectric (scalar eta, CRITICAL dispersive glass-BK7 + PWL + TerminateSecondary)
 *   7. ThinDielectric (constant & dispersive glass-BK7 + TerminateSecondary)
 *   8. CoatedDiffuse (CRITICAL textured roughness fix for sanmiguel/bistro + coating params)
 *   9. CoatedConductor (CRITICAL ce/=ieta, ck/=ieta relative IOR + reflectance remap)
 *  10. Hair (sigma_a, color/reflectance, eumelanin/pheomelanin, default brown, h=-1+2*v)
 *  11. Measured (RGL binary tensor file load + world-space sample/f/pdf consistency)
 *  12. Subsurface (Skin1 preset + reflectance/mfp SubsurfaceFromDiffuse + sigma + TabulatedBSSRDF)
 *  13. MixMaterial (single, nested 3-way conditional remap, v4 MurmurHash64A, SSS child, cycle guard)
 *  14. NormalMap (level-0 Bilerp) & BumpMap / Displacement shading frame perturbation + priority
 *  15. GBufferFilm AOV albedo evaluation (non-mutating swl/si)
 */
#include "sys/test_harness.h"
#include "sys/mem.h"
#include "core/vecmath.h"
#include "core/spectrum.h"
#include "core/bxdf.h"
#include "core/bssrdf.h"
#include "core/texture.h"
#include "scene/material.h"

/* ============================================================================
 * Test Helpers
 * ============================================================================ */

static SurfaceInteraction make_flat_si(Vec3f p, Vec2f uv, Vec3f wo) {
    SurfaceInteraction si;
    memset(&si, 0, sizeof(si));
    si.p = p;
    si.n = vec3(0.0f, 0.0f, 1.0f);
    si.wo = v3_norm(wo);
    si.uv = uv;
    si.dpdu = vec3(1.0f, 0.0f, 0.0f);
    si.dpdv = vec3(0.0f, 1.0f, 0.0f);
    si.shading.n = vec3(0.0f, 0.0f, 1.0f);
    si.shading.dpdu = vec3(1.0f, 0.0f, 0.0f);
    si.shading.dpdv = vec3(0.0f, 1.0f, 0.0f);
    si.material_id = -1;
    si.area_light_id = -1;
    si.medium_inside = -1;
    si.medium_outside = -1;
    return si;
}

static SurfaceInteraction make_tilted_si(Vec3f p, Vec2f uv, Vec3f ns, Vec3f dpdu, Vec3f wo) {
    SurfaceInteraction si = make_flat_si(p, uv, wo);
    ns = v3_norm(ns);
    dpdu = v3_norm(v3_gram_schmidt(dpdu, ns));
    Vec3f dpdv = v3_cross(ns, dpdu);
    si.n = ns;
    si.dpdu = dpdu;
    si.dpdv = dpdv;
    si.shading.n = ns;
    si.shading.dpdu = dpdu;
    si.shading.dpdv = dpdv;
    return si;
}

static void append_bytes(u8 *dst, usize *pos, const void *src, usize n) {
    memcpy(dst + *pos, src, n);
    *pos += n;
}

static MeasuredBxDFData *build_test_rgl_brdf(void) {
    f32 phi_i[1]     = { 0.0f };
    f32 theta_i[2]   = { 0.0f, PBRT_PI_OVER_2 };
    f32 wls[2]       = { 400.0f, 700.0f };
    f32 ndf[4]       = { 1.0f, 1.0f, 1.0f, 1.0f };
    f32 sigma[4]     = { 0.5f, 0.5f, 0.5f, 0.5f };
    f32 vndf[8]      = { 1, 2, 1, 2,  1, 2, 1, 2 };
    f32 lum[8]       = { 1, 1, 2, 2,  1, 1, 2, 2 };
    f32 spec_d[16];
    for (i32 i = 0; i < 16; ++i) spec_d[i] = 0.25f + 0.02f * (f32)i;
    u8 desc[4] = { 't', 'e', 's', 't' };
    u8 jac[1]  = { 1 };

    struct { const char *name; u16 ndim; u8 dtype; u64 shape[5]; const void *ptr; usize bytes; } flds[10] = {
        { "theta_i",     1, 10, {2},             theta_i, sizeof(theta_i) },
        { "phi_i",       1, 10, {1},             phi_i,   sizeof(phi_i)   },
        { "wavelengths", 1, 10, {2},             wls,     sizeof(wls)     },
        { "ndf",         2, 10, {2, 2},          ndf,     sizeof(ndf)     },
        { "sigma",       2, 10, {2, 2},          sigma,   sizeof(sigma)   },
        { "vndf",        4, 10, {1, 2, 2, 2},    vndf,    sizeof(vndf)    },
        { "luminance",   4, 10, {1, 2, 2, 2},    lum,     sizeof(lum)     },
        { "spectra",     5, 10, {1, 2, 2, 2, 2}, spec_d,  sizeof(spec_d)  },
        { "description", 1, 1,  {4},             desc,    sizeof(desc)    },
        { "jacobian",    1, 1,  {1},             jac,     sizeof(jac)     }
    };

    usize hdr_sz = 12 + 2 + 4;
    for (i32 i = 0; i < 10; ++i)
        hdr_sz += 2 + strlen(flds[i].name) + 2 + 1 + 8 + (usize)flds[i].ndim * 8;
    hdr_sz = (hdr_sz + 15u) & ~(usize)15u;

    usize data_off = hdr_sz;
    usize offsets[10];
    for (i32 i = 0; i < 10; ++i) {
        offsets[i] = data_off;
        data_off += (flds[i].bytes + 15u) & ~(usize)15u;
    }

    u8 *buf = (u8 *)sys_alloc_zero(data_off);
    usize pos = 0;
    const char magic[12] = "tensor_file";
    u8 ver[2] = { 1, 0 };
    u32 nf = 10;
    append_bytes(buf, &pos, magic, 12);
    append_bytes(buf, &pos, ver, 2);
    append_bytes(buf, &pos, &nf, 4);

    for (i32 i = 0; i < 10; ++i) {
        u16 nlen = (u16)strlen(flds[i].name);
        u64 off64 = (u64)offsets[i];
        append_bytes(buf, &pos, &nlen, 2);
        append_bytes(buf, &pos, flds[i].name, nlen);
        append_bytes(buf, &pos, &flds[i].ndim, 2);
        append_bytes(buf, &pos, &flds[i].dtype, 1);
        append_bytes(buf, &pos, &off64, 8);
        for (u16 d = 0; d < flds[i].ndim; ++d)
            append_bytes(buf, &pos, &flds[i].shape[d], 8);
        memcpy(buf + offsets[i], flds[i].ptr, flds[i].bytes);
    }

    MeasuredBxDFData *mdata = pbrt_measured_brdf_load_mem(buf, data_off);
    sys_free(buf);
    return mdata;
}

/* ============================================================================
 * 1. PbrtBSDF World<->Local Frame & Wrappers
 * ============================================================================ */

static void test_bsdf_frame_and_wrappers(void) {
    Vec3f ns = v3_norm(vec3(1.0f, 2.0f, 3.0f));
    Vec3f dpdu = vec3(1.0f, 0.0f, 0.0f);
    Vec3f wo_w = v3_norm(v3_add(ns, vec3(0.3f, -0.2f, 0.1f)));
    SurfaceInteraction si = make_tilted_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), ns, dpdu, wo_w);

    Frame f = pbrt_bsdf_shading_frame(&si);
    PbrtBSDF bsdf = pbrt_bsdf_init(f, pbrt_bxdf_diffuse(spec_splat(0.6f)));
    EXPECT_TRUE(pbrt_bsdf_valid(&bsdf));
    EXPECT_EQ_I64(pbrt_bsdf_flags(&bsdf), PBRT_BXDF_DIFFUSE_REFL);
    EXPECT_TRUE(!pbrt_bsdf_is_pure_delta(&bsdf));

    /* Local <-> world round-trip */
    Vec3f v_w = vec3(0.4f, -0.7f, 0.55f);
    Vec3f v_rt = pbrt_bsdf_from_local(&bsdf, pbrt_bsdf_to_local(&bsdf, v_w));
    EXPECT_NEAR_F32(v_rt.x, v_w.x, 1e-5f);
    EXPECT_NEAR_F32(v_rt.y, v_w.y, 1e-5f);
    EXPECT_NEAR_F32(v_rt.z, v_w.z, 1e-5f);

    /* Sample in world space and verify f & pdf match */
    SampledWavelengths swl = pbrt_swl_sample_visible(0.33f);
    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo_w, 0.4f, vec2(0.25f, 0.75f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(bs.valid);
    EXPECT_TRUE(v3_dot(bs.wi, ns) > 0.0f);
    EXPECT_NEAR_F32(v3_len(bs.wi), 1.0f, 1e-5f);

    SampledSpectrum fe = pbrt_bsdf_f(&bsdf, wo_w, bs.wi, PBRT_TRANSPORT_RADIANCE);
    f32 pe = pbrt_bsdf_pdf(&bsdf, wo_w, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    EXPECT_NEAR_F32(fe[0], 0.6f * PBRT_INV_PI, 1e-5f);
    EXPECT_NEAR_F32(bs.f[0], fe[0], 1e-5f);
    EXPECT_NEAR_F32(bs.pdf, pe, 1e-5f);
    EXPECT_NEAR_F32(pe, v3_dot(bs.wi, ns) * PBRT_INV_PI, 1e-5f);

    /* Transmission-only query on pure diffuse returns invalid / 0 */
    BSDFSample bt = pbrt_bsdf_sample_f(&bsdf, wo_w, 0.4f, vec2(0.25f, 0.75f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_TRANSMISSION, &swl);
    EXPECT_TRUE(!bt.valid);

    /* Regularize lifts smooth conductor to glossy [0.1, 0.3] */
    PbrtBSDF cbsdf = pbrt_bsdf_init(f, pbrt_bxdf_conductor_cu(tr_make(0.0f, 0.0f), &swl));
    EXPECT_TRUE(pbrt_bsdf_is_pure_delta(&cbsdf));
    pbrt_bsdf_regularize(&cbsdf);
    EXPECT_TRUE(!pbrt_bsdf_is_pure_delta(&cbsdf));
    EXPECT_NEAR_F32(cbsdf.bxdf.conductor.tr.alpha_x, 0.1f, 1e-6f);
    EXPECT_NEAR_F32(cbsdf.bxdf.conductor.tr.alpha_y, 0.1f, 1e-6f);
}

/* ============================================================================
 * 2. Interface (NONE), Name Parsing & Diffuse
 * ============================================================================ */

static void test_interface_and_diffuse(void) {
    PbrtMaterialKind k;
    EXPECT_TRUE(pbrt_material_kind_from_name("interface", &k) && k == PBRT_MAT_NONE);
    EXPECT_TRUE(pbrt_material_kind_from_name("none", &k) && k == PBRT_MAT_NONE);
    EXPECT_TRUE(pbrt_material_kind_from_name("", &k) && k == PBRT_MAT_NONE);
    EXPECT_TRUE(pbrt_material_kind_from_name("diffuse", &k) && k == PBRT_MAT_DIFFUSE);
    EXPECT_TRUE(pbrt_material_kind_from_name("diffusetransmission", &k) && k == PBRT_MAT_DIFFUSE_TRANSMISSION);
    EXPECT_TRUE(pbrt_material_kind_from_name("conductor", &k) && k == PBRT_MAT_CONDUCTOR);
    EXPECT_TRUE(pbrt_material_kind_from_name("dielectric", &k) && k == PBRT_MAT_DIELECTRIC);
    EXPECT_TRUE(pbrt_material_kind_from_name("thindielectric", &k) && k == PBRT_MAT_THIN_DIELECTRIC);
    EXPECT_TRUE(pbrt_material_kind_from_name("coateddiffuse", &k) && k == PBRT_MAT_COATED_DIFFUSE);
    EXPECT_TRUE(pbrt_material_kind_from_name("coatedconductor", &k) && k == PBRT_MAT_COATED_CONDUCTOR);
    EXPECT_TRUE(pbrt_material_kind_from_name("hair", &k) && k == PBRT_MAT_HAIR);
    EXPECT_TRUE(pbrt_material_kind_from_name("measured", &k) && k == PBRT_MAT_MEASURED);
    EXPECT_TRUE(pbrt_material_kind_from_name("subsurface", &k) && k == PBRT_MAT_SUBSURFACE);
    EXPECT_TRUE(pbrt_material_kind_from_name("mix", &k) && k == PBRT_MAT_MIX);
    EXPECT_TRUE(!pbrt_material_kind_from_name("unknown_mat", &k));

    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    i32 m_iface = pbrt_mat_add_interface(&ms);
    i32 m_diff_def = pbrt_mat_add_diffuse(&ms, -1);
    i32 t_hi = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(1.5f)); /* should clamp to 1.0 */
    i32 m_diff_clamped = pbrt_mat_add_diffuse(&ms, t_hi);

    EXPECT_TRUE(pbrt_material_is_transparent(&ms, m_iface));
    EXPECT_TRUE(!pbrt_material_is_transparent(&ms, m_diff_def));
    EXPECT_TRUE(!pbrt_material_has_subsurface(&ms, m_diff_def));

    SurfaceInteraction si = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    SampledWavelengths swl = pbrt_swl_sample_visible(0.25f);
    PbrtBSDF bsdf;
    bool has_sss = true;

    EXPECT_TRUE(!pbrt_material_eval_bsdf(&ms, &ts, m_iface, &si, &swl, true, 0.5f, &bsdf, nullptr, &has_sss));
    EXPECT_TRUE(!has_sss);
    EXPECT_TRUE(spec_is_zero(pbrt_material_eval_albedo(&ms, &ts, m_iface, &si, &swl)));

    /* Default diffuse = 0.5 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diff_def, &si, &swl, true, 0.5f, &bsdf, nullptr, &has_sss));
    EXPECT_TRUE(!has_sss);
    SampledSpectrum f0 = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, 1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(f0[0], 0.5f * PBRT_INV_PI, 1e-6f);
    SampledSpectrum alb0 = pbrt_material_eval_albedo(&ms, &ts, m_diff_def, &si, &swl);
    EXPECT_NEAR_F32(alb0[0], 0.5f, 1e-6f);

    /* Clamped diffuse = 1.0 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diff_clamped, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    SampledSpectrum f1 = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, 1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(f1[0], 1.0f * PBRT_INV_PI, 1e-6f);

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 3. DiffuseTransmission (CRITICAL 0.25/0.25 Default Parity + Scale Clamping)
 * ============================================================================ */

static void test_diffuse_transmission(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    /* Default reflectance=0.25, transmittance=0.25, scale=1.0 */
    i32 m_def = pbrt_mat_add_diffuse_transmission(&ms, -1, -1, 1.0f);

    /* Custom R=0.4, T=0.6 with scale=0.5 -> R_eff=0.2, T_eff=0.3 */
    i32 tr = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.4f));
    i32 tt = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.6f));
    i32 m_scaled = pbrt_mat_add_diffuse_transmission(&ms, tr, tt, 0.5f);

    /* Overscaled (scale=5.0) must clamp R and T to 1.0 */
    i32 m_clamp = pbrt_mat_add_diffuse_transmission(&ms, tr, tt, 5.0f);

    SurfaceInteraction si = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    PbrtBSDF bsdf;

    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_def, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_EQ_I64(pbrt_bsdf_flags(&bsdf), PBRT_BXDF_DIFFUSE_REFL | PBRT_BXDF_DIFFUSE_TRANS);
    SampledSpectrum fr = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, 1), PBRT_TRANSPORT_RADIANCE);
    SampledSpectrum ft = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(fr[0], 0.25f * PBRT_INV_PI, 1e-6f);
    EXPECT_NEAR_F32(ft[0], 0.25f * PBRT_INV_PI, 1e-6f);

    SampledSpectrum alb = pbrt_material_eval_albedo(&ms, &ts, m_def, &si, &swl);
    EXPECT_NEAR_F32(alb[0], 0.50f, 1e-6f);

    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_scaled, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    fr = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, 1), PBRT_TRANSPORT_RADIANCE);
    ft = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(fr[0], 0.2f * PBRT_INV_PI, 1e-6f);
    EXPECT_NEAR_F32(ft[0], 0.3f * PBRT_INV_PI, 1e-6f);

    /* Sample transmission-only flag */
    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, vec3(0, 0, 1), 0.1f, vec2(0.3f, 0.7f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_TRANSMISSION, &swl);
    EXPECT_TRUE(bs.valid && bs.wi.z < 0.0f && (bs.flags & PBRT_BXDF_TRANSMISSION));

    /* Overscaled clamp check */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_clamp, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    fr = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, 1), PBRT_TRANSPORT_RADIANCE);
    ft = pbrt_bsdf_f(&bsdf, vec3(0, 0, 1), vec3(0, 0, -1), PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(fr[0], 1.0f * PBRT_INV_PI, 1e-6f);
    EXPECT_NEAR_F32(ft[0], 1.0f * PBRT_INV_PI, 1e-6f);

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 4. Conductor (Default Cu, Explicit eta/k & CRITICAL Reflectance Remap)
 * ============================================================================ */

static void test_conductor(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    /* 1. Default copper (smooth specular) */
    i32 m_cu = pbrt_mat_add_conductor(&ms, -1, -1, -1, -1, -1, true);

    /* 2. Reflectance remap: R = 0.64 -> eta = 1, k = 2*0.8/0.6 = 8/3 */
    i32 t_r64 = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.64f));
    i32 m_refl = pbrt_mat_add_conductor(&ms, -1, -1, t_r64, -1, -1, true);

    /* 3. Reflectance = 1.0 (clamped to 0.9999 -> finite k, no NaN/Inf) */
    i32 t_r1 = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(1.0f));
    i32 m_refl1 = pbrt_mat_add_conductor(&ms, -1, -1, t_r1, -1, -1, true);

    /* 4. Explicit eta/k + anisotropic roughness (u=0.04 -> alpha=0.2, v=0.0 -> clamped to 1e-4) */
    i32 t_eta = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.2f));
    i32 t_k   = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(3.5f));
    i32 t_ru  = pbrt_tex_add_float_constant(&ts, 0.04f);
    i32 m_aniso = pbrt_mat_add_conductor(&ms, t_eta, t_k, -1, t_ru, -1, true);

    SurfaceInteraction si = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    SampledWavelengths swl = pbrt_swl_sample_visible(0.4f);
    PbrtBSDF bsdf;

    /* Default Cu */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_cu, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_EQ_I64(pbrt_bsdf_flags(&bsdf), PBRT_BXDF_SPECULAR_REFL);
    PbrtBxDF ref_cu = pbrt_bxdf_conductor_cu(tr_make(0.0f, 0.0f), &swl);
    EXPECT_NEAR_F32(bsdf.bxdf.conductor.eta[0], ref_cu.conductor.eta[0], 1e-5f);
    EXPECT_NEAR_F32(bsdf.bxdf.conductor.k[0], ref_cu.conductor.k[0], 1e-5f);

    /* Reflectance = 0.64 -> eta = 1, k = 2*sqrt(R)/sqrt(1-R) = 8/3 (satisfies k^2/(4+k^2) == R) */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_refl, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf.bxdf.conductor.eta[0], 1.0f, 1e-6f);
    EXPECT_NEAR_F32(bsdf.bxdf.conductor.k[0], 8.0f / 3.0f, 1e-5f);
    f32 k0 = bsdf.bxdf.conductor.k[0];
    EXPECT_NEAR_F32((k0 * k0) / (4.0f + k0 * k0), 0.64f, 1e-5f);
    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, vec3(0, 0, 1), 0.5f, vec2(0.5f, 0.5f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(bs.valid && bs.pdf == 1.0f && !spec_has_nan(bs.f));
    EXPECT_NEAR_F32(bs.f[0], pbrt_fr_complex_scalar(1.0f, 1.0f, k0), 1e-5f);
    EXPECT_NEAR_F32(bs.f[0], 0.64f, 1e-5f);

    /* Reflectance = 1.0 -> no NaN/Inf */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_refl1, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(!spec_has_nan(bsdf.bxdf.conductor.k) && c_isfinitef(bsdf.bxdf.conductor.k[0]));
    EXPECT_TRUE(bsdf.bxdf.conductor.k[0] > 100.0f);

    /* Anisotropic roughness: alpha_x = sqrt(0.04) = 0.2, alpha_y floored to 1e-4 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_aniso, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_EQ_I64(pbrt_bsdf_flags(&bsdf), PBRT_BXDF_GLOSSY_REFL);
    EXPECT_NEAR_F32(bsdf.bxdf.conductor.tr.alpha_x, 0.2f, 1e-6f);
    EXPECT_NEAR_F32(bsdf.bxdf.conductor.tr.alpha_y, 1e-4f, 1e-6f);

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 5. Dielectric & ThinDielectric (Scalar vs Dispersive glass-BK7 & PWL)
 * ============================================================================ */

static void test_dielectric_and_thin_dielectric(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    i32 t_r = pbrt_tex_add_float_constant(&ts, 0.09f); /* alpha = 0.3 */
    i32 m_diel_const = pbrt_mat_add_dielectric(&ms, pbrt_spec_constant(1.5f), -1, -1, true);
    i32 m_diel_rough = pbrt_mat_add_dielectric(&ms, pbrt_spec_constant(1.5f), t_r, t_r, true);
    i32 m_diel_bk7   = pbrt_mat_add_dielectric(&ms, pbrt_spec_named_by_name("glass-BK7"), -1, -1, true);

    static const f32 pwl_ior[4] = { 400.0f, 1.60f, 700.0f, 1.50f };
    i32 m_diel_pwl = pbrt_mat_add_dielectric(&ms, pbrt_spec_pwl(pwl_ior, 4, 1.0f, true), -1, -1, true);

    i32 m_thin_const = pbrt_mat_add_thin_dielectric(&ms, pbrt_spec_constant(1.5f));
    i32 m_thin_bk7   = pbrt_mat_add_thin_dielectric(&ms, pbrt_spec_named_by_name("glass-BK7"));

    SurfaceInteraction si = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), v3_norm(vec3(0.5f, 0.0f, 0.866f)));
    PbrtBSDF bsdf;

    /* Scalar Dielectric: secondary MUST remain alive! */
    SampledWavelengths swl_c = pbrt_swl_sample_visible(0.5f);
    EXPECT_TRUE(!swl_c.secondary_terminated);
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diel_const, &si, &swl_c, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(!swl_c.secondary_terminated);
    EXPECT_NEAR_F32(bsdf.bxdf.dielectric.eta, 1.5f, 1e-6f);
    EXPECT_TRUE(pbrt_bsdf_is_pure_delta(&bsdf));
    BSDFSample bs_t = pbrt_bsdf_sample_f(&bsdf, si.wo, 0.99f, vec2(0.5f, 0.5f),
                                         PBRT_TRANSPORT_RADIANCE, PBRT_RT_TRANSMISSION, &swl_c);
    EXPECT_TRUE(bs_t.valid && bs_t.wi.z < 0.0f && !swl_c.secondary_terminated);

    /* Rough Dielectric: glossy reflection + transmission */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diel_rough, &si, &swl_c, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(!pbrt_bsdf_is_pure_delta(&bsdf));
    EXPECT_NEAR_F32(bsdf.bxdf.dielectric.tr.alpha_x, 0.3f, 1e-5f);

    /* Dispersive glass-BK7 Dielectric: MUST terminate secondary & show dispersion! */
    SampledWavelengths swl_blue = pbrt_swl_sample_uniform(0.1f, 390.0f, 410.0f);
    swl_blue.lambda[0] = 400.0f;
    f32 orig_pdf0 = swl_blue.pdf[0];
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diel_bk7, &si, &swl_blue, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(swl_blue.secondary_terminated);
    EXPECT_NEAR_F32(swl_blue.pdf[0], orig_pdf0 * 0.25f, 1e-6f);
    EXPECT_NEAR_F32(swl_blue.pdf[1], 0.0f, 1e-6f);
    f32 eta_blue = bsdf.bxdf.dielectric.eta;

    SampledWavelengths swl_red = pbrt_swl_sample_uniform(0.1f, 690.0f, 710.0f);
    swl_red.lambda[0] = 700.0f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diel_bk7, &si, &swl_red, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(swl_red.secondary_terminated);
    f32 eta_red = bsdf.bxdf.dielectric.eta;
    EXPECT_TRUE(eta_blue > eta_red && eta_blue > 1.52f && eta_red > 1.50f && eta_red < 1.52f);

    /* Dispersive PWL Dielectric at 550 nm -> exact midpoint 1.55 + TerminateSecondary */
    SampledWavelengths swl_mid = pbrt_swl_sample_visible(0.5f);
    swl_mid.lambda[0] = 550.0f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diel_pwl, &si, &swl_mid, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(swl_mid.secondary_terminated);
    EXPECT_NEAR_F32(bsdf.bxdf.dielectric.eta, 1.55f, 1e-5f);

    /* ThinDielectric: constant vs dispersive */
    SampledWavelengths swl_tc = pbrt_swl_sample_visible(0.4f);
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_thin_const, &si, &swl_tc, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(!swl_tc.secondary_terminated);
    BSDFSample bst = pbrt_bsdf_sample_f(&bsdf, si.wo, 0.99f, vec2(0.5f, 0.5f),
                                        PBRT_TRANSPORT_RADIANCE, PBRT_RT_TRANSMISSION, &swl_tc);
    EXPECT_TRUE(bst.valid);
    EXPECT_NEAR_F32(bst.wi.x, -si.wo.x, 1e-5f);
    EXPECT_NEAR_F32(bst.wi.y, -si.wo.y, 1e-5f);
    EXPECT_NEAR_F32(bst.wi.z, -si.wo.z, 1e-5f);

    SampledWavelengths swl_tb = pbrt_swl_sample_visible(0.4f);
    swl_tb.lambda[0] = 450.0f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_thin_bk7, &si, &swl_tb, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_TRUE(swl_tb.secondary_terminated);
    EXPECT_TRUE(bsdf.bxdf.thin_dielectric.eta > 1.52f && bsdf.bxdf.thin_dielectric.eta < 1.54f);

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 6. CoatedDiffuse (CRITICAL Textured Roughness Fix!) & CoatedConductor
 * ============================================================================ */

static void test_coated_diffuse_and_conductor(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    /* Spatial checkerboard roughness texture: cell (0,0) = 0.0 (smooth), cell (1,0) = 0.36 (alpha=0.6) */
    i32 tf_smooth = pbrt_tex_add_float_constant(&ts, 0.0f);
    i32 tf_rough  = pbrt_tex_add_float_constant(&ts, 0.36f);
    i32 tf_check  = pbrt_tex_add_float_checkerboard2d(&ts, pbrt_map2d_uv(2.0f, 2.0f, 0.0f, 0.0f),
                                                      tf_smooth, tf_rough, PBRT_CHECKER_AA_NONE);
    i32 ts_refl   = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.7f));
    i32 tf_thick  = pbrt_tex_add_float_constant(&ts, 0.02f);
    i32 ts_alb    = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.1f));
    i32 tf_g      = pbrt_tex_add_float_constant(&ts, 0.25f);

    i32 m_cd = pbrt_mat_add_coated_diffuse(&ms, ts_refl, tf_check, tf_check, true,
                                           pbrt_spec_constant(1.5f), tf_thick, ts_alb, tf_g,
                                           10, 1, true);

    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    PbrtBSDF bsdf_smooth, bsdf_rough;

    /* Tile (0,0) at uv=(0.25, 0.25): floor(0.5)+floor(0.5) = 0 -> smooth */
    SurfaceInteraction si0 = make_flat_si(vec3(0, 0, 0), vec2(0.25f, 0.25f), v3_norm(vec3(0.3f, 0.0f, 0.95f)));
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_cd, &si0, &swl, true, 0.5f, &bsdf_smooth, nullptr, nullptr));
    EXPECT_TRUE(tr_is_smooth(bsdf_smooth.bxdf.layered.top_tr));
    EXPECT_NEAR_F32(bsdf_smooth.bxdf.layered.thickness, 0.02f, 1e-6f);
    EXPECT_NEAR_F32(bsdf_smooth.bxdf.layered.albedo[0], 0.1f, 1e-6f);
    EXPECT_NEAR_F32(bsdf_smooth.bxdf.layered.g, 0.25f, 1e-6f);
    EXPECT_NEAR_F32(bsdf_smooth.bxdf.layered.bottom_r_or_eta[0], 0.7f, 1e-6f);

    /* Tile (1,0) at uv=(0.75, 0.25): floor(1.5)+floor(0.5) = 1 -> rough (alpha=sqrt(0.36)=0.6) */
    SurfaceInteraction si1 = make_flat_si(vec3(0, 0, 0), vec2(0.75f, 0.25f), v3_norm(vec3(0.3f, 0.0f, 0.95f)));
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_cd, &si1, &swl, true, 0.5f, &bsdf_rough, nullptr, nullptr));
    EXPECT_TRUE(!tr_is_smooth(bsdf_rough.bxdf.layered.top_tr));
    EXPECT_NEAR_F32(bsdf_rough.bxdf.layered.top_tr.alpha_x, 0.6f, 1e-5f);
    EXPECT_NEAR_F32(bsdf_rough.bxdf.layered.top_tr.alpha_y, 0.6f, 1e-5f);

    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf_rough, si1.wo, 0.3f, vec2(0.4f, 0.6f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(bs.valid && bs.pdf > 0.0f && !spec_has_nan(bs.f));

    /* CoatedConductor: explicit eta=3.0, k=4.5 under ieta=1.5 -> relative (2.0, 3.0) */
    i32 ts_ce = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(3.0f));
    i32 ts_ck = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(4.5f));
    i32 tf_cr = pbrt_tex_add_float_constant(&ts, 0.16f); /* alpha = 0.4 */
    i32 m_cc = pbrt_mat_add_coated_conductor(&ms, tf_check, tf_check, pbrt_spec_constant(1.5f),
                                             tf_cr, tf_cr, ts_ce, ts_ck, -1,
                                             true, -1, -1, -1, 10, 1, true);

    PbrtBSDF bsdf_cc;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_cc, &si1, &swl, true, 0.5f, &bsdf_cc, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.top_eta, 1.5f, 1e-6f);
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.top_tr.alpha_x, 0.6f, 1e-5f);
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.bottom_tr.alpha_x, 0.4f, 1e-5f);
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.bottom_r_or_eta[0], 2.0f, 1e-5f);
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.bottom_k[0], 3.0f, 1e-5f);
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.thickness, 0.01f, 1e-6f);

    /* CoatedConductor via reflectance remap (R=0.64 -> eta=1, k=8/3, divided by ieta=2.0 -> 0.5, 4/3) */
    i32 ts_r64 = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.64f));
    i32 m_cc_ref = pbrt_mat_add_coated_conductor(&ms, -1, -1, pbrt_spec_constant(2.0f),
                                                 tf_cr, tf_cr, -1, -1, ts_r64,
                                                 true, -1, -1, -1, 10, 1, true);
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_cc_ref, &si1, &swl, true, 0.5f, &bsdf_cc, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.bottom_r_or_eta[0], 0.5f, 1e-5f);
    EXPECT_NEAR_F32(bsdf_cc.bxdf.layered.bottom_k[0], (8.0f / 3.0f) * 0.5f, 1e-5f);

    BSDFSample bs_cc = pbrt_bsdf_sample_f(&bsdf_cc, si1.wo, 0.5f, vec2(0.3f, 0.7f),
                                          PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(bs_cc.valid && bs_cc.pdf > 0.0f && !spec_has_nan(bs_cc.f));

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 7. Hair Material (sigma_a / color / melanin / default + h = -1 + 2*uv.y)
 * ============================================================================ */

static void test_hair(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    i32 ts_zero = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.0f));
    i32 ts_col  = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.35f));
    i32 tf_eum  = pbrt_tex_add_float_constant(&ts, 0.8f);
    i32 tf_phe  = pbrt_tex_add_float_constant(&ts, 0.4f);
    i32 tf_bn   = pbrt_tex_add_float_constant(&ts, 0.25f);

    i32 m_hair_sa  = pbrt_mat_add_hair(&ms, ts_zero, -1, -1, -1, -1, -1, -1, -1);
    i32 m_hair_col = pbrt_mat_add_hair(&ms, -1, ts_col, -1, -1, -1, -1, tf_bn, -1);
    i32 m_hair_mel = pbrt_mat_add_hair(&ms, -1, -1, tf_eum, tf_phe, -1, -1, -1, -1);
    i32 m_hair_def = pbrt_mat_add_hair(&ms, -1, -1, -1, -1, -1, -1, -1, -1);

    SampledWavelengths swl = pbrt_swl_sample_visible(0.45f);
    SurfaceInteraction si = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.75f), v3_norm(vec3(0.2f, 0.3f, 0.93f)));
    PbrtBSDF bsdf;

    /* 1. Explicit sigma_a = 0 & h = -1 + 2*0.75 = +0.5 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_sa, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf.bxdf.hair.h, 0.5f, 1e-6f);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.eta, 1.55f, 1e-6f);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.beta_m, 0.3f, 1e-6f);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.beta_n, 0.3f, 1e-6f);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.sigma_a[0], 0.0f, 1e-6f);

    /* Verify h = -1 + 2*v at v=0.0, 0.25, 1.0 */
    si.uv.y = 0.0f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_sa, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf.bxdf.hair.h, -1.0f, 1e-6f);
    si.uv.y = 0.25f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_sa, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf.bxdf.hair.h, -0.5f, 1e-6f);
    si.uv.y = 1.0f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_sa, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(bsdf.bxdf.hair.h, 1.0f, 1e-6f);

    /* 2. Color/reflectance mode */
    si.uv.y = 0.4f;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_col, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    SampledSpectrum expected_col_sa = pbrt_hair_sigma_a_from_reflectance(spec_splat(0.35f), 0.25f);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.sigma_a[0], expected_col_sa[0], 1e-5f);

    /* 3. Eumelanin/pheomelanin mode */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_mel, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    SampledSpectrum expected_mel_sa = pbrt_hair_sigma_a_from_concentration(0.8f, 0.4f, &swl);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.sigma_a[0], expected_mel_sa[0], 1e-5f);

    /* 4. Default brown hair (ce=1.3, cp=0.0) + sampling check */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_hair_def, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    SampledSpectrum expected_def_sa = pbrt_hair_sigma_a_from_concentration(1.3f, 0.0f, &swl);
    EXPECT_NEAR_F32(bsdf.bxdf.hair.sigma_a[0], expected_def_sa[0], 1e-5f);
    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, si.wo, 0.37f, vec2(0.41f, 0.63f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(bs.valid && bs.pdf > 0.0f && !spec_has_nan(bs.f));

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 8. Measured Material (RGL Binary Tensor File)
 * ============================================================================ */

static void test_measured(void) {
    MeasuredBxDFData *mdata = build_test_rgl_brdf();
    EXPECT_TRUE(mdata != nullptr);
    if (!mdata) return;

    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    i32 m_meas = pbrt_mat_add_measured(&ms, mdata, true);
    Vec3f ns = v3_norm(vec3(0.0f, 1.0f, 1.0f));
    Vec3f wo_w = v3_norm(v3_add(ns, vec3(0.25f, 0.0f, 0.1f)));
    SurfaceInteraction si = make_tilted_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), ns, vec3(1, 0, 0), wo_w);
    SampledWavelengths swl = pbrt_swl_sample_visible(0.42f);
    PbrtBSDF bsdf;

    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_meas, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_EQ_I64(pbrt_bsdf_flags(&bsdf), PBRT_BXDF_GLOSSY_REFL);

    BSDFSample bs = pbrt_bsdf_sample_f(&bsdf, wo_w, 0.5f, vec2(0.37f, 0.61f),
                                       PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL, &swl);
    EXPECT_TRUE(bs.valid && bs.pdf > 0.0f && !spec_has_nan(bs.f));
    f32 pe = pbrt_bsdf_pdf(&bsdf, wo_w, bs.wi, PBRT_TRANSPORT_RADIANCE, PBRT_RT_ALL);
    SampledSpectrum fe = pbrt_bsdf_f(&bsdf, wo_w, bs.wi, PBRT_TRANSPORT_RADIANCE);
    EXPECT_NEAR_F32(pe, bs.pdf, 1e-3f);
    EXPECT_NEAR_F32(fe[0], bs.f[0], 1e-3f);

    /* Store owns mdata and frees cleanly on destroy */
    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 9. Subsurface (Skin1 Preset, Reflectance/MFP SubsurfaceFromDiffuse, Sigma, BSSRDF)
 * ============================================================================ */

static void test_subsurface(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    /* 1. Named preset: Skin1 with scale=1.0, eta=1.33 */
    i32 m_skin1 = pbrt_mat_add_subsurface_preset(&ms, "Skin1", 1.0f, 1.33f, -1, -1, true);
    EXPECT_TRUE(pbrt_material_has_subsurface(&ms, m_skin1));
    const PbrtMaterial *mp_skin1 = pbrt_mat_store_get(&ms, m_skin1);
    EXPECT_TRUE(mp_skin1 != nullptr && mp_skin1->subsurface.table != nullptr);
    EXPECT_NEAR_F32(mp_skin1->subsurface.g, 0.0f, 1e-6f);
    EXPECT_TRUE(mp_skin1->subsurface.table == pbrt_bssrdf_table_get(0.0f, 1.33f));

    /* 2. Reflectance + MFP mode (SubsurfaceFromDiffuse) */
    i32 ts_r = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.65f));
    i32 ts_mfp = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.5f));
    i32 m_diff_sss = pbrt_mat_add_subsurface_diffuse(&ms, ts_r, ts_mfp, 2.0f, 0.0f, 1.33f, -1, -1, true);

    /* 3. Explicit sigma_a + sigma_s mode with scale=10.0 */
    i32 ts_sa = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.05f));
    i32 ts_ss = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.95f));
    i32 m_sig_sss = pbrt_mat_add_subsurface_sigma(&ms, ts_sa, ts_ss, 10.0f, 0.2f, 1.4f, -1, -1, true);

    SurfaceInteraction si = make_flat_si(vec3(1, 2, 3), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    PbrtBSDF bsdf;
    TabulatedBSSRDF bssrdf;
    bool has_sss = false;

    /* Evaluate Skin1 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_skin1, &si, &swl, true, 0.5f, &bsdf, &bssrdf, &has_sss));
    EXPECT_TRUE(has_sss);
    EXPECT_EQ_I64(bsdf.bxdf.kind, PBRT_BXDF_KIND_DIELECTRIC);
    EXPECT_NEAR_F32(bsdf.bxdf.dielectric.eta, 1.33f, 1e-6f);

    SampledSpectrum ref_sa, ref_ss;
    EXPECT_TRUE(pbrt_subsurface_preset_sample("Skin1", 1.0f, &swl, &ref_sa, &ref_ss));
    EXPECT_NEAR_F32(bssrdf.sigma_t[0], ref_sa[0] + ref_ss[0], 1e-5f);
    EXPECT_NEAR_F32(bssrdf.rho[0], ref_ss[0] / (ref_sa[0] + ref_ss[0]), 1e-5f);
    SampledSpectrum sr = pbrt_bssrdf_eval_sr(&bssrdf, 0.1f);
    EXPECT_TRUE(sr[0] > 0.0f && !spec_has_nan(sr));

    /* Standalone pbrt_material_get_bssrdf matches */
    TabulatedBSSRDF bssrdf2;
    EXPECT_TRUE(pbrt_material_get_bssrdf(&ms, &ts, m_skin1, &si, &swl, &bssrdf2));
    EXPECT_NEAR_F32(bssrdf2.sigma_t[0], bssrdf.sigma_t[0], 1e-6f);
    EXPECT_NEAR_F32(bssrdf2.rho[0], bssrdf.rho[0], 1e-6f);

    /* Evaluate reflectance + mfp: mfp*scale = 0.5*2.0 = 1.0 -> sigma_t = 1.0, rho_eff(rho) = 0.65 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_diff_sss, &si, &swl, true, 0.5f, &bsdf, &bssrdf, &has_sss));
    EXPECT_TRUE(has_sss);
    EXPECT_NEAR_F32(bssrdf.sigma_t[0], 1.0f, 1e-4f);
    f32 rho_eff = pbrt_bssrdf_eval_rho_eff(bssrdf.table, bssrdf.rho[0]);
    EXPECT_NEAR_F32(rho_eff, 0.65f, 1e-3f);

    /* Evaluate explicit sigma_a + sigma_s: sigma_t = (0.05+0.95)*10 = 10.0, rho = 0.95 */
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_sig_sss, &si, &swl, true, 0.5f, &bsdf, &bssrdf, &has_sss));
    EXPECT_TRUE(has_sss);
    EXPECT_NEAR_F32(bssrdf.eta, 1.4f, 1e-6f);
    EXPECT_NEAR_F32(bssrdf.sigma_t[0], 10.0f, 1e-4f);
    EXPECT_NEAR_F32(bssrdf.rho[0], 0.95f, 1e-4f);

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 10. Nested MixMaterial (Remapped u_mix, Deterministic Hash, SSS Child & Cycle)
 * ============================================================================ */

static void test_mix_material(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    i32 t_rA = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.2f));
    i32 t_rB = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.5f));
    i32 t_rC = pbrt_tex_add_spec_constant(&ts, pbrt_spec_constant(0.8f));
    i32 mA = pbrt_mat_add_diffuse(&ms, t_rA);
    i32 mB = pbrt_mat_add_diffuse(&ms, t_rB);
    i32 mC = pbrt_mat_add_diffuse(&ms, t_rC);

    i32 tf_0   = pbrt_tex_add_float_constant(&ts, 0.0f);
    i32 tf_1   = pbrt_tex_add_float_constant(&ts, 1.0f);
    i32 tf_04  = pbrt_tex_add_float_constant(&ts, 0.4f);
    i32 tf_025 = pbrt_tex_add_float_constant(&ts, 0.25f);

    i32 mix_0 = pbrt_mat_add_mix(&ms, mA, mB, tf_0);
    i32 mix_1 = pbrt_mat_add_mix(&ms, mA, mB, tf_1);

    /* Nested 3-way: Inner = (1-0.4)*A + 0.4*B; Outer = (1-0.25)*Inner + 0.25*C
     * Exact weights: P(A) = 0.45, P(B) = 0.30, P(C) = 0.25 */
    i32 mix_inner = pbrt_mat_add_mix(&ms, mA, mB, tf_04);
    i32 mix_outer = pbrt_mat_add_mix(&ms, mix_inner, mC, tf_025);

    SurfaceInteraction si = make_flat_si(vec3(1.0f, 2.0f, 3.0f), vec2(0.5f, 0.5f), vec3(0, 0, 1));

    /* Extreme amounts 0 and 1 */
    EXPECT_EQ_I64(pbrt_material_resolve_mix(&ms, &ts, mix_0, &si, 0.1f), mA);
    EXPECT_EQ_I64(pbrt_material_resolve_mix(&ms, &ts, mix_0, &si, 0.9f), mA);
    EXPECT_EQ_I64(pbrt_material_resolve_mix(&ms, &ts, mix_1, &si, 0.1f), mB);
    EXPECT_EQ_I64(pbrt_material_resolve_mix(&ms, &ts, mix_1, &si, 0.9f), mB);

    /* Nested 3-way empirical distribution with single uniform u_mix */
    i32 cntA = 0, cntB = 0, cntC = 0;
    const i32 N = 10000;
    for (i32 i = 0; i < N; ++i) {
        f32 u = ((f32)i + 0.5f) / (f32)N;
        i32 r = pbrt_material_resolve_mix(&ms, &ts, mix_outer, &si, u);
        if (r == mA) ++cntA;
        else if (r == mB) ++cntB;
        else if (r == mC) ++cntC;
    }
    EXPECT_NEAR_F32((f32)cntA / (f32)N, 0.45f, 0.005f);
    EXPECT_NEAR_F32((f32)cntB / (f32)N, 0.30f, 0.005f);
    EXPECT_NEAR_F32((f32)cntC / (f32)N, 0.25f, 0.005f);

    /* Deterministic v4 hash mode (u_mix < 0) */
    i32 h1 = pbrt_material_resolve_mix(&ms, &ts, mix_outer, &si, -1.0f);
    i32 h2 = pbrt_material_resolve_mix(&ms, &ts, mix_outer, &si, -1.0f);
    EXPECT_EQ_I64(h1, h2);

    i32 hcA = 0, hcB = 0, hcC = 0;
    for (i32 i = 0; i < N; ++i) {
        SurfaceInteraction si_p = si;
        si_p.p = vec3((f32)i * 0.0137f, (f32)(i % 97) * 0.19f, (f32)(i % 31) * 0.41f);
        i32 r = pbrt_material_resolve_mix(&ms, &ts, mix_outer, &si_p, -1.0f);
        if (r == mA) ++hcA;
        else if (r == mB) ++hcB;
        else if (r == mC) ++hcC;
    }
    EXPECT_NEAR_F32((f32)hcA / (f32)N, 0.45f, 0.02f);
    EXPECT_NEAR_F32((f32)hcB / (f32)N, 0.30f, 0.02f);
    EXPECT_NEAR_F32((f32)hcC / (f32)N, 0.25f, 0.02f);

    /* Mix with Subsurface child */
    i32 m_sss = pbrt_mat_add_subsurface_preset(&ms, "Marble", 1.0f, 1.5f, -1, -1, true);
    i32 mix_sss = pbrt_mat_add_mix(&ms, mA, m_sss, -1); /* default amount = 0.5 */
    EXPECT_TRUE(pbrt_material_has_subsurface(&ms, mix_sss));

    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    PbrtBSDF bsdf;
    TabulatedBSSRDF bssrdf;
    bool has_sss = false;

    /* u_mix = 0.8 > 0.5 -> picks mA (diffuse, NO bssrdf) */
    SurfaceInteraction si_a = si;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, mix_sss, &si_a, &swl, true, 0.8f, &bsdf, &bssrdf, &has_sss));
    EXPECT_EQ_I64(si_a.material_id, mA);
    EXPECT_TRUE(!has_sss);

    /* u_mix = 0.2 <= 0.5 -> picks m_sss (subsurface, HAS bssrdf) */
    SurfaceInteraction si_s = si;
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, mix_sss, &si_s, &swl, true, 0.2f, &bsdf, &bssrdf, &has_sss));
    EXPECT_EQ_I64(si_s.material_id, m_sss);
    EXPECT_TRUE(has_sss);

    /* Cycle guard: self-referential mix must terminate safely */
    i32 m_cyc = pbrt_mat_add_mix(&ms, 0, 0, -1);
    PbrtMaterial *mc = pbrt_mat_store_get_mut(&ms, m_cyc);
    mc->mix.mat_id[0] = m_cyc;
    mc->mix.mat_id[1] = m_cyc;
    EXPECT_EQ_I64(pbrt_material_resolve_mix(&ms, &ts, m_cyc, &si, 0.5f), m_cyc);
    EXPECT_TRUE(!pbrt_material_eval_bsdf(&ms, &ts, m_cyc, &si, &swl, true, 0.5f, &bsdf, nullptr, nullptr));

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 11. BumpMap, Displacement & NormalMap Shading Frame Perturbation + Priority
 * ============================================================================ */

static void test_bump_and_normal_maps(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    /* 1. Bump map: linear ramp h(u, v) = u -> dh/du = 1, dh/dv = 0
     *    dpdu' = (1, 0, 1), dpdv' = (0, 1, 0) -> ns' = norm((-1, 0, 1)) */
    i32 tf_ramp = pbrt_tex_add_float_bilerp(&ts, pbrt_map2d_uv(1.0f, 1.0f, 0.0f, 0.0f),
                                            0.0f, 0.0f, 1.0f, 1.0f);
    i32 m_bump = pbrt_mat_add_diffuse(&ms, -1);
    pbrt_mat_set_maps(&ms, m_bump, -1, tf_ramp, -1);

    /* Also test displacement_tex_id fallback when bump_tex_id == -1 */
    i32 m_disp = pbrt_mat_add_diffuse(&ms, -1);
    pbrt_mat_set_maps(&ms, m_disp, -1, -1, tf_ramp);

    /* 2. Normal map: constant tangent-space normal (+0.5, 0.0, +0.8660254)
     *    encoded in [0,1] as (0.75, 0.5, 0.9330127) */
    CImage nimg = { 0 };
    nimg.width = 4;
    nimg.height = 4;
    nimg.n_channels = 3;
    nimg.fmt = CIMG_FMT_FLOAT;
    nimg.pixels_f32 = (f32 *)sys_alloc(4u * 4u * 3u * sizeof(f32));
    for (i32 i = 0; i < 16; ++i) {
        nimg.pixels_f32[3 * i + 0] = 0.75f;
        nimg.pixels_f32[3 * i + 1] = 0.50f;
        nimg.pixels_f32[3 * i + 2] = 0.9330127f;
    }
    PbrtMIPMap mm;
    PbrtMIPMapOptions opt = pbrt_mipmap_options_default();
    opt.encoding = CIMG_ENC_LINEAR;
    EXPECT_TRUE(pbrt_mipmap_init_from_image(&mm, &nimg, opt));
    sys_free(nimg.pixels_f32);
    i32 nmap_id = pbrt_tex_store_add_mipmap(&ts, mm);

    i32 m_nmap = pbrt_mat_add_diffuse(&ms, -1);
    pbrt_mat_set_maps(&ms, m_nmap, nmap_id, -1, -1);

    /* 3. Priority check: BOTH normal_map_id and bump_tex_id set -> normal_map wins */
    i32 m_both = pbrt_mat_add_diffuse(&ms, -1);
    pbrt_mat_set_maps(&ms, m_both, nmap_id, tf_ramp, -1);

    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    PbrtBSDF bsdf;
    const f32 inv_sqrt2 = 0.70710678f;

    /* Bump via bump_tex_id */
    SurfaceInteraction si_b = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_bump, &si_b, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(si_b.shading.n.x, -inv_sqrt2, 1e-3f);
    EXPECT_NEAR_F32(si_b.shading.n.y, 0.0f, 1e-3f);
    EXPECT_NEAR_F32(si_b.shading.n.z, inv_sqrt2, 1e-3f);
    EXPECT_NEAR_F32(bsdf.shading_frame.z.x, -inv_sqrt2, 1e-3f);
    EXPECT_NEAR_F32(bsdf.shading_frame.z.z, inv_sqrt2, 1e-3f);

    /* Bump via displacement_tex_id */
    SurfaceInteraction si_d = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_disp, &si_d, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(si_d.shading.n.x, -inv_sqrt2, 1e-3f);
    EXPECT_NEAR_F32(si_d.shading.n.z, inv_sqrt2, 1e-3f);

    /* Normal map tilts toward +X (+0.5, 0, +0.866) */
    SurfaceInteraction si_n = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_nmap, &si_n, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(si_n.shading.n.x, 0.5f, 1e-3f);
    EXPECT_NEAR_F32(si_n.shading.n.y, 0.0f, 1e-3f);
    EXPECT_NEAR_F32(si_n.shading.n.z, 0.8660254f, 1e-3f);
    EXPECT_NEAR_F32(bsdf.shading_frame.z.x, 0.5f, 1e-3f);

    /* Both set: normal map wins (+0.5, NOT -0.707) */
    SurfaceInteraction si_both = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    EXPECT_TRUE(pbrt_material_eval_bsdf(&ms, &ts, m_both, &si_both, &swl, true, 0.5f, &bsdf, nullptr, nullptr));
    EXPECT_NEAR_F32(si_both.shading.n.x, 0.5f, 1e-3f);
    EXPECT_NEAR_F32(si_both.shading.n.z, 0.8660254f, 1e-3f);

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * 12. GBufferFilm AOV Albedo Non-Mutation Check
 * ============================================================================ */

static void test_albedo_non_mutating(void) {
    PbrtTextureStore ts;
    pbrt_tex_store_init(&ts);
    PbrtMaterialStore ms;
    pbrt_mat_store_init(&ms);

    i32 m_bk7 = pbrt_mat_add_dielectric(&ms, pbrt_spec_named_by_name("glass-BK7"), -1, -1, true);
    i32 m_cu  = pbrt_mat_add_conductor(&ms, -1, -1, -1, -1, -1, true);

    SurfaceInteraction si = make_flat_si(vec3(0, 0, 0), vec2(0.5f, 0.5f), vec3(0, 0, 1));
    SampledWavelengths swl = pbrt_swl_sample_visible(0.5f);
    EXPECT_TRUE(!swl.secondary_terminated);

    SampledSpectrum alb_bk7 = pbrt_material_eval_albedo(&ms, &ts, m_bk7, &si, &swl);
    EXPECT_TRUE(!swl.secondary_terminated); /* MUST NOT mutate caller's swl! */
    EXPECT_TRUE(alb_bk7[0] > 0.3f && !spec_has_nan(alb_bk7));

    SampledSpectrum alb_cu = pbrt_material_eval_albedo(&ms, &ts, m_cu, &si, &swl);
    EXPECT_TRUE(alb_cu[0] > 0.3f && alb_cu[0] <= 1.0f && !spec_has_nan(alb_cu));

    pbrt_mat_store_destroy(&ms);
    pbrt_tex_store_destroy(&ts);
}

/* ============================================================================
 * Main Entry Point (Zero-CRT c_main)
 * ============================================================================ */

int c_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    c_printf("=== P4-M C23 Materials System Unit & Parity Test Suite ===\n");
    TEST_RUN(bsdf_frame_and_wrappers);
    TEST_RUN(interface_and_diffuse);
    TEST_RUN(diffuse_transmission);
    TEST_RUN(conductor);
    TEST_RUN(dielectric_and_thin_dielectric);
    TEST_RUN(coated_diffuse_and_conductor);
    TEST_RUN(hair);
    TEST_RUN(measured);
    TEST_RUN(subsurface);
    TEST_RUN(mix_material);
    TEST_RUN(bump_and_normal_maps);
    TEST_RUN(albedo_non_mutating);
    c_printf("=== Summary: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
