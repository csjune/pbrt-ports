use std.native as mem

// Shared inputs and mutable counters for the unit tests.
fn embedded_fixtures() -> usize {
    return mem.embed("../../assets/double_fixtures.bin", 64)
}

pub fn b_iss56_bgrz() -> usize {
    return embedded_fixtures() + 7734
}

pub fn b_iss56_ga() -> usize {
    return embedded_fixtures() + 8161
}

pub fn b_iss56_gray() -> usize {
    return embedded_fixtures() + 8229
}

pub fn b_iss56_inf() -> usize {
    return embedded_fixtures() + 8245
}

pub fn b_iss56_nan() -> usize {
    return embedded_fixtures() + 8269
}

pub fn b_iss56_srgb() -> usize {
    return embedded_fixtures() + 8293
}

pub fn b_iss56_xyz() -> usize {
    return embedded_fixtures() + 8362
}

pub fn bump_bytes() -> usize {
    return embedded_fixtures() + 11400
}

pub fn bump_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn c_dwa_v2_66r() -> usize {
    return embedded_fixtures() + 2736
}

pub fn c_exr_boff_wrap() -> usize {
    return embedded_fixtures() + 3232
}

pub fn c_exr_comp6() -> usize {
    return embedded_fixtures() + 1760
}

pub fn c_exr_deep_sp() -> usize {
    return embedded_fixtures() + 3328
}

pub fn c_exr_mp_deep() -> usize {
    return embedded_fixtures() + 3460
}

pub fn c_exr_nchunks_ovf() -> usize {
    return embedded_fixtures() + 3628
}

pub fn c_exr_no_nul() -> usize {
    return embedded_fixtures() + 3744
}

pub fn c_exr_none_short() -> usize {
    return embedded_fixtures() + 1892
}

pub fn c_exr_trunc_ch() -> usize {
    return embedded_fixtures() + 3776
}

pub fn c_exr_xsamp2() -> usize {
    return embedded_fixtures() + 3808
}

pub fn c_huf_long() -> usize {
    return embedded_fixtures() + 3856
}

pub fn c_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn c_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn c_piz_chunk() -> usize {
    return embedded_fixtures() + 3916
}

pub fn c_piz_zero_bad() -> usize {
    return embedded_fixtures() + 4572
}

pub fn c_piz_zero_ok() -> usize {
    return embedded_fixtures() + 4580
}

pub fn c_ply_bin_oob() -> usize {
    return embedded_fixtures() + 2024
}

pub fn c_ply_bin_trunc() -> usize {
    return embedded_fixtures() + 2244
}

pub fn c_ply_gz_bad() -> usize {
    return embedded_fixtures() + 2424
}

pub fn c_ply_gz_ok() -> usize {
    return embedded_fixtures() + 2556
}

pub fn c_ply_line() -> usize {
    return mem.literal("ply\nformat ascii 1.0\nelement junk 2\nproperty int tag\nproperty list uchar float weights\nelement vertex 70\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n10 2 0.5 1.5\n20 0\n0 0 0\n1 0 0\n2 0 0\n3 0 0\n4 0 0\n5 0 0\n6 0 0\n7 0 0\n8 0 0\n9 0 0\n10 0 0\n11 0 0\n12 0 0\n13 0 0\n14 0 0\n15 0 0\n16 0 0\n17 0 0\n18 0 0\n19 0 0\n20 0 0\n21 0 0\n22 0 0\n23 0 0\n24 0 0\n25 0 0\n26 0 0\n27 0 0\n28 0 0\n29 0 0\n30 0 0\n31 0 0\n32 0 0\n33 0 0\n34 0 0\n35 0 0\n36 0 0\n37 0 0\n38 0 0\n39 0 0\n40 0 0\n41 0 0\n42 0 0\n43 0 0\n44 0 0\n45 0 0\n46 0 0\n47 0 0\n48 0 0\n49 0 0\n50 0 0\n51 0 0\n52 0 0\n53 0 0\n54 0 0\n55 0 0\n56 0 0\n57 0 0\n58 0 0\n59 0 0\n60 0 0\n61 0 0\n62 0 0\n63 0 0\n64 0 0\n65 0 0\n66 0 0\n67 0 0\n68 0 0\n69 0 0\n70 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69\n")
}

pub fn c_ply_ngon() -> usize {
    return mem.literal("ply\nformat ascii 1.0\nelement junk 2\nproperty int tag\nproperty list uchar float weights\nelement vertex 70\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n10 2 0.5 1.5\n20 0\n0 0 0\n1 1 0\n2 4 0\n3 9 0\n4 16 0\n5 25 0\n6 36 0\n7 49 0\n8 64 0\n9 81 0\n10 100 0\n11 121 0\n12 144 0\n13 169 0\n14 196 0\n15 225 0\n16 256 0\n17 289 0\n18 324 0\n19 361 0\n20 400 0\n21 441 0\n22 484 0\n23 529 0\n24 576 0\n25 625 0\n26 676 0\n27 729 0\n28 784 0\n29 841 0\n30 900 0\n31 961 0\n32 1024 0\n33 1089 0\n34 1156 0\n35 1225 0\n36 1296 0\n37 1369 0\n38 1444 0\n39 1521 0\n40 1600 0\n41 1681 0\n42 1764 0\n43 1849 0\n44 1936 0\n45 2025 0\n46 2116 0\n47 2209 0\n48 2304 0\n49 2401 0\n50 2500 0\n51 2601 0\n52 2704 0\n53 2809 0\n54 2916 0\n55 3025 0\n56 3136 0\n57 3249 0\n58 3364 0\n59 3481 0\n60 3600 0\n61 3721 0\n62 3844 0\n63 3969 0\n64 4096 0\n65 4225 0\n66 4356 0\n67 4489 0\n68 4624 0\n69 4761 0\n70 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69\n")
}

