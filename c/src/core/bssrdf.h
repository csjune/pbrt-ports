/*
 * core/bssrdf.h — Exact pbrt-v4 100x64 TabulatedBSSRDF, Beam Diffusion Table Cache & Presets
 * Zero-CRT freestanding C23 matching pbrt-v4 & pbrt-ll parity.
 */
#ifndef PBRT_CORE_BSSRDF_H
#define PBRT_CORE_BSSRDF_H

#include "core/vecmath.h"
#include "core/sampling.h"
#include "core/spectrum.h"
#include "core/bxdf.h"

#define PBRT_BSSRDF_N_RHO    100
#define PBRT_BSSRDF_N_RADIUS 64

/* ============================================================================
 * 100x64 Tabulated Beam-Diffusion BSSRDF Table & Thread-Safe Cache Pool
 * ============================================================================ */

typedef struct BSSRDFTable {
    f32 g;
    f32 eta;
    f32 rho_samples[PBRT_BSSRDF_N_RHO];
    f32 radius_samples[PBRT_BSSRDF_N_RADIUS];
    f32 profile[PBRT_BSSRDF_N_RHO * PBRT_BSSRDF_N_RADIUS];
    f32 rho_eff[PBRT_BSSRDF_N_RHO];
    f32 profile_cdf[PBRT_BSSRDF_N_RHO * PBRT_BSSRDF_N_RADIUS];
} BSSRDFTable;

f32  pbrt_beam_diffusion_ms(f32 sigma_s, f32 sigma_a, f32 g, f32 eta, f32 r);
f32  pbrt_beam_diffusion_ss(f32 sigma_s, f32 sigma_a, f32 g, f32 eta, f32 r);
void pbrt_compute_beam_diffusion_bssrdf(f32 g, f32 eta, BSSRDFTable *tbl);

/* Thread-safe global cache pool keyed by (g, eta) */
const BSSRDFTable *pbrt_bssrdf_table_get(f32 g, f32 eta);

/* Effective diffuse reflectance rho_eff(rho) and inverse SubsurfaceFromDiffuse */
f32  pbrt_bssrdf_eval_rho_eff(const BSSRDFTable *tbl, f32 rho);
void pbrt_subsurface_from_diffuse(const BSSRDFTable *tbl, SampledSpectrum rho_eff,
                                  SampledSpectrum mfp,
                                  SampledSpectrum *out_sigma_a,
                                  SampledSpectrum *out_sigma_s);

/* ============================================================================
 * Measured Subsurface Presets (Jensen 2001 + Narasimhan 2006, mm^-1)
 * ============================================================================ */

typedef struct SubsurfacePreset {
    const char *name;
    Vec3f       sigma_prime_s; /* mm^-1 */
    Vec3f       sigma_a;       /* mm^-1 */
} SubsurfacePreset;

const SubsurfacePreset *pbrt_find_subsurface_preset(const char *name);
bool pbrt_subsurface_preset_sample(const char *name, f32 scale, const SampledWavelengths *swl,
                                   SampledSpectrum *out_sigma_a, SampledSpectrum *out_sigma_s);

/* ============================================================================
 * TabulatedBSSRDF & Generic BVH Probe Callback Interface
 * ============================================================================ */

typedef struct TabulatedBSSRDF {
    Vec3f              po;
    Vec3f              wo;
    Vec3f              ns;
    f32                eta;
    SampledSpectrum    sigma_t;
    SampledSpectrum    rho;
    const BSSRDFTable *table;
    i32                rho_offset[4];
    f32                rho_weights[4][4];
    f32                rho_eff[4];
} TabulatedBSSRDF;

typedef struct BSSRDFProbeHit {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec3f ns;
    Vec3f dpdu, dpdv;
    Vec3f dpdus, dpdvs;
    f32   t;
} BSSRDFProbeHit;

typedef struct BSSRDFSample {
    SampledSpectrum Sp;
    SampledSpectrum pdf; /* 4-wavelength PDF for hero-wavelength r_u MIS */
    PbrtBxDF        Sw;  /* NormalizedFresnelBxDF(eta) */
    BSSRDFProbeHit  hit;
    bool            valid;
} BSSRDFSample;

/*
 * Generic BVH probe-ray callback: intersects segment [p0, p1] against geometry
 * sharing the BSSRDF's material, selects one uniform hit using u, returns total count.
 */
typedef u64 (*PbrtBSSRDFProbeFn)(void *ctx, Vec3f p0, Vec3f p1,
                                 BSSRDFProbeHit *hit, f32 u);

void            pbrt_bssrdf_init(TabulatedBSSRDF *b, Vec3f po, Vec3f ns, Vec3f wo, f32 eta,
                                 SampledSpectrum sigma_a, SampledSpectrum sigma_s,
                                 const BSSRDFTable *tbl);
SampledSpectrum pbrt_bssrdf_eval_sr(const TabulatedBSSRDF *b, f32 r);
SampledSpectrum pbrt_bssrdf_eval_sp(const TabulatedBSSRDF *b, Vec3f pi);
SampledSpectrum pbrt_bssrdf_pdf_sr(const TabulatedBSSRDF *b, f32 r);
SampledSpectrum pbrt_bssrdf_pdf_sp(const TabulatedBSSRDF *b, Vec3f pi, Vec3f ni);
bool            pbrt_bssrdf_sample_sr(const TabulatedBSSRDF *b, f32 u, f32 *out_r);
bool            pbrt_bssrdf_sample_probe_segment(const TabulatedBSSRDF *b, f32 u1, Vec2f u2,
                                                 Vec3f *out_p0, Vec3f *out_p1,
                                                 f32 *out_u1_remapped);
bool            pbrt_bssrdf_sample_sp(const TabulatedBSSRDF *b, f32 u1, Vec2f u2,
                                      PbrtBSSRDFProbeFn probe_fn, void *probe_ctx,
                                      BSSRDFSample *out_sample);

#endif /* PBRT_CORE_BSSRDF_H */
