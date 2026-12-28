use numeric.spectrum
use tables.gamut

pub fn colorspace_init_builtins() {
    spectrum.colorspace_init_std(gamut.rgb2spec_srgb(), gamut.rgb2spec_dci_p3(), gamut.rgb2spec_rec2020(), gamut.rgb2spec_aces2065_1())
}