pub fn c_ptex_bad_ext() -> usize {
    return embedded_fixtures() + 4612
}

pub fn c_ptex_black_nbconst() -> usize {
    return embedded_fixtures() + 4772
}

pub fn c_ptex_cap_ch() -> usize {
    return embedded_fixtures() + 4936
}

pub fn c_ptex_cap_nf() -> usize {
    return embedded_fixtures() + 5040
}

pub fn c_ptex_synth() -> usize {
    return embedded_fixtures() + 5144
}

pub fn c_ptex_tri() -> usize {
    return embedded_fixtures() + 5448
}

pub fn c_pxr24_chunk() -> usize {
    return embedded_fixtures() + 5620
}

pub fn c_w16_enc() -> usize {
    return embedded_fixtures() + 5704
}

pub fn clipped_quad() -> usize {
    return embedded_fixtures() + 11072
}

pub fn d_iss47_pfm() -> usize {
    return embedded_fixtures() + 8755
}

pub fn edge_grid() -> usize {
    return embedded_fixtures() + 8784
}

pub fn fp64_cube_i() -> usize {
    return embedded_fixtures() + 5776
}

pub fn fp64_cube_v() -> usize {
    return embedded_fixtures() + 5920
}

pub fn fp64_grid_pbrt() -> usize {
    return mem.literal("MakeNamedMedium \"ug\" \"string type\" [\"uniformgrid\"] \"point3 p0\" [0 0 0] \"point3 p1\" [1 1 1] \"integer nx\" [2] \"integer ny\" [2] \"integer nz\" [2] \"rgb sigma_a\" [0 0 0] \"rgb sigma_s\" [1 1 1] \"float density\" [1 1 1 1 1 1 1 7] \"float temperature\" [0 0 0 0 0 0 0 3000]\nMakeNamedMedium \"rg\" \"string type\" [\"rgbgrid\"] \"point3 p0\" [0 0 0] \"point3 p1\" [1 1 1] \"integer nx\" [2] \"integer ny\" [2] \"integer nz\" [2] \"rgb sigma_a\" [0 0 0  0 0 0  0 0 0  0 0 0  0 0 0  0 0 0  0 0 0  0 0 0] \"rgb sigma_s\" [0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.9 0.9 0.9]\nWorldBegin\nWorldEnd\n")
}

pub fn fp64_nvdb_fix() -> usize {
    return embedded_fixtures() + 6112
}

pub fn fp64_rgl_fix() -> usize {
    return embedded_fixtures() + 6807
}

pub fn fp_saddle() -> usize {
    return embedded_fixtures() + 8816
}

pub fn fp_weights() -> usize {
    return embedded_fixtures() + 8944
}

pub fn gb_lut() -> usize {
    return embedded_fixtures() + 9472
}

pub fn gn_indices() -> usize {
    return embedded_fixtures() + 9600
}

pub fn hdr_row() -> usize {
    return embedded_fixtures() + 9616
}

pub fn height_bytes() -> usize {
    return embedded_fixtures() + 11448
}

pub fn height_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn ie_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn ie_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn impulse() -> usize {
    return embedded_fixtures() + 11452
}

pub fn impulse8() -> usize {
    return embedded_fixtures() + 11488
}

pub fn impulse8_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn impulse_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn inst_coords() -> usize {
    return embedded_fixtures()
}

pub fn inst_idx() -> usize {
    return embedded_fixtures() + 72
}

pub fn inverse_cancellation() -> usize {
    return embedded_fixtures() + 7584
}

pub fn io_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn io_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn iss38_crv_i() -> usize {
    return embedded_fixtures() + 8976
}

pub fn iss38_crv_v() -> usize {
    return embedded_fixtures() + 9016
}

pub fn iss38_fan_i() -> usize {
    return embedded_fixtures() + 9136
}

pub fn iss38_fan_v() -> usize {
    return embedded_fixtures() + 9184
}

pub fn iss38_tet_i() -> usize {
    return embedded_fixtures() + 9328
}

pub fn iss38_tet_v() -> usize {
    return embedded_fixtures() + 9376
}

pub fn iss49_rgb_img() -> usize {
    return mem.static_zero(40, 8)
}

pub fn iss49_rgb_px() -> usize {
    return embedded_fixtures() + 11568
}

pub fn k_cc_map() -> usize {
    return embedded_fixtures() + 84
}

pub fn k_cc_rough() -> usize {
    return mem.literal("WorldBegin\nTexture \"r\" \"float\" \"imagemap\" \"string filename\" \"cc_rough.pfm\"\nTexture \"t\" \"float\" \"imagemap\" \"string filename\" \"cc_rough.pfm\" \"float maxanisotropy\" [1]\nTexture \"g\" \"float\" \"imagemap\" \"string filename\" \"cc_rough.pfm\" \"float maxanisotropy\" [2]\nTexture \"u\" \"float\" \"imagemap\" \"string filename\" \"cc_rough.pfm\" \"float maxanisotropy\" [3]\nTexture \"v\" \"float\" \"imagemap\" \"string filename\" \"cc_rough.pfm\" \"float maxanisotropy\" [4]\nMaterial \"coatedconductor\" \"texture thickness\" \"t\" \"texture g\" \"g\" \"texture interface.roughness\" \"r\" \"float interface.vroughness\" [0.0625] \"float conductor.roughness\" [0.5625] \"texture conductor.vroughness\" \"v\"\nMaterial \"coatedconductor\" \"texture interface.roughness\" \"r\" \"texture conductor.uroughness\" \"u\" \"float conductor.vroughness\" [0.125] \"bool remaproughness\" false\nTexture \"bare\" \"float\" \"imagemap\" \"string filename\" \"cc_rough.pfm\" \"float maxanisotropy\" [5]\nMaterial \"conductor\" \"texture roughness\" \"bare\" \"float vroughness\" [0.0625]\nTexture \"smooth\" \"float\" \"constant\" \"float value\" [0]\nMaterial \"conductor\" \"texture roughness\" \"smooth\"\nMaterial \"conductor\" \"float uroughness\" [0.25] \"float vroughness\" [0.0625]\n")
}

