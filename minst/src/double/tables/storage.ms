use std.native as mem

// Scene constants and process state. Initialize pointer tables once before dispatching workers.
fn embedded_renderer() -> usize {
    return mem.embed("../../assets/double_renderer.bin", 64)
}

pub fn aces_to_srgb() -> usize {
    return embedded_renderer() + 24192
}

pub fn bssrdf_head() -> usize {
    return mem.static_zero(8, 8)
}

pub fn bssrdf_table_lock() -> usize {
    return mem.static_zero(4, 4)
}

pub fn cc_swatches() -> usize {
    return embedded_renderer() + 256
}

pub fn chromaticities() -> usize {
    return embedded_renderer() + 23760
}

pub fn cs_aces() -> usize {
    return mem.static_zero(224, 8)
}

pub fn cs_dcip3() -> usize {
    return mem.static_zero(224, 8)
}

pub fn cs_rec2020() -> usize {
    return mem.static_zero(224, 8)
}

pub fn cs_srgb() -> usize {
    return mem.static_zero(224, 8)
}

pub fn curve_identity() -> usize {
    return embedded_renderer()
}

pub fn data_window() -> usize {
    return embedded_renderer() + 23794
}

pub fn dcip3_to_srgb() -> usize {
    return embedded_renderer() + 24264
}

pub fn disable_img_tex() -> usize {
    return mem.static_zero(4, 4)
}

pub fn disable_tex_filter() -> usize {
    return mem.static_zero(4, 4)
}

pub fn disp_edge_scale() -> usize {
    return mem.static_zero(8, 8)
}

pub fn display_window() -> usize {
    return embedded_renderer() + 23815
}

pub fn ewa_weights() -> usize {
    return embedded_renderer() + 22736
}

pub fn film_seconds() -> usize {
    return mem.static_zero(8, 8)
}

pub fn flt_cache() -> usize {
    return mem.static_zero(896, 64)
}

pub fn gb_order() -> usize {
    return embedded_renderer() + 23839
}

pub fn io_hooks_init() -> usize {
    return mem.static_zero(4, 4)
}

pub fn lengths() -> usize {
    return embedded_renderer() + 23864
}

pub fn lens_cnt() -> usize {
    return mem.static_zero(4, 4)
}

pub fn lens_stacks() -> usize {
    return mem.static_zero(49920, 8)
}

pub fn log_level() -> usize {
    return mem.static_zero(4, 4)
}

pub fn magic() -> usize {
    return embedded_renderer() + 23889
}

pub fn marble_c() -> usize {
    return embedded_renderer() + 7792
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
    return mem.static_zero(2632, 8)
}

pub fn named_spectra() -> usize {
    return mem.static_zero(2112, 8)
}

pub fn names() -> usize {
    return mem.static_zero(200, 8)
}

pub fn noise_perm() -> usize {
    return embedded_renderer() + 24416
}

pub fn pow10_d() -> usize {
    return embedded_renderer() + 39848
}

pub fn quick_render() -> usize {
    return mem.static_zero(4, 4)
}

pub fn quiet() -> usize {
    return mem.static_zero(4, 4)
}

pub fn rec2020_to_srgb() -> usize {
    return embedded_renderer() + 24336
}

pub fn render_time_seconds() -> usize {
    return embedded_renderer() + 23913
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
    return embedded_renderer() + 23941
}

pub fn scalar_srgb() -> usize {
    return mem.static_zero(2048, 16)
}

pub fn scalar_srgb_state() -> usize {
    return mem.static_zero(4, 4)
}

pub fn sensor_descs() -> usize {
    return mem.static_zero(544, 8)
}

pub fn sensor_lut_buf() -> usize {
    return mem.static_zero(256768, 32)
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
    return embedded_renderer() + 40032
}

pub fn spec_ag_eta() -> usize {
    return embedded_renderer() + 41744
}

pub fn spec_ag_k() -> usize {
    return embedded_renderer() + 42640
}

pub fn spec_al_eta() -> usize {
    return embedded_renderer() + 43536
}

pub fn spec_al_k() -> usize {
    return embedded_renderer() + 44432
}

pub fn spec_au_eta() -> usize {
    return embedded_renderer() + 45328
}

pub fn spec_au_k() -> usize {
    return embedded_renderer() + 46224
}

pub fn spec_canon_eos_100d_b() -> usize {
    return embedded_renderer() + 76624
}

pub fn spec_canon_eos_100d_g() -> usize {
    return embedded_renderer() + 77184
}

pub fn spec_canon_eos_100d_r() -> usize {
    return embedded_renderer() + 77744
}

