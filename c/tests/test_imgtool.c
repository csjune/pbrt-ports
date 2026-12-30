// c/tests/test_imgtool.c — Freestanding Zero-CRT unit & CLI test suite for `imgtool`.
#define IMGTOOL_AS_LIBRARY
#include "apps/imgtool_main.c"
#include "sys/test_harness.h"

// Helper to invoke imgtool_run cleanly from variadic string list
static int run_cli(i32 n, const char *const *args) {
    char *argv[64];
    argv[0] = (char *)"imgtool";
    for (i32 i = 0; i < n && i < 63; ++i)
        argv[i + 1] = (char *)args[i];
    return imgtool_run((int)(n + 1), argv);
}

#define RUN_CLI(...)                                                   \
    ({                                                                 \
        const char *const _a[] = { __VA_ARGS__ };                      \
        run_cli((i32)(sizeof(_a) / sizeof(_a[0])), _a);                \
    })

static void write_const_exr(const char *path, i32 w, i32 h, f32 r, f32 g, f32 b, bool with_spp, i32 spp) {
    ImgDoc d;
    memset(&d, 0, sizeof(d));
    EXPECT_TRUE(img_alloc_f32(&d.img, w, h, 3, CIMG_FMT_FLOAT));
    imgmeta_set_default_channels(&d.meta, 3);
    if (with_spp) {
        d.meta.has_spp = true;
        d.meta.spp = spp;
    }
    for (i32 i = 0; i < w * h; ++i) {
        d.img.pixels_f32[3 * i + 0] = r;
        d.img.pixels_f32[3 * i + 1] = g;
        d.img.pixels_f32[3 * i + 2] = b;
    }
    EXPECT_TRUE(imgdoc_write(path, &d, false));
    imgdoc_free(&d);
}

static void write_gradient_exr(const char *path, i32 w, i32 h) {
    ImgDoc d;
    memset(&d, 0, sizeof(d));
    EXPECT_TRUE(img_alloc_f32(&d.img, w, h, 3, CIMG_FMT_FLOAT));
    imgmeta_set_default_channels(&d.meta, 3);
    for (i32 y = 0; y < h; ++y) {
        for (i32 x = 0; x < w; ++x) {
            usize i = (usize)y * (usize)w + (usize)x;
            d.img.pixels_f32[3 * i + 0] = (f32)x / (f32)(w > 1 ? w - 1 : 1);
            d.img.pixels_f32[3 * i + 1] = (f32)y / (f32)(h > 1 ? h - 1 : 1);
            d.img.pixels_f32[3 * i + 2] = 0.25f + 0.5f * ((f32)(x + y) / (f32)(w + h));
        }
    }
    EXPECT_TRUE(imgdoc_write(path, &d, false));
    imgdoc_free(&d);
}

// ============================================================================
// Tests
// ============================================================================

static void test_parsers(void) {
    i32 iv = 0;
    EXPECT_TRUE(img_parse_i32("42", &iv) && iv == 42);
    EXPECT_TRUE(img_parse_i32("-17", &iv) && iv == -17);
    EXPECT_TRUE(!img_parse_i32("12abc", &iv));
    EXPECT_TRUE(!img_parse_i32("", &iv));

    f32 fv = 0.0f;
    EXPECT_TRUE(img_parse_f32("3.25", &fv));
    EXPECT_NEAR_F32(fv, 3.25f, 1e-6f);
    EXPECT_TRUE(img_parse_f32("-1.5e-2", &fv));
    EXPECT_NEAR_F32(fv, -0.015f, 1e-6f);
    EXPECT_TRUE(!img_parse_f32("xyz", &fv));

    i32 cw[4] = {};
    EXPECT_TRUE(img_parse_csv_i32("10,-20,30,40", cw, 4));
    EXPECT_EQ_I64(cw[0], 10);
    EXPECT_EQ_I64(cw[1], -20);
    EXPECT_EQ_I64(cw[2], 30);
    EXPECT_EQ_I64(cw[3], 40);
    EXPECT_TRUE(!img_parse_csv_i32("10,20,30", cw, 4));

    f32 xy[2] = {};
    EXPECT_TRUE(img_parse_csv_f32("0.3127,0.3290", xy, 2));
    EXPECT_NEAR_F32(xy[0], 0.3127f, 1e-5f);
    EXPECT_NEAR_F32(xy[1], 0.3290f, 1e-5f);

    const char *eq = nullptr;
    EXPECT_TRUE(match_flag_name("--maxValue=2.5", "maxvalue", &eq));
    EXPECT_TRUE(eq && c_streq(eq, "2.5"));
    EXPECT_TRUE(match_flag_name("-aces-filmic", "aces-filmic", &eq) && eq == nullptr);
    EXPECT_TRUE(!match_flag_name("--other", "outfile", &eq));
}