pub fn lanes() -> usize {
    return embedded_fixtures() + 2688
}

pub fn mt_errs() -> usize {
    return mem.static_zero(4, 4)
}

pub fn mt_go() -> usize {
    return mem.static_zero(4, 4)
}

pub fn mt_ptex() -> usize {
    return mem.static_zero(112, 8)
}

pub fn n_c16() -> usize {
    return embedded_fixtures() + 100
}

pub fn n_flp() -> usize {
    return embedded_fixtures() + 7712
}

pub fn n_iss38_emit() -> usize {
    return embedded_fixtures() + 10136
}

pub fn n_iss38_tet() -> usize {
    return embedded_fixtures() + 10162
}

pub fn n_iss38_v5() -> usize {
    return embedded_fixtures() + 10187
}

pub fn near_knots() -> usize {
    return embedded_fixtures() + 128
}

pub fn normal_indices() -> usize {
    return mem.static_zero(393216, 4)
}

pub fn normal_vertices() -> usize {
    return embedded_fixtures() + 10216
}

pub fn npot_half() -> usize {
    return embedded_fixtures() + 11492
}

pub fn npot_half_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn npot_rgba() -> usize {
    return embedded_fixtures() + 11498
}

pub fn npot_rgba_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn nvdb_fix() -> usize {
    return embedded_fixtures() + 10376
}

pub fn p2d_pixels() -> usize {
    return mem.static_zero(8, 8)
}

pub fn p5_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn p5_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn p6_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn p6_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn p7_alias_expected() -> usize {
    return embedded_fixtures() + 11168
}

pub fn p7_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn p7_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn p_iss37_sc() -> usize {
    return embedded_fixtures() + 10312
}

pub fn pfor_sum() -> usize {
    return mem.static_zero(8, 8)
}

pub fn raw_thr_sum() -> usize {
    return mem.static_zero(8, 8)
}

pub fn rect_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn rect_pixels() -> usize {
    return embedded_fixtures() + 11512
}

pub fn red_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn red_pixel() -> usize {
    return embedded_fixtures() + 11616
}

pub fn rgba_codes() -> usize {
    return embedded_fixtures() + 11544
}

pub fn rgba_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn s_556_empty() -> usize {
    return mem.static_zero(1, 1)
}

pub fn s_cornell() -> usize {
    return mem.literal("LookAt 0 0 3.2  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 32\nIntegrator \"path\" \"integer maxdepth\" 5\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nWorldBegin\nAttributeBegin\n  AreaLightSource \"diffuse\" \"rgb L\" [ 12 12 12 ]\n  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -0.5 0.99 -0.5  0.5 0.99 -0.5  0.5 0.99 0.5  -0.5 0.99 0.5 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 -1 -1  1 -1 -1  1 -1 1  -1 -1 1 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 2 1 0 3 2 ] \"point3 P\" [ -1 1 -1  1 1 -1  1 1 1  -1 1 1 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.72 0.72 0.72 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 -1 -1  1 -1 -1  1 1 -1  -1 1 -1 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.75 0.12 0.12 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 -1 1  -1 -1 -1  -1 1 -1  -1 1 1 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.12 0.75 0.12 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ 1 -1 -1  1 -1 1  1 1 1  1 1 -1 ]\nAttributeEnd\n")
}

