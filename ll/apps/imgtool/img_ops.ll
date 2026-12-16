; apps/imgtool/img_ops.ll -- Image processing operations, EXR metadata peek &
; chromaticities writer, Bradford WhiteBalance, directory prefix matching via lml/fs,
; and forwarding shims to lml-ext/imgproc, lml/core, and lml/cli.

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
  i32,                ; 0: cs_id (0=unspec, 1=sRGB, 2=DCI-P3, 3=Rec2020, 4=ACES, 5=custom)
  i32,                ; 1: has_full_res
  i32, i32,           ; 2: full_w, 3: full_h
  i32,                ; 4: has_pixel_bounds
  i32, i32, i32, i32, ; 5: xmin, 6: ymin, 7: xmax_excl, 8: ymax_excl
  i32, float,         ; 9: has_render_time, 10: render_time
  i32, i32,           ; 11: has_spp, 12: spp
  i32, float,         ; 13: has_mse, 14: mse
  [8 x float]         ; 15: custom_chroma
}
%struct.MatchDirCtx = type { ptr, i64, i32, i32, ptr, ptr, i32, i32 }

declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_str_len(ptr)
declare ptr @lml_strdup(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_eq_icase(ptr, ptr)
declare i32 @lml_str_cmp(ptr, ptr)
declare i32 @lml_str_starts_with(ptr, ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)

declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_read(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare i32 @lml_fs_list_dir(ptr, ptr, ptr)
declare void @lml_fmt_g(ptr, double, i32)

declare i32 @lml_cli_match_flag(ptr, ptr, ptr)
declare i32 @lml_cli_arg_str(i32, ptr, ptr, ptr, ptr)
declare i32 @lml_cli_arg_i32(i32, ptr, ptr, ptr, ptr)
declare i32 @lml_cli_arg_f32(i32, ptr, ptr, ptr, ptr)
declare i32 @lml_cli_arg_bool(i32, ptr, ptr, ptr, ptr)
declare i32 @lml_cli_parse_csv_ints(ptr, ptr, i32)
declare i32 @lml_cli_parse_csv_f32s(ptr, ptr, i32)

declare float @llvm.fabs.f32(float)
declare double @llvm.fabs.f64(double)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @lml_floorf(float)
declare float @lml_lerpf(float, float, float)

declare void @pbrt_mat3_identity(ptr)
declare void @pbrt_mat3_mul(ptr, ptr, ptr)
declare i32 @pbrt_mat3_invert(ptr, ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @lml_img_clone(ptr, ptr)
declare i32 @lml_img_convert_format(ptr, i32, i32, ptr)
declare i32 @lml_img_crop(ptr, i32, i32, i32, i32, ptr)
declare i32 @lml_img_select_channels(ptr, ptr, i32, ptr)
declare void @lml_img_flipy(ptr)
declare i32 @lml_img_gaussian_filter(ptr, i32, float, ptr)
declare float @lml_img_average(ptr, ptr)
declare i32 @lml_img_diff_metric(ptr, ptr, i32, ptr, ptr)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare i32 @pbrt_exr_encode(ptr, ptr, ptr)
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)

declare ptr @pbrt_colorspace_srgb()
declare ptr @pbrt_colorspace_get_named(ptr)
declare void @pbrt_err(ptr)

; ============================================================================
; Constants
; ============================================================================

@s_a_chroma = private unnamed_addr constant [15 x i8] c"chromaticities\00", align 1
@s_a_comp = private unnamed_addr constant [12 x i8] c"compression\00", align 1
@s_a_dw = private unnamed_addr constant [11 x i8] c"dataWindow\00", align 1
@s_a_dispw = private unnamed_addr constant [14 x i8] c"displayWindow\00", align 1
@s_a_rt = private unnamed_addr constant [18 x i8] c"renderTimeSeconds\00", align 1
@s_a_spp = private unnamed_addr constant [16 x i8] c"samplesPerPixel\00", align 1
@s_a_mse = private unnamed_addr constant [4 x i8] c"MSE\00", align 1
@s_ext_exr = private unnamed_addr constant [5 x i8] c".exr\00", align 1
@s_cs_n1 = private unnamed_addr constant [5 x i8] c"srgb\00", align 1
@s_cs_n2 = private unnamed_addr constant [7 x i8] c"dci-p3\00", align 1
@s_cs_n3 = private unnamed_addr constant [8 x i8] c"rec2020\00", align 1
@s_cs_n4 = private unnamed_addr constant [11 x i8] c"aces2065-1\00", align 1
@s_dot = private unnamed_addr constant [2 x i8] c".\00", align 1
@s_warn_cs0 = private unnamed_addr constant [10 x i8] c"Warning: \00", align 1
@s_warn_cs1 = private unnamed_addr constant [65 x i8] c": converting pixel colors to sRGB to match output image format.\0A\00", align 1

; Bradford matrices matching pbrt-v4 color.h
@g_lms_from_xyz = private constant [9 x float] [
  float 0x3FECA4A8C0000000, float 0x3FD10CB2A0000000, float 0xBFC4A8C160000000,
  float 0xBFE801A360000000, float 0x3FFB6A7F00000000, float 0x3FA2CA57A0000000,
  float 0x3FA3EAB360000000, float 0xBFB1893740000000, float 0x3FF0793DE0000000
], align 4

@g_xyz_from_lms = private constant [9 x float] [
  float 0x3FEF957260000000, float 0xBFC2D2AA60000000, float 0x3FC479AAE0000000,
  float 0x3FDBAAE2A0000000, float 0x3FE09667C0000000, float 0x3FA93CB240000000,
  float 0xBF81777960000000, float 0x3FA4807D60000000, float 0x3FEEFDD880000000
], align 4

; ============================================================================
; EXR / PNG Header Metadata Peek & Chromaticities Writer
; ============================================================================

define dso_local i1 @imgtool_chroma_close(float %a, float %b) nounwind memory(none) {
entry:
  %eq = fcmp oeq float %a, %b
  br i1 %eq, label %yes, label %rel
yes:
  ret i1 true
rel:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ab = call float @llvm.fabs.f32(float %b)
  %b_z = fcmp oeq float %ab, 0.0
  br i1 %b_z, label %abs_cmp, label %rel_cmp
abs_cmp:
  %ok_abs = fcmp olt float %ad, 0x3F50624DE0000000 ; 1e-3
  ret i1 %ok_abs
rel_cmp:
  %q = fdiv float %ad, %ab
  %ok = fcmp olt float %q, 0x3F50624DE0000000 ; 1e-3
  ret i1 %ok
}

define internal i32 @match_colorspace_chroma(ptr %c8) nounwind memory(read) {
entry:
  %p0 = getelementptr float, ptr %c8, i64 0
  %p1 = getelementptr float, ptr %c8, i64 1
  %p2 = getelementptr float, ptr %c8, i64 2
  %p3 = getelementptr float, ptr %c8, i64 3
  %p4 = getelementptr float, ptr %c8, i64 4
  %p5 = getelementptr float, ptr %c8, i64 5
  %p6 = getelementptr float, ptr %c8, i64 6
  %p7 = getelementptr float, ptr %c8, i64 7
  %rx = load float, ptr %p0, align 1
  %ry = load float, ptr %p1, align 1
  %gx = load float, ptr %p2, align 1
  %gy = load float, ptr %p3, align 1
  %bx = load float, ptr %p4, align 1
  %by = load float, ptr %p5, align 1
  %wx = load float, ptr %p6, align 1
  %wy = load float, ptr %p7, align 1
  br label %loop

loop:
  %id = phi i32 [ 1, %entry ], [ %id1, %next ]
  %is1 = icmp eq i32 %id, 1
  %is2 = icmp eq i32 %id, 2
  %is3 = icmp eq i32 %id, 3
  %nm0 = select i1 %is3, ptr @s_cs_n3, ptr @s_cs_n4
  %nm1 = select i1 %is2, ptr @s_cs_n2, ptr %nm0
  %nm = select i1 %is1, ptr @s_cs_n1, ptr %nm1
  %cs = call ptr @pbrt_colorspace_get_named(ptr %nm)
  %prx = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 0, i32 0
  %pry = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 0, i32 1
  %pgx = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 1, i32 0
  %pgy = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 1, i32 1
  %pbx = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 2, i32 0
  %pby = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 2, i32 1
  %pwx = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 3, i32 0
  %pwy = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 3, i32 1
  %crx = load float, ptr %prx, align 4
  %cry = load float, ptr %pry, align 4
  %cgx = load float, ptr %pgx, align 4
  %cgy = load float, ptr %pgy, align 4
  %cbx = load float, ptr %pbx, align 4
  %cby = load float, ptr %pby, align 4
  %cwx = load float, ptr %pwx, align 4
  %cwy = load float, ptr %pwy, align 4
  %k0 = call i1 @imgtool_chroma_close(float %rx, float %crx)
  %k1 = call i1 @imgtool_chroma_close(float %ry, float %cry)
  %k2 = call i1 @imgtool_chroma_close(float %gx, float %cgx)
  %k3 = call i1 @imgtool_chroma_close(float %gy, float %cgy)
  %k4 = call i1 @imgtool_chroma_close(float %bx, float %cbx)
  %k5 = call i1 @imgtool_chroma_close(float %by, float %cby)
  %k6 = call i1 @imgtool_chroma_close(float %wx, float %cwx)
  %k7 = call i1 @imgtool_chroma_close(float %wy, float %cwy)
  %a01 = and i1 %k0, %k1
  %a23 = and i1 %k2, %k3
  %a45 = and i1 %k4, %k5
  %a67 = and i1 %k6, %k7
  %b0 = and i1 %a01, %a23
  %b1 = and i1 %a45, %a67
  %hit = and i1 %b0, %b1
  br i1 %hit, label %found, label %next
found:
  ret i32 %id
next:
  %id1 = add i32 %id, 1
  %more = icmp sle i32 %id1, 4
  br i1 %more, label %loop, label %custom
custom:
  ret i32 5
}

define dso_local void @imgtool_peek_metadata(ptr %path, ptr %meta) nounwind {
entry:
  call void @llvm.memset.p0.i8.i64(ptr %meta, i8 0, i64 92, i1 false)
  %fd = call i64 @lml_fs_open(ptr %path, i32 0, i32 0)
  %bad = icmp slt i64 %fd, 0
  br i1 %bad, label %done, label %alloc_init

alloc_init:
  %hdr0 = call ptr @lml_alloc_zero(i64 8193)
  %null0 = icmp eq ptr %hdr0, null
  br i1 %null0, label %close_fail, label %rd_first

close_fail:
  %_lml_cl_1 = call i32 @lml_fs_close(i64 %fd)
  br label %done

rd_first:
  %n0 = call i64 @lml_fs_read(i64 %fd, ptr %hdr0, i64 8192)
  %ge8 = icmp sge i64 %n0, 8
  br i1 %ge8, label %chk_magic, label %close_free0

close_free0:
  %_lml_cl_2 = call i32 @lml_fs_close(i64 %fd)
  call void @lml_free(ptr %hdr0)
  br label %done

chk_magic:
  %nul_p0 = getelementptr i8, ptr %hdr0, i64 %n0
  store i8 0, ptr %nul_p0, align 1
  %b0 = load i8, ptr %hdr0, align 1
  %p1 = getelementptr i8, ptr %hdr0, i64 1
  %p2 = getelementptr i8, ptr %hdr0, i64 2
  %p3 = getelementptr i8, ptr %hdr0, i64 3
  %b1 = load i8, ptr %p1, align 1
  %b2 = load i8, ptr %p2, align 1
  %b3 = load i8, ptr %p3, align 1

  ; PNG or QOI -> color space = sRGB (1)
  %png0 = icmp eq i8 %b0, -119
  %png1 = icmp eq i8 %b1, 80
  %png2 = icmp eq i8 %b2, 78
  %png3 = icmp eq i8 %b3, 71
  %pa = and i1 %png0, %png1
  %pb = and i1 %png2, %png3
  %is_png = and i1 %pa, %pb

  %q0 = icmp eq i8 %b0, 113
  %q1 = icmp eq i8 %b1, 111
  %q2 = icmp eq i8 %b2, 105
  %q3 = icmp eq i8 %b3, 102
  %qa = and i1 %q0, %q1
  %qb = and i1 %q2, %q3
  %is_qoi = and i1 %qa, %qb
  %is_srgb_fmt = or i1 %is_png, %is_qoi
  br i1 %is_srgb_fmt, label %set_srgb, label %chk_exr

set_srgb:
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  store i32 1, ptr %pcs, align 4
  br label %close_free0

chk_exr:
  %magic = load i32, ptr %hdr0, align 1
  %is_exr = icmp eq i32 %magic, 20000630
  br i1 %is_exr, label %exr_loop, label %close_free0

; Dynamically grows header buffer when EXR header exceeds initial 8KB (up to 16MB cap).
exr_loop:
  %hdr = phi ptr [ %hdr0, %chk_exr ], [ %hdr, %exr_next ], [ %hdr_g, %grow_ok ]
  %n = phi i64 [ %n0, %chk_exr ], [ %n, %exr_next ], [ %n_g, %grow_ok ]
  %cap = phi i64 [ 8192, %chk_exr ], [ %cap, %exr_next ], [ %cap_g, %grow_ok ]
  %pos = phi i64 [ 8, %chk_exr ], [ %next_pos, %exr_next ], [ %pos, %grow_ok ]
  %eof = phi i1 [ false, %chk_exr ], [ %eof, %exr_next ], [ %eof_g, %grow_ok ]
  %inb = icmp slt i64 %pos, %n
  br i1 %inb, label %chk_term, label %need_more

chk_term:
  %np = getelementptr i8, ptr %hdr, i64 %pos
  %c0 = load i8, ptr %np, align 1
  %is0 = icmp eq i8 %c0, 0
  br i1 %is0, label %finish_exr, label %rd_attr

rd_attr:
  %nlen32 = call i32 @lml_str_len(ptr %np)
  %nlen = zext i32 %nlen32 to i64
  %t0 = add i64 %pos, %nlen
  %t_off = add i64 %t0, 1
  %t_ok = icmp slt i64 %t_off, %n
  br i1 %t_ok, label %rd_type, label %need_more

rd_type:
  %tp = getelementptr i8, ptr %hdr, i64 %t_off
  %tlen32 = call i32 @lml_str_len(ptr %tp)
  %tlen = zext i32 %tlen32 to i64
  %s0 = add i64 %t_off, %tlen
  %s_off = add i64 %s0, 1
  %v_off = add i64 %s_off, 4
  %fit_s = icmp sle i64 %v_off, %n
  br i1 %fit_s, label %rd_sz, label %need_more

rd_sz:
  %szp = getelementptr i8, ptr %hdr, i64 %s_off
  %asz32 = load i32, ptr %szp, align 1
  %neg_sz = icmp slt i32 %asz32, 0
  br i1 %neg_sz, label %finish_exr, label %chk_fit_v

chk_fit_v:
  %asz = zext i32 %asz32 to i64
  %next_pos = add i64 %v_off, %asz
  %fit_v = icmp sle i64 %next_pos, %n
  br i1 %fit_v, label %dispatch, label %need_more

need_more:
  %cant_grow0 = icmp sge i64 %cap, 16777216 ; 16 MiB cap
  %cant_grow = or i1 %eof, %cant_grow0
  br i1 %cant_grow, label %finish_exr, label %do_grow

do_grow:
  %cap_g = shl i64 %cap, 1
  %alloc_g = add i64 %cap_g, 1
  %hdr_g = call ptr @lml_realloc(ptr %hdr, i64 %alloc_g)
  %bad_g = icmp eq ptr %hdr_g, null
  br i1 %bad_g, label %finish_exr_fail, label %rd_more

finish_exr_fail:
  %_lml_cl_3 = call i32 @lml_fs_close(i64 %fd)
  call void @lml_free(ptr %hdr)
  br label %done

rd_more:
  %rem_g = sub i64 %cap_g, %n
  %dst_g = getelementptr i8, ptr %hdr_g, i64 %n
  %got_g = call i64 @lml_fs_read(i64 %fd, ptr %dst_g, i64 %rem_g)
  %eof_g = icmp sle i64 %got_g, 0
  %got_pos = select i1 %eof_g, i64 0, i64 %got_g
  %n_g = add i64 %n, %got_pos
  %nul_pg = getelementptr i8, ptr %hdr_g, i64 %n_g
  store i8 0, ptr %nul_pg, align 1
  br label %grow_ok

grow_ok:
  br label %exr_loop

dispatch:
  %vp = getelementptr i8, ptr %hdr, i64 %v_off
  ; chromaticities (32B)
  %is_ch = call i32 @lml_str_eq(ptr %np, ptr @s_a_chroma)
  %b_ch = icmp ne i32 %is_ch, 0
  %sz32 = icmp eq i32 %asz32, 32
  %do_ch = and i1 %b_ch, %sz32
  br i1 %do_ch, label %on_chroma, label %chk_dw

on_chroma:
  %cid = call i32 @match_colorspace_chroma(ptr %vp)
  %m_cs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  store i32 %cid, ptr %m_cs, align 4
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %m_cc, ptr %vp, i64 32, i1 false)
  br label %exr_next

chk_dw:
  %is_dw = call i32 @lml_str_eq(ptr %np, ptr @s_a_dw)
  %b_dw = icmp ne i32 %is_dw, 0
  %sz16a = icmp eq i32 %asz32, 16
  %do_dw = and i1 %b_dw, %sz16a
  br i1 %do_dw, label %on_dw, label %chk_dispw

on_dw:
  %dx0p = getelementptr i32, ptr %vp, i64 0
  %dy0p = getelementptr i32, ptr %vp, i64 1
  %dx1p = getelementptr i32, ptr %vp, i64 2
  %dy1p = getelementptr i32, ptr %vp, i64 3
  %dx0 = load i32, ptr %dx0p, align 1
  %dy0 = load i32, ptr %dy0p, align 1
  %dx1 = load i32, ptr %dx1p, align 1
  %dy1 = load i32, ptr %dy1p, align 1
  %dx0_64 = sext i32 %dx0 to i64
  %dy0_64 = sext i32 %dy0 to i64
  %dx1_64 = sext i32 %dx1 to i64
  %dy1_64 = sext i32 %dy1 to i64
  %dx1_e64 = add i64 %dx1_64, 1
  %dy1_e64 = add i64 %dy1_64, 1
  %dw_ox = icmp sle i64 %dx0_64, %dx1_64
  %dw_oy = icmp sle i64 %dy0_64, %dy1_64
  %dw_rx = icmp sle i64 %dx1_e64, 2147483647
  %dw_ry = icmp sle i64 %dy1_e64, 2147483647
  %dw_o0 = and i1 %dw_ox, %dw_oy
  %dw_r0 = and i1 %dw_rx, %dw_ry
  %dw_ok = and i1 %dw_o0, %dw_r0
  br i1 %dw_ok, label %st_dw, label %exr_next

st_dw:
  %dx1_e = trunc i64 %dx1_e64 to i32
  %dy1_e = trunc i64 %dy1_e64 to i32
  %m_hpb = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %m_x0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %m_y0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %m_x1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %m_y1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  store i32 1, ptr %m_hpb, align 4
  store i32 %dx0, ptr %m_x0, align 4
  store i32 %dy0, ptr %m_y0, align 4
  store i32 %dx1_e, ptr %m_x1, align 4
  store i32 %dy1_e, ptr %m_y1, align 4
  br label %exr_next

chk_dispw:
  %is_dpw = call i32 @lml_str_eq(ptr %np, ptr @s_a_dispw)
  %b_dpw = icmp ne i32 %is_dpw, 0
  %sz16b = icmp eq i32 %asz32, 16
  %do_dpw = and i1 %b_dpw, %sz16b
  br i1 %do_dpw, label %on_dispw, label %chk_rt

on_dispw:
  %wx0p = getelementptr i32, ptr %vp, i64 0
  %wy0p = getelementptr i32, ptr %vp, i64 1
  %wx1p = getelementptr i32, ptr %vp, i64 2
  %wy1p = getelementptr i32, ptr %vp, i64 3
  %wx0 = load i32, ptr %wx0p, align 1
  %wy0 = load i32, ptr %wy0p, align 1
  %wx1 = load i32, ptr %wx1p, align 1
  %wy1 = load i32, ptr %wy1p, align 1
  %wx0_64 = sext i32 %wx0 to i64
  %wy0_64 = sext i32 %wy0 to i64
  %wx1_64 = sext i32 %wx1 to i64
  %wy1_64 = sext i32 %wy1 to i64
  %fw0_64 = sub i64 %wx1_64, %wx0_64
  %fw64 = add i64 %fw0_64, 1
  %fh0_64 = sub i64 %wy1_64, %wy0_64
  %fh64 = add i64 %fh0_64, 1
  %fw_lo = icmp sge i64 %fw64, 1
  %fw_hi = icmp sle i64 %fw64, 2147483647
  %fh_lo = icmp sge i64 %fh64, 1
  %fh_hi = icmp sle i64 %fh64, 2147483647
  %f_ok0 = and i1 %fw_lo, %fw_hi
  %f_ok1 = and i1 %fh_lo, %fh_hi
  %f_ok = and i1 %f_ok0, %f_ok1
  br i1 %f_ok, label %st_dispw, label %exr_next

st_dispw:
  %fw = trunc i64 %fw64 to i32
  %fh = trunc i64 %fh64 to i32
  %m_hfr = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %m_fw = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %m_fh = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  store i32 1, ptr %m_hfr, align 4
  store i32 %fw, ptr %m_fw, align 4
  store i32 %fh, ptr %m_fh, align 4
  br label %exr_next

chk_rt:
  %is_rt = call i32 @lml_str_eq(ptr %np, ptr @s_a_rt)
  %b_rt = icmp ne i32 %is_rt, 0
  %sz4a = icmp eq i32 %asz32, 4
  %do_rt = and i1 %b_rt, %sz4a
  br i1 %do_rt, label %on_rt, label %chk_spp

on_rt:
  %rtv = load float, ptr %vp, align 1
  %m_hrt = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 9
  %m_rt = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 10
  store i32 1, ptr %m_hrt, align 4
  store float %rtv, ptr %m_rt, align 4
  br label %exr_next

chk_spp:
  %is_spp = call i32 @lml_str_eq(ptr %np, ptr @s_a_spp)
  %b_spp = icmp ne i32 %is_spp, 0
  %sz4b = icmp eq i32 %asz32, 4
  %do_spp = and i1 %b_spp, %sz4b
  br i1 %do_spp, label %on_spp, label %chk_mse

on_spp:
  %sppv = load i32, ptr %vp, align 1
  %m_hspp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 11
  %m_spp = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 12
  store i32 1, ptr %m_hspp, align 4
  store i32 %sppv, ptr %m_spp, align 4
  br label %exr_next

chk_mse:
  %is_mse = call i32 @lml_str_eq(ptr %np, ptr @s_a_mse)
  %b_mse = icmp ne i32 %is_mse, 0
  %sz4c = icmp eq i32 %asz32, 4
  %do_mse = and i1 %b_mse, %sz4c
  br i1 %do_mse, label %on_mse, label %exr_next

on_mse:
  %msev = load float, ptr %vp, align 1
  %m_hmse = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 13
  %m_mse = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 14
  store i32 1, ptr %m_hmse, align 4
  store float %msev, ptr %m_mse, align 4
  br label %exr_next

exr_next:
  br label %exr_loop

finish_exr:
  %_lml_cl_4 = call i32 @lml_fs_close(i64 %fd)
  call void @lml_free(ptr %hdr)
  br label %done

done:
  ret void
}

; Normalize colorspace id for pbrt-v4 compatibility comparison (0/5 -> 1 sRGB).
define dso_local i32 @imgtool_cs_compat(i32 %cs1, i32 %cs2) nounwind memory(none) {
entry:
  %z1 = icmp eq i32 %cs1, 0
  %u1 = icmp eq i32 %cs1, 5
  %f1 = or i1 %z1, %u1
  %n1 = select i1 %f1, i32 1, i32 %cs1
  %z2 = icmp eq i32 %cs2, 0
  %u2 = icmp eq i32 %cs2, 5
  %f2 = or i1 %z2, %u2
  %n2 = select i1 %f2, i32 1, i32 %cs2
  %eq = icmp eq i32 %n1, %n2
  %res = zext i1 %eq to i32
  ret i32 %res
}

define dso_local i32 @imgtool_read_image_meta(ptr %path, ptr %out_img, ptr %out_meta) nounwind {
entry:
  %ok = call i32 @pbrt_image_read(ptr %path, ptr %out_img)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %peek, label %fail
peek:
  %has_m = icmp ne ptr %out_meta, null
  br i1 %has_m, label %do_peek, label %ret1
do_peek:
  call void @imgtool_peek_metadata(ptr %path, ptr %out_meta)
  br label %ret1
ret1:
  ret i32 1
fail:
  ret i32 0
}

; Write image with optional EXR metadata (chromaticities, dataWindow, displayWindow).
; Dynamically detects compression block height from the encoded EXR header.
define dso_local i32 @imgtool_write_image_exr_meta(ptr %path, ptr %img, ptr %meta) nounwind {
entry:
  %out_buf = alloca ptr, align 8
  %out_len = alloca i64, align 8
  %ch_val = alloca [8 x float], align 4
  %sz_i32 = alloca i32, align 4
  %tmp_im = alloca %struct.PbrtImage, align 8
  %cmat = alloca %struct.SquareMatrix3, align 4
  %tmp_cs = alloca %struct.RGBColorSpace, align 8

  %has_m = icmp ne ptr %meta, null
  br i1 %has_m, label %chk_meta, label %plain

chk_meta:
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %phfr = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %phpb = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 4
  %cs_id = load i32, ptr %pcs, align 4
  %hfr = load i32, ptr %phfr, align 4
  %hpb = load i32, ptr %phpb, align 4
  %want_cs0 = icmp sge i32 %cs_id, 1
  %want_cs1 = icmp sle i32 %cs_id, 5
  %want_cs = and i1 %want_cs0, %want_cs1
  %want_fr = icmp ne i32 %hfr, 0
  %want_pb = icmp ne i32 %hpb, 0
  %want_w = or i1 %want_fr, %want_pb
  %want_any = or i1 %want_cs, %want_w
  br i1 %want_any, label %chk_ext, label %plain

chk_ext:
  %plen32 = call i32 @lml_str_len(ptr %path)
  %plen = zext i32 %plen32 to i64
  %ge4 = icmp sge i64 %plen, 4
  br i1 %ge4, label %cmp_ext, label %non_exr
cmp_ext:
  %eoff = sub i64 %plen, 4
  %ext = getelementptr i8, ptr %path, i64 %eoff
  %is_exr = call i32 @lml_str_eq_icase(ptr %ext, ptr @s_ext_exr)
  %b_exr = icmp ne i32 %is_exr, 0
  br i1 %b_exr, label %encode_exr, label %non_exr

non_exr:
  ; Match pbrt-v4 Image::Write: convert non-sRGB RGB images (incl. custom cs_id==5) to sRGB for non-EXR formats.
  %c_ge2 = icmp sge i32 %cs_id, 2
  %c_le5 = icmp sle i32 %cs_id, 5
  %need_cs_c = and i1 %c_ge2, %c_le5
  %img_chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %img_ch = load i32, ptr %img_chp, align 4
  %has_rgb = icmp sge i32 %img_ch, 3
  %do_srgb = and i1 %need_cs_c, %has_rgb
  br i1 %do_srgb, label %conv_srgb, label %plain

conv_srgb:
  call void @pbrt_err(ptr @s_warn_cs0)
  call void @pbrt_err(ptr %path)
  call void @pbrt_err(ptr @s_warn_cs1)
  %cl_ok = call i32 @imgtool_image_convert_format(ptr %img, ptr %tmp_im, i32 2)
  %cl_g = icmp ne i32 %cl_ok, 0
  br i1 %cl_g, label %conv_srgb_mat, label %fail

conv_srgb_mat:
  %src_cs = call ptr @imgtool_meta_to_colorspace(ptr %meta, ptr %tmp_cs)
  %dst_cs = call ptr @pbrt_colorspace_srgb()
  call void @imgtool_convert_cs_mat(ptr %src_cs, ptr %dst_cs, ptr %cmat)
  %twp = getelementptr %struct.PbrtImage, ptr %tmp_im, i64 0, i32 0
  %thp = getelementptr %struct.PbrtImage, ptr %tmp_im, i64 0, i32 1
  %tw = load i32, ptr %twp, align 4
  %th = load i32, ptr %thp, align 4
  %tw_pos = icmp sgt i32 %tw, 0
  br i1 %tw_pos, label %cs_yl, label %cs_wr

cs_yl:
  %cy = phi i32 [ 0, %conv_srgb_mat ], [ %cy1, %cs_yn ]
  %cyd = icmp sge i32 %cy, %th
  br i1 %cyd, label %cs_wr, label %cs_xl
cs_xl:
  %cx = phi i32 [ 0, %cs_yl ], [ %cx1, %cs_xl ]
  %vr = call float @lml_img_get_channel(ptr %tmp_im, i32 %cx, i32 %cy, i32 0, i32 1)
  %vg = call float @lml_img_get_channel(ptr %tmp_im, i32 %cx, i32 %cy, i32 1, i32 1)
  %vb = call float @lml_img_get_channel(ptr %tmp_im, i32 %cx, i32 %cy, i32 2, i32 1)
  %vin = call %struct.Vec3f @pbrt_vec3_make(float %vr, float %vg, float %vb)
  %vout = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %cmat, %struct.Vec3f %vin)
  %or_v = extractvalue %struct.Vec3f %vout, 0
  %og_v = extractvalue %struct.Vec3f %vout, 1
  %ob_v = extractvalue %struct.Vec3f %vout, 2
  call void @lml_img_set_channel(ptr %tmp_im, i32 %cx, i32 %cy, i32 0, float %or_v)
  call void @lml_img_set_channel(ptr %tmp_im, i32 %cx, i32 %cy, i32 1, float %og_v)
  call void @lml_img_set_channel(ptr %tmp_im, i32 %cx, i32 %cy, i32 2, float %ob_v)
  %cx1 = add i32 %cx, 1
  %cxm = icmp slt i32 %cx1, %tw
  br i1 %cxm, label %cs_xl, label %cs_yn
cs_yn:
  %cy1 = add i32 %cy, 1
  br label %cs_yl
cs_wr:
  %r_cs = call i32 @pbrt_image_write(ptr %path, ptr %tmp_im)
  call void @lml_img_free(ptr %tmp_im)
  ret i32 %r_cs

plain:
  %r0 = call i32 @pbrt_image_write(ptr %path, ptr %img)
  ret i32 %r0

encode_exr:
  store ptr null, ptr %out_buf, align 8
  store i64 0, ptr %out_len, align 8
  %eok = call i32 @pbrt_exr_encode(ptr %img, ptr %out_buf, ptr %out_len)
  %egood = icmp ne i32 %eok, 0
  br i1 %egood, label %scan_hdr, label %fail

scan_hdr:
  %buf = load ptr, ptr %out_buf, align 8
  %len = load i64, ptr %out_len, align 8
  br label %find_end

find_end:
  %pos = phi i64 [ 8, %scan_hdr ], [ %np, %skip_next ]
  %comp = phi i32 [ 3, %scan_hdr ], [ %comp_n, %skip_next ]
  %dw_off = phi i64 [ -1, %scan_hdr ], [ %dw_off_n, %skip_next ]
  %dpw_off = phi i64 [ -1, %scan_hdr ], [ %dpw_off_n, %skip_next ]
  %inb = icmp slt i64 %pos, %len
  br i1 %inb, label %chk0, label %write_raw
chk0:
  %p_cur = getelementptr i8, ptr %buf, i64 %pos
  %b_cur = load i8, ptr %p_cur, align 1
  %is_end = icmp eq i8 %b_cur, 0
  br i1 %is_end, label %do_patch, label %skip_a
skip_a:
  %nl32 = call i32 @lml_str_len(ptr %p_cur)
  %nl = zext i32 %nl32 to i64
  %to0 = add i64 %pos, %nl
  %to = add i64 %to0, 1
  %to_ok = icmp slt i64 %to, %len
  br i1 %to_ok, label %skip_t, label %write_raw
skip_t:
  %tp = getelementptr i8, ptr %buf, i64 %to
  %tl32 = call i32 @lml_str_len(ptr %tp)
  %tl = zext i32 %tl32 to i64
  %so0 = add i64 %to, %tl
  %so = add i64 %so0, 1
  %vo = add i64 %so, 4
  %vo_ok = icmp sle i64 %vo, %len
  br i1 %vo_ok, label %skip_v, label %write_raw
skip_v:
  %sp = getelementptr i8, ptr %buf, i64 %so
  %asz32 = load i32, ptr %sp, align 1
  %neg_a = icmp slt i32 %asz32, 0
  br i1 %neg_a, label %write_raw, label %skip_chk
skip_chk:
  %asz = zext i32 %asz32 to i64
  %np = add i64 %vo, %asz
  %np_ok = icmp sle i64 %np, %len
  br i1 %np_ok, label %rec_attr, label %write_raw

rec_attr:
  %ic0 = call i32 @lml_str_eq(ptr %p_cur, ptr @s_a_comp)
  %bic = icmp ne i32 %ic0, 0
  %csz1 = icmp eq i32 %asz32, 1
  %is_cp = and i1 %bic, %csz1
  br i1 %is_cp, label %rec_comp, label %rec_dw

rec_comp:
  %vp = getelementptr i8, ptr %buf, i64 %vo
  %cbyte = load i8, ptr %vp, align 1
  %cval = zext i8 %cbyte to i32
  br label %rec_dw

rec_dw:
  %comp_n = phi i32 [ %comp, %rec_attr ], [ %cval, %rec_comp ]
  %idw0 = call i32 @lml_str_eq(ptr %p_cur, ptr @s_a_dw)
  %bidw = icmp ne i32 %idw0, 0
  %dsz16 = icmp eq i32 %asz32, 16
  %is_dw = and i1 %bidw, %dsz16
  %dw_off_n = select i1 %is_dw, i64 %vo, i64 %dw_off

  %idpw0 = call i32 @lml_str_eq(ptr %p_cur, ptr @s_a_dispw)
  %bidpw = icmp ne i32 %idpw0, 0
  %is_dpw = and i1 %bidpw, %dsz16
  %dpw_off_n = select i1 %is_dpw, i64 %vo, i64 %dpw_off
  br label %skip_next
skip_next:
  br label %find_end

do_patch:
  ; Compute lines_per_chunk from compression attribute: 0/1/2->1, 3/4/6/7->16, 8/9->32
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %h = load i32, ptr %hp, align 4
  %c_le2 = icmp sle i32 %comp, 2
  %c_ge8 = icmp sge i32 %comp, 8
  %lpc0 = select i1 %c_ge8, i32 32, i32 16
  %lpc = select i1 %c_le2, i32 1, i32 %lpc0
  %lpcm1 = sub i32 %lpc, 1
  %hlpc = add i32 %h, %lpcm1
  %n_chunks = sdiv i32 %hlpc, %lpc

  ; Patch displayWindow in-place if requested
  %do_dpw = and i1 %want_fr, true
  %has_dpw_o = icmp sge i64 %dpw_off, 0
  %patch_dpw = and i1 %do_dpw, %has_dpw_o
  br i1 %patch_dpw, label %wr_dpw, label %chk_patch_dw
wr_dpw:
  %pfw = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %pfh = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  %fw = load i32, ptr %pfw, align 4
  %fh = load i32, ptr %pfh, align 4
  %fwm1 = sub i32 %fw, 1
  %fhm1 = sub i32 %fh, 1
  %dpwp = getelementptr i8, ptr %buf, i64 %dpw_off
  %dpw0 = getelementptr i32, ptr %dpwp, i64 0
  %dpw1 = getelementptr i32, ptr %dpwp, i64 1
  %dpw2 = getelementptr i32, ptr %dpwp, i64 2
  %dpw3 = getelementptr i32, ptr %dpwp, i64 3
  store i32 0, ptr %dpw0, align 1
  store i32 0, ptr %dpw1, align 1
  store i32 %fwm1, ptr %dpw2, align 1
  store i32 %fhm1, ptr %dpw3, align 1
  br label %chk_patch_dw

chk_patch_dw:
  %has_dw_o = icmp sge i64 %dw_off, 0
  %patch_dw = and i1 %want_pb, %has_dw_o
  br i1 %patch_dw, label %wr_dw, label %chk_chroma
wr_dw:
  %px0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %py0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 6
  %px1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 7
  %py1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 8
  %bx0 = load i32, ptr %px0, align 4
  %by0 = load i32, ptr %py0, align 4
  %bx1 = load i32, ptr %px1, align 4
  %by1 = load i32, ptr %py1, align 4
  %bx1m = sub i32 %bx1, 1
  %by1m = sub i32 %by1, 1
  %dwp = getelementptr i8, ptr %buf, i64 %dw_off
  %dw0 = getelementptr i32, ptr %dwp, i64 0
  %dw1 = getelementptr i32, ptr %dwp, i64 1
  %dw2 = getelementptr i32, ptr %dwp, i64 2
  %dw3 = getelementptr i32, ptr %dwp, i64 3
  store i32 %bx0, ptr %dw0, align 1
  store i32 %by0, ptr %dw1, align 1
  store i32 %bx1m, ptr %dw2, align 1
  store i32 %by1m, ptr %dw3, align 1
  ; Shift each scanline chunk's leading i32 y_coord by +by0
  %nz_y0 = icmp ne i32 %by0, 0
  %has_ck_y = icmp sgt i32 %n_chunks, 0
  %do_sy = and i1 %nz_y0, %has_ck_y
  br i1 %do_sy, label %shift_y_prep, label %chk_chroma
shift_y_prep:
  %otbl_raw_off = add i64 %pos, 1
  %otbl_raw_p = getelementptr i8, ptr %buf, i64 %otbl_raw_off
  br label %shift_y_loop
shift_y_loop:
  %yi = phi i32 [ 0, %shift_y_prep ], [ %yi1, %shift_y_next ]
  %yi64 = sext i32 %yi to i64
  %ybyte0 = shl i64 %yi64, 3
  %ybyte1 = add i64 %otbl_raw_off, %ybyte0
  %ybyte_end = add i64 %ybyte1, 8
  %yt_ok = icmp sle i64 %ybyte_end, %len
  br i1 %yt_ok, label %shift_y_ld, label %chk_chroma
shift_y_ld:
  %yep = getelementptr i64, ptr %otbl_raw_p, i64 %yi64
  %coff = load i64, ptr %yep, align 1
  %c_ge0 = icmp sge i64 %coff, 0
  %c_end = add i64 %coff, 4
  %c_le = icmp sle i64 %c_end, %len
  %c_ok = and i1 %c_ge0, %c_le
  br i1 %c_ok, label %shift_y_st, label %shift_y_next
shift_y_st:
  %cyp = getelementptr i8, ptr %buf, i64 %coff
  %old_y = load i32, ptr %cyp, align 1
  %new_y = add i32 %old_y, %by0
  store i32 %new_y, ptr %cyp, align 1
  br label %shift_y_next
shift_y_next:
  %yi1 = add i32 %yi, 1
  %ymore = icmp slt i32 %yi1, %n_chunks
  br i1 %ymore, label %shift_y_loop, label %chk_chroma

chk_chroma:
  br i1 %want_cs, label %inject_chroma, label %write_raw

inject_chroma:
  %is5 = icmp eq i32 %cs_id, 5
  br i1 %is5, label %from_custom, label %from_std
from_custom:
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %ch_val, ptr %m_cc, i64 32, i1 false)
  br label %build_patched
