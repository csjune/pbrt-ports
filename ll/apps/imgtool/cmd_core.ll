; apps/imgtool/cmd_core.ll -- Core imgtool subcommands:
;   info, diff (MAE/MSE/MRSE/FLIP), convert (incl. acesfilmic), bloom, cat.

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

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare void @lml_stdout_write(ptr, i32)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr)

declare void @pbrt_out(ptr)
declare void @pbrt_err(ptr)
declare void @pbrt_warn(ptr)
declare void @lml_parallel_init(i32)
declare i32 @lml_thread_affinity_cpu_count()
declare void @pbrt_ensure_io_hooks()
declare void @pbrt_append_f32(ptr, float)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)

declare float @llvm.fabs.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.fmuladd.f32(float, float, float)
declare { i32, i1 } @llvm.smul.with.overflow.i32(i32, i32)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)
declare float @lml_powf(float, float)
declare float @lml_aces_filmic_fit(float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)

declare ptr @pbrt_colorspace_srgb()
declare ptr @pbrt_colorspace_get_named(ptr)

declare i32 @imgtool_read_image_meta(ptr, ptr, ptr)
declare i32 @imgtool_write_image_cs(ptr, ptr, i32)
declare i32 @imgtool_write_image_exr_meta(ptr, ptr, ptr)
declare i32 @imgtool_cs_compat(i32, i32)
declare i32 @imgtool_image_clone(ptr, ptr)
declare i32 @imgtool_image_convert_format(ptr, ptr, i32)
declare i32 @imgtool_image_crop(ptr, ptr, i32, i32, i32, i32)
declare i32 @imgtool_image_select_channels(ptr, ptr, ptr, i32)
declare void @imgtool_image_flip_y_inplace(ptr)
declare i32 @imgtool_gaussian_filter(ptr, ptr, i32, float)
declare float @imgtool_image_average(ptr, ptr)
declare float @imgtool_image_diff_metric(ptr, ptr, i32, ptr, ptr)
declare void @imgtool_convert_cs_mat(ptr, ptr, ptr)
declare ptr @imgtool_meta_to_colorspace(ptr, ptr)
declare void @imgtool_fmt_f64_general(ptr, double, i32)
declare void @imgtool_fmt_f64_general_pad(ptr, double, i32, i32)
declare i32 @imgtool_arg_str(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_i32(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_f32(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_arg_bool(i32, ptr, ptr, ptr, ptr)
declare i32 @imgtool_parse_csv_i32s(ptr, ptr, i32)

declare i32 @lml_flip_compute(ptr, ptr, i32, i32, float, ptr, ptr)

; ============================================================================
; Shared String Constants
; ============================================================================

@s_colon_nl = private unnamed_addr constant [3 x i8] c":\0A\00", align 1
@s_res_pfx = private unnamed_addr constant [14 x i8] c"\09resolution (\00", align 1
@s_comma_sp = private unnamed_addr constant [3 x i8] c", \00", align 1
@s_rparen_nl = private unnamed_addr constant [3 x i8] c")\0A\00", align 1
@s_pfmt_pfx = private unnamed_addr constant [16 x i8] c"\09pixel format: \00", align 1
@s_u256 = private unnamed_addr constant [6 x i8] c"U256\0A\00", align 1
@s_half = private unnamed_addr constant [6 x i8] c"Half\0A\00", align 1
@s_float = private unnamed_addr constant [7 x i8] c"Float\0A\00", align 1
@s_cs_pfx = private unnamed_addr constant [16 x i8] c"\09color space : \00", align 1
@s_cs_srgb = private unnamed_addr constant [6 x i8] c"sRGB\0A\00", align 1
@s_cs_p3 = private unnamed_addr constant [8 x i8] c"DCI-P3\0A\00", align 1
@s_cs_2020 = private unnamed_addr constant [9 x i8] c"rec2020\0A\00", align 1
@s_cs_aces = private unnamed_addr constant [6 x i8] c"ACES\0A\00", align 1
@s_cs_unspec = private unnamed_addr constant [16 x i8] c" (unspecified)\0A\00", align 1
@s_cs_cr = private unnamed_addr constant [5 x i8] c" r: \00", align 1
@s_cs_cg = private unnamed_addr constant [5 x i8] c" g: \00", align 1
@s_cs_cb = private unnamed_addr constant [5 x i8] c" b: \00", align 1
@s_cs_cw = private unnamed_addr constant [5 x i8] c" w: \00", align 1
@s_rgb_def = private unnamed_addr constant [6 x i8] c"R,G,B\00", align 1
@s_diff_cs_mis = private unnamed_addr constant [42 x i8] c"imgtool diff: image color spaces differ.\0A\00", align 1
@s_cat_bad_arg = private unnamed_addr constant [32 x i8] c"imgtool cat: invalid argument.\0A\00", align 1
@s_fres_pfx = private unnamed_addr constant [19 x i8] c"\09full resolution (\00", align 1
@s_pb_pfx = private unnamed_addr constant [16 x i8] c"\09pixel bounds (\00", align 1
@s_pb_mid = private unnamed_addr constant [6 x i8] c") - (\00", align 1
@s_rt_pfx = private unnamed_addr constant [15 x i8] c"\09render time: \00", align 1
@s_camera = private unnamed_addr constant [21 x i8] c"\09camera from world: \00", align 1
@s_ndc = private unnamed_addr constant [18 x i8] c"\09NDC from world: \00", align 1
@s_open_row = private unnamed_addr constant [3 x i8] c"[ \00", align 1
@s_new_row = private unnamed_addr constant [7 x i8] c" ], [ \00", align 1
@s_close_matrix = private unnamed_addr constant [6 x i8] c" ] ]\0A\00", align 1
@s_spp_pfx = private unnamed_addr constant [21 x i8] c"\09samples per pixel: \00", align 1
@s_mse_pfx = private unnamed_addr constant [27 x i8] c"\09MSE vs. reference image: \00", align 1
@s_ch_hdr = private unnamed_addr constant [12 x i8] c"\09Channels:\0A\00", align 1
@s_ch_pad = private unnamed_addr constant [25 x i8] c"\09                       \00", align 1
@s_ch_min = private unnamed_addr constant [7 x i8] c": min \00", align 1
@s_ch_max = private unnamed_addr constant [6 x i8] c" max \00", align 1
@s_ch_avg = private unnamed_addr constant [6 x i8] c" avg \00", align 1
@s_ch_inf0 = private unnamed_addr constant [3 x i8] c" (\00", align 1
@s_ch_inf1 = private unnamed_addr constant [12 x i8] c" infinite, \00", align 1
@s_ch_nan1 = private unnamed_addr constant [16 x i8] c" not-a-number)\0A\00", align 1
@s_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@s_sp = private unnamed_addr constant [2 x i8] c" \00", align 1
@s_h_sp = private unnamed_addr constant [3 x i8] c"h \00", align 1
@s_m_sp = private unnamed_addr constant [3 x i8] c"m \00", align 1
@s_s_tot = private unnamed_addr constant [10 x i8] c"s (total \00", align 1
@s_s_end = private unnamed_addr constant [4 x i8] c"s)\0A\00", align 1
@s_s_raw_end = private unnamed_addr constant [3 x i8] c"s\0A\00", align 1

@s_f_outfile = private unnamed_addr constant [8 x i8] c"outfile\00", align 1
@s_f_ref = private unnamed_addr constant [10 x i8] c"reference\00", align 1
@s_f_metric = private unnamed_addr constant [7 x i8] c"metric\00", align 1
@s_f_channels = private unnamed_addr constant [9 x i8] c"channels\00", align 1
@s_f_crop = private unnamed_addr constant [5 x i8] c"crop\00", align 1
@s_f_difftol = private unnamed_addr constant [8 x i8] c"difftol\00", align 1
@s_f_aces1 = private unnamed_addr constant [11 x i8] c"acesfilmic\00", align 1
@s_f_aces2 = private unnamed_addr constant [12 x i8] c"aces-filmic\00", align 1
@s_f_bw = private unnamed_addr constant [3 x i8] c"bw\00", align 1
@s_f_clamp = private unnamed_addr constant [6 x i8] c"clamp\00", align 1
@s_f_colorspace = private unnamed_addr constant [11 x i8] c"colorspace\00", align 1
@s_f_despike = private unnamed_addr constant [8 x i8] c"despike\00", align 1
@s_f_flipy = private unnamed_addr constant [6 x i8] c"flipy\00", align 1
@s_f_fp16 = private unnamed_addr constant [5 x i8] c"fp16\00", align 1
@s_f_gamma = private unnamed_addr constant [6 x i8] c"gamma\00", align 1
@s_f_maxlum = private unnamed_addr constant [13 x i8] c"maxluminance\00", align 1
@s_f_preserve = private unnamed_addr constant [15 x i8] c"preservecolors\00", align 1
@s_f_repeat = private unnamed_addr constant [10 x i8] c"repeatpix\00", align 1
@s_f_scale = private unnamed_addr constant [6 x i8] c"scale\00", align 1
@s_f_tonemap = private unnamed_addr constant [8 x i8] c"tonemap\00", align 1
@s_f_level = private unnamed_addr constant [6 x i8] c"level\00", align 1
@s_f_width = private unnamed_addr constant [6 x i8] c"width\00", align 1
@s_f_iters = private unnamed_addr constant [11 x i8] c"iterations\00", align 1
@s_f_sort = private unnamed_addr constant [5 x i8] c"sort\00", align 1
@s_f_csv = private unnamed_addr constant [4 x i8] c"csv\00", align 1
@s_f_list = private unnamed_addr constant [5 x i8] c"list\00", align 1

@s_m_mae = private unnamed_addr constant [4 x i8] c"MAE\00", align 1
@s_m_mse = private unnamed_addr constant [4 x i8] c"MSE\00", align 1
@s_m_mrse = private unnamed_addr constant [5 x i8] c"MRSE\00", align 1
@s_m_flip = private unnamed_addr constant [5 x i8] c"FLIP\00", align 1

@s_cs_k1 = private unnamed_addr constant [5 x i8] c"srgb\00", align 1
@s_cs_k2 = private unnamed_addr constant [7 x i8] c"dci-p3\00", align 1
@s_cs_k3 = private unnamed_addr constant [8 x i8] c"rec2020\00", align 1
@s_cs_k4 = private unnamed_addr constant [11 x i8] c"aces2065-1\00", align 1

@s_err_read = private unnamed_addr constant [28 x i8] c"imgtool: failed to read: \0A\00\00", align 1
@s_err_read_pfx = private unnamed_addr constant [25 x i8] c"imgtool: failed to read \00", align 1
@s_err_write_pfx = private unnamed_addr constant [26 x i8] c"imgtool: failed to write \00", align 1
@s_diff_hdr = private unnamed_addr constant [17 x i8] c"Images differ:\0A\09\00", align 1
@s_diff_avg = private unnamed_addr constant [9 x i8] c"\0A\09avg = \00", align 1
@s_diff_slash = private unnamed_addr constant [4 x i8] c" / \00", align 1
@s_diff_lp = private unnamed_addr constant [3 x i8] c" (\00", align 1
@s_diff_pct = private unnamed_addr constant [11 x i8] c"% delta), \00", align 1
@s_diff_eq = private unnamed_addr constant [4 x i8] c" = \00", align 1
@s_diff_need_in = private unnamed_addr constant [58 x i8] c"imgtool diff: must specify image and --reference image.\0A\00\00", align 1
@s_diff_bad_m = private unnamed_addr constant [60 x i8] c"imgtool diff: --metric must be MAE, MSE, MRSE, or FLIP.\0A\00\00\00\00", align 1
@s_diff_mismatch = private unnamed_addr constant [47 x i8] c"imgtool diff: image dimensions/channels differ\00", align 1
@s_diff_flip3 = private unnamed_addr constant [56 x i8] c"imgtool diff: FLIP only supports 3-channel RGB images.\0A\00", align 1
@s_cvt_need = private unnamed_addr constant [64 x i8] c"imgtool convert: must specify input filename and --outfile.\0A\00\00\00\00", align 1
@s_cvt_bad_cs = private unnamed_addr constant [41 x i8] c"imgtool convert: unknown color space.\0A\00\00\00", align 1
@s_cvt_desp = private unnamed_addr constant [12 x i8] c": despiked \00", align 1
@s_cvt_pix = private unnamed_addr constant [9 x i8] c" pixels\0A\00", align 1
@s_bloom_need = private unnamed_addr constant [62 x i8] c"imgtool bloom: must specify input filename and --outfile.\0A\00\00\00\00", align 1
@s_bloom_none = private unnamed_addr constant [45 x i8] c"No pixels were above bloom threshold\00\00\00\00\00\00\00\00\00", align 1
@s_cat_conflict = private unnamed_addr constant [60 x i8] c"imgtool: --sort cannot be used together with --csv/--list.\0A\00", align 1
@s_cat_need = private unnamed_addr constant [42 x i8] c"imgtool cat: no filenames provided.\0A\00\00\00\00\00\00", align 1
@s_cat_colon = private unnamed_addr constant [4 x i8] c"): \00", align 1
@s_err_alloc = private unnamed_addr constant [43 x i8] c"imgtool: failed to allocate image buffer.\0A\00", align 1
@s_err_ch64 = private unnamed_addr constant [50 x i8] c"imgtool: channel count exceeds 64-channel limit.\0A\00", align 1

; ============================================================================
; Internal Helpers
; ============================================================================

define internal void @flush_stdout_buf(ptr %buf) nounwind {
entry:
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %data = load ptr, ptr %dp, align 8
  %len = load i32, ptr %lp, align 4
  %pos = icmp sgt i32 %len, 0
  br i1 %pos, label %wr, label %done
wr:
  call void @lml_stdout_write(ptr %data, i32 %len)
  store i32 0, ptr %lp, align 4
  br label %done
done:
  ret void
}

; Parse comma-separated channel list (e.g. "R,G,B" or "Y") into int indices.
; Strictly enforces: 1-ch images only have "Y"; >=3-ch images have R,G,B(,A).
; Rejects empty strings and trailing commas. Returns number of channels parsed, or 0 on error.
define internal i32 @parse_channel_spec(ptr %spec, i32 %img_ch, ptr %out_idx) nounwind {
entry:
  %first_c = load i8, ptr %spec, align 1
  %is_emp = icmp eq i8 %first_c, 0
  br i1 %is_emp, label %fail, label %loop
loop:
  %p = phi ptr [ %spec, %entry ], [ %p_next, %after_ch ]
  %cnt = phi i32 [ 0, %entry ], [ %cnt1, %after_ch ]
  %c0 = load i8, ptr %p, align 1
  %is0 = icmp eq i8 %c0, 0
  br i1 %is0, label %fail, label %chk_slot
chk_slot:
  %full = icmp sge i32 %cnt, 64
  br i1 %full, label %fail, label %map_c
map_c:
  %is1ch = icmp eq i32 %img_ch, 1
  %isR = icmp eq i8 %c0, 82
  %isG = icmp eq i8 %c0, 71
  %isB = icmp eq i8 %c0, 66
  %isA = icmp eq i8 %c0, 65
  %isY = icmp eq i8 %c0, 89
  %isr = icmp eq i8 %c0, 114
  %isg = icmp eq i8 %c0, 103
  %isb = icmp eq i8 %c0, 98
  %isa = icmp eq i8 %c0, 97
  %isy = icmp eq i8 %c0, 121
  %mR = or i1 %isR, %isr
  %mG = or i1 %isG, %isg
  %mB = or i1 %isB, %isb
  %mA = or i1 %isA, %isa
  %mY = or i1 %isY, %isy
  ; 1-channel image: only 'Y'/'y' -> 0
  %idx_1ch = select i1 %mY, i32 0, i32 -1
  ; Multi-channel image: R->0, G->1, B->2, A->3 (reject Y)
  %v1 = select i1 %mA, i32 3, i32 -1
  %v2 = select i1 %mB, i32 2, i32 %v1
  %v3 = select i1 %mG, i32 1, i32 %v2
  %idx_mc = select i1 %mR, i32 0, i32 %v3
  %idx = select i1 %is1ch, i32 %idx_1ch, i32 %idx_mc
  %ok0 = icmp sge i32 %idx, 0
  %ok1 = icmp slt i32 %idx, %img_ch
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %store_c, label %fail
store_c:
  %cnt64 = sext i32 %cnt to i64
  %op = getelementptr i32, ptr %out_idx, i64 %cnt64
  store i32 %idx, ptr %op, align 4
  %cnt1 = add i32 %cnt, 1
  %p1 = getelementptr i8, ptr %p, i64 1
  %c1 = load i8, ptr %p1, align 1
  %is_end = icmp eq i8 %c1, 0
  br i1 %is_end, label %done_c1, label %chk_comma
chk_comma:
  %is_cm = icmp eq i8 %c1, 44 ; ','
  br i1 %is_cm, label %adv, label %fail
adv:
  %p_next = getelementptr i8, ptr %p, i64 2
  br label %after_ch
after_ch:
  br label %loop
done_c1:
  ret i32 %cnt1
fail:
  ret i32 0
}

define internal i32 @cs_name_to_id(ptr %name) nounwind memory(read) {
entry:
  %e1 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_k1)
  %b1 = icmp ne i32 %e1, 0
  br i1 %b1, label %r1, label %c2
r1:
  ret i32 1
c2:
  %e2 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_k2)
  %b2 = icmp ne i32 %e2, 0
  br i1 %b2, label %r2, label %c3
r2:
  ret i32 2
c3:
  %e3 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_k3)
  %b3 = icmp ne i32 %e3, 0
  br i1 %b3, label %r3, label %c4
r3:
  ret i32 3
c4:
  %e4 = call i32 @lml_str_eq_ascii_icase(ptr %name, ptr @s_cs_k4)
  %b4 = icmp ne i32 %e4, 0
  br i1 %b4, label %r4, label %r0
r4:
  ret i32 4
r0:
  ret i32 0
}

define internal ptr @cs_id_to_ptr(i32 %id) nounwind memory(read) {
entry:
  %is2 = icmp eq i32 %id, 2
  %is3 = icmp eq i32 %id, 3
  %is4 = icmp eq i32 %id, 4
  %nm0 = select i1 %is4, ptr @s_cs_k4, ptr @s_cs_k1
  %nm1 = select i1 %is3, ptr @s_cs_k3, ptr %nm0
  %nm = select i1 %is2, ptr @s_cs_k2, ptr %nm1
  %cs = call ptr @pbrt_colorspace_get_named(ptr %nm)
  ret ptr %cs
}