pub fn spec_canon_eos_1dx_mkii_b() -> usize {
    return embedded_renderer() + 78304
}

pub fn spec_canon_eos_1dx_mkii_g() -> usize {
    return embedded_renderer() + 78864
}

pub fn spec_canon_eos_1dx_mkii_r() -> usize {
    return embedded_renderer() + 79424
}

pub fn spec_canon_eos_200d_b() -> usize {
    return embedded_renderer() + 79984
}

pub fn spec_canon_eos_200d_g() -> usize {
    return embedded_renderer() + 80544
}

pub fn spec_canon_eos_200d_mkii_b() -> usize {
    return embedded_renderer() + 81104
}

pub fn spec_canon_eos_200d_mkii_g() -> usize {
    return embedded_renderer() + 81664
}

pub fn spec_canon_eos_200d_mkii_r() -> usize {
    return embedded_renderer() + 82224
}

pub fn spec_canon_eos_200d_r() -> usize {
    return embedded_renderer() + 82784
}

pub fn spec_canon_eos_5d_b() -> usize {
    return embedded_renderer() + 83344
}

pub fn spec_canon_eos_5d_g() -> usize {
    return embedded_renderer() + 83904
}

pub fn spec_canon_eos_5d_mkii_b() -> usize {
    return embedded_renderer() + 84464
}

pub fn spec_canon_eos_5d_mkii_g() -> usize {
    return embedded_renderer() + 85024
}

pub fn spec_canon_eos_5d_mkii_r() -> usize {
    return embedded_renderer() + 85584
}

pub fn spec_canon_eos_5d_mkiii_b() -> usize {
    return embedded_renderer() + 86144
}

pub fn spec_canon_eos_5d_mkiii_g() -> usize {
    return embedded_renderer() + 86704
}

pub fn spec_canon_eos_5d_mkiii_r() -> usize {
    return embedded_renderer() + 87264
}

pub fn spec_canon_eos_5d_mkiv_b() -> usize {
    return embedded_renderer() + 87824
}

pub fn spec_canon_eos_5d_mkiv_g() -> usize {
    return embedded_renderer() + 88384
}

pub fn spec_canon_eos_5d_mkiv_r() -> usize {
    return embedded_renderer() + 88944
}

pub fn spec_canon_eos_5d_r() -> usize {
    return embedded_renderer() + 89504
}

pub fn spec_canon_eos_5ds_b() -> usize {
    return embedded_renderer() + 90064
}

pub fn spec_canon_eos_5ds_g() -> usize {
    return embedded_renderer() + 90624
}

pub fn spec_canon_eos_5ds_r() -> usize {
    return embedded_renderer() + 91184
}

pub fn spec_canon_eos_m_b() -> usize {
    return embedded_renderer() + 91744
}

pub fn spec_canon_eos_m_g() -> usize {
    return embedded_renderer() + 92304
}

pub fn spec_canon_eos_m_r() -> usize {
    return embedded_renderer() + 92864
}

pub fn spec_cie_illum_a() -> usize {
    return embedded_renderer() + 47120
}

pub fn spec_cie_illum_d5000() -> usize {
    return embedded_renderer() + 48832
}

pub fn spec_cie_illum_d6500() -> usize {
    return embedded_renderer() + 50544
}

pub fn spec_cie_illum_f1() -> usize {
    return embedded_renderer() + 52256
}

pub fn spec_cie_illum_f10() -> usize {
    return embedded_renderer() + 53552
}

pub fn spec_cie_illum_f11() -> usize {
    return embedded_renderer() + 54848
}

pub fn spec_cie_illum_f12() -> usize {
    return embedded_renderer() + 56144
}

pub fn spec_cie_illum_f2() -> usize {
    return embedded_renderer() + 57440
}

pub fn spec_cie_illum_f3() -> usize {
    return embedded_renderer() + 58736
}

pub fn spec_cie_illum_f4() -> usize {
    return embedded_renderer() + 60032
}

pub fn spec_cie_illum_f5() -> usize {
    return embedded_renderer() + 61328
}

pub fn spec_cie_illum_f6() -> usize {
    return embedded_renderer() + 62624
}

pub fn spec_cie_illum_f7() -> usize {
    return embedded_renderer() + 63920
}

pub fn spec_cie_illum_f8() -> usize {
    return embedded_renderer() + 65216
}

pub fn spec_cie_illum_f9() -> usize {
    return embedded_renderer() + 66512
}

pub fn spec_cie_s0() -> usize {
    return embedded_renderer() + 8008
}

pub fn spec_cie_s1() -> usize {
    return embedded_renderer() + 8864
}

pub fn spec_cie_s2() -> usize {
    return embedded_renderer() + 9720
}

