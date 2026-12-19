; apps/imgtool/cmd_extra.ll -- Additional imgtool subcommands:
;   average/avg, whitebalance, makeequiarea, makesky, error,
;   falsecolor, scalenormalmap, makeemitters.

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
%struct.PbrtRNG = type { i64, i64 }
%struct.ImgMeta = type {
  i32, i32, i32, i32, i32, i32, i32, i32, i32,
  i32, float, i32, i32, i32, float, [8 x float]
}
%struct.ArHosekSkyModelState = type {
  [99 x double], [11 x double], double, double,
  [11 x double], [11 x double], double, double
}
%struct.SkyCtx = type { ptr, ptr, ptr, ptr, ptr, ptr, %struct.Vec3f, i32 }
%struct.EquiCtx = type { ptr, ptr, ptr, i32 }
%struct.Welford = type { i64, double, double }

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare void @lml_stdout_write(ptr, i32)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)

declare void @pbrt_err(ptr)
declare void @pbrt_warn(ptr)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @lml_fmt_f64(ptr, double, i32)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @lml_rng_uniform_f32(ptr)

declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)
declare float @lml_sinf(float)
declare float @lml_cosf(float)
declare float @lml_expf(float)
declare float @pbrt_clampf(float, float, float)
declare float @pbrt_safe_acosf(float)
declare float @lml_safe_sqrtf(float)
declare float @lml_srgb_to_linear(float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare void @pbrt_mat3_mul(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)

declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr)
declare ptr @pbrt_colorspace_srgb()
declare ptr @pbrt_colorspace_get_named(ptr)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)

declare i32 @imgtool_read_image_meta(ptr, ptr, ptr)
declare i32 @imgtool_write_image_cs(ptr, ptr, i32)
declare i32 @imgtool_write_image_exr_meta(ptr, ptr, ptr)
declare ptr @imgtool_meta_to_colorspace(ptr, ptr)
declare i32 @imgtool_cs_compat(i32, i32)
declare i32 @imgtool_image_clone(ptr, ptr)
declare i32 @imgtool_image_crop(ptr, ptr, i32, i32, i32, i32)
declare float @imgtool_bilerp_repeat_clamp(ptr, float, float, i32)
declare float @imgtool_image_diff_metric(ptr, ptr, i32, ptr, ptr)
declare void @imgtool_white_balance_mat(float, float, float, float, ptr)
declare i32 @imgtool_matching_filenames(ptr, ptr)
declare void @imgtool_fmt_f64_general(ptr, double, i32)
declare i32 @imgtool_arg_str(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_i32(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_f32(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_bool(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_parse_csv_i32s(ptr, ptr, i32)
declare i32 @imgtool_parse_csv_f32s(ptr, ptr, i32)

declare void @imgtool_hosek_init(ptr, double, double, double)
declare double @imgtool_hosek_solar_radiance(ptr, double, double, double)
declare %struct.Vec3f @imgtool_equal_area_square_to_sphere(float, float)
declare void @imgtool_wrap_equal_area_square(float, float, ptr, ptr)
declare float @imgtool_spherical_theta(%struct.Vec3f)
declare float @imgtool_spherical_phi(%struct.Vec3f)
declare %struct.Vec3f @imgtool_piecewise_to_xyz(ptr, i32)
declare %struct.Vec2f @imgtool_daylight_xy(float)

@g_viridis_rgb = external constant [768 x float]

@s_e_outfile = private unnamed_addr constant [8 x i8] c"outfile\00", align 1
@s_e_ref = private unnamed_addr constant [10 x i8] c"reference\00", align 1
@s_e_errfile = private unnamed_addr constant [10 x i8] c"errorfile\00", align 1
@s_e_metric = private unnamed_addr constant [7 x i8] c"metric\00", align 1
@s_e_crop = private unnamed_addr constant [5 x i8] c"crop\00", align 1
@s_e_illum = private unnamed_addr constant [11 x i8] c"illuminant\00", align 1
@s_e_prim = private unnamed_addr constant [10 x i8] c"primaries\00", align 1
@s_e_temp = private unnamed_addr constant [12 x i8] c"temperature\00", align 1
@s_e_res = private unnamed_addr constant [11 x i8] c"resolution\00", align 1
@s_e_alb = private unnamed_addr constant [7 x i8] c"albedo\00", align 1
@s_e_turb = private unnamed_addr constant [10 x i8] c"turbidity\00", align 1
@s_e_elev = private unnamed_addr constant [10 x i8] c"elevation\00", align 1
@s_e_maxv = private unnamed_addr constant [9 x i8] c"maxvalue\00", align 1
@s_e_pm = private unnamed_addr constant [10 x i8] c"plusminus\00", align 1
@s_e_ramp = private unnamed_addr constant [5 x i8] c"ramp\00", align 1
@s_e_scale = private unnamed_addr constant [6 x i8] c"scale\00", align 1
@s_e_ds = private unnamed_addr constant [11 x i8] c"downsample\00", align 1

@s_e_mae = private unnamed_addr constant [4 x i8] c"MAE\00", align 1
@s_e_mse = private unnamed_addr constant [4 x i8] c"MSE\00", align 1
@s_e_mrse = private unnamed_addr constant [5 x i8] c"MRSE\00", align 1
@s_e_aces = private unnamed_addr constant [11 x i8] c"aces2065-1\00", align 1
@s_e_srgb = private unnamed_addr constant [5 x i8] c"srgb\00", align 1
@s_e_p3 = private unnamed_addr constant [7 x i8] c"dci-p3\00", align 1
@s_e_2020 = private unnamed_addr constant [8 x i8] c"rec2020\00", align 1
@s_e_stdillum = private unnamed_addr constant [10 x i8] c"stdillum-\00", align 1
@s_e_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@s_e_est = private unnamed_addr constant [13 x i8] c" estimate = \00", align 1

@s_e_avg_need = private unnamed_addr constant [61 x i8] c"imgtool average: must specify --outfile and input prefix.\0A\00\00\00", align 1
@s_e_no_match = private unnamed_addr constant [37 x i8] c"imgtool: no matching filenames found\00", align 1
@s_e_wb_need = private unnamed_addr constant [84 x i8] c"imgtool whitebalance: need input, --outfile, and illuminant/primaries/temperature.\0A\00", align 1
@s_e_wb_bad_il = private unnamed_addr constant [43 x i8] c"imgtool whitebalance: unknown illuminant.\0A\00", align 1
@s_e_eq_need = private unnamed_addr constant [64 x i8] c"imgtool makeequiarea: must specify input image and --outfile.\0A\00\00", align 1
@s_e_sky_need = private unnamed_addr constant [62 x i8] c"imgtool makesky: must specify --outfile and valid ranges.\0A\00\00\00\00", align 1
@s_e_err_need = private unnamed_addr constant [67 x i8] c"imgtool error: must specify --reference and base filename prefix.\0A\00", align 1
@s_e_fc_need = private unnamed_addr constant [63 x i8] c"imgtool falsecolor: must specify --outfile (and input/ramp).\0A\00\00", align 1
@s_e_sn_need = private unnamed_addr constant [64 x i8] c"imgtool scalenormalmap: must specify input and --outfile.\0A\00\00\00\00\00\00", align 1
@s_e_me_need = private unnamed_addr constant [51 x i8] c"imgtool makeemitters: must specify input image.\0A\00\00\00", align 1
@s_e_me_hdr = private unnamed_addr constant [55 x i8] c"AttributeBegin\0AMaterial \22matte\22 \22rgb Kd\22 [0 0 0]\0A\00\00\00\00\00\00", align 1
@s_e_me_ls = private unnamed_addr constant [37 x i8] c"AreaLightSource \22diffuse\22 \22rgb L\22 [ \00", align 1
@s_e_me_sh = private unnamed_addr constant [31 x i8] c"Shape \22bilinear\22 \22point3 P\22 [ \00", align 1
@s_e_me_end = private unnamed_addr constant [14 x i8] c"AttributeEnd\0A\00", align 1
@s_e_brk_nl = private unnamed_addr constant [4 x i8] c" ]\0A\00", align 1
@s_e_z_sp = private unnamed_addr constant [4 x i8] c" 0 \00", align 1
@s_e_z_end = private unnamed_addr constant [6 x i8] c" 0 ]\0A\00", align 1
@s_e_compat = private unnamed_addr constant [49 x i8] c"imgtool: incompatible image dimensions/channels\0A\00", align 1
@s_e_cs_mis = private unnamed_addr constant [37 x i8] c"imgtool: image color spaces differ.\0A\00", align 1
@s_e_nan = private unnamed_addr constant [29 x i8] c"imgtool average: NAN pixel: \00", align 1
@s_e_read = private unnamed_addr constant [25 x i8] c"imgtool: failed to read \00", align 1
@s_e_write = private unnamed_addr constant [26 x i8] c"imgtool: failed to write \00", align 1
@s_e_eq_aspect = private unnamed_addr constant [58 x i8] c"makeequiarea: input image does not have 2:1 aspect ratio\0A\00", align 1
@s_e_alloc = private unnamed_addr constant [43 x i8] c"imgtool: failed to allocate image buffer.\0A\00", align 1
@s_e_ch64 = private unnamed_addr constant [50 x i8] c"imgtool: channel count exceeds 64-channel limit.\0A\00", align 1

define internal ptr @extra_cs_ptr(i32 %id) nounwind memory(read) {
entry:
  %is2 = icmp eq i32 %id, 2
  %is3 = icmp eq i32 %id, 3
  %is4 = icmp eq i32 %id, 4
  %nm0 = select i1 %is4, ptr @s_e_aces, ptr @s_e_srgb
  %nm1 = select i1 %is3, ptr @s_e_2020, ptr %nm0
  %nm = select i1 %is2, ptr @s_e_p3, ptr %nm1
  %cs = call ptr @pbrt_colorspace_get_named(ptr %nm)
  ret ptr %cs
}

; ============================================================================
; 6. imgtool average / avg [options] <prefix | files...>
; ============================================================================

define dso_local i32 @imgtool_cmd_average(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %out_file = alloca ptr, align 8
  %matched = alloca ptr, align 8
  %im = alloca %struct.PbrtImage, align 8
  %avg_im = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %out_meta = alloca %struct.ImgMeta, align 8

  %argc_pos = icmp sgt i32 %argc, 0
  %argc_c = select i1 %argc_pos, i32 %argc, i32 1
  %argc64 = sext i32 %argc_c to i64
  %pf_bytes = shl i64 %argc64, 3
  %pos_files = call ptr @lml_alloc_zero(i64 %pf_bytes)
  %pf_null = icmp eq ptr %pos_files, null
  br i1 %pf_null, label %oom_early, label %init_avg_args
oom_early:
  call void @pbrt_err(ptr @s_e_alloc)
  ret i32 1
init_avg_args:
  call void @llvm.memset.p0.i8.i64(ptr %out_meta, i8 0, i64 92, i1 false)
  store ptr null, ptr %out_file, align 8
  store ptr null, ptr %matched, align 8
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %npos = phi i32 [ 0, %init_avg_args ], [ %npos_n, %anext ]
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp = icmp eq i8 %c0, 0
  %bad_pa = or i1 %isf, %isemp
  br i1 %bad_pa, label %bad_req, label %st_pos
st_pos:
  %np64 = sext i32 %npos to i64
  %pp = getelementptr ptr, ptr %pos_files, i64 %np64
  store ptr %arg, ptr %pp, align 8
  %npos1 = add i32 %npos, 1
  br label %anext
anext:
  %npos_n = phi i32 [ %npos, %p1_ok ], [ %npos1, %st_pos ]
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @lml_free(ptr %pos_files)
  call void @pbrt_err(ptr @s_e_avg_need)
  ret i32 1

chk_req:
  %outf = load ptr, ptr %out_file, align 8
  %no_out = icmp eq ptr %outf, null
  %no_in = icmp sle i32 %npos, 0
  %bad = or i1 %no_out, %no_in
  br i1 %bad, label %bad_req, label %resolve_files

resolve_files:
  %is1 = icmp eq i32 %npos, 1
  br i1 %is1, label %do_prefix, label %use_pos
do_prefix:
  %p0 = load ptr, ptr %pos_files, align 8
  %mcnt = call i32 @imgtool_matching_filenames(ptr %p0, ptr %matched)
  %mlist = load ptr, ptr %matched, align 8
  %has_m = icmp sgt i32 %mcnt, 0
  br i1 %has_m, label %have_files, label %no_match
no_match:
  call void @lml_free(ptr %pos_files)
  call void @pbrt_err(ptr @s_e_no_match)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
use_pos:
  br label %have_files

have_files:
  %files = phi ptr [ %mlist, %do_prefix ], [ %pos_files, %use_pos ]
  %nfiles = phi i32 [ %mcnt, %do_prefix ], [ %npos, %use_pos ]
  %owned = phi i1 [ true, %do_prefix ], [ false, %use_pos ]
  %nf_d = sitofp i32 %nfiles to double
  br label %floop

floop:
  %fi = phi i32 [ 0, %have_files ], [ %fi1, %fnext ]
  %init_done = phi i1 [ false, %have_files ], [ true, %fnext ]
  %cs_id = phi i32 [ 0, %have_files ], [ %cs_n, %fnext ]
  %fdone = icmp sge i32 %fi, %nfiles
  br i1 %fdone, label %write_avg, label %load_f

load_f:
  %fi64 = sext i32 %fi to i64
  %fp = getelementptr ptr, ptr %files, i64 %fi64
  %fn = load ptr, ptr %fp, align 8
  %rok = call i32 @imgtool_read_image_meta(ptr %fn, ptr %im, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %chk_init, label %fail_rd
fail_rd:
  call void @pbrt_err(ptr @s_e_read)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_e_nl)
  br label %fail_clean

chk_init:
  %wp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %chp, align 4
  br i1 %init_done, label %chk_compat, label %init_avg

init_avg:
  %aok = call i32 @lml_img_init(ptr %avg_im, i32 %w, i32 %h, i32 %ch, i32 2, i32 0)
  %ag = icmp ne i32 %aok, 0
  br i1 %ag, label %init_avg_ok, label %fail_avg_alloc
fail_avg_alloc:
  call void @lml_img_free(ptr %im)
  call void @pbrt_err(ptr @s_e_alloc)
  br label %fail_clean
init_avg_ok:
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %cs0 = load i32, ptr %pcs, align 4
  %om_cs = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 0
  store i32 %cs0, ptr %om_cs, align 4
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  %om_cc = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %om_cc, ptr %m_cc, i64 32, i1 false)
  br label %accum

chk_compat:
  %awp = getelementptr %struct.PbrtImage, ptr %avg_im, i64 0, i32 0
  %ahp = getelementptr %struct.PbrtImage, ptr %avg_im, i64 0, i32 1
  %achp = getelementptr %struct.PbrtImage, ptr %avg_im, i64 0, i32 2
  %aw = load i32, ptr %awp, align 4
  %ah = load i32, ptr %ahp, align 4
  %ach = load i32, ptr %achp, align 4
  %ew = icmp eq i32 %w, %aw
  %eh = icmp eq i32 %h, %ah
  %ec = icmp eq i32 %ch, %ach
  %ewh = and i1 %ew, %eh
  %okc = and i1 %ewh, %ec
  br i1 %okc, label %chk_cs_avg, label %fail_compat

chk_cs_avg:
  %pcs_c = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %cs_cur = load i32, ptr %pcs_c, align 4
  %cs_ok = call i32 @imgtool_cs_compat(i32 %cs_cur, i32 %cs_id)
  %cs_good = icmp ne i32 %cs_ok, 0
  br i1 %cs_good, label %accum, label %fail_cs

fail_cs:
  call void @lml_img_free(ptr %im)
  call void @pbrt_err(ptr @s_e_cs_mis)
  br label %fail_clean

fail_compat:
  call void @lml_img_free(ptr %im)
  call void @pbrt_err(ptr @s_e_compat)
  br label %fail_clean

accum:
  %cs_n = phi i32 [ %cs0, %init_avg_ok ], [ %cs_id, %chk_cs_avg ]
  br label %ay
ay:
  %y = phi i32 [ 0, %accum ], [ %y1, %ayn ]
  %yd = icmp sge i32 %y, %h
  br i1 %yd, label %fnext, label %ax
ax:
  %x = phi i32 [ 0, %ay ], [ %x1, %axn ]
  %xd = icmp sge i32 %x, %w
  br i1 %xd, label %ayn, label %ac
ac:
  %c = phi i32 [ 0, %ax ], [ %c1, %ac_ok ]
  %v0 = call float @lml_img_get_channel(ptr %im, i32 %x, i32 %y, i32 %c, i32 1)
  %is_nan = fcmp uno float %v0, %v0
  br i1 %is_nan, label %fail_nan, label %ac_ok
ac_ok:
  %av0 = call float @llvm.fabs.f32(float %v0)
  %is_inf = fcmp oeq float %av0, 0x7FF0000000000000
  %v1 = select i1 %is_inf, float 0.0, float %v0
  %vd = fpext float %v1 to double
  %vs = fdiv double %vd, %nf_d
  %cur = call float @lml_img_get_channel(ptr %avg_im, i32 %x, i32 %y, i32 %c, i32 1)
  %curd = fpext float %cur to double
  %sumd = fadd double %curd, %vs
  %sumf = fptrunc double %sumd to float
  call void @lml_img_set_channel(ptr %avg_im, i32 %x, i32 %y, i32 %c, float %sumf)
  %c1 = add i32 %c, 1
  %cm = icmp slt i32 %c1, %ch
  br i1 %cm, label %ac, label %axn
fail_nan:
  call void @lml_img_free(ptr %im)
  call void @pbrt_err(ptr @s_e_nan)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_e_nl)
  br label %fail_clean_avg
axn:
  %x1 = add i32 %x, 1
  br label %ax
ayn:
  %y1 = add i32 %y, 1
  br label %ay

fnext:
  call void @lml_img_free(ptr %im)
  %fi1 = add i32 %fi, 1
  br label %floop

write_avg:
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %avg_im, ptr %out_meta)
  call void @lml_img_free(ptr %avg_im)
  br i1 %owned, label %free_m_ok, label %ret_w
free_m_ok:
  br label %fm_loop
fm_loop:
  %mi = phi i32 [ 0, %free_m_ok ], [ %mi1, %fm_loop ]
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr ptr, ptr %files, i64 %mi64
  %ms = load ptr, ptr %mp, align 8
  call void @lml_free(ptr %ms)
  %mi1 = add i32 %mi, 1
  %mm = icmp slt i32 %mi1, %nfiles
  br i1 %mm, label %fm_loop, label %fm_arr
fm_arr:
  call void @lml_free(ptr %files)
  br label %ret_w
ret_w:
  call void @lml_free(ptr %pos_files)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %ret_ok, label %ret_wf
ret_wf:
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
ret_ok:
  ret i32 0

fail_clean_avg:
  call void @lml_img_free(ptr %avg_im)
  br label %fc_m

fail_clean:
  br i1 %init_done, label %fc_avg, label %fc_m
fc_avg:
  call void @lml_img_free(ptr %avg_im)
  br label %fc_m
fc_m:
  br i1 %owned, label %fm_err, label %ret1
fm_err:
  %ei = phi i32 [ 0, %fc_m ], [ %ei1, %fm_err ]
  %ei64 = sext i32 %ei to i64
  %ep = getelementptr ptr, ptr %files, i64 %ei64
  %es = load ptr, ptr %ep, align 8
  call void @lml_free(ptr %es)
  %ei1 = add i32 %ei, 1
  %em = icmp slt i32 %ei1, %nfiles
  br i1 %em, label %fm_err, label %fm_earr
fm_earr:
  call void @lml_free(ptr %files)
  br label %ret1
ret1:
  call void @lml_free(ptr %pos_files)
  ret i32 1
}

; ============================================================================
; 7. imgtool whitebalance [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_whitebalance(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %out_file = alloca ptr, align 8
  %illum = alloca ptr, align 8
  %prim_s = alloca ptr, align 8
  %temp = alloca float, align 4
  %has_temp = alloca i32, align 4
  %xy = alloca [2 x float], align 4
  %nbuf = alloca [128 x i8], align 1
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  %wb_m = alloca %struct.SquareMatrix3, align 4
  %t_m = alloca %struct.SquareMatrix3, align 4
  %cc_m = alloca %struct.SquareMatrix3, align 4
  %tmp_cs = alloca %struct.RGBColorSpace, align 8
  %img = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8

  store ptr null, ptr %in_file, align 8
  store ptr null, ptr %out_file, align 8
  store ptr null, ptr %illum, align 8
  store ptr null, ptr %prim_s, align 8
  store float 0.0, ptr %temp, align 4
  store i32 0, ptr %has_temp, align 4
  store [2 x float] zeroinitializer, ptr %xy, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_prim, ptr %prim_s)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3
p3:
  %r3 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_illum, ptr %illum)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %p4
p4:
  %r4 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_temp, ptr %temp)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_req, label %p4_ok