static void test_colorspace_and_spectral(void) {
    const RGBColorSpace *srgb = img_cs_get(CIMG_CS_SRGB);
    const RGBColorSpace *aces = img_cs_get(CIMG_CS_ACES2065_1);
    const RGBColorSpace *rec  = img_cs_get(CIMG_CS_REC2020);
    const RGBColorSpace *p3   = img_cs_get(CIMG_CS_DCI_P3);

    // Roundtrip sRGB -> ACES2065-1 -> Rec2020 -> DCI-P3 -> sRGB
    Vec3f c0 = vec3(0.73f, 0.29f, 0.51f);
    Vec3f c1 = mat3_mul_vec(img_convert_cs_mat(srgb, aces), c0);
    Vec3f c2 = mat3_mul_vec(img_convert_cs_mat(aces, rec), c1);
    Vec3f c3 = mat3_mul_vec(img_convert_cs_mat(rec, p3), c2);
    Vec3f c4 = mat3_mul_vec(img_convert_cs_mat(p3, srgb), c3);
    EXPECT_NEAR_F32(c4.x, c0.x, 1e-4f);
    EXPECT_NEAR_F32(c4.y, c0.y, 1e-4f);
    EXPECT_NEAR_F32(c4.z, c0.z, 1e-4f);

    // Strict lookup rejects unknown name
    EXPECT_TRUE(img_cs_find_strict("unknown-space", nullptr) == nullptr);
    CImgColorSpace cid = CIMG_CS_SRGB;
    EXPECT_TRUE(img_cs_find_strict("ACES2065-1", &cid) != nullptr && cid == CIMG_CS_ACES2065_1);
    EXPECT_TRUE(img_cs_find_strict("dci-p3", &cid) != nullptr && cid == CIMG_CS_DCI_P3);

    // CIE D65 daylight chromaticity ≈ (0.3127, 0.3290)
    Vec2f d65_xy = pbrt_xyz_to_xy(pbrt_daylight_xyz(6500.0f));
    EXPECT_NEAR_F32(d65_xy.x, 0.3127f, 0.002f);
    EXPECT_NEAR_F32(d65_xy.y, 0.3290f, 0.002f);

    // v4 RGBFromXYZ * WhiteBalance * XYZFromRGB, including the CCT branch.
    const struct {
        const RGBColorSpace *cs;
        Float kelvin;
        const char *illuminant;
        i32 row, col;
        Float expected;
    } cases[] = {
        { srgb, 3997, nullptr, 0, 0, sizeof(Float) == 4 ? 0x1.bd0f140000000p-1f : 0x1.bd0f0ab09ab4fp-1 },
        { aces, 3998, nullptr, 1, 2, sizeof(Float) == 4 ? 0x1.dc49580000000p-5f : 0x1.dc48b31f97965p-5 },
        { p3, 6500, nullptr, 1, 1, sizeof(Float) == 4 ? 0x1.fffef80000000p-1f : 0x1.ffff12621c501p-1 },
        { rec, 0, "stdillum-A", 2, 0, sizeof(Float) == 4 ? 0x1.e4ace00000000p-7f : 0x1.e4acb89b2171dp-7 },
        { srgb, 0, "stdillum-F12", 0, 1, sizeof(Float) == 4 ? -0x1.ab48760000000p-2f : -0x1.ab4953c87dffdp-2 },
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        Vec3f xyz = cases[i].illuminant
                         ? pbrt_named_spectrum_xyz(img_find_named_spectrum_ci(cases[i].illuminant))
                         : pbrt_daylight_xyz(cases[i].kelvin);
        Mat3 m = pbrt_white_balance_rgb(pbrt_xyz_to_xy(xyz), cases[i].cs);
        EXPECT_TRUE(m.m[cases[i].row][cases[i].col] == cases[i].expected);
    }

    // Bradford identity for same white point
    Mat3 id = pbrt_white_balance_mat(srgb->w, srgb->w);
    EXPECT_NEAR_F32(id.m[0][0], 1.0f, 1e-4f);
    EXPECT_NEAR_F32(id.m[1][1], 1.0f, 1e-4f);
    EXPECT_NEAR_F32(id.m[2][2], 1.0f, 1e-4f);
    EXPECT_NEAR_F32(id.m[0][1], 0.0f, 1e-4f);

    // PiecewiseLinearSpectrum returns 0 outside range
    f32 lam[2] = { 400.0f, 500.0f };
    f32 val[2] = { 1.0f, 1.0f };
    Vec3f xyz_narrow = img_pwl_to_xyz_zero_outside(lam, val, 2);
    EXPECT_TRUE(xyz_narrow.z > xyz_narrow.y && xyz_narrow.y > 0.0f);
}

