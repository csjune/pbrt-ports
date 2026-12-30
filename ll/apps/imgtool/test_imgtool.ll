; apps/imgtool/test_imgtool.ll -- Zero-CRT unit tests for apps/imgtool (`lml test`).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.ImgMeta = type {
  i32, i32, i32, i32, i32, i32, i32, i32, i32,
  i32, float, i32, i32, i32, float, [8 x float], i32, [16 x float], [16 x float]
}
%struct.ArHosekSkyModelState = type {
  [99 x double], [11 x double], double, double,
  [11 x double], [11 x double], double, double
}

declare void @lml_test_reset()
declare void @lml_test_record(ptr, i32)
declare i32 @lml_test_finish()
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_buf_push_u8(ptr, i8)

declare void @pbrt_colorspace_init_std(ptr, ptr, ptr, ptr)
declare void @lml_parallel_init(i32)
declare void @pbrt_ensure_io_hooks()
declare void @lml_parallel_cleanup()
declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @pbrt_clampf(float, float, float)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @pbrt_image_read(ptr, ptr)
declare ptr @pbrt_read_entire_file(ptr, ptr)
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @lml_fs_remove(ptr)
declare i32 @lml_fs_get_cwd(ptr, i32)
declare i32 @lml_fs_mkdir_p(ptr, i32)
declare i32 @pbrt_os_chdir(ptr)
declare void @pbrt_mat3_mul(ptr, ptr, ptr)
declare i32 @lml_hdr_encode(ptr, ptr, ptr)
declare i32 @lml_hdr_decode(ptr, i64, ptr)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)

declare i32 @imgtool_read_image_meta(ptr, ptr, ptr)
declare void @imgtool_peek_metadata(ptr, ptr)
declare i32 @imgtool_write_image_cs(ptr, ptr, i32)
declare i32 @imgtool_write_image_exr_meta(ptr, ptr, ptr)
declare i1 @imgtool_chroma_close(float, float)
declare ptr @imgtool_meta_to_colorspace(ptr, ptr)
declare float @imgtool_image_average(ptr, ptr)
declare i32 @lml_flip_compute(ptr, ptr, i32, i32, float, ptr, ptr)
declare float @imgtool_image_diff_metric(ptr, ptr, i32, ptr, ptr)
declare i32 @imgtool_image_crop(ptr, ptr, i32, i32, i32, i32)
declare i32 @imgtool_gaussian_filter(ptr, ptr, i32, float)
declare void @pbrt_white_balance_mat(%struct.Vec2f, %struct.Vec2f, ptr)
declare void @imgtool_fmt_f64_general(ptr, double, i32)
declare i32 @imgtool_cs_compat(i32, i32)
declare i32 @imgtool_parse_csv_i32s(ptr, ptr, i32)
declare i32 @imgtool_parse_csv_f32s(ptr, ptr, i32)

declare void @imgtool_hosek_init(ptr, double, double, double)
declare double @imgtool_hosek_solar_radiance(ptr, double, double, double)
declare %struct.Vec3f @imgtool_equal_area_square_to_sphere(float, float)
declare void @imgtool_wrap_equal_area_square(float, float, ptr, ptr)
declare %struct.Vec2f @pbrt_daylight_xy(float)
declare float @imgtool_erfinv(float)
declare float @imgtool_sample_normal(float, float, float)
declare void @imgtool_fmt_f32_fixed6(ptr, float)
declare i32 @imgtool_cmd_info(i32, ptr)
declare i32 @imgtool_cmd_diff(i32, ptr)
declare i32 @imgtool_cmd_convert(i32, ptr, i32)
declare i32 @imgtool_cmd_cat(i32, ptr)
declare i32 @imgtool_cmd_average(i32, ptr)
declare i32 @imgtool_cmd_whitebalance(i32, ptr)
declare i32 @imgtool_cmd_makeequiarea(i32, ptr)
declare i32 @imgtool_cmd_makesky(i32, ptr)
declare i32 @imgtool_cmd_error(i32, ptr)
declare i32 @imgtool_cmd_makeemitters(i32, ptr)
declare i32 @imgtool_cmd_assemble(i32, ptr)
declare i32 @imgtool_cmd_splitn(i32, ptr)
declare i32 @imgtool_cmd_noisybit(i32, ptr)

@g_t_name = internal global ptr null, align 8
@g_t_ok = internal global i32 1, align 4

@n_t1 = private unnamed_addr constant [30 x i8] c"imgtool/flip_parity_and_edges\00", align 1
@n_t2 = private unnamed_addr constant [29 x i8] c"imgtool/metrics_mae_mse_mrse\00", align 1
@n_t3 = private unnamed_addr constant [32 x i8] c"imgtool/skymodel_and_equal_area\00", align 1
@n_t4 = private unnamed_addr constant [30 x i8] c"imgtool/ops_crop_gauss_wb_fmt\00", align 1
@n_t5 = private unnamed_addr constant [34 x i8] c"imgtool/edge_cases_and_validation\00", align 1
@s_csv_i_ok = private unnamed_addr constant [4 x i8] c"1,2\00", align 1
@s_csv_i_tr = private unnamed_addr constant [7 x i8] c"1,2abc\00", align 1
@s_csv_i_ex = private unnamed_addr constant [6 x i8] c"1,2,3\00", align 1
@s_csv_f_ok = private unnamed_addr constant [9 x i8] c"0.25,0.5\00", align 1
@s_csv_f_tr = private unnamed_addr constant [11 x i8] c"0.25,0.5xy\00", align 1
@p_fa = private unnamed_addr constant [28 x i8] c"../../tests/data/flip_a.exr\00", align 1
@p_fb = private unnamed_addr constant [28 x i8] c"../../tests/data/flip_b.exr\00", align 1
@s_exp_0 = private unnamed_addr constant [2 x i8] c"0\00", align 1
@s_exp_sci = private unnamed_addr constant [9 x i8] c"1.23e-05\00", align 1

@g_rle_hdr = private constant [97 x i8] [i8 35, i8 63, i8 82, i8 65, i8 68, i8 73, i8 65, i8 78, i8 67, i8 69, i8 10, i8 70, i8 79, i8 82, i8 77, i8 65, i8 84, i8 61, i8 51, i8 50, i8 45, i8 98, i8 105, i8 116, i8 95, i8 114, i8 108, i8 101, i8 95, i8 114, i8 103, i8 98, i8 101, i8 10, i8 10, i8 45, i8 89, i8 32, i8 50, i8 32, i8 43, i8 88, i8 32, i8 56, i8 10, i8 2, i8 2, i8 0, i8 8, i8 -120, i8 -128, i8 -120, i8 64, i8 -120, i8 32, i8 -120, i8 -127, i8 2, i8 2, i8 0, i8 8, i8 8, i8 0, i8 -128, i8 -128, i8 -128, i8 0, i8 0, i8 0, i8 0, i8 8, i8 0, i8 64, i8 0, i8 -128, i8 0, i8 0, i8 0, i8 0, i8 8, i8 0, i8 32, i8 0, i8 -128, i8 0, i8 0, i8 0, i8 0, i8 8, i8 0, i8 -126, i8 -125, i8 -128, i8 0, i8 0, i8 0, i8 0], align 1
@n_t6 = private unnamed_addr constant [33 x i8] c"imgtool/hdr_read_write_roundtrip\00", align 1
@n_t7 = private unnamed_addr constant [40 x i8] c"imgtool/erfinv_assemble_splitn_noisybit\00", align 1
@p_tmp_hdr = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_hdr.hdr\00", align 1
@p_tmp_aces = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_aces.hdr\00", align 1
@p_tmp_exr = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_cvt.exr\00", align 1
@p_tmp_hdr2 = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_cvt2.hdr\00", align 1
@p_tmp_pfm = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_cvt.pfm\00", align 1
@p_tmp_hdr3 = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_cvt3.hdr\00", align 1
@p_tmp_t0 = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_tile0.exr\00", align 1
@p_tmp_t1 = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_tile1.exr\00", align 1
@p_tmp_asm = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_asm.exr\00", align 1
@p_tmp_sp_a = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_spa.exr\00", align 1
@p_tmp_sp_b = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_spb.exr\00", align 1
@p_tmp_sp_out = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_spout.exr\00", align 1
@p_tmp_sp_cr = private unnamed_addr constant [46 x i8] c"build/test_tmp/crops-pbrt_imgtool_t_spout.exr\00", align 1
@s_arg_bin = private unnamed_addr constant [8 x i8] c"imgtool\00", align 1
@s_arg_cvt = private unnamed_addr constant [8 x i8] c"convert\00", align 1
@s_arg_asm = private unnamed_addr constant [9 x i8] c"assemble\00", align 1
@s_arg_spn = private unnamed_addr constant [7 x i8] c"splitn\00", align 1
@s_arg_nbt = private unnamed_addr constant [9 x i8] c"noisybit\00", align 1
@s_arg_out = private unnamed_addr constant [10 x i8] c"--outfile\00", align 1
@s_arg_crop = private unnamed_addr constant [7 x i8] c"--crop\00", align 1
@s_arg_csz = private unnamed_addr constant [11 x i8] c"--cropsize\00", align 1
@s_arg_c44 = private unnamed_addr constant [4 x i8] c"4,4\00", align 1
@s_arg_8 = private unnamed_addr constant [2 x i8] c"8\00", align 1
@s_arg_0 = private unnamed_addr constant [2 x i8] c"0\00", align 1
@s_arg_pix = private unnamed_addr constant [8 x i8] c"--pixel\00", align 1
@s_arg_p10_1 = private unnamed_addr constant [5 x i8] c"10,1\00", align 1
@s_arg_p8_8 = private unnamed_addr constant [4 x i8] c"8,8\00", align 1
@s_arg_w = private unnamed_addr constant [8 x i8] c"--width\00", align 1
@s_arg_3 = private unnamed_addr constant [2 x i8] c"3\00", align 1
@s_arg_4 = private unnamed_addr constant [2 x i8] c"4\00", align 1
@s_arg_m1 = private unnamed_addr constant [3 x i8] c"-1\00", align 1
@s_arg_n = private unnamed_addr constant [4 x i8] c"--n\00", align 1
@s_arg_20 = private unnamed_addr constant [3 x i8] c"20\00", align 1
@s_arg_5 = private unnamed_addr constant [2 x i8] c"5\00", align 1
@s_arg_bad = private unnamed_addr constant [8 x i8] c"--bogus\00", align 1
@p_tmp_png = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_cvt.png\00", align 1
@p_tmp_qoi = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_cvt.qoi\00", align 1
@p_tmp_hdr_d = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_diff.hdr\00", align 1
@p_tmp_dir = private unnamed_addr constant [15 x i8] c"build/test_tmp\00", align 1
@p_tmp_asm_rel = private unnamed_addr constant [23 x i8] c"pbrt_imgtool_t_asm.exr\00", align 1
@p_tmp_mcsv = private unnamed_addr constant [21 x i8] c"build/test_tmp/m.csv\00", align 1
@p_tmp_bcsv = private unnamed_addr constant [21 x i8] c"build/test_tmp/b.csv\00", align 1
@s_arg_info = private unnamed_addr constant [5 x i8] c"info\00", align 1
@s_arg_diff = private unnamed_addr constant [5 x i8] c"diff\00", align 1
@s_arg_ref = private unnamed_addr constant [12 x i8] c"--reference\00", align 1
@s_arg_metric = private unnamed_addr constant [9 x i8] c"--metric\00", align 1
@s_arg_mae = private unnamed_addr constant [4 x i8] c"MAE\00", align 1
@s_arg_flip = private unnamed_addr constant [5 x i8] c"FLIP\00", align 1
@s_arg_emp = private unnamed_addr constant [1 x i8] c"\00", align 1
@s_arg_1 = private unnamed_addr constant [2 x i8] c"1\00", align 1
@s_arg_ovf_px = private unnamed_addr constant [24 x i8] c"-2147483640,-2147483640\00", align 1
@s_arg_ovf_w = private unnamed_addr constant [11 x i8] c"2147483640\00", align 1
@s_arg_ovf_csz = private unnamed_addr constant [10 x i8] c"715827883\00", align 1
@s_arg_max_cr = private unnamed_addr constant [13 x i8] c"2147483640,0\00", align 1
@s_csv_i_ovf = private unnamed_addr constant [13 x i8] c"4294967297,2\00", align 1
@s_exp_tie1 = private unnamed_addr constant [9 x i8] c"0.007812\00", align 1
@s_exp_tie3 = private unnamed_addr constant [9 x i8] c"0.023438\00", align 1
@s_exp_e20 = private unnamed_addr constant [29 x i8] c"100000002004087734272.000000\00", align 1
@s_exp_nan = private unnamed_addr constant [4 x i8] c"nan\00", align 1
@s_exp_ninf = private unnamed_addr constant [5 x i8] c"-inf\00", align 1
@s_exp_nz = private unnamed_addr constant [10 x i8] c"-0.000000\00", align 1