p4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %set_ht, label %ppos
set_ht:
  store i32 1, ptr %has_temp, align 4
  br label %anext
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_wb = icmp eq i8 %c0, 0
  %bad_pwb = or i1 %isf, %isemp_wb
  br i1 %bad_pwb, label %bad_req, label %chk_in
chk_in:
  %cf = load ptr, ptr %in_file, align 8
  %emp = icmp eq ptr %cf, null
  br i1 %emp, label %st_in, label %bad_req
st_in:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_e_wb_need)
  ret i32 1

chk_req:
  %inf = load ptr, ptr %in_file, align 8
  %outf = load ptr, ptr %out_file, align 8
  %ilp = load ptr, ptr %illum, align 8
  %prp = load ptr, ptr %prim_s, align 8
  %tv = load float, ptr %temp, align 4
  %ht_i = load i32, ptr %has_temp, align 4
  %ni = icmp eq ptr %inf, null
  %no = icmp eq ptr %outf, null
  %has_il = icmp ne ptr %ilp, null
  %has_pr = icmp ne ptr %prp, null
  %has_t_set = icmp ne i32 %ht_i, 0
  %t_gt0 = fcmp ogt float %tv, 0.0
  %t_fin = fcmp olt float %tv, 0x7FF0000000000000
  %t_valid = and i1 %t_gt0, %t_fin
  %t_inv = xor i1 %t_valid, true
  %bad_t = and i1 %has_t_set, %t_inv
  %has_t = and i1 %has_t_set, %t_valid
  %k0 = zext i1 %has_il to i32
  %k1 = zext i1 %has_pr to i32
  %k2 = zext i1 %has_t_set to i32
  %ks0 = add i32 %k0, %k1
  %ks = add i32 %ks0, %k2
  %bad_cnt = icmp ne i32 %ks, 1
  %b0 = or i1 %ni, %no
  %b1 = or i1 %b0, %bad_cnt
  %b2 = or i1 %b1, %bad_t
  br i1 %b2, label %bad_req, label %rd_img

rd_img:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %img, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %get_src_w, label %rd_fail
rd_fail:
  call void @pbrt_err(ptr @s_e_read)
  call void @pbrt_err(ptr %inf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1

get_src_w:
  %wb_chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %wb_ch = load i32, ptr %wb_chp, align 4
  %wb_ok3 = icmp sge i32 %wb_ch, 3
  br i1 %wb_ok3, label %wb_ch_ok, label %wb_bad_ch
wb_bad_ch:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_e_compat)
  ret i32 1
wb_ch_ok:
  br i1 %has_il, label %from_illum, label %chk_t
from_illum:
  ; Build "stdillum-" + illum
  call void @llvm.memcpy.p0.p0.i64(ptr %nbuf, ptr @s_e_stdillum, i64 9, i1 false)
  %ill_l32 = call i32 @lml_str_len(ptr %ilp)
  %ill_l = zext i32 %ill_l32 to i64
  %fit = icmp slt i64 %ill_l, 110
  br i1 %fit, label %cpy_il, label %bad_il
cpy_il:
  %dst_il = getelementptr [128 x i8], ptr %nbuf, i64 0, i64 9
  %ill_l1 = add i64 %ill_l, 1
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_il, ptr %ilp, i64 %ill_l1, i1 false)
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %nbuf, ptr %nf, ptr %norm)
  %ok_p = icmp ne ptr %pairs, null
  br i1 %ok_p, label %eval_il, label %bad_il
bad_il:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_e_wb_bad_il)
  ret i32 1
eval_il:
  %nfv = load i32, ptr %nf, align 4
  %xyz = call %struct.Vec3f @imgtool_piecewise_to_xyz(ptr %pairs, i32 %nfv)
  %X = extractvalue %struct.Vec3f %xyz, 0
  %Y = extractvalue %struct.Vec3f %xyz, 1
  %Z = extractvalue %struct.Vec3f %xyz, 2
  %s0 = fadd float %X, %Y
  %s = fadd float %s0, %Z
  %sx_il = fdiv float %X, %s
  %sy_il = fdiv float %Y, %s
  br label %apply_wb

chk_t:
  br i1 %has_t, label %from_temp, label %from_prim
from_temp:
  %dxy = call %struct.Vec2f @imgtool_daylight_xy(float %tv)
  %sx_t = extractvalue %struct.Vec2f %dxy, 0
  %sy_t = extractvalue %struct.Vec2f %dxy, 1
  br label %apply_wb

