use abi.layout
use std.native as mem

// Scene constants and process state. Initialize pointer tables once before dispatching workers.
fn embedded_renderer() -> usize {
    return mem.embed("../../assets/single_renderer.bin", 64)
}

pub fn aces_to_srgb() -> usize {
    return embedded_renderer() + 12336
}

pub fn bssrdf_head() -> usize {
    return mem.static_zero(8, 8)
}

pub fn bssrdf_table_lock() -> usize {
    return mem.static_zero(4, 4)
}

pub fn cc_swatches() -> usize {
    return embedded_renderer() + 128
}

pub fn chromaticities() -> usize {
    return embedded_renderer() + 11904
}

pub fn cs_aces() -> usize {
    return mem.static_zero(120, 8)
}

pub fn cs_dcip3() -> usize {
    return mem.static_zero(120, 8)
}

pub fn cs_rec2020() -> usize {
    return mem.static_zero(120, 8)
}

pub fn cs_srgb() -> usize {
    return mem.static_zero(120, 8)
}

pub fn curve_identity() -> usize {
    return embedded_renderer()
}

pub fn data_window() -> usize {
    return embedded_renderer() + 11938
}

pub fn dcip3_to_srgb() -> usize {
    return embedded_renderer() + 12372
}

pub fn disable_img_tex() -> usize {
    return mem.static_zero(4, 4)
}

pub fn disable_tex_filter() -> usize {
    return mem.static_zero(4, 4)
}

pub fn disp_edge_scale() -> usize {
    return mem.static_zero(4, 4)
}

pub fn display_window() -> usize {
    return embedded_renderer() + 11959
}

pub fn ewa_weights() -> usize {
    return embedded_renderer() + 11392
}

pub fn film_seconds() -> usize {
    return mem.static_zero(4, 4)
}

pub fn flt_cache() -> usize {
    return mem.static_zero(640, 64)
}

pub fn gb_order() -> usize {
    return embedded_renderer() + 11983
}

pub fn io_hooks_init() -> usize {
    return mem.static_zero(4, 4)
}

pub fn lengths() -> usize {
    return embedded_renderer() + 12008
}

pub fn lens_cnt() -> usize {
    return mem.static_zero(4, 4)
}

pub fn lens_stacks() -> usize {
    return mem.static_zero(24960, 8)
}

pub fn log_level() -> usize {
    return mem.static_zero(4, 4)
}

pub fn magic() -> usize {
    return embedded_renderer() + 12033
}

pub fn marble_c() -> usize {
    return embedded_renderer() + 3908
}

pub fn meas_chunks() -> usize {
    return mem.static_zero(8192, 8)
}

pub fn meas_cnt() -> usize {
    return mem.static_zero(4, 4)
}

pub fn meas_lock() -> usize {
    return mem.static_zero(4, 4)
}

pub fn mss_presets() -> usize {
    return mem.static_zero(1504, 8)
}

pub fn named_spectra() -> usize {
    return mem.static_zero(2112, 8)
}

pub fn names() -> usize {
    return mem.static_zero(200, 8)
}

pub fn noise_perm() -> usize {
    return embedded_renderer() + 12448
}

pub fn pow10_d() -> usize {
    return embedded_renderer() + 20608
}

pub fn quick_render() -> usize {
    return mem.static_zero(4, 4)
}

pub fn quiet() -> usize {
    return mem.static_zero(4, 4)
}

pub fn rec2020_to_srgb() -> usize {
    return embedded_renderer() + 12408
}

pub fn render_time_seconds() -> usize {
    return embedded_renderer() + 12057
}

pub fn s_mf_alpha() -> usize {
    return mem.literal("alpha")
}

pub fn s_mf_description() -> usize {
    return mem.literal("description")
}

pub fn s_mf_jacobian() -> usize {
    return mem.literal("jacobian")
}

pub fn s_mf_luminance() -> usize {
    return mem.literal("luminance")
}

pub fn s_mf_ndf() -> usize {
    return mem.literal("ndf")
}

pub fn s_mf_phi_i() -> usize {
    return mem.literal("phi_i")
}

pub fn s_mf_sigma() -> usize {
    return mem.literal("sigma")
}

pub fn s_mf_spectra() -> usize {
    return mem.literal("spectra")
}

pub fn s_mf_theta_i() -> usize {
    return mem.literal("theta_i")
}

pub fn s_mf_vndf() -> usize {
    return mem.literal("vndf")
}

pub fn s_mf_wavelengths() -> usize {
    return mem.literal("wavelengths")
}

pub fn samples_per_pixel() -> usize {
    return embedded_renderer() + 12085
}

pub fn scalar_srgb() -> usize {
    return mem.static_zero(1024, 16)
}

pub fn scalar_srgb_state() -> usize {
    return mem.static_zero(4, 4)
}

pub fn sensor_descs() -> usize {
    return mem.static_zero(544, 8)
}

pub fn sensor_lut_buf() -> usize {
    return mem.static_zero(128384, 16)
}

pub fn sensor_lut_ready() -> usize {
    return mem.static_zero(68, 4)
}

pub fn sobol_dim_seed0() -> usize {
    return mem.static_zero(4096, 32)
}

pub fn sobol_matrices32_rev() -> usize {
    return mem.static_zero(212992, 32)
}

pub fn sobol_rev_state() -> usize {
    return mem.static_zero(4, 4)
}

pub fn spec_aces_illum_d60() -> usize {
    return embedded_renderer() + 20792
}

pub fn spec_ag_eta() -> usize {
    return embedded_renderer() + 21648
}

pub fn spec_ag_k() -> usize {
    return embedded_renderer() + 22096
}

pub fn spec_al_eta() -> usize {
    return embedded_renderer() + 22544
}

pub fn spec_al_k() -> usize {
    return embedded_renderer() + 22992
}

pub fn spec_au_eta() -> usize {
    return embedded_renderer() + 23440
}

pub fn spec_au_k() -> usize {
    return embedded_renderer() + 23888
}

pub fn spec_canon_eos_100d_b() -> usize {
    return embedded_renderer() + 39088
}

pub fn spec_canon_eos_100d_g() -> usize {
    return embedded_renderer() + 39368
}

pub fn spec_canon_eos_100d_r() -> usize {
    return embedded_renderer() + 39648
}

pub fn spec_canon_eos_1dx_mkii_b() -> usize {
    return embedded_renderer() + 39928
}

pub fn spec_canon_eos_1dx_mkii_g() -> usize {
    return embedded_renderer() + 40208
}