static void test_flip_metric(void) {
    // 0x0 guard
    f32 dummy = 0.0f;
    EXPECT_TRUE(!img_compute_flip(&dummy, &dummy, &dummy, 0, 0, flip_default_options()));

    // Identical 16x16 image -> FLIP == 0.0
    const i32 W = 16, H = 16;
    f32 a[16 * 16 * 3], b[16 * 16 * 3], err[16 * 16], err2[16 * 16];
    for (i32 i = 0; i < W * H; ++i) {
        a[3 * i + 0] = 0.3f; a[3 * i + 1] = 0.5f; a[3 * i + 2] = 0.7f;
        b[3 * i + 0] = 0.3f; b[3 * i + 1] = 0.5f; b[3 * i + 2] = 0.7f;
    }
    EXPECT_TRUE(img_compute_flip(a, b, err, W, H, flip_default_options()));
    for (i32 i = 0; i < W * H; ++i)
        EXPECT_NEAR_F32(err[i], 0.0f, 1e-6f);

    // Black vs White -> high FLIP error (> 0.90)
    for (i32 i = 0; i < W * H * 3; ++i) { a[i] = 0.0f; b[i] = 1.0f; }
    EXPECT_TRUE(img_compute_flip(a, b, err, W, H, flip_default_options()));
    EXPECT_TRUE(err[0] > 0.90f && err[0] <= 1.0f);

    // Symmetry check: FLIP(a, b) == FLIP(b, a)
    for (i32 y = 0; y < H; ++y) {
        for (i32 x = 0; x < W; ++x) {
            i32 i = y * W + x;
            a[3 * i + 0] = (f32)x / 15.0f; a[3 * i + 1] = (f32)y / 15.0f; a[3 * i + 2] = 0.2f;
            b[3 * i + 0] = 0.2f;           b[3 * i + 1] = (f32)x / 15.0f; b[3 * i + 2] = 0.8f;
        }
    }
    EXPECT_TRUE(img_compute_flip(a, b, err, W, H, flip_default_options()));
    EXPECT_TRUE(img_compute_flip(b, a, err2, W, H, flip_default_options()));
    for (i32 i = 0; i < W * H; ++i)
        EXPECT_NEAR_F32(err[i], err2[i], 1e-5f);

    // Real scene EXR parity test against pbrt-v4 baseline (0.14557928)
    const char *fa = "../ll/tests/data/flip_a.exr";
    const char *fb = "../ll/tests/data/flip_b.exr";
    if (sys_file_exists(fa) && sys_file_exists(fb)) {
        ImgDoc da, db;
        EXPECT_TRUE(imgdoc_read(fa, &da));
        EXPECT_TRUE(imgdoc_read(fb, &db));
        usize npix = (usize)da.img.width * (usize)da.img.height;
        f32 *fe = (f32 *)sys_alloc(npix * sizeof(f32));
        EXPECT_TRUE(fe != nullptr);
        for (usize i = 0; i < npix * 3; ++i) {
            da.img.pixels_f32[i] = f32_clamp(da.img.pixels_f32[i], 0.0f, 1.0f);
            db.img.pixels_f32[i] = f32_clamp(db.img.pixels_f32[i], 0.0f, 1.0f);
        }
        EXPECT_TRUE(img_compute_flip(db.img.pixels_f32, da.img.pixels_f32, fe,
                                     da.img.width, da.img.height, flip_default_options()));
        f64 sum = 0.0;
        for (usize i = 0; i < npix; ++i) sum += (f64)fe[i];
        f64 mean_flip = sum / (f64)npix;
        EXPECT_NEAR_F64(mean_flip, 0.14557928, 1e-5);
        sys_free(fe);
        imgdoc_free(&da);
        imgdoc_free(&db);
    }
}

static void test_pixel_metrics_and_diff_cli(void) {
    CImage a, b;
    EXPECT_TRUE(img_alloc_f32(&a, 4, 4, 3, CIMG_FMT_FLOAT));
    EXPECT_TRUE(img_alloc_f32(&b, 4, 4, 3, CIMG_FMT_FLOAT));
    for (i32 i = 0; i < 4 * 4 * 3; ++i) {
        a.pixels_f32[i] = 0.5f;
        b.pixels_f32[i] = 0.3f;
    }
    f64 max_e = 0.0;
    f64 mae  = img_compute_pixel_metric(&a, &b, 0, nullptr, &max_e);
    f64 mse  = img_compute_pixel_metric(&a, &b, 1, nullptr, &max_e);
    f64 mrse = img_compute_pixel_metric(&a, &b, 2, nullptr, &max_e);
    f64 rmse = img_compute_pixel_metric(&a, &b, 3, nullptr, &max_e);
    EXPECT_NEAR_F64(mae,  0.2, 1e-6);
    EXPECT_NEAR_F64(mse,  0.04, 1e-6);
    EXPECT_NEAR_F64(mrse, 0.04 / (0.31 * 0.31), 1e-5);
    EXPECT_NEAR_F64(rmse, 0.2, 1e-6);
    c_image_free(&a);
    c_image_free(&b);

    const char *p1 = "build/test_tmp/c_imgtool_test_d1.exr";
    const char *p2 = "build/test_tmp/c_imgtool_test_d2.exr";
    const char *po = "build/test_tmp/c_imgtool_test_dout.exr";
    write_const_exr(p1, 8, 8, 0.4f, 0.5f, 0.6f, false, 0);
    write_const_exr(p2, 8, 8, 0.4f, 0.5f, 0.6f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("diff", "--metric", "MAE", "--reference", p1, p2), 0);

    write_const_exr(p2, 8, 8, 0.6f, 0.5f, 0.6f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("diff", "--metric", "MAE", "--reference", p1, "--outfile", po, p2), 1);
    EXPECT_TRUE(sys_file_exists(po));
    EXPECT_EQ_I64(RUN_CLI("diff", "--metric", "RMSE", "--print", "diff", "--reference", p1, p2), 1);
    EXPECT_EQ_I64(RUN_CLI("diff", "--metric", "MAE", "--difftol", "0.25", "--reference", p1, p2), 0);
}

