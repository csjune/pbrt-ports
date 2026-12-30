// c/src/data/tables.h — Embedded binary LUTs (C23 #embed) and spectral/prime data tables.
#pragma once

#include "sys/types.h"

typedef struct {
    const char  *name;
    const Float *data;
    i32          num_floats; // 2 * n_pairs (interleaved lambda, value)
    i32          normalize;  // 1 if CIE_Y normalized illuminant
} PbrtNamedSpecEntry;

extern const i32 g_primes[1000];
extern const Float g_spec_SRGBToLinearLUT[256];

// CIE 1931 1nm curves (360..830nm, 471 entries) and D-illuminant basis
extern const Float g_spec_CIE_X[471];
extern const Float g_spec_CIE_Y[471];
extern const Float g_spec_CIE_Z[471];
extern const Float g_spec_CIE_lambda[471];
extern const Float g_spec_CIE_S_lambda[];
extern const Float g_spec_CIE_S0[];
extern const Float g_spec_CIE_S1[];
extern const Float g_spec_CIE_S2[];

extern const i32                g_named_spectra_count;
extern const PbrtNamedSpecEntry g_named_spectra[];

i32          pbrt_find_named_spectrum_id(const char *name);
const Float *pbrt_find_named_spectrum(const char *name, i32 *out_nfloats, i32 *out_norm);

// Binary LUTs embedded via C23 #embed (c/src/data/embedded_luts.c, portable across ELF/Mach-O/COFF)
extern const u8 g_sobol_m32_bytes[];
extern const u8 g_sobol_vdc_bytes[];
extern const u8 g_sobol_vdc_inv_bytes[];
extern const u8 g_pmj02_bytes[];
extern const u8 g_bluenoise_bytes[];

#define g_sobol_matrices32       ((const u32 *)(const void *)g_sobol_m32_bytes)
#define g_vdc_sobol_matrices     ((const u64 *)(const void *)g_sobol_vdc_bytes)
#define g_vdc_sobol_matrices_inv ((const u64 *)(const void *)g_sobol_vdc_inv_bytes)
#define g_pmj02_samples          ((const u32 *)(const void *)g_pmj02_bytes)
#define g_bluenoise_textures     ((const u16 *)(const void *)g_bluenoise_bytes)

// 64^3 RGB-to-spectrum sigmoid polynomial tables (each 9,437,444 bytes:
//   i32 res (=64), f32 scale[64], f32 data[3][64][64][64][3])
extern const u8 g_rgb2spec_srgb[];
extern const u8 g_rgb2spec_dci_p3[];
extern const u8 g_rgb2spec_rec2020[];
extern const u8 g_rgb2spec_aces2065_1[];