from_prim:
  %pok = call i32 @imgtool_parse_csv_f32s(ptr %prp, ptr %xy, i32 2)
  %pg = icmp ne i32 %pok, 0
  br i1 %pg, label %ld_xy, label %bad_prim
bad_prim:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_e_wb_need)
  ret i32 1
ld_xy:
  %xyp0 = getelementptr [2 x float], ptr %xy, i64 0, i64 0
  %xyp1 = getelementptr [2 x float], ptr %xy, i64 0, i64 1
  %sx_p = load float, ptr %xyp0, align 4
  %sy_p = load float, ptr %xyp1, align 4
  %asx_p = call float @llvm.fabs.f32(float %sx_p)
  %sx_fin = fcmp olt float %asx_p, 0x7FF0000000000000
  %sy_gt0 = fcmp ogt float %sy_p, 0.0
  %sy_fin = fcmp olt float %sy_p, 0x7FF0000000000000
  %sy_ok0 = and i1 %sy_gt0, %sy_fin
  %sy_ok = and i1 %sx_fin, %sy_ok0
  br i1 %sy_ok, label %apply_wb, label %bad_prim

apply_wb:
  %sx = phi float [ %sx_il, %eval_il ], [ %sx_t, %from_temp ], [ %sx_p, %ld_xy ]
  %sy = phi float [ %sy_il, %eval_il ], [ %sy_t, %from_temp ], [ %sy_p, %ld_xy ]
  %cs = call ptr @imgtool_meta_to_colorspace(ptr %meta, ptr %tmp_cs)
  %pwx = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 3, i32 0
  %pwy = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 3, i32 1
  %tx = load float, ptr %pwx, align 4
  %ty = load float, ptr %pwy, align 4
  call void @imgtool_white_balance_mat(float %sx, float %sy, float %tx, float %ty, ptr %wb_m)
  %xfr = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 4
  %rfx = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 5
  call void @pbrt_mat3_mul(ptr %wb_m, ptr %xfr, ptr %t_m)
  call void @pbrt_mat3_mul(ptr %rfx, ptr %t_m, ptr %cc_m)

  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  br label %wy
wy:
  %y = phi i32 [ 0, %apply_wb ], [ %y1, %wyn ]
  %yd = icmp sge i32 %y, %h
  br i1 %yd, label %wr_out, label %wx
wx:
  %x = phi i32 [ 0, %wy ], [ %x1, %wx ]
  %r = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %g = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %b = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %vin = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %vout = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %cc_m, %struct.Vec3f %vin)
  %ro = extractvalue %struct.Vec3f %vout, 0
  %go = extractvalue %struct.Vec3f %vout, 1
  %bo = extractvalue %struct.Vec3f %vout, 2
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %ro)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 1, float %go)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 2, float %bo)
  %x1 = add i32 %x, 1
  %xm = icmp slt i32 %x1, %w
  br i1 %xm, label %wx, label %wyn
wyn:
  %y1 = add i32 %y, 1
  br label %wy

wr_out:
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %img, ptr %meta)
  call void @lml_img_free(ptr %img)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %wb_ok, label %wb_wf
wb_wf:
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
wb_ok:
  ret i32 0
}

; ============================================================================
; 8. imgtool makeequiarea [options] <filename>
; ============================================================================

; Sample 1D 64-bin CDF on [-1.5, 1.5]
define internal float @sample_gauss1d_cdf(ptr %cdf65, float %u) nounwind memory(read) {
entry:
  br label %loop
loop:
  %lo = phi i32 [ 0, %entry ], [ %lo_n, %step ]
  %hi = phi i32 [ 64, %entry ], [ %hi_n, %step ]
  %diff = sub i32 %hi, %lo
  %more = icmp sgt i32 %diff, 1
  br i1 %more, label %step, label %interp
step:
  %s = add i32 %lo, %hi
  %mid = lshr i32 %s, 1
  %m64 = zext i32 %mid to i64
  %mp = getelementptr float, ptr %cdf65, i64 %m64
  %mv = load float, ptr %mp, align 4
  %le = fcmp ole float %mv, %u
  %lo_n = select i1 %le, i32 %mid, i32 %lo
  %hi_n = select i1 %le, i32 %hi, i32 %mid
  br label %loop
interp:
  %lo64 = zext i32 %lo to i64
  %lo1 = add i64 %lo64, 1
  %p0 = getelementptr float, ptr %cdf65, i64 %lo64
  %p1 = getelementptr float, ptr %cdf65, i64 %lo1
  %c0 = load float, ptr %p0, align 4
  %c1 = load float, ptr %p1, align 4
  %dc = fsub float %c1, %c0
  %du = fsub float %u, %c0
  %nz = fcmp ogt float %dc, 0.0
  %t0 = fdiv float %du, %dc
  %t = select i1 %nz, float %t0, float 0.0
  %lof = sitofp i32 %lo to float
  %pos = fadd float %lof, %t
  %frac = fdiv float %pos, 64.0
  %res = call float @llvm.fmuladd.f32(float 3.0, float %frac, float -1.5)
  ret float %res
}

define internal void @equi_worker(i64 %v0, i64 %v1, i32 %tid, ptr %vctx) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %wu = alloca float, align 4
  %wv = alloca float, align 4
  %sums = alloca [64 x float], align 4
  %p_src = getelementptr %struct.EquiCtx, ptr %vctx, i64 0, i32 0
  %p_dst = getelementptr %struct.EquiCtx, ptr %vctx, i64 0, i32 1
  %p_cdf = getelementptr %struct.EquiCtx, ptr %vctx, i64 0, i32 2
  %p_res = getelementptr %struct.EquiCtx, ptr %vctx, i64 0, i32 3
  %src = load ptr, ptr %p_src, align 8
  %dst = load ptr, ptr %p_dst, align 8
  %cdf = load ptr, ptr %p_cdf, align 8
  %res = load i32, ptr %p_res, align 4
  %resf = sitofp i32 %res to float
  %chp = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 2
  %ch = load i32, ptr %chp, align 4
  %ch_lo = icmp sle i32 %ch, 0
  %ch_hi = icmp sgt i32 %ch, 64
  %ch_bad = or i1 %ch_lo, %ch_hi
  br i1 %ch_bad, label %done, label %init_rng

init_rng:
  call void @lml_rng_set_sequence(ptr %rng, i64 %v0, i64 0)
  br label %vloop

vloop:
  %v64 = phi i64 [ %v0, %init_rng ], [ %v64_n, %vnext ]
  %vd = icmp sge i64 %v64, %v1
  br i1 %vd, label %done, label %uloop
uloop:
  %u = phi i32 [ 0, %vloop ], [ %u1, %unext ]
  %ud = icmp sge i32 %u, %res
  br i1 %ud, label %vnext, label %init_pix
init_pix:
  call void @llvm.memset.p0.i8.i64(ptr %sums, i8 0, i64 256, i1 false)
  %vi = trunc i64 %v64 to i32
  %uf = sitofp i32 %u to float
  %vf = sitofp i32 %vi to float
  %uf5 = fadd float %uf, 0.5
  %vf5 = fadd float %vf, 0.5
  br label %dv_loop

dv_loop:
  %dv = phi i32 [ 0, %init_pix ], [ %dv1, %dv_next ]
  %dvd = icmp sge i32 %dv, 6
  br i1 %dvd, label %write_pix, label %du_loop
du_loop:
  %du = phi i32 [ 0, %dv_loop ], [ %du1, %du_next ]
  %dud = icmp sge i32 %du, 6
  br i1 %dud, label %dv_next, label %sample_pt
sample_pt:
  %r1 = call float @lml_rng_uniform_f32(ptr %rng)
  %r2 = call float @lml_rng_uniform_f32(ptr %rng)
  %dvf = sitofp i32 %dv to float
  %duf = sitofp i32 %du to float
  %sx0 = fadd float %duf, %r1
  %sy0 = fadd float %dvf, %r2
  %sx = fdiv float %sx0, 6.0
  %sy = fdiv float %sy0, 6.0
  %fx = call float @sample_gauss1d_cdf(ptr %cdf, float %sx)
  %fy = call float @sample_gauss1d_cdf(ptr %cdf, float %sy)
  %pu0 = fadd float %uf5, %fx
  %pv0 = fadd float %vf5, %fy
  %pu = fdiv float %pu0, %resf
  %pv = fdiv float %pv0, %resf
  call void @imgtool_wrap_equal_area_square(float %pu, float %pv, ptr %wu, ptr %wv)
  %qu = load float, ptr %wu, align 4
  %qv = load float, ptr %wv, align 4
  %dir = call %struct.Vec3f @imgtool_equal_area_square_to_sphere(float %qu, float %qv)
  %theta = call float @imgtool_spherical_theta(%struct.Vec3f %dir)
  %phi = call float @imgtool_spherical_phi(%struct.Vec3f %dir)
  %lu = fdiv float %phi, 0x401921FB60000000   ; phi / (2*pi)
  %lv = fdiv float %theta, 0x400921FB60000000 ; theta / pi
  br label %ch_acc
ch_acc:
  %c = phi i32 [ 0, %sample_pt ], [ %c1, %ch_acc ]
  %val = call float @imgtool_bilerp_repeat_clamp(ptr %src, float %lu, float %lv, i32 %c)
  %c64 = sext i32 %c to i64
  %sp = getelementptr [64 x float], ptr %sums, i64 0, i64 %c64
  %cur = load float, ptr %sp, align 4
  %nxt = fadd float %cur, %val
  store float %nxt, ptr %sp, align 4
  %c1 = add i32 %c, 1
  %cm = icmp slt i32 %c1, %ch
  br i1 %cm, label %ch_acc, label %du_next
du_next:
  %du1 = add i32 %du, 1
  br label %du_loop
dv_next:
  %dv1 = add i32 %dv, 1
  br label %dv_loop

write_pix:
  %wc = phi i32 [ 0, %dv_loop ], [ %wc1, %write_pix ]
  %wc64 = sext i32 %wc to i64
  %wsp = getelementptr [64 x float], ptr %sums, i64 0, i64 %wc64
  %ws = load float, ptr %wsp, align 4
  %wavg = fdiv float %ws, 36.0
  %pos = fcmp ogt float %wavg, 0.0
  %wcl = select i1 %pos, float %wavg, float 0.0
  call void @lml_img_set_channel(ptr %dst, i32 %u, i32 %vi, i32 %wc, float %wcl)
  %wc1 = add i32 %wc, 1
  %wcm = icmp slt i32 %wc1, %ch
  br i1 %wcm, label %write_pix, label %unext
unext:
  %u1 = add i32 %u, 1
  br label %uloop
vnext:
  %v64_n = add i64 %v64, 1
  br label %vloop
done:
  ret void
}

define dso_local i32 @imgtool_cmd_makeequiarea(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %out_file = alloca ptr, align 8
  %res = alloca i32, align 4
  %has_res = alloca i32, align 4
  %src = alloca %struct.PbrtImage, align 8
  %dst = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %out_meta = alloca %struct.ImgMeta, align 8
  %cdf = alloca [65 x float], align 4
  %ectx = alloca %struct.EquiCtx, align 8

  store ptr null, ptr %in_file, align 8
  store ptr null, ptr %out_file, align 8
  store i32 0, ptr %res, align 4
  store i32 0, ptr %has_res, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_res, ptr %res)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %set_hr, label %ppos
set_hr:
  store i32 1, ptr %has_res, align 4
  br label %anext
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_eq = icmp eq i8 %c0, 0
  %bad_peq = or i1 %isf, %isemp_eq
  br i1 %bad_peq, label %bad_req, label %chk_in
chk_in:
  %cf = load ptr, ptr %in_file, align 8
  %emp = icmp eq ptr %cf, null
  br i1 %emp, label %st_in, label %bad_req
st_in:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_e_eq_need)
  ret i32 1

chk_req:
  %inf = load ptr, ptr %in_file, align 8
  %outf = load ptr, ptr %out_file, align 8
  %hr_v = load i32, ptr %has_res, align 4
  %rv_chk = load i32, ptr %res, align 4
  %ni = icmp eq ptr %inf, null
  %no = icmp eq ptr %outf, null
  %hr_b = icmp ne i32 %hr_v, 0
  %r_le0 = icmp sle i32 %rv_chk, 0
  %bad_r = and i1 %hr_b, %r_le0
  %b0 = or i1 %ni, %no
  %bad = or i1 %b0, %bad_r
  br i1 %bad, label %bad_req, label %rd_src