; ============================================================================
; 1. imgtool info <filenames...>
; ============================================================================

define internal void @append_transform(ptr %buf, ptr %label, ptr %matrix) nounwind {
entry:
  %name = call i32 @lml_buf_push_cstr(ptr %buf, ptr %label)
  %outer = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_open_row)
  %first = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_open_row)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %separate ]
  %p = getelementptr float, ptr %matrix, i64 %i
  %value = load float, ptr %p, align 4
  call void @pbrt_append_f32(ptr %buf, float %value)
  %next = add nuw i64 %i, 1
  %done = icmp eq i64 %next, 16
  br i1 %done, label %end, label %separate
separate:
  %col = and i64 %next, 3
  %new = icmp eq i64 %col, 0
  %sep = select i1 %new, ptr @s_new_row, ptr @s_comma_sp
  %comma = call i32 @lml_buf_push_cstr(ptr %buf, ptr %sep)
  br label %loop
end:
  %last = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_close_matrix)
  ret void
}

define dso_local i32 @imgtool_cmd_info(i32 %argc, ptr %argv) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %buf = alloca %struct.LmlByteBuf, align 8
  call void @lml_buf_init(ptr %buf)
  %has_args = icmp sgt i32 %argc, 2
  br i1 %has_args, label %floop, label %done_ok

floop:
  %ai = phi i32 [ 2, %entry ], [ %ai1, %fnext ]
  %err = phi i32 [ 0, %entry ], [ %err_n, %fnext ]
  %fdone = icmp sge i32 %ai, %argc
  br i1 %fdone, label %finish, label %read_f

read_f:
  %ai64 = sext i32 %ai to i64
  %fp = getelementptr ptr, ptr %argv, i64 %ai64
  %fn = load ptr, ptr %fp, align 8
  %ok = call i32 @imgtool_read_image_meta(ptr %fn, ptr %img, ptr %meta)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %print_info, label %read_fail

read_fail:
  call void @pbrt_err(ptr @s_err_read_pfx)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_nl)
  br label %fnext

print_info:
  %p0 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %p1 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %p2 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %p3 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 3
  %w = load i32, ptr %p0, align 4
  %h = load i32, ptr %p1, align 4
  %ch = load i32, ptr %p2, align 4
  %fmt = load i32, ptr %p3, align 4
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64

  %a0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %fn)
  %a1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_colon_nl)
  %a2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_res_pfx)
  call void @lml_fmt_i64(ptr %buf, i64 %w64)
  %a3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_comma_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %h64)
  %a4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_rparen_nl)

  %a5 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_pfmt_pfx)
  %is_u = icmp eq i32 %fmt, 0
  %is_h = icmp eq i32 %fmt, 1
  %fstr0 = select i1 %is_h, ptr @s_half, ptr @s_float
  %fstr = select i1 %is_u, ptr @s_u256, ptr %fstr0
  %a6 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %fstr)

  ; Color space
  %a7 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cs_pfx)
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %cs_id = load i32, ptr %pcs, align 4
  %c5 = icmp eq i32 %cs_id, 5
  br i1 %c5, label %emit_cs_custom, label %emit_cs_named
emit_cs_custom:
  %cc0p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 0
  %cc1p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 1
  %cc2p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 2
  %cc3p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 3
  %cc4p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 4
  %cc5p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 5
  %cc6p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 6
  %cc7p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 7
  %cc0 = load float, ptr %cc0p, align 4
  %cc1 = load float, ptr %cc1p, align 4
  %cc2 = load float, ptr %cc2p, align 4
  %cc3 = load float, ptr %cc3p, align 4
  %cc4 = load float, ptr %cc4p, align 4
  %cc5 = load float, ptr %cc5p, align 4
  %cc6 = load float, ptr %cc6p, align 4
  %cc7 = load float, ptr %cc7p, align 4
  %dc0 = fpext float %cc0 to double
  %dc1 = fpext float %cc1 to double
  %dc2 = fpext float %cc2 to double
  %dc3 = fpext float %cc3 to double
  %dc4 = fpext float %cc4 to double
  %dc5 = fpext float %cc5 to double
  %dc6 = fpext float %cc6 to double
  %dc7 = fpext float %cc7 to double
  %cr0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cs_cr)
  call void @lml_fmt_f64(ptr %buf, double %dc0, i32 6)
  %cr1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_sp)
  call void @lml_fmt_f64(ptr %buf, double %dc1, i32 6)
  %cg0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cs_cg)
  call void @lml_fmt_f64(ptr %buf, double %dc2, i32 6)
  %cg1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_sp)
  call void @lml_fmt_f64(ptr %buf, double %dc3, i32 6)
  %cb0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cs_cb)
  call void @lml_fmt_f64(ptr %buf, double %dc4, i32 6)
  %cb1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_sp)
  call void @lml_fmt_f64(ptr %buf, double %dc5, i32 6)
  %cw0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cs_cw)
  call void @lml_fmt_f64(ptr %buf, double %dc6, i32 6)
  %cw1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_sp)
  call void @lml_fmt_f64(ptr %buf, double %dc7, i32 6)
  %cnl = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nl)
  br label %after_cs
emit_cs_named:
  %c1 = icmp eq i32 %cs_id, 1
  %c2 = icmp eq i32 %cs_id, 2
  %c3 = icmp eq i32 %cs_id, 3
  %c4 = icmp eq i32 %cs_id, 4
  %cs0 = select i1 %c4, ptr @s_cs_aces, ptr @s_cs_unspec
  %cs1 = select i1 %c3, ptr @s_cs_2020, ptr %cs0
  %cs2 = select i1 %c2, ptr @s_cs_p3, ptr %cs1
  %cstr = select i1 %c1, ptr @s_cs_srgb, ptr %cs2
  %a8 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %cstr)
  br label %after_cs
after_cs:

  ; Optional full resolution
  %phfr = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %hfr = load i32, ptr %phfr, align 4
  %b_hfr = icmp ne i32 %hfr, 0
  br i1 %b_hfr, label %emit_fr, label %chk_pb
emit_fr:
  %pfw = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %pfh = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  %fw = load i32, ptr %pfw, align 4
  %fh = load i32, ptr %pfh, align 4
  %fw64 = sext i32 %fw to i64
  %fh64 = sext i32 %fh to i64
  %b0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_fres_pfx)
  call void @lml_fmt_i64(ptr %buf, i64 %fw64)
  %b1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_comma_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %fh64)
  %b2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_rparen_nl)
  br label %chk_pb

chk_pb:
  %phpb = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %hpb = load i32, ptr %phpb, align 4
  %b_hpb = icmp ne i32 %hpb, 0
  br i1 %b_hpb, label %emit_pb, label %chk_rt
emit_pb:
  %px0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %py0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %px1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %py1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %bx0 = load i32, ptr %px0, align 4
  %by0 = load i32, ptr %py0, align 4
  %bx1 = load i32, ptr %px1, align 4
  %by1 = load i32, ptr %py1, align 4
  %bx0_64 = sext i32 %bx0 to i64
  %by0_64 = sext i32 %by0 to i64
  %bx1_64 = sext i32 %bx1 to i64
  %by1_64 = sext i32 %by1 to i64
  %d0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_pb_pfx)
  call void @lml_fmt_i64(ptr %buf, i64 %bx0_64)
  %d1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_comma_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %by0_64)
  %d2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_pb_mid)
  call void @lml_fmt_i64(ptr %buf, i64 %bx1_64)
  %d3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_comma_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %by1_64)
  %d4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_rparen_nl)
  br label %chk_rt

chk_rt:
  %phrt = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 9
  %hrt = load i32, ptr %phrt, align 4
  %b_hrt = icmp ne i32 %hrt, 0
  br i1 %b_hrt, label %emit_rt, label %check_matrices
emit_rt:
  %prt = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 10
  %rt_tot = load float, ptr %prt, align 4
  %rttd = fpext float %rt_tot to double
  ; Guard fptosi against NaN, Inf, negative, or out-of-range renderTimeSeconds
  %rt_ge0 = fcmp oge double %rttd, 0.0
  %rt_le = fcmp ole double %rttd, 9000000000000000.0
  %rt_ok = and i1 %rt_ge0, %rt_le
  br i1 %rt_ok, label %emit_rt_hms, label %emit_rt_raw

emit_rt_hms:
  %rt_i64 = fptosi double %rttd to i64
  %rt_h64 = sdiv i64 %rt_i64, 3600
  %rt_h_s64 = mul i64 %rt_h64, 3600
  %rt_h_d = sitofp i64 %rt_h_s64 to double
  %s1d = fsub double %rttd, %rt_h_d
  %s1_ge0 = fcmp oge double %s1d, 0.0
  %s1_c0 = select i1 %s1_ge0, double %s1d, double 0.0
  %s1_le = fcmp ole double %s1_c0, 3600.0
  %s1_c = select i1 %s1_le, double %s1_c0, double 3600.0
  %s1_i64 = fptosi double %s1_c to i64
  %rt_m64 = sdiv i64 %s1_i64, 60
  %rt_m_s64 = mul i64 %rt_m64, 60
  %rt_m_d = sitofp i64 %rt_m_s64 to double
  %s2d = fsub double %s1d, %rt_m_d
  %r0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_rt_pfx)
  call void @lml_fmt_i64(ptr %buf, i64 %rt_h64)
  %r1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_h_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %rt_m64)
  %r2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_m_sp)
  call void @lml_fmt_f64(ptr %buf, double %s2d, i32 2)
  %r3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_s_tot)
  call void @lml_fmt_f64(ptr %buf, double %rttd, i32 2)
  %r4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_s_end)
  br label %check_matrices

emit_rt_raw:
  %rr0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_rt_pfx)
  call void @imgtool_fmt_f64_general(ptr %buf, double %rttd, i32 6)
  %rr1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_s_raw_end)
  br label %check_matrices

check_matrices:
  %tp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 16
  %transforms = load i32, ptr %tp, align 4
  %camera_bit = and i32 %transforms, 1
  %has_camera = icmp ne i32 %camera_bit, 0
  br i1 %has_camera, label %emit_camera, label %check_ndc
emit_camera:
  %view = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 17
  call void @append_transform(ptr %buf, ptr @s_camera, ptr %view)
  br label %check_ndc
check_ndc:
  %ndc_bit = and i32 %transforms, 2
  %has_ndc = icmp ne i32 %ndc_bit, 0
  br i1 %has_ndc, label %emit_ndc, label %chk_spp
emit_ndc:
  %projection = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 18
  call void @append_transform(ptr %buf, ptr @s_ndc, ptr %projection)
  br label %chk_spp
chk_spp:
  %phspp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 11
  %hspp = load i32, ptr %phspp, align 4
  %b_hspp = icmp ne i32 %hspp, 0
  br i1 %b_hspp, label %emit_spp, label %chk_mse
emit_spp:
  %pspp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 12
  %spp = load i32, ptr %pspp, align 4
  %spp64 = sext i32 %spp to i64
  %sp0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_spp_pfx)
  call void @lml_fmt_i64(ptr %buf, i64 %spp64)
  %sp1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nl)
  br label %chk_mse

chk_mse:
  %phmse = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 13
  %hmse = load i32, ptr %phmse, align 4
  %b_hmse = icmp ne i32 %hmse, 0
  br i1 %b_hmse, label %emit_mse, label %emit_ch_hdr
emit_mse:
  %pmse = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 14
  %mse = load float, ptr %pmse, align 4
  %msed = fpext float %mse to double
  %ms0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_mse_pfx)
  call void @imgtool_fmt_f64_general(ptr %buf, double %msed, i32 6)
  %ms1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nl)
  br label %emit_ch_hdr

emit_ch_hdr:
  %ch0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_hdr)
  br label %cloop

cloop:
  %c = phi i32 [ 0, %emit_ch_hdr ], [ %c_next, %cnext ]
  %cdone = icmp sge i32 %c, %ch
  br i1 %cdone, label %free_img, label %scan_y

scan_y:
  %y = phi i32 [ 0, %cloop ], [ %y1, %scan_ynext ]
  %vmin = phi float [ f0x7F800000, %cloop ], [ %vmin_x, %scan_ynext ]
  %vmax = phi float [ f0xFF800000, %cloop ], [ %vmax_x, %scan_ynext ]
  %vsum = phi double [ 0.0, %cloop ], [ %vsum_x, %scan_ynext ]
  %ninf = phi i32 [ 0, %cloop ], [ %ninf_x, %scan_ynext ]
  %nnan = phi i32 [ 0, %cloop ], [ %nnan_x, %scan_ynext ]
  %nval = phi i32 [ 0, %cloop ], [ %nval_x, %scan_ynext ]
  %ydone = icmp sge i32 %y, %h
  br i1 %ydone, label %emit_ch, label %scan_x

scan_x:
  %x = phi i32 [ 0, %scan_y ], [ %x1, %scan_xnext ]
  %min_c = phi float [ %vmin, %scan_y ], [ %min_n, %scan_xnext ]
  %max_c = phi float [ %vmax, %scan_y ], [ %max_n, %scan_xnext ]
  %sum_c = phi double [ %vsum, %scan_y ], [ %sum_n, %scan_xnext ]
  %inf_c = phi i32 [ %ninf, %scan_y ], [ %inf_n, %scan_xnext ]
  %nan_c = phi i32 [ %nnan, %scan_y ], [ %nan_n, %scan_xnext ]
  %val_c = phi i32 [ %nval, %scan_y ], [ %val_n, %scan_xnext ]
  %xdone = icmp sge i32 %x, %w
  br i1 %xdone, label %scan_ynext, label %chk_pix

chk_pix:
  %v = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 1)
  %is_nan = fcmp uno float %v, %v
  br i1 %is_nan, label %on_nan, label %chk_inf
on_nan:
  %nan_inc = add i32 %nan_c, 1
  br label %scan_xnext
chk_inf:
  %av = call float @llvm.fabs.f32(float %v)
  %is_inf = fcmp oeq float %av, f0x7F800000
  br i1 %is_inf, label %on_inf, label %on_val
on_inf:
  %inf_inc = add i32 %inf_c, 1
  br label %scan_xnext
on_val:
  %lt = fcmp olt float %v, %min_c
  %mn_v = select i1 %lt, float %v, float %min_c
  %gt = fcmp ogt float %v, %max_c
  %mx_v = select i1 %gt, float %v, float %max_c
  %vd = fpext float %v to double
  %sm_v = fadd double %sum_c, %vd
  %vl_inc = add i32 %val_c, 1
  br label %scan_xnext

scan_xnext:
  %min_n = phi float [ %min_c, %on_nan ], [ %min_c, %on_inf ], [ %mn_v, %on_val ]
  %max_n = phi float [ %max_c, %on_nan ], [ %max_c, %on_inf ], [ %mx_v, %on_val ]
  %sum_n = phi double [ %sum_c, %on_nan ], [ %sum_c, %on_inf ], [ %sm_v, %on_val ]
  %inf_n = phi i32 [ %inf_c, %on_nan ], [ %inf_inc, %on_inf ], [ %inf_c, %on_val ]
  %nan_n = phi i32 [ %nan_inc, %on_nan ], [ %nan_c, %on_inf ], [ %nan_c, %on_val ]
  %val_n = phi i32 [ %val_c, %on_nan ], [ %val_c, %on_inf ], [ %vl_inc, %on_val ]
  %x1 = add i32 %x, 1
  br label %scan_x

scan_ynext:
  %vmin_x = phi float [ %min_c, %scan_x ]
  %vmax_x = phi float [ %max_c, %scan_x ]
  %vsum_x = phi double [ %sum_c, %scan_x ]
  %ninf_x = phi i32 [ %inf_c, %scan_x ]
  %nnan_x = phi i32 [ %nan_c, %scan_x ]
  %nval_x = phi i32 [ %val_c, %scan_x ]
  %y1 = add i32 %y, 1
  br label %scan_y

emit_ch:
  %e0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_pad)
  ; Channel letter: 1-ch -> 'Y', else R/G/B/A
  %is1ch = icmp eq i32 %ch, 1
  %isc0 = icmp eq i32 %c, 0
  %isc1 = icmp eq i32 %c, 1
  %isc2 = icmp eq i32 %c, 2
  %ch_l0 = select i1 %isc2, i8 66, i8 65
  %ch_l1 = select i1 %isc1, i8 71, i8 %ch_l0
  %ch_l2 = select i1 %isc0, i8 82, i8 %ch_l1
  %ch_char = select i1 %is1ch, i8 89, i8 %ch_l2
  %e1 = call i32 @lml_buf_push_u8(ptr %buf, i8 %ch_char)
  %e2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_min)
  %mind = fpext float %vmin to double
  call void @imgtool_fmt_f64_general_pad(ptr %buf, double %mind, i32 6, i32 12)
  %e3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_max)
  %maxd = fpext float %vmax to double
  call void @imgtool_fmt_f64_general_pad(ptr %buf, double %maxd, i32 6, i32 12)
  %e4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_avg)
  %nval_d = sitofp i32 %nval to double
  %avgd = fdiv double %vsum, %nval_d
  call void @imgtool_fmt_f64_general_pad(ptr %buf, double %avgd, i32 6, i32 12)
  %e5 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_inf0)
  %ninf64 = sext i32 %ninf to i64
  %nnan64 = sext i32 %nnan to i64
  call void @lml_fmt_i64(ptr %buf, i64 %ninf64)
  %e6 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_inf1)
  call void @lml_fmt_i64(ptr %buf, i64 %nnan64)
  %e7 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_ch_nan1)
  br label %cnext

cnext:
  %c_next = add i32 %c, 1
  br label %cloop

free_img:
  call void @lml_img_free(ptr %img)
  call void @flush_stdout_buf(ptr %buf)
  br label %fnext

fnext:
  %err_n = phi i32 [ 1, %read_fail ], [ %err, %free_img ]
  %ai1 = add i32 %ai, 1
  br label %floop

finish:
  call void @lml_buf_free(ptr %buf)
  ret i32 %err