pub fn spec_canon_eos_1dx_mkii_r() -> usize {
    return embedded_renderer() + 40488
}

pub fn spec_canon_eos_200d_b() -> usize {
    return embedded_renderer() + 40768
}

pub fn spec_canon_eos_200d_g() -> usize {
    return embedded_renderer() + 41048
}

pub fn spec_canon_eos_200d_mkii_b() -> usize {
    return embedded_renderer() + 41328
}

pub fn spec_canon_eos_200d_mkii_g() -> usize {
    return embedded_renderer() + 41608
}

pub fn spec_canon_eos_200d_mkii_r() -> usize {
    return embedded_renderer() + 41888
}

pub fn spec_canon_eos_200d_r() -> usize {
    return embedded_renderer() + 42168
}

pub fn spec_canon_eos_5d_b() -> usize {
    return embedded_renderer() + 42448
}

pub fn spec_canon_eos_5d_g() -> usize {
    return embedded_renderer() + 42728
}

pub fn spec_canon_eos_5d_mkii_b() -> usize {
    return embedded_renderer() + 43008
}

pub fn spec_canon_eos_5d_mkii_g() -> usize {
    return embedded_renderer() + 43288
}

pub fn spec_canon_eos_5d_mkii_r() -> usize {
    return embedded_renderer() + 43568
}

pub fn spec_canon_eos_5d_mkiii_b() -> usize {
    return embedded_renderer() + 43848
}

pub fn spec_canon_eos_5d_mkiii_g() -> usize {
    return embedded_renderer() + 44128
}

pub fn spec_canon_eos_5d_mkiii_r() -> usize {
    return embedded_renderer() + 44408
}

pub fn spec_canon_eos_5d_mkiv_b() -> usize {
    return embedded_renderer() + 44688
}

pub fn spec_canon_eos_5d_mkiv_g() -> usize {
    return embedded_renderer() + 44968
}

pub fn spec_canon_eos_5d_mkiv_r() -> usize {
    return embedded_renderer() + 45248
}

pub fn spec_canon_eos_5d_r() -> usize {
    return embedded_renderer() + 45528
}

pub fn spec_canon_eos_5ds_b() -> usize {
    return embedded_renderer() + 45808
}

pub fn spec_canon_eos_5ds_g() -> usize {
    return embedded_renderer() + 46088
}

pub fn spec_canon_eos_5ds_r() -> usize {
    return embedded_renderer() + 46368
}

pub fn spec_canon_eos_m_b() -> usize {
    return embedded_renderer() + 46648
}

pub fn spec_canon_eos_m_g() -> usize {
    return embedded_renderer() + 46928
}

pub fn spec_canon_eos_m_r() -> usize {
    return embedded_renderer() + 47208
}

pub fn spec_cie_illum_a() -> usize {
    return embedded_renderer() + 24336
}

pub fn spec_cie_illum_d5000() -> usize {
    return embedded_renderer() + 25192
}

pub fn spec_cie_illum_d6500() -> usize {
    return embedded_renderer() + 26048
}

pub fn spec_cie_illum_f1() -> usize {
    return embedded_renderer() + 26904
}

pub fn spec_cie_illum_f10() -> usize {
    return embedded_renderer() + 27552
}

pub fn spec_cie_illum_f11() -> usize {
    return embedded_renderer() + 28200
}

pub fn spec_cie_illum_f12() -> usize {
    return embedded_renderer() + 28848
}

pub fn spec_cie_illum_f2() -> usize {
    return embedded_renderer() + 29496
}

pub fn spec_cie_illum_f3() -> usize {
    return embedded_renderer() + 30144
}

pub fn spec_cie_illum_f4() -> usize {
    return embedded_renderer() + 30792
}

pub fn spec_cie_illum_f5() -> usize {
    return embedded_renderer() + 31440
}

pub fn spec_cie_illum_f6() -> usize {
    return embedded_renderer() + 32088
}

pub fn spec_cie_illum_f7() -> usize {
    return embedded_renderer() + 32736
}

pub fn spec_cie_illum_f8() -> usize {
    return embedded_renderer() + 33384
}

pub fn spec_cie_illum_f9() -> usize {
    return embedded_renderer() + 34032
}

pub fn spec_cie_s0() -> usize {
    return embedded_renderer() + 4016
}

pub fn spec_cie_s1() -> usize {
    return embedded_renderer() + 4444
}

pub fn spec_cie_s2() -> usize {
    return embedded_renderer() + 4872
}

pub fn spec_cie_s_lambda() -> usize {
    return embedded_renderer() + 5300
}

pub fn spec_cie_x() -> usize {
    return embedded_renderer() + 5728
}

pub fn spec_cie_xyz() -> usize {
    return embedded_renderer() + 12736
}

pub fn spec_cie_y() -> usize {
    return embedded_renderer() + 7612
}

pub fn spec_cie_z() -> usize {
    return embedded_renderer() + 9496
}

pub fn spec_cu_eta() -> usize {
    return embedded_renderer() + 35656
}

pub fn spec_cu_k() -> usize {
    return embedded_renderer() + 36104
}

pub fn spec_cu_zn_eta() -> usize {
    return embedded_renderer() + 34680
}

pub fn spec_cu_zn_k() -> usize {
    return embedded_renderer() + 35168
}

pub fn spec_glass_baf10_eta() -> usize {
    return embedded_renderer() + 36552
}

pub fn spec_glass_bk7_eta() -> usize {
    return embedded_renderer() + 36768
}

pub fn spec_glass_fk51_a_eta() -> usize {
    return embedded_renderer() + 37000
}

pub fn spec_glass_lasf9_eta() -> usize {
    return embedded_renderer() + 37232
}

pub fn spec_glass_sf10_eta() -> usize {
    return embedded_renderer() + 37440
}

pub fn spec_glass_sf11_eta() -> usize {
    return embedded_renderer() + 37648
}

pub fn spec_glass_sf5_eta() -> usize {
    return embedded_renderer() + 37856
}

pub fn spec_hasselblad_l1d_20c_b() -> usize {
    return embedded_renderer() + 47488
}

pub fn spec_hasselblad_l1d_20c_g() -> usize {
    return embedded_renderer() + 47768
}

pub fn spec_hasselblad_l1d_20c_r() -> usize {
    return embedded_renderer() + 48048
}

pub fn spec_info() -> usize {
    return embedded_renderer() + 12109
}

pub fn spec_mg_o_eta() -> usize {
    return embedded_renderer() + 38064
}

pub fn spec_mg_o_k() -> usize {
    return embedded_renderer() + 38304
}