pub fn spec_cie_s_lambda() -> usize {
    return embedded_renderer() + 10576
}

pub fn spec_cie_x() -> usize {
    return embedded_renderer() + 11432
}

pub fn spec_cie_xyz() -> usize {
    return embedded_renderer() + 24672
}

pub fn spec_cie_y() -> usize {
    return embedded_renderer() + 15200
}

pub fn spec_cie_z() -> usize {
    return embedded_renderer() + 18968
}

pub fn spec_cu_eta() -> usize {
    return embedded_renderer() + 69760
}

pub fn spec_cu_k() -> usize {
    return embedded_renderer() + 70656
}

pub fn spec_cu_zn_eta() -> usize {
    return embedded_renderer() + 67808
}

pub fn spec_cu_zn_k() -> usize {
    return embedded_renderer() + 68784
}

pub fn spec_glass_baf10_eta() -> usize {
    return embedded_renderer() + 71552
}

pub fn spec_glass_bk7_eta() -> usize {
    return embedded_renderer() + 71984
}

pub fn spec_glass_fk51_a_eta() -> usize {
    return embedded_renderer() + 72448
}

pub fn spec_glass_lasf9_eta() -> usize {
    return embedded_renderer() + 72912
}

pub fn spec_glass_sf10_eta() -> usize {
    return embedded_renderer() + 73328
}

pub fn spec_glass_sf11_eta() -> usize {
    return embedded_renderer() + 73744
}

pub fn spec_glass_sf5_eta() -> usize {
    return embedded_renderer() + 74160
}

pub fn spec_hasselblad_l1d_20c_b() -> usize {
    return embedded_renderer() + 93424
}

pub fn spec_hasselblad_l1d_20c_g() -> usize {
    return embedded_renderer() + 93984
}

pub fn spec_hasselblad_l1d_20c_r() -> usize {
    return embedded_renderer() + 94544
}

pub fn spec_info() -> usize {
    return embedded_renderer() + 23965
}

pub fn spec_mg_o_eta() -> usize {
    return embedded_renderer() + 74576
}

pub fn spec_mg_o_k() -> usize {
    return embedded_renderer() + 75056
}

pub fn spec_nikon_d810_b() -> usize {
    return embedded_renderer() + 95104
}

pub fn spec_nikon_d810_g() -> usize {
    return embedded_renderer() + 95664
}

pub fn spec_nikon_d810_r() -> usize {
    return embedded_renderer() + 96224
}

pub fn spec_nikon_d850_b() -> usize {
    return embedded_renderer() + 96784
}

pub fn spec_nikon_d850_g() -> usize {
    return embedded_renderer() + 97344
}

pub fn spec_nikon_d850_r() -> usize {
    return embedded_renderer() + 97904
}

pub fn spec_sony_ilce_6400_b() -> usize {
    return embedded_renderer() + 98464
}

pub fn spec_sony_ilce_6400_g() -> usize {
    return embedded_renderer() + 99024
}

pub fn spec_sony_ilce_6400_r() -> usize {
    return embedded_renderer() + 99584
}

pub fn spec_sony_ilce_7m3_b() -> usize {
    return embedded_renderer() + 100144
}

pub fn spec_sony_ilce_7m3_g() -> usize {
    return embedded_renderer() + 100704
}

pub fn spec_sony_ilce_7m3_r() -> usize {
    return embedded_renderer() + 101264
}

pub fn spec_sony_ilce_7rm3_b() -> usize {
    return embedded_renderer() + 101824
}

pub fn spec_sony_ilce_7rm3_g() -> usize {
    return embedded_renderer() + 102384
}

pub fn spec_sony_ilce_7rm3_r() -> usize {
    return embedded_renderer() + 102944
}

pub fn spec_sony_ilce_9_b() -> usize {
    return embedded_renderer() + 103504
}

pub fn spec_sony_ilce_9_g() -> usize {
    return embedded_renderer() + 104064
}

pub fn spec_sony_ilce_9_r() -> usize {
    return embedded_renderer() + 104624
}

pub fn spec_ti_o2_eta() -> usize {
    return embedded_renderer() + 75536
}

pub fn spec_ti_o2_k() -> usize {
    return embedded_renderer() + 76080
}

pub fn srgb_rgb_from_xyz_fb() -> usize {
    return embedded_renderer() + 39776
}

pub fn standard() -> usize {
    return embedded_renderer() + 24038
}

pub fn stat_count() -> usize {
    return mem.static_zero(4, 4)
}

pub fn stat_slots() -> usize {
    return mem.static_zero(4096, 8)
}