pub fn s_e2e_src() -> usize {
    return mem.literal("Accelerator \"kdtree\"\nFilm \"gbuffer\" \"integer xresolution\" 8 \"integer yresolution\" 8 \"string filename\" \"build/test_p6_out.exr\"\nSampler \"halton\" \"integer pixelsamples\" 4\nLookAt 0 0 5  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nWorldBegin\nAttributeBegin\nTranslate 0 0 3\nLightSource \"goniometric\" \"rgb I\" [ 20 20 20 ]\nAttributeEnd\nLightSource \"infinite\" \"string filename\" \"../tests/data/env.exr\" \"point3 portal\" [ -2 -2 3  2 -2 3  2 2 3  -2 2 3 ]\nTexture \"t_chk\" \"spectrum\" \"checkerboard\" \"rgb tex1\" [ 0.9 0.2 0.2 ] \"rgb tex2\" [ 0.2 0.2 0.9 ]\nTexture \"t_bil\" \"spectrum\" \"bilerp\" \"rgb v00\" [ 0 0 0 ] \"rgb v10\" [ 1 0 0 ] \"rgb v01\" [ 0 1 0 ] \"rgb v11\" [ 1 1 1 ]\nTexture \"t_scl\" \"spectrum\" \"scale\" \"texture tex\" \"t_chk\" \"float scale\" 0.8\nTexture \"t_mix\" \"spectrum\" \"mix\" \"texture tex1\" \"t_chk\" \"texture tex2\" \"t_bil\" \"float amount\" 0.5\nTexture \"t_fbm\" \"spectrum\" \"fbm\" \"integer octaves\" 4 \"float roughness\" 0.5\nTexture \"t_wrk\" \"spectrum\" \"wrinkled\" \"integer octaves\" 4\nTexture \"t_wnd\" \"spectrum\" \"windy\"\nTexture \"t_mrb\" \"spectrum\" \"marble\" \"integer octaves\" 4 \"float scale\" 1.0\nTexture \"t_dot\" \"spectrum\" \"dots\" \"rgb inside\" [ 1 1 1 ] \"rgb outside\" [ 0.1 0.1 0.1 ]\nTexture \"t_dmx\" \"spectrum\" \"directionmix\" \"rgb tex1\" [ 1 0 0 ] \"rgb tex2\" [ 0 0 1 ] \"vector3 dir\" [ 0 1 0 ]\nTexture \"t_ptx\" \"spectrum\" \"ptex\" \"string filename\" \"../tests/data/test.ptx\"\nMakeNamedMaterial \"m1\" \"string type\" \"diffuse\" \"texture reflectance\" \"t_scl\"\nMakeNamedMaterial \"m2\" \"string type\" \"subsurface\" \"string name\" \"Skin1\" \"float roughness\" 0.1\nMakeNamedMaterial \"m3\" \"string type\" \"measured\"\nMakeNamedMedium \"nv\" \"string type\" \"nanovdb\" \"string filename\" \"test_p6.nvdb\" \"rgb sigma_a\" [ 0.1 0.1 0.1 ] \"rgb sigma_s\" [ 0.5 0.5 0.5 ]\nMaterial \"mix\" \"string materials\" [ \"m1\" \"m2\" ] \"float amount\" 0.5\nShape \"bilinearmesh\" \"point3 P\" [ -1.5 -1.5 0  1.5 -1.5 0  -1.5 1.5 0  1.5 1.5 0 ]\nNamedMaterial \"m3\"\nShape \"loopsubdiv\" \"integer levels\" 1 \"point3 P\" [ 0 0 -1  1 0 -1  0 1 -1  0 0 -2 ] \"integer indices\" [ 0 1 2  0 3 1  1 3 2  2 3 0 ]\n")
}

pub fn s_empty() -> usize {
    return mem.static_zero(1, 1)
}

pub fn s_iface() -> usize {
    return mem.literal("LookAt 0 0 3.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"independent\" \"integer pixelsamples\" 32\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 0 1.8 ] \"rgb I\" [ 6 6 6 ]\nAttributeBegin\n  Material \"interface\"\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -3 -3 0.8  3 -3 0.8  3 3 0.8  -3 3 0.8 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -4 -4 -0.5  4 -4 -0.5  4 4 -0.5  -4 4 -0.5 ]\nAttributeEnd\n")
}

pub fn s_iss39_p70() -> usize {
    return mem.literal("LookAt 0 0 -80 0 0 0 0 1 0\nCamera \"perspective\" \"float fov\" 20\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"volpath\" \"integer maxdepth\" 2\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" [300 1 800 1]\nMaterial \"interface\"\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -71 50 -50 -71 50 50 -71 -50 50 -71]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -70 50 -50 -70 50 50 -70 -50 50 -70]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -69 50 -50 -69 50 50 -69 -50 50 -69]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -68 50 -50 -68 50 50 -68 -50 50 -68]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -67 50 -50 -67 50 50 -67 -50 50 -67]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -66 50 -50 -66 50 50 -66 -50 50 -66]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -65 50 -50 -65 50 50 -65 -50 50 -65]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -64 50 -50 -64 50 50 -64 -50 50 -64]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -63 50 -50 -63 50 50 -63 -50 50 -63]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -62 50 -50 -62 50 50 -62 -50 50 -62]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -61 50 -50 -61 50 50 -61 -50 50 -61]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -60 50 -50 -60 50 50 -60 -50 50 -60]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -59 50 -50 -59 50 50 -59 -50 50 -59]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -58 50 -50 -58 50 50 -58 -50 50 -58]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -57 50 -50 -57 50 50 -57 -50 50 -57]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -56 50 -50 -56 50 50 -56 -50 50 -56]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -55 50 -50 -55 50 50 -55 -50 50 -55]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -54 50 -50 -54 50 50 -54 -50 50 -54]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -53 50 -50 -53 50 50 -53 -50 50 -53]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -52 50 -50 -52 50 50 -52 -50 50 -52]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -51 50 -50 -51 50 50 -51 -50 50 -51]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -50 50 -50 -50 50 50 -50 -50 50 -50]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -49 50 -50 -49 50 50 -49 -50 50 -49]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -48 50 -50 -48 50 50 -48 -50 50 -48]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -47 50 -50 -47 50 50 -47 -50 50 -47]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -46 50 -50 -46 50 50 -46 -50 50 -46]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -45 50 -50 -45 50 50 -45 -50 50 -45]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -44 50 -50 -44 50 50 -44 -50 50 -44]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -43 50 -50 -43 50 50 -43 -50 50 -43]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -42 50 -50 -42 50 50 -42 -50 50 -42]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -41 50 -50 -41 50 50 -41 -50 50 -41]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -40 50 -50 -40 50 50 -40 -50 50 -40]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -39 50 -50 -39 50 50 -39 -50 50 -39]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -38 50 -50 -38 50 50 -38 -50 50 -38]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -37 50 -50 -37 50 50 -37 -50 50 -37]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -36 50 -50 -36 50 50 -36 -50 50 -36]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -35 50 -50 -35 50 50 -35 -50 50 -35]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -34 50 -50 -34 50 50 -34 -50 50 -34]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -33 50 -50 -33 50 50 -33 -50 50 -33]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -32 50 -50 -32 50 50 -32 -50 50 -32]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -31 50 -50 -31 50 50 -31 -50 50 -31]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -30 50 -50 -30 50 50 -30 -50 50 -30]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -29 50 -50 -29 50 50 -29 -50 50 -29]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -28 50 -50 -28 50 50 -28 -50 50 -28]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -27 50 -50 -27 50 50 -27 -50 50 -27]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -26 50 -50 -26 50 50 -26 -50 50 -26]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -25 50 -50 -25 50 50 -25 -50 50 -25]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -24 50 -50 -24 50 50 -24 -50 50 -24]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -23 50 -50 -23 50 50 -23 -50 50 -23]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -22 50 -50 -22 50 50 -22 -50 50 -22]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -21 50 -50 -21 50 50 -21 -50 50 -21]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -20 50 -50 -20 50 50 -20 -50 50 -20]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -19 50 -50 -19 50 50 -19 -50 50 -19]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -18 50 -50 -18 50 50 -18 -50 50 -18]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -17 50 -50 -17 50 50 -17 -50 50 -17]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -16 50 -50 -16 50 50 -16 -50 50 -16]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -15 50 -50 -15 50 50 -15 -50 50 -15]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -14 50 -50 -14 50 50 -14 -50 50 -14]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -13 50 -50 -13 50 50 -13 -50 50 -13]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -12 50 -50 -12 50 50 -12 -50 50 -12]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -11 50 -50 -11 50 50 -11 -50 50 -11]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -10 50 -50 -10 50 50 -10 -50 50 -10]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -9 50 -50 -9 50 50 -9 -50 50 -9]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -8 50 -50 -8 50 50 -8 -50 50 -8]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -7 50 -50 -7 50 50 -7 -50 50 -7]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -6 50 -50 -6 50 50 -6 -50 50 -6]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -5 50 -50 -5 50 50 -5 -50 50 -5]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -4 50 -50 -4 50 50 -4 -50 50 -4]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -3 50 -50 -3 50 50 -3 -50 50 -3]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 -2 50 -50 -2 50 50 -2 -50 50 -2]\nMaterial \"diffuse\" \"spectrum reflectance\" [300 0.8 800 0.8]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-50 -50 0 50 -50 0 50 50 0 -50 50 0]\n")
}