pub fn spec_nikon_d810_b() -> usize {
    return embedded_renderer() + 48328
}

pub fn spec_nikon_d810_g() -> usize {
    return embedded_renderer() + 48608
}

pub fn spec_nikon_d810_r() -> usize {
    return embedded_renderer() + 48888
}

pub fn spec_nikon_d850_b() -> usize {
    return embedded_renderer() + 49168
}

pub fn spec_nikon_d850_g() -> usize {
    return embedded_renderer() + 49448
}

pub fn spec_nikon_d850_r() -> usize {
    return embedded_renderer() + 49728
}

pub fn spec_sony_ilce_6400_b() -> usize {
    return embedded_renderer() + 50008
}

pub fn spec_sony_ilce_6400_g() -> usize {
    return embedded_renderer() + 50288
}

pub fn spec_sony_ilce_6400_r() -> usize {
    return embedded_renderer() + 50568
}

pub fn spec_sony_ilce_7m3_b() -> usize {
    return embedded_renderer() + 50848
}

pub fn spec_sony_ilce_7m3_g() -> usize {
    return embedded_renderer() + 51128
}

pub fn spec_sony_ilce_7m3_r() -> usize {
    return embedded_renderer() + 51408
}

pub fn spec_sony_ilce_7rm3_b() -> usize {
    return embedded_renderer() + 51688
}

pub fn spec_sony_ilce_7rm3_g() -> usize {
    return embedded_renderer() + 51968
}

pub fn spec_sony_ilce_7rm3_r() -> usize {
    return embedded_renderer() + 52248
}

pub fn spec_sony_ilce_9_b() -> usize {
    return embedded_renderer() + 52528
}

pub fn spec_sony_ilce_9_g() -> usize {
    return embedded_renderer() + 52808
}

pub fn spec_sony_ilce_9_r() -> usize {
    return embedded_renderer() + 53088
}

pub fn spec_ti_o2_eta() -> usize {
    return embedded_renderer() + 38544
}

pub fn spec_ti_o2_k() -> usize {
    return embedded_renderer() + 38816
}

pub fn srgb_rgb_from_xyz_fb() -> usize {
    return embedded_renderer() + 20288
}

pub fn standard() -> usize {
    return embedded_renderer() + 12182
}

pub fn stat_count() -> usize {
    return mem.static_zero(4, 4)
}

pub fn stat_slots() -> usize {
    return mem.static_zero(4096, 8)
}

pub fn u_rho() -> usize {
    return embedded_renderer() + 3716
}

pub fn uc_rho() -> usize {
    return embedded_renderer() + 3844
}

pub fn visible_exp_scale() -> usize {
    return embedded_renderer() + 20352
}

pub fn wb_lms_from_xyz() -> usize {
    return embedded_renderer() + 3584
}

pub fn wb_srgb_rfx_fb() -> usize {
    return embedded_renderer() + 3620
}

pub fn wb_xyz_from_lms() -> usize {
    return embedded_renderer() + 3656
}

pub fn zsobol_perms_packed() -> usize {
    return embedded_renderer() + 3692
}

fn init_disp_edge_scale_0(base: usize) {
    mem.store_f32(base, 1.0 as f32)
}

fn init_film_seconds_0(base: usize) {
    mem.store_f32(base, 0.0 as f32)
}

fn init_log_level_0(base: usize) {
    mem.store_i32(base, 1)
}

// The measured RGB values in v4 media.cpp are decimals at the active
// precision. Each row stores absorption followed by reduced scattering.
fn measured_preset(base: usize, index: usize, name: usize, ar: f32, ag: f32, ab: f32, sr: f32, sg: f32, sb: f32) {
    let row = base + index * layout.MEASURED_SS_PRESET_SIZE
    mem.store_usize(row, name)
    mem.store_f32(row + layout.MEASURED_SS_PRESET_ABSORPTION_R, ar)
    mem.store_f32(row + layout.MEASURED_SS_PRESET_ABSORPTION_G, ag)
    mem.store_f32(row + layout.MEASURED_SS_PRESET_ABSORPTION_B, ab)
    mem.store_f32(row + layout.MEASURED_SS_PRESET_SCATTERING_R, sr)
    mem.store_f32(row + layout.MEASURED_SS_PRESET_SCATTERING_G, sg)
    mem.store_f32(row + layout.MEASURED_SS_PRESET_SCATTERING_B, sb)
}