done_ok:
  call void @lml_buf_free(ptr %buf)
  ret i32 0
}

; ============================================================================
; 2. imgtool diff [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_diff(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %out_file = alloca ptr, align 8
  %ref_file = alloca ptr, align 8
  %img_file = alloca ptr, align 8
  %metric_s = alloca ptr, align 8
  %chan_s = alloca ptr, align 8
  %crop_s = alloca ptr, align 8
  %difftol = alloca float, align 4
  %crop_w = alloca [4 x i32], align 4
  %ch_idx = alloca [64 x i32], align 4

  %ref_img = alloca %struct.PbrtImage, align 8
  %cur_img = alloca %struct.PbrtImage, align 8
  %tmp_img = alloca %struct.PbrtImage, align 8
  %err_img = alloca %struct.PbrtImage, align 8
  %ref_meta = alloca %struct.ImgMeta, align 8
  %cur_meta = alloca %struct.ImgMeta, align 8
  %max_err = alloca float, align 4
  %flip_mean = alloca float, align 4
  %buf = alloca %struct.LmlByteBuf, align 8

  store ptr null, ptr %out_file, align 8
  store ptr null, ptr %ref_file, align 8
  store ptr null, ptr %img_file, align 8
  store ptr @s_m_mse, ptr %metric_s, align 8
  store ptr null, ptr %chan_s, align 8
  store ptr null, ptr %crop_s, align 8
  store float 0.0, ptr %difftol, align 4
  %cw0 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 0
  %cw1 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 1
  %cw2 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 2
  %cw3 = getelementptr [4 x i32], ptr %crop_w, i64 0, i64 3
  store i32 -1, ptr %cw0, align 4
  store i32 0, ptr %cw1, align 4
  store i32 -1, ptr %cw2, align 4
  store i32 0, ptr %cw3, align 4
  store i32 2, ptr %idx, align 4
  br label %arg_loop

arg_loop:
  %i = load i32, ptr %idx, align 4
  %done_a = icmp sge i32 %i, %argc
  br i1 %done_a, label %chk_args, label %parse_a

parse_a:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_arg, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %a_next, label %p2
p2:
  %r2 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_ref, ptr %ref_file)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_arg, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %a_next, label %p3
p3:
  %r3 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_metric, ptr %metric_s)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_arg, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %a_next, label %p4
p4:
  %r4 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_channels, ptr %chan_s)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_arg, label %p4_ok
p4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %a_next, label %p5
p5:
  %r5 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_crop, ptr %crop_s)
  %e5 = icmp slt i32 %r5, 0
  br i1 %e5, label %bad_arg, label %p5_ok
p5_ok:
  %h5 = icmp sgt i32 %r5, 0
  br i1 %h5, label %a_next, label %p6
p6:
  %r6 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_difftol, ptr %difftol)
  %e6 = icmp slt i32 %r6, 0
  br i1 %e6, label %bad_arg, label %p6_ok
p6_ok:
  %h6 = icmp sgt i32 %r6, 0
  br i1 %h6, label %a_next, label %p_pos
p_pos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %is_flag = icmp eq i8 %c0, 45
  %is_emp = icmp eq i8 %c0, 0
  %bad_pos = or i1 %is_flag, %is_emp
  br i1 %bad_pos, label %bad_arg, label %pos_set
pos_set:
  %cur_f = load ptr, ptr %img_file, align 8
  %no_f = icmp eq ptr %cur_f, null
  br i1 %no_f, label %st_img, label %bad_arg
st_img:
  store ptr %arg, ptr %img_file, align 8
  br label %a_next
a_next:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %arg_loop

bad_arg:
  call void @pbrt_err(ptr @s_diff_need_in)
  ret i32 1

chk_args:
  %rf = load ptr, ptr %ref_file, align 8
  %imf = load ptr, ptr %img_file, align 8
  %nr = icmp eq ptr %rf, null
  %ni = icmp eq ptr %imf, null
  %miss = or i1 %nr, %ni
  br i1 %miss, label %bad_arg, label %chk_metric

chk_metric:
  %ms = load ptr, ptr %metric_s, align 8
  %m0 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_m_mae)
  %m1 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_m_mse)
  %m2 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_m_mrse)
  %m3 = call i32 @lml_str_eq_ascii_icase(ptr %ms, ptr @s_m_flip)
  %b0 = icmp ne i32 %m0, 0
  %b1 = icmp ne i32 %m1, 0
  %b2 = icmp ne i32 %m2, 0
  %b3 = icmp ne i32 %m3, 0
  %mid0 = select i1 %b3, i32 3, i32 -1
  %mid1 = select i1 %b2, i32 2, i32 %mid0
  %mid2 = select i1 %b1, i32 1, i32 %mid1
  %mid = select i1 %b0, i32 0, i32 %mid2
  %bad_m = icmp slt i32 %mid, 0
  br i1 %bad_m, label %err_metric, label %parse_crop

err_metric:
  call void @pbrt_err(ptr @s_diff_bad_m)
  ret i32 1

parse_crop:
  %cs_p = load ptr, ptr %crop_s, align 8
  %has_cr = icmp ne ptr %cs_p, null
  br i1 %has_cr, label %do_pcrop, label %read_both
do_pcrop:
  %cok = call i32 @imgtool_parse_csv_i32s(ptr %cs_p, ptr %cw0, i32 4)
  %cgood = icmp ne i32 %cok, 0
  br i1 %cgood, label %fix_crop, label %bad_arg
fix_crop:
  %x0_v = load i32, ptr %cw0, align 4
  %x1_v = load i32, ptr %cw1, align 4
  %y0_v = load i32, ptr %cw2, align 4
  %y1_v = load i32, ptr %cw3, align 4
  %x1_neg = icmp slt i32 %x1_v, 0
  %x1_d = sub i32 %x0_v, %x1_v
  %x1_f = select i1 %x1_neg, i32 %x1_d, i32 %x1_v
  %y1_neg = icmp slt i32 %y1_v, 0
  %y1_d = sub i32 %y0_v, %y1_v
  %y1_f = select i1 %y1_neg, i32 %y1_d, i32 %y1_v
  store i32 %x1_f, ptr %cw1, align 4
  store i32 %y1_f, ptr %cw3, align 4
  br label %read_both