pub fn u_rho() -> usize {
    return embedded_renderer() + 7408
}

pub fn uc_rho() -> usize {
    return embedded_renderer() + 7664
}

pub fn wb_lms_from_xyz() -> usize {
    return embedded_renderer() + 7168
}

pub fn wb_srgb_rfx_fb() -> usize {
    return embedded_renderer() + 7240
}

pub fn wb_xyz_from_lms() -> usize {
    return embedded_renderer() + 7312
}

pub fn zsobol_perms_packed() -> usize {
    return embedded_renderer() + 7384
}

fn init_disp_edge_scale_0(base: usize) {
    mem.store_f64(base, 1.0)
}

fn init_film_seconds_0(base: usize) {
    mem.store_f64(base, 0.0)
}

fn init_log_level_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_mss_presets_0(base: usize) {
    mem.store_usize(base, mem.literal("Apple"))
    mem.store_f64(base + 8, 0.003000000026077032)
    mem.store_f64(base + 16, 0.0034000000450760126)
    mem.store_f64(base + 24, 0.04600000008940697)
    mem.store_f64(base + 32, 2.2899999618530273)
    mem.store_f64(base + 40, 2.390000104904175)
    mem.store_f64(base + 48, 1.9700000286102295)
    mem.store_usize(base + 56, mem.literal("Chicken1"))
    mem.store_f64(base + 64, 0.014999999664723873)
    mem.store_f64(base + 72, 0.07699999958276749)
    mem.store_f64(base + 80, 0.1899999976158142)
    mem.store_f64(base + 88, 0.15000000596046448)
    mem.store_f64(base + 96, 0.20999999344348907)
    mem.store_f64(base + 104, 0.3799999952316284)
    mem.store_usize(base + 112, mem.literal("Chicken2"))
    mem.store_f64(base + 120, 0.017999999225139618)
    mem.store_f64(base + 128, 0.08799999952316284)
    mem.store_f64(base + 136, 0.2)
    mem.store_f64(base + 144, 0.1899999976158142)
    mem.store_f64(base + 152, 0.25)
    mem.store_f64(base + 160, 0.3199999928474426)
    mem.store_usize(base + 168, mem.literal("Cream"))
    mem.store_f64(base + 176, 0.00019999999494757503)
    mem.store_f64(base + 184, 0.00279999990016222)
    mem.store_f64(base + 192, 0.016300000250339508)
    mem.store_f64(base + 200, 7.380000114440918)
    mem.store_f64(base + 208, 5.46999979019165)
    mem.store_f64(base + 216, 3.1500000953674316)
    mem.store_usize(base + 224, mem.literal("Ketchup"))
    mem.store_f64(base + 232, 0.061000000685453415)
    mem.store_f64(base + 240, 0.9700000286102295)
    mem.store_f64(base + 248, 1.4500000476837158)
    mem.store_f64(base + 256, 0.18000000715255737)
    mem.store_f64(base + 264, 0.07000000029802322)
    mem.store_f64(base + 272, 0.03)
    mem.store_usize(base + 280, mem.literal("Marble"))
    mem.store_f64(base + 288, 0.002099999925121665)
    mem.store_f64(base + 296, 0.004100000020116568)
    mem.store_f64(base + 304, 0.0071000000461936)
    mem.store_f64(base + 312, 2.190000057220459)
    mem.store_f64(base + 320, 2.619999885559082)
    mem.store_f64(base + 328, 3.0)
    mem.store_usize(base + 336, mem.literal("Potato"))
    mem.store_f64(base + 344, 0.002400000113993883)
    mem.store_f64(base + 352, 0.008999999612569809)
    mem.store_f64(base + 360, 0.11999999731779099)
    mem.store_f64(base + 368, 0.6800000071525574)
    mem.store_f64(base + 376, 0.7)
    mem.store_f64(base + 384, 0.550000011920929)
    mem.store_usize(base + 392, mem.literal("Skimmilk"))
}