fn init_mss_presets(base: usize) {
    measured_preset(base, 0, mem.literal("Apple"), 0.003, 0.0034, 0.046, 2.29, 2.39, 1.97)
    measured_preset(base, 1, mem.literal("Chicken1"), 0.015, 0.077, 0.19, 0.15, 0.21, 0.38)
    measured_preset(base, 2, mem.literal("Chicken2"), 0.018, 0.088, 0.2, 0.19, 0.25, 0.32)
    measured_preset(base, 3, mem.literal("Cream"), 0.0002, 0.0028, 0.0163, 7.38, 5.47, 3.15)
    measured_preset(base, 4, mem.literal("Ketchup"), 0.061, 0.97, 1.45, 0.18, 0.07, 0.03)
    measured_preset(base, 5, mem.literal("Marble"), 0.0021, 0.0041, 0.0071, 2.19, 2.62, 3.0)
    measured_preset(base, 6, mem.literal("Potato"), 0.0024, 0.009, 0.12, 0.68, 0.7, 0.55)
    measured_preset(base, 7, mem.literal("Skimmilk"), 0.0014, 0.0025, 0.0142, 0.7, 1.22, 1.9)
    measured_preset(base, 8, mem.literal("Skin1"), 0.032, 0.17, 0.48, 0.74, 0.88, 1.01)
    measured_preset(base, 9, mem.literal("Skin2"), 0.013, 0.07, 0.145, 1.09, 1.59, 1.79)
    measured_preset(base, 10, mem.literal("Spectralon"), 0.0, 0.0, 0.0, 11.6, 20.4, 14.9)
    measured_preset(base, 11, mem.literal("Wholemilk"), 0.0011, 0.0024, 0.014, 2.55, 3.21, 3.77)
    measured_preset(base, 12, mem.literal("Lowfat Milk"), 0.002875, 0.00575, 0.0115, 0.89187, 1.5136, 2.532)
    measured_preset(base, 13, mem.literal("Reduced Milk"), 0.0025556, 0.0051111, 0.012778, 2.4858, 3.1669, 4.5214)
    measured_preset(base, 14, mem.literal("Regular Milk"), 0.0015333, 0.0046, 0.019933, 4.5513, 5.8294, 7.136)
    measured_preset(base, 15, mem.literal("Espresso"), 4.7984, 6.5751, 8.8493, 0.72378, 0.84557, 1.0247)
    measured_preset(base, 16, mem.literal("Mint Mocha Coffee"), 3.772, 5.8228, 7.82, 0.31602, 0.38538, 0.48131)
    measured_preset(base, 17, mem.literal("Lowfat Soy Milk"), 0.0014375, 0.0071875, 0.035937, 0.30576, 0.34233, 0.61664)
    measured_preset(base, 18, mem.literal("Regular Soy Milk"), 0.0019167, 0.0095833, 0.065167, 0.59223, 0.73866, 1.4693)
    measured_preset(base, 19, mem.literal("Lowfat Chocolate Milk"), 0.0115, 0.0368, 0.1564, 0.64925, 0.83916, 1.1057)
    measured_preset(base, 20, mem.literal("Regular Chocolate Milk"), 0.010063, 0.043125, 0.14375, 1.4585, 2.1289, 2.9527)
    measured_preset(base, 21, mem.literal("Coke"), 0.10014, 0.16503, 0.2468, 8.9053e-05, 8.372e-05, 0.0)
    measured_preset(base, 22, mem.literal("Pepsi"), 0.091641, 0.14158, 0.20729, 6.1697e-05, 4.2564e-05, 0.0)
    measured_preset(base, 23, mem.literal("Sprite"), 0.001886, 0.0018308, 0.0020025, 6.0306e-06, 6.4139e-06, 6.5504e-06)
    measured_preset(base, 24, mem.literal("Gatorade"), 0.024794, 0.019289, 0.008878, 0.0024574, 0.003007, 0.0037325)
    measured_preset(base, 25, mem.literal("Chardonnay"), 0.010782, 0.011855, 0.023997, 1.7982e-05, 1.3758e-05, 1.2023e-05)
    measured_preset(base, 26, mem.literal("White Zinfandel"), 0.012072, 0.016184, 0.019843, 1.7501e-05, 1.9069e-05, 1.288e-05)
    measured_preset(base, 27, mem.literal("Merlot"), 0.11632, 0.25191, 0.29434, 2.1129e-05, 0.0, 0.0)
    measured_preset(base, 28, mem.literal("Budweiser Beer"), 0.011492, 0.024911, 0.057786, 2.4356e-05, 2.4079e-05, 1.0564e-05)
    measured_preset(base, 29, mem.literal("Coors Light Beer"), 0.006164, 0.013984, 0.034983, 5.0922e-05, 4.301e-05, 0.0)
    measured_preset(base, 30, mem.literal("Clorox"), 0.0033542, 0.014892, 0.026297, 0.0024035, 0.0031373, 0.003991)
    measured_preset(base, 31, mem.literal("Apple Juice"), 0.012957, 0.023741, 0.052184, 0.00013612, 0.00015836, 0.000227)
    measured_preset(base, 32, mem.literal("Cranberry Juice"), 0.039437, 0.094223, 0.12426, 0.00010402, 0.00011646, 7.8139e-05)
    measured_preset(base, 33, mem.literal("Grape Juice"), 0.10404, 0.23958, 0.29325, 5.382e-05, 0.0, 0.0)
    measured_preset(base, 34, mem.literal("Ruby Grapefruit Juice"), 0.085867, 0.18314, 0.25262, 0.011002, 0.010927, 0.011036)
    measured_preset(base, 35, mem.literal("White Grapefruit Juice"), 0.0138, 0.018831, 0.056781, 0.22826, 0.23998, 0.32748)
    measured_preset(base, 36, mem.literal("Shampoo"), 0.014107, 0.045693, 0.061717, 0.0007176, 0.0008303, 0.0009016)
    measured_preset(base, 37, mem.literal("Strawberry Shampoo"), 0.01449, 0.05796, 0.075823, 0.00015671, 0.00015947, 1.518e-05)
    measured_preset(base, 38, mem.literal("Head & Shoulders Shampoo"), 0.084621, 0.15688, 0.20365, 0.023805, 0.028804, 0.034306)
    measured_preset(base, 39, mem.literal("Lemon Tea Powder"), 2.4288, 4.5757, 7.2127, 0.040224, 0.045264, 0.051081)
    measured_preset(base, 40, mem.literal("Orange Powder"), 0.001449, 0.003441, 0.007863, 0.00015617, 0.00017482, 0.0001762)
    measured_preset(base, 41, mem.literal("Pink Lemonade Powder"), 0.001165, 0.002366, 0.003195, 0.00012103, 0.00013073, 0.00012528)
    measured_preset(base, 42, mem.literal("Cappuccino Powder"), 35.844, 49.547, 61.084, 1.8436, 2.5851, 2.1662)
    measured_preset(base, 43, mem.literal("Salt Powder"), 0.28415, 0.3257, 0.34148, 0.027333, 0.032451, 0.031979)
    measured_preset(base, 44, mem.literal("Sugar Powder"), 0.012638, 0.031051, 0.050124, 0.00022272, 0.00025513, 0.000271)
    measured_preset(base, 45, mem.literal("Suisse Mocha Powder"), 17.502, 27.004, 35.433, 2.7979, 3.5452, 4.3365)
    measured_preset(base, 46, mem.literal("Pacific Ocean Surface Water"), 0.031845, 0.031324, 0.030147, 0.0001764, 0.00032095, 0.00019617)
}