pub fn s_iss40_med_ref() -> usize {
    return mem.literal("LookAt 0 0 0  0 0 1  0 1 0\nMakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] \"spectrum sigma_s\" [300 0.05 800 0.05]\nMediumInterface \"\" \"m\"\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 2\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nAttributeBegin\n  ReverseOrientation\n  MediumInterface \"m\" \"m\"\n  Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]\n  Shape \"disk\" \"float height\" 0.5 \"float radius\" 0.5\nAttributeEnd\nAttributeBegin\n  Translate 0 0 0.5\n  MediumInterface \"m\" \"\"\n  Material \"interface\"\n  Shape \"sphere\" \"float radius\" 2\nAttributeEnd\nAttributeBegin\n  Translate 0 0 -2.3\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 100 \"bool twosided\" true\n  Shape \"sphere\" \"float radius\" 0.6\nAttributeEnd\n")
}

pub fn s_iss40_med_trn() -> usize {
    return mem.literal("LookAt 0 0 0  0 0 1  0 1 0\nMakeNamedMedium \"m\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [300 0 800 0] \"spectrum sigma_s\" [300 0.05 800 0.05]\nMediumInterface \"\" \"m\"\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 2\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nAttributeBegin\n  ReverseOrientation\n  MediumInterface \"m\" \"m\"\n  Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]\n  Shape \"disk\" \"float height\" 0.5 \"float radius\" 0.5\nAttributeEnd\nAttributeBegin\n  Translate 0 0 0.5\n  MediumInterface \"m\" \"\"\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 0.01 \"bool twosided\" true\n  Shape \"sphere\" \"float radius\" 2\nAttributeEnd\nAttributeBegin\n  Translate 0 0 -2.3\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 100 \"bool twosided\" true\n  Shape \"sphere\" \"float radius\" 0.6\nAttributeEnd\n")
}

pub fn s_iss40_nmed_ref() -> usize {
    return mem.literal("LookAt 0 0 0  0 0 1  0 1 0\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 2\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nAttributeBegin\n  ReverseOrientation\n  Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]\n  Shape \"disk\" \"float height\" 0.5 \"float radius\" 0.5\nAttributeEnd\nAttributeBegin\n  Translate 0 0 0.5\n  Material \"interface\"\n  Shape \"sphere\" \"float radius\" 2\nAttributeEnd\nAttributeBegin\n  Translate 0 0 -2.3\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 100 \"bool twosided\" true\n  Shape \"sphere\" \"float radius\" 0.6\nAttributeEnd\n")
}

pub fn s_iss40_nmed_trn() -> usize {
    return mem.literal("LookAt 0 0 0  0 0 1  0 1 0\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 2\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nAttributeBegin\n  ReverseOrientation\n  Material \"diffuse\" \"spectrum reflectance\" [300 0.5 800 0.5]\n  Shape \"disk\" \"float height\" 0.5 \"float radius\" 0.5\nAttributeEnd\nAttributeBegin\n  Translate 0 0 0.5\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 0.01 \"bool twosided\" true\n  Shape \"sphere\" \"float radius\" 2\nAttributeEnd\nAttributeBegin\n  Translate 0 0 -2.3\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"float scale\" 100 \"bool twosided\" true\n  Shape \"sphere\" \"float radius\" 0.6\nAttributeEnd\n")
}