fn init_mss_presets_1(base: usize) {
    mem.store_f64(base + 400, 0.00139999995008111)
    mem.store_f64(base + 408, 0.0025)
    mem.store_f64(base + 416, 0.0142000000923872)
    mem.store_f64(base + 424, 0.7)
    mem.store_f64(base + 432, 1.2200000286102295)
    mem.store_f64(base + 440, 1.9)
    mem.store_usize(base + 448, mem.literal("Skin1"))
    mem.store_f64(base + 456, 0.03200000151991844)
    mem.store_f64(base + 464, 0.17000000178813934)
    mem.store_f64(base + 472, 0.47999998927116394)
    mem.store_f64(base + 480, 0.7400000095367432)
    mem.store_f64(base + 488, 0.8799999952316284)
    mem.store_f64(base + 496, 1.0099999904632568)
    mem.store_usize(base + 504, mem.literal("Skin2"))
    mem.store_f64(base + 512, 0.013000000268220901)
    mem.store_f64(base + 520, 0.07000000029802322)
    mem.store_f64(base + 528, 0.14499999582767487)
    mem.store_f64(base + 536, 1.090000033378601)
    mem.store_f64(base + 544, 1.590000033378601)
    mem.store_f64(base + 552, 1.7899999618530273)
    mem.store_usize(base + 560, mem.literal("Spectralon"))
    mem.store_f64(base + 568, 0.0)
    mem.store_f64(base + 576, 0.0)
    mem.store_f64(base + 584, 0.0)
    mem.store_f64(base + 592, 11.600000381469727)
    mem.store_f64(base + 600, 20.399999618530273)
    mem.store_f64(base + 608, 14.899999618530273)
    mem.store_usize(base + 616, mem.literal("Wholemilk"))
    mem.store_f64(base + 624, 0.0010999999940395355)
    mem.store_f64(base + 632, 0.002400000113993883)
    mem.store_f64(base + 640, 0.014000000432133675)
    mem.store_f64(base + 648, 2.549999952316284)
    mem.store_f64(base + 656, 3.2100000381469727)
    mem.store_f64(base + 664, 3.7699999809265137)
    mem.store_usize(base + 672, mem.literal("Lowfat Milk"))
    mem.store_f64(base + 680, 0.0028750000055879354)
    mem.store_f64(base + 688, 0.005750000011175871)
    mem.store_f64(base + 696, 0.011500000022351742)
    mem.store_f64(base + 704, 0.8918700218200684)
    mem.store_f64(base + 712, 1.5135999917984009)
    mem.store_f64(base + 720, 2.5320000648498535)
    mem.store_usize(base + 728, mem.literal("Reduced Milk"))
    mem.store_f64(base + 736, 0.0025555999018251896)
    mem.store_f64(base + 744, 0.005111100152134895)
    mem.store_f64(base + 752, 0.012777999974787235)
    mem.store_f64(base + 760, 2.48580002784729)
    mem.store_f64(base + 768, 3.1668999195098877)
    mem.store_f64(base + 776, 4.521399974822998)
    mem.store_usize(base + 784, mem.literal("Regular Milk"))
    mem.store_f64(base + 792, 0.0015333000337705016)
}

fn init_mss_presets_2(base: usize) {
    mem.store_f64(base + 800, 0.004600000102072954)
    mem.store_f64(base + 808, 0.019933000206947327)
    mem.store_f64(base + 816, 4.551300048828125)
    mem.store_f64(base + 824, 5.829400062561035)
    mem.store_f64(base + 832, 7.136000156402588)
    mem.store_usize(base + 840, mem.literal("Espresso"))
    mem.store_f64(base + 848, 4.798399925231934)
    mem.store_f64(base + 856, 6.575099945068359)
    mem.store_f64(base + 864, 8.849300384521484)
    mem.store_f64(base + 872, 0.7237799763679504)
    mem.store_f64(base + 880, 0.8455700278282166)
    mem.store_f64(base + 888, 1.0247000455856323)
    mem.store_usize(base + 896, mem.literal("Mint Mocha Coffee"))
    mem.store_f64(base + 904, 3.7720000743865967)
    mem.store_f64(base + 912, 5.822800159454346)
    mem.store_f64(base + 920, 7.820000171661377)
    mem.store_f64(base + 928, 0.31602001190185547)
    mem.store_f64(base + 936, 0.38537999987602234)
    mem.store_f64(base + 944, 0.48131000995635986)
    mem.store_usize(base + 952, mem.literal("Lowfat Soy Milk"))
    mem.store_f64(base + 960, 0.0014375000027939677)
    mem.store_f64(base + 968, 0.0071875001303851604)
    mem.store_f64(base + 976, 0.035937000066041946)
    mem.store_f64(base + 984, 0.305759996175766)
    mem.store_f64(base + 992, 0.3423300087451935)
    mem.store_f64(base + 1000, 0.6166399717330933)
    mem.store_usize(base + 1008, mem.literal("Regular Soy Milk"))
    mem.store_f64(base + 1016, 0.001916700042784214)
    mem.store_f64(base + 1024, 0.009583299979567528)
    mem.store_f64(base + 1032, 0.06516700237989426)
    mem.store_f64(base + 1040, 0.5922300219535828)
    mem.store_f64(base + 1048, 0.7386599779129028)
    mem.store_f64(base + 1056, 1.4693000316619873)
    mem.store_usize(base + 1064, mem.literal("Lowfat Chocolate Milk"))
    mem.store_f64(base + 1072, 0.011500000022351742)
    mem.store_f64(base + 1080, 0.03680000081658363)
    mem.store_f64(base + 1088, 0.15639999508857727)
    mem.store_f64(base + 1096, 0.6492499709129333)
    mem.store_f64(base + 1104, 0.8391600251197815)
    mem.store_f64(base + 1112, 1.1057000160217285)
    mem.store_usize(base + 1120, mem.literal("Regular Chocolate Milk"))
    mem.store_f64(base + 1128, 0.01006300002336502)
    mem.store_f64(base + 1136, 0.04312499985098839)
    mem.store_f64(base + 1144, 0.14374999701976776)
    mem.store_f64(base + 1152, 1.4585000276565552)
    mem.store_f64(base + 1160, 2.1289000511169434)
    mem.store_f64(base + 1168, 2.952699899673462)
    mem.store_usize(base + 1176, mem.literal("Coke"))
    mem.store_f64(base + 1184, 0.10013999789953232)
    mem.store_f64(base + 1192, 0.16503000259399414)
}