from_std:
  %is1 = icmp eq i32 %cs_id, 1
  %is2 = icmp eq i32 %cs_id, 2
  %is3 = icmp eq i32 %cs_id, 3
  %nm0 = select i1 %is3, ptr @s_cs_n3, ptr @s_cs_n4
  %nm1 = select i1 %is2, ptr @s_cs_n2, ptr %nm0
  %nm = select i1 %is1, ptr @s_cs_n1, ptr %nm1
  %cs = call ptr @pbrt_colorspace_get_named(ptr %nm)
  call void @llvm.memcpy.p0.p0.i64(ptr %ch_val, ptr %cs, i64 32, i1 false)
  br label %build_patched

build_patched:
  store i32 32, ptr %sz_i32, align 4
  %len_ovf = icmp ugt i64 %len, 9223372036854775741
  br i1 %len_ovf, label %fail_buf, label %alloc_patched
alloc_patched:
  %new_len = add i64 %len, 66
  %nbuf = call ptr @lml_alloc_zero(i64 %new_len)
  %nb_null = icmp eq ptr %nbuf, null
  br i1 %nb_null, label %fail_buf, label %fill_patched
fail_buf:
  call void @lml_free(ptr %buf)
  ret i32 0
fill_patched:
  call void @llvm.memcpy.p0.p0.i64(ptr %nbuf, ptr %buf, i64 %pos, i1 false)
  %q0 = getelementptr i8, ptr %nbuf, i64 %pos
  call void @llvm.memcpy.p0.p0.i64(ptr %q0, ptr @s_a_chroma, i64 15, i1 false)
  %o1 = add i64 %pos, 15
  %q1 = getelementptr i8, ptr %nbuf, i64 %o1
  call void @llvm.memcpy.p0.p0.i64(ptr %q1, ptr @s_a_chroma, i64 15, i1 false)
  %o2 = add i64 %o1, 15
  %q2 = getelementptr i8, ptr %nbuf, i64 %o2
  call void @llvm.memcpy.p0.p0.i64(ptr %q2, ptr %sz_i32, i64 4, i1 false)
  %o3 = add i64 %o2, 4
  %q3 = getelementptr i8, ptr %nbuf, i64 %o3
  call void @llvm.memcpy.p0.p0.i64(ptr %q3, ptr %ch_val, i64 32, i1 false)
  %o4 = add i64 %o3, 32
  %tail_len = sub i64 %len, %pos
  %src_tail = getelementptr i8, ptr %buf, i64 %pos
  %dst_tail = getelementptr i8, ptr %nbuf, i64 %o4
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_tail, ptr %src_tail, i64 %tail_len, i1 false)

  %otbl_off = add i64 %o4, 1
  %otbl_p = getelementptr i8, ptr %nbuf, i64 %otbl_off
  %has_ck0 = icmp sgt i32 %n_chunks, 0
  %nck64 = sext i32 %n_chunks to i64
  %otbl_bytes = shl i64 %nck64, 3
  %otbl_end = add i64 %otbl_off, %otbl_bytes
  %otbl_fit = icmp sle i64 %otbl_end, %new_len
  %has_ck = and i1 %has_ck0, %otbl_fit
  br i1 %has_ck, label %shift_loop, label %flush_patched