@n_t8 = private unnamed_addr constant [41 x i8] c"imgtool/d4_security_and_edge_regressions\00", align 1
@p_tmp_64ch = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_64ch.exr\00", align 1
@p_tmp_64eq = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_64eq.exr\00", align 1
@p_tmp_64ds = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_64ds.exr\00", align 1
@p_tmp_64avg = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_64avg.exr\00", align 1
@p_tmp_3ch = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_3ch.exr\00", align 1
@p_tmp_sky = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_sky.exr\00", align 1
@p_tmp_wb = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_imgtool_t_wb.exr\00", align 1
@p_tmp_rep = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_rep.exr\00", align 1
@p_tmp_c5 = private unnamed_addr constant [37 x i8] c"build/test_tmp/pbrt_imgtool_t_c5.exr\00", align 1
@p_tmp_zattr = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_zattr.exr\00", align 1
@s_arg_eq = private unnamed_addr constant [13 x i8] c"makeequiarea\00", align 1
@s_arg_res = private unnamed_addr constant [13 x i8] c"--resolution\00", align 1
@s_arg_desp = private unnamed_addr constant [10 x i8] c"--despike\00", align 1
@s_arg_10 = private unnamed_addr constant [3 x i8] c"10\00", align 1
@s_arg_avg = private unnamed_addr constant [8 x i8] c"average\00", align 1
@s_arg_err = private unnamed_addr constant [6 x i8] c"error\00", align 1
@s_arg_sky = private unnamed_addr constant [8 x i8] c"makesky\00", align 1
@s_arg_turb = private unnamed_addr constant [12 x i8] c"--turbidity\00", align 1
@s_arg_nan = private unnamed_addr constant [4 x i8] c"nan\00", align 1
@s_arg_wb = private unnamed_addr constant [13 x i8] c"whitebalance\00", align 1
@s_arg_temp = private unnamed_addr constant [14 x i8] c"--temperature\00", align 1
@s_arg_inf = private unnamed_addr constant [4 x i8] c"inf\00", align 1
@s_arg_me = private unnamed_addr constant [13 x i8] c"makeemitters\00", align 1
@s_arg_ds = private unnamed_addr constant [13 x i8] c"--downsample\00", align 1
@s_arg_65536 = private unnamed_addr constant [6 x i8] c"65536\00", align 1
@s_arg_rep = private unnamed_addr constant [12 x i8] c"--repeatpix\00", align 1
@s_arg_bigrep = private unnamed_addr constant [11 x i8] c"1073741825\00", align 1
@s_arg_cat = private unnamed_addr constant [4 x i8] c"cat\00", align 1
@s_arg_csv = private unnamed_addr constant [6 x i8] c"--csv\00", align 1
@s_arg_out_eq = private unnamed_addr constant [11 x i8] c"--outfile=\00", align 1
@g_zattr_exr = private constant [16 x i8] [i8 118, i8 47, i8 49, i8 1, i8 2, i8 0, i8 0, i8 0, i8 122, i8 0, i8 116, i8 0, i8 0, i8 0, i8 0, i8 0], align 1
@n_t9 = private unnamed_addr constant [30 x i8] c"imgtool/iss54_cli_regressions\00", align 1
@p_tmp_i54_src = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_i54.exr\00", align 1
@p_tmp_fcrop = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_fcrop.exr\00", align 1
@p_tmp_me54 = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_imgtool_t_me54.exr\00", align 1
@p_tmp_erref = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_imgtool_t_erref.exr\00", align 1
@p_tmp_er1 = private unnamed_addr constant [38 x i8] c"build/test_tmp/pbrt_imgtool_t_er1.exr\00", align 1
@s_arg_flipy = private unnamed_addr constant [8 x i8] c"--flipy\00", align 1
@s_arg_c315 = private unnamed_addr constant [9 x i8] c"3,15,2,8\00", align 1
@s_arg_mse = private unnamed_addr constant [4 x i8] c"MSE\00", align 1

define internal void @test_unlink(ptr %path) nounwind {
entry:
  %r = call i32 @lml_fs_remove(ptr %path)
  ret void
}

define internal i64 @test_getcwd(ptr %buf, i64 %sz) nounwind {
entry:
  %sz32 = trunc i64 %sz to i32
  %r = call i32 @lml_fs_get_cwd(ptr %buf, i32 %sz32)
  %r64 = sext i32 %r to i64
  ret i64 %r64
}

define internal i64 @test_chdir(ptr %path) nounwind {
entry:
  %r = call i32 @pbrt_os_chdir(ptr %path)
  %ok = icmp ne i32 %r, 0
  %res = select i1 %ok, i64 0, i64 -1
  ret i64 %res
}

define internal i1 @chk_fmt_f32(float %v, ptr %exp) nounwind {
entry:
  %b = alloca %struct.LmlByteBuf, align 8
  call void @lml_buf_init(ptr %b)
  call void @imgtool_fmt_f32_fixed6(ptr %b, float %v)
  %z = call i32 @lml_buf_push_u8(ptr %b, i8 0)
  %dp = getelementptr %struct.LmlByteBuf, ptr %b, i64 0, i32 0
  %d = load ptr, ptr %dp, align 8
  %eq = call i32 @lml_str_eq(ptr %d, ptr %exp)
  call void @lml_buf_free(ptr %b)
  %ok = icmp ne i32 %eq, 0
  ret i1 %ok
}

define internal void @t_begin(ptr %n) nounwind {
entry:
  store ptr %n, ptr @g_t_name, align 8
  store i32 1, ptr @g_t_ok, align 4
  ret void
}

define internal void @t_check(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %fail
fail:
  store i32 0, ptr @g_t_ok, align 4
  ret void
ok:
  ret void
}

define internal void @t_end() nounwind {
entry:
  %nm = load ptr, ptr @g_t_name, align 8
  %ok = load i32, ptr @g_t_ok, align 4
  call void @lml_test_record(ptr %nm, i32 %ok)
  ret void
}

define internal i1 @near_f(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

define internal void @t_flip() nounwind {
entry:
  %im_a = alloca %struct.PbrtImage, align 8
  %im_b = alloca %struct.PbrtImage, align 8
  %err = alloca [16 x float], align 4
  %same4 = alloca [48 x float], align 4
  %mean_f = alloca float, align 4
  call void @t_begin(ptr @n_t1)

  ; 0x0 guard (must reject cleanly with 0 without crashing)
  %fl0 = call i32 @lml_flip_compute(ptr %same4, ptr %same4, i32 0, i32 0, float 0.0, ptr %err, ptr null)
  %fl0_ok = icmp eq i32 %fl0, 0
  call void @t_check(i1 %fl0_ok)

  ; Identical 4x4 image -> FLIP == 0.0
  br label %fill4
fill4:
  %fi = phi i64 [ 0, %entry ], [ %fi1, %fill4 ]
  %fp = getelementptr [48 x float], ptr %same4, i64 0, i64 %fi
  store float 0.5, ptr %fp, align 4
  %fi1 = add i64 %fi, 1
  %fmore = icmp slt i64 %fi1, 48
  br i1 %fmore, label %fill4, label %run4

run4:
  %fl4 = call i32 @lml_flip_compute(ptr %same4, ptr %same4, i32 4, i32 4, float 0.0, ptr %err, ptr null)
  %fl4_ok = icmp eq i32 %fl4, 1
  call void @t_check(i1 %fl4_ok)
  %e0 = load float, ptr %err, align 4
  %e0_ok = call i1 @near_f(float %e0, float 0.0, float f0x33D6BF95) ; 1e-7
  call void @t_check(i1 %e0_ok)

  ; Real 512x512 flip_a.exr vs flip_b.exr parity against pbrt-v4 (0.14557932)
  %ra = call i32 @pbrt_image_read(ptr @p_fa, ptr %im_a)
  %rb = call i32 @pbrt_image_read(ptr @p_fb, ptr %im_b)
  %ok_ab = and i32 %ra, %rb
  %b_ab = icmp ne i32 %ok_ab, 0
  call void @t_check(i1 %b_ab)
  br i1 %b_ab, label %run_real, label %done

run_real:
  %pa = getelementptr %struct.PbrtImage, ptr %im_a, i64 0, i32 6
  %pb = getelementptr %struct.PbrtImage, ptr %im_b, i64 0, i32 6
  %pixa = load ptr, ptr %pa, align 8
  %pixb = load ptr, ptr %pb, align 8
  %out_f = call ptr @lml_alloc_zero(i64 1048576) ; 512*512*4
  %flr = call i32 @lml_flip_compute(ptr %pixa, ptr %pixb, i32 512, i32 512, float 0.0, ptr %out_f, ptr %mean_f)
  %flr_ok = icmp eq i32 %flr, 1
  call void @t_check(i1 %flr_ok)
  br label %sloop
sloop:
  %si = phi i64 [ 0, %run_real ], [ %si1, %sloop ]
  %sum = phi double [ 0.0, %run_real ], [ %sum1, %sloop ]
  %ep = getelementptr float, ptr %out_f, i64 %si
  %ev = load float, ptr %ep, align 4
  %evd = fpext float %ev to double
  %sum1 = fadd double %sum, %evd
  %si1 = add i64 %si, 1
  %smore = icmp slt i64 %si1, 262144
  br i1 %smore, label %sloop, label %chk_real
chk_real:
  %avgd = fdiv double %sum1, 262144.0
  %avgf = fptrunc double %avgd to float
  %mv = load float, ptr %mean_f, align 4
  %ok_fl = call i1 @near_f(float %avgf, float f0x3E15123F, float f0x38D1B717) ; 0.1455774 +- 1e-4
  %ok_flm = call i1 @near_f(float %mv, float %avgf, float f0x33D6BF95)
  call void @t_check(i1 %ok_fl)
  call void @t_check(i1 %ok_flm)
  call void @lml_free(ptr %out_f)
  call void @lml_img_free(ptr %im_a)
  call void @lml_img_free(ptr %im_b)
  br label %done

done:
  call void @t_end()
  ret void
}

define internal void @t_metrics() nounwind {
entry:
  %im_a = alloca %struct.PbrtImage, align 8
  %im_b = alloca %struct.PbrtImage, align 8
  %mx = alloca float, align 4
  call void @t_begin(ptr @n_t2)

  %ra = call i32 @pbrt_image_read(ptr @p_fa, ptr %im_a)
  %rb = call i32 @pbrt_image_read(ptr @p_fb, ptr %im_b)
  %ok = and i32 %ra, %rb
  %bok = icmp ne i32 %ok, 0
  call void @t_check(i1 %bok)
  br i1 %bok, label %run, label %done
run:
  %mae = call float @imgtool_image_diff_metric(ptr %im_b, ptr %im_a, i32 0, ptr null, ptr %mx)
  %mse = call float @imgtool_image_diff_metric(ptr %im_b, ptr %im_a, i32 1, ptr null, ptr %mx)
  %mrse = call float @imgtool_image_diff_metric(ptr %im_b, ptr %im_a, i32 2, ptr null, ptr %mx)
  %same = call float @imgtool_image_diff_metric(ptr %im_a, ptr %im_a, i32 1, ptr null, ptr %mx)
  %ok1 = call i1 @near_f(float %mae, float f0x3C8260D4, float f0x3727C5AC)  ; 0.01591555 +- 1e-5
  %ok2 = call i1 @near_f(float %mse, float f0x39B0F47C, float f0x33D6BF95)  ; 0.0003374995 +- 1e-7
  %ok3 = call i1 @near_f(float %mrse, float f0x3BA7815C, float f0x3727C5AC) ; 0.005111888 +- 1e-5
  %ok4 = fcmp oeq float %same, 0.0
  call void @t_check(i1 %ok1)
  call void @t_check(i1 %ok2)
  call void @t_check(i1 %ok3)
  call void @t_check(i1 %ok4)
  call void @lml_img_free(ptr %im_a)
  call void @lml_img_free(ptr %im_b)
  br label %done
done:
  call void @t_end()
  ret void
}

define internal void @t_sky_ea() nounwind {
entry:
  %st = alloca %struct.ArHosekSkyModelState, align 8
  %wu = alloca float, align 4
  %wv = alloca float, align 4
  call void @t_begin(ptr @n_t3)

  ; EqualAreaSquareToSphere(0.5, 0.5) == (0, 0, 1)
  %z = call %struct.Vec3f @imgtool_equal_area_square_to_sphere(float 0.5, float 0.5)
  %zx = extractvalue %struct.Vec3f %z, 0
  %zy = extractvalue %struct.Vec3f %z, 1
  %zz = extractvalue %struct.Vec3f %z, 2
  %z_ok0 = call i1 @near_f(float %zx, float 0.0, float f0x3727C5AC)
  %z_ok1 = call i1 @near_f(float %zy, float 0.0, float f0x3727C5AC)
  %z_ok2 = call i1 @near_f(float %zz, float 1.0, float f0x3727C5AC)
  call void @t_check(i1 %z_ok0)
  call void @t_check(i1 %z_ok1)
  call void @t_check(i1 %z_ok2)

  ; WrapEqualAreaSquare(-0.125, 0.25) == (0.125, 0.75)
  call void @imgtool_wrap_equal_area_square(float -0.125, float 0.25, ptr %wu, ptr %wv)
  %u1 = load float, ptr %wu, align 4
  %v1 = load float, ptr %wv, align 4
  %w_ok0 = call i1 @near_f(float %u1, float 0.125, float f0x3727C5AC)
  %w_ok1 = call i1 @near_f(float %v1, float 0.75, float f0x3727C5AC)
  call void @t_check(i1 %w_ok0)
  call void @t_check(i1 %w_ok1)

  ; Hosek-Wilkie sky radiance: sun disk (gamma=0) >> zenith background (gamma=1.0)
  call void @imgtool_hosek_init(ptr %st, double f0x3FE0C152382D7365, double 3.0, double 0.5) ; elev=30 deg
  %r_sky = call double @imgtool_hosek_solar_radiance(ptr %st, double 0.5, double 1.0, double 550.0)
  %r_sun = call double @imgtool_hosek_solar_radiance(ptr %st, double 1.0, double 0.0, double 550.0)
  %s_pos = fcmp ogt double %r_sky, 0.0
  %sun_hi = fcmp ogt double %r_sun, %r_sky
  call void @t_check(i1 %s_pos)
  call void @t_check(i1 %sun_hi)

  ; Daylight D(6500) near D65 (0.3127, 0.3290), D(3000) blackbody near (0.4369, 0.4041)
  %d65 = call %struct.Vec2f @pbrt_daylight_xy(float 6500.0)
  %d65x = extractvalue %struct.Vec2f %d65, 0
  %d65y = extractvalue %struct.Vec2f %d65, 1
  %k_d65x = call i1 @near_f(float %d65x, float f0x3EA01A37, float f0x3B03126F) ; 0.3127 +- 0.002
  %k_d65y = call i1 @near_f(float %d65y, float f0x3EA872B0, float f0x3B03126F) ; 0.3290 +- 0.002
  call void @t_check(i1 %k_d65x)
  call void @t_check(i1 %k_d65y)

  %d30 = call %struct.Vec2f @pbrt_daylight_xy(float 3000.0)
  %d30x = extractvalue %struct.Vec2f %d30, 0
  %k_d30 = call i1 @near_f(float %d30x, float f0x3EDFB15B, float f0x3BA3D70A) ; 0.4369 +- 0.005
  call void @t_check(i1 %k_d30)

  call void @t_end()
  ret void
}

declare ptr @pbrt_colorspace_get_named(ptr)
declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_illuminant_xyz(ptr, i32, i32, ptr)
declare void @imgtool_white_balance_rgb(float, float, ptr, ptr)

@wb_name = private unnamed_addr constant [26 x i8] c"imgtool/white_balance_rgb\00"
@wb_cs0 = private unnamed_addr constant [5 x i8] c"srgb\00"
@wb_cs1 = private unnamed_addr constant [7 x i8] c"dci-p3\00"
@wb_cs2 = private unnamed_addr constant [8 x i8] c"rec2020\00"
@wb_cs3 = private unnamed_addr constant [11 x i8] c"aces2065-1\00"
@wb_source16 = private unnamed_addr constant [11 x i8] c"stdillum-A\00"
@wb_source30 = private unnamed_addr constant [13 x i8] c"stdillum-F12\00"

define internal void @check_wb_rgb(ptr %target, ptr %illuminant, float %temperature, i64 %index, float %expected) nounwind {
entry:
  %m = alloca %struct.SquareMatrix3, align 4
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  %dense = alloca [471 x float], align 4
  %is_daylight = icmp eq ptr %illuminant, null
  br i1 %is_daylight, label %daylight, label %named
daylight:
  %xy = call %struct.Vec2f @pbrt_daylight_xy(float %temperature)
  %dx = extractvalue %struct.Vec2f %xy, 0
  %dy = extractvalue %struct.Vec2f %xy, 1
  br label %apply
named:
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %illuminant, ptr %nf, ptr %norm)
  %n = load i32, ptr %nf, align 4
  %do_norm = load i32, ptr %norm, align 4
  %xyz = call %struct.Vec3f @pbrt_illuminant_xyz(ptr %pairs, i32 %n, i32 %do_norm, ptr %dense)
  %X = extractvalue %struct.Vec3f %xyz, 0
  %Y = extractvalue %struct.Vec3f %xyz, 1
  %Z = extractvalue %struct.Vec3f %xyz, 2
  %s0 = fadd float %X, %Y
  %sum = fadd float %s0, %Z
  %ix = fdiv float %X, %sum
  %iy = fdiv float %Y, %sum
  br label %apply
apply:
  %x = phi float [ %dx, %daylight ], [ %ix, %named ]
  %y = phi float [ %dy, %daylight ], [ %iy, %named ]
  %cs = call ptr @pbrt_colorspace_get_named(ptr %target)
  call void @imgtool_white_balance_rgb(float %x, float %y, ptr %cs, ptr %m)
  %p = getelementptr float, ptr %m, i64 %index
  %got = load float, ptr %p, align 4
  %ok = fcmp oeq float %got, %expected
  call void @t_check(i1 %ok)
  ret void
}

