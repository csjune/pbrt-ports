use std.native as mem

// Fixed low-discrepancy sequences packed from the reference integer tables.
pub fn bluenoise_textures() -> usize {
    return mem.embed("../../assets/bluenoise.bin", 64)
}

pub fn pmj02_samples() -> usize {
    return mem.embed("../../assets/pmj02.bin", 64)
}

pub fn sobol_matrices32() -> usize {
    return mem.embed("../../assets/sobol.bin", 64)
}

pub fn vdc_sobol_matrices() -> usize {
    return mem.embed("../../assets/vdc.bin", 64)
}

pub fn vdc_sobol_matrices_inv() -> usize {
    return mem.embed("../../assets/vdc_inv.bin", 64)
}