fn init_mss_presets_3(base: usize) {
    mem.store_f64(base + 1200, 0.2468000054359436)
    mem.store_f64(base + 1208, 8.905299910111353e-5)
    mem.store_f64(base + 1216, 8.371999865630642e-5)
    mem.store_f64(base + 1224, 0.0)
    mem.store_usize(base + 1232, mem.literal("Pepsi"))
    mem.store_f64(base + 1240, 0.09164100140333176)
    mem.store_f64(base + 1248, 0.1415800005197525)
    mem.store_f64(base + 1256, 0.20728999376296997)
    mem.store_f64(base + 1264, 6.169699918245897e-5)
    mem.store_f64(base + 1272, 4.2563999159028754e-5)
    mem.store_f64(base + 1280, 0.0)
    mem.store_usize(base + 1288, mem.literal("Sprite"))
    mem.store_f64(base + 1296, 0.0018860000418499112)
    mem.store_f64(base + 1304, 0.0018307999707758427)
    mem.store_f64(base + 1312, 0.002002499997615814)
    mem.store_f64(base + 1320, 6.030600161466282e-6)
    mem.store_f64(base + 1328, 6.413899882318219e-6)
    mem.store_f64(base + 1336, 6.5504000303917564e-6)
    mem.store_usize(base + 1344, mem.literal("Gatorade"))
    mem.store_f64(base + 1352, 0.024793999269604683)
    mem.store_f64(base + 1360, 0.01928899995982647)
    mem.store_f64(base + 1368, 0.00887800008058548)
    mem.store_f64(base + 1376, 0.0024574000854045153)
    mem.store_f64(base + 1384, 0.0030070000793784857)
    mem.store_f64(base + 1392, 0.003732499899342656)
    mem.store_usize(base + 1400, mem.literal("Chardonnay"))
    mem.store_f64(base + 1408, 0.010781999677419662)
    mem.store_f64(base + 1416, 0.01185499969869852)
    mem.store_f64(base + 1424, 0.023996999487280846)
    mem.store_f64(base + 1432, 1.7981999917537905e-5)
    mem.store_f64(base + 1440, 1.3758000022789929e-5)
    mem.store_f64(base + 1448, 1.2022999726468697e-5)
    mem.store_usize(base + 1456, mem.literal("White Zinfandel"))
    mem.store_f64(base + 1464, 0.012071999721229076)
    mem.store_f64(base + 1472, 0.016184000298380852)
    mem.store_f64(base + 1480, 0.019843000918626785)
    mem.store_f64(base + 1488, 1.7500999092590064e-5)
    mem.store_f64(base + 1496, 1.9069000700255856e-5)
    mem.store_f64(base + 1504, 1.2880000213044696e-5)
    mem.store_usize(base + 1512, mem.literal("Merlot"))
    mem.store_f64(base + 1520, 0.11631999909877777)
    mem.store_f64(base + 1528, 0.251910001039505)
    mem.store_f64(base + 1536, 0.29434001445770264)
    mem.store_f64(base + 1544, 2.1129000742803328e-5)
    mem.store_f64(base + 1552, 0.0)
    mem.store_f64(base + 1560, 0.0)
    mem.store_usize(base + 1568, mem.literal("Budweiser Beer"))
    mem.store_f64(base + 1576, 0.011491999961435795)
    mem.store_f64(base + 1584, 0.024910999462008476)
    mem.store_f64(base + 1592, 0.0577859990298748)
}