define internal void @t_white_balance() nounwind {
entry:
  call void @t_begin(ptr @wb_name)
  call void @check_wb_rgb(ptr @wb_cs0, ptr null, float 3997.0, i64 0, float f0x3F5E878A)
  call void @check_wb_rgb(ptr @wb_cs3, ptr null, float 3998.0, i64 5, float f0x3D6E24AC)
  call void @check_wb_rgb(ptr @wb_cs1, ptr null, float 6500.0, i64 4, float f0x3F7FFF7C)
  call void @check_wb_rgb(ptr @wb_cs2, ptr @wb_source16, float 0.0, i64 6, float f0x3C725670)
  call void @check_wb_rgb(ptr @wb_cs0, ptr @wb_source30, float 0.0, i64 1, float f0xBED5A43B)
  call void @t_end()
  ret void
}

define internal void @t_ops() nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %dst = alloca %struct.PbrtImage, align 8
  %m = alloca %struct.SquareMatrix3, align 4
  %buf = alloca %struct.LmlByteBuf, align 8
  call void @t_begin(ptr @n_t4)

  ; 8x8 constant image 0.75 -> GaussianFilter stays 0.75; crop bounds checks
  %ok0 = call i32 @lml_img_init(ptr %src, i32 8, i32 8, i32 3, i32 2, i32 0)
  br label %fy
fy:
  %y = phi i32 [ 0, %entry ], [ %y1, %fyn ]
  %yd = icmp sge i32 %y, 8
  br i1 %yd, label %chk_crop, label %fx
fx:
  %x = phi i32 [ 0, %fy ], [ %x1, %fx ]
  call void @lml_img_set_channel(ptr %src, i32 %x, i32 %y, i32 0, float 0.75)
  call void @lml_img_set_channel(ptr %src, i32 %x, i32 %y, i32 1, float 0.75)
  call void @lml_img_set_channel(ptr %src, i32 %x, i32 %y, i32 2, float 0.75)
  %x1 = add i32 %x, 1
  %xm = icmp slt i32 %x1, 8
  br i1 %xm, label %fx, label %fyn
fyn:
  %y1 = add i32 %y, 1
  br label %fy

chk_crop:
  ; Out-of-bounds crop MUST fail (return 0)
  %c_oob1 = call i32 @imgtool_image_crop(ptr %src, ptr %dst, i32 -1, i32 0, i32 4, i32 4)
  %c_oob2 = call i32 @imgtool_image_crop(ptr %src, ptr %dst, i32 0, i32 0, i32 9, i32 4)
  %c_oob3 = call i32 @imgtool_image_crop(ptr %src, ptr %dst, i32 5, i32 0, i32 3, i32 4)
  %b_o1 = icmp eq i32 %c_oob1, 0
  %b_o2 = icmp eq i32 %c_oob2, 0
  %b_o3 = icmp eq i32 %c_oob3, 0
  call void @t_check(i1 %b_o1)
  call void @t_check(i1 %b_o2)
  call void @t_check(i1 %b_o3)

  ; Valid crop succeeds
  %c_ok = call i32 @imgtool_image_crop(ptr %src, ptr %dst, i32 2, i32 2, i32 6, i32 6)
  %bc_ok = icmp ne i32 %c_ok, 0
  call void @t_check(i1 %bc_ok)
  call void @lml_img_free(ptr %dst)

  ; GaussianFilter preserves constant 0.75
  %gok = call i32 @imgtool_gaussian_filter(ptr %src, ptr %dst, i32 3, float 1.5)
  %gv = call float @lml_img_get_channel(ptr %dst, i32 4, i32 4, i32 1, i32 1)
  %gv_ok = call i1 @near_f(float %gv, float 0.75, float f0x3727C5AC)
  call void @t_check(i1 %gv_ok)
  call void @lml_img_free(ptr %dst)
  call void @lml_img_free(ptr %src)

  ; WhiteBalance(D65, D65) == Identity
  call void @pbrt_white_balance_mat(%struct.Vec2f { float f0x3EA01A37, float f0x3EA872B0 }, %struct.Vec2f { float f0x3EA01A37, float f0x3EA872B0 }, ptr %m)
  %m0p = getelementptr float, ptr %m, i64 0
  %m1p = getelementptr float, ptr %m, i64 1
  %m4p = getelementptr float, ptr %m, i64 4
  %m8p = getelementptr float, ptr %m, i64 8
  %m0 = load float, ptr %m0p, align 4
  %m1 = load float, ptr %m1p, align 4
  %m4 = load float, ptr %m4p, align 4
  %m8 = load float, ptr %m8p, align 4
  %wb0 = call i1 @near_f(float %m0, float 1.0, float f0x38D1B717)
  %wb1 = call i1 @near_f(float %m1, float 0.0, float f0x38D1B717)
  %wb4 = call i1 @near_f(float %m4, float 1.0, float f0x38D1B717)
  %wb8 = call i1 @near_f(float %m8, float 1.0, float f0x38D1B717)
  call void @t_check(i1 %wb0)
  call void @t_check(i1 %wb1)
  call void @t_check(i1 %wb4)
  call void @t_check(i1 %wb8)

  ; fmt_f64_general("0" and "1.23e-05")
  call void @lml_buf_init(ptr %buf)
  call void @imgtool_fmt_f64_general(ptr %buf, double 0.0, i32 6)
  %z0 = call i32 @lml_buf_push_u8(ptr %buf, i8 0)
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %d0 = load ptr, ptr %dp, align 8
  %eq0 = call i32 @lml_str_eq(ptr %d0, ptr @s_exp_0)
  %beq0 = icmp ne i32 %eq0, 0
  call void @t_check(i1 %beq0)

  store i32 0, ptr %lp, align 4
  call void @imgtool_fmt_f64_general(ptr %buf, double 1.23e-5, i32 6)
  %z1 = call i32 @lml_buf_push_u8(ptr %buf, i8 0)
  %d1 = load ptr, ptr %dp, align 8
  %eq1 = call i32 @lml_str_eq(ptr %d1, ptr @s_exp_sci)
  %beq1 = icmp ne i32 %eq1, 0
  call void @t_check(i1 %beq1)
  call void @lml_buf_free(ptr %buf)

  call void @t_end()
  ret void
}

define internal void @t_edge_cases() nounwind {
entry:
  %a = alloca %struct.PbrtImage, align 8
  %b = alloca %struct.PbrtImage, align 8
  %dst = alloca %struct.PbrtImage, align 8
  %mx = alloca float, align 4
  %m = alloca %struct.SquareMatrix3, align 4
  %iv = alloca [4 x i32], align 4
  %fv = alloca [4 x float], align 4
  call void @t_begin(ptr @n_t5)

  ; 1. NaN pixel in diff_metric must propagate NaN into out_max (not 0.0)
  %ok_a = call i32 @lml_img_init(ptr %a, i32 2, i32 2, i32 3, i32 2, i32 0)
  %ok_b = call i32 @lml_img_init(ptr %b, i32 2, i32 2, i32 3, i32 2, i32 0)
  %nan_v = fdiv float 0.0, 0.0
  call void @lml_img_set_channel(ptr %a, i32 0, i32 0, i32 0, float 0.75)
  call void @lml_img_set_channel(ptr %b, i32 0, i32 0, i32 0, float %nan_v)
  %mse_nan = call float @imgtool_image_diff_metric(ptr %b, ptr %a, i32 1, ptr null, ptr %mx)
  %mx_nan = load float, ptr %mx, align 4
  %is_u1 = fcmp uno float %mse_nan, 0.0
  %is_u2 = fcmp uno float %mx_nan, 0.0
  call void @t_check(i1 %is_u1)
  call void @t_check(i1 %is_u2)

  ; 2. GaussianFilter with rad=0, sigma=0.0 must be exact identity (no NaN)
  %gok0 = call i32 @imgtool_gaussian_filter(ptr %a, ptr %dst, i32 0, float 0.0)
  %bg0 = icmp ne i32 %gok0, 0
  call void @t_check(i1 %bg0)
  %gv0 = call float @lml_img_get_channel(ptr %dst, i32 0, i32 0, i32 0, i32 1)
  %gv0_ok = call i1 @near_f(float %gv0, float 0.75, float f0x33D6BF95)
  call void @t_check(i1 %gv0_ok)
  call void @lml_img_free(ptr %dst)
  call void @lml_img_free(ptr %a)
  call void @lml_img_free(ptr %b)

  ; 3. Color space compatibility checks
  %cc01 = call i32 @imgtool_cs_compat(i32 0, i32 1)
  %cc51 = call i32 @imgtool_cs_compat(i32 5, i32 1)
  %cc44 = call i32 @imgtool_cs_compat(i32 4, i32 4)
  %cc14 = call i32 @imgtool_cs_compat(i32 1, i32 4)
  %cc04 = call i32 @imgtool_cs_compat(i32 0, i32 4)
  %bc01 = icmp eq i32 %cc01, 1
  %bc51 = icmp eq i32 %cc51, 0
  %bc44 = icmp eq i32 %cc44, 1
  %bc14 = icmp eq i32 %cc14, 0
  %bc04 = icmp eq i32 %cc04, 0
  call void @t_check(i1 %bc01)
  call void @t_check(i1 %bc51)
  call void @t_check(i1 %bc44)
  call void @t_check(i1 %bc14)
  call void @t_check(i1 %bc04)

  ; 4. Low-temperature blackbody chromaticity (T=100K) must be finite in (0, 1)
  %d100 = call %struct.Vec2f @pbrt_daylight_xy(float 100.0)
  %dx100 = extractvalue %struct.Vec2f %d100, 0
  %dy100 = extractvalue %struct.Vec2f %d100, 1
  %x100_a = fcmp ogt float %dx100, 0.0
  %x100_b = fcmp olt float %dx100, 1.0
  %y100_a = fcmp ogt float %dy100, 0.0
  %y100_b = fcmp olt float %dy100, 1.0
  call void @t_check(i1 %x100_a)
  call void @t_check(i1 %x100_b)
  call void @t_check(i1 %y100_a)
  call void @t_check(i1 %y100_b)

  ; 5. WhiteBalance with sy=0.0 must not produce NaN
  call void @pbrt_white_balance_mat(%struct.Vec2f { float 0.3125, float 0.0 }, %struct.Vec2f { float 0.3125, float 0.328125 }, ptr %m)
  %wb_m0 = load float, ptr %m, align 4
  %wb_ord = fcmp ord float %wb_m0, 0.0
  call void @t_check(i1 %wb_ord)

  ; 6. CSV parser rejects trailing garbage and excess items, accepts exact
  %ci_ok = call i32 @imgtool_parse_csv_i32s(ptr @s_csv_i_ok, ptr %iv, i32 2)
  %ci_tr = call i32 @imgtool_parse_csv_i32s(ptr @s_csv_i_tr, ptr %iv, i32 2)
  %ci_ex = call i32 @imgtool_parse_csv_i32s(ptr @s_csv_i_ex, ptr %iv, i32 2)
  %cf_ok = call i32 @imgtool_parse_csv_f32s(ptr @s_csv_f_ok, ptr %fv, i32 2)
  %cf_tr = call i32 @imgtool_parse_csv_f32s(ptr @s_csv_f_tr, ptr %fv, i32 2)
  %ci_ov = call i32 @imgtool_parse_csv_i32s(ptr @s_csv_i_ovf, ptr %iv, i32 2)
  %bi_ok = icmp eq i32 %ci_ok, 1
  %bi_tr = icmp eq i32 %ci_tr, 0
  %bi_ex = icmp eq i32 %ci_ex, 0
  %bi_ov = icmp eq i32 %ci_ov, 0
  %bf_ok = icmp eq i32 %cf_ok, 1
  %bf_tr = icmp eq i32 %cf_tr, 0
  call void @t_check(i1 %bi_ok)
  call void @t_check(i1 %bi_tr)
  call void @t_check(i1 %bi_ex)
  call void @t_check(i1 %bi_ov)
  call void @t_check(i1 %bf_ok)
  call void @t_check(i1 %bf_tr)

  call void @t_end()
  ret void
}