rd_src:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %src, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %setup, label %rd_fail
rd_fail:
  call void @pbrt_err(ptr @s_e_read)
  call void @pbrt_err(ptr %inf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1

setup:
  %wp = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 0
  %hp_s = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 2
  %fp = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 3
  %ep = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 4
  %sw = load i32, ptr %wp, align 4
  %sh = load i32, ptr %hp_s, align 4
  %ch = load i32, ptr %chp, align 4
  %fmt = load i32, ptr %fp, align 4
  %enc = load i32, ptr %ep, align 4
  %eq_ch_lo = icmp sle i32 %ch, 0
  %eq_ch_hi = icmp sgt i32 %ch, 64
  %eq_ch_bad = or i1 %eq_ch_lo, %eq_ch_hi
  br i1 %eq_ch_bad, label %eq_bad_ch, label %chk_asp
eq_bad_ch:
  call void @lml_img_free(ptr %src)
  call void @pbrt_err(ptr @s_e_ch64)
  ret i32 1
chk_asp:
  %sh2 = shl i32 %sh, 1
  %not_2to1 = icmp ne i32 %sh2, %sw
  br i1 %not_2to1, label %warn_asp, label %init_dst
warn_asp:
  call void @pbrt_warn(ptr @s_e_eq_aspect)
  br label %init_dst
init_dst:
  %r0 = load i32, ptr %res, align 4
  %is0 = icmp sle i32 %r0, 0
  %out_res = select i1 %is0, i32 %sw, i32 %r0
  %dok = call i32 @lml_img_init(ptr %dst, i32 %out_res, i32 %out_res, i32 %ch, i32 %fmt, i32 %enc)
  %dg = icmp ne i32 %dok, 0
  br i1 %dg, label %init_cdf, label %eq_alloc_fail
eq_alloc_fail:
  call void @lml_img_free(ptr %src)
  call void @pbrt_err(ptr @s_e_alloc)
  ret i32 1
init_cdf:
  ; Build 64-bin 1D GaussianFilter(radius=1.5, sigma=2.0) CDF
  ; expR = exp(-1.5^2 / 8) = exp(-0.28125)
  %expR = call float @lml_expf(float -0.28125)
  store float 0.0, ptr %cdf, align 4
  br label %cdf_b
cdf_b:
  %bi = phi i32 [ 0, %init_cdf ], [ %bi1, %cdf_b ]
  %acc = phi float [ 0.0, %init_cdf ], [ %acc1, %cdf_b ]
  %bif = sitofp i32 %bi to float
  %bmid = fadd float %bif, 0.5
  %bfrac = fdiv float %bmid, 64.0
  %bx = call float @llvm.fmuladd.f32(float 3.0, float %bfrac, float -1.5)
  %bx2 = fmul float %bx, %bx
  %barg = fdiv float %bx2, -8.0
  %be = call float @lml_expf(float %barg)
  %bv0 = fsub float %be, %expR
  %bpos = fcmp ogt float %bv0, 0.0
  %bv = select i1 %bpos, float %bv0, float 0.0
  %acc1 = fadd float %acc, %bv
  %bi1 = add i32 %bi, 1
  %bi1_64 = sext i32 %bi1 to i64
  %cp = getelementptr [65 x float], ptr %cdf, i64 0, i64 %bi1_64
  store float %acc1, ptr %cp, align 4
  %bmore = icmp slt i32 %bi1, 64
  br i1 %bmore, label %cdf_b, label %cdf_n
cdf_n:
  %ni_c = phi i64 [ 1, %cdf_b ], [ %ni_c1, %cdf_n ]
  %ncp = getelementptr [65 x float], ptr %cdf, i64 0, i64 %ni_c
  %ncv = load float, ptr %ncp, align 4
  %ncn = fdiv float %ncv, %acc1
  store float %ncn, ptr %ncp, align 4
  %ni_c1 = add i64 %ni_c, 1
  %nmore = icmp sle i64 %ni_c1, 64
  br i1 %nmore, label %cdf_n, label %run_p

run_p:
  call void @lml_parallel_init(i32 0)
  %eq0 = getelementptr %struct.EquiCtx, ptr %ectx, i64 0, i32 0
  %eq1 = getelementptr %struct.EquiCtx, ptr %ectx, i64 0, i32 1
  %eq2 = getelementptr %struct.EquiCtx, ptr %ectx, i64 0, i32 2
  %eq3 = getelementptr %struct.EquiCtx, ptr %ectx, i64 0, i32 3
  store ptr %src, ptr %eq0, align 8
  store ptr %dst, ptr %eq1, align 8
  store ptr %cdf, ptr %eq2, align 8
  store i32 %out_res, ptr %eq3, align 4
  %res64 = sext i32 %out_res to i64
  call void @lml_parallel_for(i64 0, i64 %res64, i64 4, ptr @equi_worker, ptr %ectx)

  call void @llvm.memset.p0.i8.i64(ptr %out_meta, i8 0, i64 92, i1 false)
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %cs_id = load i32, ptr %pcs, align 4
  %om_cs = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 0
  store i32 %cs_id, ptr %om_cs, align 4
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  %om_cc = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %om_cc, ptr %m_cc, i64 32, i1 false)
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %dst, ptr %out_meta)
  call void @lml_img_free(ptr %src)
  call void @lml_img_free(ptr %dst)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %eq_ok, label %eq_wf
eq_wf:
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
eq_ok:
  ret i32 0
}

; ============================================================================
; 9. imgtool makesky [options]
; ============================================================================

define internal void @makesky_worker(i64 %y0, i64 %y1, i32 %tid, ptr %vctx) nounwind {
entry:
  %p_img = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 0
  %p_st = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 1
  %p_lam = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 2
  %p_wx = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 3
  %p_wy = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 4
  %p_wz = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 5
  %p_sun = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 6
  %p_res = getelementptr %struct.SkyCtx, ptr %vctx, i64 0, i32 7
  %img = load ptr, ptr %p_img, align 8
  %st = load ptr, ptr %p_st, align 8
  %lams = load ptr, ptr %p_lam, align 8
  %wx = load ptr, ptr %p_wx, align 8
  %wy = load ptr, ptr %p_wy, align 8
  %wz = load ptr, ptr %p_wz, align 8
  %sunDir = load %struct.Vec3f, ptr %p_sun, align 4
  %res = load i32, ptr %p_res, align 4
  %resf = sitofp i32 %res to float
  %aces = call ptr @pbrt_colorspace_get_named(ptr @s_e_aces)
  %rfx = getelementptr %struct.RGBColorSpace, ptr %aces, i64 0, i32 5
  br label %yloop

yloop:
  %iy = phi i64 [ %y0, %entry ], [ %iy1, %ynext ]
  %yd = icmp sge i64 %iy, %y1
  br i1 %yd, label %done, label %yprep
yprep:
  %iyi = trunc i64 %iy to i32
  %iyf = sitofp i32 %iyi to float
  %iyf5 = fadd float %iyf, 0.5
  %fy = fdiv float %iyf5, %resf
  br label %xloop
xloop:
  %ix = phi i32 [ 0, %yprep ], [ %ix1, %xnext ]
  %xd = icmp sge i32 %ix, %res
  br i1 %xd, label %ynext, label %pix
pix:
  %ixf = sitofp i32 %ix to float
  %ixf5 = fadd float %ixf, 0.5
  %fx = fdiv float %ixf5, %resf
  %v = call %struct.Vec3f @imgtool_equal_area_square_to_sphere(float %fx, float %fy)
  %vz = extractvalue %struct.Vec3f %v, 2
  %up = fcmp ogt float %vz, 0.0
  br i1 %up, label %eval_sky, label %xnext

eval_sky:
  %theta_f = call float @imgtool_spherical_theta(%struct.Vec3f %v)
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %v, %struct.Vec3f %sunDir)
  %gamma_f = call float @pbrt_safe_acosf(float %dot)
  %theta = fpext float %theta_f to double
  %gamma = fpext float %gamma_f to double
  br label %lloop

lloop:
  %li = phi i64 [ 0, %eval_sky ], [ %li1, %lloop ]
  %X = phi float [ 0.0, %eval_sky ], [ %X1, %lloop ]
  %Y = phi float [ 0.0, %eval_sky ], [ %Y1, %lloop ]
  %Z = phi float [ 0.0, %eval_sky ], [ %Z1, %lloop ]
  %lp = getelementptr float, ptr %lams, i64 %li
  %lam_f = load float, ptr %lp, align 4
  %lam_d = fpext float %lam_f to double
  %rad_d = call double @imgtool_hosek_solar_radiance(ptr %st, double %theta, double %gamma, double %lam_d)
  %rad_f = fptrunc double %rad_d to float
  %px = getelementptr float, ptr %wx, i64 %li
  %py = getelementptr float, ptr %wy, i64 %li
  %pz = getelementptr float, ptr %wz, i64 %li
  %kx = load float, ptr %px, align 4
  %ky = load float, ptr %py, align 4
  %kz = load float, ptr %pz, align 4
  %X1 = call float @llvm.fmuladd.f32(float %rad_f, float %kx, float %X)
  %Y1 = call float @llvm.fmuladd.f32(float %rad_f, float %ky, float %Y)
  %Z1 = call float @llvm.fmuladd.f32(float %rad_f, float %kz, float %Z)
  %li1 = add i64 %li, 1
  %lmore = icmp slt i64 %li1, 13
  br i1 %lmore, label %lloop, label %store_rgb

store_rgb:
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X1, float %Y1, float %Z1)
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %rfx, %struct.Vec3f %xyz)
  %r = extractvalue %struct.Vec3f %rgb, 0
  %g = extractvalue %struct.Vec3f %rgb, 1
  %b = extractvalue %struct.Vec3f %rgb, 2
  call void @lml_img_set_channel(ptr %img, i32 %ix, i32 %iyi, i32 0, float %r)
  call void @lml_img_set_channel(ptr %img, i32 %ix, i32 %iyi, i32 1, float %g)
  call void @lml_img_set_channel(ptr %img, i32 %ix, i32 %iyi, i32 2, float %b)
  br label %xnext

xnext:
  %ix1 = add i32 %ix, 1
  br label %xloop
ynext:
  %iy1 = add i64 %iy, 1
  br label %yloop
done:
  ret void
}

define dso_local i32 @imgtool_cmd_makesky(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %out_file = alloca ptr, align 8
  %albedo = alloca float, align 4
  %turbidity = alloca float, align 4
  %elevation = alloca float, align 4
  %resolution = alloca i32, align 4
  %lams = alloca [13 x float], align 4
  %wx = alloca [13 x float], align 4
  %wy = alloca [13 x float], align 4
  %wz = alloca [13 x float], align 4
  %basis = alloca [26 x float], align 4
  %state = alloca %struct.ArHosekSkyModelState, align 8
  %img = alloca %struct.PbrtImage, align 8
  %sctx = alloca %struct.SkyCtx, align 8

  store ptr null, ptr %out_file, align 8
  store float 0.5, ptr %albedo, align 4
  store float 3.0, ptr %turbidity, align 4
  store float 10.0, ptr %elevation, align 4
  store i32 2048, ptr %resolution, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_alb, ptr %albedo)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3
p3:
  %r3 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_turb, ptr %turbidity)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %p4
p4:
  %r4 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_elev, ptr %elevation)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_req, label %p4_ok
p4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %anext, label %p5
p5:
  %r5 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_res, ptr %resolution)
  %e5 = icmp slt i32 %r5, 0
  br i1 %e5, label %bad_req, label %p5_ok
p5_ok:
  %h5 = icmp sgt i32 %r5, 0
  br i1 %h5, label %anext, label %bad_req
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_e_sky_need)
  ret i32 1

chk_req:
  %outf = load ptr, ptr %out_file, align 8
  %alb = load float, ptr %albedo, align 4
  %turb = load float, ptr %turbidity, align 4
  %edeg = load float, ptr %elevation, align 4
  %res = load i32, ptr %resolution, align 4
  %no_o = icmp eq ptr %outf, null
  %a_lo = fcmp ult float %alb, 0.0
  %a_hi = fcmp ugt float %alb, 1.0
  %t_lo = fcmp ult float %turb, 0x3FFB333340000000 ; 1.7
  %t_hi = fcmp ugt float %turb, 10.0
  %e_lo = fcmp ult float %edeg, 0.0
  %e_hi = fcmp ugt float %edeg, 90.0
  %r_lo = icmp slt i32 %res, 1
  %b0 = or i1 %no_o, %a_lo
  %b1 = or i1 %a_hi, %t_lo
  %b2 = or i1 %t_hi, %e_lo
  %b3 = or i1 %e_hi, %r_lo
  %ba = or i1 %b0, %b1
  %bb = or i1 %b2, %b3
  %bad = or i1 %ba, %bb
  br i1 %bad, label %bad_req, label %init_sky

init_sky:
  %erad = fmul float %edeg, 0x3F91DF46A0000000 ; * PI/180
  %sc = call float @lml_cosf(float %erad)
  %ss = call float @lml_sinf(float %erad)
  %sunDir = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %sc, float %ss)

  ; Populate 13 wavelengths: Lerp(k/12, 320, 720)
  br label %lam_l
