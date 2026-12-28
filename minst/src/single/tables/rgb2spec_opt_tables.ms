use std.native as mem

// Read-only constants for the accompanying command-line tool.
fn embedded_rgb2spec_opt() -> usize {
    return mem.embed("../../assets/single_rgb2spec_opt.bin", 64)
}

pub fn aces2065_1_to_xyz() -> usize {
    return embedded_rgb2spec_opt()
}

pub fn cie_d50() -> usize {
    return embedded_rgb2spec_opt() + 72
}

pub fn cie_d60() -> usize {
    return embedded_rgb2spec_opt() + 832
}

pub fn cie_d65() -> usize {
    return embedded_rgb2spec_opt() + 1592
}

pub fn cie_e() -> usize {
    return embedded_rgb2spec_opt() + 2352
}

pub fn cie_x() -> usize {
    return embedded_rgb2spec_opt() + 3112
}

pub fn cie_y() -> usize {
    return embedded_rgb2spec_opt() + 3872
}

pub fn cie_z() -> usize {
    return embedded_rgb2spec_opt() + 4632
}

pub fn dcip3_to_xyz() -> usize {
    return embedded_rgb2spec_opt() + 5392
}

pub fn ergb_to_xyz() -> usize {
    return embedded_rgb2spec_opt() + 5464
}

pub fn lab_scale() -> usize {
    return embedded_rgb2spec_opt() + 6256
}

pub fn lambda_norm() -> usize {
    return mem.static_zero(2264, 64)
}

pub fn lu_failed() -> usize {
    return mem.static_zero(4, 4)
}

pub fn prophoto_rgb_to_xyz() -> usize {
    return embedded_rgb2spec_opt() + 5536
}

pub fn rec2020_to_xyz() -> usize {
    return embedded_rgb2spec_opt() + 5608
}

pub fn rgb_tbl() -> usize {
    return mem.static_zero(6792, 64)
}

pub fn rgb_to_xyz_ptr() -> usize {
    return mem.static_zero(8, 8)
}

pub fn srgb_to_xyz() -> usize {
    return embedded_rgb2spec_opt() + 5680
}

pub fn xyz_to_aces2065_1() -> usize {
    return embedded_rgb2spec_opt() + 5752
}

pub fn xyz_to_dcip3() -> usize {
    return embedded_rgb2spec_opt() + 5824
}

pub fn xyz_to_ergb() -> usize {
    return embedded_rgb2spec_opt() + 5896
}

pub fn xyz_to_prophoto_rgb() -> usize {
    return embedded_rgb2spec_opt() + 5968
}

pub fn xyz_to_rec2020() -> usize {
    return embedded_rgb2spec_opt() + 6040
}

pub fn xyz_to_rgb_ptr() -> usize {
    return mem.static_zero(8, 8)
}

pub fn xyz_to_srgb() -> usize {
    return embedded_rgb2spec_opt() + 6112
}

pub fn xyz_to_xyz() -> usize {
    return embedded_rgb2spec_opt() + 6184
}

pub fn xyz_whitepoint() -> usize {
    return mem.static_zero(24, 32)
}