shift_loop:
  %si = phi i32 [ 0, %fill_patched ], [ %si1, %shift_loop ]
  %si64 = sext i32 %si to i64
  %ep = getelementptr i64, ptr %otbl_p, i64 %si64
  %ov = load i64, ptr %ep, align 1
  %nv = add i64 %ov, 66
  store i64 %nv, ptr %ep, align 1
  %si1 = add i32 %si, 1
  %smore = icmp slt i32 %si1, %n_chunks
  br i1 %smore, label %shift_loop, label %flush_patched

flush_patched:
  call void @lml_free(ptr %buf)
  %wok = call i32 @pbrt_write_entire_file(ptr %path, ptr %nbuf, i64 %new_len)
  call void @lml_free(ptr %nbuf)
  ret i32 %wok

write_raw:
  %wok2 = call i32 @pbrt_write_entire_file(ptr %path, ptr %buf, i64 %len)
  call void @lml_free(ptr %buf)
  ret i32 %wok2

fail:
  ret i32 0
}

; Backwards-compatible wrapper for colorspace-only EXR writes.
define dso_local i32 @imgtool_write_image_cs(ptr %path, ptr %img, i32 %cs_id) nounwind {
entry:
  %m = alloca %struct.ImgMeta, align 8
  call void @llvm.memset.p0.i8.i64(ptr %m, i8 0, i64 92, i1 false)
  %pcs = getelementptr %struct.ImgMeta, ptr %m, i64 0, i32 0
  store i32 %cs_id, ptr %pcs, align 4
  %r = call i32 @imgtool_write_image_exr_meta(ptr %path, ptr %img, ptr %m)
  ret i32 %r
}