define internal void @t_hdr() nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %dec = alloca %struct.PbrtImage, align 8
  %rle_im = alloca %struct.PbrtImage, align 8
  %disk_im = alloca %struct.PbrtImage, align 8
  %aces_im = alloca %struct.PbrtImage, align 8
  %cvt_im = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %out_buf = alloca ptr, align 8
  %out_len = alloca i64, align 8
  %mx = alloca float, align 4
  %argv_cvt = alloca [9 x ptr], align 8
  call void @t_begin(ptr @n_t6)

  ; 1. In-memory HDR encode/decode roundtrip across wide dynamic range (0, 0.00390625, 0.5, 12.5, 1024.0, neg->0)
  %ok0 = call i32 @lml_img_init(ptr %src, i32 4, i32 2, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %src, i32 0, i32 0, i32 0, float 0.0)
  call void @lml_img_set_channel(ptr %src, i32 0, i32 0, i32 1, float 0.0)
  call void @lml_img_set_channel(ptr %src, i32 0, i32 0, i32 2, float 0.0)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 0, i32 0, float 0.5)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 0, i32 1, float 0.25)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 0, i32 2, float 0.125)
  call void @lml_img_set_channel(ptr %src, i32 2, i32 0, i32 0, float 12.5)
  call void @lml_img_set_channel(ptr %src, i32 2, i32 0, i32 1, float 6.25)
  call void @lml_img_set_channel(ptr %src, i32 2, i32 0, i32 2, float 0.0)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 0, i32 0, float 1024.0)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 0, i32 1, float 512.0)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 0, i32 2, float 256.0)
  call void @lml_img_set_channel(ptr %src, i32 0, i32 1, i32 0, float -1.0)
  call void @lml_img_set_channel(ptr %src, i32 0, i32 1, i32 1, float 2.0)
  call void @lml_img_set_channel(ptr %src, i32 0, i32 1, i32 2, float 0.5)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 1, i32 0, float 0.00390625)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 1, i32 1, float 0.0078125)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 1, i32 2, float 0.015625)
  call void @lml_img_set_channel(ptr %src, i32 2, i32 1, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %src, i32 2, i32 1, i32 1, float 0.5)
  call void @lml_img_set_channel(ptr %src, i32 2, i32 1, i32 2, float 0.25)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 1, i32 0, float 0.25)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 1, i32 1, float 0.25)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 1, i32 2, float 0.25)

  store ptr null, ptr %out_buf, align 8
  store i64 0, ptr %out_len, align 8
  %eok = call i32 @lml_hdr_encode(ptr %src, ptr %out_buf, ptr %out_len)
  %beok = icmp ne i32 %eok, 0
  call void @t_check(i1 %beok)
  %hb = load ptr, ptr %out_buf, align 8
  %hl = load i64, ptr %out_len, align 8
  %dok = call i32 @lml_hdr_decode(ptr %hb, i64 %hl, ptr %dec)
  call void @lml_free(ptr %hb)
  %bdok = icmp ne i32 %dok, 0
  call void @t_check(i1 %bdok)

  %dw_p = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 0
  %dh_p = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 1
  %dc_p = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 2
  %df_p = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 3
  %dw = load i32, ptr %dw_p, align 4
  %dh = load i32, ptr %dh_p, align 4
  %dc = load i32, ptr %dc_p, align 4
  %df = load i32, ptr %df_p, align 4
  %hdr_dims = icmp eq i32 %dw, 4
  %hdr_dimh = icmp eq i32 %dh, 2
  %hdr_dimc = icmp eq i32 %dc, 3
  %hdr_dimf = icmp eq i32 %df, 2
  call void @t_check(i1 %hdr_dims)
  call void @t_check(i1 %hdr_dimh)
  call void @t_check(i1 %hdr_dimc)
  call void @t_check(i1 %hdr_dimf)

  %v00 = call float @lml_img_get_channel(ptr %dec, i32 0, i32 0, i32 0, i32 1)
  %v20 = call float @lml_img_get_channel(ptr %dec, i32 2, i32 0, i32 0, i32 1)
  %v30 = call float @lml_img_get_channel(ptr %dec, i32 3, i32 0, i32 0, i32 1)
  %v01r = call float @lml_img_get_channel(ptr %dec, i32 0, i32 1, i32 0, i32 1)
  %v01g = call float @lml_img_get_channel(ptr %dec, i32 0, i32 1, i32 1, i32 1)
  %v11b = call float @lml_img_get_channel(ptr %dec, i32 1, i32 1, i32 2, i32 1)
  %c_v00 = fcmp oeq float %v00, 0.0
  %c_v20 = call i1 @near_f(float %v20, float 12.5, float f0x3A83126F) ; 1e-3
  %c_v30 = call i1 @near_f(float %v30, float 1024.0, float 0.5)
  %c_v01r = fcmp oeq float %v01r, 0.0
  %c_v01g = call i1 @near_f(float %v01g, float 2.0, float f0x3A83126F)
  %c_v11b = call i1 @near_f(float %v11b, float 0.015625, float f0x3727C5AC)
  call void @t_check(i1 %c_v00)
  call void @t_check(i1 %c_v20)
  call void @t_check(i1 %c_v30)
  call void @t_check(i1 %c_v01r)
  call void @t_check(i1 %c_v01g)
  call void @t_check(i1 %c_v11b)

  ; 2. New-style RLE HDR decode (both runs >128 and literals <=128, Radiance spec width >= 8)
  %rok_rle = call i32 @lml_hdr_decode(ptr @g_rle_hdr, i64 97, ptr %rle_im)
  %brle = icmp ne i32 %rok_rle, 0
  call void @t_check(i1 %brle)
  %r00 = call float @lml_img_get_channel(ptr %rle_im, i32 0, i32 0, i32 0, i32 1)
  %g30 = call float @lml_img_get_channel(ptr %rle_im, i32 3, i32 0, i32 1, i32 1)
  %b30 = call float @lml_img_get_channel(ptr %rle_im, i32 3, i32 0, i32 2, i32 1)
  %r01 = call float @lml_img_get_channel(ptr %rle_im, i32 0, i32 1, i32 0, i32 1)
  %r11 = call float @lml_img_get_channel(ptr %rle_im, i32 1, i32 1, i32 0, i32 1)
  %r21 = call float @lml_img_get_channel(ptr %rle_im, i32 2, i32 1, i32 0, i32 1)
  %b31 = call float @lml_img_get_channel(ptr %rle_im, i32 3, i32 1, i32 2, i32 1)
  %cr00 = fcmp oeq float %r00, 1.0
  %cg30 = fcmp oeq float %g30, 0.5
  %cb30 = fcmp oeq float %b30, 0.25
  %cr01 = fcmp oeq float %r01, 0.0
  %cr11 = fcmp oeq float %r11, 2.0
  %cr21 = fcmp oeq float %r21, 4.0
  %cb31 = fcmp oeq float %b31, 0.5
  call void @t_check(i1 %cr00)
  call void @t_check(i1 %cg30)
  call void @t_check(i1 %cb30)
  call void @t_check(i1 %cr01)
  call void @t_check(i1 %cr11)
  call void @t_check(i1 %cr21)
  call void @t_check(i1 %cb31)
  call void @lml_img_free(ptr %rle_im)

  ; 3. Disk HDR write -> read -> convert (.hdr -> .exr -> .hdr and .hdr -> .pfm -> .hdr) -> diff == 0
  %whok = call i32 @imgtool_write_image_cs(ptr @p_tmp_hdr, ptr %src, i32 0)
  %bwh = icmp ne i32 %whok, 0
  call void @t_check(i1 %bwh)
  %rdok = call i32 @imgtool_read_image_meta(ptr @p_tmp_hdr, ptr %disk_im, ptr %meta)
  %brd = icmp ne i32 %rdok, 0
  call void @t_check(i1 %brd)
  %mcs_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %mcs = load i32, ptr %mcs_p, align 4
  %mcs_ok = icmp eq i32 %mcs, 0
  call void @t_check(i1 %mcs_ok)
  %mae_d = call float @imgtool_image_diff_metric(ptr %disk_im, ptr %dec, i32 0, ptr null, ptr %mx)
  %mae_d_ok = fcmp oeq float %mae_d, 0.0
  call void @t_check(i1 %mae_d_ok)

  ; imgtool convert hdr -> exr -> hdr2
  %a0 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 0
  %a1 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 1
  %a2 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 2
  %a3 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 3
  %a4 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 4
  %a5 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 5
  %a6 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 6
  %a7 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 7
  %a8 = getelementptr [9 x ptr], ptr %argv_cvt, i64 0, i64 8
  store ptr @s_arg_bin, ptr %a0, align 8
  store ptr @s_arg_cvt, ptr %a1, align 8
  store ptr @p_tmp_hdr, ptr %a2, align 8
  store ptr @s_arg_out, ptr %a3, align 8
  store ptr @p_tmp_exr, ptr %a4, align 8
  %rc_c1 = call i32 @imgtool_cmd_convert(i32 5, ptr %argv_cvt, i32 0)
  store ptr @p_tmp_exr, ptr %a2, align 8
  store ptr @p_tmp_hdr2, ptr %a4, align 8
  %rc_c2 = call i32 @imgtool_cmd_convert(i32 5, ptr %argv_cvt, i32 0)
  store ptr @p_tmp_hdr, ptr %a2, align 8
  store ptr @p_tmp_pfm, ptr %a4, align 8
  %rc_c3 = call i32 @imgtool_cmd_convert(i32 5, ptr %argv_cvt, i32 0)
  store ptr @p_tmp_pfm, ptr %a2, align 8
  store ptr @p_tmp_hdr3, ptr %a4, align 8
  %rc_c4 = call i32 @imgtool_cmd_convert(i32 5, ptr %argv_cvt, i32 0)
  %c_ok1 = icmp eq i32 %rc_c1, 0
  %c_ok2 = icmp eq i32 %rc_c2, 0
  %c_ok3 = icmp eq i32 %rc_c3, 0
  %c_ok4 = icmp eq i32 %rc_c4, 0
  call void @t_check(i1 %c_ok1)
  call void @t_check(i1 %c_ok2)
  call void @t_check(i1 %c_ok3)
  call void @t_check(i1 %c_ok4)

  %rc_r2 = call i32 @pbrt_image_read(ptr @p_tmp_hdr2, ptr %cvt_im)
  %br2 = icmp ne i32 %rc_r2, 0
  call void @t_check(i1 %br2)
  %mae2 = call float @imgtool_image_diff_metric(ptr %cvt_im, ptr %disk_im, i32 0, ptr null, ptr %mx)
  %m2_z = fcmp oeq float %mae2, 0.0
  call void @t_check(i1 %m2_z)
  call void @lml_img_free(ptr %cvt_im)

  %rc_r3 = call i32 @pbrt_image_read(ptr @p_tmp_hdr3, ptr %cvt_im)
  %br3 = icmp ne i32 %rc_r3, 0
  call void @t_check(i1 %br3)
  %mae3 = call float @imgtool_image_diff_metric(ptr %cvt_im, ptr %disk_im, i32 0, ptr null, ptr %mx)
  %m3_z = fcmp oeq float %mae3, 0.0
  call void @t_check(i1 %m3_z)
  call void @lml_img_free(ptr %cvt_im)

  ; 4. ACES2065-1 -> .hdr automatically converts colorspace to sRGB
  %wa_ok = call i32 @imgtool_write_image_cs(ptr @p_tmp_aces, ptr %src, i32 4)
  %bwa = icmp ne i32 %wa_ok, 0
  call void @t_check(i1 %bwa)
  %ra_ok = call i32 @pbrt_image_read(ptr @p_tmp_aces, ptr %aces_im)
  %bra = icmp ne i32 %ra_ok, 0
  call void @t_check(i1 %bra)
  ; ACES (0.5, 0.25, 0.125) -> sRGB has R significantly > 0.5
  %ac_r = call float @lml_img_get_channel(ptr %aces_im, i32 1, i32 0, i32 0, i32 1)
  %ac_gt = fcmp ogt float %ac_r, 0.75
  call void @t_check(i1 %ac_gt)
  call void @lml_img_free(ptr %aces_im)

  ; 5. Additional .hdr conversions (.hdr -> .png, .hdr -> .qoi) + imgtool info + imgtool diff (MAE & FLIP + --outfile .hdr)
  store ptr @s_arg_cvt, ptr %a1, align 8
  store ptr @p_tmp_hdr, ptr %a2, align 8
  store ptr @s_arg_out, ptr %a3, align 8
  store ptr @p_tmp_png, ptr %a4, align 8
  %rc_cp = call i32 @imgtool_cmd_convert(i32 5, ptr %argv_cvt, i32 0)
  store ptr @p_tmp_qoi, ptr %a4, align 8
  %rc_cq = call i32 @imgtool_cmd_convert(i32 5, ptr %argv_cvt, i32 0)
  %cp_ok = icmp eq i32 %rc_cp, 0
  %cq_ok = icmp eq i32 %rc_cq, 0
  call void @t_check(i1 %cp_ok)
  call void @t_check(i1 %cq_ok)

  ; imgtool info on .hdr
  store ptr @s_arg_info, ptr %a1, align 8
  store ptr @p_tmp_hdr, ptr %a2, align 8
  %rc_inf = call i32 @imgtool_cmd_info(i32 3, ptr %argv_cvt)
  %inf_ok = icmp eq i32 %rc_inf, 0
  call void @t_check(i1 %inf_ok)

  ; imgtool diff identical .hdr vs .hdr (MAE -> rc 0)
  store ptr @s_arg_diff, ptr %a1, align 8
  store ptr @p_tmp_hdr2, ptr %a2, align 8
  store ptr @s_arg_ref, ptr %a3, align 8
  store ptr @p_tmp_hdr, ptr %a4, align 8
  store ptr @s_arg_metric, ptr %a5, align 8
  store ptr @s_arg_mae, ptr %a6, align 8
  %rc_d0 = call i32 @imgtool_cmd_diff(i32 7, ptr %argv_cvt)
  %d0_ok = icmp eq i32 %rc_d0, 0
  call void @t_check(i1 %d0_ok)

  ; imgtool diff different .hdr (aces-converted vs original) with --outfile diff.hdr (MAE -> rc 1, readable .hdr)
  store ptr @p_tmp_aces, ptr %a2, align 8
  store ptr @s_arg_out, ptr %a7, align 8
  store ptr @p_tmp_hdr_d, ptr %a8, align 8
  %rc_d1 = call i32 @imgtool_cmd_diff(i32 9, ptr %argv_cvt)
  %d1_ok = icmp eq i32 %rc_d1, 1
  call void @t_check(i1 %d1_ok)
  %rd_dh = call i32 @pbrt_image_read(ptr @p_tmp_hdr_d, ptr %cvt_im)
  %bdh = icmp ne i32 %rd_dh, 0
  call void @t_check(i1 %bdh)
  call void @lml_img_free(ptr %cvt_im)

  ; imgtool diff FLIP on .hdr vs .hdr -> rc 1
  store ptr @s_arg_flip, ptr %a6, align 8
  %rc_df = call i32 @imgtool_cmd_diff(i32 7, ptr %argv_cvt)
  %df_ok = icmp eq i32 %rc_df, 1
  call void @t_check(i1 %df_ok)

  call void @lml_img_free(ptr %disk_im)
  call void @lml_img_free(ptr %dec)
  call void @lml_img_free(ptr %src)
  call void @test_unlink(ptr @p_tmp_hdr)
  call void @test_unlink(ptr @p_tmp_aces)
  call void @test_unlink(ptr @p_tmp_exr)
  call void @test_unlink(ptr @p_tmp_hdr2)
  call void @test_unlink(ptr @p_tmp_pfm)
  call void @test_unlink(ptr @p_tmp_hdr3)
  call void @test_unlink(ptr @p_tmp_png)
  call void @test_unlink(ptr @p_tmp_qoi)
  call void @test_unlink(ptr @p_tmp_hdr_d)
  call void @t_end()
  ret void
}

