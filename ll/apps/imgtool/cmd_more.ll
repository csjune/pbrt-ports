; apps/imgtool/cmd_more.ll -- Remaining CPU imgtool subcommands matching pbrt-v4:
;   assemble, splitn, noisybit (+ exact pbrt-v4 ErfInv & SampleNormal).

%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtRNG = type { i64, i64 }
%struct.ImgMeta = type {
  i32, i32, i32, i32, i32, i32, i32, i32, i32,
  i32, float, i32, i32, i32, float, [8 x float]
}

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)

declare void @pbrt_err(ptr)
declare void @lml_stderr_write(ptr, i32)
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f32_fixed(ptr, float, i32)
declare void @lml_rng_init_default(ptr)
declare float @lml_rng_uniform_f32(ptr)

declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @lml_logf(float)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @pbrt_image_read(ptr, ptr)

declare i32 @imgtool_read_image_meta(ptr, ptr, ptr)
declare i32 @imgtool_write_image_exr_meta(ptr, ptr, ptr)
declare i32 @imgtool_cs_compat(i32, i32)
declare i32 @imgtool_arg_str(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_i32(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_f32(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_parse_csv_i32s(ptr, ptr, i32)

@s_m_outfile = private unnamed_addr constant [8 x i8] c"outfile\00", align 1
@s_m_cropsize = private unnamed_addr constant [9 x i8] c"cropsize\00", align 1
@s_m_crop = private unnamed_addr constant [5 x i8] c"crop\00", align 1
@s_m_pixel = private unnamed_addr constant [6 x i8] c"pixel\00", align 1
@s_m_width = private unnamed_addr constant [6 x i8] c"width\00", align 1
@s_m_sigma = private unnamed_addr constant [6 x i8] c"sigma\00", align 1
@s_m_n = private unnamed_addr constant [2 x i8] c"n\00", align 1
@s_m_ext_exr = private unnamed_addr constant [5 x i8] c".exr\00", align 1
@s_m_crops_pfx = private unnamed_addr constant [7 x i8] c"crops-\00", align 1
@s_m_csv = private unnamed_addr constant [6 x i8] c"m.csv\00", align 1
@s_b_csv = private unnamed_addr constant [6 x i8] c"b.csv\00", align 1
@s_m_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@s_m_alloc_err = private unnamed_addr constant [43 x i8] c"imgtool: failed to allocate image buffer.\0A\00", align 1
@s_m_warn_pfx = private unnamed_addr constant [10 x i8] c"Warning: \00", align 1
@s_m_read_err = private unnamed_addr constant [25 x i8] c"imgtool: failed to read \00", align 1
@s_m_write_err = private unnamed_addr constant [26 x i8] c"imgtool: failed to write \00", align 1
@s_asm_usage = private unnamed_addr constant [73 x i8] c"imgtool assemble: must specify --outfile and one or more EXR filenames.\0A\00", align 1
@s_asm_exr_only = private unnamed_addr constant [91 x i8] c"imgtool assemble: only EXR images include the image bounding boxes that \22assemble\22 needs.\0A\00", align 1
@s_asm_no_fres = private unnamed_addr constant [61 x i8] c": doesn't have full resolution in image metadata. Skipping.\0A\00", align 1
@s_asm_no_pb = private unnamed_addr constant [58 x i8] c": doesn't have pixel bounds in image metadata. Skipping.\0A\00", align 1
@s_asm_fres_mis = private unnamed_addr constant [69 x i8] c": full resolution doesn't match first EXR file. Ignoring this file.\0A\00", align 1
@s_asm_pb_oob = private unnamed_addr constant [77 x i8] c": pixel bounds in EXR file isn't inside the full image. Ignoring this file.\0A\00", align 1
@s_asm_ch_mis = private unnamed_addr constant [67 x i8] c": channel count doesn't match first EXR file. Ignoring this file.\0A\00", align 1
@s_asm_cs_mis = private unnamed_addr constant [76 x i8] c": color space doesn't match first image's color space. Ignoring this file.\0A\00", align 1
@s_asm_none = private unnamed_addr constant [52 x i8] c"imgtool assemble: no valid EXR images to assemble.\0A\00", align 1
@s_asm_mult0 = private unnamed_addr constant [3 x i8] c": \00", align 1
@s_asm_mult1 = private unnamed_addr constant [37 x i8] c" pixels present in multiple images.\0A\00", align 1
@s_asm_unseen1 = private unnamed_addr constant [36 x i8] c" pixels not present in any images.\0A\00", align 1
@s_spn_usage = private unnamed_addr constant [73 x i8] c"imgtool splitn: must specify --outfile and one or more input filenames.\0A\00", align 1
@s_spn_bad_crop = private unnamed_addr constant [75 x i8] c"imgtool splitn: --crop requires x,y (at most 3 crops) and --cropsize > 0.\0A\00", align 1
@s_spn_compat = private unnamed_addr constant [74 x i8] c"imgtool splitn: incompatible image resolution, channels, or color space.\0A\00", align 1
@s_spn_need_rgb = private unnamed_addr constant [56 x i8] c"imgtool splitn: --crop requires 3+ channel RGB images.\0A\00", align 1
@s_nbt_usage = private unnamed_addr constant [100 x i8] c"imgtool noisybit: usage: imgtool noisybit [--pixel x,y] [--width w] [--sigma s] [--n N] <filename>\0A\00", align 1
@s_nbt_need_rgb = private unnamed_addr constant [66 x i8] c"imgtool noisybit: image must have at least 3 channels (R, G, B).\0A\00", align 1
@s_nbt_oob0 = private unnamed_addr constant [10 x i8] c": pixel (\00", align 1
@s_nbt_oob1 = private unnamed_addr constant [3 x i8] c", \00", align 1
@s_nbt_oob2 = private unnamed_addr constant [14 x i8] c") with width \00", align 1
@s_nbt_oob3 = private unnamed_addr constant [32 x i8] c" doesn't work with resolution (\00", align 1
@s_nbt_oob4 = private unnamed_addr constant [4 x i8] c").\0A\00", align 1
@s_nbt_under = private unnamed_addr constant [55 x i8] c"imgtool noisybit: 3 * n must be >= (2 * width + 1)^2.\0A\00", align 1

; ============================================================================
; Exact pbrt-v4 ErfInv & SampleNormal (src/pbrt/util/math.h, sampling.h)
; ============================================================================

define dso_local float @imgtool_erfinv(float %a) nounwind memory(none) {
entry:
  ; Compute fma(a, -a, 1.0f) in double for exactness without lowering to libm fmaf on non-FMA CPUs.
  %ad = fpext float %a to double
  %a2d = fmul double %ad, %ad
  %md = fsub double 1.0, %a2d
  %m = fptrunc double %md to float
  %gt_min = fcmp ogt float %m, 0x3810000000000000 ; FLT_MIN (2^-126)
  %cl = select i1 %gt_min, float %m, float 0x3810000000000000
  %t = call float @lml_logf(float %cl)
  %at = call float @llvm.fabs.f32(float %t)
  %hi = fcmp ogt float %at, 6.125
  br i1 %hi, label %br_hi, label %br_lo

br_hi:
  %h0 = call float @llvm.fmuladd.f32(float 0x3DF4DEB440000000, float %t, float 0x3E5F7C9AE0000000)
  %h1 = call float @llvm.fmuladd.f32(float %h0, float %t, float 0x3EB47E5120000000)
  %h2 = call float @llvm.fmuladd.f32(float %h1, float %t, float 0x3EFDCA7DE0000000)
  %h3 = call float @llvm.fmuladd.f32(float %h2, float %t, float 0x3F39CAB920000000)
  %h4 = call float @llvm.fmuladd.f32(float %h3, float %t, float 0x3F68CC0DE0000000)
  %h5 = call float @llvm.fmuladd.f32(float %h4, float %t, float 0x3F73CA9200000000)
  %h6 = call float @llvm.fmuladd.f32(float %h5, float %t, float 0xBFD0EFF660000000)
  %h7 = call float @llvm.fmuladd.f32(float %h6, float %t, float 0x3FEAE16A40000000)
  br label %done

br_lo:
  %l0 = call float @llvm.fmuladd.f32(float 0x3E375C0000000000, float %t, float 0x3E833B4580000000)
  %l1 = call float @llvm.fmuladd.f32(float %l0, float %t, float 0x3EB49929C0000000)
  %l2 = call float @llvm.fmuladd.f32(float %l1, float %t, float 0x3E7E52BBA0000000)
  %l3 = call float @llvm.fmuladd.f32(float %l2, float %t, float 0xBF0D70C120000000)
  %l4 = call float @llvm.fmuladd.f32(float %l3, float %t, float 0xBF235BE9A0000000)
  %l5 = call float @llvm.fmuladd.f32(float %l4, float %t, float 0x3F62F64020000000)
  %l6 = call float @llvm.fmuladd.f32(float %l5, float %t, float 0x3F87A1E4C0000000)
  %l7 = call float @llvm.fmuladd.f32(float %l6, float %t, float 0xBFCDB2AEE0000000)
  %l8 = call float @llvm.fmuladd.f32(float %l7, float %t, float 0x3FEC5BF880000000)
  br label %done

done:
  %p = phi float [ %h7, %br_hi ], [ %l8, %br_lo ]
  %res = fmul float %a, %p
  ret float %res
}

define dso_local float @imgtool_sample_normal(float %u, float %mu, float %sigma) nounwind memory(none) {
entry:
  %u2 = fmul float 2.0, %u
  %a = fsub float %u2, 1.0
  %ei = call float @imgtool_erfinv(float %a)
  %s = fmul float 0x3FF6A09E60000000, %sigma ; Sqrt2 * sigma
  %se = fmul float %s, %ei
  %res = fadd float %mu, %se
  ret float %res
}

; Exact C printf("%f", (double)v) formatter for float32 values via lml/core.
define dso_local void @imgtool_fmt_f32_fixed6(ptr %buf, float %v) nounwind {
entry:
  call void @lml_fmt_f32_fixed(ptr %buf, float %v, i32 6)
  ret void
}

; Flush LmlByteBuf to an open file descriptor, returning 1 on success, 0 on write error.
define internal i32 @flush_fd_buf(i64 %fd, ptr %buf) nounwind {
entry:
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %data = load ptr, ptr %dp, align 8
  %len32 = load i32, ptr %lp, align 4
  %len = sext i32 %len32 to i64
  br label %wloop
wloop:
  %off = phi i64 [ 0, %entry ], [ %off1, %wchk ]
  %done = icmp sge i64 %off, %len
  br i1 %done, label %ok, label %wstep
wstep:
  %rem0 = sub i64 %len, %off
  %cap_c = icmp sgt i64 %rem0, 1073741824
  %rem = select i1 %cap_c, i64 1073741824, i64 %rem0
  %p = getelementptr i8, ptr %data, i64 %off
  %nw = call i64 @lml_fs_write(i64 %fd, ptr %p, i64 %rem)
  %is_eintr = icmp eq i64 %nw, -4
  br i1 %is_eintr, label %wstep, label %wchk
wchk:
  %bad = icmp sle i64 %nw, 0
  %off1 = add i64 %off, %nw
  br i1 %bad, label %fail, label %wloop
ok:
  store i32 0, ptr %lp, align 4
  ret i32 1
fail:
  store i32 0, ptr %lp, align 4
  ret i32 0
}

; ============================================================================
; 14. imgtool assemble --outfile <out.exr> <tiles.exr...>
; ============================================================================

define dso_local i32 @imgtool_cmd_assemble(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %out_file = alloca ptr, align 8
  %im = alloca %struct.PbrtImage, align 8
  %full_im = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %out_meta = alloca %struct.ImgMeta, align 8
  %wbuf = alloca %struct.LmlByteBuf, align 8

  %lt3 = icmp slt i32 %argc, 3
  br i1 %lt3, label %usage_early, label %init_args

usage_early:
  call void @pbrt_err(ptr @s_asm_usage)
  ret i32 1

init_args:
  %argc64 = sext i32 %argc to i64
  %pf_bytes = shl i64 %argc64, 3
  %infiles = call ptr @lml_alloc_zero(i64 %pf_bytes)
  %inf_null = icmp eq ptr %infiles, null
  br i1 %inf_null, label %oom_asm_early, label %init_args_ok
oom_asm_early:
  call void @pbrt_err(ptr @s_m_alloc_err)
  ret i32 1
init_args_ok:
  store ptr null, ptr %out_file, align 8
  store i32 2, ptr %idx, align 4
  call void @llvm.memset.p0.i8.i64(ptr %full_im, i8 0, i64 40, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %out_meta, i8 0, i64 92, i1 false)
  br label %aloop

aloop:
  %nin = phi i32 [ 0, %init_args_ok ], [ %nin_n, %anext ]
  %i = load i32, ptr %idx, align 4
  %done_a = icmp sge i32 %i, %argc
  br i1 %done_a, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_outfile, ptr %out_file)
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
  %isemp_a = icmp eq i8 %c0, 0
  %bad_pa = or i1 %isf, %isemp_a
  br i1 %bad_pa, label %bad_req, label %st_pos
st_pos:
  %ni64 = sext i32 %nin to i64
  %ip = getelementptr ptr, ptr %infiles, i64 %ni64
  store ptr %arg, ptr %ip, align 8
  %nin1 = add i32 %nin, 1
  br label %anext
anext:
  %nin_n = phi i32 [ %nin, %p1_ok ], [ %nin1, %st_pos ]
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @lml_free(ptr %infiles)
  call void @pbrt_err(ptr @s_asm_usage)
  ret i32 1

chk_req:
  %outf = load ptr, ptr %out_file, align 8
  %no_out = icmp eq ptr %outf, null
  %no_in = icmp sle i32 %nin, 0
  %bad_r = or i1 %no_out, %no_in
  br i1 %bad_r, label %bad_req, label %chk_out_emp

chk_out_emp:
  %out_c0 = load i8, ptr %outf, align 1
  %out_emp = icmp eq i8 %out_c0, 0
  br i1 %out_emp, label %bad_req, label %floop

floop:
  %fi = phi i32 [ 0, %chk_out_emp ], [ %fi1, %fnext ]
  %has_full = phi i32 [ 0, %chk_out_emp ], [ %has_full_n, %fnext ]
  %full_w = phi i32 [ 0, %chk_out_emp ], [ %full_w_n, %fnext ]
  %full_h = phi i32 [ 0, %chk_out_emp ], [ %full_h_n, %fnext ]
  %full_ch = phi i32 [ 0, %chk_out_emp ], [ %full_ch_n, %fnext ]
  %first_cs = phi i32 [ 0, %chk_out_emp ], [ %first_cs_n, %fnext ]
  %seen = phi ptr [ null, %chk_out_emp ], [ %seen_n, %fnext ]
  %seen_mult = phi i64 [ 0, %chk_out_emp ], [ %seen_mult_n, %fnext ]
  %fdone = icmp sge i32 %fi, %nin
  br i1 %fdone, label %after_files, label %chk_ext

chk_ext:
  %fi64 = sext i32 %fi to i64
  %fnp = getelementptr ptr, ptr %infiles, i64 %fi64
  %fn = load ptr, ptr %fnp, align 8
  %flen32 = call i32 @lml_str_len(ptr %fn)
  %flen = zext i32 %flen32 to i64
  %ge4 = icmp sge i64 %flen, 4
  br i1 %ge4, label %cmp_exr, label %err_exr_only
cmp_exr:
  %eoff = sub i64 %flen, 4
  %extp = getelementptr i8, ptr %fn, i64 %eoff
  %isexr = call i32 @lml_str_eq_ascii_icase(ptr %extp, ptr @s_m_ext_exr)
  %bexr = icmp ne i32 %isexr, 0
  br i1 %bexr, label %do_read, label %err_exr_only

err_exr_only:
  call void @pbrt_err(ptr @s_asm_exr_only)
  br label %fail_cleanup

do_read:
  %rok = call i32 @imgtool_read_image_meta(ptr %fn, ptr %im, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %chk_meta_fr, label %err_read

err_read:
  call void @pbrt_err(ptr @s_m_read_err)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_m_nl)
  br label %fail_cleanup

chk_meta_fr:
  %m_hfr_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %m_fw_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %m_fh_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  %m_hpb_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %m_x0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %m_y0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %m_x1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %m_y1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %m_cs_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %m_hfr = load i32, ptr %m_hfr_p, align 4
  %m_fw = load i32, ptr %m_fw_p, align 4
  %m_fh = load i32, ptr %m_fh_p, align 4
  %fr_ok0 = icmp ne i32 %m_hfr, 0
  %fr_ok1 = icmp sgt i32 %m_fw, 0
  %fr_ok2 = icmp sgt i32 %m_fh, 0
  %fr_ok01 = and i1 %fr_ok0, %fr_ok1
  %fr_ok = and i1 %fr_ok01, %fr_ok2
  br i1 %fr_ok, label %chk_meta_pb, label %skip_no_fr

skip_no_fr:
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_asm_no_fres)
  call void @lml_img_free(ptr %im)
  br label %fnext

chk_meta_pb:
  %m_hpb = load i32, ptr %m_hpb_p, align 4
  %pb_has = icmp ne i32 %m_hpb, 0
  br i1 %pb_has, label %load_im_info, label %skip_no_pb

skip_no_pb:
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_asm_no_pb)
  call void @lml_img_free(ptr %im)
  br label %fnext

load_im_info:
  %px0 = load i32, ptr %m_x0_p, align 4
  %py0 = load i32, ptr %m_y0_p, align 4
  %px1 = load i32, ptr %m_x1_p, align 4
  %py1 = load i32, ptr %m_y1_p, align 4
  %m_cs = load i32, ptr %m_cs_p, align 4
  %iwp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 0
  %ihp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 1
  %ichp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 2
  %ifp = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 3
  %iep = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 4
  %iw = load i32, ptr %iwp, align 4
  %ih = load i32, ptr %ihp, align 4
  %ich = load i32, ptr %ichp, align 4
  %ifmt = load i32, ptr %ifp, align 4
  %ienc = load i32, ptr %iep, align 4
  %is_first = icmp eq i32 %has_full, 0
  br i1 %is_first, label %init_first, label %chk_compat

init_first:
  %f_x0 = icmp sge i32 %px0, 0
  %f_y0 = icmp sge i32 %py0, 0
  %f_ox = icmp sle i32 %px0, %px1
  %f_oy = icmp sle i32 %py0, %py1
  %f_x1 = icmp sle i32 %px1, %m_fw
  %f_y1 = icmp sle i32 %py1, %m_fh
  %f_px0_64 = sext i32 %px0 to i64
  %f_py0_64 = sext i32 %py0 to i64
  %f_iw_64 = sext i32 %iw to i64
  %f_ih_64 = sext i32 %ih to i64
  %f_fw_64 = sext i32 %m_fw to i64
  %f_fh_64 = sext i32 %m_fh to i64
  %f_endx = add i64 %f_px0_64, %f_iw_64
  %f_endy = add i64 %f_py0_64, %f_ih_64
  %f_ex = icmp sle i64 %f_endx, %f_fw_64
  %f_ey = icmp sle i64 %f_endy, %f_fh_64
  %fa0 = and i1 %f_x0, %f_y0
  %fa1 = and i1 %f_x1, %f_y1
  %fa2 = and i1 %f_ex, %f_ey
  %fa3 = and i1 %f_ox, %f_oy
  %fa01 = and i1 %fa0, %fa1
  %fa23 = and i1 %fa2, %fa3
  %f_pb_ok = and i1 %fa01, %fa23
  br i1 %f_pb_ok, label %alloc_full, label %skip_pb_oob

alloc_full:
  %fw64 = sext i32 %m_fw to i64
  %fh64 = sext i32 %m_fh to i64
  %npix_f = mul i64 %fw64, %fh64
  ; Guard pbrt_image_init against 64-bit byte-count wraparound (max 4 ch * 4 bytes = 16 B/px)
  %npix_safe = icmp ule i64 %npix_f, 576460752303423487
  br i1 %npix_safe, label %do_alloc_full, label %fail_alloc_im

do_alloc_full:
  %init_ok = call i32 @lml_img_init(ptr %full_im, i32 %m_fw, i32 %m_fh, i32 %ich, i32 %ifmt, i32 %ienc)
  %init_g = icmp ne i32 %init_ok, 0
  br i1 %init_g, label %alloc_seen, label %fail_alloc_im

alloc_seen:
  %seen_a = call ptr @lml_alloc_zero(i64 %npix_f)
  %seen_ok = icmp ne ptr %seen_a, null
  br i1 %seen_ok, label %save_first_meta, label %fail_alloc_im

save_first_meta:
  %om_cs = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 0
  store i32 %m_cs, ptr %om_cs, align 4
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  %om_cc = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %om_cc, ptr %m_cc, i64 32, i1 false)
  br label %copy_prep