fn init_mss_presets_4(base: usize) {
    mem.store_f64(base + 1600, 2.4356000722036697e-5)
    mem.store_f64(base + 1608, 2.4078999558696523e-5)
    mem.store_f64(base + 1616, 1.0564000149315689e-5)
    mem.store_usize(base + 1624, mem.literal("Coors Light Beer"))
    mem.store_f64(base + 1632, 0.006163999903947115)
    mem.store_f64(base + 1640, 0.01398400031030178)
    mem.store_f64(base + 1648, 0.03498300164937973)
    mem.store_f64(base + 1656, 5.092200080980547e-5)
    mem.store_f64(base + 1664, 4.301000080886297e-5)
    mem.store_f64(base + 1672, 0.0)
    mem.store_usize(base + 1680, mem.literal("Clorox"))
    mem.store_f64(base + 1688, 0.00335419992916286)
    mem.store_f64(base + 1696, 0.014891999773681164)
    mem.store_f64(base + 1704, 0.02629699930548668)
    mem.store_f64(base + 1712, 0.002403500024229288)
    mem.store_f64(base + 1720, 0.0031373000238090754)
    mem.store_f64(base + 1728, 0.003990999888628721)
    mem.store_usize(base + 1736, mem.literal("Apple Juice"))
    mem.store_f64(base + 1744, 0.01295700017362833)
    mem.store_f64(base + 1752, 0.023740999400615692)
    mem.store_f64(base + 1760, 0.05218400061130524)
    mem.store_f64(base + 1768, 0.00013611999747809023)
    mem.store_f64(base + 1776, 0.00015835999511182308)
    mem.store_f64(base + 1784, 0.00022699999681208283)
    mem.store_usize(base + 1792, mem.literal("Cranberry Juice"))
    mem.store_f64(base + 1800, 0.03943699970841408)
    mem.store_f64(base + 1808, 0.09422300010919571)
    mem.store_f64(base + 1816, 0.12426000088453293)
    mem.store_f64(base + 1824, 0.00010402000043541193)
    mem.store_f64(base + 1832, 0.00011646000348264351)
    mem.store_f64(base + 1840, 7.813899719621986e-5)
    mem.store_usize(base + 1848, mem.literal("Grape Juice"))
    mem.store_f64(base + 1856, 0.1040399968624115)
    mem.store_f64(base + 1864, 0.23958000540733337)
    mem.store_f64(base + 1872, 0.2932499945163727)
    mem.store_f64(base + 1880, 5.38200001756195e-5)
    mem.store_f64(base + 1888, 0.0)
    mem.store_f64(base + 1896, 0.0)
    mem.store_usize(base + 1904, mem.literal("Ruby Grapefruit Juice"))
    mem.store_f64(base + 1912, 0.0858670026063919)
    mem.store_f64(base + 1920, 0.18313999474048615)
    mem.store_f64(base + 1928, 0.25262001156806946)
    mem.store_f64(base + 1936, 0.01100200042128563)
    mem.store_f64(base + 1944, 0.01092700008302927)
    mem.store_f64(base + 1952, 0.011036000214517117)
    mem.store_usize(base + 1960, mem.literal("White Grapefruit Juice"))
    mem.store_f64(base + 1968, 0.013799999840557575)
    mem.store_f64(base + 1976, 0.018830999732017517)
    mem.store_f64(base + 1984, 0.05678100138902664)
    mem.store_f64(base + 1992, 0.22825999557971954)
}