static void test_makesky(void) {
    const char *sky_path = "build/test_tmp/c_imgtool_test_sky.exr";
    EXPECT_EQ_I64(RUN_CLI("makesky", "--resolution", "32", "--elevation", "30",
                          "--turbidity", "3.0", "--albedo", "0.5", "--outfile", sky_path), 0);
    ImgDoc d;
    EXPECT_TRUE(imgdoc_read(sky_path, &d));
    EXPECT_EQ_I64(d.img.width, 32);
    EXPECT_EQ_I64(d.img.height, 32);
    EXPECT_EQ_I64(d.img.n_channels, 3);
    EXPECT_TRUE(d.meta.has_colorspace && d.meta.cs_id == CIMG_CS_ACES2065_1);
    EXPECT_TRUE(d.meta.n_strvecs >= 3);

    // Center pixel (0.5, 0.5) maps to zenith (0, 0, +1) -> positive sky radiance
    const f32 *cen = d.img.pixels_f32 + ((usize)16 * 32 + 16) * 3;
    EXPECT_TRUE(cen[0] > 0.0f && cen[1] > 0.0f && cen[2] > 0.0f);
    // Corner pixel (0, 0) maps to downward hemisphere (v.z < 0) -> strictly 0
    const f32 *cor = d.img.pixels_f32;
    EXPECT_NEAR_F32(cor[0], 0.0f, 1e-6f);
    EXPECT_NEAR_F32(cor[1], 0.0f, 1e-6f);
    EXPECT_NEAR_F32(cor[2], 0.0f, 1e-6f);
    imgdoc_free(&d);

    // Validation errors
    EXPECT_EQ_I64(RUN_CLI("makesky", "--turbidity", "0.5", "--outfile", sky_path), 1);
    EXPECT_EQ_I64(RUN_CLI("makesky", "--elevation", "95", "--outfile", sky_path), 1);
}

static void test_convert_formats_and_ops(void) {
    const char *src  = "build/test_tmp/c_imgtool_test_grad.exr";
    const char *png  = "build/test_tmp/c_imgtool_test_conv.png";
    const char *pfm  = "build/test_tmp/c_imgtool_test_conv.pfm";
    const char *qoi  = "build/test_tmp/c_imgtool_test_conv.qoi";
    const char *hdr  = "build/test_tmp/c_imgtool_test_conv.hdr";
    const char *exr2 = "build/test_tmp/c_imgtool_test_conv2.exr";
    write_gradient_exr(src, 16, 16);

    // EXR -> PNG -> PFM -> QOI -> HDR -> EXR roundtrips
    EXPECT_EQ_I64(RUN_CLI("convert", "--outfile", png, src), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--outfile", pfm, src), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--outfile", qoi, src), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--outfile", hdr, src), 0);
    EXPECT_EQ_I64(RUN_CLI("diff", "--metric", "MAE", "--reference", src, pfm), 0);

    ImgDoc dh;
    EXPECT_TRUE(imgdoc_read(hdr, &dh));
    EXPECT_EQ_I64(dh.img.width, 16);
    EXPECT_EQ_I64(dh.img.height, 16);
    imgdoc_free(&dh);

    ImgDoc dq;
    EXPECT_TRUE(imgdoc_read(qoi, &dq));
    EXPECT_EQ_I64(dq.img.width, 16);
    EXPECT_EQ_I64(dq.img.height, 16);
    imgdoc_free(&dq);

    // Full processing flags: --aces-filmic, --scale, --gamma, --tonemap, --bw, --flipy, --repeatpix, --fp16
    EXPECT_EQ_I64(RUN_CLI("convert", "--aces-filmic", "--scale", "2.0", "--bloomlevel", "0.6",
                          "--bloomscale", "0.25", "--bloomwidth", "5", "--bw", "--flipy",
                          "--repeatpix", "2", "--fp16", "--outfile", exr2, src), 0);
    ImgDoc d2;
    EXPECT_TRUE(imgdoc_read(exr2, &d2));
    EXPECT_EQ_I64(d2.img.width, 32);
    EXPECT_EQ_I64(d2.img.height, 32);
    EXPECT_EQ_I64(d2.img.fmt, CIMG_FMT_HALF);
    // BW ensures R == G == B
    EXPECT_NEAR_F32(d2.img.pixels_f32[0], d2.img.pixels_f32[1], 1e-3f);
    EXPECT_NEAR_F32(d2.img.pixels_f32[1], d2.img.pixels_f32[2], 1e-3f);
    imgdoc_free(&d2);

    // acesfilmic subcommand alias & unknown colorspace error
    EXPECT_EQ_I64(RUN_CLI("acesfilmic", "--outfile", exr2, src), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--colorspace", "bogus_cs", "--outfile", exr2, src), 1);

    // Despike: place single hot pixel 1000.0 in uniform 0.2 image -> despiked back to 0.2
    const char *spk = "build/test_tmp/c_imgtool_test_spike.exr";
    const char *dsp = "build/test_tmp/c_imgtool_test_despike.exr";
    ImgDoc ds;
    memset(&ds, 0, sizeof(ds));
    EXPECT_TRUE(img_alloc_f32(&ds.img, 8, 8, 3, CIMG_FMT_FLOAT));
    imgmeta_set_default_channels(&ds.meta, 3);
    for (i32 i = 0; i < 64 * 3; ++i) ds.img.pixels_f32[i] = 0.2f;
    ds.img.pixels_f32[(4 * 8 + 4) * 3 + 0] = 1000.0f;
    ds.img.pixels_f32[(4 * 8 + 4) * 3 + 1] = 1000.0f;
    ds.img.pixels_f32[(4 * 8 + 4) * 3 + 2] = 1000.0f;
    EXPECT_TRUE(imgdoc_write(spk, &ds, false));
    imgdoc_free(&ds);

    EXPECT_EQ_I64(RUN_CLI("convert", "--despike", "10.0", "--outfile", dsp, spk), 0);
    EXPECT_TRUE(imgdoc_read(dsp, &ds));
    EXPECT_NEAR_F32(ds.img.pixels_f32[(4 * 8 + 4) * 3 + 0], 0.2f, 1e-5f);
    imgdoc_free(&ds);
}

static void test_crop_and_assemble(void) {
    const char *full = "build/test_tmp/c_imgtool_test_asm_full.exr";
    const char *t00  = "build/test_tmp/c_imgtool_test_asm_00.exr";
    const char *t10  = "build/test_tmp/c_imgtool_test_asm_10.exr";
    const char *t01  = "build/test_tmp/c_imgtool_test_asm_01.exr";
    const char *t11  = "build/test_tmp/c_imgtool_test_asm_11.exr";
    const char *out  = "build/test_tmp/c_imgtool_test_asm_out.exr";
    write_gradient_exr(full, 16, 16);

    EXPECT_EQ_I64(RUN_CLI("convert", "--crop", "0,8,0,8",   "--outfile", t00, full), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--crop", "8,16,0,8",  "--outfile", t10, full), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--crop", "0,8,8,16",  "--outfile", t01, full), 0);
    EXPECT_EQ_I64(RUN_CLI("convert", "--crop", "8,16,8,16", "--outfile", t11, full), 0);

    EXPECT_EQ_I64(RUN_CLI("assemble", "--outfile", out, t00, t10, t01, t11), 0);
    EXPECT_EQ_I64(RUN_CLI("diff", "--metric", "MAE", "--reference", full, out), 0);
}