fail_alloc_im:
  call void @pbrt_err(ptr @s_m_alloc_err)
  call void @lml_img_free(ptr %im)
  br label %fail_cleanup

chk_compat:
  %eq_fw = icmp eq i32 %m_fw, %full_w
  %eq_fh = icmp eq i32 %m_fh, %full_h
  %eq_fr = and i1 %eq_fw, %eq_fh
  br i1 %eq_fr, label %chk_pb_in, label %skip_fres_mis

skip_fres_mis:
  call void @pbrt_err(ptr @s_m_warn_pfx)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_asm_fres_mis)
  call void @lml_img_free(ptr %im)
  br label %fnext

chk_pb_in:
  %c_x0 = icmp sge i32 %px0, 0
  %c_y0 = icmp sge i32 %py0, 0
  %c_ox = icmp sle i32 %px0, %px1
  %c_oy = icmp sle i32 %py0, %py1
  %c_x1 = icmp sle i32 %px1, %full_w
  %c_y1 = icmp sle i32 %py1, %full_h
  %c_px0_64 = sext i32 %px0 to i64
  %c_py0_64 = sext i32 %py0 to i64
  %c_iw_64 = sext i32 %iw to i64
  %c_ih_64 = sext i32 %ih to i64
  %c_fw_64 = sext i32 %full_w to i64
  %c_fh_64 = sext i32 %full_h to i64
  %c_endx = add i64 %c_px0_64, %c_iw_64
  %c_endy = add i64 %c_py0_64, %c_ih_64
  %c_ex = icmp sle i64 %c_endx, %c_fw_64
  %c_ey = icmp sle i64 %c_endy, %c_fh_64
  %ca0 = and i1 %c_x0, %c_y0
  %ca1 = and i1 %c_x1, %c_y1
  %ca2 = and i1 %c_ex, %c_ey
  %ca3 = and i1 %c_ox, %c_oy
  %ca01 = and i1 %ca0, %ca1
  %ca23 = and i1 %ca2, %ca3
  %c_pb_ok = and i1 %ca01, %ca23
  br i1 %c_pb_ok, label %chk_ch_eq, label %skip_pb_oob