lam_l:
  %ki = phi i32 [ 0, %init_sky ], [ %ki1, %lam_l ]
  %kif = sitofp i32 %ki to float
  %kf = fdiv float %kif, 12.0
  %lv = call float @llvm.fmuladd.f32(float %kf, float 400.0, float 320.0)
  %ki64 = sext i32 %ki to i64
  %lp = getelementptr [13 x float], ptr %lams, i64 0, i64 %ki64
  store float %lv, ptr %lp, align 4
  %ki1 = add i32 %ki, 1
  %kmore = icmp slt i32 %ki1, 13
  br i1 %kmore, label %lam_l, label %quad_outer

; Precompute exact linear XYZ quadrature weights for the 13 PWL basis functions
quad_outer:
  %qk = phi i32 [ 0, %lam_l ], [ %qk1, %quad_next ]
  %qdone = icmp sge i32 %qk, 13
  br i1 %qdone, label %run_sky, label %quad_fill
quad_fill:
  %qj = phi i32 [ 0, %quad_outer ], [ %qj1, %quad_fill ]
  %qj64 = sext i32 %qj to i64
  %qlp = getelementptr [13 x float], ptr %lams, i64 0, i64 %qj64
  %qlv = load float, ptr %qlp, align 4
  %is_k = icmp eq i32 %qj, %qk
  %qv = select i1 %is_k, float 1.0, float 0.0
  %o0 = shl i64 %qj64, 1
  %o1 = add i64 %o0, 1
  %bp0 = getelementptr [26 x float], ptr %basis, i64 0, i64 %o0
  %bp1 = getelementptr [26 x float], ptr %basis, i64 0, i64 %o1
  store float %qlv, ptr %bp0, align 4
  store float %qv, ptr %bp1, align 4
  %qj1 = add i32 %qj, 1
  %qjm = icmp slt i32 %qj1, 13
  br i1 %qjm, label %quad_fill, label %quad_next
quad_next:
  %bxyz = call %struct.Vec3f @imgtool_piecewise_to_xyz(ptr %basis, i32 26)
  %bx = extractvalue %struct.Vec3f %bxyz, 0
  %by = extractvalue %struct.Vec3f %bxyz, 1
  %bz = extractvalue %struct.Vec3f %bxyz, 2
  %qk64 = sext i32 %qk to i64
  %wxp = getelementptr [13 x float], ptr %wx, i64 0, i64 %qk64
  %wyp = getelementptr [13 x float], ptr %wy, i64 0, i64 %qk64
  %wzp = getelementptr [13 x float], ptr %wz, i64 0, i64 %qk64
  store float %bx, ptr %wxp, align 4
  store float %by, ptr %wyp, align 4
  store float %bz, ptr %wzp, align 4
  %qk1 = add i32 %qk, 1
  br label %quad_outer

run_sky:
  %erad_d = fpext float %erad to double
  %turb_d = fpext float %turb to double
  %alb_d = fpext float %alb to double
  call void @imgtool_hosek_init(ptr %state, double %erad_d, double %turb_d, double %alb_d)
  %iok = call i32 @lml_img_init(ptr %img, i32 %res, i32 %res, i32 3, i32 2, i32 0)
  %ig = icmp ne i32 %iok, 0
  br i1 %ig, label %run_sky_ok, label %sky_alloc_fail
sky_alloc_fail:
  call void @pbrt_err(ptr @s_e_alloc)
  ret i32 1
run_sky_ok:
  call void @lml_parallel_init(i32 0)

  %c0 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 0
  %c1 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 1
  %c2 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 2
  %c3 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 3
  %c4 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 4
  %c5 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 5
  %c6 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 6
  %c7 = getelementptr %struct.SkyCtx, ptr %sctx, i64 0, i32 7
  store ptr %img, ptr %c0, align 8
  store ptr %state, ptr %c1, align 8
  store ptr %lams, ptr %c2, align 8
  store ptr %wx, ptr %c3, align 8
  store ptr %wy, ptr %c4, align 8
  store ptr %wz, ptr %c5, align 8
  store %struct.Vec3f %sunDir, ptr %c6, align 4
  store i32 %res, ptr %c7, align 4

  %res64 = sext i32 %res to i64
  call void @lml_parallel_for(i64 0, i64 %res64, i64 4, ptr @makesky_worker, ptr %sctx)

  ; Write with ACES2065-1 (cs_id = 4) chromaticities
  %wok = call i32 @imgtool_write_image_cs(ptr %outf, ptr %img, i32 4)
  call void @lml_img_free(ptr %img)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %sky_ok, label %sky_wf
sky_wf:
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
sky_ok:
  ret i32 0
}

; ============================================================================
; 10. imgtool error [options] <filename prefix | files...>
; ============================================================================

define internal void @welford_add(ptr %w, double %x) nounwind {
entry:
  %pn = getelementptr %struct.Welford, ptr %w, i64 0, i32 0
  %pm = getelementptr %struct.Welford, ptr %w, i64 0, i32 1
  %ps = getelementptr %struct.Welford, ptr %w, i64 0, i32 2
  %n0 = load i64, ptr %pn, align 8
  %mean0 = load double, ptr %pm, align 8
  %s0 = load double, ptr %ps, align 8
  %n1 = add i64 %n0, 1
  store i64 %n1, ptr %pn, align 8
  %d1 = fsub double %x, %mean0
  %n1d = sitofp i64 %n1 to double
  %step = fdiv double %d1, %n1d
  %mean1 = fadd double %mean0, %step
  store double %mean1, ptr %pm, align 8
  %d2 = fsub double %x, %mean1
  %prod = fmul double %d1, %d2
  %s1 = fadd double %s0, %prod
  store double %s1, ptr %ps, align 8
  ret void
}

define dso_local i32 @imgtool_cmd_error(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %ref_file = alloca ptr, align 8
  %err_file = alloca ptr, align 8
  %metric_s = alloca ptr, align 8
  %crop_s = alloca ptr, align 8
  %crop_w = alloca [4 x i32], align 4
  %matched = alloca ptr, align 8
  %ref_img = alloca %struct.PbrtImage, align 8
  %cur_img = alloca %struct.PbrtImage, align 8
  %tmp_img = alloca %struct.PbrtImage, align 8
  %err_img = alloca %struct.PbrtImage, align 8
  %ref_meta = alloca %struct.ImgMeta, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %buf = alloca %struct.LmlByteBuf, align 8

  %argc_p = icmp sgt i32 %argc, 0
  %argc_c = select i1 %argc_p, i32 %argc, i32 1
  %argc64 = sext i32 %argc_c to i64
  %pf_bytes = shl i64 %argc64, 3
  %pos_files = call ptr @lml_alloc_zero(i64 %pf_bytes)
  %pf_null = icmp eq ptr %pos_files, null
  br i1 %pf_null, label %err_oom_early, label %init_err_args
err_oom_early:
  call void @pbrt_err(ptr @s_e_alloc)
  ret i32 1
init_err_args:
  store ptr null, ptr %ref_file, align 8
  store ptr null, ptr %err_file, align 8
  store ptr @s_e_mse, ptr %metric_s, align 8
  store ptr null, ptr %crop_s, align 8
  store ptr null, ptr %matched, align 8
  %cw0 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 0
  %cw1 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 1
  %cw2 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 2
  %cw3 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 3
  store i32 -1, ptr %cw0, align 4
  store i32 0, ptr %cw1, align 4
  store i32 -1, ptr %cw2, align 4
  store i32 0, ptr %cw3, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %npos = phi i32 [ 0, %init_err_args ], [ %npos_n, %anext ]
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_ref, ptr %ref_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_errfile, ptr %err_file)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3
p3:
  %r3 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_metric, ptr %metric_s)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %p4
p4:
  %r4 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_crop, ptr %crop_s)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_req, label %p4_ok
p4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_er = icmp eq i8 %c0, 0
  %bad_per = or i1 %isf, %isemp_er
  br i1 %bad_per, label %bad_req, label %st_pos
st_pos:
  %np64 = sext i32 %npos to i64
  %pp = getelementptr ptr, ptr %pos_files, i64 %np64
  store ptr %arg, ptr %pp, align 8
  %npos1 = add i32 %npos, 1
  br label %anext
anext:
  %npos_n = phi i32 [ %npos, %p1_ok ], [ %npos, %p2_ok ], [ %npos, %p3_ok ], [ %npos, %p4_ok ], [ %npos1, %st_pos ]
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @lml_free(ptr %pos_files)
  call void @pbrt_err(ptr @s_e_err_need)
  ret i32 1

chk_req:
  %rf = load ptr, ptr %ref_file, align 8
  %nr = icmp eq ptr %rf, null
  %ni = icmp sle i32 %npos, 0
  %bad = or i1 %nr, %ni
  br i1 %bad, label %bad_req, label %chk_m

chk_m:
  %ms = load ptr, ptr %metric_s, align 8
  %m0 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_e_mae)
  %m1 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_e_mse)
  %m2 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_e_mrse)
  %b0 = icmp ne i32 %m0, 0
  %b1 = icmp ne i32 %m1, 0
  %b2 = icmp ne i32 %m2, 0
  %mid0 = select i1 %b2, i32 2, i32 -1
  %mid1 = select i1 %b1, i32 1, i32 %mid0
  %mid = select i1 %b0, i32 0, i32 %mid1
  %bad_m = icmp slt i32 %mid, 0
  br i1 %bad_m, label %bad_req, label %parse_cr

parse_cr:
  %csp = load ptr, ptr %crop_s, align 8
  %has_cr = icmp ne ptr %csp, null
  br i1 %has_cr, label %do_cr, label %res_files
do_cr:
  %cok = call i32 @imgtool_parse_csv_i32s(ptr %csp, ptr %cw0, i32 4)
  %cgood = icmp ne i32 %cok, 0
  br i1 %cgood, label %fix_cr, label %bad_req
fix_cr:
  %x0_v = load i32, ptr %cw0, align 4
  %x1_v0 = load i32, ptr %cw1, align 4
  %y0_v = load i32, ptr %cw2, align 4
  %y1_v0 = load i32, ptr %cw3, align 4
  %x1n = icmp slt i32 %x1_v0, 0
  %x1d = sub i32 %x0_v, %x1_v0
  %x1_v = select i1 %x1n, i32 %x1d, i32 %x1_v0
  %y1n = icmp slt i32 %y1_v0, 0
  %y1d = sub i32 %y0_v, %y1_v0
  %y1_v = select i1 %y1n, i32 %y1d, i32 %y1_v0
  store i32 %x1_v, ptr %cw1, align 4
  store i32 %y1_v, ptr %cw3, align 4
  br label %res_files

res_files:
  %is1 = icmp eq i32 %npos, 1
  br i1 %is1, label %do_pfx, label %use_pos
do_pfx:
  %p0 = load ptr, ptr %pos_files, align 8
  %mcnt = call i32 @imgtool_matching_filenames(ptr %p0, ptr %matched)
  %mlist = load ptr, ptr %matched, align 8
  %has_m = icmp sgt i32 %mcnt, 0
  br i1 %has_m, label %rd_ref, label %no_m
no_m:
  call void @lml_free(ptr %pos_files)
  call void @pbrt_err(ptr @s_e_no_match)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
use_pos:
  br label %rd_ref

rd_ref:
  %files = phi ptr [ %mlist, %do_pfx ], [ %pos_files, %use_pos ]
  %nfiles = phi i32 [ %mcnt, %do_pfx ], [ %npos, %use_pos ]
  %owned = phi i1 [ true, %do_pfx ], [ false, %use_pos ]
  %rok = call i32 @imgtool_read_image_meta(ptr %rf, ptr %ref_img, ptr %ref_meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %maybe_cr_ref, label %fail_rref
fail_rref:
  call void @pbrt_err(ptr @s_e_read)
  call void @pbrt_err(ptr %rf)
  call void @pbrt_err(ptr @s_e_nl)
  br label %free_owned_err

maybe_cr_ref:
  %ref_cs_p = getelementptr %struct.ImgMeta, ptr %ref_meta, i64 0, i32 0
  %ref_cs = load i32, ptr %ref_cs_p, align 4
  %cx0 = load i32, ptr %cw0, align 4
  %cy0 = load i32, ptr %cw2, align 4
  %cx1 = load i32, ptr %cw1, align 4
  %cy1 = load i32, ptr %cw3, align 4
  %do_crop = add i1 %has_cr, false
  br i1 %do_crop, label %cr_ref, label %prep_welford
cr_ref:
  %crk = call i32 @imgtool_image_crop(ptr %ref_img, ptr %tmp_img, i32 %cx0, i32 %cy0, i32 %cx1, i32 %cy1)
  %crk_ok = icmp ne i32 %crk, 0
  br i1 %crk_ok, label %cr_ref_ok, label %cr_ref_fail
cr_ref_fail:
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_compat)
  br label %free_owned_err
