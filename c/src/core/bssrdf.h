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
constexpr Float PBRT_SUBSURFACE_DEFAULT_ETA = 1.33f;

/* ============================================================================
 * 100x64 Tabulated Beam-Diffusion BSSRDF Table & Thread-Safe Cache Pool
 * ============================================================================ */

typedef struct BSSRDFTable {
    Float g;
    Float eta;
    Float rho_samples[PBRT_BSSRDF_N_RHO];
    Float radius_samples[PBRT_BSSRDF_N_RADIUS];
    Float profile[PBRT_BSSRDF_N_RHO * PBRT_BSSRDF_N_RADIUS];
    Float rho_eff[PBRT_BSSRDF_N_RHO];
    Float profile_cdf[PBRT_BSSRDF_N_RHO * PBRT_BSSRDF_N_RADIUS];
} BSSRDFTable;

Float  pbrt_beam_diffusion_ms(Float sigma_s, Float sigma_a, Float g, Float eta, Float r);
Float  pbrt_beam_diffusion_ss(Float sigma_s, Float sigma_a, Float g, Float eta, Float r);
void pbrt_compute_beam_diffusion_bssrdf(Float g, Float eta, BSSRDFTable *tbl);

/* Thread-safe global cache pool keyed by (g, eta) */
const BSSRDFTable *pbrt_bssrdf_table_get(Float g, Float eta);

/* Effective diffuse reflectance rho_eff(rho) and inverse SubsurfaceFromDiffuse */
Float  pbrt_bssrdf_eval_rho_eff(const BSSRDFTable *tbl, Float rho);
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
bool pbrt_subsurface_preset_sample(const char *name, Float scale, const SampledWavelengths *swl,
                                   SampledSpectrum *out_sigma_a, SampledSpectrum *out_sigma_s);

/* ============================================================================
 * TabulatedBSSRDF & Generic BVH Probe Callback Interface
 * ============================================================================ */

typedef struct TabulatedBSSRDF {
    Vec3f              po;
    Vec3f              wo;
    Vec3f              ns;
    Float                eta;
    SampledSpectrum    sigma_t;
    SampledSpectrum    rho;
    const BSSRDFTable *table;
    i32                rho_offset[4];
    Float                rho_weights[4][4];
    Float                rho_eff[4];
} TabulatedBSSRDF;

typedef struct BSSRDFProbeHit {
    Vec3f p;
    Vec3f p_err;
    Vec3f n;
    Vec3f ns;
    Vec3f dpdu, dpdv;
    Vec3f dpdus, dpdvs;
    Float   t;
} BSSRDFProbeHit;

typedef struct BSSRDFSample {
    SampledSpectrum Sp;
    SampledSpectrum pdf; /* 4-wavelength PDF for hero-wavelength r_u MIS */
    Float             reservoir_pdf; /* SampleProbability, separate from the spectral PDF */
    PbrtBxDF        Sw;  /* NormalizedFresnelBxDF(eta) */
    BSSRDFProbeHit  hit;
    bool            valid;
} BSSRDFSample;

/*
 * Generic BVH probe-ray callback: intersects segment [p0, p1] against geometry
 * sharing the BSSRDF's material, selects one uniform hit with a v4 reservoir, returns total count.
 */
typedef u64 (*PbrtBSSRDFProbeFn)(void *ctx, Vec3f p0, Vec3f p1,
                                 BSSRDFProbeHit *hit, u64 seed);

void            pbrt_bssrdf_init(TabulatedBSSRDF *b, Vec3f po, Vec3f ns, Vec3f wo, Float eta,
                                 SampledSpectrum sigma_a, SampledSpectrum sigma_s,
                                 const BSSRDFTable *tbl);
SampledSpectrum pbrt_bssrdf_eval_sr(const TabulatedBSSRDF *b, Float r);
SampledSpectrum pbrt_bssrdf_eval_sp(const TabulatedBSSRDF *b, Vec3f pi);
SampledSpectrum pbrt_bssrdf_pdf_sr(const TabulatedBSSRDF *b, Float r);
SampledSpectrum pbrt_bssrdf_pdf_sp(const TabulatedBSSRDF *b, Vec3f pi, Vec3f ni);
bool            pbrt_bssrdf_sample_sr(const TabulatedBSSRDF *b, Float u, Float *out_r);
bool            pbrt_bssrdf_sample_probe_segment(const TabulatedBSSRDF *b, Float u1, Vec2f u2,
                                                 Vec3f *out_p0, Vec3f *out_p1);
/* Null sampler selects the Wavefront endpoint-hash seed. */
bool            pbrt_bssrdf_sample_sp(const TabulatedBSSRDF *b, Float u1, Vec2f u2, PbrtSampler *sampler,
                                      PbrtBSSRDFProbeFn probe_fn, void *probe_ctx,
                                      BSSRDFSample *out_sample);

#endif /* PBRT_CORE_BSSRDF_H */