static void test_average_and_error(void) {
    const char *a1 = "build/test_tmp/c_imgtool_test_avg_1.exr";
    const char *a2 = "build/test_tmp/c_imgtool_test_avg_2.exr";
    const char *a3 = "build/test_tmp/c_imgtool_test_avg_3.exr";
    const char *ref = "build/test_tmp/c_imgtool_test_err_ref.exr";
    const char *out_pfx = "build/test_tmp/c_imgtool_test_out_avg_pfx.exr";
    const char *out_lst = "build/test_tmp/c_imgtool_test_out_avg_lst.exr";
    const char *out_err = "build/test_tmp/c_imgtool_test_err_var.exr";

    write_const_exr(a1, 4, 4, 1.0f, 2.0f, 3.0f, true, 16);
    write_const_exr(a2, 4, 4, 4.0f, 5.0f, 6.0f, true, 16);
    write_const_exr(a3, 4, 4, 7.0f, 8.0f, 9.0f, true, 16);
    write_const_exr(ref, 4, 4, 4.0f, 5.0f, 6.0f, true, 16);

    // Prefix mode (via SYS_GETDENTS64)
    EXPECT_EQ_I64(RUN_CLI("average", "--outfile", out_pfx, "build/test_tmp/c_imgtool_test_avg_"), 0);
    // Explicit N-file list mode
    EXPECT_EQ_I64(RUN_CLI("avg", "--outfile", out_lst, a1, a2, a3), 0);

    ImgDoc dp, dl;
    EXPECT_TRUE(imgdoc_read(out_pfx, &dp));
    EXPECT_TRUE(imgdoc_read(out_lst, &dl));
    EXPECT_NEAR_F32(dp.img.pixels_f32[0], 4.0f, 1e-5f);
    EXPECT_NEAR_F32(dp.img.pixels_f32[1], 5.0f, 1e-5f);
    EXPECT_NEAR_F32(dp.img.pixels_f32[2], 6.0f, 1e-5f);
    EXPECT_NEAR_F32(dl.img.pixels_f32[0], 4.0f, 1e-5f);
    EXPECT_NEAR_F32(dl.img.pixels_f32[1], 5.0f, 1e-5f);
    EXPECT_NEAR_F32(dl.img.pixels_f32[2], 6.0f, 1e-5f);
    imgdoc_free(&dp);
    imgdoc_free(&dl);

    // error command: sample variance of {1, 4, 7} is 9.0!
    EXPECT_EQ_I64(RUN_CLI("error", "--reference", ref, "--metric", "MSE",
                          "--errorfile", out_err, "build/test_tmp/c_imgtool_test_avg_"), 0);
    ImgDoc de;
    EXPECT_TRUE(imgdoc_read(out_err, &de));
    EXPECT_EQ_I64(de.img.n_channels, 1);
    EXPECT_NEAR_F32(de.img.pixels_f32[0], 9.0f, 1e-4f);
    imgdoc_free(&de);
}