skip_pb_oob:
  call void @pbrt_err(ptr @s_m_warn_pfx)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_asm_pb_oob)
  call void @lml_img_free(ptr %im)
  br label %fnext

chk_ch_eq:
  %eq_ch = icmp eq i32 %ich, %full_ch
  br i1 %eq_ch, label %chk_cs_eq, label %skip_ch_mis

skip_ch_mis:
  call void @pbrt_err(ptr @s_m_warn_pfx)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_asm_ch_mis)
  call void @lml_img_free(ptr %im)
  br label %fnext

chk_cs_eq:
  %csc = call i32 @imgtool_cs_compat(i32 %m_cs, i32 %first_cs)
  %cs_ok = icmp ne i32 %csc, 0
  br i1 %cs_ok, label %copy_prep, label %skip_cs_mis

skip_cs_mis:
  call void @pbrt_err(ptr @s_m_warn_pfx)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_asm_cs_mis)
  call void @lml_img_free(ptr %im)
  br label %fnext

copy_prep:
  %cfw = phi i32 [ %m_fw, %save_first_meta ], [ %full_w, %chk_cs_eq ]
  %cfh = phi i32 [ %m_fh, %save_first_meta ], [ %full_h, %chk_cs_eq ]
  %cfch = phi i32 [ %ich, %save_first_meta ], [ %full_ch, %chk_cs_eq ]
  %cfcs = phi i32 [ %m_cs, %save_first_meta ], [ %first_cs, %chk_cs_eq ]
  %cseen = phi ptr [ %seen_a, %save_first_meta ], [ %seen, %chk_cs_eq ]
  %cfw64 = sext i32 %cfw to i64
  %has_px0 = icmp sgt i32 %iw, 0
  %has_px1 = icmp sgt i32 %ih, 0
  %has_px = and i1 %has_px0, %has_px1
  br i1 %has_px, label %cyloop, label %copy_done

cyloop:
  %cy = phi i32 [ 0, %copy_prep ], [ %cy1, %cynext ]
  %sm_y = phi i64 [ %seen_mult, %copy_prep ], [ %sm_x_end, %cynext ]
  %cydone = icmp sge i32 %cy, %ih
  br i1 %cydone, label %copy_done, label %cxloop

cxloop:
  %cx = phi i32 [ 0, %cyloop ], [ %cx1, %cxnext ]
  %sm_x = phi i64 [ %sm_y, %cyloop ], [ %sm_x1, %cxnext ]
  %cxdone = icmp sge i32 %cx, %iw
  br i1 %cxdone, label %cynext, label %cpx

cpx:
  %fx = add i32 %cx, %px0
  %fy = add i32 %cy, %py0
  %fx64 = sext i32 %fx to i64
  %fy64 = sext i32 %fy to i64
  %fyw = mul i64 %fy64, %cfw64
  %foff = add i64 %fyw, %fx64
  %sp = getelementptr i8, ptr %cseen, i64 %foff
  %sv = load i8, ptr %sp, align 1
  %was = icmp ne i8 %sv, 0
  %inc_m = zext i1 %was to i64
  %sm_x1 = add i64 %sm_x, %inc_m
  store i8 1, ptr %sp, align 1
  br label %ccloop

ccloop:
  %cc = phi i32 [ 0, %cpx ], [ %cc1, %ccloop ]
  %cv = call float @lml_img_get_channel(ptr %im, i32 %cx, i32 %cy, i32 %cc, i32 1)
  call void @lml_img_set_channel(ptr %full_im, i32 %fx, i32 %fy, i32 %cc, float %cv)
  %cc1 = add i32 %cc, 1
  %ccmore = icmp slt i32 %cc1, %cfch
  br i1 %ccmore, label %ccloop, label %cxnext

cxnext:
  %cx1 = add i32 %cx, 1
  br label %cxloop

cynext:
  %sm_x_end = phi i64 [ %sm_x, %cxloop ]
  %cy1 = add i32 %cy, 1
  br label %cyloop

copy_done:
  %sm_after = phi i64 [ %seen_mult, %copy_prep ], [ %sm_y, %cyloop ]
  call void @lml_img_free(ptr %im)
  br label %fnext

fnext:
  %has_full_n = phi i32 [ %has_full, %skip_no_fr ], [ %has_full, %skip_no_pb ],
                        [ %has_full, %skip_fres_mis ], [ %has_full, %skip_pb_oob ],
                        [ %has_full, %skip_ch_mis ], [ %has_full, %skip_cs_mis ],
                        [ 1, %copy_done ]
  %full_w_n = phi i32 [ %full_w, %skip_no_fr ], [ %full_w, %skip_no_pb ],
                      [ %full_w, %skip_fres_mis ], [ %full_w, %skip_pb_oob ],
                      [ %full_w, %skip_ch_mis ], [ %full_w, %skip_cs_mis ],
                      [ %cfw, %copy_done ]
  %full_h_n = phi i32 [ %full_h, %skip_no_fr ], [ %full_h, %skip_no_pb ],
                      [ %full_h, %skip_fres_mis ], [ %full_h, %skip_pb_oob ],
                      [ %full_h, %skip_ch_mis ], [ %full_h, %skip_cs_mis ],
                      [ %cfh, %copy_done ]
  %full_ch_n = phi i32 [ %full_ch, %skip_no_fr ], [ %full_ch, %skip_no_pb ],
                       [ %full_ch, %skip_fres_mis ], [ %full_ch, %skip_pb_oob ],
                       [ %full_ch, %skip_ch_mis ], [ %full_ch, %skip_cs_mis ],
                       [ %cfch, %copy_done ]
  %first_cs_n = phi i32 [ %first_cs, %skip_no_fr ], [ %first_cs, %skip_no_pb ],
                        [ %first_cs, %skip_fres_mis ], [ %first_cs, %skip_pb_oob ],
                        [ %first_cs, %skip_ch_mis ], [ %first_cs, %skip_cs_mis ],
                        [ %cfcs, %copy_done ]
  %seen_n = phi ptr [ %seen, %skip_no_fr ], [ %seen, %skip_no_pb ],
                    [ %seen, %skip_fres_mis ], [ %seen, %skip_pb_oob ],
                    [ %seen, %skip_ch_mis ], [ %seen, %skip_cs_mis ],
                    [ %cseen, %copy_done ]
  %seen_mult_n = phi i64 [ %seen_mult, %skip_no_fr ], [ %seen_mult, %skip_no_pb ],
                         [ %seen_mult, %skip_fres_mis ], [ %seen_mult, %skip_pb_oob ],
                         [ %seen_mult, %skip_ch_mis ], [ %seen_mult, %skip_cs_mis ],
                         [ %sm_after, %copy_done ]
  %fi1 = add i32 %fi, 1
  br label %floop

after_files:
  %got_any = icmp ne i32 %has_full, 0
  br i1 %got_any, label %count_unseen_prep, label %err_none

err_none:
  call void @pbrt_err(ptr @s_asm_none)
  call void @lml_free(ptr %infiles)
  ret i32 1

count_unseen_prep:
  %afw64 = sext i32 %full_w to i64
  %afh64 = sext i32 %full_h to i64
  %tot_px = mul i64 %afw64, %afh64
  br label %uloop

uloop:
  %ui = phi i64 [ 0, %count_unseen_prep ], [ %ui1, %uloop ]
  %unseen = phi i64 [ 0, %count_unseen_prep ], [ %unseen1, %uloop ]
  %up = getelementptr i8, ptr %seen, i64 %ui
  %uv = load i8, ptr %up, align 1
  %is_z = icmp eq i8 %uv, 0
  %inc_u = zext i1 %is_z to i64
  %unseen1 = add i64 %unseen, %inc_u
  %ui1 = add i64 %ui, 1
  %umore = icmp slt i64 %ui1, %tot_px
  br i1 %umore, label %uloop, label %emit_warns

emit_warns:
  call void @lml_buf_init(ptr %wbuf)
  %has_m = icmp sgt i64 %seen_mult, 0
  br i1 %has_m, label %warn_m, label %chk_warn_u

warn_m:
  %wm0 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr @s_m_warn_pfx)
  %wm1 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr %outf)
  %wm2 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr @s_asm_mult0)
  call void @lml_fmt_i64(ptr %wbuf, i64 %seen_mult)
  %wm3 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr @s_asm_mult1)
  br label %chk_warn_u