read_both:
  %ncpu_d = call i32 @lml_thread_affinity_cpu_count()
  %gt16_d = icmp sgt i32 %ncpu_d, 16
  %nt_d = select i1 %gt16_d, i32 16, i32 %ncpu_d
  call void @lml_parallel_init(i32 %nt_d)
  call void @pbrt_ensure_io_hooks()
  %rok = call i32 @imgtool_read_image_meta(ptr %rf, ptr %ref_img, ptr %ref_meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %read_img2, label %fail_rd1
fail_rd1:
  call void @pbrt_err(ptr @s_err_read_pfx)
  call void @pbrt_err(ptr %rf)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

read_img2:
  %iok = call i32 @imgtool_read_image_meta(ptr %imf, ptr %cur_img, ptr %cur_meta)
  %ig = icmp ne i32 %iok, 0
  br i1 %ig, label %maybe_sel_ch, label %fail_rd2
fail_rd2:
  call void @lml_img_free(ptr %ref_img)
  call void @pbrt_err(ptr @s_err_read_pfx)
  call void @pbrt_err(ptr %imf)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

maybe_sel_ch:
  %chsp0 = load ptr, ptr %chan_s, align 8
  %has_chs0 = icmp ne ptr %chsp0, null
  %rcp_pre = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 2
  %icp_pre = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 2
  %rc_pre = load i32, ptr %rcp_pre, align 4
  %ic_pre = load i32, ptr %icp_pre, align 4
  ; Match pbrt-v4 default --channels R,G,B whenever both images have >=3 channels and either has >3 (e.g. RGBA)
  %r_ge3 = icmp sge i32 %rc_pre, 3
  %i_ge3 = icmp sge i32 %ic_pre, 3
  %b_ge3 = and i1 %r_ge3, %i_ge3
  %r_gt3 = icmp sgt i32 %rc_pre, 3
  %i_gt3 = icmp sgt i32 %ic_pre, 3
  %any_gt3 = or i1 %r_gt3, %i_gt3
  %def_rgb = and i1 %b_ge3, %any_gt3
  %no_chs0 = xor i1 %has_chs0, true
  %use_def_rgb = and i1 %no_chs0, %def_rgb
  %chsp = select i1 %use_def_rgb, ptr @s_rgb_def, ptr %chsp0
  %has_chs = or i1 %has_chs0, %use_def_rgb
  br i1 %has_chs, label %do_sel_ch, label %maybe_crop
do_sel_ch:
  %rcp = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 2
  %rc0 = load i32, ptr %rcp, align 4
  %n_sel = call i32 @parse_channel_spec(ptr %chsp, i32 %rc0, ptr %ch_idx)
  %sel_ok = icmp sgt i32 %n_sel, 0
  br i1 %sel_ok, label %apply_sel, label %fail_compat
apply_sel:
  %s1 = call i32 @imgtool_image_select_channels(ptr %ref_img, ptr %tmp_img, ptr %ch_idx, i32 %n_sel)
  %s1_ok = icmp ne i32 %s1, 0
  br i1 %s1_ok, label %apply_sel_c1, label %fail_alloc_diff
apply_sel_c1:
  call void @lml_img_free(ptr %ref_img)
  %ref_val = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %ref_val, ptr %ref_img, align 8
  %icp = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 2
  %ic0 = load i32, ptr %icp, align 4
  %n_sel2 = call i32 @parse_channel_spec(ptr %chsp, i32 %ic0, ptr %ch_idx)
  %sel_ok2 = icmp eq i32 %n_sel2, %n_sel
  br i1 %sel_ok2, label %apply_sel2, label %fail_compat
apply_sel2:
  %s2 = call i32 @imgtool_image_select_channels(ptr %cur_img, ptr %tmp_img, ptr %ch_idx, i32 %n_sel)
  %s2_ok = icmp ne i32 %s2, 0
  br i1 %s2_ok, label %apply_sel_c2, label %fail_alloc_diff
apply_sel_c2:
  call void @lml_img_free(ptr %cur_img)
  %cur_val = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %cur_val, ptr %cur_img, align 8
  br label %maybe_crop

maybe_crop:
  %cx0 = load i32, ptr %cw0, align 4
  %cy0 = load i32, ptr %cw2, align 4
  br i1 %has_cr, label %apply_crop, label %chk_compat
apply_crop:
  %cx1 = load i32, ptr %cw1, align 4
  %cy1 = load i32, ptr %cw3, align 4
  %cr1 = call i32 @imgtool_image_crop(ptr %ref_img, ptr %tmp_img, i32 %cx0, i32 %cy0, i32 %cx1, i32 %cy1)
  %cr1_ok = icmp ne i32 %cr1, 0
  br i1 %cr1_ok, label %ap_cr2, label %fail_compat
ap_cr2:
  call void @lml_img_free(ptr %ref_img)
  %rv2 = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %rv2, ptr %ref_img, align 8
  %cr2 = call i32 @imgtool_image_crop(ptr %cur_img, ptr %tmp_img, i32 %cx0, i32 %cy0, i32 %cx1, i32 %cy1)
  %cr2_ok = icmp ne i32 %cr2, 0
  br i1 %cr2_ok, label %ap_cr2_ok, label %fail_compat
ap_cr2_ok:
  call void @lml_img_free(ptr %cur_img)
  %cv2 = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %cv2, ptr %cur_img, align 8
  br label %chk_compat

chk_compat:
  %rw_p = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 0
  %rh_p = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 1
  %rch_p = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 2
  %iw_p = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 0
  %ih_p = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 1
  %ich_p = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 2
  %w = load i32, ptr %rw_p, align 4
  %h = load i32, ptr %rh_p, align 4
  %ch = load i32, ptr %rch_p, align 4
  %iw = load i32, ptr %iw_p, align 4
  %ih = load i32, ptr %ih_p, align 4
  %ich = load i32, ptr %ich_p, align 4
  %ew = icmp eq i32 %w, %iw
  %eh = icmp eq i32 %h, %ih
  %ec = icmp eq i32 %ch, %ich
  %ewh = and i1 %ew, %eh
  %compat = and i1 %ewh, %ec
  br i1 %compat, label %chk_cs_compat, label %fail_compat

chk_cs_compat:
  %rcs_p = getelementptr %struct.ImgMeta, ptr %ref_meta, i64 0, i32 0
  %ics_p = getelementptr %struct.ImgMeta, ptr %cur_meta, i64 0, i32 0
  %rcs_id = load i32, ptr %rcs_p, align 4
  %ics_id = load i32, ptr %ics_p, align 4
  %cs_ok = call i32 @imgtool_cs_compat(i32 %rcs_id, i32 %ics_id)
  %cs_good = icmp ne i32 %cs_ok, 0
  br i1 %cs_good, label %chk_ch_lim, label %fail_cs_compat

chk_ch_lim:
  %ch_gt64 = icmp sgt i32 %ch, 64
  br i1 %ch_gt64, label %fail_ch64_diff, label %clamp_infs

fail_ch64_diff:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  call void @pbrt_err(ptr @s_err_ch64)
  ret i32 1

fail_alloc_diff:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  call void @pbrt_err(ptr @s_err_alloc)
  ret i32 1

fail_cs_compat:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  call void @pbrt_err(ptr @s_diff_cs_mis)
  ret i32 1

fail_compat:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  call void @pbrt_err(ptr @s_diff_mismatch)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

clamp_infs:
  %cfmt_p = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 3
  %rfmt_p = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 3
  %cfmt = load i32, ptr %cfmt_p, align 4
  %rfmt = load i32, ptr %rfmt_p, align 4
  %cf_is2 = icmp eq i32 %cfmt, 2
  %rf_is2 = icmp eq i32 %rfmt, 2
  %both_f32 = and i1 %cf_is2, %rf_is2
  %ch_is3 = icmp eq i32 %ch, 3
  %fast_f32_3 = and i1 %both_f32, %ch_is3
  br i1 %fast_f32_3, label %fast_ci_avg, label %ci_y

fast_ci_avg:
  %fc_pp = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 6
  %fr_pp = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 6
  %fc_p = load ptr, ptr %fc_pp, align 8
  %fr_p = load ptr, ptr %fr_pp, align 8
  %fw64 = sext i32 %w to i64
  %fh64 = sext i32 %h to i64
  %fnp = mul i64 %fw64, %fh64
  %fnp_ok = icmp sgt i64 %fnp, 0
  br i1 %fnp_ok, label %fca_loop, label %fca_empty

fca_empty:
  br label %after_avgs

fca_loop:
  %fpi = phi i64 [ 0, %fast_ci_avg ], [ %fpi1, %fca_loop ]
  %sc0 = phi double [ 0.0, %fast_ci_avg ], [ %sc0_n, %fca_loop ]
  %sc1 = phi double [ 0.0, %fast_ci_avg ], [ %sc1_n, %fca_loop ]
  %sc2 = phi double [ 0.0, %fast_ci_avg ], [ %sc2_n, %fca_loop ]
  %sr0 = phi double [ 0.0, %fast_ci_avg ], [ %sr0_n, %fca_loop ]
  %sr1 = phi double [ 0.0, %fast_ci_avg ], [ %sr1_n, %fca_loop ]
  %sr2 = phi double [ 0.0, %fast_ci_avg ], [ %sr2_n, %fca_loop ]
  %f3 = mul i64 %fpi, 3
  %f3_1 = add i64 %f3, 1
  %f3_2 = add i64 %f3, 2
  %pc0 = getelementptr float, ptr %fc_p, i64 %f3
  %pc1 = getelementptr float, ptr %fc_p, i64 %f3_1
  %pc2 = getelementptr float, ptr %fc_p, i64 %f3_2
  %pr0 = getelementptr float, ptr %fr_p, i64 %f3
  %pr1 = getelementptr float, ptr %fr_p, i64 %f3_1
  %pr2 = getelementptr float, ptr %fr_p, i64 %f3_2
  %vc0_0 = load float, ptr %pc0, align 4
  %vc1_0 = load float, ptr %pc1, align 4
  %vc2_0 = load float, ptr %pc2, align 4
  %vr0_0 = load float, ptr %pr0, align 4
  %vr1_0 = load float, ptr %pr1, align 4
  %vr2_0 = load float, ptr %pr2, align 4

  %ac0 = call float @llvm.fabs.f32(float %vc0_0)
  %ac1 = call float @llvm.fabs.f32(float %vc1_0)
  %ac2 = call float @llvm.fabs.f32(float %vc2_0)
  %ar0 = call float @llvm.fabs.f32(float %vr0_0)
  %ar1 = call float @llvm.fabs.f32(float %vr1_0)
  %ar2 = call float @llvm.fabs.f32(float %vr2_0)
  %inf_c0 = fcmp oeq float %ac0, f0x7F800000
  %inf_c1 = fcmp oeq float %ac1, f0x7F800000
  %inf_c2 = fcmp oeq float %ac2, f0x7F800000
  %inf_r0 = fcmp oeq float %ar0, f0x7F800000
  %inf_r1 = fcmp oeq float %ar1, f0x7F800000
  %inf_r2 = fcmp oeq float %ar2, f0x7F800000
  %vc0 = select i1 %inf_c0, float 0.0, float %vc0_0
  %vc1 = select i1 %inf_c1, float 0.0, float %vc1_0
  %vc2 = select i1 %inf_c2, float 0.0, float %vc2_0
  %vr0 = select i1 %inf_r0, float 0.0, float %vr0_0
  %vr1 = select i1 %inf_r1, float 0.0, float %vr1_0
  %vr2 = select i1 %inf_r2, float 0.0, float %vr2_0
  store float %vc0, ptr %pc0, align 4
  store float %vc1, ptr %pc1, align 4
  store float %vc2, ptr %pc2, align 4
  store float %vr0, ptr %pr0, align 4
  store float %vr1, ptr %pr1, align 4
  store float %vr2, ptr %pr2, align 4

  %dc0_v = fpext float %vc0 to double
  %dc1_v = fpext float %vc1 to double
  %dc2_v = fpext float %vc2 to double
  %dr0_v = fpext float %vr0 to double
  %dr1_v = fpext float %vr1 to double
  %dr2_v = fpext float %vr2 to double
  %sc0_n = fadd double %sc0, %dc0_v
  %sc1_n = fadd double %sc1, %dc1_v
  %sc2_n = fadd double %sc2, %dc2_v
  %sr0_n = fadd double %sr0, %dr0_v
  %sr1_n = fadd double %sr1, %dr1_v
  %sr2_n = fadd double %sr2, %dr2_v
  %fpi1 = add i64 %fpi, 1
  %fmore_a = icmp slt i64 %fpi1, %fnp
  br i1 %fmore_a, label %fca_loop, label %fca_fin

fca_fin:
  %fnp_d = sitofp i64 %fnp to double
  %ca0_d = fdiv double %sc0_n, %fnp_d
  %ca1_d = fdiv double %sc1_n, %fnp_d
  %ca2_d = fdiv double %sc2_n, %fnp_d
  %ca0_f = fptrunc double %ca0_d to float
  %ca1_f = fptrunc double %ca1_d to float
  %ca2_f = fptrunc double %ca2_d to float
  %ca01 = fadd float %ca0_f, %ca1_f
  %ca_tot = fadd float %ca01, %ca2_f
  %img_avg_fast = fdiv float %ca_tot, 3.0

  %ra0_d = fdiv double %sr0_n, %fnp_d
  %ra1_d = fdiv double %sr1_n, %fnp_d
  %ra2_d = fdiv double %sr2_n, %fnp_d
  %ra0_f = fptrunc double %ra0_d to float
  %ra1_f = fptrunc double %ra1_d to float
  %ra2_f = fptrunc double %ra2_d to float
  %ra01 = fadd float %ra0_f, %ra1_f
  %ra_tot = fadd float %ra01, %ra2_f
  %ref_avg_fast = fdiv float %ra_tot, 3.0
  br label %after_avgs

ci_y:
  %cy = phi i32 [ 0, %clamp_infs ], [ %cy_n, %ci_ynext ]
  %cydone = icmp sge i32 %cy, %h
  br i1 %cydone, label %calc_avgs, label %ci_x
ci_x:
  %cx = phi i32 [ 0, %ci_y ], [ %cx_n, %ci_xnext ]
  %cxdone = icmp sge i32 %cx, %w
  br i1 %cxdone, label %ci_ynext, label %ci_c
ci_c:
  %cc = phi i32 [ 0, %ci_x ], [ %cc_n, %ci_cnext ]
  %v1 = call float @lml_img_get_channel(ptr %cur_img, i32 %cx, i32 %cy, i32 %cc, i32 1)
  %av1 = call float @llvm.fabs.f32(float %v1)
  %inf1 = fcmp oeq float %av1, f0x7F800000
  br i1 %inf1, label %z1, label %chk_v2
z1:
  call void @lml_img_set_channel(ptr %cur_img, i32 %cx, i32 %cy, i32 %cc, float 0.0)
  br label %chk_v2
chk_v2:
  %v2 = call float @lml_img_get_channel(ptr %ref_img, i32 %cx, i32 %cy, i32 %cc, i32 1)
  %av2 = call float @llvm.fabs.f32(float %v2)
  %inf2 = fcmp oeq float %av2, f0x7F800000
  br i1 %inf2, label %z2, label %ci_cnext
z2:
  call void @lml_img_set_channel(ptr %ref_img, i32 %cx, i32 %cy, i32 %cc, float 0.0)
  br label %ci_cnext
ci_cnext:
  %cc_n = add i32 %cc, 1
  %ccmore = icmp slt i32 %cc_n, %ch
  br i1 %ccmore, label %ci_c, label %ci_xnext
ci_xnext:
  %cx_n = add i32 %cx, 1
  br label %ci_x
ci_ynext:
  %cy_n = add i32 %cy, 1
  br label %ci_y

calc_avgs:
  %ref_avg_slow = call float @imgtool_image_average(ptr %ref_img, ptr null)
  %img_avg_slow = call float @imgtool_image_average(ptr %cur_img, ptr null)
  br label %after_avgs

after_avgs:
  %ref_avg = phi float [ 0.0, %fca_empty ], [ %ref_avg_fast, %fca_fin ], [ %ref_avg_slow, %calc_avgs ]
  %img_avg = phi float [ 0.0, %fca_empty ], [ %img_avg_fast, %fca_fin ], [ %img_avg_slow, %calc_avgs ]
  %out_p = load ptr, ptr %out_file, align 8
  %want_out = icmp ne ptr %out_p, null
  %is_flip = icmp eq i32 %mid, 3
  br i1 %is_flip, label %do_flip, label %do_std_metric

do_std_metric:
  %eimg_arg = select i1 %want_out, ptr %err_img, ptr null
  %err_std = call float @imgtool_image_diff_metric(ptr %cur_img, ptr %ref_img, i32 %mid, ptr %eimg_arg, ptr %max_err)
  %me_std = load float, ptr %max_err, align 4
  br i1 %want_out, label %chk_eimg_ok, label %report
chk_eimg_ok:
  %ep_chk_p = getelementptr %struct.PbrtImage, ptr %err_img, i64 0, i32 6
  %ep_chk = load ptr, ptr %ep_chk_p, align 8
  %ep_null = icmp eq ptr %ep_chk, null
  br i1 %ep_null, label %fail_alloc_diff, label %report

do_flip:
  %is3 = icmp eq i32 %ch, 3
  br i1 %is3, label %flip_ok, label %flip_bad_ch
flip_bad_ch:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  call void @pbrt_err(ptr @s_diff_flip3)
  ret i32 1

flip_ok:
  ; Convert to Float only when not already Float (skip redundant copy!)
  br i1 %cf_is2, label %flip_chk_r, label %flip_cvt_c
flip_cvt_c:
  %fc1 = call i32 @imgtool_image_convert_format(ptr %cur_img, ptr %tmp_img, i32 2)
  %fc1_ok = icmp ne i32 %fc1, 0
  br i1 %fc1_ok, label %flip_c1_ok, label %fail_alloc_diff
flip_c1_ok:
  call void @lml_img_free(ptr %cur_img)
  %cf_v = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %cf_v, ptr %cur_img, align 8
  br label %flip_chk_r

flip_chk_r:
  br i1 %rf_is2, label %flip_c2_ok, label %flip_cvt_r
flip_cvt_r:
  %fc2 = call i32 @imgtool_image_convert_format(ptr %ref_img, ptr %tmp_img, i32 2)
  %fc2_ok = icmp ne i32 %fc2, 0
  br i1 %fc2_ok, label %flip_c2_do, label %fail_alloc_diff
flip_c2_do:
  call void @lml_img_free(ptr %ref_img)
  %rf_v = load %struct.PbrtImage, ptr %tmp_img, align 8
  store %struct.PbrtImage %rf_v, ptr %ref_img, align 8
  br label %flip_c2_ok

flip_c2_ok:
  %cpix_p = getelementptr %struct.PbrtImage, ptr %cur_img, i64 0, i32 6
  %rpix_p = getelementptr %struct.PbrtImage, ptr %ref_img, i64 0, i32 6
  %cpix = load ptr, ptr %cpix_p, align 8
  %rpix = load ptr, ptr %rpix_p, align 8
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %nvals = mul i64 %npix, 3
  br label %cl_loop

cl_loop:
  %ci = phi i64 [ 0, %flip_c2_ok ], [ %ci1, %cl_loop ]
  %pa = getelementptr float, ptr %cpix, i64 %ci
  %pb = getelementptr float, ptr %rpix, i64 %ci
  %fa = load float, ptr %pa, align 4
  %fb = load float, ptr %pb, align 4
  ; Preserve NaN (do not use llvm.maxnum/minnum which silently turn NaN into 0.0)
  %fa_lt0 = fcmp olt float %fa, 0.0
  %fca0 = select i1 %fa_lt0, float 0.0, float %fa
  %fa_gt1 = fcmp ogt float %fca0, 1.0
  %fca = select i1 %fa_gt1, float 1.0, float %fca0
  %fb_lt0 = fcmp olt float %fb, 0.0
  %fcb0 = select i1 %fb_lt0, float 0.0, float %fb
  %fb_gt1 = fcmp ogt float %fcb0, 1.0
  %fcb = select i1 %fb_gt1, float 1.0, float %fcb0
  store float %fca, ptr %pa, align 4
  store float %fcb, ptr %pb, align 4
  %ci1 = add i64 %ci, 1
  %clmore = icmp slt i64 %ci1, %nvals
  br i1 %clmore, label %cl_loop, label %run_flip

run_flip:
  br i1 %want_out, label %run_flip_alloc, label %run_flip_do
run_flip_alloc:
  %eok_f = call i32 @lml_img_init(ptr %err_img, i32 %w, i32 %h, i32 1, i32 2, i32 0)
  %eg_f = icmp ne i32 %eok_f, 0
  br i1 %eg_f, label %run_flip_epix, label %fail_alloc_diff
run_flip_epix:
  %epix_p = getelementptr %struct.PbrtImage, ptr %err_img, i64 0, i32 6
  %epix_v = load ptr, ptr %epix_p, align 8
  br label %run_flip_do
run_flip_do:
  %epix = phi ptr [ null, %run_flip ], [ %epix_v, %run_flip_epix ]
  %fl_ok = call i32 @lml_flip_compute(ptr %rpix, ptr %cpix, i32 %w, i32 %h, float 0.0, ptr %epix, ptr %flip_mean)
  %fl_good = icmp ne i32 %fl_ok, 0
  br i1 %fl_good, label %flip_done, label %fail_flip_err
fail_flip_err:
  br i1 %want_out, label %fail_flip_free, label %fail_alloc_diff
fail_flip_free:
  call void @lml_img_free(ptr %err_img)
  br label %fail_alloc_diff

flip_done:
  %favg = load float, ptr %flip_mean, align 4
  br label %report

report:
  %err_val = phi float [ %err_std, %do_std_metric ], [ %err_std, %chk_eimg_ok ], [ %favg, %flip_done ]
  %max_v = phi float [ %me_std, %do_std_metric ], [ %me_std, %chk_eimg_ok ], [ %favg, %flip_done ]
  %has_eimg = phi i1 [ false, %do_std_metric ], [ true, %chk_eimg_ok ], [ %want_out, %flip_done ]

  %is_same = fcmp oeq float %max_v, 0.0
  br i1 %is_same, label %ret_same, label %print_diff

ret_same:
  br i1 %has_eimg, label %free_e_same, label %free_both_same
free_e_same:
  call void @lml_img_free(ptr %err_img)
  br label %free_both_same
free_both_same:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  ret i32 0

print_diff:
  %ra_z = fcmp oeq float %ref_avg, 0.0
  %ia_z = fcmp oeq float %img_avg, 0.0
  %both_z = and i1 %ra_z, %ia_z
  %adiff = fsub float %img_avg, %ref_avg
  %a100 = fmul float 100.0, %adiff
  %delta0 = fdiv float %a100, %ref_avg
  %delta = select i1 %both_z, float 0.0, float %delta0
  %adelta = call float @llvm.fabs.f32(float %delta)
  %tol = load float, ptr %difftol, align 4
  %has_tol = fcmp ogt float %tol, 0.0
  %within = fcmp ole float %err_val, %tol
  %pass_tol = and i1 %has_tol, %within

  call void @lml_buf_init(ptr %buf)
  %o0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_diff_hdr)
  %o1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %imf)
  %o2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_sp)
  %o3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %rf)
  %o4 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_diff_avg)
  %iad = fpext float %img_avg to double
  %rad = fpext float %ref_avg to double
  %dd = fpext float %delta to double
  %evd = fpext float %err_val to double
  call void @imgtool_fmt_f64_general(ptr %buf, double %iad, i32 8)
  %o5 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_diff_slash)
  call void @imgtool_fmt_f64_general(ptr %buf, double %rad, i32 8)
  %o6 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_diff_lp)
  call void @imgtool_fmt_f64_general(ptr %buf, double %dd, i32 8)
  %o7 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_diff_pct)
  %mstr0 = select i1 %b3, ptr @s_m_flip, ptr @s_m_mse
  %mstr1 = select i1 %b2, ptr @s_m_mrse, ptr %mstr0
  %mstr = select i1 %b0, ptr @s_m_mae, ptr %mstr1
  %o8 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %mstr)
  %o9 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_diff_eq)
  call void @imgtool_fmt_f64_general(ptr %buf, double %evd, i32 8)
  %o10 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nl)
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)

  br i1 %want_out, label %wr_err, label %cleanup
wr_err:
  %wok = call i32 @imgtool_write_image_cs(ptr %out_p, ptr %err_img, i32 0)
  %w_bad = icmp eq i32 %wok, 0
  br i1 %w_bad, label %wr_err_msg, label %cleanup
wr_err_msg:
  call void @pbrt_err(ptr @s_err_write_pfx)
  call void @pbrt_err(ptr %out_p)
  call void @pbrt_err(ptr @s_nl)
  br label %cleanup

cleanup:
  %wr_failed = phi i1 [ false, %print_diff ], [ false, %wr_err ], [ true, %wr_err_msg ]
  br i1 %has_eimg, label %free_e, label %free_both
free_e:
  call void @lml_img_free(ptr %err_img)
  br label %free_both
free_both:
  call void @lml_img_free(ptr %ref_img)
  call void @lml_img_free(ptr %cur_img)
  %not_wf = xor i1 %wr_failed, true
  %ok_rc = and i1 %pass_tol, %not_wf
  %rc = select i1 %ok_rc, i32 0, i32 1
  ret i32 %rc
}

; ============================================================================
; 3. imgtool convert [options] <filename>  (and acesfilmic alias)
; ============================================================================

define dso_local i32 @imgtool_cmd_convert(i32 %argc, ptr %argv, i32 %force_aces) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %out_file = alloca ptr, align 8
  %cs_name = alloca ptr, align 8
  %chan_s = alloca ptr, align 8
  %crop_s = alloca ptr, align 8
  %aces = alloca i32, align 4
  %bw = alloca i32, align 4
  %flipy = alloca i32, align 4
  %fp16 = alloca i32, align 4
  %preserve = alloca i32, align 4
  %tonemap = alloca i32, align 4
  %repeat = alloca i32, align 4
  %scale = alloca float, align 4
  %gamma = alloca float, align 4
  %maxy = alloca float, align 4
  %despike = alloca float, align 4
  %clamp_v = alloca float, align 4
  %crop_w = alloca [4 x i32], align 4
  %ch_idx = alloca [64 x i32], align 4
  %img = alloca %struct.PbrtImage, align 8
  %tmp = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %cmat = alloca %struct.SquareMatrix3, align 4
  %tmp_cs = alloca %struct.RGBColorSpace, align 8
  %nb_avg = alloca [9 x float], align 4
  %nb_vals = alloca [576 x float], align 4 ; 9 * 64 max channels
  %buf = alloca %struct.LmlByteBuf, align 8

  store ptr null, ptr %in_file, align 8
  store ptr null, ptr %out_file, align 8
  store ptr null, ptr %cs_name, align 8
  store ptr null, ptr %chan_s, align 8
  store ptr null, ptr %crop_s, align 8
  store i32 %force_aces, ptr %aces, align 4
  store i32 0, ptr %bw, align 4
  store i32 0, ptr %flipy, align 4
  store i32 0, ptr %fp16, align 4
  store i32 0, ptr %preserve, align 4
  store i32 0, ptr %tonemap, align 4
  store i32 1, ptr %repeat, align 4
  store float 1.0, ptr %scale, align 4
  store float 1.0, ptr %gamma, align 4
  store float 1.0, ptr %maxy, align 4
  store float f0x7F800000, ptr %despike, align 4
  store float f0x7F800000, ptr %clamp_v, align 4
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
  %i = load i32, ptr %idx, align 4
  %done_a = icmp sge i32 %i, %argc
  br i1 %done_a, label %chk_req, label %pa1
pa1:
  %r1 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_aces1, ptr %aces)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %pa1_ok
pa1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %pa2
pa2:
  %r2 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_aces2, ptr %aces)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %pa2_ok
pa2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %pa3
pa3:
  %r3 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_bw, ptr %bw)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %pa3_ok
pa3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %pa4
pa4:
  %r4 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_channels, ptr %chan_s)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_req, label %pa4_ok
pa4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %anext, label %pa5
pa5:
  %r5 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_clamp, ptr %clamp_v)
  %e5 = icmp slt i32 %r5, 0
  br i1 %e5, label %bad_req, label %pa5_ok
pa5_ok:
  %h5 = icmp sgt i32 %r5, 0
  br i1 %h5, label %anext, label %pa6
pa6:
  %r6 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_colorspace, ptr %cs_name)
  %e6 = icmp slt i32 %r6, 0
  br i1 %e6, label %bad_req, label %pa6_ok
pa6_ok:
  %h6 = icmp sgt i32 %r6, 0
  br i1 %h6, label %anext, label %pa7
pa7:
  %r7 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_crop, ptr %crop_s)
  %e7 = icmp slt i32 %r7, 0
  br i1 %e7, label %bad_req, label %pa7_ok
pa7_ok:
  %h7 = icmp sgt i32 %r7, 0
  br i1 %h7, label %anext, label %pa8
pa8:
  %r8 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_despike, ptr %despike)
  %e8 = icmp slt i32 %r8, 0
  br i1 %e8, label %bad_req, label %pa8_ok
pa8_ok:
  %h8 = icmp sgt i32 %r8, 0
  br i1 %h8, label %anext, label %pa9
pa9:
  %r9 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_fp16, ptr %fp16)
  %e9 = icmp slt i32 %r9, 0
  br i1 %e9, label %bad_req, label %pa9_ok
pa9_ok:
  %h9 = icmp sgt i32 %r9, 0
  br i1 %h9, label %anext, label %pa10
pa10:
  %r10 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_flipy, ptr %flipy)
  %e10 = icmp slt i32 %r10, 0
  br i1 %e10, label %bad_req, label %pa10_ok
pa10_ok:
  %h10 = icmp sgt i32 %r10, 0
  br i1 %h10, label %anext, label %pa11
pa11:
  %r11 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_gamma, ptr %gamma)
  %e11 = icmp slt i32 %r11, 0
  br i1 %e11, label %bad_req, label %pa11_ok
pa11_ok:
  %h11 = icmp sgt i32 %r11, 0
  br i1 %h11, label %anext, label %pa12