fn init_named_spectra_0(base: usize) {
    mem.store_usize(base, mem.literal("glass-BK7"))
    mem.store_usize(base + 8, spec_glass_bk7_eta())
    mem.store_i32(base + 16, 58)
    mem.store_usize(base + 24, mem.literal("glass-BAF10"))
    mem.store_usize(base + 32, spec_glass_baf10_eta())
    mem.store_i32(base + 40, 54)
    mem.store_usize(base + 48, mem.literal("glass-FK51A"))
    mem.store_usize(base + 56, spec_glass_fk51_a_eta())
    mem.store_i32(base + 64, 58)
    mem.store_usize(base + 72, mem.literal("glass-LASF9"))
    mem.store_usize(base + 80, spec_glass_lasf9_eta())
    mem.store_i32(base + 88, 52)
    mem.store_usize(base + 96, mem.literal("glass-F5"))
    mem.store_usize(base + 104, spec_glass_sf5_eta())
    mem.store_i32(base + 112, 52)
    mem.store_usize(base + 120, mem.literal("glass-F10"))
    mem.store_usize(base + 128, spec_glass_sf10_eta())
    mem.store_i32(base + 136, 52)
    mem.store_usize(base + 144, mem.literal("glass-F11"))
    mem.store_usize(base + 152, spec_glass_sf11_eta())
    mem.store_i32(base + 160, 52)
    mem.store_usize(base + 168, mem.literal("metal-Ag-eta"))
    mem.store_usize(base + 176, spec_ag_eta())
    mem.store_i32(base + 184, 112)
    mem.store_usize(base + 192, mem.literal("metal-Ag-k"))
    mem.store_usize(base + 200, spec_ag_k())
    mem.store_i32(base + 208, 112)
    mem.store_usize(base + 216, mem.literal("metal-Al-eta"))
    mem.store_usize(base + 224, spec_al_eta())
    mem.store_i32(base + 232, 112)
    mem.store_usize(base + 240, mem.literal("metal-Al-k"))
    mem.store_usize(base + 248, spec_al_k())
    mem.store_i32(base + 256, 112)
    mem.store_usize(base + 264, mem.literal("metal-Au-eta"))
    mem.store_usize(base + 272, spec_au_eta())
    mem.store_i32(base + 280, 112)
    mem.store_usize(base + 288, mem.literal("metal-Au-k"))
    mem.store_usize(base + 296, spec_au_k())
    mem.store_i32(base + 304, 112)
    mem.store_usize(base + 312, mem.literal("metal-Cu-eta"))
    mem.store_usize(base + 320, spec_cu_eta())
    mem.store_i32(base + 328, 112)
    mem.store_usize(base + 336, mem.literal("metal-Cu-k"))
    mem.store_usize(base + 344, spec_cu_k())
    mem.store_i32(base + 352, 112)
    mem.store_usize(base + 360, mem.literal("metal-CuZn-eta"))
    mem.store_usize(base + 368, spec_cu_zn_eta())
    mem.store_i32(base + 376, 122)
    mem.store_usize(base + 384, mem.literal("metal-CuZn-k"))
    mem.store_usize(base + 392, spec_cu_zn_k())
}

fn init_named_spectra_1(base: usize) {
    mem.store_i32(base + 400, 122)
    mem.store_usize(base + 408, mem.literal("metal-MgO-eta"))
    mem.store_usize(base + 416, spec_mg_o_eta())
    mem.store_i32(base + 424, 60)
    mem.store_usize(base + 432, mem.literal("metal-MgO-k"))
    mem.store_usize(base + 440, spec_mg_o_k())
    mem.store_i32(base + 448, 60)
    mem.store_usize(base + 456, mem.literal("metal-TiO2-eta"))
    mem.store_usize(base + 464, spec_ti_o2_eta())
    mem.store_i32(base + 472, 68)
    mem.store_usize(base + 480, mem.literal("metal-TiO2-k"))
    mem.store_usize(base + 488, spec_ti_o2_k())
    mem.store_i32(base + 496, 68)
    mem.store_usize(base + 504, mem.literal("stdillum-A"))
    mem.store_usize(base + 512, spec_cie_illum_a())
    mem.store_i32(base + 520, 214)
    mem.store_i32(base + 524, 1)
    mem.store_usize(base + 528, mem.literal("stdillum-D50"))
    mem.store_usize(base + 536, spec_cie_illum_d5000())
    mem.store_i32(base + 544, 214)
    mem.store_i32(base + 548, 1)
    mem.store_usize(base + 552, mem.literal("stdillum-D65"))
    mem.store_usize(base + 560, spec_cie_illum_d6500())
    mem.store_i32(base + 568, 214)
    mem.store_i32(base + 572, 1)
    mem.store_usize(base + 576, mem.literal("stdillum-F1"))
    mem.store_usize(base + 584, spec_cie_illum_f1())
    mem.store_i32(base + 592, 162)
    mem.store_i32(base + 596, 1)
    mem.store_usize(base + 600, mem.literal("stdillum-F2"))
    mem.store_usize(base + 608, spec_cie_illum_f2())
    mem.store_i32(base + 616, 162)
    mem.store_i32(base + 620, 1)
    mem.store_usize(base + 624, mem.literal("stdillum-F3"))
    mem.store_usize(base + 632, spec_cie_illum_f3())
    mem.store_i32(base + 640, 162)
    mem.store_i32(base + 644, 1)
    mem.store_usize(base + 648, mem.literal("stdillum-F4"))
    mem.store_usize(base + 656, spec_cie_illum_f4())
    mem.store_i32(base + 664, 162)
    mem.store_i32(base + 668, 1)
    mem.store_usize(base + 672, mem.literal("stdillum-F5"))
    mem.store_usize(base + 680, spec_cie_illum_f5())
    mem.store_i32(base + 688, 162)
    mem.store_i32(base + 692, 1)
    mem.store_usize(base + 696, mem.literal("stdillum-F6"))
    mem.store_usize(base + 704, spec_cie_illum_f6())
    mem.store_i32(base + 712, 162)
    mem.store_i32(base + 716, 1)
    mem.store_usize(base + 720, mem.literal("stdillum-F7"))
}