define internal void @t_more_cmds() nounwind {
entry:
  %full_im = alloca %struct.PbrtImage, align 8
  %tile0 = alloca %struct.PbrtImage, align 8
  %tile1 = alloca %struct.PbrtImage, align 8
  %asm_im = alloca %struct.PbrtImage, align 8
  %sp_a = alloca %struct.PbrtImage, align 8
  %sp_b = alloca %struct.PbrtImage, align 8
  %sp_out = alloca %struct.PbrtImage, align 8
  %sp_cr = alloca %struct.PbrtImage, align 8
  %m0 = alloca %struct.ImgMeta, align 8
  %m1 = alloca %struct.ImgMeta, align 8
  %mx = alloca float, align 4
  %av = alloca [16 x ptr], align 8
  %orig_cwd = alloca [512 x i8], align 1
  %csv_len = alloca i64, align 8
  call void @t_begin(ptr @n_t7)

  ; 1. ErfInv & SampleNormal parity + edge cases (0, +-0.5, 0.9999 hi-branch, +-1.0 finite)
  %e0 = call float @imgtool_erfinv(float 0.0)
  %ep5 = call float @imgtool_erfinv(float 0.5)
  %em5 = call float @imgtool_erfinv(float -0.5)
  %ehi = call float @imgtool_erfinv(float f0x3F7FF972) ; 0.9999f
  %e1 = call float @imgtool_erfinv(float 1.0)
  %em1 = call float @imgtool_erfinv(float -1.0)
  %neg_ep5 = fneg float %ep5
  %ok_e0 = fcmp oeq float %e0, 0.0
  %ok_ep5 = call i1 @near_f(float %ep5, float f0x3EF430FE, float f0x358637BD) ; 0.47693628 +- 1e-6
  %ok_sym = fcmp oeq float %em5, %neg_ep5
  %ok_ehi = call i1 @near_f(float %ehi, float f0x4030116E, float f0x38D1B717) ; 2.7510638 +- 1e-4
  %ok_e1_ord = fcmp ord float %e1, 0.0
  %ok_e1_fin = fcmp olt float %e1, f0x7F800000
  %ok_em1_ord = fcmp ord float %em1, 0.0
  call void @t_check(i1 %ok_e0)
  call void @t_check(i1 %ok_ep5)
  call void @t_check(i1 %ok_sym)
  call void @t_check(i1 %ok_ehi)
  call void @t_check(i1 %ok_e1_ord)
  call void @t_check(i1 %ok_e1_fin)
  call void @t_check(i1 %ok_em1_ord)

  %sn0 = call float @imgtool_sample_normal(float 0.5, float 2.5, float 0.5)
  %sn1 = call float @imgtool_sample_normal(float f0x3F57625F, float 0.0, float 1.0) ; u=0.84134475 -> 1.0
  %ok_sn0 = call i1 @near_f(float %sn0, float 2.5, float f0x358637BD)
  %ok_sn1 = call i1 @near_f(float %sn1, float 1.0, float f0x38D1B717)
  call void @t_check(i1 %ok_sn0)
  call void @t_check(i1 %ok_sn1)

  ; 2. assemble: 2 cropped 8x16 EXR tiles -> 16x16 exact reconstruction
  %ok_f = call i32 @lml_img_init(ptr %full_im, i32 16, i32 16, i32 3, i32 2, i32 0)
  %ok_t0 = call i32 @lml_img_init(ptr %tile0, i32 8, i32 16, i32 3, i32 2, i32 0)
  %ok_t1 = call i32 @lml_img_init(ptr %tile1, i32 8, i32 16, i32 3, i32 2, i32 0)
  br label %fy
fy:
  %y = phi i32 [ 0, %entry ], [ %y1, %fyn ]
  %yd = icmp sge i32 %y, 16
  br i1 %yd, label %wr_tiles, label %fx
fx:
  %x = phi i32 [ 0, %fy ], [ %x1, %fx_next ]
  %xd = icmp sge i32 %x, 16
  br i1 %xd, label %fyn, label %fx_body
fx_body:
  %xf = sitofp i32 %x to float
  %yf = sitofp i32 %y to float
  %vr = fdiv float %xf, 16.0
  %vg = fdiv float %yf, 16.0
  %vb = fadd float %vr, %vg
  call void @lml_img_set_channel(ptr %full_im, i32 %x, i32 %y, i32 0, float %vr)
  call void @lml_img_set_channel(ptr %full_im, i32 %x, i32 %y, i32 1, float %vg)
  call void @lml_img_set_channel(ptr %full_im, i32 %x, i32 %y, i32 2, float %vb)
  %in_l = icmp slt i32 %x, 8
  br i1 %in_l, label %st_t0, label %st_t1
st_t0:
  call void @lml_img_set_channel(ptr %tile0, i32 %x, i32 %y, i32 0, float %vr)
  call void @lml_img_set_channel(ptr %tile0, i32 %x, i32 %y, i32 1, float %vg)
  call void @lml_img_set_channel(ptr %tile0, i32 %x, i32 %y, i32 2, float %vb)
  br label %fx_next
st_t1:
  %xm8 = sub i32 %x, 8
  call void @lml_img_set_channel(ptr %tile1, i32 %xm8, i32 %y, i32 0, float %vr)
  call void @lml_img_set_channel(ptr %tile1, i32 %xm8, i32 %y, i32 1, float %vg)
  call void @lml_img_set_channel(ptr %tile1, i32 %xm8, i32 %y, i32 2, float %vb)
  br label %fx_next
fx_next:
  %x1 = add i32 %x, 1
  br label %fx
fyn:
  %y1 = add i32 %y, 1
  br label %fy

wr_tiles:
  store %struct.ImgMeta zeroinitializer, ptr %m0, align 4
  store %struct.ImgMeta zeroinitializer, ptr %m1, align 4
  %m0_hfr = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 1
  %m0_fw = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 2
  %m0_fh = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 3
  %m0_hpb = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 4
  %m0_x0 = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 5
  %m0_y0 = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 6
  %m0_x1 = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 7
  %m0_y1 = getelementptr %struct.ImgMeta, ptr %m0, i64 0, i32 8
  store i32 1, ptr %m0_hfr, align 4
  store i32 16, ptr %m0_fw, align 4
  store i32 16, ptr %m0_fh, align 4
  store i32 1, ptr %m0_hpb, align 4
  store i32 0, ptr %m0_x0, align 4
  store i32 0, ptr %m0_y0, align 4
  store i32 8, ptr %m0_x1, align 4
  store i32 16, ptr %m0_y1, align 4

  %m1_hfr = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 1
  %m1_fw = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 2
  %m1_fh = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 3
  %m1_hpb = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 4
  %m1_x0 = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 5
  %m1_y0 = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 6
  %m1_x1 = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 7
  %m1_y1 = getelementptr %struct.ImgMeta, ptr %m1, i64 0, i32 8
  store i32 1, ptr %m1_hfr, align 4
  store i32 16, ptr %m1_fw, align 4
  store i32 16, ptr %m1_fh, align 4
  store i32 1, ptr %m1_hpb, align 4
  store i32 8, ptr %m1_x0, align 4
  store i32 0, ptr %m1_y0, align 4
  store i32 16, ptr %m1_x1, align 4
  store i32 16, ptr %m1_y1, align 4

  %wt0 = call i32 @imgtool_write_image_exr_meta(ptr @p_tmp_t0, ptr %tile0, ptr %m0)
  %wt1 = call i32 @imgtool_write_image_exr_meta(ptr @p_tmp_t1, ptr %tile1, ptr %m1)
  %bwt = and i32 %wt0, %wt1
  %bwt_ok = icmp ne i32 %bwt, 0
  call void @t_check(i1 %bwt_ok)

  %v0 = getelementptr [16 x ptr], ptr %av, i64 0, i64 0
  %v1 = getelementptr [16 x ptr], ptr %av, i64 0, i64 1
  %v2 = getelementptr [16 x ptr], ptr %av, i64 0, i64 2
  %v3 = getelementptr [16 x ptr], ptr %av, i64 0, i64 3
  %v4 = getelementptr [16 x ptr], ptr %av, i64 0, i64 4
  %v5 = getelementptr [16 x ptr], ptr %av, i64 0, i64 5
  %v6 = getelementptr [16 x ptr], ptr %av, i64 0, i64 6
  %v7 = getelementptr [16 x ptr], ptr %av, i64 0, i64 7
  %v8 = getelementptr [16 x ptr], ptr %av, i64 0, i64 8
  %v9 = getelementptr [16 x ptr], ptr %av, i64 0, i64 9
  %v10 = getelementptr [16 x ptr], ptr %av, i64 0, i64 10
  %v11 = getelementptr [16 x ptr], ptr %av, i64 0, i64 11
  %v12 = getelementptr [16 x ptr], ptr %av, i64 0, i64 12
  %v13 = getelementptr [16 x ptr], ptr %av, i64 0, i64 13
  %v14 = getelementptr [16 x ptr], ptr %av, i64 0, i64 14
  store ptr @s_arg_bin, ptr %v0, align 8
  store ptr @s_arg_asm, ptr %v1, align 8
  store ptr @s_arg_out, ptr %v2, align 8
  store ptr @p_tmp_asm, ptr %v3, align 8
  store ptr @p_tmp_t0, ptr %v4, align 8
  store ptr @p_tmp_t1, ptr %v5, align 8
  %rc_asm = call i32 @imgtool_cmd_assemble(i32 6, ptr %av)
  %asm_ok = icmp eq i32 %rc_asm, 0
  call void @t_check(i1 %asm_ok)

  %rd_asm = call i32 @pbrt_image_read(ptr @p_tmp_asm, ptr %asm_im)
  %br_asm = icmp ne i32 %rd_asm, 0
  call void @t_check(i1 %br_asm)
  %asm_mae = call float @imgtool_image_diff_metric(ptr %asm_im, ptr %full_im, i32 0, ptr null, ptr %mx)
  %asm_z = fcmp oeq float %asm_mae, 0.0
  call void @t_check(i1 %asm_z)
  call void @lml_img_free(ptr %asm_im)

  ; assemble error paths: empty args, empty --outfile, & non-EXR input
  %rc_ae1 = call i32 @imgtool_cmd_assemble(i32 2, ptr %av)
  store ptr @s_arg_emp, ptr %v3, align 8
  %rc_ae_emp = call i32 @imgtool_cmd_assemble(i32 5, ptr %av)
  store ptr @p_tmp_asm, ptr %v3, align 8
  store ptr @p_tmp_hdr, ptr %v4, align 8
  %rc_ae2 = call i32 @imgtool_cmd_assemble(i32 5, ptr %av)
  %ae1_ok = icmp eq i32 %rc_ae1, 1
  %ae_emp_ok = icmp eq i32 %rc_ae_emp, 1
  %ae2_ok = icmp eq i32 %rc_ae2, 1
  call void @t_check(i1 %ae1_ok)
  call void @t_check(i1 %ae_emp_ok)
  call void @t_check(i1 %ae2_ok)

  ; 3. splitn: 2 32x32 images with --crop 4,4 --cropsize 8
  %ok_sa = call i32 @lml_img_init(ptr %sp_a, i32 32, i32 32, i32 3, i32 2, i32 0)
  %ok_sb = call i32 @lml_img_init(ptr %sp_b, i32 32, i32 32, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %sp_a, i32 5, i32 5, i32 0, float 0.75)
  call void @lml_img_set_channel(ptr %sp_b, i32 5, i32 5, i32 1, float 0.5)
  %wsa = call i32 @imgtool_write_image_cs(ptr @p_tmp_sp_a, ptr %sp_a, i32 1)
  %wsb = call i32 @imgtool_write_image_cs(ptr @p_tmp_sp_b, ptr %sp_b, i32 1)
  store ptr @s_arg_spn, ptr %v1, align 8
  store ptr @s_arg_crop, ptr %v2, align 8
  store ptr @s_arg_c44, ptr %v3, align 8
  store ptr @s_arg_csz, ptr %v4, align 8
  store ptr @s_arg_8, ptr %v5, align 8
  store ptr @s_arg_out, ptr %v6, align 8
  store ptr @p_tmp_sp_out, ptr %v7, align 8
  store ptr @p_tmp_sp_a, ptr %v8, align 8
  store ptr @p_tmp_sp_b, ptr %v9, align 8
  %rc_sp = call i32 @imgtool_cmd_splitn(i32 10, ptr %av)
  %sp_ok = icmp eq i32 %rc_sp, 0
  call void @t_check(i1 %sp_ok)

  %rd_spo = call i32 @pbrt_image_read(ptr @p_tmp_sp_out, ptr %sp_out)
  %rd_spc = call i32 @pbrt_image_read(ptr @p_tmp_sp_cr, ptr %sp_cr)
  %b_spo = icmp ne i32 %rd_spo, 0
  %b_spc = icmp ne i32 %rd_spc, 0
  call void @t_check(i1 %b_spo)
  call void @t_check(i1 %b_spc)
  ; crops image dimensions: x = (8+10)*2 + 6 = 42, y = (8+10)*1 = 18
  %cw_p = getelementptr %struct.PbrtImage, ptr %sp_cr, i64 0, i32 0
  %ch_p = getelementptr %struct.PbrtImage, ptr %sp_cr, i64 0, i32 1
  %cw = load i32, ptr %cw_p, align 4
  %ch = load i32, ptr %ch_p, align 4
  %cw_ok = icmp eq i32 %cw, 42
  %ch_ok = icmp eq i32 %ch, 18
  call void @t_check(i1 %cw_ok)
  call void @t_check(i1 %ch_ok)
  ; Verify pixel (5,5) from sp_a copied into crops image at (5 + (5-4), 5 + (5-4)) = (6, 6)
  %cr_r = call float @lml_img_get_channel(ptr %sp_cr, i32 6, i32 6, i32 0, i32 1)
  %cr_r_ok = call i1 @near_f(float %cr_r, float 0.75, float f0x3727C5AC)
  ; And pixel (5,5) from sp_b copied at (24 + 5 + 1, 6) = (30, 6)
  %cr_g = call float @lml_img_get_channel(ptr %sp_cr, i32 30, i32 6, i32 1, i32 1)
  %cr_g_ok = call i1 @near_f(float %cr_g, float 0.5, float f0x3727C5AC)
  call void @t_check(i1 %cr_r_ok)
  call void @t_check(i1 %cr_g_ok)
  call void @lml_img_free(ptr %sp_out)
  call void @lml_img_free(ptr %sp_cr)

  ; splitn error & edge paths: cropsize 0, empty --outfile, cropsize i32 overflow (3 crops * 715827883), & INT32_MAX crop coord (no wraparound)
  store ptr @s_arg_0, ptr %v5, align 8
  %rc_spe = call i32 @imgtool_cmd_splitn(i32 10, ptr %av)
  store ptr @s_arg_8, ptr %v5, align 8
  store ptr @s_arg_emp, ptr %v7, align 8
  %rc_spe_emp = call i32 @imgtool_cmd_splitn(i32 10, ptr %av)
  ; cropsize overflow attack: 3 crops with cropsize 715827883 on 3 images
  store ptr @p_tmp_sp_out, ptr %v7, align 8
  store ptr @s_arg_ovf_csz, ptr %v5, align 8
  store ptr @s_arg_crop, ptr %v10, align 8
  store ptr @s_arg_c44, ptr %v11, align 8
  store ptr @s_arg_crop, ptr %v12, align 8
  store ptr @s_arg_c44, ptr %v13, align 8
  store ptr @p_tmp_sp_a, ptr %v14, align 8
  %rc_sp_ovf = call i32 @imgtool_cmd_splitn(i32 15, ptr %av)
  ; extreme --crop 2147483640,0 --cropsize 8 -> must succeed cleanly without i32 wraparound
  store ptr @s_arg_max_cr, ptr %v3, align 8
  store ptr @s_arg_8, ptr %v5, align 8
  %rc_sp_max = call i32 @imgtool_cmd_splitn(i32 10, ptr %av)
  %spe_ok = icmp eq i32 %rc_spe, 1
  %spe_emp_ok = icmp eq i32 %rc_spe_emp, 1
  %sp_ovf_ok = icmp eq i32 %rc_sp_ovf, 1
  %sp_max_ok = icmp eq i32 %rc_sp_max, 0
  call void @t_check(i1 %spe_ok)
  call void @t_check(i1 %spe_emp_ok)
  call void @t_check(i1 %sp_ovf_ok)
  call void @t_check(i1 %sp_max_ok)

  ; 4. imgtool_fmt_f32_fixed6 exact glibc %f parity (tie-to-even, -0.0, 1e20, nan, -inf)
  %ft1 = call i1 @chk_fmt_f32(float 0.0078125, ptr @s_exp_tie1)
  %ft3 = call i1 @chk_fmt_f32(float 0.0234375, ptr @s_exp_tie3)
  %ft_nz = call i1 @chk_fmt_f32(float -0.0, ptr @s_exp_nz)
  %ft_e20 = call i1 @chk_fmt_f32(float f0x60AD78EC, ptr @s_exp_e20)
  %ft_nan = call i1 @chk_fmt_f32(float f0x7FC00000, ptr @s_exp_nan)
  %ft_ninf = call i1 @chk_fmt_f32(float f0xFF800000, ptr @s_exp_ninf)
  call void @t_check(i1 %ft1)
  call void @t_check(i1 %ft3)
  call void @t_check(i1 %ft_nz)
  call void @t_check(i1 %ft_e20)
  call void @t_check(i1 %ft_nan)
  call void @t_check(i1 %ft_ninf)

  ; 5. noisybit error paths + i32 overflow attack + success path (isolated in /tmp)
  store ptr @s_arg_nbt, ptr %v1, align 8
  store ptr @s_arg_pix, ptr %v2, align 8
  store ptr @s_arg_p10_1, ptr %v3, align 8
  store ptr @s_arg_w, ptr %v4, align 8
  store ptr @s_arg_3, ptr %v5, align 8
  store ptr @s_arg_n, ptr %v6, align 8
  store ptr @s_arg_20, ptr %v7, align 8
  store ptr @p_tmp_asm, ptr %v8, align 8
  ; y-out-of-bounds (1 - 3 < 0) on 16x16 image -> must return 1
  %rc_nb1 = call i32 @imgtool_cmd_noisybit(i32 9, ptr %av)
  ; under-constrained (3*5=15 < 9^2=81) -> must return 1
  store ptr @s_arg_p8_8, ptr %v3, align 8
  store ptr @s_arg_4, ptr %v5, align 8
  store ptr @s_arg_5, ptr %v7, align 8
  %rc_nb2 = call i32 @imgtool_cmd_noisybit(i32 9, ptr %av)
  ; negative width -> must return 1
  store ptr @s_arg_m1, ptr %v5, align 8
  %rc_nb3 = call i32 @imgtool_cmd_noisybit(i32 9, ptr %av)
  ; integer overflow attack (--pixel -2147483640,-2147483640 --width 2147483640 --n 1) -> must return 1
  store ptr @s_arg_ovf_px, ptr %v3, align 8
  store ptr @s_arg_ovf_w, ptr %v5, align 8
  store ptr @s_arg_1, ptr %v7, align 8
  %rc_nb_ovf = call i32 @imgtool_cmd_noisybit(i32 9, ptr %av)
  ; empty filename -> must return 1
  store ptr @s_arg_emp, ptr %v2, align 8
  %rc_nb_emp = call i32 @imgtool_cmd_noisybit(i32 3, ptr %av)
  ; unknown flag -> must return 1
  store ptr @s_arg_bad, ptr %v2, align 8
  %rc_nb4 = call i32 @imgtool_cmd_noisybit(i32 3, ptr %av)
  %nb1_ok = icmp eq i32 %rc_nb1, 1
  %nb2_ok = icmp eq i32 %rc_nb2, 1
  %nb3_ok = icmp eq i32 %rc_nb3, 1
  %nb_ovf_ok = icmp eq i32 %rc_nb_ovf, 1
  %nb_emp_ok = icmp eq i32 %rc_nb_emp, 1
  %nb4_ok = icmp eq i32 %rc_nb4, 1
  call void @t_check(i1 %nb1_ok)
  call void @t_check(i1 %nb2_ok)
  call void @t_check(i1 %nb3_ok)
  call void @t_check(i1 %nb_ovf_ok)
  call void @t_check(i1 %nb_emp_ok)
  call void @t_check(i1 %nb4_ok)

  ; noisybit success path in /tmp (--pixel 8,8 --width 0 --n 1 -> 3 lines in m.csv and b.csv)
  %cwd_ok = call i64 @test_getcwd(ptr %orig_cwd, i64 512)
  %ch1 = call i64 @test_chdir(ptr @p_tmp_dir)
  store ptr @s_arg_pix, ptr %v2, align 8
  store ptr @s_arg_p8_8, ptr %v3, align 8
  store ptr @s_arg_w, ptr %v4, align 8
  store ptr @s_arg_0, ptr %v5, align 8
  store ptr @s_arg_n, ptr %v6, align 8
  store ptr @s_arg_1, ptr %v7, align 8
  store ptr @p_tmp_asm_rel, ptr %v8, align 8
  %rc_nb_ok = call i32 @imgtool_cmd_noisybit(i32 9, ptr %av)
  %ch2 = call i64 @test_chdir(ptr %orig_cwd)
  %nb_s_ok = icmp eq i32 %rc_nb_ok, 0
  call void @t_check(i1 %nb_s_ok)
  %mbuf = call ptr @pbrt_read_entire_file(ptr @p_tmp_mcsv, ptr %csv_len)
  %mlen = load i64, ptr %csv_len, align 8
  %m_ok = icmp sgt i64 %mlen, 20
  call void @t_check(i1 %m_ok)
  %has_mb = icmp ne ptr %mbuf, null
  br i1 %has_mb, label %free_mb, label %rd_bcsv
free_mb:
  call void @lml_free(ptr %mbuf)
  br label %rd_bcsv
rd_bcsv:
  %bbuf = call ptr @pbrt_read_entire_file(ptr @p_tmp_bcsv, ptr %csv_len)
  %blen = load i64, ptr %csv_len, align 8
  %b_ok = icmp sgt i64 %blen, 20
  call void @t_check(i1 %b_ok)
  %has_bb = icmp ne ptr %bbuf, null
  br i1 %has_bb, label %free_bb, label %done_nb
free_bb:
  call void @lml_free(ptr %bbuf)
  br label %done_nb
done_nb:
  call void @test_unlink(ptr @p_tmp_mcsv)
  call void @test_unlink(ptr @p_tmp_bcsv)

  call void @lml_img_free(ptr %full_im)
  call void @lml_img_free(ptr %tile0)
  call void @lml_img_free(ptr %tile1)
  call void @lml_img_free(ptr %sp_a)
  call void @lml_img_free(ptr %sp_b)
  call void @test_unlink(ptr @p_tmp_t0)
  call void @test_unlink(ptr @p_tmp_t1)
  call void @test_unlink(ptr @p_tmp_asm)
  call void @test_unlink(ptr @p_tmp_sp_a)
  call void @test_unlink(ptr @p_tmp_sp_b)
  call void @test_unlink(ptr @p_tmp_sp_out)
  call void @test_unlink(ptr @p_tmp_sp_cr)
  call void @t_end()
  ret void
}