chk_warn_u:
  %has_u = icmp sgt i64 %unseen1, 0
  br i1 %has_u, label %warn_u, label %flush_warns

warn_u:
  %wu0 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr @s_m_warn_pfx)
  %wu1 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr %outf)
  %wu2 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr @s_asm_mult0)
  call void @lml_fmt_i64(ptr %wbuf, i64 %unseen1)
  %wu3 = call i32 @lml_buf_push_cstr(ptr %wbuf, ptr @s_asm_unseen1)
  br label %flush_warns

flush_warns:
  %wdp = getelementptr %struct.LmlByteBuf, ptr %wbuf, i64 0, i32 0
  %wlp = getelementptr %struct.LmlByteBuf, ptr %wbuf, i64 0, i32 1
  %wd = load ptr, ptr %wdp, align 8
  %wl = load i32, ptr %wlp, align 4
  %has_wl = icmp sgt i32 %wl, 0
  br i1 %has_wl, label %do_warn_wr, label %do_write

do_warn_wr:
  call void @lml_stderr_write(ptr %wd, i32 %wl)
  br label %do_write

do_write:
  call void @lml_buf_free(ptr %wbuf)
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %full_im, ptr %out_meta)
  call void @lml_free(ptr %seen)
  call void @lml_img_free(ptr %full_im)
  call void @lml_free(ptr %infiles)
  %wgood = icmp ne i32 %wok, 0
  br i1 %wgood, label %ret_ok, label %err_write

err_write:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_m_nl)
  ret i32 1

ret_ok:
  ret i32 0

fail_cleanup:
  %need_fs = icmp ne ptr %seen, null
  br i1 %need_fs, label %fc_seen, label %fc_im
fc_seen:
  call void @lml_free(ptr %seen)
  br label %fc_im
fc_im:
  call void @lml_img_free(ptr %full_im)
  call void @lml_free(ptr %infiles)
  ret i32 1
}

; ============================================================================
; 15. imgtool splitn [options] <filenames...>
; ============================================================================

; Draw a colored border box around [bx0, bx1) x [by0, by1) with width bw.
; Clips all 4 border strips against [0, img_w) x [0, img_h) in 64-bit to avoid i32 wraparound.
define internal void @splitn_draw_box(ptr %img, i64 %bx0, i64 %by0, i64 %bx1, i64 %by1, i64 %bw, float %r, float %g, float %b) nounwind {
entry:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w32 = load i32, ptr %wp, align 4
  %h32 = load i32, ptr %hp, align 4
  %iw = sext i32 %w32 to i64
  %ih = sext i32 %h32 to i64

  %x_lo = sub i64 %bx0, %bw
  %x_hi = add i64 %bx1, %bw
  %y_lo = sub i64 %by0, %bw
  %y_hi = add i64 %by1, %bw

  ; Clamped X range [cx_lo, cx_hi) for top/bottom bars
  %xl_lt0 = icmp slt i64 %x_lo, 0
  %cx_lo = select i1 %xl_lt0, i64 0, i64 %x_lo
  %xh_gtw = icmp sgt i64 %x_hi, %iw
  %cx_hi = select i1 %xh_gtw, i64 %iw, i64 %x_hi

  ; Clamped top Y [ty_lo, ty_hi)
  %yl_lt0 = icmp slt i64 %y_lo, 0
  %ty_lo = select i1 %yl_lt0, i64 0, i64 %y_lo
  %by0_gth = icmp sgt i64 %by0, %ih
  %ty_hi = select i1 %by0_gth, i64 %ih, i64 %by0

  ; Clamped bottom Y [by_lo, by_hi)
  %by1_lt0 = icmp slt i64 %by1, 0
  %by_lo = select i1 %by1_lt0, i64 0, i64 %by1
  %yh_gth = icmp sgt i64 %y_hi, %ih
  %by_hi = select i1 %yh_gth, i64 %ih, i64 %y_hi

  ; Clamped middle Y [my_lo, my_hi) for left/right bars
  %by0_lt0 = icmp slt i64 %by0, 0
  %my_lo = select i1 %by0_lt0, i64 0, i64 %by0
  %by1_gth = icmp sgt i64 %by1, %ih
  %my_hi = select i1 %by1_gth, i64 %ih, i64 %by1

  ; Clamped left X [lx_lo, lx_hi)
  %bx0_gtw = icmp sgt i64 %bx0, %iw
  %lx_hi = select i1 %bx0_gtw, i64 %iw, i64 %bx0

  ; Clamped right X [rx_lo, rx_hi)
  %bx1_lt0 = icmp slt i64 %bx1, 0
  %rx_lo = select i1 %bx1_lt0, i64 0, i64 %bx1
  br label %top_y

top_y:
  %ty = phi i64 [ %ty_lo, %entry ], [ %ty1, %top_yn ]
  %tyd = icmp sge i64 %ty, %ty_hi
  br i1 %tyd, label %bot_y, label %top_x
top_x:
  %tx = phi i64 [ %cx_lo, %top_y ], [ %tx1, %top_x_body ]
  %txd = icmp sge i64 %tx, %cx_hi
  br i1 %txd, label %top_yn, label %top_x_body
top_x_body:
  %tx32 = trunc i64 %tx to i32
  %ty32 = trunc i64 %ty to i32
  call void @lml_img_set_channel(ptr %img, i32 %tx32, i32 %ty32, i32 0, float %r)
  call void @lml_img_set_channel(ptr %img, i32 %tx32, i32 %ty32, i32 1, float %g)
  call void @lml_img_set_channel(ptr %img, i32 %tx32, i32 %ty32, i32 2, float %b)
  %tx1 = add i64 %tx, 1
  br label %top_x
top_yn:
  %ty1 = add i64 %ty, 1
  br label %top_y

bot_y:
  %by = phi i64 [ %by_lo, %top_y ], [ %by1_n, %bot_yn ]
  %byd = icmp sge i64 %by, %by_hi
  br i1 %byd, label %left_x, label %bot_x
bot_x:
  %bx = phi i64 [ %cx_lo, %bot_y ], [ %bx1_n, %bot_x_body ]
  %bxd = icmp sge i64 %bx, %cx_hi
  br i1 %bxd, label %bot_yn, label %bot_x_body
bot_x_body:
  %bx32 = trunc i64 %bx to i32
  %by32 = trunc i64 %by to i32
  call void @lml_img_set_channel(ptr %img, i32 %bx32, i32 %by32, i32 0, float %r)
  call void @lml_img_set_channel(ptr %img, i32 %bx32, i32 %by32, i32 1, float %g)
  call void @lml_img_set_channel(ptr %img, i32 %bx32, i32 %by32, i32 2, float %b)
  %bx1_n = add i64 %bx, 1
  br label %bot_x
bot_yn:
  %by1_n = add i64 %by, 1
  br label %bot_y

left_x:
  %lx = phi i64 [ %cx_lo, %bot_y ], [ %lx1, %left_xn ]
  %lxd = icmp sge i64 %lx, %lx_hi
  br i1 %lxd, label %right_x, label %left_y
left_y:
  %ly = phi i64 [ %my_lo, %left_x ], [ %ly1, %left_y_body ]
  %lyd = icmp sge i64 %ly, %my_hi
  br i1 %lyd, label %left_xn, label %left_y_body
left_y_body:
  %lx32 = trunc i64 %lx to i32
  %ly32 = trunc i64 %ly to i32
  call void @lml_img_set_channel(ptr %img, i32 %lx32, i32 %ly32, i32 0, float %r)
  call void @lml_img_set_channel(ptr %img, i32 %lx32, i32 %ly32, i32 1, float %g)
  call void @lml_img_set_channel(ptr %img, i32 %lx32, i32 %ly32, i32 2, float %b)
  %ly1 = add i64 %ly, 1
  br label %left_y
left_xn:
  %lx1 = add i64 %lx, 1
  br label %left_x

right_x:
  %rx = phi i64 [ %rx_lo, %left_x ], [ %rx1, %right_xn ]
  %rxd = icmp sge i64 %rx, %cx_hi
  br i1 %rxd, label %done, label %right_y
right_y:
  %ry = phi i64 [ %my_lo, %right_x ], [ %ry1, %right_y_body ]
  %ryd = icmp sge i64 %ry, %my_hi
  br i1 %ryd, label %right_xn, label %right_y_body
right_y_body:
  %rx32 = trunc i64 %rx to i32
  %ry32 = trunc i64 %ry to i32
  call void @lml_img_set_channel(ptr %img, i32 %rx32, i32 %ry32, i32 0, float %r)
  call void @lml_img_set_channel(ptr %img, i32 %rx32, i32 %ry32, i32 1, float %g)
  call void @lml_img_set_channel(ptr %img, i32 %rx32, i32 %ry32, i32 2, float %b)
  %ry1 = add i64 %ry, 1
  br label %right_y
right_xn:
  %rx1 = add i64 %rx, 1
  br label %right_x

done:
  ret void
}

; Build "crops-<outfile>" (inserting "crops-" right after last '/' if a directory is present).
define internal ptr @make_crops_path(ptr %outfile) nounwind {
entry:
  %len32 = call i32 @lml_str_len(ptr %outfile)
  %len = zext i32 %len32 to i64
  br label %find_sl

find_sl:
  %i = phi i64 [ 0, %entry ], [ %i1, %chk_sl ]
  %last_sl = phi i64 [ -1, %entry ], [ %last_sl1, %chk_sl ]
  %done_s = icmp sge i64 %i, %len
  br i1 %done_s, label %build, label %chk_sl
chk_sl:
  %cp = getelementptr i8, ptr %outfile, i64 %i
  %ch = load i8, ptr %cp, align 1
  %issl0 = icmp eq i8 %ch, 47 ; '/'
  %issl1 = icmp eq i8 %ch, 92 ; '\'
  %issl = or i1 %issl0, %issl1
  %last_sl1 = select i1 %issl, i64 %i, i64 %last_sl
  %i1 = add i64 %i, 1
  br label %find_sl

build:
  %alloc_sz = add i64 %len, 7 ; "crops-" (6) + '\0' (1)
  %out = call ptr @lml_alloc_zero(i64 %alloc_sz)
  %out_null = icmp eq ptr %out, null
  br i1 %out_null, label %ret_null, label %build_ok
ret_null:
  ret ptr null
build_ok:
  %has_sl = icmp sge i64 %last_sl, 0
  br i1 %has_sl, label %with_dir, label %no_dir

no_dir:
  call void @llvm.memcpy.p0.p0.i64(ptr %out, ptr @s_m_crops_pfx, i64 6, i1 false)
  %d1 = getelementptr i8, ptr %out, i64 6
  call void @llvm.memcpy.p0.p0.i64(ptr %d1, ptr %outfile, i64 %len, i1 false)
  ret ptr %out

with_dir:
  %dir_len = add i64 %last_sl, 1
  call void @llvm.memcpy.p0.p0.i64(ptr %out, ptr %outfile, i64 %dir_len, i1 false)
  %dpfx = getelementptr i8, ptr %out, i64 %dir_len
  call void @llvm.memcpy.p0.p0.i64(ptr %dpfx, ptr @s_m_crops_pfx, i64 6, i1 false)
  %b_off = add i64 %dir_len, 6
  %dbase = getelementptr i8, ptr %out, i64 %b_off
  %sbase = getelementptr i8, ptr %outfile, i64 %dir_len
  %base_len = sub i64 %len, %dir_len
  call void @llvm.memcpy.p0.p0.i64(ptr %dbase, ptr %sbase, i64 %base_len, i1 false)
  ret ptr %out
}

