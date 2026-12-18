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
%struct.LmlExrMetadata = type { i32, i32, [4 x i32], [4 x i32], [8 x float], float, i32, float }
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
declare i32 @pbrt_image_write(ptr, ptr)
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)

declare ptr @pbrt_colorspace_srgb()
declare ptr @pbrt_colorspace_get_named(ptr)
declare void @pbrt_err(ptr)

; ============================================================================
; Constants
; ============================================================================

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

declare i32 @lml_exr_read_metadata(ptr, i64, ptr)
declare i32 @lml_exr_encode_with_metadata(ptr, i32, ptr, ptr, ptr)
declare i32 @pbrt_image_read_meta(ptr, ptr, ptr)

; Convert inclusive EXR windows to imgtool's exclusive bounds and extent.
define internal void @imgtool_from_metadata(ptr %raw, ptr %meta) nounwind {
entry:
  store %struct.ImgMeta zeroinitializer, ptr %meta, align 4
  %flags = load i32, ptr %raw, align 4
  %exr = icmp ne i32 %flags, 0
  br i1 %exr, label %chroma, label %other
other:
  %tagp = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 1
  %tag = load i32, ptr %tagp, align 4
  store i32 %tag, ptr %meta, align 4
  ret void
chroma:
  %bit = and i32 %flags, 4
  %has = icmp ne i32 %bit, 0
  br i1 %has, label %on_chroma, label %on_dw
on_chroma:
  %vp = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 4
  %cid = call i32 @match_colorspace_chroma(ptr %vp)
  %m_cs = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 0
  store i32 %cid, ptr %m_cs, align 4
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %m_cc, ptr %vp, i64 32, i1 false)
  br label %on_dw

on_dw:
  %data = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 2
  %dx0p = getelementptr i32, ptr %data, i64 0
  %dy0p = getelementptr i32, ptr %data, i64 1
  %dx1p = getelementptr i32, ptr %data, i64 2
  %dy1p = getelementptr i32, ptr %data, i64 3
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
  br i1 %dw_ok, label %st_dw, label %on_dispw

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
  br label %on_dispw

on_dispw:
  %display = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 3
  %wx0p = getelementptr i32, ptr %display, i64 0
  %wy0p = getelementptr i32, ptr %display, i64 1
  %wx1p = getelementptr i32, ptr %display, i64 2
  %wy1p = getelementptr i32, ptr %display, i64 3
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
  br i1 %f_ok, label %st_dispw, label %extras

st_dispw:
  %fw = trunc i64 %fw64 to i32
  %fh = trunc i64 %fh64 to i32
  %m_hfr = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 1
  %m_fw = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %m_fh = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 3
  store i32 1, ptr %m_hfr, align 4
  store i32 %fw, ptr %m_fw, align 4
  store i32 %fh, ptr %m_fh, align 4
  br label %extras

extras:
  %mask0 = lshr i32 %flags, 3
  %present0 = and i32 %mask0, 1
  %a0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 9
  %b0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 10
  %src0 = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 5
  %val0 = load i32, ptr %src0, align 4
  store i32 %present0, ptr %a0, align 4
  store i32 %val0, ptr %b0, align 4
  %mask1 = lshr i32 %flags, 4
  %present1 = and i32 %mask1, 1
  %a1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 11
  %b1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 12
  %src1 = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 6
  %val1 = load i32, ptr %src1, align 4
  store i32 %present1, ptr %a1, align 4
  store i32 %val1, ptr %b1, align 4
  %mask2 = lshr i32 %flags, 5
  %present2 = and i32 %mask2, 1
  %a2 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 13
  %b2 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 14
  %src2 = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 7
  %val2 = load i32, ptr %src2, align 4
  store i32 %present2, ptr %a2, align 4
  store i32 %val2, ptr %b2, align 4
  ret void
}

define dso_local void @imgtool_peek_metadata(ptr %path, ptr %meta) nounwind {
entry:
  %raw = alloca %struct.LmlExrMetadata, align 4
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

exr_loop:
  %hdr = phi ptr [ %hdr0, %chk_exr ], [ %larger, %more ]
  %size = phi i64 [ %n0, %chk_exr ], [ %size2, %more ]
  %cap = phi i64 [ 8192, %chk_exr ], [ %next, %more ]
  %read = call i32 @lml_exr_read_metadata(ptr %hdr, i64 %size, ptr %raw)
  %parsed = icmp ne i32 %read, 0
  br i1 %parsed, label %copy, label %check
copy:
  call void @imgtool_from_metadata(ptr %raw, ptr %meta)
  br label %finish
check:
  %room = icmp ult i64 %cap, 16777216
  br i1 %room, label %grow, label %finish
grow:
  %next = shl i64 %cap, 1
  %larger = call ptr @lml_realloc(ptr %hdr, i64 %next)
  %oom = icmp eq ptr %larger, null
  br i1 %oom, label %finish, label %more
more:
  %dst = getelementptr i8, ptr %larger, i64 %size
  %remaining = sub i64 %next, %size
  %n = call i64 @lml_fs_read(i64 %fd, ptr %dst, i64 %remaining)
  %size2 = add i64 %size, %n
  %got = icmp sgt i64 %n, 0
  br i1 %got, label %exr_loop, label %finish
finish:
  %owned = phi ptr [ %hdr, %copy ], [ %hdr, %check ], [ %hdr, %grow ], [ %larger, %more ]
  %closed = call i32 @lml_fs_close(i64 %fd)
  call void @lml_free(ptr %owned)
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
  %raw = alloca %struct.LmlExrMetadata, align 4
  %ok = call i32 @pbrt_image_read_meta(ptr %path, ptr %out_img, ptr %raw)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %peek, label %fail
peek:
  %has_m = icmp ne ptr %out_meta, null
  br i1 %has_m, label %do_peek, label %ret1
do_peek:
  call void @imgtool_from_metadata(ptr %raw, ptr %out_meta)
  br label %ret1
ret1:
  ret i32 1
fail:
  ret i32 0
}