; ============================================================================
; Image Clone, Format Conversion, Crop, Channel Select, FlipY (via lml-ext/imgproc)
; ============================================================================

define dso_local i32 @imgtool_image_clone(ptr %src, ptr %dst) nounwind {
entry:
  %r = call i32 @lml_img_clone(ptr %src, ptr %dst)
  ret i32 %r
}

define dso_local i32 @imgtool_image_convert_format(ptr %src, ptr %dst, i32 %new_fmt) nounwind {
entry:
  %is_u8 = icmp eq i32 %new_fmt, 0
  %enc = select i1 %is_u8, i32 1, i32 0
  %r = call i32 @lml_img_convert_format(ptr %src, i32 %new_fmt, i32 %enc, ptr %dst)
  ret i32 %r
}

define dso_local i32 @imgtool_image_crop(ptr %src, ptr %dst, i32 %x0, i32 %y0, i32 %x1, i32 %y1) nounwind {
entry:
  %r = call i32 @lml_img_crop(ptr %src, i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr %dst)
  ret i32 %r
}

define dso_local i32 @imgtool_image_select_channels(ptr %src, ptr %dst, ptr %ch_idx, i32 %n_sel) nounwind {
entry:
  %r = call i32 @lml_img_select_channels(ptr %src, ptr %ch_idx, i32 %n_sel, ptr %dst)
  ret i32 %r
}