define internal void @t_d4_regressions() nounwind {
entry:
  %im64 = alloca %struct.PbrtImage, align 8
  %im64b = alloca %struct.PbrtImage, align 8
  %im3 = alloca %struct.PbrtImage, align 8
  %tmp_im = alloca %struct.PbrtImage, align 8
  %ch_avgs = alloca [64 x float], align 4
  %mx = alloca float, align 4
  %av = alloca [10 x ptr], align 8
  %meta = alloca %struct.ImgMeta, align 8
  %meta2 = alloca %struct.ImgMeta, align 8
  %tmp_cs = alloca %struct.RGBColorSpace, align 8
  %id_m = alloca %struct.SquareMatrix3, align 4
  %st = alloca %struct.ArHosekSkyModelState, align 8
  call void @t_begin(ptr @n_t8)

  %v0 = getelementptr [10 x ptr], ptr %av, i64 0, i64 0
  %v1 = getelementptr [10 x ptr], ptr %av, i64 0, i64 1
  %v2 = getelementptr [10 x ptr], ptr %av, i64 0, i64 2
  %v3 = getelementptr [10 x ptr], ptr %av, i64 0, i64 3
  %v4 = getelementptr [10 x ptr], ptr %av, i64 0, i64 4
  %v5 = getelementptr [10 x ptr], ptr %av, i64 0, i64 5
  %v6 = getelementptr [10 x ptr], ptr %av, i64 0, i64 6
  store ptr @s_arg_bin, ptr %v0, align 8

  ; 1. D4-C1: 64-channel EXR average, diff, makeequiarea, despike, error (no stack overflow)
  %ok64 = call i32 @lml_img_init(ptr %im64, i32 4, i32 2, i32 64, i32 2, i32 0)
  %ok64b = call i32 @lml_img_init(ptr %im64b, i32 4, i32 2, i32 64, i32 2, i32 0)
  %b64_i = and i32 %ok64, %ok64b
  %b64_ok = icmp ne i32 %b64_i, 0
  call void @t_check(i1 %b64_ok)
  br i1 %b64_ok, label %fill64_y, label %test_skymodel

fill64_y:
  %y64 = phi i32 [ 0, %entry ], [ %y64_1, %fill64_yn ]
  %y64_d = icmp sge i32 %y64, 2
  br i1 %y64_d, label %run64, label %fill64_x
fill64_x:
  %x64 = phi i32 [ 0, %fill64_y ], [ %x64_1, %fill64_xn ]
  %x64_d = icmp sge i32 %x64, 4
  br i1 %x64_d, label %fill64_yn, label %fill64_c
fill64_c:
  %c64 = phi i32 [ 0, %fill64_x ], [ %c64_1, %fill64_c ]
  %cf = sitofp i32 %c64 to float
  %cv = call float @llvm.fmuladd.f32(float %cf, float 0.015625, float 0.25)
  call void @lml_img_set_channel(ptr %im64, i32 %x64, i32 %y64, i32 %c64, float %cv)
  call void @lml_img_set_channel(ptr %im64b, i32 %x64, i32 %y64, i32 %c64, float %cv)
  %c64_1 = add i32 %c64, 1
  %c64_m = icmp slt i32 %c64_1, 64
  br i1 %c64_m, label %fill64_c, label %fill64_xn
fill64_xn:
  %x64_1 = add i32 %x64, 1
  br label %fill64_x
fill64_yn:
  %y64_1 = add i32 %y64, 1
  br label %fill64_y

run64:
  ; Direct 64-channel imgtool_image_average & imgtool_image_diff_metric
  %avg64 = call float @imgtool_image_average(ptr %im64, ptr %ch_avgs)
  %c63p = getelementptr [64 x float], ptr %ch_avgs, i64 0, i64 63
  %c63v = load float, ptr %c63p, align 4
  ; ch 63 value = 63 * 0.015625 + 0.25 = 1.234375
  %c63_ok = call i1 @near_f(float %c63v, float 1.234375, float f0x3727C5AC)
  call void @t_check(i1 %c63_ok)
  ; Perturb channel 63 on pixel (0,0) in im64b by +1.0 -> MAE on ch 63 = 1/8 = 0.125
  call void @lml_img_set_channel(ptr %im64b, i32 0, i32 0, i32 63, float 2.234375)
  %d64 = call float @imgtool_image_diff_metric(ptr %im64b, ptr %im64, i32 0, ptr null, ptr %mx)
  %mx64 = load float, ptr %mx, align 4
  %mx64_ok = call i1 @near_f(float %mx64, float 0.125, float f0x3727C5AC)
  call void @t_check(i1 %mx64_ok)

  ; Put a spike (100.0) in all 64 channels at pixel (1,1) for despike test, write 64ch EXR
  br label %sp64_c
sp64_c:
  %sc = phi i32 [ 0, %run64 ], [ %sc1, %sp64_c ]
  call void @lml_img_set_channel(ptr %im64, i32 1, i32 1, i32 %sc, float 100.0)
  %sc1 = add i32 %sc, 1
  %scm = icmp slt i32 %sc1, 64
  br i1 %scm, label %sp64_c, label %wr64

wr64:
  %w64_ok = call i32 @imgtool_write_image_cs(ptr @p_tmp_64ch, ptr %im64, i32 0)
  %bw64 = icmp ne i32 %w64_ok, 0
  call void @t_check(i1 %bw64)

  ; makeequiarea on 64-channel EXR
  store ptr @s_arg_eq, ptr %v1, align 8
  store ptr @s_arg_res, ptr %v2, align 8
  store ptr @s_arg_4, ptr %v3, align 8
  store ptr @s_arg_out, ptr %v4, align 8
  store ptr @p_tmp_64eq, ptr %v5, align 8
  store ptr @p_tmp_64ch, ptr %v6, align 8
  %rc_eq64 = call i32 @imgtool_cmd_makeequiarea(i32 7, ptr %av)
  %eq64_ok = icmp eq i32 %rc_eq64, 0
  call void @t_check(i1 %eq64_ok)

  ; convert --despike 10 on 64-channel EXR -> spike at (1,1) ch 63 must drop from 100.0 to 1.234375
  store ptr @s_arg_cvt, ptr %v1, align 8
  store ptr @s_arg_desp, ptr %v2, align 8
  store ptr @s_arg_10, ptr %v3, align 8
  store ptr @s_arg_out, ptr %v4, align 8
  store ptr @p_tmp_64ds, ptr %v5, align 8
  store ptr @p_tmp_64ch, ptr %v6, align 8
  %rc_ds64 = call i32 @imgtool_cmd_convert(i32 7, ptr %av, i32 0)
  %ds64_ok = icmp eq i32 %rc_ds64, 0
  call void @t_check(i1 %ds64_ok)
  %rd_ds64 = call i32 @pbrt_image_read(ptr @p_tmp_64ds, ptr %tmp_im)
  %br_ds64 = icmp ne i32 %rd_ds64, 0
  call void @t_check(i1 %br_ds64)
  br i1 %br_ds64, label %chk_ds64, label %run64_avg
chk_ds64:
  %ds_v63 = call float @lml_img_get_channel(ptr %tmp_im, i32 1, i32 1, i32 63, i32 1)
  %ds_v63_ok = call i1 @near_f(float %ds_v63, float 1.234375, float f0x3727C5AC)
  call void @t_check(i1 %ds_v63_ok)
  call void @lml_img_free(ptr %tmp_im)
  br label %run64_avg

run64_avg:
  ; average on 64-channel EXR
  store ptr @s_arg_avg, ptr %v1, align 8
  store ptr @s_arg_out, ptr %v2, align 8
  store ptr @p_tmp_64avg, ptr %v3, align 8
  store ptr @p_tmp_64ch, ptr %v4, align 8
  store ptr @p_tmp_64ch, ptr %v5, align 8
  %rc_avg64 = call i32 @imgtool_cmd_average(i32 6, ptr %av)
  %avg64_ok = icmp eq i32 %rc_avg64, 0
  call void @t_check(i1 %avg64_ok)

  ; error on 64-channel EXR (exercises imgtool_image_diff_metric through CLI on 64ch)
  store ptr @s_arg_err, ptr %v1, align 8
  store ptr @s_arg_ref, ptr %v2, align 8
  store ptr @p_tmp_64ch, ptr %v3, align 8
  store ptr @s_arg_metric, ptr %v4, align 8
  store ptr @s_arg_mae, ptr %v5, align 8
  store ptr @p_tmp_64ch, ptr %v6, align 8
  %rc_err64 = call i32 @imgtool_cmd_error(i32 7, ptr %av)
  %err64_ok = icmp eq i32 %rc_err64, 0
  call void @t_check(i1 %err64_ok)

  call void @lml_img_free(ptr %im64)
  call void @lml_img_free(ptr %im64b)
  call void @test_unlink(ptr @p_tmp_64ch)
  call void @test_unlink(ptr @p_tmp_64eq)
  call void @test_unlink(ptr @p_tmp_64ds)
  call void @test_unlink(ptr @p_tmp_64avg)
  br label %test_skymodel

test_skymodel:
  ; 2. D4-C4: makesky --turbidity nan -> must exit 1; hosek_init with NaN turbidity must stay safe
  store ptr @s_arg_sky, ptr %v1, align 8
  store ptr @s_arg_turb, ptr %v2, align 8
  store ptr @s_arg_nan, ptr %v3, align 8
  store ptr @s_arg_out, ptr %v4, align 8
  store ptr @p_tmp_sky, ptr %v5, align 8
  %rc_skynan = call i32 @imgtool_cmd_makesky(i32 6, ptr %av)
  %skynan_ok = icmp eq i32 %rc_skynan, 1
  call void @t_check(i1 %skynan_ok)
  call void @imgtool_hosek_init(ptr %st, double f0x7FF8000000000000, double f0x7FF8000000000000, double f0x7FF8000000000000)
  %hr_nan = call double @imgtool_hosek_solar_radiance(ptr %st, double 0.5, double 1.0, double 550.0)
  %hr_ord = fcmp ord double %hr_nan, 0.0
  call void @t_check(i1 %hr_ord)

  ; Create a small 4x4 3-channel EXR for whitebalance / makeemitters / repeatpix / custom chroma tests
  %ok3 = call i32 @lml_img_init(ptr %im3, i32 4, i32 4, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %im3, i32 0, i32 0, i32 0, float 0.5)
  call void @lml_img_set_channel(ptr %im3, i32 0, i32 0, i32 1, float 0.25)
  call void @lml_img_set_channel(ptr %im3, i32 0, i32 0, i32 2, float 0.125)
  %w3_ok = call i32 @imgtool_write_image_cs(ptr @p_tmp_3ch, ptr %im3, i32 1)
  %bw3 = icmp ne i32 %w3_ok, 0
  call void @t_check(i1 %bw3)

  ; 3. D4-M5: whitebalance --temperature inf & nan -> must exit 1
  store ptr @s_arg_wb, ptr %v1, align 8
  store ptr @s_arg_temp, ptr %v2, align 8
  store ptr @s_arg_inf, ptr %v3, align 8
  store ptr @s_arg_out, ptr %v4, align 8
  store ptr @p_tmp_wb, ptr %v5, align 8
  store ptr @p_tmp_3ch, ptr %v6, align 8
  %rc_wbinf = call i32 @imgtool_cmd_whitebalance(i32 7, ptr %av)
  store ptr @s_arg_nan, ptr %v3, align 8
  %rc_wbnan = call i32 @imgtool_cmd_whitebalance(i32 7, ptr %av)
  %wbi_ok = icmp eq i32 %rc_wbinf, 1
  %wbn_ok = icmp eq i32 %rc_wbnan, 1
  call void @t_check(i1 %wbi_ok)
  call void @t_check(i1 %wbn_ok)

  ; 4. D4-H5: makeemitters --downsample 65536 -> must complete cleanly (rc 0) without hang/Inf
  store ptr @s_arg_me, ptr %v1, align 8
  store ptr @s_arg_ds, ptr %v2, align 8
  store ptr @s_arg_65536, ptr %v3, align 8
  store ptr @p_tmp_3ch, ptr %v4, align 8
  %rc_me65 = call i32 @imgtool_cmd_makeemitters(i32 5, ptr %av)
  %me65_ok = icmp eq i32 %rc_me65, 0
  call void @t_check(i1 %me65_ok)

  ; 5. D4-H6: convert --repeatpix 1073741825 -> must fail cleanly (rc 1) without i32 overflow
  store ptr @s_arg_cvt, ptr %v1, align 8
  store ptr @s_arg_rep, ptr %v2, align 8
  store ptr @s_arg_bigrep, ptr %v3, align 8
  store ptr @s_arg_out, ptr %v4, align 8
  store ptr @p_tmp_rep, ptr %v5, align 8
  store ptr @p_tmp_3ch, ptr %v6, align 8
  %rc_rep = call i32 @imgtool_cmd_convert(i32 7, ptr %av, i32 0)
  %rep_ok = icmp eq i32 %rc_rep, 1
  call void @t_check(i1 %rep_ok)

  ; D4-M9 & D4-M11: cat --csv with 0 files -> rc 1; convert --outfile= -> rc 1
  store ptr @s_arg_cat, ptr %v1, align 8
  store ptr @s_arg_csv, ptr %v2, align 8
  %rc_cat0 = call i32 @imgtool_cmd_cat(i32 3, ptr %av)
  %cat0_ok = icmp eq i32 %rc_cat0, 1
  call void @t_check(i1 %cat0_ok)
  store ptr @s_arg_cvt, ptr %v1, align 8
  store ptr @s_arg_out_eq, ptr %v2, align 8
  store ptr @p_tmp_3ch, ptr %v3, align 8
  %rc_outeq = call i32 @imgtool_cmd_convert(i32 4, ptr %av, i32 0)
  %outeq_ok = icmp eq i32 %rc_outeq, 1
  call void @t_check(i1 %outeq_ok)

  ; 6. D4-M4 & D4-M3: chroma_close b==0.0 (no div-by-zero) + custom EXR chromaticities cs_id==5
  %cc_z0 = call i1 @imgtool_chroma_close(float 0.0, float 0.0)
  %cc_z1 = call i1 @imgtool_chroma_close(float f0x3727C5AC, float 0.0) ; 1e-5 vs 0.0 -> true
  %cc_z2 = call i1 @imgtool_chroma_close(float 0.0625, float 0.0) ; 0.0625 vs 0.0 -> false
  %cc_z2_f = xor i1 %cc_z2, true
  call void @t_check(i1 %cc_z0)
  call void @t_check(i1 %cc_z1)
  call void @t_check(i1 %cc_z2_f)

  ; Custom chromaticities (Wide-gamut AdobeRGB-like: r=(0.64,0.33), g=(0.21,0.71), b=(0.15,0.06), w=(0.3127,0.3290))
  store %struct.ImgMeta zeroinitializer, ptr %meta, align 4
  %m_cs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  store i32 5, ptr %m_cs, align 4
  %mc0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 0
  %mc1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 1
  %mc2 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 2
  %mc3 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 3
  %mc4 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 4
  %mc5 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 5
  %mc6 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 6
  %mc7 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 7
  store float f0x3F23D70A, ptr %mc0, align 4 ; 0.64
  store float f0x3EA8F5C3, ptr %mc1, align 4 ; 0.33
  store float f0x3E570A3D, ptr %mc2, align 4 ; 0.21
  store float f0x3F35C28F, ptr %mc3, align 4 ; 0.71
  store float f0x3E19999A, ptr %mc4, align 4 ; 0.15
  store float f0x3D75C28F, ptr %mc5, align 4 ; 0.06
  store float f0x3EA01A37, ptr %mc6, align 4 ; 0.3127
  store float f0x3EA872B0, ptr %mc7, align 4 ; 0.3290
  %c5_cs = call ptr @imgtool_meta_to_colorspace(ptr %meta, ptr %tmp_cs)
  %c5_is_tmp = icmp eq ptr %c5_cs, %tmp_cs
  call void @t_check(i1 %c5_is_tmp)
  %xfr5 = getelementptr %struct.RGBColorSpace, ptr %c5_cs, i64 0, i32 4
  %rfx5 = getelementptr %struct.RGBColorSpace, ptr %c5_cs, i64 0, i32 5
  call void @pbrt_mat3_mul(ptr %rfx5, ptr %xfr5, ptr %id_m)
  %id0 = load float, ptr %id_m, align 4
  %id1p = getelementptr float, ptr %id_m, i64 1
  %id1 = load float, ptr %id1p, align 4
  %id0_ok = call i1 @near_f(float %id0, float 1.0, float f0x38D1B717)
  %id1_ok = call i1 @near_f(float %id1, float 0.0, float f0x38D1B717)
  call void @t_check(i1 %id0_ok)
  call void @t_check(i1 %id1_ok)
  %wc5 = call i32 @imgtool_write_image_exr_meta(ptr @p_tmp_c5, ptr %im3, ptr %meta)
  %bwc5 = icmp ne i32 %wc5, 0
  call void @t_check(i1 %bwc5)
  call void @imgtool_peek_metadata(ptr @p_tmp_c5, ptr %meta2)
  %m2_cs_p = getelementptr %struct.ImgMeta, ptr %meta2, i64 0, i32 0
  %m2_cs = load i32, ptr %m2_cs_p, align 4
  %m2_is5 = icmp eq i32 %m2_cs, 5
  call void @t_check(i1 %m2_is5)

  ; 7. D4-H12: 0-byte trailing EXR attribute metadata must not over-read heap
  %wz_ok = call i32 @pbrt_write_entire_file(ptr @p_tmp_zattr, ptr @g_zattr_exr, i64 16)
  %bwz = icmp ne i32 %wz_ok, 0
  call void @t_check(i1 %bwz)
  call void @imgtool_peek_metadata(ptr @p_tmp_zattr, ptr %meta2)

  call void @lml_img_free(ptr %im3)
  call void @test_unlink(ptr @p_tmp_3ch)
  call void @test_unlink(ptr @p_tmp_sky)
  call void @test_unlink(ptr @p_tmp_wb)
  call void @test_unlink(ptr @p_tmp_rep)
  call void @test_unlink(ptr @p_tmp_c5)
  call void @test_unlink(ptr @p_tmp_zattr)
  call void @t_end()
  ret void
}