fn init_named_spectra_2(base: usize) {
    mem.store_usize(base + 728, spec_cie_illum_f7())
    mem.store_i32(base + 736, 162)
    mem.store_i32(base + 740, 1)
    mem.store_usize(base + 744, mem.literal("stdillum-F8"))
    mem.store_usize(base + 752, spec_cie_illum_f8())
    mem.store_i32(base + 760, 162)
    mem.store_i32(base + 764, 1)
    mem.store_usize(base + 768, mem.literal("stdillum-F9"))
    mem.store_usize(base + 776, spec_cie_illum_f9())
    mem.store_i32(base + 784, 162)
    mem.store_i32(base + 788, 1)
    mem.store_usize(base + 792, mem.literal("stdillum-F10"))
    mem.store_usize(base + 800, spec_cie_illum_f10())
    mem.store_i32(base + 808, 162)
    mem.store_i32(base + 812, 1)
    mem.store_usize(base + 816, mem.literal("stdillum-F11"))
    mem.store_usize(base + 824, spec_cie_illum_f11())
    mem.store_i32(base + 832, 162)
    mem.store_i32(base + 836, 1)
    mem.store_usize(base + 840, mem.literal("stdillum-F12"))
    mem.store_usize(base + 848, spec_cie_illum_f12())
    mem.store_i32(base + 856, 162)
    mem.store_i32(base + 860, 1)
    mem.store_usize(base + 864, mem.literal("illum-acesD60"))
    mem.store_usize(base + 872, spec_aces_illum_d60())
    mem.store_i32(base + 880, 214)
    mem.store_i32(base + 884, 1)
    mem.store_usize(base + 888, mem.literal("canon_eos_100d_r"))
    mem.store_usize(base + 896, spec_canon_eos_100d_r())
    mem.store_i32(base + 904, 70)
    mem.store_usize(base + 912, mem.literal("canon_eos_100d_g"))
    mem.store_usize(base + 920, spec_canon_eos_100d_g())
    mem.store_i32(base + 928, 70)
    mem.store_usize(base + 936, mem.literal("canon_eos_100d_b"))
    mem.store_usize(base + 944, spec_canon_eos_100d_b())
    mem.store_i32(base + 952, 70)
    mem.store_usize(base + 960, mem.literal("canon_eos_1dx_mkii_r"))
    mem.store_usize(base + 968, spec_canon_eos_1dx_mkii_r())
    mem.store_i32(base + 976, 70)
    mem.store_usize(base + 984, mem.literal("canon_eos_1dx_mkii_g"))
    mem.store_usize(base + 992, spec_canon_eos_1dx_mkii_g())
    mem.store_i32(base + 1000, 70)
    mem.store_usize(base + 1008, mem.literal("canon_eos_1dx_mkii_b"))
    mem.store_usize(base + 1016, spec_canon_eos_1dx_mkii_b())
    mem.store_i32(base + 1024, 70)
    mem.store_usize(base + 1032, mem.literal("canon_eos_200d_r"))
    mem.store_usize(base + 1040, spec_canon_eos_200d_r())
    mem.store_i32(base + 1048, 70)
    mem.store_usize(base + 1056, mem.literal("canon_eos_200d_g"))
    mem.store_usize(base + 1064, spec_canon_eos_200d_g())
}

fn init_named_spectra_3(base: usize) {
    mem.store_i32(base + 1072, 70)
    mem.store_usize(base + 1080, mem.literal("canon_eos_200d_b"))
    mem.store_usize(base + 1088, spec_canon_eos_200d_b())
    mem.store_i32(base + 1096, 70)
    mem.store_usize(base + 1104, mem.literal("canon_eos_200d_mkii_r"))
    mem.store_usize(base + 1112, spec_canon_eos_200d_mkii_r())
    mem.store_i32(base + 1120, 70)
    mem.store_usize(base + 1128, mem.literal("canon_eos_200d_mkii_g"))
    mem.store_usize(base + 1136, spec_canon_eos_200d_mkii_g())
    mem.store_i32(base + 1144, 70)
    mem.store_usize(base + 1152, mem.literal("canon_eos_200d_mkii_b"))
    mem.store_usize(base + 1160, spec_canon_eos_200d_mkii_b())
    mem.store_i32(base + 1168, 70)
    mem.store_usize(base + 1176, mem.literal("canon_eos_5d_r"))
    mem.store_usize(base + 1184, spec_canon_eos_5d_r())
    mem.store_i32(base + 1192, 70)
    mem.store_usize(base + 1200, mem.literal("canon_eos_5d_g"))
    mem.store_usize(base + 1208, spec_canon_eos_5d_g())
    mem.store_i32(base + 1216, 70)
    mem.store_usize(base + 1224, mem.literal("canon_eos_5d_b"))
    mem.store_usize(base + 1232, spec_canon_eos_5d_b())
    mem.store_i32(base + 1240, 70)
    mem.store_usize(base + 1248, mem.literal("canon_eos_5d_mkii_r"))
    mem.store_usize(base + 1256, spec_canon_eos_5d_mkii_r())
    mem.store_i32(base + 1264, 70)
    mem.store_usize(base + 1272, mem.literal("canon_eos_5d_mkii_g"))
    mem.store_usize(base + 1280, spec_canon_eos_5d_mkii_g())
    mem.store_i32(base + 1288, 70)
    mem.store_usize(base + 1296, mem.literal("canon_eos_5d_mkii_b"))
    mem.store_usize(base + 1304, spec_canon_eos_5d_mkii_b())
    mem.store_i32(base + 1312, 70)
    mem.store_usize(base + 1320, mem.literal("canon_eos_5d_mkiii_r"))
    mem.store_usize(base + 1328, spec_canon_eos_5d_mkiii_r())
    mem.store_i32(base + 1336, 70)
    mem.store_usize(base + 1344, mem.literal("canon_eos_5d_mkiii_g"))
    mem.store_usize(base + 1352, spec_canon_eos_5d_mkiii_g())
    mem.store_i32(base + 1360, 70)
    mem.store_usize(base + 1368, mem.literal("canon_eos_5d_mkiii_b"))
    mem.store_usize(base + 1376, spec_canon_eos_5d_mkiii_b())
    mem.store_i32(base + 1384, 70)
    mem.store_usize(base + 1392, mem.literal("canon_eos_5d_mkiv_r"))
    mem.store_usize(base + 1400, spec_canon_eos_5d_mkiv_r())
    mem.store_i32(base + 1408, 70)
    mem.store_usize(base + 1416, mem.literal("canon_eos_5d_mkiv_g"))
    mem.store_usize(base + 1424, spec_canon_eos_5d_mkiv_g())
    mem.store_i32(base + 1432, 70)
    mem.store_usize(base + 1440, mem.literal("canon_eos_5d_mkiv_b"))
    mem.store_usize(base + 1448, spec_canon_eos_5d_mkiv_b())
    mem.store_i32(base + 1456, 70)
    mem.store_usize(base + 1464, mem.literal("canon_eos_5ds_r"))
}

