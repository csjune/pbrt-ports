// c/src/data/tables.h — Embedded binary LUTs (C23 #embed) and spectral/prime data tables.
#pragma once

#include "sys/types.h"

typedef struct {
    const char *name;
    const f32  *data;
    i32         num_floats; // 2 * n_pairs (interleaved lambda, value)
    i32         normalize;  // 1 if CIE_Y normalized illuminant
} PbrtNamedSpecEntry;

extern const i32 g_primes[1000];

// CIE 1931 1nm curves (360..830nm, 471 entries) and D-illuminant basis
extern const f32 g_spec_CIE_X[471];
extern const f32 g_spec_CIE_Y[471];
extern const f32 g_spec_CIE_Z[471];
extern const f32 g_spec_CIE_lambda[471];
extern const f32 g_spec_CIE_S_lambda[];
extern const f32 g_spec_CIE_S0[];
extern const f32 g_spec_CIE_S1[];
extern const f32 g_spec_CIE_S2[];

extern const i32                g_named_spectra_count;
extern const PbrtNamedSpecEntry g_named_spectra[];

i32        pbrt_find_named_spectrum_id(const char *name);
const f32 *pbrt_find_named_spectrum(const char *name, i32 *out_nfloats, i32 *out_norm);

// Binary LUTs embedded via C23 #embed (c/src/data/embedded_luts.c)
extern const u32 g_sobol_matrices32[1024 * 52];
extern const u64 g_vdc_sobol_matrices[25 * 52];
extern const u64 g_vdc_sobol_matrices_inv[26 * 52];
extern const u32 g_pmj02_samples[5 * 65536 * 2];
extern const u16 g_bluenoise_textures[48 * 128 * 128];

// 64^3 RGB-to-spectrum sigmoid polynomial tables (each 9,437,444 bytes:
//   i32 res (=64), f32 scale[64], f32 data[3][64][64][64][3])
extern const u8 g_rgb2spec_srgb[];
extern const u8 g_rgb2spec_dci_p3[];
extern const u8 g_rgb2spec_rec2020[];
extern const u8 g_rgb2spec_aces2065_1[];
