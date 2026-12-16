; apps/imgtool/imgtool_main.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 imgtool CLI.

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare void @pbrt_colorspace_init_std(ptr, ptr, ptr, ptr)
declare void @pbrt_ensure_io_hooks()
declare void @lml_parallel_cleanup()
declare void @pbrt_err(ptr)
declare i32 @lml_str_eq(ptr, ptr)

declare i32 @imgtool_cmd_info(i32, ptr)
declare i32 @imgtool_cmd_diff(i32, ptr)
declare i32 @imgtool_cmd_convert(i32, ptr, i32)
declare i32 @imgtool_cmd_bloom(i32, ptr)
declare i32 @imgtool_cmd_cat(i32, ptr)
declare i32 @imgtool_cmd_average(i32, ptr)
declare i32 @imgtool_cmd_whitebalance(i32, ptr)
declare i32 @imgtool_cmd_makeequiarea(i32, ptr)
declare i32 @imgtool_cmd_makesky(i32, ptr)
declare i32 @imgtool_cmd_error(i32, ptr)
declare i32 @imgtool_cmd_falsecolor(i32, ptr)
declare i32 @imgtool_cmd_scalenormalmap(i32, ptr)
declare i32 @imgtool_cmd_makeemitters(i32, ptr)
declare i32 @imgtool_cmd_assemble(i32, ptr)
declare i32 @imgtool_cmd_splitn(i32, ptr)
declare i32 @imgtool_cmd_noisybit(i32, ptr)

@s_c_info = private unnamed_addr constant [5 x i8] c"info\00", align 1
@s_c_diff = private unnamed_addr constant [5 x i8] c"diff\00", align 1
@s_c_convert = private unnamed_addr constant [8 x i8] c"convert\00", align 1
@s_c_aces1 = private unnamed_addr constant [11 x i8] c"acesfilmic\00", align 1
@s_c_aces2 = private unnamed_addr constant [12 x i8] c"aces-filmic\00", align 1
@s_c_bloom = private unnamed_addr constant [6 x i8] c"bloom\00", align 1
@s_c_cat = private unnamed_addr constant [4 x i8] c"cat\00", align 1
@s_c_average = private unnamed_addr constant [8 x i8] c"average\00", align 1
@s_c_avg = private unnamed_addr constant [4 x i8] c"avg\00", align 1
@s_c_wb = private unnamed_addr constant [13 x i8] c"whitebalance\00", align 1
@s_c_equi = private unnamed_addr constant [13 x i8] c"makeequiarea\00", align 1
@s_c_sky = private unnamed_addr constant [8 x i8] c"makesky\00", align 1
@s_c_error = private unnamed_addr constant [6 x i8] c"error\00", align 1
@s_c_fc = private unnamed_addr constant [11 x i8] c"falsecolor\00", align 1
@s_c_snm = private unnamed_addr constant [15 x i8] c"scalenormalmap\00", align 1
@s_c_emit = private unnamed_addr constant [13 x i8] c"makeemitters\00", align 1
@s_c_assemble = private unnamed_addr constant [9 x i8] c"assemble\00", align 1
@s_c_splitn = private unnamed_addr constant [7 x i8] c"splitn\00", align 1
@s_c_noisybit = private unnamed_addr constant [9 x i8] c"noisybit\00", align 1
@s_c_help = private unnamed_addr constant [5 x i8] c"help\00", align 1
@s_c_h1 = private unnamed_addr constant [6 x i8] c"-help\00", align 1
@s_c_h2 = private unnamed_addr constant [7 x i8] c"--help\00", align 1
@s_c_h3 = private unnamed_addr constant [3 x i8] c"-h\00", align 1

@s_unk_0 = private unnamed_addr constant [27 x i8] c"imgtool: unknown command \22\00", align 1
@s_unk_1 = private unnamed_addr constant [4 x i8] c"\22.\0A\00", align 1