pa12:
  %r12 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_maxlum, ptr %maxy)
  %e12 = icmp slt i32 %r12, 0
  br i1 %e12, label %bad_req, label %pa12_ok
pa12_ok:
  %h12 = icmp sgt i32 %r12, 0
  br i1 %h12, label %anext, label %pa13
pa13:
  %r13 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_outfile, ptr %out_file)
  %e13 = icmp slt i32 %r13, 0
  br i1 %e13, label %bad_req, label %pa13_ok
pa13_ok:
  %h13 = icmp sgt i32 %r13, 0
  br i1 %h13, label %anext, label %pa14
pa14:
  %r14 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_preserve, ptr %preserve)
  %e14 = icmp slt i32 %r14, 0
  br i1 %e14, label %bad_req, label %pa14_ok
pa14_ok:
  %h14 = icmp sgt i32 %r14, 0
  br i1 %h14, label %anext, label %pa15
pa15:
  %r15 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_repeat, ptr %repeat)
  %e15 = icmp slt i32 %r15, 0
  br i1 %e15, label %bad_req, label %pa15_ok
pa15_ok:
  %h15 = icmp sgt i32 %r15, 0
  br i1 %h15, label %anext, label %pa16
pa16:
  %r16 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_scale, ptr %scale)
  %e16 = icmp slt i32 %r16, 0
  br i1 %e16, label %bad_req, label %pa16_ok
pa16_ok:
  %h16 = icmp sgt i32 %r16, 0
  br i1 %h16, label %anext, label %pa17
pa17:
  %r17 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_tonemap, ptr %tonemap)
  %e17 = icmp slt i32 %r17, 0
  br i1 %e17, label %bad_req, label %pa17_ok
pa17_ok:
  %h17 = icmp sgt i32 %r17, 0
  br i1 %h17, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %is_emp = icmp eq i8 %c0, 0
  %bad_p = or i1 %isf, %is_emp
  br i1 %bad_p, label %bad_req, label %chk_in
chk_in:
  %cur = load ptr, ptr %in_file, align 8
  %empty = icmp eq ptr %cur, null
  br i1 %empty, label %st_in, label %bad_req
st_in:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_cvt_need)
  ret i32 1

chk_req:
  %inf = load ptr, ptr %in_file, align 8
  %outf = load ptr, ptr %out_file, align 8
  %my_chk = load float, ptr %maxy, align 4
  %rep_chk = load i32, ptr %repeat, align 4
  %sc_chk = load float, ptr %scale, align 4
  %clamp_chk = load float, ptr %clamp_v, align 4
  %ni = icmp eq ptr %inf, null
  %no = icmp eq ptr %outf, null
  %bad_my = fcmp ule float %my_chk, 0.0
  %bad_rep = icmp sle i32 %rep_chk, 0
  %bad_sc = fcmp ueq float %sc_chk, 0.0
  %bad_cl = fcmp ult float %clamp_chk, 0.0
  %b0 = or i1 %ni, %no
  %b1 = or i1 %bad_my, %bad_rep
  %b2 = or i1 %b0, %b1
  %b3 = or i1 %b2, %bad_sc
  %bad = or i1 %b3, %bad_cl
  br i1 %bad, label %bad_req, label %rd_img

rd_img:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %img, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %step_ch, label %rd_fail
rd_fail:
  call void @pbrt_err(ptr @s_err_read_pfx)
  call void @pbrt_err(ptr %inf)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

step_ch:
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %out_cs0 = load i32, ptr %pcs, align 4
  %chsp = load ptr, ptr %chan_s, align 8
  %has_chs = icmp ne ptr %chsp, null
  br i1 %has_chs, label %do_ch, label %step_crop
do_ch:
  %chp0 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %ch0 = load i32, ptr %chp0, align 4
  %nsel = call i32 @parse_channel_spec(ptr %chsp, i32 %ch0, ptr %ch_idx)
  %sok = icmp sgt i32 %nsel, 0
  br i1 %sok, label %ap_ch, label %fail_free
ap_ch:
  %sc = call i32 @imgtool_image_select_channels(ptr %img, ptr %tmp, ptr %ch_idx, i32 %nsel)
  %sc_ok = icmp ne i32 %sc, 0
  br i1 %sc_ok, label %ap_ch_ok, label %fail_alloc_cvt
ap_ch_ok:
  call void @lml_img_free(ptr %img)
  %v_ch = load %struct.PbrtImage, ptr %tmp, align 8
  store %struct.PbrtImage %v_ch, ptr %img, align 8
  br label %step_crop

step_crop:
  %crsp = load ptr, ptr %crop_s, align 8
  %has_cr = icmp ne ptr %crsp, null
  br i1 %has_cr, label %do_crop, label %step_promote
do_crop:
  %pcok = call i32 @imgtool_parse_csv_i32s(ptr %crsp, ptr %cw0, i32 4)
  %pcg = icmp ne i32 %pcok, 0
  br i1 %pcg, label %ap_crop, label %fail_free
ap_crop:
  %x0v = load i32, ptr %cw0, align 4
  %x1v0 = load i32, ptr %cw1, align 4
  %y0v = load i32, ptr %cw2, align 4
  %y1v0 = load i32, ptr %cw3, align 4
  %x1n = icmp slt i32 %x1v0, 0
  %x1d = sub i32 %x0v, %x1v0
  %x1v = select i1 %x1n, i32 %x1d, i32 %x1v0
  %y1n = icmp slt i32 %y1v0, 0
  %y1d = sub i32 %y0v, %y1v0
  %y1v = select i1 %y1n, i32 %y1d, i32 %y1v0

  ; Match pbrt-v4 convert --crop with cropped EXR metadata (pixelBounds / fullResolution)
  %orig_wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %orig_hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %orig_w = load i32, ptr %orig_wp, align 4
  %orig_h = load i32, ptr %orig_hp, align 4
  %m_hfr_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %m_fw_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %m_fh_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  %m_hpb_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %m_px0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %m_py0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %m_px1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %m_py1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %m_hfr = load i32, ptr %m_hfr_p, align 4
  %m_fw = load i32, ptr %m_fw_p, align 4
  %m_fh = load i32, ptr %m_fh_p, align 4
  %m_hpb = load i32, ptr %m_hpb_p, align 4
  %m_px0 = load i32, ptr %m_px0_p, align 4
  %m_py0 = load i32, ptr %m_py0_p, align 4
  %has_mfr = icmp ne i32 %m_hfr, 0
  %has_mpb = icmp ne i32 %m_hpb, 0
  %full_w = select i1 %has_mfr, i32 %m_fw, i32 %orig_w
  %full_h = select i1 %has_mfr, i32 %m_fh, i32 %orig_h
  %off_x = select i1 %has_mpb, i32 %m_px0, i32 0
  %off_y = select i1 %has_mpb, i32 %m_py0, i32 0
  %lx0 = sub i32 %x0v, %off_x
  %ly0 = sub i32 %y0v, %off_y
  %lx1 = sub i32 %x1v, %off_x
  %ly1 = sub i32 %y1v, %off_y
  %crk = call i32 @imgtool_image_crop(ptr %img, ptr %tmp, i32 %lx0, i32 %ly0, i32 %lx1, i32 %ly1)
  %crg = icmp ne i32 %crk, 0
  br i1 %crg, label %sw_crop, label %fail_free
sw_crop:
  store i32 1, ptr %m_hfr_p, align 4
  store i32 %full_w, ptr %m_fw_p, align 4
  store i32 %full_h, ptr %m_fh_p, align 4
  store i32 1, ptr %m_hpb_p, align 4
  store i32 %x0v, ptr %m_px0_p, align 4
  store i32 %y0v, ptr %m_py0_p, align 4
  store i32 %x1v, ptr %m_px1_p, align 4
  store i32 %y1v, ptr %m_py1_p, align 4
  call void @lml_img_free(ptr %img)
  %v_cr = load %struct.PbrtImage, ptr %tmp, align 8
  store %struct.PbrtImage %v_cr, ptr %img, align 8
  br label %step_promote

step_promote:
  %csnp = load ptr, ptr %cs_name, align 8
  %has_cs = icmp ne ptr %csnp, null
  %sc_v = load float, ptr %scale, align 4
  %gm_v = load float, ptr %gamma, align 4
  %tm_v = load i32, ptr %tonemap, align 4
  %pr_v = load i32, ptr %preserve, align 4
  %ac_v = load i32, ptr %aces, align 4
  %n0 = zext i1 %has_cs to i32
  %sc_ne = fcmp one float %sc_v, 1.0
  %n1 = zext i1 %sc_ne to i32
  %gm_ne = fcmp one float %gm_v, 1.0
  %n2 = zext i1 %gm_ne to i32
  %n01 = add i32 %n0, %n1
  %n23 = add i32 %n2, %tm_v
  %n45 = add i32 %pr_v, %ac_v
  %na = add i32 %n01, %n23
  %nops = add i32 %na, %n45
  %fmtp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 3
  %fmt0 = load i32, ptr %fmtp, align 4
  %gt1 = icmp sgt i32 %nops, 1
  %not_f32 = icmp ne i32 %fmt0, 2
  %do_prom = and i1 %gt1, %not_f32
  br i1 %do_prom, label %prom_f32, label %step_clamp
prom_f32:
  %pk = call i32 @imgtool_image_convert_format(ptr %img, ptr %tmp, i32 2)
  %pk_ok = icmp ne i32 %pk, 0
  br i1 %pk_ok, label %prom_f32_ok, label %fail_alloc_cvt
prom_f32_ok:
  call void @lml_img_free(ptr %img)
  %v_pr = load %struct.PbrtImage, ptr %tmp, align 8
  store %struct.PbrtImage %v_pr, ptr %img, align 8
  br label %step_clamp

step_clamp:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %chp, align 4
  %cl_lim = load float, ptr %clamp_v, align 4
  %do_cl = fcmp olt float %cl_lim, f0x7F800000
  br i1 %do_cl, label %cl_y, label %step_cs

cl_y:
  %cly = phi i32 [ 0, %step_clamp ], [ %cly1, %cl_yn ]
  %clyd = icmp sge i32 %cly, %h
  br i1 %clyd, label %step_cs, label %cl_x
cl_x:
  %clx = phi i32 [ 0, %cl_y ], [ %clx1, %cl_xn ]
  %clxd = icmp sge i32 %clx, %w
  br i1 %clxd, label %cl_yn, label %cl_m
cl_m:
  %cmc = phi i32 [ 0, %cl_x ], [ %cmc1, %cl_m ]
  %cmv = phi float [ 0.0, %cl_x ], [ %cmv1, %cl_m ]
  %cv = call float @lml_img_get_channel(ptr %img, i32 %clx, i32 %cly, i32 %cmc, i32 1)
  %cgt = fcmp ogt float %cv, %cmv
  %cmv1 = select i1 %cgt, float %cv, float %cmv
  %cmc1 = add i32 %cmc, 1
  %cmm = icmp slt i32 %cmc1, %ch
  br i1 %cmm, label %cl_m, label %cl_chk
cl_chk:
  %over0 = fcmp ogt float %cmv1, %cl_lim
  %pos_m = fcmp ogt float %cmv1, 0.0
  %over = and i1 %over0, %pos_m
  br i1 %over, label %cl_sc_p, label %cl_xn
cl_sc_p:
  %cs_fac = fdiv float %cl_lim, %cmv1
  br label %cl_sc
cl_sc:
  %csc = phi i32 [ 0, %cl_sc_p ], [ %csc1, %cl_sc ]
  %csv0 = call float @lml_img_get_channel(ptr %img, i32 %clx, i32 %cly, i32 %csc, i32 1)
  %csv1 = fmul float %csv0, %cs_fac
  call void @lml_img_set_channel(ptr %img, i32 %clx, i32 %cly, i32 %csc, float %csv1)
  %csc1 = add i32 %csc, 1
  %csm = icmp slt i32 %csc1, %ch
  br i1 %csm, label %cl_sc, label %cl_xn
cl_xn:
  %clx1 = add i32 %clx, 1
  br label %cl_x
cl_yn:
  %cly1 = add i32 %cly, 1
  br label %cl_y

step_cs:
  br i1 %has_cs, label %do_cs, label %step_bw
do_cs:
  %dst_id = call i32 @cs_name_to_id(ptr %csnp)
  %bad_cs0 = icmp eq i32 %dst_id, 0
  %bad_cs_ch = icmp slt i32 %ch, 3
  %bad_cs = or i1 %bad_cs0, %bad_cs_ch
  br i1 %bad_cs, label %err_cs, label %cs_mat
err_cs:
  call void @pbrt_err(ptr @s_cvt_bad_cs)
  br label %fail_free
cs_mat:
  %src_cs = call ptr @imgtool_meta_to_colorspace(ptr %meta, ptr %tmp_cs)
  %dst_cs = call ptr @cs_id_to_ptr(i32 %dst_id)
  call void @imgtool_convert_cs_mat(ptr %src_cs, ptr %dst_cs, ptr %cmat)
  br label %cs_y
cs_y:
  %csy = phi i32 [ 0, %cs_mat ], [ %csy1, %cs_yn ]
  %csyd = icmp sge i32 %csy, %h
  br i1 %csyd, label %step_bw, label %cs_x
cs_x:
  %csx = phi i32 [ 0, %cs_y ], [ %csx1, %cs_x ]
  %r_i = call float @lml_img_get_channel(ptr %img, i32 %csx, i32 %csy, i32 0, i32 1)
  %g_i = call float @lml_img_get_channel(ptr %img, i32 %csx, i32 %csy, i32 1, i32 1)
  %b_i = call float @lml_img_get_channel(ptr %img, i32 %csx, i32 %csy, i32 2, i32 1)
  %vin = call %struct.Vec3f @pbrt_vec3_make(float %r_i, float %g_i, float %b_i)
  %vout = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %cmat, %struct.Vec3f %vin)
  %ro = extractvalue %struct.Vec3f %vout, 0
  %go = extractvalue %struct.Vec3f %vout, 1
  %bo = extractvalue %struct.Vec3f %vout, 2
  call void @lml_img_set_channel(ptr %img, i32 %csx, i32 %csy, i32 0, float %ro)
  call void @lml_img_set_channel(ptr %img, i32 %csx, i32 %csy, i32 1, float %go)
  call void @lml_img_set_channel(ptr %img, i32 %csx, i32 %csy, i32 2, float %bo)
  %csx1 = add i32 %csx, 1
  %csxm = icmp slt i32 %csx1, %w
  br i1 %csxm, label %cs_x, label %cs_yn
cs_yn:
  %csy1 = add i32 %csy, 1
  br label %cs_y

step_bw:
  %out_cs = phi i32 [ %out_cs0, %step_cs ], [ %dst_id, %cs_y ]
  %bw_v = load i32, ptr %bw, align 4
  %do_bw = icmp ne i32 %bw_v, 0
  br i1 %do_bw, label %bw_y, label %step_despike
bw_y:
  %bwy = phi i32 [ 0, %step_bw ], [ %bwy1, %bw_yn ]
  %bwyd = icmp sge i32 %bwy, %h
  br i1 %bwyd, label %step_despike, label %bw_x
bw_x:
  %bwx = phi i32 [ 0, %bw_y ], [ %bwx1, %bw_xn ]
  %bwxd = icmp sge i32 %bwx, %w
  br i1 %bwxd, label %bw_yn, label %bw_s
bw_s:
  %bwc = phi i32 [ 0, %bw_x ], [ %bwc1, %bw_s ]
  %bws = phi float [ 0.0, %bw_x ], [ %bws1, %bw_s ]
  %bwv = call float @lml_img_get_channel(ptr %img, i32 %bwx, i32 %bwy, i32 %bwc, i32 1)
  %bws1 = fadd float %bws, %bwv
  %bwc1 = add i32 %bwc, 1
  %bwm = icmp slt i32 %bwc1, %ch
  br i1 %bwm, label %bw_s, label %bw_w_p
bw_w_p:
  %chf_bw = sitofp i32 %ch to float
  %bw_avg = fdiv float %bws1, %chf_bw
  br label %bw_w
bw_w:
  %bwwc = phi i32 [ 0, %bw_w_p ], [ %bwwc1, %bw_w ]
  call void @lml_img_set_channel(ptr %img, i32 %bwx, i32 %bwy, i32 %bwwc, float %bw_avg)
  %bwwc1 = add i32 %bwwc, 1
  %bwwm = icmp slt i32 %bwwc1, %ch
  br i1 %bwwm, label %bw_w, label %bw_xn
bw_xn:
  %bwx1 = add i32 %bwx, 1
  br label %bw_x
bw_yn:
  %bwy1 = add i32 %bwy, 1
  br label %bw_y

step_despike:
  %dl = load float, ptr %despike, align 4
  %do_ds = fcmp olt float %dl, f0x7F800000
  br i1 %do_ds, label %ds_init, label %step_scale
ds_init:
  %ds_ch_hi = icmp sgt i32 %ch, 64
  br i1 %ds_ch_hi, label %fail_ch64_cvt, label %ds_clone
ds_clone:
  %dcl = call i32 @imgtool_image_clone(ptr %img, ptr %tmp)
  %dcl_ok = icmp ne i32 %dcl, 0
  br i1 %dcl_ok, label %ds_clone_ok, label %fail_alloc_cvt
ds_clone_ok:
  %chf_ds = sitofp i32 %ch to float
  br label %ds_y
ds_y:
  %dsy = phi i32 [ 0, %ds_clone_ok ], [ %dsy1, %ds_yn ]
  %dscnt = phi i32 [ 0, %ds_clone_ok ], [ %dscnt_x, %ds_yn ]
  %dsyd = icmp sge i32 %dsy, %h
  br i1 %dsyd, label %ds_done, label %ds_x
ds_x:
  %dsx = phi i32 [ 0, %ds_y ], [ %dsx1, %ds_xn ]
  %dsc_x = phi i32 [ %dscnt, %ds_y ], [ %dsc_n, %ds_xn ]
  %dsxd = icmp sge i32 %dsx, %w
  br i1 %dsxd, label %ds_yn, label %ds_avg
