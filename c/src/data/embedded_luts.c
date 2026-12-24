// c/src/data/embedded_luts.c — Zero-CRT binary LUT embedding via C23 #embed (portable ELF/Mach-O/COFF).
#include "data/tables.h"

alignas(64) const u8 g_sobol_m32_bytes[] = {
#embed "../../data/sobol_m32.bin"
};
alignas(64) const u8 g_sobol_vdc_bytes[] = {
#embed "../../data/sobol_vdc.bin"
};
alignas(64) const u8 g_sobol_vdc_inv_bytes[] = {
#embed "../../data/sobol_vdc_inv.bin"
};
alignas(64) const u8 g_pmj02_bytes[] = {
#embed "../../data/pmj02.bin"
};
alignas(64) const u8 g_bluenoise_bytes[] = {
#embed "../../data/bluenoise.bin"
};

static_assert(sizeof(g_sobol_m32_bytes) == 1024u * 52u * sizeof(u32), "sobol_m32.bin size mismatch");
static_assert(sizeof(g_sobol_vdc_bytes) == 25u * 52u * sizeof(u64), "sobol_vdc.bin size mismatch");
static_assert(sizeof(g_sobol_vdc_inv_bytes) == 26u * 52u * sizeof(u64), "sobol_vdc_inv.bin size mismatch");
static_assert(sizeof(g_pmj02_bytes) == 5u * 65536u * 2u * sizeof(u32), "pmj02.bin size mismatch");
static_assert(sizeof(g_bluenoise_bytes) == 48u * 128u * 128u * sizeof(u16), "bluenoise.bin size mismatch");

alignas(64) const u8 g_rgb2spec_srgb[] = {
#embed "../../../data/rgbspectrum/rgbspectrum_srgb.bin"
};
alignas(64) const u8 g_rgb2spec_dci_p3[] = {
#embed "../../../data/rgbspectrum/rgbspectrum_dci_p3.bin"
};
alignas(64) const u8 g_rgb2spec_rec2020[] = {
#embed "../../../data/rgbspectrum/rgbspectrum_rec2020.bin"
};
alignas(64) const u8 g_rgb2spec_aces2065_1[] = {
#embed "../../../data/rgbspectrum/rgbspectrum_aces2065_1.bin"
};