define dso_local i32 @imgtool_cmd_splitn(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %out_file = alloca ptr, align 8
  %crop_size = alloca i32, align 4
  %crop_str = alloca ptr, align 8
  %crop_pair = alloca [2 x i32], align 4
  %crop_x = alloca [3 x i32], align 4
  %crop_y = alloca [3 x i32], align 4
  %meta = alloca %struct.ImgMeta, align 8
  %out_meta = alloca %struct.ImgMeta, align 8
  %result = alloca %struct.PbrtImage, align 8
  %crops_im = alloca %struct.PbrtImage, align 8

  %lt3 = icmp slt i32 %argc, 3
  br i1 %lt3, label %usage_early, label %init_args

usage_early:
  call void @pbrt_err(ptr @s_spn_usage)
  ret i32 1

init_args:
  %argc64 = sext i32 %argc to i64
  %pf_bytes = shl i64 %argc64, 3
  %infiles = call ptr @lml_alloc_zero(i64 %pf_bytes)
  %inf_null_s = icmp eq ptr %infiles, null
  br i1 %inf_null_s, label %oom_spn_early, label %init_spn_ok
oom_spn_early:
  call void @pbrt_err(ptr @s_m_alloc_err)
  ret i32 1
init_spn_ok:
  store ptr null, ptr %out_file, align 8
  store i32 96, ptr %crop_size, align 4
  store ptr null, ptr %crop_str, align 8
  store i32 2, ptr %idx, align 4
  call void @llvm.memset.p0.i8.i64(ptr %out_meta, i8 0, i64 92, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %result, i8 0, i64 40, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %crops_im, i8 0, i64 40, i1 false)
  br label %aloop

aloop:
  %nin = phi i32 [ 0, %init_spn_ok ], [ %nin_n, %anext ]
  %ncrops = phi i32 [ 0, %init_spn_ok ], [ %ncrops_n, %anext ]
  %i = load i32, ptr %idx, align 4
  %done_a = icmp sge i32 %i, %argc
  br i1 %done_a, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_cropsize, ptr %crop_size)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_crop, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3
p3:
  %r3 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_crop, ptr %crop_str)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_crop, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %parse_crop, label %ppos
parse_crop:
  %too_many = icmp sge i32 %ncrops, 3
  br i1 %too_many, label %bad_crop, label %do_pcrop
do_pcrop:
  %cs_p = load ptr, ptr %crop_str, align 8
  %pcok = call i32 @imgtool_parse_csv_i32s(ptr %cs_p, ptr %crop_pair, i32 2)
  %pcg = icmp ne i32 %pcok, 0
  br i1 %pcg, label %st_crop, label %bad_crop
st_crop:
  %cp0 = getelementptr [2 x i32], ptr %crop_pair, i64 0, i64 0
  %cp1 = getelementptr [2 x i32], ptr %crop_pair, i64 0, i64 1
  %cvx = load i32, ptr %cp0, align 4
  %cvy = load i32, ptr %cp1, align 4
  %nc64 = sext i32 %ncrops to i64
  %cxp = getelementptr [3 x i32], ptr %crop_x, i64 0, i64 %nc64
  %cyp = getelementptr [3 x i32], ptr %crop_y, i64 0, i64 %nc64
  store i32 %cvx, ptr %cxp, align 4
  store i32 %cvy, ptr %cyp, align 4
  %ncrops1 = add i32 %ncrops, 1
  br label %anext

ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %isemp_sp = icmp eq i8 %c0, 0
  %bad_psp = or i1 %isf, %isemp_sp
  br i1 %bad_psp, label %bad_req, label %st_pos
st_pos:
  %ni64 = sext i32 %nin to i64
  %ip = getelementptr ptr, ptr %infiles, i64 %ni64
  store ptr %arg, ptr %ip, align 8
  %nin1 = add i32 %nin, 1
  br label %anext
anext:
  %nin_n = phi i32 [ %nin, %p1_ok ], [ %nin, %p2_ok ], [ %nin, %st_crop ], [ %nin1, %st_pos ]
  %ncrops_n = phi i32 [ %ncrops, %p1_ok ], [ %ncrops, %p2_ok ], [ %ncrops1, %st_crop ], [ %ncrops, %st_pos ]
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @lml_free(ptr %infiles)
  call void @pbrt_err(ptr @s_spn_usage)
  ret i32 1

bad_crop:
  call void @lml_free(ptr %infiles)
  call void @pbrt_err(ptr @s_spn_bad_crop)
  ret i32 1

chk_req:
  %outf = load ptr, ptr %out_file, align 8
  %csz = load i32, ptr %crop_size, align 4
  %no_out = icmp eq ptr %outf, null
  %no_in = icmp sle i32 %nin, 0
  %bad_r = or i1 %no_out, %no_in
  br i1 %bad_r, label %bad_req, label %chk_out_emp

chk_out_emp:
  %out_c0 = load i8, ptr %outf, align 1
  %out_emp = icmp eq i8 %out_c0, 0
  br i1 %out_emp, label %bad_req, label %chk_csz

chk_csz:
  %bad_csz = icmp sle i32 %csz, 0
  br i1 %bad_csz, label %bad_crop, label %chk_crop_dims

chk_crop_dims:
  %has_cr_pre = icmp sgt i32 %ncrops, 0
  br i1 %has_cr_pre, label %val_crop_dims, label %alloc_imgs

val_crop_dims:
  %csz64_v = sext i32 %csz to i64
  %nin64_v = sext i32 %nin to i64
  %ncr64_v = sext i32 %ncrops to i64
  %cbox_v = add i64 %csz64_v, 10
  %nm1_v = sub i64 %nin64_v, 1
  %ncm1_v = sub i64 %ncr64_v, 1
  %xcr_a = mul i64 %cbox_v, %nin64_v
  %xcr_b = mul i64 6, %nm1_v
  %xcr_v = add i64 %xcr_a, %xcr_b
  %ycr_a = mul i64 %cbox_v, %ncr64_v
  %ycr_b = mul i64 6, %ncm1_v
  %ycr_v = add i64 %ycr_a, %ycr_b
  %xv_ok0 = icmp sge i64 %xcr_v, 1
  %xv_ok1 = icmp sle i64 %xcr_v, 2147483647
  %yv_ok0 = icmp sge i64 %ycr_v, 1
  %yv_ok1 = icmp sle i64 %ycr_v, 2147483647
  %xv_ok = and i1 %xv_ok0, %xv_ok1
  %yv_ok = and i1 %yv_ok0, %yv_ok1
  %dim_ok = and i1 %xv_ok, %yv_ok
  br i1 %dim_ok, label %val_crop_area, label %bad_crop

val_crop_area:
  %cr_npix = mul i64 %xcr_v, %ycr_v
  ; Ensure cropsImage byte size (npix * 12) cannot overflow i64 in pbrt_image_init
  %area_ok = icmp ule i64 %cr_npix, 768614336404564650
  br i1 %area_ok, label %alloc_imgs, label %bad_crop

alloc_imgs:
  %sz_p = getelementptr %struct.PbrtImage, ptr null, i64 1
  %sz_im = ptrtoint ptr %sz_p to i64
  %nin64 = sext i32 %nin to i64
  %imgs_bytes = mul i64 %nin64, %sz_im
  %images = call ptr @lml_alloc_zero(i64 %imgs_bytes)
  %imgs_null = icmp eq ptr %images, null
  br i1 %imgs_null, label %oom_spn_imgs, label %rd_loop
oom_spn_imgs:
  call void @lml_free(ptr %infiles)
  call void @pbrt_err(ptr @s_m_alloc_err)
  ret i32 1

rd_loop:
  %ri = phi i32 [ 0, %alloc_imgs ], [ %ri1, %rd_next ]
  %w = phi i32 [ 0, %alloc_imgs ], [ %w_n, %rd_next ]
  %h = phi i32 [ 0, %alloc_imgs ], [ %h_n, %rd_next ]
  %ch = phi i32 [ 0, %alloc_imgs ], [ %ch_n, %rd_next ]
  %fmt = phi i32 [ 0, %alloc_imgs ], [ %fmt_n, %rd_next ]
  %enc = phi i32 [ 0, %alloc_imgs ], [ %enc_n, %rd_next ]
  %cs0 = phi i32 [ 0, %alloc_imgs ], [ %cs0_n, %rd_next ]
  %rd_done = icmp sge i32 %ri, %nin
  br i1 %rd_done, label %after_read, label %rd_one

rd_one:
  %ri64 = sext i32 %ri to i64
  %fnp = getelementptr ptr, ptr %infiles, i64 %ri64
  %fn = load ptr, ptr %fnp, align 8
  %imp = getelementptr %struct.PbrtImage, ptr %images, i64 %ri64
  %rok = call i32 @imgtool_read_image_meta(ptr %fn, ptr %imp, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %rd_chk, label %rd_fail

rd_fail:
  call void @pbrt_err(ptr @s_m_read_err)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_m_nl)
  br label %free_loaded_err