cr_ref_ok:
  call void @lml_img_free(ptr %ref_img)
  %v_cr = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %v_cr, ptr %ref_img, align 8
  br label %prep_welford

prep_welford:
  %rwp = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 0
  %rhp = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 1
  %rcp = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 2
  %rw = load i32, ptr %rwp, align 4
  %rh = load i32, ptr %rhp, align 4
  %rc = load i32, ptr %rcp, align 4
  %rc_gt64 = icmp sgt i32 %rc, 64
  br i1 %rc_gt64, label %fail_err_ch64, label %alloc_welford
fail_err_ch64:
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_ch64)
  br label %free_owned_err
alloc_welford:
  %rw64 = sext i32 %rw to i64
  %rh64 = sext i32 %rh to i64
  %rc64 = sext i32 %rc to i64
  %w0_ov = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %rw64, i64 %rh64)
  %n_ent0 = extractvalue { i64, i1 } %w0_ov, 0
  %w0_b = extractvalue { i64, i1 } %w0_ov, 1
  %w1_ov = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %n_ent0, i64 %rc64)
  %n_ent = extractvalue { i64, i1 } %w1_ov, 0
  %w1_b = extractvalue { i64, i1 } %w1_ov, 1
  %w2_ov = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %n_ent, i64 24)
  %wbytes = extractvalue { i64, i1 } %w2_ov, 0
  %w2_b = extractvalue { i64, i1 } %w2_ov, 1
  %wb0 = or i1 %w0_b, %w1_b
  %wb_ov = or i1 %wb0, %w2_b
  br i1 %wb_ov, label %fail_warr_oom, label %do_alloc_warr
do_alloc_warr:
  %warr = call ptr @lml_alloc_zero(i64 %wbytes)
  %warr_null = icmp eq ptr %warr, null
  br i1 %warr_null, label %fail_warr_oom, label %floop
fail_warr_oom:
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_alloc)
  br label %free_owned_err

floop:
  %fi = phi i32 [ 0, %do_alloc_warr ], [ %fi1, %fnext ]
  %sum_err = phi double [ 0.0, %do_alloc_warr ], [ %sum_e_n, %fnext ]
  %fd = icmp sge i32 %fi, %nfiles
  br i1 %fd, label %finish_err, label %load_f

load_f:
  %fi64 = sext i32 %fi to i64
  %fp = getelementptr ptr, ptr %files, i64 %fi64
  %fn = load ptr, ptr %fp, align 8
  %fok = call i32 @imgtool_read_image_meta(ptr %fn, ptr %cur_img, ptr %meta)
  %fg = icmp ne i32 %fok, 0
  br i1 %fg, label %maybe_cr_f, label %fail_read_f
fail_read_f:
  call void @lml_free(ptr %warr)
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_read)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_e_nl)
  br label %free_owned_err

maybe_cr_f:
  br i1 %do_crop, label %cr_f, label %chk_compat_f
cr_f:
  %crk2 = call i32 @imgtool_image_crop(ptr %cur_img, ptr %tmp_img, i32 %cx0, i32 %cy0, i32 %cx1, i32 %cy1)
  %crk2_ok = icmp ne i32 %crk2, 0
  br i1 %crk2_ok, label %cr_f_ok, label %compat_f_fail
cr_f_ok:
  call void @lml_img_free(ptr %cur_img)
  %v_cr2 = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %v_cr2, ptr %cur_img, align 8
  br label %chk_compat_f

chk_compat_f:
  %cwp = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 0
  %chp = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 1
  %ccp = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 2
  %cw = load i32, ptr %cwp, align 4
  %ch_i = load i32, ptr %chp, align 4
  %cc_i = load i32, ptr %ccp, align 4
  %ew_f = icmp eq i32 %cw, %rw
  %eh_f = icmp eq i32 %ch_i, %rh
  %ec_f = icmp eq i32 %cc_i, %rc
  %ewh_f = and i1 %ew_f, %eh_f
  %compat_f = and i1 %ewh_f, %ec_f
  br i1 %compat_f, label %chk_cs_f, label %compat_f_fail

chk_cs_f:
  %fcs_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %fcs = load i32, ptr %fcs_p, align 4
  %fcs_ok = call i32 @imgtool_cs_compat(i32 %fcs, i32 %ref_cs)
  %fcs_good = icmp ne i32 %fcs_ok, 0
  br i1 %fcs_good, label %eval_f, label %cs_f_fail

cs_f_fail:
  call void @lml_img_free(ptr %cur_img)
  call void @lml_free(ptr %warr)
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_cs_mis)
  br label %free_owned_err

compat_f_fail:
  call void @lml_img_free(ptr %cur_img)
  call void @lml_free(ptr %warr)
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_compat)
  br label %free_owned_err

eval_f:
  %ev = call float @imgtool_image_diff_metric(ptr %cur_img, ptr %ref_img, i32 %mid, ptr null, ptr null)
  %evd = fpext float %ev to double
  %sum_e_n = fadd double %sum_err, %evd
  br label %wy
wy:
  %y = phi i32 [ 0, %eval_f ], [ %y1, %wyn ]
  %yd = icmp sge i32 %y, %rh
  br i1 %yd, label %free_cur, label %wx
wx:
  %x = phi i32 [ 0, %wy ], [ %x1, %wxn ]
  %xd = icmp sge i32 %x, %rw
  br i1 %xd, label %wyn, label %wc
wc:
  %c = phi i32 [ 0, %wx ], [ %c1, %w_push ]
  %v = call float @lml_img_get_channel(ptr %cur_img, i32 %x, i32 %y, i32 %c, i32 1)
  %is_mrse = icmp eq i32 %mid, 2
  br i1 %is_mrse, label %w_mrse, label %w_plain
w_mrse:
  %vr = call float @lml_img_get_channel(ptr %ref_img, i32 %x, i32 %y, i32 %c, i32 1)
  %den = fadd float 0x3F847AE140000000, %vr
  %v_rel = fdiv float %v, %den
  br label %w_push
w_plain:
  br label %w_push
w_push:
  %wv_f = phi float [ %v_rel, %w_mrse ], [ %v, %w_plain ]
  %wv_d = fpext float %wv_f to double
  %y64 = sext i32 %y to i64
  %x64 = sext i32 %x to i64
  %c64 = sext i32 %c to i64
  %yw = mul i64 %y64, %rw64
  %px = add i64 %yw, %x64
  %pc = mul i64 %px, %rc64
  %idx_w = add i64 %pc, %c64
  %wp = getelementptr %struct.Welford, ptr %warr, i64 %idx_w
  call void @welford_add(ptr %wp, double %wv_d)
  %c1 = add i32 %c, 1
  %cm = icmp slt i32 %c1, %rc
  br i1 %cm, label %wc, label %wxn
wxn:
  %x1 = add i32 %x, 1
  br label %wx
wyn:
  %y1 = add i32 %y, 1
  br label %wy

free_cur:
  call void @lml_img_free(ptr %cur_img)
  br label %fnext

fnext:
  %fi1 = add i32 %fi, 1
  br label %floop

finish_err:
  ; Match pbrt-v4: sumError / (N - 1) when N > 1, else sumError / 1
  %gt1 = icmp sgt i32 %nfiles, 1
  %nfm1 = sub i32 %nfiles, 1
  %denom_i = select i1 %gt1, i32 %nfm1, i32 1
  %denom_d = sitofp i32 %denom_i to double
  %est = fdiv double %sum_err, %denom_d

  call void @lml_buf_init(ptr %buf)
  %mstr0 = select i1 %b2, ptr @s_e_mrse, ptr @s_e_mse
  %mstr = select i1 %b0, ptr @s_e_mae, ptr %mstr0
  %p_a = call i32 @lml_buf_push_cstr(ptr %buf, ptr %mstr)
  %p_b = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_est)
  call void @imgtool_fmt_f64_general(ptr %buf, double %est, i32 9)
  %p_c = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_nl)
  %bdp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %blp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %bdata = load ptr, ptr %bdp, align 8
  %blen = load i32, ptr %blp, align 4
  call void @lml_stdout_write(ptr %bdata, i32 %blen)
  call void @lml_buf_free(ptr %buf)

  ; Optional --errorfile
  %efp = load ptr, ptr %err_file, align 8
  %want_ef = icmp ne ptr %efp, null
  br i1 %want_ef, label %build_eimg, label %clean_ok

build_eimg:
  %eok = call i32 @lml_img_init(ptr %err_img, i32 %rw, i32 %rh, i32 1, i32 2, i32 0)
  %eg = icmp ne i32 %eok, 0
  br i1 %eg, label %build_eimg_ok, label %build_eimg_fail
build_eimg_fail:
  call void @lml_free(ptr %warr)
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_alloc)
  br label %free_owned_err
build_eimg_ok:
  %rcf = sitofp i32 %rc to float
  br label %ey
ey:
  %y_e = phi i32 [ 0, %build_eimg_ok ], [ %y_e1, %eyn ]
  %yed = icmp sge i32 %y_e, %rh
  br i1 %yed, label %wr_ef, label %ex
ex:
  %x_e = phi i32 [ 0, %ey ], [ %x_e1, %exn ]
  %xed = icmp sge i32 %x_e, %rw
  br i1 %xed, label %eyn, label %ec
ec:
  %c_e = phi i32 [ 0, %ex ], [ %c_e1, %ec ]
  %vs_e = phi double [ 0.0, %ex ], [ %vs_e1, %ec ]
  %ye64 = sext i32 %y_e to i64
  %xe64 = sext i32 %x_e to i64
  %ce64 = sext i32 %c_e to i64
  %ywe = mul i64 %ye64, %rw64
  %pxe = add i64 %ywe, %xe64
  %pce = mul i64 %pxe, %rc64
  %idxe = add i64 %pce, %ce64
  %wpe = getelementptr %struct.Welford, ptr %warr, i64 %idxe
  %pne = getelementptr %struct.Welford, ptr %wpe, i64 0, i32 0
  %pse = getelementptr %struct.Welford, ptr %wpe, i64 0, i32 2
  %ne = load i64, ptr %pne, align 8
  %se = load double, ptr %pse, align 8
  %gt1_e = icmp sgt i64 %ne, 1
  %nem1 = sub i64 %ne, 1
  %nem1_d = sitofp i64 %nem1 to double
  %var0 = fdiv double %se, %nem1_d
  %var = select i1 %gt1_e, double %var0, double 0.0
  %vs_e1 = fadd double %vs_e, %var
  %c_e1 = add i32 %c_e, 1
  %cem = icmp slt i32 %c_e1, %rc
  br i1 %cem, label %ec, label %st_e
st_e:
  %vsf = fptrunc double %vs_e1 to float
  %vavg = fdiv float %vsf, %rcf
  call void @lml_img_set_channel(ptr %err_img, i32 %x_e, i32 %y_e, i32 0, float %vavg)
  br label %exn
exn:
  %x_e1 = add i32 %x_e, 1
  br label %ex
eyn:
  %y_e1 = add i32 %y_e, 1
  br label %ey

wr_ef:
  %wok = call i32 @imgtool_write_image_cs(ptr %efp, ptr %err_img, i32 0)
  call void @lml_img_free(ptr %err_img)
  %w_bad = icmp eq i32 %wok, 0
  br i1 %w_bad, label %wr_ef_fail, label %clean_ok
wr_ef_fail:
  call void @lml_free(ptr %warr)
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %efp)
  call void @pbrt_err(ptr @s_e_nl)
  br label %free_owned_err

clean_ok:
  call void @lml_free(ptr %warr)
  call void @lml_img_free(ptr %ref_img)
  br i1 %owned, label %fo_ok, label %ret0
fo_ok:
  %oi = phi i32 [ 0, %clean_ok ], [ %oi1, %fo_ok ]
  %oi64 = sext i32 %oi to i64
  %op = getelementptr ptr, ptr %files, i64 %oi64
  %os = load ptr, ptr %op, align 8
  call void @lml_free(ptr %os)
  %oi1 = add i32 %oi, 1
  %om = icmp slt i32 %oi1, %nfiles
  br i1 %om, label %fo_ok, label %fo_arr
fo_arr:
  call void @lml_free(ptr %files)
  br label %ret0
ret0:
  call void @lml_free(ptr %pos_files)
  ret i32 0

free_owned_err:
  br i1 %owned, label %fo_e, label %ret1