@s_help_txt = private unnamed_addr constant [1434 x i8] c"usage: imgtool <command> [options]\0A\0Awhere <command> is:\0A  assemble         Assemble cropped EXR tile images into a single composite image.\0A  average / avg    Average multiple images matching a prefix or file list.\0A  bloom            Apply Gaussian bloom to pixels brighter than --level.\0A  cat              Print pixel values to stdout (--csv, --list, --sort).\0A  convert          Convert format & process (--acesfilmic, --scale, --gamma, --tonemap, --colorspace, --crop, --bw, --despike, --flipy, --fp16, --clamp, --preservecolors, --repeatpix, --channels).\0A  acesfilmic       Alias for convert --acesfilmic.\0A  diff             Compare image vs --reference (MAE, MSE, MRSE, FLIP).\0A  error            Compute mean error & variance over a set of images vs --reference.\0A  falsecolor       Generate Viridis or +/- false color visualization.\0A  info             Print resolution, pixel format, colorspace, and channel stats.\0A  makeemitters     Emit pbrt bilinear area lights for image pixels.\0A  makeequiarea     Convert lat-long env map to equal-area parameterization.\0A  makesky          Generate Hosek-Wilkie spectral sky environment map (ACES).\0A  noisybit         Generate noisy pixel neighborhood CSVs (m.csv, b.csv).\0A  scalenormalmap   Scale x/y of a normal map.\0A  splitn           Create diagonal split-screen composite (and optional --crop sheet).\0A  whitebalance     Bradford white balance (--illuminant, --temperature, --primaries).\0A\00", align 1

define dso_local i32 @pbrt_entry() nounwind {
entry:
  call void @pbrt_colorspace_init_std(ptr null, ptr null, ptr null, ptr null)
  call void @pbrt_ensure_io_hooks()
  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  %lt2 = icmp slt i32 %argc, 2
  br i1 %lt2, label %show_help, label %dispatch

show_help:
  call void @pbrt_err(ptr @s_help_txt)
  ret i32 0

dispatch:
  %cp = getelementptr ptr, ptr %argv, i64 1
  %cmd = load ptr, ptr %cp, align 8

  %is_info = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_info)
  %b_info = icmp ne i32 %is_info, 0
  br i1 %b_info, label %do_info, label %c_diff
do_info:
  %r_info = call i32 @imgtool_cmd_info(i32 %argc, ptr %argv)
  br label %finish

c_diff:
  %is_diff = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_diff)
  %b_diff = icmp ne i32 %is_diff, 0
  br i1 %b_diff, label %do_diff, label %c_convert
do_diff:
  %r_diff = call i32 @imgtool_cmd_diff(i32 %argc, ptr %argv)
  br label %finish

c_convert:
  %is_cvt = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_convert)
  %b_cvt = icmp ne i32 %is_cvt, 0
  br i1 %b_cvt, label %do_cvt, label %c_aces
do_cvt:
  %r_cvt = call i32 @imgtool_cmd_convert(i32 %argc, ptr %argv, i32 0)
  br label %finish

c_aces:
  %is_a1 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_aces1)
  %is_a2 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_aces2)
  %ia = or i32 %is_a1, %is_a2
  %b_aces = icmp ne i32 %ia, 0
  br i1 %b_aces, label %do_aces, label %c_bloom
do_aces:
  %r_aces = call i32 @imgtool_cmd_convert(i32 %argc, ptr %argv, i32 1)
  br label %finish

c_bloom:
  %is_bl = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_bloom)
  %b_bl = icmp ne i32 %is_bl, 0
  br i1 %b_bl, label %do_bl, label %c_cat
do_bl:
  %r_bl = call i32 @imgtool_cmd_bloom(i32 %argc, ptr %argv)
  br label %finish

c_cat:
  %is_cat = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_cat)
  %b_cat = icmp ne i32 %is_cat, 0
  br i1 %b_cat, label %do_cat, label %c_avg
do_cat:
  %r_cat = call i32 @imgtool_cmd_cat(i32 %argc, ptr %argv)
  br label %finish

c_avg:
  %is_av1 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_average)
  %is_av2 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_avg)
  %iav = or i32 %is_av1, %is_av2
  %b_avg = icmp ne i32 %iav, 0
  br i1 %b_avg, label %do_avg, label %c_wb
do_avg:
  %r_avg = call i32 @imgtool_cmd_average(i32 %argc, ptr %argv)
  br label %finish

c_wb:
  %is_wb = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_wb)
  %b_wb = icmp ne i32 %is_wb, 0
  br i1 %b_wb, label %do_wb, label %c_equi
do_wb:
  %r_wb = call i32 @imgtool_cmd_whitebalance(i32 %argc, ptr %argv)
  br label %finish