static void test_bloom_falsecolor_whitebalance(void) {
    // Bloom: bright center impulse spreads to neighbors
    const char *imp = "build/test_tmp/c_imgtool_test_imp.exr";
    const char *blm = "build/test_tmp/c_imgtool_test_blm.exr";
    ImgDoc d;
    memset(&d, 0, sizeof(d));
    EXPECT_TRUE(img_alloc_f32(&d.img, 16, 16, 3, CIMG_FMT_FLOAT));
    imgmeta_set_default_channels(&d.meta, 3);
    d.img.pixels_f32[(8 * 16 + 8) * 3 + 0] = 10.0f;
    d.img.pixels_f32[(8 * 16 + 8) * 3 + 1] = 10.0f;
    d.img.pixels_f32[(8 * 16 + 8) * 3 + 2] = 10.0f;
    EXPECT_TRUE(imgdoc_write(imp, &d, false));
    imgdoc_free(&d);

    EXPECT_EQ_I64(RUN_CLI("bloom", "--level", "5.0", "--scale", "0.5", "--width", "5",
                          "--iterations", "2", "--outfile", blm, imp), 0);
    EXPECT_TRUE(imgdoc_read(blm, &d));
    EXPECT_TRUE(d.img.pixels_f32[(8 * 16 + 9) * 3] > 0.05f);
    EXPECT_TRUE(d.img.pixels_f32[(8 * 16 + 8) * 3] > 10.0f);
    imgdoc_free(&d);

    // Falsecolor: Viridis, Inferno, Plasma, Magma, --log, --plusminus, --ramp
    const char *fc = "build/test_tmp/c_imgtool_test_fc.exr";
    EXPECT_EQ_I64(RUN_CLI("falsecolor", "--ramp", "--colormap", "viridis", "--outfile", fc), 0);
    EXPECT_TRUE(imgdoc_read(fc, &d));
    EXPECT_EQ_I64(d.img.width, 10);
    EXPECT_EQ_I64(d.img.height, 300);
    imgdoc_free(&d);

    EXPECT_EQ_I64(RUN_CLI("falsecolor", "--colormap", "inferno", "--log", "--maxValue", "10.0", "--outfile", fc, imp), 0);
    EXPECT_EQ_I64(RUN_CLI("falsecolor", "--colormap", "plasma",  "--outfile", fc, imp), 0);
    EXPECT_EQ_I64(RUN_CLI("falsecolor", "--colormap", "magma",   "--outfile", fc, imp), 0);
    EXPECT_EQ_I64(RUN_CLI("falsecolor", "--plusminus", "--outfile", fc, imp), 0);

    // Whitebalance: --primaries matching sRGB D65 -> identity; --temperature 5000 -> shifts blue up
    const char *wb_in  = "build/test_tmp/c_imgtool_test_wb_in.exr";
    const char *wb_out = "build/test_tmp/c_imgtool_test_wb_out.exr";
    write_const_exr(wb_in, 4, 4, 0.5f, 0.5f, 0.5f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("whitebalance", "--primaries", "0.3127,0.3290", "--outfile", wb_out, wb_in), 0);
    EXPECT_TRUE(imgdoc_read(wb_out, &d));
    EXPECT_NEAR_F32(d.img.pixels_f32[0], 0.5f, 1e-3f);
    EXPECT_NEAR_F32(d.img.pixels_f32[1], 0.5f, 1e-3f);
    EXPECT_NEAR_F32(d.img.pixels_f32[2], 0.5f, 1e-3f);
    imgdoc_free(&d);

    EXPECT_EQ_I64(RUN_CLI("whitebalance", "--temperature", "5000", "--outfile", wb_out, wb_in), 0);
    EXPECT_TRUE(imgdoc_read(wb_out, &d));
    // Adapting warm 5000K source to cooler D65 increases blue relative to red
    EXPECT_TRUE(d.img.pixels_f32[2] > d.img.pixels_f32[0]);
    imgdoc_free(&d);

    EXPECT_EQ_I64(RUN_CLI("whitebalance", "--illuminant", "A", "--outfile", wb_out, wb_in), 0);
    EXPECT_EQ_I64(RUN_CLI("whitebalance", "--temperature", "5000", "--illuminant", "A", "--outfile", wb_out, wb_in), 1);
}