; Write image with optional EXR metadata (chromaticities, dataWindow, displayWindow).
; The encoder emits the offset table and absolute scanline coordinates.
define dso_local i32 @imgtool_write_image_exr_meta(ptr %path, ptr %img, ptr %meta) nounwind {
entry:
  %out_buf = alloca ptr, align 8
  %out_len = alloca i64, align 8
  %raw = alloca %struct.LmlExrMetadata, align 4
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
  br label %chk_ext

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
  store %struct.LmlExrMetadata zeroinitializer, ptr %raw, align 4
  %data = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 2
  %display = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 3
  %ch_val = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 4
  %dbit = zext i1 %want_pb to i32
  %vbit = select i1 %want_fr, i32 2, i32 0
  %cbit = select i1 %want_cs, i32 4, i32 0
  %bits = or i32 %dbit, %vbit
  %base = or i32 %bits, %cbit
  br i1 %want_pb, label %bounds, label %full
bounds:
  %pb = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 5
  %box = load <4 x i32>, ptr %pb, align 4
  %inclusive = sub <4 x i32> %box, <i32 0, i32 0, i32 1, i32 1>
  store <4 x i32> %inclusive, ptr %data, align 4
  br label %full
full:
  br i1 %want_fr, label %dimensions, label %chk_chroma
dimensions:
  %sz = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 2
  %wh = load <2 x i32>, ptr %sz, align 4
  %max = sub <2 x i32> %wh, <i32 1, i32 1>
  %hi = getelementptr i32, ptr %display, i64 2
  store <2 x i32> %max, ptr %hi, align 4
  br label %chk_chroma
chk_chroma:
  br i1 %want_cs, label %inject_chroma, label %extras

inject_chroma:
  %is5 = icmp eq i32 %cs_id, 5
  br i1 %is5, label %from_custom, label %from_std
from_custom:
  %m_cc = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 15
  call void @llvm.memcpy.p0.p0.i64(ptr %ch_val, ptr %m_cc, i64 32, i1 false)
  br label %extras
from_std:
  %is1 = icmp eq i32 %cs_id, 1
  %is2 = icmp eq i32 %cs_id, 2
  %is3 = icmp eq i32 %cs_id, 3
  %nm0 = select i1 %is3, ptr @s_cs_n3, ptr @s_cs_n4
  %nm1 = select i1 %is2, ptr @s_cs_n2, ptr %nm0
  %nm = select i1 %is1, ptr @s_cs_n1, ptr %nm1
  %cs = call ptr @pbrt_colorspace_get_named(ptr %nm)
  call void @llvm.memcpy.p0.p0.i64(ptr %ch_val, ptr %cs, i64 32, i1 false)
  br label %extras

extras:
  %a0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 9
  %b0 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 10
  %dst0 = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 5
  %present0 = load i32, ptr %a0, align 4
  %has0 = icmp ne i32 %present0, 0
  %mask0 = select i1 %has0, i32 8, i32 0
  %flags0 = or i32 %base, %mask0
  %val0 = load i32, ptr %b0, align 4
  store i32 %val0, ptr %dst0, align 4
  %a1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 11
  %b1 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 12
  %dst1 = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 6
  %present1 = load i32, ptr %a1, align 4
  %has1 = icmp ne i32 %present1, 0
  %mask1 = select i1 %has1, i32 16, i32 0
  %flags1 = or i32 %flags0, %mask1
  %val1 = load i32, ptr %b1, align 4
  store i32 %val1, ptr %dst1, align 4
  %a2 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 13
  %b2 = getelementptr %struct.ImgMeta, ptr %meta, i64 0, i32 14
  %dst2 = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 7
  %present2 = load i32, ptr %a2, align 4
  %has2 = icmp ne i32 %present2, 0
  %mask2 = select i1 %has2, i32 32, i32 0
  %flags2 = or i32 %flags1, %mask2
  %val2 = load i32, ptr %b2, align 4
  store i32 %val2, ptr %dst2, align 4
  store i32 %flags2, ptr %raw, align 4
  %ok = call i32 @lml_exr_encode_with_metadata(ptr %img, i32 3, ptr %raw, ptr %out_buf, ptr %out_len)
  %encoded = icmp ne i32 %ok, 0
  br i1 %encoded, label %write, label %fail
write:
  %buf = load ptr, ptr %out_buf, align 8
  %len = load i64, ptr %out_len, align 8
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