ds_avg:
  %dac = phi i32 [ 0, %ds_x ], [ %dac1, %ds_avg ]
  %das = phi float [ 0.0, %ds_x ], [ %das1, %ds_avg ]
  %dav = call float @lml_img_get_channel(ptr %img, i32 %dsx, i32 %dsy, i32 %dac, i32 1)
  %das1 = fadd float %das, %dav
  %dac1 = add i32 %dac, 1
  %dam = icmp slt i32 %dac1, %ch
  br i1 %dam, label %ds_avg, label %ds_chk
ds_chk:
  %da_m = fdiv float %das1, %chf_ds
  %is_sp = fcmp uge float %da_m, %dl
  br i1 %is_sp, label %ds_collect, label %ds_xn
ds_collect:
  %dsc_inc = add i32 %dsc_x, 1
  br label %ds_dy
ds_dy:
  %dy = phi i32 [ -1, %ds_collect ], [ %dy1, %ds_dyn ]
  %nv = phi i32 [ 0, %ds_collect ], [ %nv_dx, %ds_dyn ]
  %dyd = icmp sgt i32 %dy, 1
  br i1 %dyd, label %ds_sort_o, label %ds_dy_chk
ds_dy_chk:
  %ny = add i32 %dsy, %dy
  %ny0 = icmp slt i32 %ny, 0
  %ny1 = icmp sge i32 %ny, %h
  %nyb = or i1 %ny0, %ny1
  br i1 %nyb, label %ds_dyn, label %ds_dx
ds_dx:
  %dx = phi i32 [ -1, %ds_dy_chk ], [ %dx1, %ds_dxn ]
  %nvc = phi i32 [ %nv, %ds_dy_chk ], [ %nvc_n, %ds_dxn ]
  %dxd = icmp sgt i32 %dx, 1
  br i1 %dxd, label %ds_dyn, label %ds_dx_chk
ds_dx_chk:
  %nx = add i32 %dsx, %dx
  %nx0 = icmp slt i32 %nx, 0
  %nx1 = icmp sge i32 %nx, %w
  %nxb = or i1 %nx0, %nx1
  br i1 %nxb, label %ds_dxn, label %ds_load_nb
ds_load_nb:
  %nc = phi i32 [ 0, %ds_dx_chk ], [ %nc1, %ds_load_nb ]
  %ns = phi float [ 0.0, %ds_dx_chk ], [ %ns1, %ds_load_nb ]
  %nv_val = call float @lml_img_get_channel(ptr %img, i32 %nx, i32 %ny, i32 %nc, i32 1)
  %nvc64 = sext i32 %nvc to i64
  %nb_row = mul i64 %nvc64, 64
  %nc64 = sext i32 %nc to i64
  %nb_off = add i64 %nb_row, %nc64
  %nbp = getelementptr [576 x float], ptr %nb_vals, i64 0, i64 %nb_off
  store float %nv_val, ptr %nbp, align 4
  %ns1 = fadd float %ns, %nv_val
  %nc1 = add i32 %nc, 1
  %ncm = icmp slt i32 %nc1, %ch
  br i1 %ncm, label %ds_load_nb, label %ds_st_nb
ds_st_nb:
  %navg = fdiv float %ns1, %chf_ds
  %nvc64b = sext i32 %nvc to i64
  %nap = getelementptr [9 x float], ptr %nb_avg, i64 0, i64 %nvc64b
  store float %navg, ptr %nap, align 4
  %nvc_inc = add i32 %nvc, 1
  br label %ds_dxn
ds_dxn:
  %nvc_n = phi i32 [ %nvc, %ds_dx_chk ], [ %nvc_inc, %ds_st_nb ]
  %dx1 = add i32 %dx, 1
  br label %ds_dx
ds_dyn:
  %nv_dx = phi i32 [ %nv, %ds_dy_chk ], [ %nvc, %ds_dx ]
  %dy1 = add i32 %dy, 1
  br label %ds_dy

; Bubble sort the <= 9 neighbors by average to pick median at nv/2
ds_sort_o:
  %si = phi i32 [ 0, %ds_dy ], [ %si1, %ds_sort_on ]
  %sid = icmp sge i32 %si, %nv
  br i1 %sid, label %ds_pick, label %ds_sort_i
ds_sort_i:
  %sj = phi i32 [ %si, %ds_sort_o ], [ %sj1, %ds_sort_in ]
  %sj1 = add i32 %sj, 1
  %sjd = icmp sge i32 %sj1, %nv
  br i1 %sjd, label %ds_sort_on, label %ds_cmp
ds_cmp:
  %si64 = sext i32 %si to i64
  %sj64 = sext i32 %sj1 to i64
  %pa_i = getelementptr [9 x float], ptr %nb_avg, i64 0, i64 %si64
  %pa_j = getelementptr [9 x float], ptr %nb_avg, i64 0, i64 %sj64
  %va_i = load float, ptr %pa_i, align 4
  %va_j = load float, ptr %pa_j, align 4
  %swp = fcmp olt float %va_j, %va_i
  br i1 %swp, label %ds_do_swap, label %ds_sort_in
ds_do_swap:
  store float %va_j, ptr %pa_i, align 4
  store float %va_i, ptr %pa_j, align 4
  br label %ds_sw_ch
ds_sw_ch:
  %swc = phi i32 [ 0, %ds_do_swap ], [ %swc1, %ds_sw_ch ]
  %swc64 = sext i32 %swc to i64
  %ri0 = mul i64 %si64, 64
  %rj0 = mul i64 %sj64, 64
  %oi = add i64 %ri0, %swc64
  %oj = add i64 %rj0, %swc64
  %pvi = getelementptr [576 x float], ptr %nb_vals, i64 0, i64 %oi
  %pvj = getelementptr [576 x float], ptr %nb_vals, i64 0, i64 %oj
  %vi = load float, ptr %pvi, align 4
  %vj = load float, ptr %pvj, align 4
  store float %vj, ptr %pvi, align 4
  store float %vi, ptr %pvj, align 4
  %swc1 = add i32 %swc, 1
  %swcm = icmp slt i32 %swc1, %ch
  br i1 %swcm, label %ds_sw_ch, label %ds_sort_in
ds_sort_in:
  br label %ds_sort_i
ds_sort_on:
  %si1 = add i32 %si, 1
  br label %ds_sort_o

ds_pick:
  %mid_i = sdiv i32 %nv, 2
  %mid64 = sext i32 %mid_i to i64
  %mbase = mul i64 %mid64, 64
  br label %ds_wr
ds_wr:
  %wc = phi i32 [ 0, %ds_pick ], [ %wc1, %ds_wr ]
  %wc64 = sext i32 %wc to i64
  %moff = add i64 %mbase, %wc64
  %mp = getelementptr [576 x float], ptr %nb_vals, i64 0, i64 %moff
  %mv = load float, ptr %mp, align 4
  call void @lml_img_set_channel(ptr %tmp, i32 %dsx, i32 %dsy, i32 %wc, float %mv)
  %wc1 = add i32 %wc, 1
  %wcm = icmp slt i32 %wc1, %ch
  br i1 %wcm, label %ds_wr, label %ds_xn

ds_xn:
  %dsc_n = phi i32 [ %dsc_x, %ds_chk ], [ %dsc_inc, %ds_wr ]
  %dsx1 = add i32 %dsx, 1
  br label %ds_x
ds_yn:
  %dscnt_x = phi i32 [ %dsc_x, %ds_x ]
  %dsy1 = add i32 %dsy, 1
  br label %ds_y
ds_done:
  call void @lml_img_free(ptr %img)
  %v_ds = load %struct.PbrtImage, ptr %tmp, align 8
  store %struct.PbrtImage %v_ds, ptr %img, align 8
  call void @lml_buf_init(ptr %buf)
  %ds0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr %inf)
  %ds1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cvt_desp)
  %dsc64 = sext i32 %dscnt to i64
  call void @lml_fmt_i64(ptr %buf, i64 %dsc64)
  %ds2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cvt_pix)
  %ds3 = call i32 @lml_buf_push_u8(ptr %buf, i8 0)
  %dsdp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %dsd = load ptr, ptr %dsdp, align 8
  call void @pbrt_err(ptr %dsd)
  call void @lml_buf_free(ptr %buf)
  br label %step_scale

step_scale:
  br i1 %sc_ne, label %sc_y, label %step_gamma
sc_y:
  %scy = phi i32 [ 0, %step_scale ], [ %scy1, %sc_yn ]
  %scyd = icmp sge i32 %scy, %h
  br i1 %scyd, label %step_gamma, label %sc_x
sc_x:
  %scx = phi i32 [ 0, %sc_y ], [ %scx1, %sc_xn ]
  %scxd = icmp sge i32 %scx, %w
  br i1 %scxd, label %sc_yn, label %sc_c
sc_c:
  %scc = phi i32 [ 0, %sc_x ], [ %scc1, %sc_c ]
  %sv0 = call float @lml_img_get_channel(ptr %img, i32 %scx, i32 %scy, i32 %scc, i32 1)
  %sv1 = fmul float %sv0, %sc_v
  call void @lml_img_set_channel(ptr %img, i32 %scx, i32 %scy, i32 %scc, float %sv1)
  %scc1 = add i32 %scc, 1
  %scm = icmp slt i32 %scc1, %ch
  br i1 %scm, label %sc_c, label %sc_xn
sc_xn:
  %scx1 = add i32 %scx, 1
  br label %sc_x
sc_yn:
  %scy1 = add i32 %scy, 1
  br label %sc_y

step_gamma:
  br i1 %gm_ne, label %gm_y, label %step_tm
gm_y:
  %gmy = phi i32 [ 0, %step_gamma ], [ %gmy1, %gm_yn ]
  %gmyd = icmp sge i32 %gmy, %h
  br i1 %gmyd, label %step_tm, label %gm_x
gm_x:
  %gmx = phi i32 [ 0, %gm_y ], [ %gmx1, %gm_xn ]
  %gmxd = icmp sge i32 %gmx, %w
  br i1 %gmxd, label %gm_yn, label %gm_c
gm_c:
  %gmc = phi i32 [ 0, %gm_x ], [ %gmc1, %gm_c ]
  %gv0 = call float @lml_img_get_channel(ptr %img, i32 %gmx, i32 %gmy, i32 %gmc, i32 1)
  %gpos = fcmp ogt float %gv0, 0.0
  %gv_cl = select i1 %gpos, float %gv0, float 0.0
  %gv1 = call float @lml_powf(float %gv_cl, float %gm_v)
  call void @lml_img_set_channel(ptr %img, i32 %gmx, i32 %gmy, i32 %gmc, float %gv1)
  %gmc1 = add i32 %gmc, 1
  %gmm = icmp slt i32 %gmc1, %ch
  br i1 %gmm, label %gm_c, label %gm_xn
gm_xn:
  %gmx1 = add i32 %gmx, 1
  br label %gm_x
gm_yn:
  %gmy1 = add i32 %gmy, 1
  br label %gm_y

step_tm:
  %do_tm = icmp ne i32 %tm_v, 0
  br i1 %do_tm, label %tm_prep, label %step_pres
tm_prep:
  %my = load float, ptr %maxy, align 4
  %my2 = fmul float %my, %my
  %chf_tm = sitofp i32 %ch to float
  br label %tm_y
tm_y:
  %tmy = phi i32 [ 0, %tm_prep ], [ %tmy1, %tm_yn ]
  %tmyd = icmp sge i32 %tmy, %h
  br i1 %tmyd, label %step_pres, label %tm_x
tm_x:
  %tmx = phi i32 [ 0, %tm_y ], [ %tmx1, %tm_xn ]
  %tmxd = icmp sge i32 %tmx, %w
  br i1 %tmxd, label %tm_yn, label %tm_s
tm_s:
  %tmc = phi i32 [ 0, %tm_x ], [ %tmc1, %tm_s ]
  %tms = phi float [ 0.0, %tm_x ], [ %tms1, %tm_s ]
  %tmv = call float @lml_img_get_channel(ptr %img, i32 %tmx, i32 %tmy, i32 %tmc, i32 1)
  %tms1 = fadd float %tms, %tmv
  %tmc1 = add i32 %tmc, 1
  %tmm = icmp slt i32 %tmc1, %ch
  br i1 %tmm, label %tm_s, label %tm_ap_p
tm_ap_p:
  %lum = fdiv float %tms1, %chf_tm
  %l_my2 = fdiv float %lum, %my2
  %t_num = fadd float 1.0, %l_my2
  %t_den = fadd float 1.0, %lum
  %t_s = fdiv float %t_num, %t_den
  br label %tm_ap
tm_ap:
  %tac = phi i32 [ 0, %tm_ap_p ], [ %tac1, %tm_ap ]
  %tav0 = call float @lml_img_get_channel(ptr %img, i32 %tmx, i32 %tmy, i32 %tac, i32 1)
  %tav1 = fmul float %tav0, %t_s
  call void @lml_img_set_channel(ptr %img, i32 %tmx, i32 %tmy, i32 %tac, float %tav1)
  %tac1 = add i32 %tac, 1
  %tam = icmp slt i32 %tac1, %ch
  br i1 %tam, label %tm_ap, label %tm_xn
tm_xn:
  %tmx1 = add i32 %tmx, 1
  br label %tm_x
tm_yn:
  %tmy1 = add i32 %tmy, 1
  br label %tm_y

step_pres:
  %do_pr = icmp ne i32 %pr_v, 0
  br i1 %do_pr, label %pr_y, label %step_aces
pr_y:
  %pry = phi i32 [ 0, %step_pres ], [ %pry1, %pr_yn ]
  %pryd = icmp sge i32 %pry, %h
  br i1 %pryd, label %step_aces, label %pr_x
pr_x:
  %prx = phi i32 [ 0, %pr_y ], [ %prx1, %pr_xn ]
  %prxd = icmp sge i32 %prx, %w
  br i1 %prxd, label %pr_yn, label %pr_m
pr_m:
  %pmc = phi i32 [ 0, %pr_x ], [ %pmc1, %pr_m ]
  %pmv = phi float [ f0xFF800000, %pr_x ], [ %pmv1, %pr_m ]
  %pv = call float @lml_img_get_channel(ptr %img, i32 %prx, i32 %pry, i32 %pmc, i32 1)
  %pgt = fcmp ogt float %pv, %pmv
  %pmv1 = select i1 %pgt, float %pv, float %pmv
  %pmc1 = add i32 %pmc, 1
  %pmm = icmp slt i32 %pmc1, %ch
  br i1 %pmm, label %pr_m, label %pr_chk
pr_chk:
  %gt1_p = fcmp ogt float %pmv1, 1.0
  br i1 %gt1_p, label %pr_div, label %pr_xn
pr_div:
  %pdc = phi i32 [ 0, %pr_chk ], [ %pdc1, %pr_div ]
  %pdv0 = call float @lml_img_get_channel(ptr %img, i32 %prx, i32 %pry, i32 %pdc, i32 1)
  %pdv1 = fdiv float %pdv0, %pmv1
  call void @lml_img_set_channel(ptr %img, i32 %prx, i32 %pry, i32 %pdc, float %pdv1)
  %pdc1 = add i32 %pdc, 1
  %pdm = icmp slt i32 %pdc1, %ch
  br i1 %pdm, label %pr_div, label %pr_xn
pr_xn:
  %prx1 = add i32 %prx, 1
  br label %pr_x
pr_yn:
  %pry1 = add i32 %pry, 1
  br label %pr_y

step_aces:
  %do_ac = icmp ne i32 %ac_v, 0
  br i1 %do_ac, label %ac_y, label %step_rep
ac_y:
  %acy = phi i32 [ 0, %step_aces ], [ %acy1, %ac_yn ]
  %acyd = icmp sge i32 %acy, %h
  br i1 %acyd, label %step_rep, label %ac_x
ac_x:
  %acx = phi i32 [ 0, %ac_y ], [ %acx1, %ac_xn ]
  %acxd = icmp sge i32 %acx, %w
  br i1 %acxd, label %ac_yn, label %ac_c
ac_c:
  %acc = phi i32 [ 0, %ac_x ], [ %acc1, %ac_c ]
  %av0 = call float @lml_img_get_channel(ptr %img, i32 %acx, i32 %acy, i32 %acc, i32 1)
  %av1 = call float @lml_aces_filmic_fit(float %av0)
  call void @lml_img_set_channel(ptr %img, i32 %acx, i32 %acy, i32 %acc, float %av1)
  %acc1 = add i32 %acc, 1
  %acm = icmp slt i32 %acc1, %ch
  br i1 %acm, label %ac_c, label %ac_xn
ac_xn:
  %acx1 = add i32 %acx, 1
  br label %ac_x
ac_yn:
  %acy1 = add i32 %acy, 1
  br label %ac_y

step_rep:
  %rep = load i32, ptr %repeat, align 4
  %do_rep = icmp sgt i32 %rep, 1
  br i1 %do_rep, label %rep_init, label %step_flipy
rep_init:
  %nw_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %w, i32 %rep)
  %nw = extractvalue { i32, i1 } %nw_ov, 0
  %nw_bad = extractvalue { i32, i1 } %nw_ov, 1
  %nh_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %h, i32 %rep)
  %nh = extractvalue { i32, i1 } %nh_ov, 0
  %nh_bad = extractvalue { i32, i1 } %nh_ov, 1
  %nwh_bad = or i1 %nw_bad, %nh_bad
  br i1 %nwh_bad, label %fail_alloc_cvt, label %rep_do_init
rep_do_init:
  %fp_r = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 3
  %ep_r = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 4
  %fm_r = load i32, ptr %fp_r, align 4
  %en_r = load i32, ptr %ep_r, align 4
  %rok_r = call i32 @lml_img_init(ptr %tmp, i32 %nw, i32 %nh, i32 %ch, i32 %fm_r, i32 %en_r)
  %rg_r = icmp ne i32 %rok_r, 0
  br i1 %rg_r, label %ry, label %fail_alloc_cvt
ry:
  %r_y = phi i32 [ 0, %rep_do_init ], [ %r_y1, %ryn ]
  %ryd = icmp sge i32 %r_y, %nh
  br i1 %ryd, label %rep_sw, label %rx
rx:
  %r_x = phi i32 [ 0, %ry ], [ %r_x1, %rxn ]
  %rxd = icmp sge i32 %r_x, %nw
  br i1 %rxd, label %ryn, label %rc