pub fn s_iss47_main() -> usize {
    return mem.literal("Option \"rendercoordsys\" \"world\"\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nTranslate 0 0 -5\nCamera \"perspective\" \"float fov\" 45 \"float screenwindow\" [ -0.25 0.75 -0.5 0.5 ]\nTransformTimes 0 1\nWorldBegin\nMakeNamedMedium \"m_zero\" \"string type\" \"homogeneous\" \"rgb Le\" [ 0 0 0 ] \"float Lescale\" 10\nMakeNamedMedium \"m_flt\" \"string type\" \"homogeneous\" \"float Le\" 5 \"float Lescale\" 10\nMakeNamedMedium \"m_wm\" \"string type\" \"homogeneous\" \"string preset\" \"Wholemilk\"\nMakeNamedMedium \"m_esp\" \"string type\" \"homogeneous\" \"string preset\" \"Espresso\"\nTexture \"t_bil\" \"spectrum\" \"bilerp\"\nLightSource \"point\" \"float power\" 12.5663706\nLightSource \"spot\" \"float coneangle\" 60 \"float conedeltaangle\" 0 \"float power\" 3.14159265\nLightSource \"distant\" \"float illuminance\" 5\nLightSource \"infinite\" \"float illuminance\" 3.14159265\nLightSource \"projection\" \"string filename\" \"iss47_proj.pfm\"\nAttributeBegin\n  ActiveTransform EndTime\n  Translate 10 0 0\n  ActiveTransform All\n  Shape \"trianglemesh\" \"point3 P\" [ 0 0 0  1 0 0  0 1 0 ] \"integer indices\" [ 0 1 2 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.2 0.8 0.2 ]\n  Import \"iss47_imp.pbrt\"\n  Shape \"trianglemesh\" \"point3 P\" [ 0 0 0  1 0 0  0 1 0 ] \"integer indices\" [ 0 1 2 ]\nAttributeEnd\nAttributeBegin\n  AreaLightSource \"diffuse\" \"float power\" 3.14159265\n  Shape \"trianglemesh\" \"point3 P\" [ 0 0 0  1 0 0  1 1 0  0 1 0 ] \"integer indices\" [ 0 1 2  0 2 3 ]\nAttributeEnd\nShape \"curve\" \"string basis\" \"bezier\" \"integer degree\" 3 \"integer splitdepth\" 0 \"point3 P\" [ 0 0 0  1 0 0  2 0 0  3 0 0  4 0 0  5 0 0  6 0 0 ]\nShape \"curve\" \"string basis\" \"bezier\" \"integer degree\" 2 \"integer splitdepth\" 0 \"point3 P\" [ 0 0 0  1 1 0  2 0 0  3 -1 0  4 0 0 ]\nShape \"curve\" \"string basis\" \"bspline\" \"integer degree\" 3 \"integer splitdepth\" 0 \"point3 P\" [ 0 0 0  1 1 0  2 0 0  3 1 0  4 0 0 ]\nAttributeBegin\n  Scale 10 1 1\n  Shape \"curve\" \"string basis\" \"bezier\" \"integer degree\" 3 \"integer splitdepth\" 0 \"float width\" 1 \"point3 P\" [ 0 0 0  1 0 0  2 0 0  3 0 0 ]\nAttributeEnd\n")
}

pub fn s_iss56_power() -> usize {
    return mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_unif.pfm\" \"float power\" 100\nShape \"trianglemesh\" \"integer indices\" [ 0 1 2 ] \"point3 P\" [ 0 0 0 2 0 0 0 2 0 ] \"point2 uv\" [ 0 0 1 0 0 1 ]\nAttributeEnd\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_black.pfm\" \"float power\" 10\nShape \"trianglemesh\" \"integer indices\" [ 0 1 2 ] \"point3 P\" [ 4 0 0 6 0 0 4 2 0 ] \"point2 uv\" [ 0 0 1 0 0 1 ]\nAttributeEnd\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_quad.pfm\"\nAreaLightSource \"diffuse\" \"rgb L\" [ 1 1 1 ]\nShape \"disk\" \"float radius\" 1 \"float z\" 4\nAttributeEnd\n")
}

pub fn s_mitch() -> usize {
    return mem.literal("LookAt 0 0 3.2  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 5\nFilm \"rgb\" \"integer xresolution\" 10 \"integer yresolution\" 10\nPixelFilter \"mitchell\" \"float xradius\" 2.0 \"float yradius\" 2.0 \"float B\" 0.333333 \"float C\" 0.333333\nWorldBegin\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 -1 -1  1 -1 -1  1 -1 1  -1 -1 1 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 1 1  1 1 1  1 1 -1  -1 1 -1 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 -1 -1  1 -1 -1  1 1 -1  -1 1 -1 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.1 0.1 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1 -1 1  -1 -1 -1  -1 1 -1  -1 1 1 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.1 0.7 0.1 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ 1 -1 -1  1 -1 1  1 1 1  1 1 -1 ]\nAttributeEnd\nAttributeBegin\n  AreaLightSource \"diffuse\" \"rgb L\" [ 15 15 15 ]\n  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -0.35 0.99 -0.35  0.35 0.99 -0.35  0.35 0.99 0.35  -0.35 0.99 0.35 ]\nAttributeEnd\n")
}