static void test_misc_commands(void) {
    const char *src = "build/test_tmp/c_imgtool_test_misc_src.exr";
    const char *out = "build/test_tmp/c_imgtool_test_misc_out.exr";
    const char *pad = "build/test_tmp/c_imgtool_test_misc_pad.exr";
    const char *sn  = "build/test_tmp/c_imgtool_test_misc_sn.exr";
    const char *eq  = "build/test_tmp/c_imgtool_test_misc_eq.exr";
    const char *sp  = "build/test_tmp/c_imgtool_test_misc_sp.exr";

    // scalenormalmap / scalen: (0.8, 0.5, 0.9) -> nx=0.6, ny=0 -> scale 0.5 -> nx=0.3, ny=0, nz=sqrt(0.91)
    write_const_exr(src, 4, 4, 0.8f, 0.5f, 0.9f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("scalen", "--scale", "0.5", "--outfile", sn, src), 0);
    ImgDoc d;
    EXPECT_TRUE(imgdoc_read(sn, &d));
    EXPECT_NEAR_F32(d.img.pixels_f32[0], 0.5f * (0.3f + 1.0f), 1e-5f);
    EXPECT_NEAR_F32(d.img.pixels_f32[1], 0.5f, 1e-5f);
    EXPECT_NEAR_F32(d.img.pixels_f32[2], 0.5f * (c_sqrtf(1.0f - 0.09f) + 1.0f), 1e-5f);
    imgdoc_free(&d);

    // pad: 4x4 with --pad 2 --value 0.25 -> 8x8 with 0.25 border & original interior
    EXPECT_EQ_I64(RUN_CLI("pad", "--pad", "2", "--value", "0.25", "--outfile", pad, src), 0);
    EXPECT_TRUE(imgdoc_read(pad, &d));
    EXPECT_EQ_I64(d.img.width, 8);
    EXPECT_EQ_I64(d.img.height, 8);
    EXPECT_NEAR_F32(d.img.pixels_f32[0], 0.25f, 1e-5f);
    EXPECT_NEAR_F32(d.img.pixels_f32[(2 * 8 + 2) * 3 + 0], 0.8f, 1e-5f);
    imgdoc_free(&d);

    // pad: --size 10,10 --center --wrap clamp
    EXPECT_EQ_I64(RUN_CLI("pad", "--size", "10,10", "--center", "--wrap", "clamp", "--outfile", pad, src), 0);
    EXPECT_TRUE(imgdoc_read(pad, &d));
    EXPECT_EQ_I64(d.img.width, 10);
    EXPECT_EQ_I64(d.img.height, 10);
    EXPECT_NEAR_F32(d.img.pixels_f32[0], 0.8f, 1e-5f);
    imgdoc_free(&d);

    // makeequiarea: constant 16x8 lat-long -> 8x8 equal-area preserves constant value
    write_const_exr(out, 16, 8, 0.42f, 0.77f, 0.13f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("makeequiarea", "--resolution", "8", "--outfile", eq, out), 0);
    EXPECT_TRUE(imgdoc_read(eq, &d));
    EXPECT_EQ_I64(d.img.width, 8);
    EXPECT_EQ_I64(d.img.height, 8);
    EXPECT_NEAR_F32(d.img.pixels_f32[0], 0.42f, 1e-3f);
    EXPECT_NEAR_F32(d.img.pixels_f32[1], 0.77f, 1e-3f);
    EXPECT_NEAR_F32(d.img.pixels_f32[2], 0.13f, 1e-3f);
    imgdoc_free(&d);

    // splitn with --crop & --cropsize
    write_gradient_exr(src, 32, 32);
    write_const_exr(out, 32, 32, 0.2f, 0.4f, 0.6f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("splitn", "--outfile", sp, "--crop", "8,8", "--cropsize", "8", src, out), 0);
    EXPECT_TRUE(sys_file_exists(sp));
    EXPECT_TRUE(sys_file_exists("build/test_tmp/crops-c_imgtool_test_misc_sp.exr"));

    // cat (--csv, --sort, invalid --sort --csv)
    write_const_exr(src, 2, 2, 0.1f, 0.2f, 0.3f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("cat", "--csv", src), 0);
    EXPECT_EQ_I64(RUN_CLI("cat", "--sort", src), 0);
    EXPECT_EQ_I64(RUN_CLI("cat", "--sort", "--csv", src), 1);

    // info, makeemitters, help, unknown command
    EXPECT_EQ_I64(RUN_CLI("info", src), 0);
    EXPECT_EQ_I64(RUN_CLI("makeemitters", "--downsample", "2", src), 0);
    EXPECT_EQ_I64(RUN_CLI("help"), 0);
    EXPECT_EQ_I64(RUN_CLI("help", "diff"), 0);
    EXPECT_EQ_I64(RUN_CLI("nonexistent_cmd"), 1);
}

static void test_iss54_regressions(void) {
    const char *src20 = "build/test_tmp/c_imgtool_test_i54_src20.exr";
    const char *fcrop = "build/test_tmp/c_imgtool_test_i54_fcrop.exr";
    const char *me54  = "build/test_tmp/c_imgtool_test_i54_me54.exr";
    const char *erref = "build/test_tmp/c_imgtool_test_i54_erref.exr";
    const char *er1   = "build/test_tmp/c_imgtool_test_i54_er1.exr";
    const char *sky_d = "build/test_tmp/c_imgtool_test_i54_sky_def.exr";
    const char *sky10 = "build/test_tmp/c_imgtool_test_i54_sky_10.exr";

    // convert --crop 3,15,2,8 --flipy on 20x12 image -> pixelBounds [3,4)-(15,10)
    write_gradient_exr(src20, 20, 12);
    EXPECT_EQ_I64(RUN_CLI("convert", "--crop", "3,15,2,8", "--flipy", "--outfile", fcrop, src20), 0);
    ImgDoc d;
    EXPECT_TRUE(imgdoc_read(fcrop, &d));
    EXPECT_TRUE(d.meta.has_pixel_bounds);
    EXPECT_EQ_I64(d.meta.pb_x0, 3);
    EXPECT_EQ_I64(d.meta.pb_y0, 4);
    EXPECT_EQ_I64(d.meta.pb_x1, 15);
    EXPECT_EQ_I64(d.meta.pb_y1, 10);
    imgdoc_free(&d);

    // noisybit negative width and Y out-of-bounds must fail cleanly
    EXPECT_EQ_I64(RUN_CLI("noisybit", "--pixel", "2,2", "--width", "-1", src20), 1);
    EXPECT_EQ_I64(RUN_CLI("noisybit", "--pixel", "5,100", "--width", "3", src20), 1);

    // makeemitters: reject <= 0, accept partial 5x4 tile with --downsample 3
    write_const_exr(me54, 5, 4, 1.0f, 2.0f, 3.0f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("makeemitters", "--downsample", "0", me54), 1);
    EXPECT_EQ_I64(RUN_CLI("makeemitters", "--downsample", "3", me54), 0);

    // error: N=1 and N=2 succeed cleanly
    write_const_exr(erref, 2, 2, 0.0f, 0.0f, 0.0f, false, 0);
    write_const_exr(er1,   2, 2, 3.0f, 3.0f, 3.0f, false, 0);
    EXPECT_EQ_I64(RUN_CLI("error", "--reference", erref, "--metric", "MSE", er1), 0);
    EXPECT_EQ_I64(RUN_CLI("error", "--reference", erref, "--metric", "MSE", er1, er1), 0);

    // makesky default elevation must match explicit --elevation 10 (0.174533 rad)
    EXPECT_EQ_I64(RUN_CLI("makesky", "--resolution", "8", "--outfile", sky_d), 0);
    EXPECT_EQ_I64(RUN_CLI("makesky", "--resolution", "8", "--elevation", "10", "--outfile", sky10), 0);
    ImgDoc sd, s10;
    EXPECT_TRUE(imgdoc_read(sky_d, &sd));
    EXPECT_TRUE(imgdoc_read(sky10, &s10));
    for (i32 i = 0; i < 8 * 8 * 3; ++i)
        EXPECT_NEAR_F32(sd.img.pixels_f32[i], s10.img.pixels_f32[i], 1e-6f);
    imgdoc_free(&sd);
    imgdoc_free(&s10);
}