define dso_local void @imgtool_image_flipy(ptr %img) nounwind {
entry:
  call void @lml_img_flipy(ptr %img)
  ret void
}

; Bilinear lookup with WrapMode2D(Repeat in X, Clamp in Y) for makeequiarea
define dso_local float @imgtool_bilerp_repeat_clamp(ptr %img, float %u, float %v, i32 %c) nounwind {
entry:
  %p0 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %p1 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %p0, align 4
  %h = load i32, ptr %p1, align 4
  %wm1 = sub i32 %w, 1
  %hm1 = sub i32 %h, 1
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %x0 = call float @llvm.fmuladd.f32(float %u, float %wf, float -0.5)
  %y0 = call float @llvm.fmuladd.f32(float %v, float %hf, float -0.5)
  %xf = call float @lml_floorf(float %x0)
  %yf = call float @lml_floorf(float %y0)
  %xi = fptosi float %xf to i32
  %yi = fptosi float %yf to i32
  %xi1 = add i32 %xi, 1
  %yi1 = add i32 %yi, 1
  %dx = fsub float %x0, %xf
  %dy = fsub float %y0, %yf

  ; Repeat X
  %rx0a = srem i32 %xi, %w
  %rx0n = icmp slt i32 %rx0a, 0
  %rx0b = add i32 %rx0a, %w
  %rx0 = select i1 %rx0n, i32 %rx0b, i32 %rx0a

  %rx1a = srem i32 %xi1, %w
  %rx1n = icmp slt i32 %rx1a, 0
  %rx1b = add i32 %rx1a, %w
  %rx1 = select i1 %rx1n, i32 %rx1b, i32 %rx1a

  ; Clamp Y
  %y0l = icmp slt i32 %yi, 0
  %y0a = select i1 %y0l, i32 0, i32 %yi
  %y0h = icmp sgt i32 %y0a, %hm1
  %ry0 = select i1 %y0h, i32 %hm1, i32 %y0a

  %y1l = icmp slt i32 %yi1, 0
  %y1a = select i1 %y1l, i32 0, i32 %yi1
  %y1h = icmp sgt i32 %y1a, %hm1
  %ry1 = select i1 %y1h, i32 %hm1, i32 %y1a

  %v00 = call float @lml_img_get_channel(ptr %img, i32 %rx0, i32 %ry0, i32 %c, i32 1)
  %v10 = call float @lml_img_get_channel(ptr %img, i32 %rx1, i32 %ry0, i32 %c, i32 1)
  %v01 = call float @lml_img_get_channel(ptr %img, i32 %rx0, i32 %ry1, i32 %c, i32 1)
  %v11 = call float @lml_img_get_channel(ptr %img, i32 %rx1, i32 %ry1, i32 %c, i32 1)
  %b0 = call float @lml_lerpf(float %dx, float %v00, float %v10)
  %b1 = call float @lml_lerpf(float %dx, float %v01, float %v11)
  %res = call float @lml_lerpf(float %dy, float %b0, float %b1)
  ret float %res
}

; ============================================================================
; Parallel Separable Gaussian Filter & Image Average (via lml-ext/imgproc)
; ============================================================================

define dso_local i32 @imgtool_gaussian_filter(ptr %src, ptr %dst, i32 %rad, float %sigma) nounwind {
entry:
  %r = call i32 @lml_img_gaussian_filter(ptr %src, i32 %rad, float %sigma, ptr %dst)
  ret i32 %r
}

define dso_local float @imgtool_image_average(ptr %img, ptr %out_ch_avg) nounwind {
entry:
  %r = call float @lml_img_average(ptr %img, ptr %out_ch_avg)
  ret float %r
}

; metric: 0=MAE, 1=MSE, 2=MRSE. Returns overall mean error; writes max channel error to *out_max.
define dso_local float @imgtool_image_diff_metric(ptr %img, ptr %ref, i32 %metric, ptr %out_err_img, ptr %out_max) nounwind {
entry:
  %sums = alloca [64 x double], align 8
  %val_tmp = alloca float, align 4
  %want_eimg = icmp ne ptr %out_err_img, null
  %no_max = icmp eq ptr %out_max, null
  %p0 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %p1 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %p2 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %p0, align 4
  %h = load i32, ptr %p1, align 4
  %ch = load i32, ptr %p2, align 4
  %bw0 = icmp sle i32 %w, 0
  %bh0 = icmp sle i32 %h, 0
  %bc0 = icmp sle i32 %ch, 0
  %bwh = or i1 %bw0, %bh0
  %bemp = or i1 %bwh, %bc0
  br i1 %bemp, label %ret_empty, label %chk_fast

chk_fast:
  br i1 %no_max, label %fast_lml, label %prep_max

fast_lml:
  %fok = call i32 @lml_img_diff_metric(ptr %img, ptr %ref, i32 %metric, ptr %out_err_img, ptr %val_tmp)
  %fgood = icmp ne i32 %fok, 0
  br i1 %fgood, label %fast_ok, label %ret_nan_fail
fast_ok:
  %fv = load float, ptr %val_tmp, align 4
  ret float %fv

prep_max:
  call void @llvm.memset.p0.i8.i64(ptr %sums, i8 0, i64 512, i1 false)
  br label %chk_ch64

ret_empty:
  br i1 %want_eimg, label %z_ei_emp, label %z_mx_emp
z_ei_emp:
  call void @llvm.memset.p0.i8.i64(ptr %out_err_img, i8 0, i64 40, i1 false)
  br label %z_mx_emp
z_mx_emp:
  %has_me = icmp ne ptr %out_max, null
  br i1 %has_me, label %st_me, label %ret_0_emp
st_me:
  store float 0.0, ptr %out_max, align 4
  br label %ret_0_emp
ret_0_emp:
  ret float 0.0

chk_ch64:
  %ch_hi = icmp sgt i32 %ch, 64
  br i1 %ch_hi, label %fail_metric, label %chk_ei

chk_ei:
  br i1 %want_eimg, label %init_ei, label %yloop
init_ei:
  %eok = call i32 @lml_img_init(ptr %out_err_img, i32 %w, i32 %h, i32 %ch, i32 2, i32 0)
  %egood = icmp ne i32 %eok, 0
  br i1 %egood, label %yloop, label %fail_metric

fail_metric:
  br i1 %want_eimg, label %z_ei_fail, label %st_mx_fail
z_ei_fail:
  call void @llvm.memset.p0.i8.i64(ptr %out_err_img, i8 0, i64 40, i1 false)
  br label %st_mx_fail
st_mx_fail:
  %has_mf = icmp ne ptr %out_max, null
  br i1 %has_mf, label %do_mx_fail, label %ret_nan_fail
do_mx_fail:
  store float 0x7FF8000000000000, ptr %out_max, align 4
  br label %ret_nan_fail
ret_nan_fail:
  ret float 0x7FF8000000000000

yloop:
  %y = phi i32 [ 0, %chk_ei ], [ 0, %init_ei ], [ %y1, %ynext ]
  %ydone = icmp sge i32 %y, %h
  br i1 %ydone, label %fin, label %xloop
xloop:
  %x = phi i32 [ 0, %yloop ], [ %x1, %xnext ]
  %xdone = icmp sge i32 %x, %w
  br i1 %xdone, label %ynext, label %cloop
cloop:
  %c = phi i32 [ 0, %xloop ], [ %c1, %cnext ]
  %v = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 1)
  %vr = call float @lml_img_get_channel(ptr %ref, i32 %x, i32 %y, i32 %c, i32 1)
  %vd = fpext float %v to double
  %vrd = fpext float %vr to double
  %diff = fsub double %vd, %vrd
  %is_mae = icmp eq i32 %metric, 0
  br i1 %is_mae, label %do_mae, label %chk_mse