rd_chk:
  %iwp = getelementptr %struct.PbrtImage, ptr %imp, i64 0, i32 0
  %ihp = getelementptr %struct.PbrtImage, ptr %imp, i64 0, i32 1
  %icp = getelementptr %struct.PbrtImage, ptr %imp, i64 0, i32 2
  %ifp = getelementptr %struct.PbrtImage, ptr %imp, i64 0, i32 3
  %iep = getelementptr %struct.PbrtImage, ptr %imp, i64 0, i32 4
  %iw = load i32, ptr %iwp, align 4
  %ih = load i32, ptr %ihp, align 4
  %ic = load i32, ptr %icp, align 4
  %ifm = load i32, ptr %ifp, align 4
  %ien = load i32, ptr %iep, align 4
  %mcsp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %mcs = load i32, ptr %mcsp, align 4
  %is0 = icmp eq i32 %ri, 0
  br i1 %is0, label %rd_first, label %rd_cmp

rd_first:
  %om_cs = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 0
  store i32 %mcs, ptr %om_cs, align 4
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  %om_cc = getelementptr %struct.ImgMeta, ptr %out_meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %om_cc, ptr %m_cc, i64 32, i1 false)
  br label %rd_next

rd_cmp:
  %ew = icmp eq i32 %iw, %w
  %eh = icmp eq i32 %ih, %h
  %ec = icmp eq i32 %ic, %ch
  %ecs_i = call i32 @imgtool_cs_compat(i32 %mcs, i32 %cs0)
  %ecs = icmp ne i32 %ecs_i, 0
  %c01 = and i1 %ew, %eh
  %c23 = and i1 %ec, %ecs
  %compat = and i1 %c01, %c23
  br i1 %compat, label %rd_next, label %rd_incompat

rd_incompat:
  call void @pbrt_err(ptr @s_spn_compat)
  %ri_inc = add i32 %ri, 1
  br label %free_loaded_err

rd_next:
  %w_n = phi i32 [ %iw, %rd_first ], [ %w, %rd_cmp ]
  %h_n = phi i32 [ %ih, %rd_first ], [ %h, %rd_cmp ]
  %ch_n = phi i32 [ %ic, %rd_first ], [ %ch, %rd_cmp ]
  %fmt_n = phi i32 [ %ifm, %rd_first ], [ %fmt, %rd_cmp ]
  %enc_n = phi i32 [ %ien, %rd_first ], [ %enc, %rd_cmp ]
  %cs0_n = phi i32 [ %mcs, %rd_first ], [ %cs0, %rd_cmp ]
  %ri1 = add i32 %ri, 1
  br label %rd_loop

after_read:
  %has_cr = icmp sgt i32 %ncrops, 0
  %lt3ch = icmp slt i32 %ch, 3
  %bad_rgb = and i1 %has_cr, %lt3ch
  br i1 %bad_rgb, label %err_need_rgb, label %init_res

err_need_rgb:
  call void @pbrt_err(ptr @s_spn_need_rgb)
  br label %free_loaded_err

init_res:
  %rok_res = call i32 @lml_img_init(ptr %result, i32 %w, i32 %h, i32 %ch, i32 %fmt, i32 %enc)
  %rg_res = icmp ne i32 %rok_res, 0
  br i1 %rg_res, label %split_prep, label %err_init_res
err_init_res:
  call void @pbrt_err(ptr @s_m_alloc_err)
  br label %free_loaded_err

split_prep:
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %nf = sitofp i32 %nin to float
  %nm1 = sub i32 %nin, 1
  %wh_pos0 = icmp sgt i32 %w, 0
  %wh_pos1 = icmp sgt i32 %h, 0
  %wh_pos = and i1 %wh_pos0, %wh_pos1
  br i1 %wh_pos, label %sy_loop, label %after_split

sy_loop:
  %sy = phi i32 [ 0, %split_prep ], [ %sy1, %sy_next ]
  %syd = icmp sge i32 %sy, %h
  br i1 %syd, label %after_split, label %sim_loop

sim_loop:
  %sim = phi i32 [ 0, %sy_loop ], [ %sim1, %sim_next ]
  %sx = phi i32 [ 0, %sy_loop ], [ %sx_after, %sim_next ]
  %simd = icmp sge i32 %sim, %nin
  br i1 %simd, label %sy_next, label %sim_body

sim_body:
  %sim64 = sext i32 %sim to i64
  %src_im = getelementptr %struct.PbrtImage, ptr %images, i64 %sim64
  %is_last = icmp eq i32 %sim, %nm1
  br i1 %is_last, label %last_x, label %mid_calc

last_x:
  %lx = phi i32 [ %sx, %sim_body ], [ %lx1, %last_xn ]
  %lxd = icmp sge i32 %lx, %w
  br i1 %lxd, label %sim_next, label %last_c
last_c:
  %lc = phi i32 [ 0, %last_x ], [ %lc1, %last_c ]
  %lv = call float @lml_img_get_channel(ptr %src_im, i32 %lx, i32 %sy, i32 %lc, i32 1)
  call void @lml_img_set_channel(ptr %result, i32 %lx, i32 %sy, i32 %lc, float %lv)
  %lc1 = add i32 %lc, 1
  %lcm = icmp slt i32 %lc1, %ch
  br i1 %lcm, label %last_c, label %last_xn
last_xn:
  %lx1 = add i32 %lx, 1
  br label %last_x

mid_calc:
  ; x1 = int(float(im+1)/float(n)*w + (2*(float(y)/float(h)) - 1)*w / -15.0f)
  %im_p1 = add i32 %sim, 1
  %im_p1f = sitofp i32 %im_p1 to float
  %frac_im = fdiv float %im_p1f, %nf
  %t1 = fmul float %frac_im, %wf
  %syf = sitofp i32 %sy to float
  %frac_y = fdiv float %syf, %hf
  %fy2 = fmul float 2.0, %frac_y
  %fy2m1 = fsub float %fy2, 1.0
  %t2n = fmul float %fy2m1, %wf
  %t2 = fdiv float %t2n, -15.0
  %x1f = fadd float %t1, %t2
  %x1 = fptosi float %x1f to i32
  %lim1_r = sub i32 %x1, 3 ; pad/2 = 3
  %l1_gt = icmp sgt i32 %lim1_r, %w
  %lim1 = select i1 %l1_gt, i32 %w, i32 %lim1_r
  %lim2_r = add i32 %x1, 3
  %l2_gt = icmp sgt i32 %lim2_r, %w
  %lim2 = select i1 %l2_gt, i32 %w, i32 %lim2_r
  br label %mid_x1

mid_x1:
  %mx = phi i32 [ %sx, %mid_calc ], [ %mx1, %mid_x1n ]
  %mxd = icmp sge i32 %mx, %lim1
  br i1 %mxd, label %mid_pad, label %mid_c1
mid_c1:
  %mc = phi i32 [ 0, %mid_x1 ], [ %mc1, %mid_c1 ]
  %mv = call float @lml_img_get_channel(ptr %src_im, i32 %mx, i32 %sy, i32 %mc, i32 1)
  call void @lml_img_set_channel(ptr %result, i32 %mx, i32 %sy, i32 %mc, float %mv)
  %mc1 = add i32 %mc, 1
  %mcm = icmp slt i32 %mc1, %ch
  br i1 %mcm, label %mid_c1, label %mid_x1n
mid_x1n:
  %mx1 = add i32 %mx, 1
  br label %mid_x1

mid_pad:
  %px = phi i32 [ %mx, %mid_x1 ], [ %px1, %mid_padn ]
  %pxd = icmp sge i32 %px, %lim2
  br i1 %pxd, label %sim_next, label %mid_pc
mid_pc:
  %pc = phi i32 [ 0, %mid_pad ], [ %pc1, %mid_pc ]
  call void @lml_img_set_channel(ptr %result, i32 %px, i32 %sy, i32 %pc, float 0.0)
  %pc1 = add i32 %pc, 1
  %pcm = icmp slt i32 %pc1, %ch
  br i1 %pcm, label %mid_pc, label %mid_padn
mid_padn:
  %px1 = add i32 %px, 1
  br label %mid_pad

sim_next:
  %sx_after = phi i32 [ %lx, %last_x ], [ %px, %mid_pad ]
  %sim1 = add i32 %sim, 1
  br label %sim_loop

sy_next:
  %sy1 = add i32 %sy, 1
  br label %sy_loop

after_split:
  br i1 %has_cr, label %build_crops, label %write_results

build_crops:
  ; borderWidth = 5, pad = 6 (already overflow-validated in val_crop_dims/val_crop_area)
  %csz64 = sext i32 %csz to i64
  %ncr64 = sext i32 %ncrops to i64
  %nm1_64 = sext i32 %nm1 to i64
  %c_box64 = add i64 %csz64, 10
  %xcr0_64 = mul i64 %c_box64, %nin64
  %xcr1_64 = mul i64 6, %nm1_64
  %xcr_64 = add i64 %xcr0_64, %xcr1_64
  %ncm1_64 = sub i64 %ncr64, 1
  %ycr0_64 = mul i64 %c_box64, %ncr64
  %ycr1_64 = mul i64 6, %ncm1_64
  %ycr_64 = add i64 %ycr0_64, %ycr1_64
  %xcr = trunc i64 %xcr_64 to i32
  %ycr = trunc i64 %ycr_64 to i32

  %cok_im = call i32 @lml_img_init(ptr %crops_im, i32 %xcr, i32 %ycr, i32 3, i32 2, i32 0)
  %cg_im = icmp ne i32 %cok_im, 0
  br i1 %cg_im, label %fill_white_y, label %free_res_err

fill_white_y:
  %wy = phi i32 [ 0, %build_crops ], [ %wy1, %fill_white_yn ]
  %wyd = icmp sge i32 %wy, %ycr
  br i1 %wyd, label %crops_loop, label %fill_white_x
fill_white_x:
  %wx = phi i32 [ 0, %fill_white_y ], [ %wx1, %fill_white_x ]
  call void @lml_img_set_channel(ptr %crops_im, i32 %wx, i32 %wy, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %crops_im, i32 %wx, i32 %wy, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %crops_im, i32 %wx, i32 %wy, i32 2, float 1.0)
  %wx1 = add i32 %wx, 1
  %wxm = icmp slt i32 %wx1, %xcr
  br i1 %wxm, label %fill_white_x, label %fill_white_yn
fill_white_yn:
  %wy1 = add i32 %wy, 1
  br label %fill_white_y

crops_loop:
  %ci = phi i32 [ 0, %fill_white_y ], [ %ci1, %crops_next ]
  %cid = icmp sge i32 %ci, %ncrops
  br i1 %cid, label %write_results, label %crop_body