pub fn s_mixd() -> usize {
    return mem.literal("LookAt 0 0 2.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 5\nFilm \"rgb\" \"integer xresolution\" 10 \"integer yresolution\" 10\nPixelFilter \"box\" \"float xradius\" 0.5 \"float yradius\" 0.5\nWorldBegin\nMakeNamedMaterial \"md\" \"string type\" \"diffuse\" \"rgb reflectance\" [ 0.5 0.2 0.2 ]\nMakeNamedMaterial \"me\" \"string type\" \"dielectric\" \"float eta\" 1.5 \"float roughness\" 0.3 \"bool remaproughness\" false\nAttributeBegin\n  Material \"mix\" \"string materials\" [ \"md\" \"me\" ] \"float amount\" 0.5\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -5 -5 0  5 -5 0  5 5 0  -5 5 0 ]\nAttributeEnd\nAttributeBegin\n  AreaLightSource \"diffuse\" \"rgb L\" [ 10 10 10 ]\n  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -4 -4 -2  4 -4 -2  4 4 -2  -4 4 -2 ]\nAttributeEnd\nLightSource \"point\" \"point3 from\" [ 0 1 1.5 ] \"rgb I\" [ 12 12 12 ]\n")
}

pub fn s_sp_iface() -> usize {
    return mem.literal("LookAt 0 0.5 3.0  0 -0.5 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\nAttributeBegin\n  AreaLightSource \"diffuse\" \"rgb L\" [ 10 10 10 ]\n  Material \"diffuse\" \"rgb reflectance\" [ 0 0 0 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -1.5 2.0 -1.5  1.5 2.0 -1.5  1.5 2.0 1.5  -1.5 2.0 1.5 ]\nAttributeEnd\nAttributeBegin\n  Material \"interface\"\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -3 1.0 -3  3 1.0 -3  3 1.0 3  -3 1.0 3 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 2 1 0 3 2 ] \"point3 P\" [ -3 -0.5 -3  3 -0.5 -3  3 -0.5 3  -3 -0.5 3 ]\nAttributeEnd\n")
}

pub fn s_vol_scene() -> usize {
    return mem.literal("LookAt 0 0 4  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"zsobol\" \"integer pixelsamples\" 16\nIntegrator \"volpath\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [ 0.1 0.1 0.1 ] \"rgb sigma_s\" [ 0.8 0.8 0.8 ] \"float g\" 0.2\nLightSource \"point\" \"point3 from\" [ 0 2 2 ] \"rgb I\" [ 30 30 30 ]\nAttributeBegin\n  Material \"interface\"\n  MediumInterface \"fog\" \"\"\n  Shape \"sphere\" \"float radius\" 1.2\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Translate 0 0 -2\n  Shape \"disk\" \"float radius\" 4\nAttributeEnd\n")
}

pub fn sampler_cases() -> usize {
    return embedded_fixtures() + 152
}

pub fn sobol_test_idx() -> usize {
    return embedded_fixtures() + 7512
}

pub fn spline_alpha() -> usize {
    return embedded_fixtures() + 560
}

pub fn spline_f() -> usize {
    return embedded_fixtures() + 576
}

pub fn spline_v() -> usize {
    return embedded_fixtures() + 640
}

pub fn spline_x() -> usize {
    return embedded_fixtures() + 672
}

pub fn stat_reg_ok() -> usize {
    return mem.static_zero(8, 8)
}

pub fn stat_reg_oob() -> usize {
    return mem.static_zero(8, 8)
}

pub fn t_fix8() -> usize {
    return embedded_fixtures() + 10342
}

pub fn tm_name() -> usize {
    return mem.static_zero(8, 8)
}

pub fn tm_ok() -> usize {
    return mem.static_zero(4, 4)
}

pub fn tree_compact() -> usize {
    return embedded_fixtures() + 704
}

pub fn tree_partition() -> usize {
    return embedded_fixtures() + 864
}

pub fn tree_split() -> usize {
    return embedded_fixtures() + 1104
}

pub fn tri_i() -> usize {
    return embedded_fixtures() + 11192
}

pub fn tri_idx() -> usize {
    return embedded_fixtures() + 1224
}

pub fn tri_mesh() -> usize {
    return mem.static_zero(64, 8)
}

pub fn tri_p() -> usize {
    return embedded_fixtures() + 11208
}

pub fn tri_pos() -> usize {
    return embedded_fixtures() + 1248
}

pub fn triangle_light_idx() -> usize {
    return embedded_fixtures() + 1344
}

pub fn triangle_light_pts() -> usize {
    return embedded_fixtures() + 1360
}

pub fn u8_codes() -> usize {
    return embedded_fixtures() + 11552
}

pub fn u8_image() -> usize {
    return mem.static_zero(40, 8)
}

pub fn uniform_sat() -> usize {
    return embedded_fixtures() + 11624
}

pub fn uniform_texel() -> usize {
    return embedded_fixtures() + 11680
}

pub fn unit_portal() -> usize {
    return mem.static_zero(96, 8)
}

pub fn uv_order_data() -> usize {
    return embedded_fixtures() + 11280
}

pub fn uv_order_mesh() -> usize {
    return mem.static_zero(64, 8)
}

pub fn v4_samples() -> usize {
    return embedded_fixtures() + 1432
}

pub fn wide_knots() -> usize {
    return embedded_fixtures() + 1576
}

pub fn wide_node() -> usize {
    return embedded_fixtures() + 1600
}

pub fn wide_tri() -> usize {
    return mem.static_zero(64, 8)
}

pub fn wide_tri_p() -> usize {
    return embedded_fixtures() + 11328
}

fn init_bump_image_0(base: usize) {
    mem.store_i32(base, 4)
    mem.store_i32(base + 4, 4)
    mem.store_i32(base + 8, 3)
    mem.store_i32(base + 16, 1)
    mem.store_usize(base + 24, bump_bytes())
    mem.store_i64(base + 32, 48)
}