define internal void @t_iss54_regressions() nounwind {
entry:
  %im = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %av = alloca [10 x ptr], align 8
  call void @t_begin(ptr @n_t9)

  %v0 = getelementptr [10 x ptr], ptr %av, i64 0, i64 0
  %v1 = getelementptr [10 x ptr], ptr %av, i64 0, i64 1
  %v2 = getelementptr [10 x ptr], ptr %av, i64 0, i64 2
  %v3 = getelementptr [10 x ptr], ptr %av, i64 0, i64 3
  %v4 = getelementptr [10 x ptr], ptr %av, i64 0, i64 4
  %v5 = getelementptr [10 x ptr], ptr %av, i64 0, i64 5
  %v6 = getelementptr [10 x ptr], ptr %av, i64 0, i64 6
  %v7 = getelementptr [10 x ptr], ptr %av, i64 0, i64 7
  %v8 = getelementptr [10 x ptr], ptr %av, i64 0, i64 8
  store ptr @s_arg_bin, ptr %v0, align 8

  ; 1. convert --crop 3,15,2,8 --flipy on 20x12 image -> pixelBounds [3,4)-(15,10)
  %ok20 = call i32 @lml_img_init(ptr %im, i32 20, i32 12, i32 3, i32 2, i32 0)
  %w20 = call i32 @imgtool_write_image_cs(ptr @p_tmp_i54_src, ptr %im, i32 0)
  call void @lml_img_free(ptr %im)
  %bw20 = icmp ne i32 %w20, 0
  call void @t_check(i1 %bw20)
  store ptr @s_arg_cvt, ptr %v1, align 8
  store ptr @s_arg_crop, ptr %v2, align 8
  store ptr @s_arg_c315, ptr %v3, align 8
  store ptr @s_arg_flipy, ptr %v4, align 8
  store ptr @s_arg_out, ptr %v5, align 8
  store ptr @p_tmp_fcrop, ptr %v6, align 8
  store ptr @p_tmp_i54_src, ptr %v7, align 8
  %rc_fc = call i32 @imgtool_cmd_convert(i32 8, ptr %av, i32 0)
  %fc_ok = icmp eq i32 %rc_fc, 0
  call void @t_check(i1 %fc_ok)
  call void @imgtool_peek_metadata(ptr @p_tmp_fcrop, ptr %meta)
  %hpb_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %px0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %py0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %px1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %py1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %hpb = load i32, ptr %hpb_p, align 4
  %px0 = load i32, ptr %px0_p, align 4
  %py0 = load i32, ptr %py0_p, align 4
  %px1 = load i32, ptr %px1_p, align 4
  %py1 = load i32, ptr %py1_p, align 4
  %b_hpb = icmp ne i32 %hpb, 0
  %b_x0 = icmp eq i32 %px0, 3
  %b_y0 = icmp eq i32 %py0, 4
  %b_x1 = icmp eq i32 %px1, 15
  %b_y1 = icmp eq i32 %py1, 10
  call void @t_check(i1 %b_hpb)
  call void @t_check(i1 %b_x0)
  call void @t_check(i1 %b_y0)
  call void @t_check(i1 %b_x1)
  call void @t_check(i1 %b_y1)

  ; 2. makeemitters: reject <= 0, accept partial 5x4 tile with --downsample 3
  %ok54 = call i32 @lml_img_init(ptr %im, i32 5, i32 4, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %im, i32 0, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %im, i32 0, i32 0, i32 1, float 2.0)
  call void @lml_img_set_channel(ptr %im, i32 0, i32 0, i32 2, float 3.0)
  %w54 = call i32 @imgtool_write_image_cs(ptr @p_tmp_me54, ptr %im, i32 0)
  call void @lml_img_free(ptr %im)
  %bw54 = icmp ne i32 %w54, 0
  call void @t_check(i1 %bw54)
  store ptr @s_arg_me, ptr %v1, align 8
  store ptr @s_arg_ds, ptr %v2, align 8
  store ptr @s_arg_0, ptr %v3, align 8
  store ptr @p_tmp_me54, ptr %v4, align 8
  %rc_me0 = call i32 @imgtool_cmd_makeemitters(i32 5, ptr %av)
  %me0_ok = icmp eq i32 %rc_me0, 1
  call void @t_check(i1 %me0_ok)
  store ptr @s_arg_3, ptr %v3, align 8
  %rc_me3 = call i32 @imgtool_cmd_makeemitters(i32 5, ptr %av)
  %me3_ok = icmp eq i32 %rc_me3, 0
  call void @t_check(i1 %me3_ok)

  ; 3. error N=1 and N=2 succeed cleanly
  %oke0 = call i32 @lml_img_init(ptr %im, i32 2, i32 2, i32 3, i32 2, i32 0)
  %wer0 = call i32 @imgtool_write_image_cs(ptr @p_tmp_erref, ptr %im, i32 0)
  call void @lml_img_set_channel(ptr %im, i32 0, i32 0, i32 0, float 3.0)
  %wer1 = call i32 @imgtool_write_image_cs(ptr @p_tmp_er1, ptr %im, i32 0)
  call void @lml_img_free(ptr %im)
  %bwer0 = icmp ne i32 %wer0, 0
  %bwer1 = icmp ne i32 %wer1, 0
  call void @t_check(i1 %bwer0)
  call void @t_check(i1 %bwer1)
  store ptr @s_arg_err, ptr %v1, align 8
  store ptr @s_arg_ref, ptr %v2, align 8
  store ptr @p_tmp_erref, ptr %v3, align 8
  store ptr @s_arg_metric, ptr %v4, align 8
  store ptr @s_arg_mse, ptr %v5, align 8
  store ptr @p_tmp_er1, ptr %v6, align 8
  %rc_e1 = call i32 @imgtool_cmd_error(i32 7, ptr %av)
  store ptr @p_tmp_er1, ptr %v7, align 8
  %rc_e2 = call i32 @imgtool_cmd_error(i32 8, ptr %av)
  %e1_ok = icmp eq i32 %rc_e1, 0
  %e2_ok = icmp eq i32 %rc_e2, 0
  call void @t_check(i1 %e1_ok)
  call void @t_check(i1 %e2_ok)

  call void @test_unlink(ptr @p_tmp_i54_src)
  call void @test_unlink(ptr @p_tmp_fcrop)
  call void @test_unlink(ptr @p_tmp_me54)
  call void @test_unlink(ptr @p_tmp_erref)
  call void @test_unlink(ptr @p_tmp_er1)
  call void @t_end()
  ret void
}