static void cleanup_tmp_files(void) {
    static const char *const paths[] = {
        "build/test_tmp/c_imgtool_test_d1.exr",
        "build/test_tmp/c_imgtool_test_d2.exr",
        "build/test_tmp/c_imgtool_test_dout.exr",
        "build/test_tmp/c_imgtool_test_sky.exr",
        "build/test_tmp/c_imgtool_test_grad.exr",
        "build/test_tmp/c_imgtool_test_conv.png",
        "build/test_tmp/c_imgtool_test_conv.pfm",
        "build/test_tmp/c_imgtool_test_conv.qoi",
        "build/test_tmp/c_imgtool_test_conv.hdr",
        "build/test_tmp/c_imgtool_test_conv2.exr",
        "build/test_tmp/c_imgtool_test_spike.exr",
        "build/test_tmp/c_imgtool_test_despike.exr",
        "build/test_tmp/c_imgtool_test_asm_full.exr",
        "build/test_tmp/c_imgtool_test_asm_00.exr",
        "build/test_tmp/c_imgtool_test_asm_10.exr",
        "build/test_tmp/c_imgtool_test_asm_01.exr",
        "build/test_tmp/c_imgtool_test_asm_11.exr",
        "build/test_tmp/c_imgtool_test_asm_out.exr",
        "build/test_tmp/c_imgtool_test_avg_1.exr",
        "build/test_tmp/c_imgtool_test_avg_2.exr",
        "build/test_tmp/c_imgtool_test_avg_3.exr",
        "build/test_tmp/c_imgtool_test_err_ref.exr",
        "build/test_tmp/c_imgtool_test_out_avg_pfx.exr",
        "build/test_tmp/c_imgtool_test_out_avg_lst.exr",
        "build/test_tmp/c_imgtool_test_err_var.exr",
        "build/test_tmp/c_imgtool_test_imp.exr",
        "build/test_tmp/c_imgtool_test_blm.exr",
        "build/test_tmp/c_imgtool_test_fc.exr",
        "build/test_tmp/c_imgtool_test_wb_in.exr",
        "build/test_tmp/c_imgtool_test_wb_out.exr",
        "build/test_tmp/c_imgtool_test_misc_src.exr",
        "build/test_tmp/c_imgtool_test_misc_out.exr",
        "build/test_tmp/c_imgtool_test_misc_pad.exr",
        "build/test_tmp/c_imgtool_test_misc_sn.exr",
        "build/test_tmp/c_imgtool_test_misc_eq.exr",
        "build/test_tmp/c_imgtool_test_misc_sp.exr",
        "build/test_tmp/crops-c_imgtool_test_misc_sp.exr",
        "build/test_tmp/c_imgtool_test_i54_src20.exr",
        "build/test_tmp/c_imgtool_test_i54_fcrop.exr",
        "build/test_tmp/c_imgtool_test_i54_me54.exr",
        "build/test_tmp/c_imgtool_test_i54_erref.exr",
        "build/test_tmp/c_imgtool_test_i54_er1.exr",
        "build/test_tmp/c_imgtool_test_i54_sky_def.exr",
        "build/test_tmp/c_imgtool_test_i54_sky_10.exr",
    };
    for (usize i = 0; i < ARRAY_LEN(paths); ++i)
        (void)sys_unlink(paths[i]);
}

int c_main(int argc, char **argv) {
    test_ensure_tmp_dir();
    (void)argc;
    (void)argv;
    c_printf("=== C23 Zero-CRT imgtool Test Suite ===\n");
    TEST_RUN(parsers);
    TEST_RUN(colorspace_and_spectral);
    TEST_RUN(flip_metric);
    TEST_RUN(pixel_metrics_and_diff_cli);
    TEST_RUN(makesky);
    TEST_RUN(convert_formats_and_ops);
    TEST_RUN(crop_and_assemble);
    TEST_RUN(average_and_error);
    TEST_RUN(bloom_falsecolor_whitebalance);
    TEST_RUN(misc_commands);
    TEST_RUN(iss54_regressions);
    cleanup_tmp_files();
    shutdown_parallel_pool();
    c_printf("=== Results: %d passed, %d failed ===\n", g_test_passed, g_test_failed);
    return g_test_failed == 0 ? 0 : 1;
}