do_mae:
  %e_mae = call double @llvm.fabs.f64(double %diff)
  br label %acc_err
chk_mse:
  %sq = fmul double %diff, %diff
  %is_mse = icmp eq i32 %metric, 1
  br i1 %is_mse, label %acc_err, label %do_mrse
do_mrse:
  %den0 = fadd double %vrd, 0x3F847AE147AE147B ; vr + 0.01
  %den = fmul double %den0, %den0
  %e_mrse = fdiv double %sq, %den
  br label %acc_err

acc_err:
  %err = phi double [ %e_mae, %do_mae ], [ %sq, %chk_mse ], [ %e_mrse, %do_mrse ]
  %aerr = call double @llvm.fabs.f64(double %err)
  %is_inf = fcmp oeq double %aerr, 0x7FF0000000000000
  br i1 %is_inf, label %cnext, label %add_it
add_it:
  %c64 = sext i32 %c to i64
  %sp = getelementptr [64 x double], ptr %sums, i64 0, i64 %c64
  %cur = load double, ptr %sp, align 8
  %nxt = fadd double %cur, %err
  store double %nxt, ptr %sp, align 8
  br i1 %want_eimg, label %st_eimg, label %cnext
st_eimg:
  %ef = fptrunc double %err to float
  call void @lml_img_set_channel(ptr %out_err_img, i32 %x, i32 %y, i32 %c, float %ef)
  br label %cnext
cnext:
  %c1 = add i32 %c, 1
  %cmore = icmp slt i32 %c1, %ch
  br i1 %cmore, label %cloop, label %xnext
xnext:
  %x1 = add i32 %x, 1
  br label %xloop
ynext:
  %y1 = add i32 %y, 1
  br label %yloop

fin:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %wh64 = mul i64 %w64, %h64
  %whd = sitofp i64 %wh64 to double
  br label %rloop
rloop:
  %rc = phi i32 [ 0, %fin ], [ %rc1, %rloop ]
  %rtot = phi float [ 0.0, %fin ], [ %rtot1, %rloop ]
  %rmax = phi float [ 0.0, %fin ], [ %rmax1, %rloop ]
  %rc64 = sext i32 %rc to i64
  %rsp = getelementptr [64 x double], ptr %sums, i64 0, i64 %rc64
  %rsum = load double, ptr %rsp, align 8
  %rd = fdiv double %rsum, %whd
  %rf = fptrunc double %rd to float
  %rtot1 = fadd float %rtot, %rf
  %rf_nan = fcmp uno float %rf, %rf
  %rm_nan = fcmp uno float %rmax, %rmax
  %gt = fcmp ogt float %rf, %rmax
  %take_rf0 = or i1 %gt, %rf_nan
  %not_rm_nan = xor i1 %rm_nan, true
  %take_rf = and i1 %take_rf0, %not_rm_nan
  %rmax1 = select i1 %take_rf, float %rf, float %rmax
  %rc1 = add i32 %rc, 1
  %rmore = icmp slt i32 %rc1, %ch
  br i1 %rmore, label %rloop, label %ret_done
ret_done:
  %has_m = icmp ne ptr %out_max, null
  br i1 %has_m, label %st_m, label %ret_v
st_m:
  store float %rmax1, ptr %out_max, align 4
  br label %ret_v
ret_v:
  %chf = sitofp i32 %ch to float
  %avg = fdiv float %rtot1, %chf
  ret float %avg
}

; ============================================================================
; Bradford WhiteBalance & ColorSpace Conversion Matrices
; ============================================================================

define internal %struct.Vec3f @xy_to_xyz(float %x, float %y) nounwind memory(none) {
entry:
  %yz = fcmp oeq float %y, 0.0
  br i1 %yz, label %ret_z, label %calc
ret_z:
  %rz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  ret %struct.Vec3f %rz
calc:
  %X = fdiv float %x, %y
  %s = fadd float %x, %y
  %om = fsub float 1.0, %s
  %Z = fdiv float %om, %y
  %r = call %struct.Vec3f @pbrt_vec3_make(float %X, float 1.0, float %Z)
  ret %struct.Vec3f %r
}

define dso_local void @imgtool_white_balance_mat(float %sx, float %sy, float %tx, float %ty, ptr %out_m) nounwind {
entry:
  %diag = alloca %struct.SquareMatrix3, align 4
  %tmp = alloca %struct.SquareMatrix3, align 4
  %sxyz = call %struct.Vec3f @xy_to_xyz(float %sx, float %sy)
  %txyz = call %struct.Vec3f @xy_to_xyz(float %tx, float %ty)
  %slms = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr @g_lms_from_xyz, %struct.Vec3f %sxyz)
  %tlms = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr @g_lms_from_xyz, %struct.Vec3f %txyz)
  %s0 = extractvalue %struct.Vec3f %slms, 0
  %s1 = extractvalue %struct.Vec3f %slms, 1
  %s2 = extractvalue %struct.Vec3f %slms, 2
  %t0 = extractvalue %struct.Vec3f %tlms, 0
  %t1 = extractvalue %struct.Vec3f %tlms, 1
  %t2 = extractvalue %struct.Vec3f %tlms, 2
  %z0 = fcmp oeq float %s0, 0.0
  %z1 = fcmp oeq float %s1, 0.0
  %z2 = fcmp oeq float %s2, 0.0
  %q0 = fdiv float %t0, %s0
  %q1 = fdiv float %t1, %s1
  %q2 = fdiv float %t2, %s2
  %d0 = select i1 %z0, float 0.0, float %q0
  %d1 = select i1 %z1, float 0.0, float %q1
  %d2 = select i1 %z2, float 0.0, float %q2
  store [9 x float] zeroinitializer, ptr %diag, align 4
  %p0 = getelementptr float, ptr %diag, i64 0
  %p4 = getelementptr float, ptr %diag, i64 4
  %p8 = getelementptr float, ptr %diag, i64 8
  store float %d0, ptr %p0, align 4
  store float %d1, ptr %p4, align 4
  store float %d2, ptr %p8, align 4
  call void @pbrt_mat3_mul(ptr @g_xyz_from_lms, ptr %diag, ptr %tmp)
  call void @pbrt_mat3_mul(ptr %tmp, ptr @g_lms_from_xyz, ptr %out_m)
  ret void
}

define dso_local void @imgtool_convert_cs_mat(ptr %src_cs, ptr %dst_cs, ptr %out_m) nounwind {
entry:
  %same = icmp eq ptr %src_cs, %dst_cs
  br i1 %same, label %ident, label %mul
ident:
  call void @pbrt_mat3_identity(ptr %out_m)
  ret void
mul:
  %s_xfr = getelementptr %struct.RGBColorSpace, ptr %src_cs, i64 0, i32 4
  %d_rfx = getelementptr %struct.RGBColorSpace, ptr %dst_cs, i64 0, i32 5
  call void @pbrt_mat3_mul(ptr %d_rfx, ptr %s_xfr, ptr %out_m)
  ret void
}