fn init_named_spectra_4(base: usize) {
    mem.store_usize(base + 1472, spec_canon_eos_5ds_r())
    mem.store_i32(base + 1480, 70)
    mem.store_usize(base + 1488, mem.literal("canon_eos_5ds_g"))
    mem.store_usize(base + 1496, spec_canon_eos_5ds_g())
    mem.store_i32(base + 1504, 70)
    mem.store_usize(base + 1512, mem.literal("canon_eos_5ds_b"))
    mem.store_usize(base + 1520, spec_canon_eos_5ds_b())
    mem.store_i32(base + 1528, 70)
    mem.store_usize(base + 1536, mem.literal("canon_eos_m_r"))
    mem.store_usize(base + 1544, spec_canon_eos_m_r())
    mem.store_i32(base + 1552, 70)
    mem.store_usize(base + 1560, mem.literal("canon_eos_m_g"))
    mem.store_usize(base + 1568, spec_canon_eos_m_g())
    mem.store_i32(base + 1576, 70)
    mem.store_usize(base + 1584, mem.literal("canon_eos_m_b"))
    mem.store_usize(base + 1592, spec_canon_eos_m_b())
    mem.store_i32(base + 1600, 70)
    mem.store_usize(base + 1608, mem.literal("hasselblad_l1d_20c_r"))
    mem.store_usize(base + 1616, spec_hasselblad_l1d_20c_r())
    mem.store_i32(base + 1624, 70)
    mem.store_usize(base + 1632, mem.literal("hasselblad_l1d_20c_g"))
    mem.store_usize(base + 1640, spec_hasselblad_l1d_20c_g())
    mem.store_i32(base + 1648, 70)
    mem.store_usize(base + 1656, mem.literal("hasselblad_l1d_20c_b"))
    mem.store_usize(base + 1664, spec_hasselblad_l1d_20c_b())
    mem.store_i32(base + 1672, 70)
    mem.store_usize(base + 1680, mem.literal("nikon_d810_r"))
    mem.store_usize(base + 1688, spec_nikon_d810_r())
    mem.store_i32(base + 1696, 70)
    mem.store_usize(base + 1704, mem.literal("nikon_d810_g"))
    mem.store_usize(base + 1712, spec_nikon_d810_g())
    mem.store_i32(base + 1720, 70)
    mem.store_usize(base + 1728, mem.literal("nikon_d810_b"))
    mem.store_usize(base + 1736, spec_nikon_d810_b())
    mem.store_i32(base + 1744, 70)
    mem.store_usize(base + 1752, mem.literal("nikon_d850_r"))
    mem.store_usize(base + 1760, spec_nikon_d850_r())
    mem.store_i32(base + 1768, 70)
    mem.store_usize(base + 1776, mem.literal("nikon_d850_g"))
    mem.store_usize(base + 1784, spec_nikon_d850_g())
    mem.store_i32(base + 1792, 70)
    mem.store_usize(base + 1800, mem.literal("nikon_d850_b"))
    mem.store_usize(base + 1808, spec_nikon_d850_b())
    mem.store_i32(base + 1816, 70)
    mem.store_usize(base + 1824, mem.literal("sony_ilce_6400_r"))
    mem.store_usize(base + 1832, spec_sony_ilce_6400_r())
    mem.store_i32(base + 1840, 70)
    mem.store_usize(base + 1848, mem.literal("sony_ilce_6400_g"))
    mem.store_usize(base + 1856, spec_sony_ilce_6400_g())
    mem.store_i32(base + 1864, 70)
}

fn init_named_spectra_5(base: usize) {
    mem.store_usize(base + 1872, mem.literal("sony_ilce_6400_b"))
    mem.store_usize(base + 1880, spec_sony_ilce_6400_b())
    mem.store_i32(base + 1888, 70)
    mem.store_usize(base + 1896, mem.literal("sony_ilce_7m3_r"))
    mem.store_usize(base + 1904, spec_sony_ilce_7m3_r())
    mem.store_i32(base + 1912, 70)
    mem.store_usize(base + 1920, mem.literal("sony_ilce_7m3_g"))
    mem.store_usize(base + 1928, spec_sony_ilce_7m3_g())
    mem.store_i32(base + 1936, 70)
    mem.store_usize(base + 1944, mem.literal("sony_ilce_7m3_b"))
    mem.store_usize(base + 1952, spec_sony_ilce_7m3_b())
    mem.store_i32(base + 1960, 70)
    mem.store_usize(base + 1968, mem.literal("sony_ilce_7rm3_r"))
    mem.store_usize(base + 1976, spec_sony_ilce_7rm3_r())
    mem.store_i32(base + 1984, 70)
    mem.store_usize(base + 1992, mem.literal("sony_ilce_7rm3_g"))
    mem.store_usize(base + 2000, spec_sony_ilce_7rm3_g())
    mem.store_i32(base + 2008, 70)
    mem.store_usize(base + 2016, mem.literal("sony_ilce_7rm3_b"))
    mem.store_usize(base + 2024, spec_sony_ilce_7rm3_b())
    mem.store_i32(base + 2032, 70)
    mem.store_usize(base + 2040, mem.literal("sony_ilce_9_r"))
    mem.store_usize(base + 2048, spec_sony_ilce_9_r())
    mem.store_i32(base + 2056, 70)
    mem.store_usize(base + 2064, mem.literal("sony_ilce_9_g"))
    mem.store_usize(base + 2072, spec_sony_ilce_9_g())
    mem.store_i32(base + 2080, 70)
    mem.store_usize(base + 2088, mem.literal("sony_ilce_9_b"))
    mem.store_usize(base + 2096, spec_sony_ilce_9_b())
    mem.store_i32(base + 2104, 70)
}

fn init_names_0(base: usize) {
    mem.store_usize(base, mem.literal("R"))
    mem.store_usize(base + 8, mem.literal("G"))
    mem.store_usize(base + 16, mem.literal("B"))
    mem.store_usize(base + 24, mem.literal("Albedo.R"))
    mem.store_usize(base + 32, mem.literal("Albedo.G"))
    mem.store_usize(base + 40, mem.literal("Albedo.B"))
    mem.store_usize(base + 48, mem.literal("P.X"))
    mem.store_usize(base + 56, mem.literal("P.Y"))
    mem.store_usize(base + 64, mem.literal("P.Z"))
    mem.store_usize(base + 72, mem.literal("dzdx"))
    mem.store_usize(base + 80, mem.literal("dzdy"))
    mem.store_usize(base + 88, mem.literal("N.X"))
    mem.store_usize(base + 96, mem.literal("N.Y"))
    mem.store_usize(base + 104, mem.literal("N.Z"))
    mem.store_usize(base + 112, mem.literal("Ns.X"))
    mem.store_usize(base + 120, mem.literal("Ns.Y"))
    mem.store_usize(base + 128, mem.literal("Ns.Z"))
    mem.store_usize(base + 136, mem.literal("u"))
    mem.store_usize(base + 144, mem.literal("v"))
    mem.store_usize(base + 152, mem.literal("Variance.R"))
    mem.store_usize(base + 160, mem.literal("Variance.G"))
    mem.store_usize(base + 168, mem.literal("Variance.B"))
    mem.store_usize(base + 176, mem.literal("RelativeVariance.R"))
    mem.store_usize(base + 184, mem.literal("RelativeVariance.G"))
    mem.store_usize(base + 192, mem.literal("RelativeVariance.B"))
}

