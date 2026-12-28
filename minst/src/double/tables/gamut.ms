use std.native as mem

// Four precomputed RGB to spectrum tables shared by all renderers.
pub fn rgb2spec_aces2065_1() -> usize {
    return mem.embed("../../assets/rgbspectrum/rgbspectrum_aces2065_1.bin", 64)
}

pub fn rgb2spec_dci_p3() -> usize {
    return mem.embed("../../assets/rgbspectrum/rgbspectrum_dci_p3.bin", 64)
}

pub fn rgb2spec_rec2020() -> usize {
    return mem.embed("../../assets/rgbspectrum/rgbspectrum_rec2020.bin", 64)
}

pub fn rgb2spec_srgb() -> usize {
    return mem.embed("../../assets/rgbspectrum/rgbspectrum_srgb.bin", 64)
}