crop_body:
  %ci64 = sext i32 %ci to i64
  %cx_p = getelementptr [3 x i32], ptr %crop_x, i64 0, i64 %ci64
  %cy_p = getelementptr [3 x i32], ptr %crop_y, i64 0, i64 %ci64
  %cx0 = load i32, ptr %cx_p, align 4
  %cy0 = load i32, ptr %cy_p, align 4
  %cx0_64 = sext i32 %cx0 to i64
  %cy0_64 = sext i32 %cy0 to i64
  %cx1_64 = add i64 %cx0_64, %csz64
  %cy1_64 = add i64 %cy0_64, %csz64

  ; edges[0]=(0.8, 0.15, 0.15), edges[1]=(0.15, 0.8, 0.15), edges[2]=(0.15, 0.15, 0.8)
  %is_c0 = icmp eq i32 %ci, 0
  %is_c1 = icmp eq i32 %ci, 1
  %er = select i1 %is_c0, float 0x3FE99999A0000000, float 0x3FC3333340000000
  %eg = select i1 %is_c1, float 0x3FE99999A0000000, float 0x3FC3333340000000
  %is_c2 = icmp eq i32 %ci, 2
  %eb = select i1 %is_c2, float 0x3FE99999A0000000, float 0x3FC3333340000000

  call void @splitn_draw_box(ptr %result, i64 %cx0_64, i64 %cy0_64, i64 %cx1_64, i64 %cy1_64, i64 5, float %er, float %eg, float %eb)
  %stride64 = add i64 %csz64, 16 ; cropSize + 2*5 + 6
  %oy0_64 = mul i64 %ci64, %stride64
  %oy_in64 = add i64 %oy0_64, 5
  %oy_end64 = add i64 %oy_in64, %csz64
  %oy_in = trunc i64 %oy_in64 to i32
  %wm1_64 = sext i32 %w to i64
  %hm1_64 = sext i32 %h to i64
  %w_max64 = sub i64 %wm1_64, 1
  %h_max64 = sub i64 %hm1_64, 1
  br label %ci_im_loop

ci_im_loop:
  %ii = phi i32 [ 0, %crop_body ], [ %ii1, %ci_im_next ]
  %iid = icmp sge i32 %ii, %nin
  br i1 %iid, label %crops_next, label %ci_im_body

ci_im_body:
  %ii64 = sext i32 %ii to i64
  %ox0_64 = mul i64 %ii64, %stride64
  %ox_in64 = add i64 %ox0_64, 5
  %ox_end64 = add i64 %ox_in64, %csz64
  %ox_in = trunc i64 %ox_in64 to i32
  call void @splitn_draw_box(ptr %crops_im, i64 %ox_in64, i64 %oy_in64, i64 %ox_end64, i64 %oy_end64, i64 5, float %er, float %eg, float %eb)
  %cim_src = getelementptr %struct.PbrtImage, ptr %images, i64 %ii64
  br label %cp_dy

cp_dy:
  %dy = phi i32 [ 0, %ci_im_body ], [ %dy1, %cp_dyn ]
  %dyd = icmp sge i32 %dy, %csz
  br i1 %dyd, label %ci_im_next, label %cp_dy_prep
cp_dy_prep:
  %dy64 = sext i32 %dy to i64
  %sy_r64 = add i64 %cy0_64, %dy64
  %sy_lt0 = icmp slt i64 %sy_r64, 0
  %sy_cl0 = select i1 %sy_lt0, i64 0, i64 %sy_r64
  %sy_gth = icmp sgt i64 %sy_cl0, %h_max64
  %sy_cl = select i1 %sy_gth, i64 %h_max64, i64 %sy_cl0
  %sy_c = trunc i64 %sy_cl to i32
  %oy_c = add i32 %oy_in, %dy
  br label %cp_dx
cp_dx:
  %dx = phi i32 [ 0, %cp_dy_prep ], [ %dx1, %cp_dx ]
  %dx64 = sext i32 %dx to i64
  %sx_r64 = add i64 %cx0_64, %dx64
  %sx_lt0 = icmp slt i64 %sx_r64, 0
  %sx_cl0 = select i1 %sx_lt0, i64 0, i64 %sx_r64
  %sx_gtw = icmp sgt i64 %sx_cl0, %w_max64
  %sx_cl = select i1 %sx_gtw, i64 %w_max64, i64 %sx_cl0
  %sx_c = trunc i64 %sx_cl to i32
  %ox_c = add i32 %ox_in, %dx
  %vr = call float @lml_img_get_channel(ptr %cim_src, i32 %sx_c, i32 %sy_c, i32 0, i32 1)
  %vg = call float @lml_img_get_channel(ptr %cim_src, i32 %sx_c, i32 %sy_c, i32 1, i32 1)
  %vb = call float @lml_img_get_channel(ptr %cim_src, i32 %sx_c, i32 %sy_c, i32 2, i32 1)
  call void @lml_img_set_channel(ptr %crops_im, i32 %ox_c, i32 %oy_c, i32 0, float %vr)
  call void @lml_img_set_channel(ptr %crops_im, i32 %ox_c, i32 %oy_c, i32 1, float %vg)
  call void @lml_img_set_channel(ptr %crops_im, i32 %ox_c, i32 %oy_c, i32 2, float %vb)
  %dx1 = add i32 %dx, 1
  %dxm = icmp slt i32 %dx1, %csz
  br i1 %dxm, label %cp_dx, label %cp_dyn
cp_dyn:
  %dy1 = add i32 %dy, 1
  br label %cp_dy

ci_im_next:
  %ii1 = add i32 %ii, 1
  br label %ci_im_loop

crops_next:
  %ci1 = add i32 %ci, 1
  br label %crops_loop

write_results:
  %wok1 = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %result, ptr %out_meta)
  %wg1 = icmp ne i32 %wok1, 0
  br i1 %wg1, label %chk_wr_crops, label %wr1_fail

wr1_fail:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_m_nl)
  br label %cleanup_all

chk_wr_crops:
  br i1 %has_cr, label %wr_crops, label %cleanup_all

wr_crops:
  %cpath = call ptr @make_crops_path(ptr %outf)
  %cp_null = icmp eq ptr %cpath, null
  br i1 %cp_null, label %free_res_err, label %wr_crops_do
wr_crops_do:
  %wok2 = call i32 @imgtool_write_image_exr_meta(ptr %cpath, ptr %crops_im, ptr %out_meta)
  %wg2 = icmp ne i32 %wok2, 0
  br i1 %wg2, label %wr2_done, label %wr2_fail
wr2_fail:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr %cpath)
  call void @pbrt_err(ptr @s_m_nl)
  br label %wr2_done
wr2_done:
  call void @lml_free(ptr %cpath)
  %rc_cr = select i1 %wg2, i32 0, i32 1
  br label %cleanup_all

free_res_err:
  call void @pbrt_err(ptr @s_m_alloc_err)
  br label %cleanup_all

cleanup_all:
  %rc_fin = phi i32 [ 1, %wr1_fail ], [ 0, %chk_wr_crops ], [ %rc_cr, %wr2_done ], [ 1, %free_res_err ]
  call void @lml_img_free(ptr %crops_im)
  call void @lml_img_free(ptr %result)
  br label %free_all_imgs

free_loaded_err:
  %n_to_free = phi i32 [ %ri, %rd_fail ], [ %ri_inc, %rd_incompat ], [ %nin, %err_need_rgb ], [ %nin, %err_init_res ]
  br label %free_all_imgs

free_all_imgs:
  %nf_tot = phi i32 [ %nin, %cleanup_all ], [ %n_to_free, %free_loaded_err ]
  %rc_out = phi i32 [ %rc_fin, %cleanup_all ], [ 1, %free_loaded_err ]
  br label %fl_free

fl_free:
  %fi = phi i32 [ 0, %free_all_imgs ], [ %fi1, %fl_free_step ]
  %fd = icmp sge i32 %fi, %nf_tot
  br i1 %fd, label %fl_done, label %fl_free_step
fl_free_step:
  %fi64 = sext i32 %fi to i64
  %fimp = getelementptr %struct.PbrtImage, ptr %images, i64 %fi64
  call void @lml_img_free(ptr %fimp)
  %fi1 = add i32 %fi, 1
  br label %fl_free
fl_done:
  call void @lml_free(ptr %images)
  call void @lml_free(ptr %infiles)
  ret i32 %rc_out
}

; ============================================================================
; 16. imgtool noisybit [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_noisybit(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %pix_str = alloca ptr, align 8
  %pix = alloca [2 x i32], align 4
  %width = alloca i32, align 4
  %sigma = alloca float, align 4
  %n_inst = alloca i32, align 4
  %img = alloca %struct.PbrtImage, align 8
  %rng = alloca %struct.PbrtRNG, align 8
  %buf = alloca %struct.LmlByteBuf, align 8

  %pxp = getelementptr [2 x i32], ptr %pix, i64 0, i64 0
  %pyp = getelementptr [2 x i32], ptr %pix, i64 0, i64 1
  store i32 0, ptr %pxp, align 4
  store i32 0, ptr %pyp, align 4
  store i32 10, ptr %width, align 4
  store float 1.0, ptr %sigma, align 4
  store i32 100, ptr %n_inst, align 4
  store ptr null, ptr %pix_str, align 8
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %fname = phi ptr [ null, %entry ], [ %fname_n, %anext ]
  %i = load i32, ptr %idx, align 4
  %done_a = icmp sge i32 %i, %argc
  br i1 %done_a, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_pixel, ptr %pix_str)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %parse_pix, label %p2
parse_pix:
  %psp = load ptr, ptr %pix_str, align 8
  %ppok = call i32 @imgtool_parse_csv_i32s(ptr %psp, ptr %pix, i32 2)
  %ppg = icmp ne i32 %ppok, 0
  br i1 %ppg, label %anext, label %bad_req

p2:
  %r2 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_width, ptr %width)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3

p3:
  %r3 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_sigma, ptr %sigma)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %p4

p4:
  %r4 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_m_n, ptr %n_inst)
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
  br i1 %isf, label %bad_req, label %chk_fn
chk_fn:
  %has_fn = icmp ne ptr %fname, null
  br i1 %has_fn, label %bad_req, label %anext

anext:
  %fname_n = phi ptr [ %fname, %parse_pix ], [ %fname, %p2_ok ], [ %fname, %p3_ok ],
                     [ %fname, %p4_ok ], [ %arg, %chk_fn ]
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_nbt_usage)
  ret i32 1