rc:
  %r_c = phi i32 [ 0, %rx ], [ %r_c1, %rc ]
  %sx = sdiv i32 %r_x, %rep
  %sy = sdiv i32 %r_y, %rep
  %rv = call float @lml_img_get_channel(ptr %img, i32 %sx, i32 %sy, i32 %r_c, i32 1)
  call void @lml_img_set_channel(ptr %tmp, i32 %r_x, i32 %r_y, i32 %r_c, float %rv)
  %r_c1 = add i32 %r_c, 1
  %rcm = icmp slt i32 %r_c1, %ch
  br i1 %rcm, label %rc, label %rxn
rxn:
  %r_x1 = add i32 %r_x, 1
  br label %rx
ryn:
  %r_y1 = add i32 %r_y, 1
  br label %ry
rep_sw:
  call void @lml_img_free(ptr %img)
  %v_rep = load %struct.PbrtImage, ptr %tmp, align 8
  store %struct.PbrtImage %v_rep, ptr %img, align 8
  %rm_hfr_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %rm_hfr = load i32, ptr %rm_hfr_p, align 4
  %rm_has_fr = icmp ne i32 %rm_hfr, 0
  br i1 %rm_has_fr, label %rep_sc_fr, label %rep_chk_pb
rep_sc_fr:
  %rm_fw_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %rm_fh_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  %rm_fw = load i32, ptr %rm_fw_p, align 4
  %rm_fh = load i32, ptr %rm_fh_p, align 4
  %rfw_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %rm_fw, i32 %rep)
  %rm_fw2 = extractvalue { i32, i1 } %rfw_ov, 0
  %rfw_b = extractvalue { i32, i1 } %rfw_ov, 1
  %rfh_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %rm_fh, i32 %rep)
  %rm_fh2 = extractvalue { i32, i1 } %rfh_ov, 0
  %rfh_b = extractvalue { i32, i1 } %rfh_ov, 1
  %rf_ov = or i1 %rfw_b, %rfh_b
  br i1 %rf_ov, label %rep_clr_fr, label %rep_st_fr
rep_clr_fr:
  store i32 0, ptr %rm_hfr_p, align 4
  br label %rep_chk_pb
rep_st_fr:
  store i32 %rm_fw2, ptr %rm_fw_p, align 4
  store i32 %rm_fh2, ptr %rm_fh_p, align 4
  br label %rep_chk_pb
rep_chk_pb:
  %rm_hpb_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %rm_hpb = load i32, ptr %rm_hpb_p, align 4
  %rm_has_pb = icmp ne i32 %rm_hpb, 0
  br i1 %rm_has_pb, label %rep_sc_pb, label %step_flipy
rep_sc_pb:
  %rm_x0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %rm_y0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %rm_x1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %rm_y1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %rm_x0 = load i32, ptr %rm_x0_p, align 4
  %rm_y0 = load i32, ptr %rm_y0_p, align 4
  %rm_x1 = load i32, ptr %rm_x1_p, align 4
  %rm_y1 = load i32, ptr %rm_y1_p, align 4
  %rx0_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %rm_x0, i32 %rep)
  %rm_x0_2 = extractvalue { i32, i1 } %rx0_ov, 0
  %rx0_b = extractvalue { i32, i1 } %rx0_ov, 1
  %ry0_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %rm_y0, i32 %rep)
  %rm_y0_2 = extractvalue { i32, i1 } %ry0_ov, 0
  %ry0_b = extractvalue { i32, i1 } %ry0_ov, 1
  %rx1_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %rm_x1, i32 %rep)
  %rm_x1_2 = extractvalue { i32, i1 } %rx1_ov, 0
  %rx1_b = extractvalue { i32, i1 } %rx1_ov, 1
  %ry1_ov = call { i32, i1 } @llvm.smul.with.overflow.i32(i32 %rm_y1, i32 %rep)
  %rm_y1_2 = extractvalue { i32, i1 } %ry1_ov, 0
  %ry1_b = extractvalue { i32, i1 } %ry1_ov, 1
  %rp_b0 = or i1 %rx0_b, %ry0_b
  %rp_b1 = or i1 %rx1_b, %ry1_b
  %rp_ov = or i1 %rp_b0, %rp_b1
  br i1 %rp_ov, label %rep_clr_pb, label %rep_st_pb
rep_clr_pb:
  store i32 0, ptr %rm_hpb_p, align 4
  br label %step_flipy
rep_st_pb:
  store i32 %rm_x0_2, ptr %rm_x0_p, align 4
  store i32 %rm_y0_2, ptr %rm_y0_p, align 4
  store i32 %rm_x1_2, ptr %rm_x1_p, align 4
  store i32 %rm_y1_2, ptr %rm_y1_p, align 4
  br label %step_flipy

step_flipy:
  %fy_v = load i32, ptr %flipy, align 4
  %do_fy = icmp ne i32 %fy_v, 0
  br i1 %do_fy, label %ap_fy, label %step_fp16
ap_fy:
  call void @imgtool_image_flip_y_inplace(ptr %img)
  %fm_hfr_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %fm_hpb_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %fm_hfr = load i32, ptr %fm_hfr_p, align 4
  %fm_hpb = load i32, ptr %fm_hpb_p, align 4
  %fm_b0 = icmp ne i32 %fm_hfr, 0
  %fm_b1 = icmp ne i32 %fm_hpb, 0
  %fm_both = and i1 %fm_b0, %fm_b1
  br i1 %fm_both, label %fy_pb, label %step_fp16
fy_pb:
  %fm_fh_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  %fm_y0_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %fm_y1_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %fm_fh = load i32, ptr %fm_fh_p, align 4
  %fm_y0 = load i32, ptr %fm_y0_p, align 4
  %fm_y1 = load i32, ptr %fm_y1_p, align 4
  %fy_ny0 = sub i32 %fm_fh, %fm_y1
  %fy_ny1 = sub i32 %fm_fh, %fm_y0
  store i32 %fy_ny0, ptr %fm_y0_p, align 4
  store i32 %fy_ny1, ptr %fm_y1_p, align 4
  br label %step_fp16

step_fp16:
  %h16_v = load i32, ptr %fp16, align 4
  %do_h16 = icmp ne i32 %h16_v, 0
  br i1 %do_h16, label %ap_h16, label %write_out
ap_h16:
  %hk = call i32 @imgtool_image_convert_format(ptr %img, ptr %tmp, i32 1)
  %hk_ok = icmp ne i32 %hk, 0
  br i1 %hk_ok, label %ap_h16_ok, label %fail_alloc_cvt
ap_h16_ok:
  call void @lml_img_free(ptr %img)
  %v_h16 = load %struct.PbrtImage, ptr %tmp, align 8
  store %struct.PbrtImage %v_h16, ptr %img, align 8
  br label %write_out

write_out:
  store i32 %out_cs, ptr %pcs, align 4
  %p_hrt = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 9
  store i32 0, ptr %p_hrt, align 4
  %p_hspp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 11
  store i32 0, ptr %p_hspp, align 4
  %p_hmse = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 13
  store i32 0, ptr %p_hmse, align 4
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %img, ptr %meta)
  call void @lml_img_free(ptr %img)
  %wgood = icmp ne i32 %wok, 0
  br i1 %wgood, label %ret0, label %wr_fail
wr_fail:
  call void @pbrt_err(ptr @s_err_write_pfx)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1
ret0:
  ret i32 0
fail_alloc_cvt:
  call void @pbrt_err(ptr @s_err_alloc)
  br label %fail_free
fail_ch64_cvt:
  call void @pbrt_err(ptr @s_err_ch64)
  br label %fail_free
fail_free:
  call void @lml_img_free(ptr %img)
  ret i32 1
}

; ============================================================================
; 4. imgtool bloom [options] <filename>
; ============================================================================

define dso_local i32 @imgtool_cmd_bloom(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %in_file = alloca ptr, align 8
  %out_file = alloca ptr, align 8
  %level = alloca float, align 4
  %scale = alloca float, align 4
  %width = alloca i32, align 4
  %iters = alloca i32, align 4
  %img = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %cur = alloca %struct.PbrtImage, align 8
  %nxt = alloca %struct.PbrtImage, align 8
  %acc = alloca %struct.PbrtImage, align 8

  store ptr null, ptr %in_file, align 8
  store ptr null, ptr %out_file, align 8
  store float f0x7F800000, ptr %level, align 4
  store float f0x3E99999A, ptr %scale, align 4 ; 0.3
  store i32 15, ptr %width, align 4
  store i32 5, ptr %iters, align 4
  store i32 2, ptr %idx, align 4
  br label %aloop

aloop:
  %i = load i32, ptr %idx, align 4
  %done_a = icmp sge i32 %i, %argc
  br i1 %done_a, label %chk_req, label %p1
p1:
  %r1 = call i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_outfile, ptr %out_file)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_req, label %p1_ok
p1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %anext, label %p2
p2:
  %r2 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_level, ptr %level)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_req, label %p2_ok
p2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %anext, label %p3
p3:
  %r3 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_width, ptr %width)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_req, label %p3_ok
p3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %anext, label %p4
p4:
  %r4 = call i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_iters, ptr %iters)
  %e4 = icmp slt i32 %r4, 0
  br i1 %e4, label %bad_req, label %p4_ok
p4_ok:
  %h4 = icmp sgt i32 %r4, 0
  br i1 %h4, label %anext, label %p5
p5:
  %r5 = call i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_scale, ptr %scale)
  %e5 = icmp slt i32 %r5, 0
  br i1 %e5, label %bad_req, label %p5_ok
p5_ok:
  %h5 = icmp sgt i32 %r5, 0
  br i1 %h5, label %anext, label %ppos
ppos:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %isf = icmp eq i8 %c0, 45
  %is_emp_b = icmp eq i8 %c0, 0
  %bad_pb = or i1 %isf, %is_emp_b
  br i1 %bad_pb, label %bad_req, label %chk_in
chk_in:
  %cf = load ptr, ptr %in_file, align 8
  %empty = icmp eq ptr %cf, null
  br i1 %empty, label %st_in, label %bad_req
st_in:
  store ptr %arg, ptr %in_file, align 8
  br label %anext
anext:
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %aloop

bad_req:
  call void @pbrt_err(ptr @s_bloom_need)
  ret i32 1

chk_req:
  %inf = load ptr, ptr %in_file, align 8
  %outf = load ptr, ptr %out_file, align 8
  %bw_chk = load i32, ptr %width, align 4
  %it_chk = load i32, ptr %iters, align 4
  %ni = icmp eq ptr %inf, null
  %no = icmp eq ptr %outf, null
  %bad_w = icmp sle i32 %bw_chk, 0
  %bad_it = icmp sle i32 %it_chk, 0
  %m0 = or i1 %ni, %no
  %m1 = or i1 %bad_w, %bad_it
  %miss = or i1 %m0, %m1
  br i1 %miss, label %bad_req, label %read_in

read_in:
  %rok = call i32 @imgtool_read_image_meta(ptr %inf, ptr %img, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %thresh_init, label %rd_fail
rd_fail:
  call void @pbrt_err(ptr @s_err_read_pfx)
  call void @pbrt_err(ptr %inf)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

thresh_init:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %chp, align 4
  %okc = call i32 @lml_img_init(ptr %cur, i32 %w, i32 %h, i32 %ch, i32 2, i32 0)
  %okc_g = icmp ne i32 %okc, 0
  br i1 %okc_g, label %init_acc, label %bl_alloc_fail0
bl_alloc_fail0:
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_err_alloc)
  ret i32 1
init_acc:
  %oka = call i32 @lml_img_init(ptr %acc, i32 %w, i32 %h, i32 %ch, i32 2, i32 0)
  %oka_g = icmp ne i32 %oka, 0
  br i1 %oka_g, label %init_lvl, label %bl_alloc_fail1
bl_alloc_fail1:
  call void @lml_img_free(ptr %cur)
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_err_alloc)
  ret i32 1
init_lvl:
  %lvl = load float, ptr %level, align 4
  br label %ty

ty:
  %y = phi i32 [ 0, %init_lvl ], [ %y1, %tyn ]
  %nsurv = phi i32 [ 0, %init_lvl ], [ %nsurv_x, %tyn ]
  %yd = icmp sge i32 %y, %h
  br i1 %yd, label %chk_surv, label %tx
tx:
  %x = phi i32 [ 0, %ty ], [ %x1, %txn ]
  %ns_x = phi i32 [ %nsurv, %ty ], [ %ns_n, %txn ]
  %xd = icmp sge i32 %x, %w
  br i1 %xd, label %tyn, label %tc
tc:
  %c = phi i32 [ 0, %tx ], [ %c1, %tc ]
  %ov = phi i1 [ false, %tx ], [ %ov1, %tc ]
  %v = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 1)
  %gt = fcmp ogt float %v, %lvl
  %ov1 = or i1 %ov, %gt
  %c1 = add i32 %c, 1
  %cm = icmp slt i32 %c1, %ch
  br i1 %cm, label %tc, label %t_branch
t_branch:
  br i1 %ov1, label %t_copy, label %txn
t_copy:
  %ns_inc = add i32 %ns_x, 1
  br label %t_cp_c
t_cp_c:
  %cc = phi i32 [ 0, %t_copy ], [ %cc1, %t_cp_c ]
  %cv = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %cc, i32 1)
  call void @lml_img_set_channel(ptr %cur, i32 %x, i32 %y, i32 %cc, float %cv)
  %cc1 = add i32 %cc, 1
  %ccm = icmp slt i32 %cc1, %ch
  br i1 %ccm, label %t_cp_c, label %txn
txn:
  %ns_n = phi i32 [ %ns_x, %t_branch ], [ %ns_inc, %t_cp_c ]
  %x1 = add i32 %x, 1
  br label %tx
tyn:
  %nsurv_x = phi i32 [ %ns_x, %tx ]
  %y1 = add i32 %y, 1
  br label %ty

chk_surv:
  %none = icmp eq i32 %nsurv, 0
  br i1 %none, label %no_surv, label %blur_prep
no_surv:
  call void @pbrt_warn(ptr @s_bloom_none)
  call void @lml_img_free(ptr %cur)
  call void @lml_img_free(ptr %acc)
  call void @lml_img_free(ptr %img)
  ret i32 1

blur_prep:
  call void @lml_parallel_init(i32 0)
  call void @pbrt_ensure_io_hooks()
  %bw0 = load i32, ptr %width, align 4
  %even0 = and i32 %bw0, 1
  %is_ev = icmp eq i32 %even0, 0
  %bw1 = add i32 %bw0, 1
  %bw_f = select i1 %is_ev, i32 %bw1, i32 %bw0
  %rad = sdiv i32 %bw_f, 2
  %rad_f = sitofp i32 %rad to float
  %sigma = fmul float %rad_f, 0.5
  %nit = load i32, ptr %iters, align 4
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %ch64 = sext i32 %ch to i64
  %wh = mul i64 %w64, %h64
  %nvals = mul i64 %wh, %ch64
  %apix_p = getelementptr %struct.PbrtImage, ptr %acc, i64 0, i32 6
  %apix = load ptr, ptr %apix_p, align 8
  br label %iloop

iloop:
  %it = phi i32 [ 0, %blur_prep ], [ %it1, %inext ]
  %idone = icmp sge i32 %it, %nit
  br i1 %idone, label %combine, label %do_blur
do_blur:
  %gk = call i32 @imgtool_gaussian_filter(ptr %cur, ptr %nxt, i32 %rad, float %sigma)
  %gk_ok = icmp ne i32 %gk, 0
  br i1 %gk_ok, label %blur_add_prep, label %bl_alloc_fail2
bl_alloc_fail2:
  call void @lml_img_free(ptr %cur)
  call void @lml_img_free(ptr %acc)
  call void @lml_img_free(ptr %img)
  call void @pbrt_err(ptr @s_err_alloc)
  ret i32 1
blur_add_prep:
  %npix_p = getelementptr %struct.PbrtImage, ptr %nxt, i64 0, i32 6
  %npix = load ptr, ptr %npix_p, align 8
  br label %add_loop
add_loop:
  %ai = phi i64 [ 0, %blur_add_prep ], [ %ai1, %add_loop ]
  %pa = getelementptr float, ptr %apix, i64 %ai
  %pn = getelementptr float, ptr %npix, i64 %ai
  %va = load float, ptr %pa, align 4
  %vn = load float, ptr %pn, align 4
  %vs = fadd float %va, %vn
  store float %vs, ptr %pa, align 4
  %ai1 = add i64 %ai, 1
  %amore = icmp slt i64 %ai1, %nvals
  br i1 %amore, label %add_loop, label %inext
inext:
  call void @lml_img_free(ptr %cur)
  %nv_im = load %struct.PbrtImage, ptr %nxt, align 8
  store %struct.PbrtImage %nv_im, ptr %cur, align 8
  %it1 = add i32 %it, 1
  br label %iloop

combine:
  %sc_b = load float, ptr %scale, align 4
  %nit_f = sitofp i32 %nit to float
  %fac = fdiv float %sc_b, %nit_f
  br label %cy
cy:
  %by = phi i32 [ 0, %combine ], [ %by1, %cyn ]
  %byd = icmp sge i32 %by, %h
  br i1 %byd, label %write_bloom, label %cx
cx:
  %bx = phi i32 [ 0, %cy ], [ %bx1, %cxn ]
  %bxd = icmp sge i32 %bx, %w
  br i1 %bxd, label %cyn, label %cc_l
cc_l:
  %bc = phi i32 [ 0, %cx ], [ %bc1, %cc_l ]
  %orig = call float @lml_img_get_channel(ptr %img, i32 %bx, i32 %by, i32 %bc, i32 1)
  %bsum = call float @lml_img_get_channel(ptr %acc, i32 %bx, i32 %by, i32 %bc, i32 1)
  %outv = call float @llvm.fmuladd.f32(float %fac, float %bsum, float %orig)
  call void @lml_img_set_channel(ptr %img, i32 %bx, i32 %by, i32 %bc, float %outv)
  %bc1 = add i32 %bc, 1
  %bcm = icmp slt i32 %bc1, %ch
  br i1 %bcm, label %cc_l, label %cxn
cxn:
  %bx1 = add i32 %bx, 1
  br label %cx
cyn:
  %by1 = add i32 %by, 1
  br label %cy