fn init_mss_presets_5(base: usize) {
    mem.store_f64(base + 2000, 0.23997999727725983)
    mem.store_f64(base + 2008, 0.3274799883365631)
    mem.store_usize(base + 2016, mem.literal("Shampoo"))
    mem.store_f64(base + 2024, 0.014107000082731247)
    mem.store_f64(base + 2032, 0.04569299891591072)
    mem.store_f64(base + 2040, 0.06171699985861778)
    mem.store_f64(base + 2048, 0.0007175999926403165)
    mem.store_f64(base + 2056, 0.0008302999776788056)
    mem.store_f64(base + 2064, 0.0009015999967232347)
    mem.store_usize(base + 2072, mem.literal("Strawberry Shampoo"))
    mem.store_f64(base + 2080, 0.01448999997228384)
    mem.store_f64(base + 2088, 0.05795999988913536)
    mem.store_f64(base + 2096, 0.07582300156354904)
    mem.store_f64(base + 2104, 0.00015670999709982425)
    mem.store_f64(base + 2112, 0.00015947000065352768)
    mem.store_f64(base + 2120, 1.5180000445980113e-5)
    mem.store_usize(base + 2128, mem.literal("Head & Shoulders Shampoo"))
    mem.store_f64(base + 2136, 0.08462099730968475)
    mem.store_f64(base + 2144, 0.15688000619411469)
    mem.store_f64(base + 2152, 0.20364999771118164)
    mem.store_f64(base + 2160, 0.023804999887943268)
    mem.store_f64(base + 2168, 0.028804000467061996)
    mem.store_f64(base + 2176, 0.03430600091814995)
    mem.store_usize(base + 2184, mem.literal("Lemon Tea Powder"))
    mem.store_f64(base + 2192, 2.428800106048584)
    mem.store_f64(base + 2200, 4.575699806213379)
    mem.store_f64(base + 2208, 7.212699890136719)
    mem.store_f64(base + 2216, 0.04022400081157684)
    mem.store_f64(base + 2224, 0.045263998210430145)
    mem.store_f64(base + 2232, 0.05108100175857544)
    mem.store_usize(base + 2240, mem.literal("Orange Powder"))
    mem.store_f64(base + 2248, 0.0014489999739453197)
    mem.store_f64(base + 2256, 0.0034409998916089535)
    mem.store_f64(base + 2264, 0.00786300003528595)
    mem.store_f64(base + 2272, 0.00015617000462953)
    mem.store_f64(base + 2280, 0.00017482000112067908)
    mem.store_f64(base + 2288, 0.0001762000028975308)
    mem.store_usize(base + 2296, mem.literal("Pink Lemonade Powder"))
    mem.store_f64(base + 2304, 0.0011650000233203173)
    mem.store_f64(base + 2312, 0.002366000087931752)
    mem.store_f64(base + 2320, 0.0031950001139193773)
    mem.store_f64(base + 2328, 0.00012103000335628167)
    mem.store_f64(base + 2336, 0.0001307299971813336)
    mem.store_f64(base + 2344, 0.00012527999933809042)
    mem.store_usize(base + 2352, mem.literal("Cappuccino Powder"))
    mem.store_f64(base + 2360, 35.84400177001953)
    mem.store_f64(base + 2368, 49.547000885009766)
    mem.store_f64(base + 2376, 61.08399963378906)
    mem.store_f64(base + 2384, 1.8436000347137451)
    mem.store_f64(base + 2392, 2.585099935531616)
}

fn init_mss_presets_6(base: usize) {
    mem.store_f64(base + 2400, 2.1661999225616455)
    mem.store_usize(base + 2408, mem.literal("Salt Powder"))
    mem.store_f64(base + 2416, 0.28415000438690186)
    mem.store_f64(base + 2424, 0.3257000148296356)
    mem.store_f64(base + 2432, 0.34147998690605164)
    mem.store_f64(base + 2440, 0.027333000674843788)
    mem.store_f64(base + 2448, 0.032451000064611435)
    mem.store_f64(base + 2456, 0.031978998333215714)
    mem.store_usize(base + 2464, mem.literal("Sugar Powder"))
    mem.store_f64(base + 2472, 0.012637999840080738)
    mem.store_f64(base + 2480, 0.031051000580191612)
    mem.store_f64(base + 2488, 0.05012400075793266)
    mem.store_f64(base + 2496, 0.0002227200020570308)
    mem.store_f64(base + 2504, 0.000255129998549819)
    mem.store_f64(base + 2512, 0.00027099999715574086)
    mem.store_usize(base + 2520, mem.literal("Suisse Mocha Powder"))
    mem.store_f64(base + 2528, 17.50200080871582)
    mem.store_f64(base + 2536, 27.003999710083008)
    mem.store_f64(base + 2544, 35.43299865722656)
    mem.store_f64(base + 2552, 2.7978999614715576)
    mem.store_f64(base + 2560, 3.5452001094818115)
    mem.store_f64(base + 2568, 4.33650016784668)
    mem.store_usize(base + 2576, mem.literal("Pacific Ocean Surface Water"))
    mem.store_f64(base + 2584, 0.03184499964118004)
    mem.store_f64(base + 2592, 0.03132399916648865)
    mem.store_f64(base + 2600, 0.030146999284625053)
    mem.store_f64(base + 2608, 0.00017640000442042947)
    mem.store_f64(base + 2616, 0.00032094999914988875)
    mem.store_f64(base + 2624, 0.00019617000361904502)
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
    init_mss_presets_0(mss_presets())
    init_mss_presets_1(mss_presets())
    init_mss_presets_2(mss_presets())
    init_mss_presets_3(mss_presets())
    init_mss_presets_4(mss_presets())
    init_mss_presets_5(mss_presets())
    init_mss_presets_6(mss_presets())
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