fn init_sensor_descs_0(base: usize) {
    mem.store_usize(base, mem.literal("canon_eos_100d"))
    mem.store_usize(base + 8, mem.literal("canon_eos_100d_r"))
    mem.store_usize(base + 16, mem.literal("canon_eos_100d_g"))
    mem.store_usize(base + 24, mem.literal("canon_eos_100d_b"))
    mem.store_usize(base + 32, mem.literal("canon_eos_1dx_mkii"))
    mem.store_usize(base + 40, mem.literal("canon_eos_1dx_mkii_r"))
    mem.store_usize(base + 48, mem.literal("canon_eos_1dx_mkii_g"))
    mem.store_usize(base + 56, mem.literal("canon_eos_1dx_mkii_b"))
    mem.store_usize(base + 64, mem.literal("canon_eos_200d"))
    mem.store_usize(base + 72, mem.literal("canon_eos_200d_r"))
    mem.store_usize(base + 80, mem.literal("canon_eos_200d_g"))
    mem.store_usize(base + 88, mem.literal("canon_eos_200d_b"))
    mem.store_usize(base + 96, mem.literal("canon_eos_200d_mkii"))
    mem.store_usize(base + 104, mem.literal("canon_eos_200d_mkii_r"))
    mem.store_usize(base + 112, mem.literal("canon_eos_200d_mkii_g"))
    mem.store_usize(base + 120, mem.literal("canon_eos_200d_mkii_b"))
    mem.store_usize(base + 128, mem.literal("canon_eos_5d"))
    mem.store_usize(base + 136, mem.literal("canon_eos_5d_r"))
    mem.store_usize(base + 144, mem.literal("canon_eos_5d_g"))
    mem.store_usize(base + 152, mem.literal("canon_eos_5d_b"))
    mem.store_usize(base + 160, mem.literal("canon_eos_5d_mkii"))
    mem.store_usize(base + 168, mem.literal("canon_eos_5d_mkii_r"))
    mem.store_usize(base + 176, mem.literal("canon_eos_5d_mkii_g"))
    mem.store_usize(base + 184, mem.literal("canon_eos_5d_mkii_b"))
    mem.store_usize(base + 192, mem.literal("canon_eos_5d_mkiii"))
    mem.store_usize(base + 200, mem.literal("canon_eos_5d_mkiii_r"))
    mem.store_usize(base + 208, mem.literal("canon_eos_5d_mkiii_g"))
    mem.store_usize(base + 216, mem.literal("canon_eos_5d_mkiii_b"))
    mem.store_usize(base + 224, mem.literal("canon_eos_5d_mkiv"))
    mem.store_usize(base + 232, mem.literal("canon_eos_5d_mkiv_r"))
    mem.store_usize(base + 240, mem.literal("canon_eos_5d_mkiv_g"))
    mem.store_usize(base + 248, mem.literal("canon_eos_5d_mkiv_b"))
    mem.store_usize(base + 256, mem.literal("canon_eos_5ds"))
    mem.store_usize(base + 264, mem.literal("canon_eos_5ds_r"))
    mem.store_usize(base + 272, mem.literal("canon_eos_5ds_g"))
    mem.store_usize(base + 280, mem.literal("canon_eos_5ds_b"))
    mem.store_usize(base + 288, mem.literal("canon_eos_m"))
    mem.store_usize(base + 296, mem.literal("canon_eos_m_r"))
    mem.store_usize(base + 304, mem.literal("canon_eos_m_g"))
    mem.store_usize(base + 312, mem.literal("canon_eos_m_b"))
    mem.store_usize(base + 320, mem.literal("hasselblad_l1d_20c"))
    mem.store_usize(base + 328, mem.literal("hasselblad_l1d_20c_r"))
    mem.store_usize(base + 336, mem.literal("hasselblad_l1d_20c_g"))
    mem.store_usize(base + 344, mem.literal("hasselblad_l1d_20c_b"))
    mem.store_usize(base + 352, mem.literal("nikon_d810"))
    mem.store_usize(base + 360, mem.literal("nikon_d810_r"))
    mem.store_usize(base + 368, mem.literal("nikon_d810_g"))
    mem.store_usize(base + 376, mem.literal("nikon_d810_b"))
    mem.store_usize(base + 384, mem.literal("nikon_d850"))
    mem.store_usize(base + 392, mem.literal("nikon_d850_r"))
}

fn init_sensor_descs_1(base: usize) {
    mem.store_usize(base + 400, mem.literal("nikon_d850_g"))
    mem.store_usize(base + 408, mem.literal("nikon_d850_b"))
    mem.store_usize(base + 416, mem.literal("sony_ilce_6400"))
    mem.store_usize(base + 424, mem.literal("sony_ilce_6400_r"))
    mem.store_usize(base + 432, mem.literal("sony_ilce_6400_g"))
    mem.store_usize(base + 440, mem.literal("sony_ilce_6400_b"))
    mem.store_usize(base + 448, mem.literal("sony_ilce_7m3"))
    mem.store_usize(base + 456, mem.literal("sony_ilce_7m3_r"))
    mem.store_usize(base + 464, mem.literal("sony_ilce_7m3_g"))
    mem.store_usize(base + 472, mem.literal("sony_ilce_7m3_b"))
    mem.store_usize(base + 480, mem.literal("sony_ilce_7rm3"))
    mem.store_usize(base + 488, mem.literal("sony_ilce_7rm3_r"))
    mem.store_usize(base + 496, mem.literal("sony_ilce_7rm3_g"))
    mem.store_usize(base + 504, mem.literal("sony_ilce_7rm3_b"))
    mem.store_usize(base + 512, mem.literal("sony_ilce_9"))
    mem.store_usize(base + 520, mem.literal("sony_ilce_9_r"))
    mem.store_usize(base + 528, mem.literal("sony_ilce_9_g"))
    mem.store_usize(base + 536, mem.literal("sony_ilce_9_b"))
}

pub fn initialize() {
    init_mss_presets(mss_presets())
    init_sensor_descs_0(sensor_descs())
    init_sensor_descs_1(sensor_descs())
    init_named_spectra_0(named_spectra())
    init_named_spectra_1(named_spectra())
    init_named_spectra_2(named_spectra())
    init_named_spectra_3(named_spectra())
    init_named_spectra_4(named_spectra())
    init_named_spectra_5(named_spectra())
    init_names_0(names())
    init_film_seconds_0(film_seconds())
    init_log_level_0(log_level())
    init_disp_edge_scale_0(disp_edge_scale())
}