write_bloom:
  %wok = call i32 @imgtool_write_image_exr_meta(ptr %outf, ptr %img, ptr %meta)
  call void @lml_img_free(ptr %cur)
  call void @lml_img_free(ptr %acc)
  call void @lml_img_free(ptr %img)
  %wg = icmp ne i32 %wok, 0
  br i1 %wg, label %bl_ok, label %bl_wr_fail
bl_wr_fail:
  call void @pbrt_err(ptr @s_err_write_pfx)
  call void @pbrt_err(ptr %outf)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1
bl_ok:
  ret i32 0
}

; ============================================================================
; 5. imgtool cat [options] <filenames...>
; ============================================================================

; In-place heapsort of (key_f32[], idx_i64[]) of length N
define internal void @sift_down(ptr %keys, ptr %idxs, i64 %start, i64 %end) nounwind {
entry:
  br label %loop
loop:
  %root = phi i64 [ %start, %entry ], [ %swap_idx, %do_swap ]
  %r2 = shl i64 %root, 1
  %child = add i64 %r2, 1
  %inb = icmp slt i64 %child, %end
  br i1 %inb, label %chk_l, label %done
chk_l:
  %pr = getelementptr float, ptr %keys, i64 %root
  %pl = getelementptr float, ptr %keys, i64 %child
  %kr = load float, ptr %pr, align 4
  %kl = load float, ptr %pl, align 4
  %l_gt = fcmp ogt float %kl, %kr
  %sw0 = select i1 %l_gt, i64 %child, i64 %root
  %kv0 = select i1 %l_gt, float %kl, float %kr
  %right = add i64 %child, 1
  %has_r = icmp slt i64 %right, %end
  br i1 %has_r, label %chk_r, label %chk_sw
chk_r:
  %prt = getelementptr float, ptr %keys, i64 %right
  %krt = load float, ptr %prt, align 4
  %r_gt = fcmp ogt float %krt, %kv0
  %sw1 = select i1 %r_gt, i64 %right, i64 %sw0
  br label %chk_sw
chk_sw:
  %swap_idx = phi i64 [ %sw0, %chk_l ], [ %sw1, %chk_r ]
  %same = icmp eq i64 %swap_idx, %root
  br i1 %same, label %done, label %do_swap
do_swap:
  %pk_s = getelementptr float, ptr %keys, i64 %swap_idx
  %ks = load float, ptr %pk_s, align 4
  store float %ks, ptr %pr, align 4
  store float %kr, ptr %pk_s, align 4
  %pi_r = getelementptr i64, ptr %idxs, i64 %root
  %pi_s = getelementptr i64, ptr %idxs, i64 %swap_idx
  %ir = load i64, ptr %pi_r, align 8
  %is = load i64, ptr %pi_s, align 8
  store i64 %is, ptr %pi_r, align 8
  store i64 %ir, ptr %pi_s, align 8
  br label %loop
done:
  ret void
}

define internal void @heapsort_f32_i64(ptr %keys, ptr %idxs, i64 %n) nounwind {
entry:
  %gt1 = icmp sgt i64 %n, 1
  br i1 %gt1, label %build_prep, label %done
build_prep:
  %s0 = lshr i64 %n, 1
  br label %build
build:
  %bi = phi i64 [ %s0, %build_prep ], [ %bi1, %build ]
  %bi1 = sub i64 %bi, 1
  call void @sift_down(ptr %keys, ptr %idxs, i64 %bi1, i64 %n)
  %bmore = icmp sgt i64 %bi1, 0
  br i1 %bmore, label %build, label %extract
extract:
  %end = phi i64 [ %n, %build ], [ %end1, %extract ]
  %end1 = sub i64 %end, 1
  %p0 = getelementptr float, ptr %keys, i64 0
  %pe = getelementptr float, ptr %keys, i64 %end1
  %k0 = load float, ptr %p0, align 4
  %ke = load float, ptr %pe, align 4
  store float %ke, ptr %p0, align 4
  store float %k0, ptr %pe, align 4
  %i0p = getelementptr i64, ptr %idxs, i64 0
  %iep = getelementptr i64, ptr %idxs, i64 %end1
  %i0 = load i64, ptr %i0p, align 8
  %ie = load i64, ptr %iep, align 8
  store i64 %ie, ptr %i0p, align 8
  store i64 %i0, ptr %iep, align 8
  call void @sift_down(ptr %keys, ptr %idxs, i64 0, i64 %end1)
  %emore = icmp sgt i64 %end1, 1
  br i1 %emore, label %extract, label %done
done:
  ret void
}

define dso_local i32 @imgtool_cmd_cat(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %sort = alloca i32, align 4
  %csv = alloca i32, align 4
  %list = alloca i32, align 4
  %img = alloca %struct.PbrtImage, align 8
  %meta = alloca %struct.ImgMeta, align 8
  %buf = alloca %struct.LmlByteBuf, align 8

  %has_args = icmp sgt i32 %argc, 2
  br i1 %has_args, label %init, label %no_args
no_args:
  call void @pbrt_err(ptr @s_cat_need)
  ret i32 1

init:
  store i32 0, ptr %sort, align 4
  store i32 0, ptr %csv, align 4
  store i32 0, ptr %list, align 4
  store i32 2, ptr %idx, align 4
  call void @lml_buf_init(ptr %buf)
  br label %loop

loop:
  %nfiles = phi i32 [ 0, %init ], [ %nfiles_n, %next ]
  %i = load i32, ptr %idx, align 4
  %done = icmp sge i32 %i, %argc
  br i1 %done, label %fin, label %chk_f1
chk_f1:
  %r1 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_sort, ptr %sort)
  %e1 = icmp slt i32 %r1, 0
  br i1 %e1, label %bad_flag, label %chk_f1_ok
chk_f1_ok:
  %h1 = icmp sgt i32 %r1, 0
  br i1 %h1, label %next, label %chk_f2
chk_f2:
  %r2 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_csv, ptr %csv)
  %e2 = icmp slt i32 %r2, 0
  br i1 %e2, label %bad_flag, label %chk_f2_ok
chk_f2_ok:
  %h2 = icmp sgt i32 %r2, 0
  br i1 %h2, label %next, label %chk_f3
chk_f3:
  %r3 = call i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx, ptr @s_f_list, ptr %list)
  %e3 = icmp slt i32 %r3, 0
  br i1 %e3, label %bad_flag, label %chk_f3_ok
chk_f3_ok:
  %h3 = icmp sgt i32 %r3, 0
  br i1 %h3, label %next, label %do_file
bad_flag:
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)
  call void @pbrt_err(ptr @s_cat_bad_arg)
  ret i32 1

do_file:
  %sv = load i32, ptr %sort, align 4
  %cv = load i32, ptr %csv, align 4
  %lv = load i32, ptr %list, align 4
  %cl = or i32 %cv, %lv
  %sv_b = icmp ne i32 %sv, 0
  %cl_b = icmp ne i32 %cl, 0
  %conflict = and i1 %sv_b, %cl_b
  br i1 %conflict, label %on_conflict, label %rd_f
on_conflict:
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)
  call void @pbrt_err(ptr @s_cat_conflict)
  ret i32 1

rd_f:
  %i64 = sext i32 %i to i64
  %fp = getelementptr ptr, ptr %argv, i64 %i64
  %fn = load ptr, ptr %fp, align 8
  %fc0 = load i8, ptr %fn, align 1
  %is_unk_fl = icmp eq i8 %fc0, 45
  %is_emp_fn = icmp eq i8 %fc0, 0
  %bad_fn = or i1 %is_unk_fl, %is_emp_fn
  br i1 %bad_fn, label %rd_fail, label %rd_go
rd_go:
  %rok = call i32 @imgtool_read_image_meta(ptr %fn, ptr %img, ptr %meta)
  %rg = icmp ne i32 %rok, 0
  br i1 %rg, label %emit_f, label %rd_fail
rd_fail:
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)
  call void @pbrt_err(ptr @s_err_read_pfx)
  call void @pbrt_err(ptr %fn)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

emit_f:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %chp, align 4
  %hpb_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %ox_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %oy_p = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %hpb_v = load i32, ptr %hpb_p, align 4
  %has_pb = icmp ne i32 %hpb_v, 0
  %ox_r = load i32, ptr %ox_p, align 4
  %oy_r = load i32, ptr %oy_p, align 4
  %ox = select i1 %has_pb, i32 %ox_r, i32 0
  %oy = select i1 %has_pb, i32 %oy_r, i32 0
  %lp_buf = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  br i1 %sv_b, label %do_sort, label %chk_list

do_sort:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %np_ov = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %w64, i64 %h64)
  %npix = extractvalue { i64, i1 } %np_ov, 0
  %np_bad = extractvalue { i64, i1 } %np_ov, 1
  %kb_ov = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %npix, i64 4)
  %kbytes = extractvalue { i64, i1 } %kb_ov, 0
  %kb_bad = extractvalue { i64, i1 } %kb_ov, 1
  %ib_ov = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %npix, i64 8)
  %ibytes = extractvalue { i64, i1 } %ib_ov, 0
  %ib_bad = extractvalue { i64, i1 } %ib_ov, 1
  %sb0 = or i1 %np_bad, %kb_bad
  %sb = or i1 %sb0, %ib_bad
  br i1 %sb, label %cat_oom0, label %sort_alloc
cat_oom0:
  call void @lml_img_free(ptr %img)
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)
  call void @pbrt_err(ptr @s_err_alloc)
  ret i32 1
sort_alloc:
  %keys = call ptr @lml_alloc_zero(i64 %kbytes)
  %idxs = call ptr @lml_alloc_zero(i64 %ibytes)
  %k_null = icmp eq ptr %keys, null
  %i_null = icmp eq ptr %idxs, null
  %si_oom = or i1 %k_null, %i_null
  br i1 %si_oom, label %cat_oom1, label %sort_prep
cat_oom1:
  call void @lml_free(ptr %keys)
  call void @lml_free(ptr %idxs)
  br label %cat_oom0
sort_prep:
  %chf = sitofp i32 %ch to float
  %ox64 = sext i32 %ox to i64
  %oy64 = sext i32 %oy to i64
  br label %fill_s
fill_s:
  %fi = phi i64 [ 0, %sort_prep ], [ %fi1, %fill_sn ]
  %fd = icmp sge i64 %fi, %npix
  br i1 %fd, label %run_sort, label %fill_c
fill_c:
  %fc = phi i32 [ 0, %fill_s ], [ %fc1, %fill_c ]
  %fs = phi float [ 0.0, %fill_s ], [ %fs1, %fill_c ]
  %fy64 = sdiv i64 %fi, %w64
  %fx64 = srem i64 %fi, %w64
  %fx = trunc i64 %fx64 to i32
  %fy = trunc i64 %fy64 to i32
  %fv = call float @lml_img_get_channel(ptr %img, i32 %fx, i32 %fy, i32 %fc, i32 1)
  %fs1 = fadd float %fs, %fv
  %fc1 = add i32 %fc, 1
  %fcm = icmp slt i32 %fc1, %ch
  br i1 %fcm, label %fill_c, label %fill_sn
fill_sn:
  %favg = fdiv float %fs1, %chf
  %kp = getelementptr float, ptr %keys, i64 %fi
  %ip = getelementptr i64, ptr %idxs, i64 %fi
  store float %favg, ptr %kp, align 4
  store i64 %fi, ptr %ip, align 8
  %fi1 = add i64 %fi, 1
  br label %fill_s

run_sort:
  call void @heapsort_f32_i64(ptr %keys, ptr %idxs, i64 %npix)
  br label %emit_s
emit_s:
  %si = phi i64 [ 0, %run_sort ], [ %si1, %si_inc ]
  %sd = icmp sge i64 %si, %npix
  br i1 %sd, label %free_sort, label %emit_s_row
emit_s_row:
  %sip = getelementptr i64, ptr %idxs, i64 %si
  %sidx = load i64, ptr %sip, align 8
  %sy64_r = sdiv i64 %sidx, %w64
  %sx64_r = srem i64 %sidx, %w64
  %sx = trunc i64 %sx64_r to i32
  %sy = trunc i64 %sy64_r to i32
  %sx64 = add i64 %sx64_r, %ox64
  %sy64 = add i64 %sy64_r, %oy64
  %p_lp = call i32 @lml_buf_push_u8(ptr %buf, i8 40)
  call void @lml_fmt_i64(ptr %buf, i64 %sx64)
  %p_cm = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_comma_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %sy64)
  %p_cl = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cat_colon)
  br label %emit_sc
emit_sc:
  %sc = phi i32 [ 0, %emit_s_row ], [ %sc1, %emit_sc ]
  %sv_val = call float @lml_img_get_channel(ptr %img, i32 %sx, i32 %sy, i32 %sc, i32 1)
  %svd = fpext float %sv_val to double
  call void @imgtool_fmt_f64_general(ptr %buf, double %svd, i32 8)
  %sc1 = add i32 %sc, 1
  %slast = icmp sge i32 %sc1, %ch
  %sep = select i1 %slast, i8 10, i8 44
  %psep = call i32 @lml_buf_push_u8(ptr %buf, i8 %sep)
  br i1 %slast, label %emit_sn, label %emit_sc
emit_sn:
  %bl = load i32, ptr %lp_buf, align 4
  %big = icmp sge i32 %bl, 65536
  br i1 %big, label %fl_s, label %si_inc
fl_s:
  call void @flush_stdout_buf(ptr %buf)
  br label %si_inc
si_inc:
  %si1 = add i64 %si, 1
  br label %emit_s
free_sort:
  call void @lml_free(ptr %keys)
  call void @lml_free(ptr %idxs)
  br label %free_f

chk_list:
  %is_list = icmp ne i32 %lv, 0
  br i1 %is_list, label %chk_list1, label %plain_y
chk_list1:
  %is_ch1 = icmp eq i32 %ch, 1
  br i1 %is_ch1, label %list_y, label %list_bad_ch
list_bad_ch:
  call void @lml_img_free(ptr %img)
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)
  call void @pbrt_err(ptr @s_diff_mismatch)
  call void @pbrt_err(ptr @s_nl)
  ret i32 1

list_y:
  %ly = phi i32 [ 0, %chk_list1 ], [ %ly1, %ly_inc ]
  %lyd = icmp sge i32 %ly, %h
  br i1 %lyd, label %free_f, label %list_x
list_x:
  %lx = phi i32 [ 0, %list_y ], [ %lx1, %list_x ]
  %lv_val = call float @lml_img_get_channel(ptr %img, i32 %lx, i32 %ly, i32 0, i32 1)
  %lvd = fpext float %lv_val to double
  call void @lml_fmt_f64(ptr %buf, double %lvd, i32 6)
  %lsp = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  %lx1 = add i32 %lx, 1
  %lxm = icmp slt i32 %lx1, %w
  br i1 %lxm, label %list_x, label %list_yn
list_yn:
  %lnl = call i32 @lml_buf_push_u8(ptr %buf, i8 10)
  %bl2 = load i32, ptr %lp_buf, align 4
  %big2 = icmp sge i32 %bl2, 65536
  br i1 %big2, label %fl_l, label %ly_inc
fl_l:
  call void @flush_stdout_buf(ptr %buf)
  br label %ly_inc
ly_inc:
  %ly1 = add i32 %ly, 1
  br label %list_y

plain_y:
  %py = phi i32 [ 0, %chk_list ], [ %py1, %plain_yn ]
  %pyd = icmp sge i32 %py, %h
  br i1 %pyd, label %free_f, label %plain_x
plain_x:
  %px = phi i32 [ 0, %plain_y ], [ %px1, %px_inc ]
  %pxd = icmp sge i32 %px, %w
  br i1 %pxd, label %plain_yn, label %plain_pfx
plain_pfx:
  %is_csv = icmp ne i32 %cv, 0
  br i1 %is_csv, label %plain_c, label %emit_xy
emit_xy:
  %px_o = add i32 %px, %ox
  %py_o = add i32 %py, %oy
  %px64 = sext i32 %px_o to i64
  %py64 = sext i32 %py_o to i64
  %q0 = call i32 @lml_buf_push_u8(ptr %buf, i8 40)
  call void @lml_fmt_i64(ptr %buf, i64 %px64)
  %q1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_comma_sp)
  call void @lml_fmt_i64(ptr %buf, i64 %py64)
  %q2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_cat_colon)
  br label %plain_c
plain_c:
  %pc = phi i32 [ 0, %plain_pfx ], [ 0, %emit_xy ], [ %pc1, %plain_c ]
  %pv = call float @lml_img_get_channel(ptr %img, i32 %px, i32 %py, i32 %pc, i32 1)
  %pvd = fpext float %pv to double
  call void @imgtool_fmt_f64_general(ptr %buf, double %pvd, i32 8)
  %pc1 = add i32 %pc, 1
  %plast = icmp sge i32 %pc1, %ch
  %psep2 = select i1 %plast, i8 10, i8 44
  %pp2 = call i32 @lml_buf_push_u8(ptr %buf, i8 %psep2)
  br i1 %plast, label %plain_xn, label %plain_c
plain_xn:
  %bl3 = load i32, ptr %lp_buf, align 4
  %big3 = icmp sge i32 %bl3, 65536
  br i1 %big3, label %fl_p, label %px_inc
fl_p:
  call void @flush_stdout_buf(ptr %buf)
  br label %px_inc
px_inc:
  %px1 = add i32 %px, 1
  br label %plain_x
plain_yn:
  %py1 = add i32 %py, 1
  br label %plain_y

free_f:
  call void @lml_img_free(ptr %img)
  %nf_inc = add i32 %nfiles, 1
  br label %next

next:
  %nfiles_n = phi i32 [ %nfiles, %chk_f1_ok ], [ %nfiles, %chk_f2_ok ], [ %nfiles, %chk_f3_ok ], [ %nf_inc, %free_f ]
  %inow = load i32, ptr %idx, align 4
  %inxt = add i32 %inow, 1
  store i32 %inxt, ptr %idx, align 4
  br label %loop

fin:
  call void @flush_stdout_buf(ptr %buf)
  call void @lml_buf_free(ptr %buf)
  %has_files = icmp sgt i32 %nfiles, 0
  br i1 %has_files, label %fin_ok, label %fin_no_files
fin_no_files:
  call void @pbrt_err(ptr @s_cat_need)
  ret i32 1
fin_ok:
  ret i32 0
}