fo_e:
  %ei = phi i32 [ 0, %free_owned_err ], [ %ei1, %fo_e ]
  %ei64 = sext i32 %ei to i64
  %ep = getelementptr ptr, ptr %files, i64 %ei64
  %es = load ptr, ptr %ep, align 8
  call void @lml_free(ptr %es)
  %ei1 = add i32 %ei, 1
  %em = icmp slt i32 %ei1, %nfiles
  br i1 %em, label %fo_e, label %fo_earr
fo_earr:
  call void @lml_free(ptr %files)
  br label %ret1
ret1:
  call void @lml_free(ptr %pos_files)
  ret i32 1
}

; ============================================================================
; 11. imgtool falsecolor [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_falsecolor(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %out_file = alloca ptr, align 8
  %pm = alloca i32, align 4
  %ramp = alloca i32, align 4
  %maxv = alloca float, align 4
  %img = alloca %struct.PbrtImage, align 8
  %out_im = alloca %struct.PbrtImage, align 8

  store ptr null, ptr %in_file, align 8
  store ptr null, ptr %out_file, align 8
  store i32 0, ptr %pm, align 4
  store i32 0, ptr %ramp, align 4
  store float 0xFFF0000000000000, ptr %maxv, align 4 ; -Inf
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_pm, ptr %pm)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3
p3:
  %r3 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_ramp, ptr %ramp)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %p4
p4:
  %r4 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_maxv, ptr %maxv)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_req, label %p4_ok
p4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_fc = icmp eq i8 %c0, 0
  %bad_pfc = or i1 %isf, %isemp_fc
  br i1 %bad_pfc, label %bad_req, label %chk_in_fc
chk_in_fc:
  %cur_fc = load ptr, ptr %in_file, align 8
  %emp_fc = icmp eq ptr %cur_fc, null
  br i1 %emp_fc, label %st_in, label %bad_req
st_in:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_e_fc_need)
  ret i32 1

chk_req:
  %inf = load ptr, ptr %in_file, align 8
  %outf = load ptr, ptr %out_file, align 8
  %rv = load i32, ptr %ramp, align 4
  %is_ramp = icmp ne i32 %rv, 0
  %no_o = icmp eq ptr %outf, null
  %no_i = icmp eq ptr %inf, null
  %not_r = xor i1 %is_ramp, true
  %need_i = and i1 %not_r, %no_i
  %bad = or i1 %no_o, %need_i
  br i1 %bad, label %bad_req, label %prep_src

prep_src:
  br i1 %is_ramp, label %mk_ramp, label %rd_src
mk_ramp:
  %rok0 = call i32 @lml_img_init(ptr %img, i32 10, i32 300, i32 1, i32 2, i32 0)
  %rg0 = icmp ne i32 %rok0, 0
  br i1 %rg0, label %ry, label %fc_oom0
fc_oom0:
  call void @pbrt_err(ptr @s_e_alloc)
  ret i32 1
ry:
  %y = phi i32 [ 0, %mk_ramp ], [ %y1, %ryn ]
  %yd = icmp sge i32 %y, 300
  br i1 %yd, label %find_max, label %rx
rx:
  %x = phi i32 [ 0, %ry ], [ %x1, %rx ]
  %ym = sub i32 299, %y
  %ymf = sitofp i32 %ym to float
  %val = fdiv float %ymf, 299.0
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %val)
  %x1 = add i32 %x, 1
  %xm = icmp slt i32 %x1, 10
  br i1 %xm, label %rx, label %ryn
ryn:
  %y1 = add i32 %y, 1
  br label %ry

rd_src:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %img, ptr null)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %find_max, label %bad_req

find_max:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %chp, align 4
  %chf = sitofp i32 %ch to float
  %mv0 = load float, ptr %maxv, align 4
  %auto_m = fcmp oeq float %mv0, 0xFFF0000000000000
  br i1 %auto_m, label %my, label %gen_out

my:
  %y_m = phi i32 [ 0, %find_max ], [ %y_m1, %myn ]
  %mx = phi float [ 0xFFF0000000000000, %find_max ], [ %mx_x, %myn ]
  %myd = icmp sge i32 %y_m, %h
  br i1 %myd, label %gen_out, label %mx_l
mx_l:
  %x_m = phi i32 [ 0, %my ], [ %x_m1, %mxn ]
  %mx_c = phi float [ %mx, %my ], [ %mx_n, %mxn ]
  %mxd = icmp sge i32 %x_m, %w
  br i1 %mxd, label %myn, label %mc
mc:
  %c_m = phi i32 [ 0, %mx_l ], [ %c_m1, %mc ]
  %s_m = phi float [ 0.0, %mx_l ], [ %s_m1, %mc ]
  %v_m = call float @lml_img_get_channel(ptr %img, i32 %x_m, i32 %y_m, i32 %c_m, i32 1)
  %s_m1 = fadd float %s_m, %v_m
  %c_m1 = add i32 %c_m, 1
  %mcm = icmp slt i32 %c_m1, %ch
  br i1 %mcm, label %mc, label %mxn
mxn:
  %avg_m = fdiv float %s_m1, %chf
  %a_m = call float @llvm.fabs.f32(float %avg_m)
  %gt_m = fcmp ogt float %a_m, %mx_c
  %mx_n = select i1 %gt_m, float %a_m, float %mx_c
  %x_m1 = add i32 %x_m, 1
  br label %mx_l
myn:
  %mx_x = phi float [ %mx_c, %mx_l ]
  %y_m1 = add i32 %y_m, 1
  br label %my

gen_out:
  %max_val = phi float [ %mv0, %find_max ], [ %mx, %my ]
  %ook = call i32 @lml_img_init(ptr %out_im, i32 %w, i32 %h, i32 3, i32 1, i32 0)
  %og = icmp ne i32 %ook, 0
  br i1 %og, label %gen_out_ok, label %fc_oom1
fc_oom1:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_e_alloc)
  ret i32 1
gen_out_ok:
  %pmv = load i32, ptr %pm, align 4
  %is_pm = icmp ne i32 %pmv, 0
  br label %oy
oy:
  %yo = phi i32 [ 0, %gen_out_ok ], [ %yo1, %oyn ]
  %yod = icmp sge i32 %yo, %h
  br i1 %yod, label %wr_fc, label %ox
ox:
  %xo = phi i32 [ 0, %oy ], [ %xo1, %oxn ]
  %xod = icmp sge i32 %xo, %w
  br i1 %xod, label %oyn, label %oc
oc:
  %co = phi i32 [ 0, %ox ], [ %co1, %oc ]
  %so = phi float [ 0.0, %ox ], [ %so1, %oc ]
  %vo = call float @lml_img_get_channel(ptr %img, i32 %xo, i32 %yo, i32 %co, i32 1)
  %so1 = fadd float %so, %vo
  %co1 = add i32 %co, 1
  %ocm = icmp slt i32 %co1, %ch
  br i1 %ocm, label %oc, label %map_col
map_col:
  %avgo = fdiv float %so1, %chf
  %mv_ok = fcmp ogt float %max_val, 0.0
  %rel0 = fdiv float %avgo, %max_val
  %rel1 = select i1 %mv_ok, float %rel0, float 0.0
  %rel_nan = fcmp uno float %rel1, %rel1
  %rel = select i1 %rel_nan, float 0.0, float %rel1
  br i1 %is_pm, label %col_pm, label %col_vir
col_pm:
  %pos_r = fcmp ogt float %rel, 0.0
  %arel = call float @llvm.fabs.f32(float %rel)
  %rr_pm = select i1 %pos_r, float 0.0, float %arel
  %rg_pm = select i1 %pos_r, float %rel, float 0.0
  br label %st_col
col_vir:
  %rcl = call float @pbrt_clampf(float %rel, float 0.0, float 1.0)
  %fidx = fmul float %rcl, 256.0
  %idx0 = fptosi float %fidx to i32
  %lt0 = icmp slt i32 %idx0, 0
  %idx1 = select i1 %lt0, i32 0, i32 %idx0
  %gt255 = icmp sgt i32 %idx1, 255
  %vidx = select i1 %gt255, i32 255, i32 %idx1
  %vidx64 = sext i32 %vidx to i64
  %o0 = mul i64 %vidx64, 3
  %o1 = add i64 %o0, 1
  %o2 = add i64 %o0, 2
  %vrp = getelementptr [768 x float], ptr @g_viridis_rgb, i64 0, i64 %o0
  %vgp = getelementptr [768 x float], ptr @g_viridis_rgb, i64 0, i64 %o1
  %vbp = getelementptr [768 x float], ptr @g_viridis_rgb, i64 0, i64 %o2
  %rr_v = load float, ptr %vrp, align 4
  %rg_v = load float, ptr %vgp, align 4
  %rb_v = load float, ptr %vbp, align 4
  br label %st_col
st_col:
  %sr = phi float [ %rr_pm, %col_pm ], [ %rr_v, %col_vir ]
  %sg = phi float [ %rg_pm, %col_pm ], [ %rg_v, %col_vir ]
  %sb = phi float [ 0.0, %col_pm ], [ %rb_v, %col_vir ]
  %lr = call float @lml_srgb_to_linear(float %sr)
  %lg = call float @lml_srgb_to_linear(float %sg)
  %lb = call float @lml_srgb_to_linear(float %sb)
  call void @lml_img_set_channel(ptr %out_im, i32 %xo, i32 %yo, i32 0, float %lr)
  call void @lml_img_set_channel(ptr %out_im, i32 %xo, i32 %yo, i32 1, float %lg)
  call void @lml_img_set_channel(ptr %out_im, i32 %xo, i32 %yo, i32 2, float %lb)
  br label %oxn
oxn:
  %xo1 = add i32 %xo, 1
  br label %ox
oyn:
  %yo1 = add i32 %yo, 1
  br label %oy

wr_fc:
  %wok = call i32 @imgtool_write_image_cs(ptr %outf, ptr %out_im, i32 1)
  call void @lml_img_free(ptr %img)
  call void @lml_img_free(ptr %out_im)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %fc_ok, label %fc_wf
fc_wf:
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
fc_ok:
  ret i32 0
}

; ============================================================================
; 12. imgtool scalenormalmap [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_scalenormalmap(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %out_file = alloca ptr, align 8
  %scale = alloca float, align 4
  %img = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8

  store ptr null, ptr %in_file, align 8
  store ptr null, ptr %out_file, align 8
  store float 1.0, ptr %scale, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop
aloop:
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk, label %p1
p1:
  %r1 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_scale, ptr %scale)
  %me_e1 = icmp slt i32 %r1, 0
  br i1 %me_e1, label %bad_r, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_outfile, ptr %out_file)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_r, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_sn = icmp eq i8 %c0, 0
  %bad_psn = or i1 %isf, %isemp_sn
  br i1 %bad_psn, label %bad_r, label %chk_in_sn
chk_in_sn:
  %cur_sn = load ptr, ptr %in_file, align 8
  %emp_sn = icmp eq ptr %cur_sn, null
  br i1 %emp_sn, label %st_in_sn, label %bad_r
st_in_sn:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

chk:
  %inf = load ptr, ptr %in_file, align 8
  %outf = load ptr, ptr %out_file, align 8
  %ni = icmp eq ptr %inf, null
  %no = icmp eq ptr %outf, null
  %bad = or i1 %ni, %no
  br i1 %bad, label %bad_r, label %rd
bad_r:
  call void @pbrt_err(ptr @s_e_sn_need)
  ret i32 1
rd:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %img, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %run, label %bad_r
run:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %snm_ch = load i32, ptr %chp, align 4
  %snm_ok3 = icmp sge i32 %snm_ch, 3
  br i1 %snm_ok3, label %snm_go, label %snm_bad
snm_bad:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_e_compat)
  ret i32 1
snm_go:
  %sc = load float, ptr %scale, align 4
  br label %yl
yl:
  %y = phi i32 [ 0, %snm_go ], [ %y1, %yn ]
  %yd = icmp sge i32 %y, %h
  br i1 %yd, label %wr, label %xl
xl:
  %x = phi i32 [ 0, %yl ], [ %x1, %xl ]
  %r0 = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %g0 = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %nx0 = call float @llvm.fmuladd.f32(float 2.0, float %r0, float -1.0)
  %ny0 = call float @llvm.fmuladd.f32(float 2.0, float %g0, float -1.0)
  %nx = fmul float %nx0, %sc
  %ny = fmul float %ny0, %sc
  %nx2 = fmul float %nx, %nx
  %ny2 = fmul float %ny, %ny
  %s2 = fadd float %nx2, %ny2
  %z2 = fsub float 1.0, %s2
  %nz = call float @lml_safe_sqrtf(float %z2)
  %or = call float @llvm.fmuladd.f32(float %nx, float 0.5, float 0.5)
  %og = call float @llvm.fmuladd.f32(float %ny, float 0.5, float 0.5)
  %ob = call float @llvm.fmuladd.f32(float %nz, float 0.5, float 0.5)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %or)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 1, float %og)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 2, float %ob)
  %x1 = add i32 %x, 1
  %xm = icmp slt i32 %x1, %w
  br i1 %xm, label %xl, label %yn