fn init_c_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_height_image_0(base: usize) {
    mem.store_i32(base, 2)
    mem.store_i32(base + 4, 2)
    mem.store_i32(base + 8, 1)
    mem.store_i32(base + 16, 1)
    mem.store_usize(base + 24, height_bytes())
    mem.store_i64(base + 32, 4)
}

fn init_ie_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_impulse8_image_0(base: usize) {
    mem.store_i32(base, 3)
    mem.store_i32(base + 4, 1)
    mem.store_i32(base + 8, 1)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, impulse8())
    mem.store_i64(base + 32, 3)
}

fn init_impulse_image_0(base: usize) {
    mem.store_i32(base, 3)
    mem.store_i32(base + 4, 3)
    mem.store_i32(base + 8, 1)
    mem.store_i32(base + 12, 2)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, impulse())
    mem.store_i64(base + 32, 36)
}

fn init_io_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_iss49_rgb_img_0(base: usize) {
    mem.store_i32(base, 4)
    mem.store_i32(base + 4, 1)
    mem.store_i32(base + 8, 3)
    mem.store_i32(base + 12, 2)
    mem.store_usize(base + 24, iss49_rgb_px())
    mem.store_i64(base + 32, 48)
}

fn init_npot_half_image_0(base: usize) {
    mem.store_i32(base, 1)
    mem.store_i32(base + 4, 3)
    mem.store_i32(base + 8, 1)
    mem.store_i32(base + 12, 1)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, npot_half())
    mem.store_i64(base + 32, 6)
}

fn init_npot_rgba_image_0(base: usize) {
    mem.store_i32(base, 1)
    mem.store_i32(base + 4, 3)
    mem.store_i32(base + 8, 4)
    mem.store_i32(base + 16, 1)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, npot_rgba())
    mem.store_i64(base + 32, 12)
}

fn init_p5_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_p6_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_p7_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_rect_image_0(base: usize) {
    mem.store_i32(base, 2)
    mem.store_i32(base + 4, 4)
    mem.store_i32(base + 8, 1)
    mem.store_i32(base + 12, 2)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, rect_pixels())
    mem.store_i64(base + 32, 32)
}

fn init_red_image_0(base: usize) {
    mem.store_i32(base, 1)
    mem.store_i32(base + 4, 1)
    mem.store_i32(base + 8, 3)
    mem.store_i32(base + 16, 1)
    mem.store_usize(base + 24, red_pixel())
    mem.store_i64(base + 32, 3)
}

fn init_rgba_image_0(base: usize) {
    mem.store_i32(base, 2)
    mem.store_i32(base + 4, 1)
    mem.store_i32(base + 8, 4)
    mem.store_i32(base + 16, 1)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, rgba_codes())
    mem.store_i64(base + 32, 8)
}

fn init_tm_ok_0(base: usize) {
    mem.store_i32(base, 1)
}

fn init_tri_mesh_0(base: usize) {
    mem.store_i32(base, 3)
    mem.store_i32(base + 4, 1)
    mem.store_usize(base + 8, tri_p())
    mem.store_usize(base + 32, tri_i())
}

fn init_u8_image_0(base: usize) {
    mem.store_i32(base, 4)
    mem.store_i32(base + 4, 4)
    mem.store_i32(base + 8, 1)
    mem.store_i32(base + 20, 1)
    mem.store_usize(base + 24, u8_codes())
    mem.store_i64(base + 32, 16)
}

fn init_unit_portal_0(base: usize) {
    mem.store_i32(base, 1)
    mem.store_f64(base + 8, 1.0)
    mem.store_f64(base + 16, 0.0)
    mem.store_f64(base + 24, 0.0)
    mem.store_f64(base + 32, 0.0)
    mem.store_f64(base + 40, 1.0)
    mem.store_f64(base + 48, 0.0)
    mem.store_f64(base + 56, 0.0)
    mem.store_f64(base + 64, 0.0)
    mem.store_f64(base + 72, 1.0)
    mem.store_usize(base + 80, uniform_texel())
    mem.store_usize(base + 88, uniform_sat())
}

fn init_uv_order_mesh_0(base: usize) {
    mem.store_i32(base, 3)
    mem.store_i32(base + 4, 1)
    mem.store_usize(base + 8, tri_p())
    mem.store_usize(base + 24, uv_order_data())
    mem.store_usize(base + 32, tri_i())
}

fn init_wide_tri_0(base: usize) {
    mem.store_i32(base, 3)
    mem.store_i32(base + 4, 1)
    mem.store_usize(base + 8, wide_tri_p())
    mem.store_usize(base + 32, tri_i())
}

pub fn initialize() {
    init_c_ok_0(c_ok())
    init_tri_mesh_0(tri_mesh())
    init_uv_order_mesh_0(uv_order_mesh())
    init_wide_tri_0(wide_tri())
    init_bump_image_0(bump_image())
    init_io_ok_0(io_ok())
    init_height_image_0(height_image())
    init_impulse8_image_0(impulse8_image())
    init_impulse_image_0(impulse_image())
    init_npot_half_image_0(npot_half_image())
    init_npot_rgba_image_0(npot_rgba_image())
    init_rect_image_0(rect_image())
    init_rgba_image_0(rgba_image())
    init_u8_image_0(u8_image())
    init_ie_ok_0(ie_ok())
    init_tm_ok_0(tm_ok())
    init_iss49_rgb_img_0(iss49_rgb_img())
    init_p5_ok_0(p5_ok())
    init_p6_ok_0(p6_ok())
    init_red_image_0(red_image())
    init_unit_portal_0(unit_portal())
    init_p7_ok_0(p7_ok())
}
