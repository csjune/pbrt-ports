use std.native as mem

// Read-only constants for the accompanying command-line tool.
fn embedded_imgtool() -> usize {
    return mem.embed("../../assets/single_imgtool.bin", 64)
}

pub fn cie_s0() -> usize {
    return embedded_imgtool() + 792
}

pub fn cie_s1() -> usize {
    return embedded_imgtool() + 1220
}

pub fn cie_s2() -> usize {
    return embedded_imgtool() + 1648
}

pub fn cie_s_lambda() -> usize {
    return embedded_imgtool() + 2076
}

pub fn hosek_datasets() -> usize {
    return embedded_imgtool() + 2504
}

pub fn hosek_datasets_rad() -> usize {
    return embedded_imgtool() + 97544
}

pub fn hosek_limb_darkening() -> usize {
    return embedded_imgtool() + 108104
}

pub fn hosek_solar_datasets() -> usize {
    return embedded_imgtool() + 108632
}

pub fn s_bloom_need() -> usize {
    return embedded_imgtool()
}

pub fn s_bloom_none() -> usize {
    return embedded_imgtool() + 62
}

pub fn s_cat_need() -> usize {
    return embedded_imgtool() + 107
}

pub fn s_cvt_bad_cs() -> usize {
    return embedded_imgtool() + 149
}

pub fn s_cvt_need() -> usize {
    return embedded_imgtool() + 190
}

pub fn s_diff_bad_m() -> usize {
    return embedded_imgtool() + 254
}

pub fn s_diff_need_in() -> usize {
    return embedded_imgtool() + 314
}

pub fn s_e_avg_need() -> usize {
    return embedded_imgtool() + 372
}

pub fn s_e_eq_need() -> usize {
    return embedded_imgtool() + 433
}

pub fn s_e_fc_need() -> usize {
    return embedded_imgtool() + 497
}

pub fn s_e_me_hdr() -> usize {
    return embedded_imgtool() + 560
}

pub fn s_e_me_need() -> usize {
    return embedded_imgtool() + 615
}

pub fn s_e_sky_need() -> usize {
    return embedded_imgtool() + 666
}

pub fn s_e_sn_need() -> usize {
    return embedded_imgtool() + 728
}

pub fn s_help_txt() -> usize {
    return mem.literal("usage: imgtool <command> [options]\n\nwhere <command> is:\n  assemble         Assemble cropped EXR tile images into a single composite image.\n  average / avg    Average multiple images matching a prefix or file list.\n  bloom            Apply Gaussian bloom to pixels brighter than --level.\n  cat              Print pixel values to stdout (--csv, --list, --sort).\n  convert          Convert format & process (--acesfilmic, --scale, --gamma, --tonemap, --colorspace, --crop, --bw, --despike, --flipy, --fp16, --clamp, --preservecolors, --repeatpix, --channels).\n  acesfilmic       Alias for convert --acesfilmic.\n  diff             Compare image vs --reference (MAE, MSE, MRSE, FLIP).\n  error            Compute mean error & variance over a set of images vs --reference.\n  falsecolor       Generate Viridis or +/- false color visualization.\n  info             Print resolution, pixel format, colorspace, and channel stats.\n  makeemitters     Emit pbrt bilinear area lights for image pixels.\n  makeequiarea     Convert lat-long env map to equal-area parameterization.\n  makesky          Generate Hosek-Wilkie spectral sky environment map (ACES).\n  noisybit         Generate noisy pixel neighborhood CSVs (m.csv, b.csv).\n  scalenormalmap   Scale x/y of a normal map.\n  splitn           Create diagonal split-screen composite (and optional --crop sheet).\n  whitebalance     Bradford white balance (--illuminant, --temperature, --primaries).\n")
}

pub fn viridis_rgb() -> usize {
    return embedded_imgtool() + 267032
}