yn:
  %y1 = add i32 %y, 1
  br label %yl
wr:
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %img, ptr %meta)
  call void @lml_img_free(ptr %img)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %sn_ok, label %sn_wf
sn_wf:
  call void @pbrt_err(ptr @s_e_write)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_e_nl)
  ret i32 1
sn_ok:
  ret i32 0
}

; ============================================================================
; 13. imgtool makeemitters [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_makeemitters(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %ds = alloca i32, align 4
  %img = alloca %struct.PbrtImage, align 8
  %buf = alloca %struct.LmlByteBuf, align 8

  store ptr null, ptr %in_file, align 8
  store i32 1, ptr %ds, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop
aloop:
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %chk, label %p1
p1:
  %r1 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_e_ds, ptr %ds)
  %me_e1 = icmp slt i32 %r1, 0
  br i1 %me_e1, label %bad_r, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_me = icmp eq i8 %c0, 0
  %bad_pme = or i1 %isf, %isemp_me
  br i1 %bad_pme, label %bad_r, label %chk_in_me
chk_in_me:
  %cur_me = load ptr, ptr %in_file, align 8
  %emp_me = icmp eq ptr %cur_me, null
  br i1 %emp_me, label %st_in_me, label %bad_r
st_in_me:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

chk:
  %inf = load ptr, ptr %in_file, align 8
  %ds_chk = load i32, ptr %ds, align 4
  %ni = icmp eq ptr %inf, null
  %bad_ds = icmp sle i32 %ds_chk, 0
  %bad_me = or i1 %ni, %bad_ds
  br i1 %bad_me, label %bad_r, label %rd
bad_r:
  call void @pbrt_err(ptr @s_e_me_need)
  ret i32 1
rd:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %img, ptr null)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %emit, label %bad_r

emit:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %me_ch = load i32, ptr %chp, align 4
  %me_ok3 = icmp sge i32 %me_ch, 3
  br i1 %me_ok3, label %me_go, label %me_bad
me_bad:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_e_compat)
  ret i32 1
me_go:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %wm1 = sub i32 %w, 1
  %hm1 = sub i32 %h, 1
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %aspect = fdiv float %wf, %hf
  %hasp = fmul float %aspect, 0.5
  %rate = load i32, ptr %ds, align 4
  %rate64 = sext i32 %rate to i64
  %ratef = sitofp i32 %rate to float
  %r2f = fmul float %ratef, %ratef

  call void @lml_buf_init(ptr %buf)
  %h0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_me_hdr)
  %bdp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %blp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  br label %yl
yl:
  %y = phi i64 [ 0, %me_go ], [ %y1, %yn ]
  %yd = icmp sge i64 %y, %h64
  br i1 %yd, label %fin, label %yl_prep
yl_prep:
  %rem_y = sub i64 %h64, %y
  %ry_lt = icmp slt i64 %rate64, %rem_y
  %dy_in = select i1 %ry_lt, i64 %rate64, i64 %rem_y
  %dy_ex = sub i64 %rate64, %dy_in
  %has_dy_ex = icmp sgt i64 %dy_ex, 0
  %dy_exf = sitofp i64 %dy_ex to float
  br label %xl
xl:
  %x = phi i64 [ 0, %yl_prep ], [ %x1, %xn ]
  %xd = icmp sge i64 %x, %w64
  br i1 %xd, label %yn, label %xl_prep
xl_prep:
  %rem_x = sub i64 %w64, %x
  %rx_lt = icmp slt i64 %rate64, %rem_x
  %dx_in = select i1 %rx_lt, i64 %rate64, i64 %rem_x
  %dx_ex = sub i64 %rate64, %dx_in
  %has_dx_ex = icmp sgt i64 %dx_ex, 0
  %dx_exf = sitofp i64 %dx_ex to float
  br label %dy_l
dy_l:
  %dy = phi i64 [ 0, %xl_prep ], [ %dy1, %dy_n ]
  %sr = phi float [ 0.0, %xl_prep ], [ %sr_dy, %dy_n ]
  %sg = phi float [ 0.0, %xl_prep ], [ %sg_dy, %dy_n ]
  %sb = phi float [ 0.0, %xl_prep ], [ %sb_dy, %dy_n ]
  %dyd = icmp sge i64 %dy, %dy_in
  br i1 %dyd, label %chk_dy_ex, label %dy_row_prep
dy_row_prep:
  %py64 = add i64 %y, %dy
  %py = trunc i64 %py64 to i32
  br label %dx_l
dx_l:
  %dx = phi i64 [ 0, %dy_row_prep ], [ %dx1, %dx_l ]
  %sr_c = phi float [ %sr, %dy_row_prep ], [ %sr_a, %dx_l ]
  %sg_c = phi float [ %sg, %dy_row_prep ], [ %sg_a, %dx_l ]
  %sb_c = phi float [ %sb, %dy_row_prep ], [ %sb_a, %dx_l ]
  %px64 = add i64 %x, %dx
  %px = trunc i64 %px64 to i32
  %pr = call float @lml_img_get_channel(ptr %img, i32 %px, i32 %py, i32 0, i32 1)
  %pg = call float @lml_img_get_channel(ptr %img, i32 %px, i32 %py, i32 1, i32 1)
  %pb = call float @lml_img_get_channel(ptr %img, i32 %px, i32 %py, i32 2, i32 1)
  %sr_a = fadd float %sr_c, %pr
  %sg_a = fadd float %sg_c, %pg
  %sb_a = fadd float %sb_c, %pb
  %dx1 = add i64 %dx, 1
  %dxm = icmp slt i64 %dx1, %dx_in
  br i1 %dxm, label %dx_l, label %chk_dx_ex
chk_dx_ex:
  ; Clamped X tail (px >= w, py < h): repeats edge pixel (w-1, py) dx_ex times
  br i1 %has_dx_ex, label %add_dx_ex, label %dy_n
add_dx_ex:
  %er_x = call float @lml_img_get_channel(ptr %img, i32 %wm1, i32 %py, i32 0, i32 1)
  %eg_x = call float @lml_img_get_channel(ptr %img, i32 %wm1, i32 %py, i32 1, i32 1)
  %eb_x = call float @lml_img_get_channel(ptr %img, i32 %wm1, i32 %py, i32 2, i32 1)
  %sr_ex = call float @llvm.fmuladd.f32(float %er_x, float %dx_exf, float %sr_a)
  %sg_ex = call float @llvm.fmuladd.f32(float %eg_x, float %dx_exf, float %sg_a)
  %sb_ex = call float @llvm.fmuladd.f32(float %eb_x, float %dx_exf, float %sb_a)
  br label %dy_n
dy_n:
  %sr_dy = phi float [ %sr_a, %chk_dx_ex ], [ %sr_ex, %add_dx_ex ]
  %sg_dy = phi float [ %sg_a, %chk_dx_ex ], [ %sg_ex, %add_dx_ex ]
  %sb_dy = phi float [ %sb_a, %chk_dx_ex ], [ %sb_ex, %add_dx_ex ]
  %dy1 = add i64 %dy, 1
  br label %dy_l

chk_dy_ex:
  ; Clamped Y tail (py >= h, px < w): repeats bottom-row pixels (x+dx, h-1) dy_ex times
  br i1 %has_dy_ex, label %dy_ex_l, label %emit_q
dy_ex_l:
  %dxe = phi i64 [ 0, %chk_dy_ex ], [ %dxe1, %dy_ex_l ]
  %sre = phi float [ %sr, %chk_dy_ex ], [ %sre1, %dy_ex_l ]
  %sge = phi float [ %sg, %chk_dy_ex ], [ %sge1, %dy_ex_l ]
  %sbe = phi float [ %sb, %chk_dy_ex ], [ %sbe1, %dy_ex_l ]
  %pxe64 = add i64 %x, %dxe
  %pxe = trunc i64 %pxe64 to i32
  %er_y = call float @lml_img_get_channel(ptr %img, i32 %pxe, i32 %hm1, i32 0, i32 1)
  %eg_y = call float @lml_img_get_channel(ptr %img, i32 %pxe, i32 %hm1, i32 1, i32 1)
  %eb_y = call float @lml_img_get_channel(ptr %img, i32 %pxe, i32 %hm1, i32 2, i32 1)
  %sre1 = call float @llvm.fmuladd.f32(float %er_y, float %dy_exf, float %sre)
  %sge1 = call float @llvm.fmuladd.f32(float %eg_y, float %dy_exf, float %sge)
  %sbe1 = call float @llvm.fmuladd.f32(float %eb_y, float %dy_exf, float %sbe)
  %dxe1 = add i64 %dxe, 1
  %dxem = icmp slt i64 %dxe1, %dx_in
  br i1 %dxem, label %dy_ex_l, label %emit_q

emit_q:
  %sr_f = phi float [ %sr, %chk_dy_ex ], [ %sre1, %dy_ex_l ]
  %sg_f = phi float [ %sg, %chk_dy_ex ], [ %sge1, %dy_ex_l ]
  %sb_f = phi float [ %sb, %chk_dy_ex ], [ %sbe1, %dy_ex_l ]
  %ar = fdiv float %sr_f, %r2f
  %ag = fdiv float %sg_f, %r2f
  %ab = fdiv float %sb_f, %r2f
  %ard = fpext float %ar to double
  %agd = fpext float %ag to double
  %abd = fpext float %ab to double
  %e0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_me_ls)
  call void @lml_fmt_f64(ptr %buf, double %ard, i32 6)
  %e1 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  call void @lml_fmt_f64(ptr %buf, double %agd, i32 6)
  %e2 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  call void @lml_fmt_f64(ptr %buf, double %abd, i32 6)
  %e3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_brk_nl)

  %xf = sitofp i64 %x to float
  %yf = sitofp i64 %y to float
  %xp = add i64 %x, %rate64
  %xpgt = icmp sgt i64 %xp, %w64
  %x1i = select i1 %xpgt, i64 %w64, i64 %xp
  %yp = add i64 %y, %rate64
  %ypgt = icmp sgt i64 %yp, %h64
  %y1i = select i1 %ypgt, i64 %h64, i64 %yp
  %x1f = sitofp i64 %x1i to float
  %y1f = sitofp i64 %y1i to float

  %fx0a = fdiv float %xf, %wf
  %fx0b = fsub float 1.0, %fx0a
  %fx0c = fmul float %aspect, %fx0b
  %fx0 = fsub float %fx0c, %hasp
  %fx1a = fdiv float %x1f, %wf
  %fx1b = fsub float 1.0, %fx1a
  %fx1c = fmul float %aspect, %fx1b
  %fx1 = fsub float %fx1c, %hasp
  %fy0a = fdiv float %yf, %hf
  %fy0 = fsub float 1.0, %fy0a
  %fy1a = fdiv float %y1f, %hf
  %fy1 = fsub float 1.0, %fy1a

  %dx0 = fpext float %fx0 to double
  %dx1d = fpext float %fx1 to double
  %dy0 = fpext float %fy0 to double
  %dy1d = fpext float %fy1 to double
  %q0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_me_sh)
  call void @lml_fmt_f64(ptr %buf, double %dx0, i32 6)
  %q1 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  call void @lml_fmt_f64(ptr %buf, double %dy0, i32 6)
  %q2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_z_sp)
  call void @lml_fmt_f64(ptr %buf, double %dx1d, i32 6)
  %q3 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  call void @lml_fmt_f64(ptr %buf, double %dy0, i32 6)
  %q4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_z_sp)
  call void @lml_fmt_f64(ptr %buf, double %dx0, i32 6)
  %q5 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  call void @lml_fmt_f64(ptr %buf, double %dy1d, i32 6)
  %q6 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_z_sp)
  call void @lml_fmt_f64(ptr %buf, double %dx1d, i32 6)
  %q7 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  call void @lml_fmt_f64(ptr %buf, double %dy1d, i32 6)
  %q8 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_z_end)

  %bl = load i32, ptr %blp, align 4
  %big = icmp sge i32 %bl, 65536
  br i1 %big, label %fl, label %xn
fl:
  %bd = load ptr, ptr %bdp, align 8
  call void @lml_stdout_write(ptr %bd, i32 %bl)
  store i32 0, ptr %blp, align 4
  br label %xn
xn:
  %x1 = add i64 %x, %rate64
  br label %xl
yn:
  %y1 = add i64 %y, %rate64
  br label %yl

fin:
  %fe = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_e_me_end)
  %bd2 = load ptr, ptr %bdp, align 8
  %bl2 = load i32, ptr %blp, align 4
  call void @lml_stdout_write(ptr %bd2, i32 %bl2)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  ret i32 0
}