; Resolve ImgMeta to an RGBColorSpace*, constructing a temporary RGBColorSpace in *tmp_cs
; when cs_id == 5 (custom EXR chromaticities) and falling back to sRGB on invalid/singular chroma.
define dso_local ptr @imgtool_meta_to_colorspace(ptr %meta, ptr %tmp_cs) nounwind {
entry:
  %rgb_m = alloca %struct.SquareMatrix3, align 4
  %rgb_inv = alloca %struct.SquareMatrix3, align 4
  %diag_m = alloca %struct.SquareMatrix3, align 4
  %xyz_from_rgb = alloca %struct.SquareMatrix3, align 4
  %rgb_from_xyz = alloca %struct.SquareMatrix3, align 4

  %m_null = icmp eq ptr %meta, null
  br i1 %m_null, label %ret_srgb, label %chk_id

chk_id:
  %pcs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  %cs_id = load i32, ptr %pcs, align 4
  %is5 = icmp eq i32 %cs_id, 5
  br i1 %is5, label %build_custom, label %ret_std

ret_std:
  %is2 = icmp eq i32 %cs_id, 2
  %is3 = icmp eq i32 %cs_id, 3
  %is4 = icmp eq i32 %cs_id, 4
  %nm0 = select i1 %is4, ptr @s_cs_n4, ptr @s_cs_n1
  %nm1 = select i1 %is3, ptr @s_cs_n3, ptr %nm0
  %nm = select i1 %is2, ptr @s_cs_n2, ptr %nm1
  %std_cs = call ptr @pbrt_colorspace_get_named(ptr %nm)
  ret ptr %std_cs

build_custom:
  %t_null = icmp eq ptr %tmp_cs, null
  br i1 %t_null, label %ret_srgb, label %load_chroma

load_chroma:
  %p0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 0
  %p1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 1
  %p2 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 2
  %p3 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 3
  %p4 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 4
  %p5 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 5
  %p6 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 6
  %p7 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15, i64 7
  %rx = load float, ptr %p0, align 4
  %ry = load float, ptr %p1, align 4
  %gx = load float, ptr %p2, align 4
  %gy = load float, ptr %p3, align 4
  %bx = load float, ptr %p4, align 4
  %by = load float, ptr %p5, align 4
  %wx = load float, ptr %p6, align 4
  %wy = load float, ptr %p7, align 4

  ; Validate finite coordinates and positive y chromaticities (non-degenerate CIE xy)
  %arx = call float @llvm.fabs.f32(float %rx)
  %agx = call float @llvm.fabs.f32(float %gx)
  %abx = call float @llvm.fabs.f32(float %bx)
  %awx = call float @llvm.fabs.f32(float %wx)
  %fx0 = fcmp olt float %arx, 0x7FF0000000000000
  %fx1 = fcmp olt float %agx, 0x7FF0000000000000
  %fx2 = fcmp olt float %abx, 0x7FF0000000000000
  %fx3 = fcmp olt float %awx, 0x7FF0000000000000
  %ry0 = fcmp ogt float %ry, 0.0
  %ry1 = fcmp olt float %ry, 0x7FF0000000000000
  %gy0 = fcmp ogt float %gy, 0.0
  %gy1 = fcmp olt float %gy, 0x7FF0000000000000
  %by0 = fcmp ogt float %by, 0.0
  %by1 = fcmp olt float %by, 0x7FF0000000000000
  %wy0 = fcmp ogt float %wy, 0.0
  %wy1 = fcmp olt float %wy, 0x7FF0000000000000
  %ok_x0 = and i1 %fx0, %fx1
  %ok_x1 = and i1 %fx2, %fx3
  %ok_x = and i1 %ok_x0, %ok_x1
  %ok_ry = and i1 %ry0, %ry1
  %ok_gy = and i1 %gy0, %gy1
  %ok_by = and i1 %by0, %by1
  %ok_wy = and i1 %wy0, %wy1
  %ok_y0 = and i1 %ok_ry, %ok_gy
  %ok_y1 = and i1 %ok_by, %ok_wy
  %ok_y = and i1 %ok_y0, %ok_y1
  %ok_xy = and i1 %ok_x, %ok_y
  br i1 %ok_xy, label %compute_mats, label %ret_srgb

compute_mats:
  %R = call %struct.Vec3f @xy_to_xyz(float %rx, float %ry)
  %G = call %struct.Vec3f @xy_to_xyz(float %gx, float %gy)
  %B = call %struct.Vec3f @xy_to_xyz(float %bx, float %by)
  %W = call %struct.Vec3f @xy_to_xyz(float %wx, float %wy)
  %Rx = extractvalue %struct.Vec3f %R, 0
  %Ry = extractvalue %struct.Vec3f %R, 1
  %Rz = extractvalue %struct.Vec3f %R, 2
  %Gx = extractvalue %struct.Vec3f %G, 0
  %Gy = extractvalue %struct.Vec3f %G, 1
  %Gz = extractvalue %struct.Vec3f %G, 2
  %Bx = extractvalue %struct.Vec3f %B, 0
  %By = extractvalue %struct.Vec3f %B, 1
  %Bz = extractvalue %struct.Vec3f %B, 2
  %rm0 = getelementptr float, ptr %rgb_m, i64 0
  %rm1 = getelementptr float, ptr %rgb_m, i64 1
  %rm2 = getelementptr float, ptr %rgb_m, i64 2
  %rm3 = getelementptr float, ptr %rgb_m, i64 3
  %rm4 = getelementptr float, ptr %rgb_m, i64 4
  %rm5 = getelementptr float, ptr %rgb_m, i64 5
  %rm6 = getelementptr float, ptr %rgb_m, i64 6
  %rm7 = getelementptr float, ptr %rgb_m, i64 7
  %rm8 = getelementptr float, ptr %rgb_m, i64 8
  store float %Rx, ptr %rm0, align 4
  store float %Gx, ptr %rm1, align 4
  store float %Bx, ptr %rm2, align 4
  store float %Ry, ptr %rm3, align 4
  store float %Gy, ptr %rm4, align 4
  store float %By, ptr %rm5, align 4
  store float %Rz, ptr %rm6, align 4
  store float %Gz, ptr %rm7, align 4
  store float %Bz, ptr %rm8, align 4
  %ok1 = call i32 @pbrt_mat3_invert(ptr %rgb_m, ptr %rgb_inv)
  %b_ok1 = icmp ne i32 %ok1, 0
  br i1 %b_ok1, label %inv1_ok, label %ret_srgb

inv1_ok:
  %C = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %rgb_inv, %struct.Vec3f %W)
  %Cx = extractvalue %struct.Vec3f %C, 0
  %Cy = extractvalue %struct.Vec3f %C, 1
  %Cz = extractvalue %struct.Vec3f %C, 2
  store [9 x float] zeroinitializer, ptr %diag_m, align 4
  %dm0 = getelementptr float, ptr %diag_m, i64 0
  %dm4 = getelementptr float, ptr %diag_m, i64 4
  %dm8 = getelementptr float, ptr %diag_m, i64 8
  store float %Cx, ptr %dm0, align 4
  store float %Cy, ptr %dm4, align 4
  store float %Cz, ptr %dm8, align 4
  call void @pbrt_mat3_mul(ptr %rgb_m, ptr %diag_m, ptr %xyz_from_rgb)
  %ok2 = call i32 @pbrt_mat3_invert(ptr %xyz_from_rgb, ptr %rgb_from_xyz)
  %b_ok2 = icmp ne i32 %ok2, 0
  br i1 %b_ok2, label %commit_cs, label %ret_srgb

commit_cs:
  %r_xy0 = insertvalue %struct.Vec2f undef, float %rx, 0
  %r_xy = insertvalue %struct.Vec2f %r_xy0, float %ry, 1
  %g_xy0 = insertvalue %struct.Vec2f undef, float %gx, 0
  %g_xy = insertvalue %struct.Vec2f %g_xy0, float %gy, 1
  %b_xy0 = insertvalue %struct.Vec2f undef, float %bx, 0
  %b_xy = insertvalue %struct.Vec2f %b_xy0, float %by, 1
  %w_xy0 = insertvalue %struct.Vec2f undef, float %wx, 0
  %w_xy = insertvalue %struct.Vec2f %w_xy0, float %wy, 1
  %f0 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 0
  %f1 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 1
  %f2 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 2
  %f3 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 3
  %f4 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 4
  %f5 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 5
  %f6 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 6
  %f7 = getelementptr %struct.RGBColorSpace, ptr %tmp_cs, i64 0, i32 7
  store %struct.Vec2f %r_xy, ptr %f0, align 4
  store %struct.Vec2f %g_xy, ptr %f1, align 4
  store %struct.Vec2f %b_xy, ptr %f2, align 4
  store %struct.Vec2f %w_xy, ptr %f3, align 4
  %m_xfr = load %struct.SquareMatrix3, ptr %xyz_from_rgb, align 4
  %m_rfx = load %struct.SquareMatrix3, ptr %rgb_from_xyz, align 4
  store %struct.SquareMatrix3 %m_xfr, ptr %f4, align 4
  store %struct.SquareMatrix3 %m_rfx, ptr %f5, align 4
  store ptr null, ptr %f6, align 8
  store ptr null, ptr %f7, align 8
  ret ptr %tmp_cs

ret_srgb:
  %def_cs = call ptr @pbrt_colorspace_srgb()
  ret ptr %def_cs
}

; ============================================================================
; Linux Zero-CRT Directory Prefix Matcher (openat + getdents64 via lml_sys)
; ============================================================================

define internal i32 @match_dir_cb(ptr %dname, i32 %is_dir, ptr %vctx) nounwind {
entry:
  %skip_dir = icmp ne i32 %is_dir, 0
  br i1 %skip_dir, label %ret0, label %chk_pfx
chk_pfx:
  %pfx_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 4
  %pfx = load ptr, ptr %pfx_p, align 8
  %m = call i32 @lml_str_starts_with(ptr %dname, ptr %pfx)
  %matched = icmp ne i32 %m, 0
  br i1 %matched, label %add_file, label %ret0
add_file:
  %arr_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 5
  %cnt_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 6
  %cap_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 7
  %arr_c = load ptr, ptr %arr_p, align 8
  %cnt_c = load i32, ptr %cnt_p, align 4
  %cap_c = load i32, ptr %cap_p, align 4
  %full = icmp sge i32 %cnt_c, %cap_c
  br i1 %full, label %grow, label %make_path
grow:
  %cap_max = icmp sge i32 %cap_c, 1073741824
  br i1 %cap_max, label %oom, label %grow_do
grow_do:
  %cap_g = shl i32 %cap_c, 1
  %cap_g64 = sext i32 %cap_g to i64
  %gbytes = shl i64 %cap_g64, 3
  %arr_g = call ptr @lml_realloc(ptr %arr_c, i64 %gbytes)
  %ag_null = icmp eq ptr %arr_g, null
  br i1 %ag_null, label %oom, label %grow_ok
grow_ok:
  store ptr %arr_g, ptr %arr_p, align 8
  store i32 %cap_g, ptr %cap_p, align 4
  br label %make_path
make_path:
  %arr_a = phi ptr [ %arr_c, %add_file ], [ %arr_g, %grow_ok ]
  %ud_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 2
  %ud = load i32, ptr %ud_p, align 4
  %use_dir = icmp ne i32 %ud, 0
  br i1 %use_dir, label %join_dir, label %just_name
join_dir:
  %dp_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 0
  %dl_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 1
  %dir_p = load ptr, ptr %dp_p, align 8
  %dir_l = load i64, ptr %dl_p, align 8
  %dn_l32 = call i32 @lml_str_len(ptr %dname)
  %dn_l = zext i32 %dn_l32 to i64
  %last_i = sub i64 %dir_l, 1
  %last_p = getelementptr i8, ptr %dir_p, i64 %last_i
  %last_c = load i8, ptr %last_p, align 1
  %ends_sl = icmp eq i8 %last_c, 47
  %add_sl = select i1 %ends_sl, i64 0, i64 1
  %j0 = add i64 %dir_l, %add_sl
  %j1 = add i64 %j0, %dn_l
  %j2 = add i64 %j1, 1
  %fstr_d = call ptr @lml_alloc_zero(i64 %j2)
  %fd_null = icmp eq ptr %fstr_d, null
  br i1 %fd_null, label %oom, label %jd_cpy
jd_cpy:
  call void @llvm.memcpy.p0.p0.i64(ptr %fstr_d, ptr %dir_p, i64 %dir_l, i1 false)
  br i1 %ends_sl, label %jd_name, label %jd_slash
jd_slash:
  %slp = getelementptr i8, ptr %fstr_d, i64 %dir_l
  store i8 47, ptr %slp, align 1
  br label %jd_name
jd_name:
  %dnp = getelementptr i8, ptr %fstr_d, i64 %j0
  call void @llvm.memcpy.p0.p0.i64(ptr %dnp, ptr %dname, i64 %dn_l, i1 false)
  br label %store_f
just_name:
  %fstr_n = call ptr @lml_strdup(ptr %dname)
  %fn_null = icmp eq ptr %fstr_n, null
  br i1 %fn_null, label %oom, label %store_f
store_f:
  %fstr = phi ptr [ %fstr_d, %jd_name ], [ %fstr_n, %just_name ]
  %cnt64 = sext i32 %cnt_c to i64
  %slot = getelementptr ptr, ptr %arr_a, i64 %cnt64
  store ptr %fstr, ptr %slot, align 8
  %cnt_a = add i32 %cnt_c, 1
  store i32 %cnt_a, ptr %cnt_p, align 4
  ret i32 0
oom:
  %oom_p = getelementptr %struct.MatchDirCtx, ptr %vctx, i64 0, i32 3
  store i32 1, ptr %oom_p, align 4
  ret i32 1
ret0:
  ret i32 0
}

