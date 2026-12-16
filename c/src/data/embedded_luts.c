// c/src/data/embedded_luts.c — Zero-CRT binary LUT embedding via C23 #embed (or .incbin).
#include "data/tables.h"

// Note: C23 #embed on small/medium blobs is instant; for the 4 x 9.4 MB RGB2Spec LUTs
// we embed them cleanly as aligned read-only byte arrays via C23 #embed.

alignas(64) static const u8 g_sobol_m32_bytes[] = {
#embed "../../data/sobol_m32.bin"
};
alignas(64) static const u8 g_sobol_vdc_bytes[] = {
#embed "../../data/sobol_vdc.bin"
};
alignas(64) static const u8 g_sobol_vdc_inv_bytes[] = {
#embed "../../data/sobol_vdc_inv.bin"
};
alignas(64) static const u8 g_pmj02_bytes[] = {
#embed "../../data/pmj02.bin"
};
alignas(64) static const u8 g_bluenoise_bytes[] = {
#embed "../../data/bluenoise.bin"
};

// Re-export with exact typed symbols via linker aliases (zero copy, zero runtime init)
extern const u32 g_sobol_matrices32[1024 * 52]        __attribute__((alias("g_sobol_m32_bytes")));
extern const u64 g_vdc_sobol_matrices[25 * 52]        __attribute__((alias("g_sobol_vdc_bytes")));
extern const u64 g_vdc_sobol_matrices_inv[26 * 52]    __attribute__((alias("g_sobol_vdc_inv_bytes")));
extern const u32 g_pmj02_samples[5 * 65536 * 2]       __attribute__((alias("g_pmj02_bytes")));
extern const u16 g_bluenoise_textures[48 * 128 * 128] __attribute__((alias("g_bluenoise_bytes")));

alignas(64) const u8 g_rgb2spec_srgb[] = {
#embed "../../data/rgbspectrum_srgb.bin"
};
alignas(64) const u8 g_rgb2spec_dci_p3[] = {
#embed "../../data/rgbspectrum_dci_p3.bin"
};
alignas(64) const u8 g_rgb2spec_rec2020[] = {
#embed "../../data/rgbspectrum_rec2020.bin"
};
alignas(64) const u8 g_rgb2spec_aces2065_1[] = {
#embed "../../data/rgbspectrum_aces2065_1.bin"
};