c_equi:
  %is_eq = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_equi)
  %b_eq = icmp ne i32 %is_eq, 0
  br i1 %b_eq, label %do_eq, label %c_sky
do_eq:
  %r_eq = call i32 @imgtool_cmd_makeequiarea(i32 %argc, ptr %argv)
  br label %finish

c_sky:
  %is_sky = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_sky)
  %b_sky = icmp ne i32 %is_sky, 0
  br i1 %b_sky, label %do_sky, label %c_error
do_sky:
  %r_sky = call i32 @imgtool_cmd_makesky(i32 %argc, ptr %argv)
  br label %finish

c_error:
  %is_er = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_error)
  %b_er = icmp ne i32 %is_er, 0
  br i1 %b_er, label %do_er, label %c_fc
do_er:
  %r_er = call i32 @imgtool_cmd_error(i32 %argc, ptr %argv)
  br label %finish

c_fc:
  %is_fc = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_fc)
  %b_fc = icmp ne i32 %is_fc, 0
  br i1 %b_fc, label %do_fc, label %c_snm
do_fc:
  %r_fc = call i32 @imgtool_cmd_falsecolor(i32 %argc, ptr %argv)
  br label %finish

c_snm:
  %is_snm = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_snm)
  %b_snm = icmp ne i32 %is_snm, 0
  br i1 %b_snm, label %do_snm, label %c_emit
do_snm:
  %r_snm = call i32 @imgtool_cmd_scalenormalmap(i32 %argc, ptr %argv)
  br label %finish

c_emit:
  %is_em = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_emit)
  %b_em = icmp ne i32 %is_em, 0
  br i1 %b_em, label %do_em, label %c_asm
do_em:
  %r_em = call i32 @imgtool_cmd_makeemitters(i32 %argc, ptr %argv)
  br label %finish

c_asm:
  %is_asm = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_assemble)
  %b_asm = icmp ne i32 %is_asm, 0
  br i1 %b_asm, label %do_asm, label %c_spn
do_asm:
  %r_asm = call i32 @imgtool_cmd_assemble(i32 %argc, ptr %argv)
  br label %finish

c_spn:
  %is_spn = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_splitn)
  %b_spn = icmp ne i32 %is_spn, 0
  br i1 %b_spn, label %do_spn, label %c_nbt
do_spn:
  %r_spn = call i32 @imgtool_cmd_splitn(i32 %argc, ptr %argv)
  br label %finish

c_nbt:
  %is_nbt = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_noisybit)
  %b_nbt = icmp ne i32 %is_nbt, 0
  br i1 %b_nbt, label %do_nbt, label %c_help
do_nbt:
  %r_nbt = call i32 @imgtool_cmd_noisybit(i32 %argc, ptr %argv)
  br label %finish

c_help:
  %h0 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_help)
  %h1 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_h1)
  %h2 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_h2)
  %h3 = call i32 @lml_str_eq(ptr %cmd, ptr @s_c_h3)
  %ha = or i32 %h0, %h1
  %hb = or i32 %h2, %h3
  %hc = or i32 %ha, %hb
  %b_h = icmp ne i32 %hc, 0
  br i1 %b_h, label %show_help, label %unknown

unknown:
  call void @pbrt_err(ptr @s_unk_0)
  call void @pbrt_err(ptr %cmd)
  call void @pbrt_err(ptr @s_unk_1)
  call void @pbrt_err(ptr @s_help_txt)
  br label %finish

finish:
  %rc = phi i32 [ %r_info, %do_info ], [ %r_diff, %do_diff ], [ %r_cvt, %do_cvt ],
                [ %r_aces, %do_aces ], [ %r_bl, %do_bl ], [ %r_cat, %do_cat ],
                [ %r_avg, %do_avg ], [ %r_wb, %do_wb ], [ %r_eq, %do_eq ],
                [ %r_sky, %do_sky ], [ %r_er, %do_er ], [ %r_fc, %do_fc ],
                [ %r_snm, %do_snm ], [ %r_em, %do_em ], [ %r_asm, %do_asm ],
                [ %r_spn, %do_spn ], [ %r_nbt, %do_nbt ], [ 1, %unknown ]
  call void @lml_parallel_cleanup()
  ret i32 %rc
}