; Finds all non-directory files matching prefix `base`. Writes heap ptr[] into *out_list, returns count.
define dso_local i32 @imgtool_matching_filenames(ptr %base, ptr %out_list) nounwind {
entry:
  %ctx = alloca %struct.MatchDirCtx, align 8
  %blen32 = call i32 @lml_str_len(ptr %base)
  %blen = zext i32 %blen32 to i64
  ; Find last '/'
  br label %find_slash

find_slash:
  %si = phi i64 [ %blen, %entry ], [ %si1, %fs_step ]
  %has = icmp sgt i64 %si, 0
  br i1 %has, label %fs_step, label %no_slash
fs_step:
  %si1 = sub i64 %si, 1
  %sp = getelementptr i8, ptr %base, i64 %si1
  %sc = load i8, ptr %sp, align 1
  %is_sl = icmp eq i8 %sc, 47 ; '/'
  br i1 %is_sl, label %has_slash, label %find_slash

no_slash:
  br label %open_dir

has_slash:
  %is_root = icmp eq i64 %si1, 0
  %dlen = select i1 %is_root, i64 1, i64 %si1
  %dalloc = add i64 %dlen, 1
  %dir_heap = call ptr @lml_alloc_zero(i64 %dalloc)
  %dh_null = icmp eq ptr %dir_heap, null
  br i1 %dh_null, label %oom_early, label %has_slash_ok
oom_early:
  store ptr null, ptr %out_list, align 8
  ret i32 0
has_slash_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %dir_heap, ptr %base, i64 %dlen, i1 false)
  %pfx_off = add i64 %si1, 1
  %pfx_p = getelementptr i8, ptr %base, i64 %pfx_off
  br label %open_dir

open_dir:
  %dir_p = phi ptr [ @s_dot, %no_slash ], [ %dir_heap, %has_slash_ok ]
  %use_dir = phi i1 [ false, %no_slash ], [ true, %has_slash_ok ]
  %dir_l = phi i64 [ 0, %no_slash ], [ %dlen, %has_slash_ok ]
  %pfx = phi ptr [ %base, %no_slash ], [ %pfx_p, %has_slash_ok ]

  %arr0 = call ptr @lml_alloc_zero(i64 512) ; initial 64 ptrs
  %a0_null = icmp eq ptr %arr0, null
  br i1 %a0_null, label %ret_zero, label %run_list

ret_zero:
  br i1 %use_dir, label %rz_free, label %rz_done
rz_free:
  call void @lml_free(ptr %dir_p)
  br label %rz_done
rz_done:
  store ptr null, ptr %out_list, align 8
  ret i32 0

run_list:
  %c0 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr %struct.MatchDirCtx, ptr %ctx, i64 0, i32 7
  %ud32 = zext i1 %use_dir to i32
  store ptr %dir_p, ptr %c0, align 8
  store i64 %dir_l, ptr %c1, align 8
  store i32 %ud32, ptr %c2, align 4
  store i32 0, ptr %c3, align 4
  store ptr %pfx, ptr %c4, align 8
  store ptr %arr0, ptr %c5, align 8
  store i32 0, ptr %c6, align 4
  store i32 64, ptr %c7, align 4

  %lrc = call i32 @lml_fs_list_dir(ptr %dir_p, ptr @match_dir_cb, ptr %ctx)
  br i1 %use_dir, label %free_dir, label %after_dir
free_dir:
  call void @lml_free(ptr %dir_p)
  br label %after_dir
after_dir:
  %arr = load ptr, ptr %c5, align 8
  %cnt = load i32, ptr %c6, align 4
  %oom_f = load i32, ptr %c3, align 4
  %lrc_bad = icmp slt i32 %lrc, 0
  %is_oom = icmp ne i32 %oom_f, 0
  %failed = or i1 %lrc_bad, %is_oom
  br i1 %failed, label %fail_free, label %chk_sort

fail_free:
  br label %ff_loop
ff_loop:
  %oi = phi i32 [ 0, %fail_free ], [ %oi1, %ff_step ]
  %od = icmp sge i32 %oi, %cnt
  br i1 %od, label %ff_done, label %ff_step
ff_step:
  %oi64 = sext i32 %oi to i64
  %op = getelementptr ptr, ptr %arr, i64 %oi64
  %os = load ptr, ptr %op, align 8
  call void @lml_free(ptr %os)
  %oi1 = add i32 %oi, 1
  br label %ff_loop
ff_done:
  call void @lml_free(ptr %arr)
  store ptr null, ptr %out_list, align 8
  ret i32 0

chk_sort:
  ; Insertion sort filenames lexicographically via lml_str_cmp
  %gt1 = icmp sgt i32 %cnt, 1
  br i1 %gt1, label %sort_outer, label %ret_list

sort_outer:
  %si_o = phi i32 [ 1, %chk_sort ], [ %si_o1, %sort_ins ]
  %so_done = icmp sge i32 %si_o, %cnt
  br i1 %so_done, label %ret_list, label %sort_prep
sort_prep:
  %si_o64 = sext i32 %si_o to i64
  %kp = getelementptr ptr, ptr %arr, i64 %si_o64
  %key = load ptr, ptr %kp, align 8
  %j0_s = sub i32 %si_o, 1
  br label %sort_inner
sort_inner:
  %sj = phi i32 [ %j0_s, %sort_prep ], [ %sj1, %sort_shift ]
  %j_ge0 = icmp sge i32 %sj, 0
  br i1 %j_ge0, label %sort_cmp, label %sort_ins
sort_cmp:
  %sj64 = sext i32 %sj to i64
  %jp = getelementptr ptr, ptr %arr, i64 %sj64
  %jv = load ptr, ptr %jp, align 8
  %c_res = call i32 @lml_str_cmp(ptr %jv, ptr %key)
  %gt_k = icmp sgt i32 %c_res, 0
  br i1 %gt_k, label %sort_shift, label %sort_ins
sort_shift:
  %jp1_i = add i64 %sj64, 1
  %jp1 = getelementptr ptr, ptr %arr, i64 %jp1_i
  store ptr %jv, ptr %jp1, align 8
  %sj1 = sub i32 %sj, 1
  br label %sort_inner
sort_ins:
  %ins_j = add i32 %sj, 1
  %ins_j64 = sext i32 %ins_j to i64
  %ip = getelementptr ptr, ptr %arr, i64 %ins_j64
  store ptr %key, ptr %ip, align 8
  %si_o1 = add i32 %si_o, 1
  br label %sort_outer

ret_list:
  %is_empty = icmp sle i32 %cnt, 0
  br i1 %is_empty, label %ret_empty_free, label %ret_nonempty
ret_empty_free:
  call void @lml_free(ptr %arr)
  store ptr null, ptr %out_list, align 8
  ret i32 0
ret_nonempty:
  store ptr %arr, ptr %out_list, align 8
  ret i32 %cnt
}

; ============================================================================
; Clean %g / %.*g Floating-Point Formatter (via lml/core)
; ============================================================================

define dso_local void @imgtool_fmt_g(ptr %buf, double %v_in, i32 %sig_in) nounwind {
entry:
  call void @lml_fmt_g(ptr %buf, double %v_in, i32 %sig_in)
  ret void
}

define dso_local void @imgtool_fmt_g_pad(ptr %buf, double %v, i32 %sig, i32 %width) nounwind {
entry:
  %tmp = alloca %struct.LmlByteBuf, align 8
  call void @lml_buf_init(ptr %tmp)
  call void @lml_fmt_g(ptr %tmp, double %v, i32 %sig)
  %lp = getelementptr %struct.LmlByteBuf, ptr %tmp, i64 0, i32 1
  %dp = getelementptr %struct.LmlByteBuf, ptr %tmp, i64 0, i32 0
  %len = load i32, ptr %lp, align 4
  %data = load ptr, ptr %dp, align 8
  %pad = sub i32 %width, %len
  %need = icmp sgt i32 %pad, 0
  br i1 %need, label %ploop, label %emit
ploop:
  %i = phi i32 [ 0, %entry ], [ %i1, %ploop ]
  %ps = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, %pad
  br i1 %more, label %ploop, label %emit
emit:
  %pb = call i32 @lml_buf_push_bytes(ptr %buf, ptr %data, i32 %len)
  call void @lml_buf_free(ptr %tmp)
  ret void
}

; ============================================================================
; CLI Flag & CSV Parsing Helpers (via lml/cli)
; ============================================================================

define dso_local i32 @imgtool_match_flag(ptr %arg, ptr %name, ptr %out_val) nounwind {
entry:
  %r = call i32 @lml_cli_match_flag(ptr %arg, ptr %name, ptr %out_val)
  ret i32 %r
}

define dso_local i32 @imgtool_arg_str(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_str) nounwind {
entry:
  %r = call i32 @lml_cli_arg_str(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_str)
  ret i32 %r
}

define dso_local i32 @imgtool_arg_i32(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_v) nounwind {
entry:
  %r = call i32 @lml_cli_arg_i32(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_v)
  ret i32 %r
}

define dso_local i32 @imgtool_arg_f32(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_v) nounwind {
entry:
  %r = call i32 @lml_cli_arg_f32(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_v)
  ret i32 %r
}

define dso_local i32 @imgtool_arg_bool(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_b) nounwind {
entry:
  %r = call i32 @lml_cli_arg_bool(i32 %argc, ptr %argv, ptr %idx_p, ptr %name, ptr %out_b)
  ret i32 %r
}

define dso_local i32 @imgtool_parse_csv_ints(ptr %s, ptr %out_arr, i32 %n) nounwind {
entry:
  %r = call i32 @lml_cli_parse_csv_ints(ptr %s, ptr %out_arr, i32 %n)
  ret i32 %r
}

define dso_local i32 @imgtool_parse_csv_f32s(ptr %s, ptr %out_arr, i32 %n) nounwind {
entry:
  %r = call i32 @lml_cli_parse_csv_f32s(ptr %s, ptr %out_arr, i32 %n)
  ret i32 %r
}