@n_transforms = private unnamed_addr constant [30 x i8] c"imgtool/exr_camera_transforms\00", align 1
@p_transforms = private unnamed_addr constant [28 x i8] c"pbrt_imgtool_transforms.exr\00", align 1

; Compare the m44f bit patterns, including signed zero. Reading an image
; without a matrix must clear the previous file's value in reused storage.
define internal void @check_transforms(ptr %dst, ptr %src, i32 %flags) nounwind {
entry:
  %fp = getelementptr %struct.ImgMeta, ptr %dst, i64 0, i32 16
  %mask = load i32, ptr %fp, align 4
  %present = icmp eq i32 %mask, %flags
  call void @t_check(i1 %present)
  %a = and i32 %flags, 1
  %b = and i32 %flags, 2
  %camera = icmp ne i32 %a, 0
  %ndc = icmp ne i32 %b, 0
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %src0 = getelementptr %struct.ImgMeta, ptr %src, i64 0, i32 17, i64 %i
  %src1 = getelementptr %struct.ImgMeta, ptr %src, i64 0, i32 18, i64 %i
  %dst0 = getelementptr %struct.ImgMeta, ptr %dst, i64 0, i32 17, i64 %i
  %dst1 = getelementptr %struct.ImgMeta, ptr %dst, i64 0, i32 18, i64 %i
  %x = load i32, ptr %src0, align 4
  %y = load i32, ptr %src1, align 4
  %p = load i32, ptr %dst0, align 4
  %q = load i32, ptr %dst1, align 4
  %u = select i1 %camera, i32 %x, i32 0
  %v = select i1 %ndc, i32 %y, i32 0
  %ok0 = icmp eq i32 %p, %u
  %ok1 = icmp eq i32 %q, %v
  call void @t_check(i1 %ok0)
  call void @t_check(i1 %ok1)
  %next = add nuw i64 %i, 1
  %done = icmp eq i64 %next, 16
  br i1 %done, label %exit, label %loop
exit:
  ret void
}

define internal void @t_camera_transforms() nounwind {
entry:
  %image = alloca %struct.PbrtImage, align 8
  %loaded = alloca %struct.PbrtImage, align 8
  %src = alloca %struct.ImgMeta, align 8
  %dst = alloca %struct.ImgMeta, align 8
  call void @t_begin(ptr @n_transforms)
  store %struct.ImgMeta zeroinitializer, ptr %src, align 8
  %fp = getelementptr %struct.ImgMeta, ptr %src, i64 0, i32 16
  %one = getelementptr %struct.ImgMeta, ptr null, i64 1
  %size = ptrtoint ptr %one to i64
  %allocated = call i32 @lml_img_init(ptr %image, i32 2, i32 1, i32 3, i32 2, i32 0)
  %ok = icmp ne i32 %allocated, 0
  call void @t_check(i1 %ok)
  br i1 %ok, label %init, label %finish
init:
  %i = phi i64 [ 0, %entry ], [ %next, %init ]
  %v = uitofp i64 %i to float
  %view = fmul float %v, -0.25
  %projection = fadd float %v, 3.125
  %camera = getelementptr %struct.ImgMeta, ptr %src, i64 0, i32 17, i64 %i
  %ndc = getelementptr %struct.ImgMeta, ptr %src, i64 0, i32 18, i64 %i
  store float %view, ptr %camera, align 4
  store float %projection, ptr %ndc, align 4
  %next = add nuw i64 %i, 1
  %ready = icmp eq i64 %next, 16
  br i1 %ready, label %write, label %init
write:
  %flags = phi i32 [ 3, %init ], [ %previous, %peek ]
  store i32 %flags, ptr %fp, align 4
  %saved = call i32 @imgtool_write_image_exr_meta(ptr @p_transforms, ptr %image, ptr %src)
  %written = icmp ne i32 %saved, 0
  call void @t_check(i1 %written)
  call void @llvm.memset.p0.i8.i64(ptr %dst, i8 -1, i64 %size, i1 false)
  %read = call i32 @imgtool_read_image_meta(ptr @p_transforms, ptr %loaded, ptr %dst)
  %valid = icmp ne i32 %read, 0
  call void @t_check(i1 %valid)
  br i1 %valid, label %check, label %peek
check:
  call void @check_transforms(ptr %dst, ptr %src, i32 %flags)
  call void @lml_img_free(ptr %loaded)
  br label %peek
peek:
  call void @llvm.memset.p0.i8.i64(ptr %dst, i8 -1, i64 %size, i1 false)
  call void @imgtool_peek_metadata(ptr @p_transforms, ptr %dst)
  call void @check_transforms(ptr %dst, ptr %src, i32 %flags)
  %previous = sub i32 %flags, 1
  %done = icmp eq i32 %flags, 0
  br i1 %done, label %cleanup, label %write
cleanup:
  call void @lml_img_free(ptr %image)
  call void @test_unlink(ptr @p_transforms)
  br label %finish
finish:
  call void @t_end()
  ret void
}

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %mk = call i32 @lml_fs_mkdir_p(ptr @p_tmp_dir, i32 493)
  call void @pbrt_colorspace_init_std(ptr null, ptr null, ptr null, ptr null)
  call void @lml_parallel_init(i32 0)
  call void @pbrt_ensure_io_hooks()
  call void @lml_test_reset()
  call void @t_flip()
  call void @t_metrics()
  call void @t_sky_ea()
  call void @t_white_balance()
  call void @t_ops()
  call void @t_edge_cases()
  call void @t_hdr()
  call void @t_camera_transforms()
  call void @t_more_cmds()
  call void @t_d4_regressions()
  call void @t_iss54_regressions()
  %rc = call i32 @lml_test_finish()
  call void @lml_parallel_cleanup()
  ret i32 %rc
}