chk_req:
  %no_fn = icmp eq ptr %fname, null
  br i1 %no_fn, label %bad_req, label %chk_fn_emp

chk_fn_emp:
  %fn_c0 = load i8, ptr %fname, align 1
  %fn_emp = icmp eq i8 %fn_c0, 0
  br i1 %fn_emp, label %bad_req, label %do_read

do_read:
  %rok = call i32 @pbrt_image_read(ptr %fname, ptr %img)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %chk_im, label %err_read

err_read:
  call void @pbrt_err(ptr @s_m_read_err)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_m_nl)
  ret i32 1

chk_im:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %chp, align 4
  %lt3 = icmp slt i32 %ch, 3
  br i1 %lt3, label %err_rgb, label %chk_bounds

err_rgb:
  call void @pbrt_err(ptr @s_nbt_need_rgb)
  call void @lml_img_free(ptr %img)
  ret i32 1

chk_bounds:
  %px = load i32, ptr %pxp, align 4
  %py = load i32, ptr %pyp, align 4
  %rad = load i32, ptr %width, align 4
  %n = load i32, ptr %n_inst, align 4

  ; Perform bounds arithmetic in 64-bit to prevent i32 wraparound on extreme pixel/width values.
  %px64_b = sext i32 %px to i64
  %py64_b = sext i32 %py to i64
  %rad64_b = sext i32 %rad to i64
  %w64_b = sext i32 %w to i64
  %h64_b = sext i32 %h to i64
  %rad_neg = icmp slt i64 %rad64_b, 0
  %xlo = sub i64 %px64_b, %rad64_b
  %xhi = add i64 %px64_b, %rad64_b
  %ylo = sub i64 %py64_b, %rad64_b
  %yhi = add i64 %py64_b, %rad64_b
  %b0 = icmp slt i64 %xlo, 0
  %b1 = icmp sge i64 %xhi, %w64_b
  %b2 = icmp slt i64 %ylo, 0
  %b3 = icmp sge i64 %yhi, %h64_b
  %o01 = or i1 %b0, %b1
  %o23 = or i1 %b2, %b3
  %o0123 = or i1 %o01, %o23
  %oob = or i1 %rad_neg, %o0123
  br i1 %oob, label %err_oob, label %chk_over

err_oob:
  call void @lml_buf_init(ptr %buf)
  %e0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %fname)
  %e1_o = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nbt_oob0)
  %px64 = sext i32 %px to i64
  %py64 = sext i32 %py to i64
  %rad64 = sext i32 %rad to i64
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  call void @lml_fmt_i64(ptr %buf, i64 %px64)
  %e2_o = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nbt_oob1)
  call void @lml_fmt_i64(ptr %buf, i64 %py64)
  %e3_o = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nbt_oob2)
  call void @lml_fmt_i64(ptr %buf, i64 %rad64)
  %e4_o = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nbt_oob3)
  call void @lml_fmt_i64(ptr %buf, i64 %w64)
  %e5_o = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nbt_oob1)
  call void @lml_fmt_i64(ptr %buf, i64 %h64)
  %e6_o = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nbt_oob4)
  %edp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %elp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %ed = load ptr, ptr %edp, align 8
  %el = load i32, ptr %elp, align 4
  call void @lml_stderr_write(ptr %ed, i32 %el)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  ret i32 1

chk_over:
  %r64 = sext i32 %rad to i64
  %r2_64 = shl i64 %r64, 1
  %side = add i64 %r2_64, 1
  %npix = mul i64 %side, %side
  %n64 = sext i32 %n to i64
  %n3 = mul i64 %n64, 3
  %n_le0 = icmp sle i32 %n, 0
  %under = icmp slt i64 %n3, %npix
  %bad_n = or i1 %n_le0, %under
  br i1 %bad_n, label %err_under, label %run_m

err_under:
  call void @pbrt_err(ptr @s_nbt_under)
  call void @lml_img_free(ptr %img)
  ret i32 1

run_m:
  call void @lml_rng_init_default(ptr %rng)
  call void @lml_buf_init(ptr %buf)
  %blp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1

  %fd_m = call i64 @lml_fs_open(ptr @s_m_csv, i32 1, i32 420)
  %bad_fm = icmp slt i64 %fd_m, 0
  br i1 %bad_fm, label %err_open_m, label %m_iloop

err_open_m:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr @s_m_csv)
  call void @pbrt_err(ptr @s_m_nl)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  ret i32 1

m_iloop:
  %mi = phi i32 [ 0, %run_m ], [ %mi1, %m_inext ]
  %mid = icmp sge i32 %mi, %n
  br i1 %mid, label %m_flush_end, label %m_cloop

m_cloop:
  %mc = phi i32 [ 0, %m_iloop ], [ %mc1, %m_cnext ]
  %mcd = icmp sge i32 %mc, 3
  br i1 %mcd, label %m_inext, label %m_dxloop

m_dxloop:
  %neg_r = sub i32 0, %rad
  br label %m_dx

m_dx:
  %dx = phi i32 [ %neg_r, %m_dxloop ], [ %dx1, %m_dxnext ]
  %dxd = icmp sgt i32 %dx, %rad
  br i1 %dxd, label %m_row_end, label %m_dy

m_dy:
  %dy = phi i32 [ %neg_r, %m_dx ], [ %dy1, %m_dy ]
  %u = call float @lml_rng_uniform_f32(ptr %rng)
  %noise = call float @imgtool_sample_normal(float %u, float 0.0, float 0x3FB99999A0000000) ; sigma=0.1f
  %sx = add i32 %px, %dx
  %sy = add i32 %py, %dy
  %pv = call float @lml_img_get_channel(ptr %img, i32 %sx, i32 %sy, i32 %mc, i32 1)
  %val = fadd float %pv, %noise
  %gt_x = icmp sgt i32 %dx, %neg_r
  %gt_y = icmp sgt i32 %dy, %neg_r
  %need_cm = or i1 %gt_x, %gt_y
  %pfx = select i1 %need_cm, i8 44, i8 32 ; ',' or ' '
  %mp0 = call i32 @lml_buf_push_u8(ptr %buf, i8 %pfx)
  call void @imgtool_fmt_f32_fixed6(ptr %buf, float %val)
  %mp1 = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  %dy1 = add i32 %dy, 1
  %dym = icmp sle i32 %dy1, %rad
  br i1 %dym, label %m_dy, label %m_dxnext

m_dxnext:
  %dx1 = add i32 %dx, 1
  br label %m_dx

m_row_end:
  %pnl = call i32 @lml_buf_push_u8(ptr %buf, i8 10)
  %bl = load i32, ptr %blp, align 4
  %big = icmp sge i32 %bl, 65536
  br i1 %big, label %m_fl, label %m_cnext
m_fl:
  %fok = call i32 @flush_fd_buf(i64 %fd_m, ptr %buf)
  %fg = icmp ne i32 %fok, 0
  br i1 %fg, label %m_cnext, label %err_wr_m

m_cnext:
  %mc1 = add i32 %mc, 1
  br label %m_cloop

m_inext:
  %mi1 = add i32 %mi, 1
  br label %m_iloop

m_flush_end:
  %fok_e = call i32 @flush_fd_buf(i64 %fd_m, ptr %buf)
  %cl_m = call i32 @lml_fs_close(i64 %fd_m)
  %fg_e0 = icmp ne i32 %fok_e, 0
  %cl_m_ok = icmp eq i32 %cl_m, 0
  %fg_e = and i1 %fg_e0, %cl_m_ok
  br i1 %fg_e, label %run_b, label %err_wr_m_closed

err_wr_m:
  %_lml_cl_2 = call i32 @lml_fs_close(i64 %fd_m)
  br label %err_wr_m_closed
err_wr_m_closed:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr @s_m_csv)
  call void @pbrt_err(ptr @s_m_nl)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  ret i32 1

run_b:
  %fd_b = call i64 @lml_fs_open(ptr @s_b_csv, i32 1, i32 420)
  %bad_fb = icmp slt i64 %fd_b, 0
  br i1 %bad_fb, label %err_open_b, label %b_iloop

err_open_b:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr @s_b_csv)
  call void @pbrt_err(ptr @s_m_nl)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  ret i32 1

b_iloop:
  %bi = phi i32 [ 0, %run_b ], [ %bi1, %b_inext ]
  %bid = icmp sge i32 %bi, %n
  br i1 %bid, label %b_flush_end, label %b_cloop

b_cloop:
  %bc = phi i32 [ 0, %b_iloop ], [ %bc1, %b_cloop ]
  %bv = call float @lml_img_get_channel(ptr %img, i32 %px, i32 %py, i32 %bc, i32 1)
  call void @imgtool_fmt_f32_fixed6(ptr %buf, float %bv)
  %bnl = call i32 @lml_buf_push_u8(ptr %buf, i8 10)
  %bc1 = add i32 %bc, 1
  %bcm = icmp slt i32 %bc1, 3
  br i1 %bcm, label %b_cloop, label %b_chk_fl

b_chk_fl:
  %bl_b = load i32, ptr %blp, align 4
  %big_b = icmp sge i32 %bl_b, 65536
  br i1 %big_b, label %b_fl, label %b_inext
b_fl:
  %bfok = call i32 @flush_fd_buf(i64 %fd_b, ptr %buf)
  %bfg = icmp ne i32 %bfok, 0
  br i1 %bfg, label %b_inext, label %err_wr_b

b_inext:
  %bi1 = add i32 %bi, 1
  br label %b_iloop

b_flush_end:
  %bfok_e = call i32 @flush_fd_buf(i64 %fd_b, ptr %buf)
  %cl_b = call i32 @lml_fs_close(i64 %fd_b)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  %bfg_e0 = icmp ne i32 %bfok_e, 0
  %cl_b_ok = icmp eq i32 %cl_b, 0
  %bfg_e = and i1 %bfg_e0, %cl_b_ok
  br i1 %bfg_e, label %ret_ok, label %err_wr_b_msg

err_wr_b:
  %_lml_cl_4 = call i32 @lml_fs_close(i64 %fd_b)
  call void @lml_buf_free(ptr %buf)
  call void @lml_img_free(ptr %img)
  br label %err_wr_b_msg
err_wr_b_msg:
  call void @pbrt_err(ptr @s_m_write_err)
  call void @pbrt_err(ptr @s_b_csv)
  call void @pbrt_err(ptr @s_m_nl)
  ret i32 1

ret_ok:
  ret i32 0
}
