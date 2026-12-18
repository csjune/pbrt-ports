; lib/io/image.ll -- PBRT I/O dispatch, thread-safe parallel hook wiring, and
; forwarding shims to lml/fs, lml-ext/img, lml-ext/exr, lml-ext/imgproc, and lml-ext/ply.

%struct.Vec3f = type { float, float, float }
%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LmlMIPMap = type { i32, i32, i32, float, ptr }
%struct.SrgbConvCtx = type { ptr, ptr, i64, i64, i32 }

; Core / FS / Thread
declare void @lml_free(ptr)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_eq_icase(ptr, ptr)
declare ptr @lml_fs_read_file_alloc(ptr, ptr)
declare i32 @lml_fs_write_file_raw(ptr, ptr, i64)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare i32 @lml_parallel_num_threads()
declare void @lml_thread_yield()
declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)

; lml-ext/img
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare <4 x float> @lml_img_get_channels_rgba(ptr captures(none), i32, i32, i32) nounwind memory(read)
declare float @lml_img_get_channel(ptr captures(none), i32, i32, i32, i32) nounwind memory(read)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @lml_img_decode(ptr, i64, ptr)
declare i32 @lml_img_encode(ptr, i32, ptr, ptr)

; lml-ext/exr
declare void @lml_exr_set_parallel_hooks(ptr, ptr, ptr)
declare void @lml_exr_set_render_time(float)
declare i32 @lml_exr_decode(ptr, i64, ptr)
declare i32 @lml_exr_encode(ptr, ptr, ptr)
declare i32 @lml_exr_lines_per_block(i32)
declare i32 @lml_exr_huf_decompress(ptr, i64, ptr, i64)
declare void @lml_exr_wav2d_decode(ptr, i64, i32, i32, i32, i32, i16)
declare i32 @lml_exr_piz_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @lml_exr_pxr24_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i16 @lml_exr_dwa_to_linear(i16)
declare void @lml_exr_dwa_idct8x8(ptr, i32)
declare i32 @lml_exr_dwa_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @lml_exr_decompress_block(i32, ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @lml_exr_decode_raw(ptr, i64, ptr, ptr, ptr, ptr, ptr)

; lml-ext/imgproc
declare void @lml_imgproc_set_parallel_hooks(ptr, ptr)
declare float @lml_aces_film(float)
declare float @lml_img_bilerp_channel(ptr captures(none), float, float, i32, i32) nounwind memory(read)
declare { float, float, float } @lml_img_bilerp_rgb(ptr captures(none), float, float, i32) nounwind memory(read)
declare i1 @llvm.vector.reduce.and.v3i1(<3 x i1>)
declare i32 @lml_img_convert_format(ptr, i32, i32, ptr)
declare i32 @lml_mipmap_init(ptr, ptr, i32, i32, float)
declare void @lml_mipmap_free(ptr)
declare { float, float, float } @lml_mipmap_lookup_rgb(ptr captures(none), float, float, float, float, float, float) nounwind memory(read)
declare { float, float, float } @lml_mipmap_lookup_ewa(ptr captures(none), float, float, float, float, float, float) nounwind memory(read)
declare float @lml_mipmap_lookup_float(ptr captures(none), float, float, float, float, float, float) nounwind memory(read)

; lml-ext/ply
declare void @lml_ply_free(ptr)
declare i32 @lml_ply_read_buf(ptr, i64, ptr)
declare i32 @lml_ply_read_file(ptr, ptr)
declare i32 @lml_ply_write_file(ptr, ptr)

@g_io_hooks_init = internal global i32 0, align 4

@s_ext_png = private unnamed_addr constant [5 x i8] c".png\00", align 1
@s_ext_exr = private unnamed_addr constant [5 x i8] c".exr\00", align 1
@s_ext_pfm = private unnamed_addr constant [5 x i8] c".pfm\00", align 1
@s_ext_qoi = private unnamed_addr constant [5 x i8] c".qoi\00", align 1
@s_ext_hdr = private unnamed_addr constant [5 x i8] c".hdr\00", align 1
@s_exr_chroma = private unnamed_addr constant [15 x i8] c"chromaticities\00", align 1

; Standard RGBColorSpace chromaticities [rx, ry, gx, gy, bx, by, wx, wy] matching pbrt-v4:
;   row 0 (id=1): sRGB, row 1 (id=2): DCI-P3, row 2 (id=3): Rec2020, row 3 (id=4): ACES2065-1
@g_std_chroma = private unnamed_addr constant [4 x [8 x float]] [
  [8 x float] [ float 0x3FE47AE140000000, float 0x3FD51EB860000000, float 0x3FD3333340000000, float 0x3FE3333340000000, float 0x3FC3333340000000, float 0x3FAEB851E0000000, float 0x3FD403B7E0000000, float 0x3FD50EB760000000 ],
  [8 x float] [ float 0x3FE5C28F60000000, float 0x3FD47AE140000000, float 0x3FD0F5C280000000, float 0x3FE6147AE0000000, float 0x3FC3333340000000, float 0x3FAEB851E0000000, float 0x3FD403B7E0000000, float 0x3FD50EB760000000 ],
  [8 x float] [ float 0x3FE6A7EFA0000000, float 0x3FD2B020C0000000, float 0x3FC5C28F60000000, float 0x3FE9810620000000, float 0x3FC0C49BA0000000, float 0x3FA78D4FE0000000, float 0x3FD403B7E0000000, float 0x3FD50EB760000000 ],
  [8 x float] [ float 0x3FE782A9A0000000, float 0x3FD0FAACE0000000, float 0.0, float 1.0, float 0x3F1A36E2E0000000, float 0xBFB3B645A0000000, float 0x3FD49664A0000000, float 0x3FD59C6B80000000 ]
], align 4

; Exact 3x3 sRGB.RGBFromXYZ * src.XYZFromRGB matrices matching pbrt-v4 ConvertRGBColorSpace:
@g_dcip3_to_srgb = private unnamed_addr constant [9 x float] [
  float 0x3FF3993080000000, float 0xBFCCC983A0000000, float 0.0,
  float 0xBFA5895520000000, float 0x3FF0AC4AA0000000, float 0.0,
  float 0xBF941DC6A0000000, float 0xBFB422A560000000, float 0x3FF192A180000000
], align 4

@g_rec2020_to_srgb = private unnamed_addr constant [9 x float] [
  float 0x3FFA90D5E0000000, float 0xBFE2CD1C60000000, float 0xBFB2A47C00000000,
  float 0xBFBFE36A60000000, float 0x3FF2206800000000, float 0xBF8118A980000000,
  float 0xBF9297A920000000, float 0xBFB9C10AE0000000, float 0x3FF1E66F60000000
], align 4

@g_aces_to_srgb = private unnamed_addr constant [9 x float] [
  float 0x400476ADE0000000, float 0xBFF1E89EE0000000, float 0xBFD91257C0000000,
  float 0xBFD1CA9560000000, float 0x3FF5DB5A00000000, float 0xBFB7EEDE60000000,
  float 0xBF91963C60000000, float 0xBFC3043140000000, float 0x3FF14CDFE0000000
], align 4

; ============================================================================
; Thread-Safe Lazy Initialization of Parallel I/O Hooks (O(1) Fast Path)
; ============================================================================

define dso_local void @pbrt_ensure_io_hooks() nounwind {
entry:
  %done = load atomic i32, ptr @g_io_hooks_init acquire, align 4
  %is_init = icmp ne i32 %done, 0
  br i1 %is_init, label %ret_done, label %do_init
do_init:
  call void @lml_exr_set_parallel_hooks(ptr @lml_parallel_for, ptr @lml_parallel_num_threads, ptr @lml_thread_yield)
  call void @lml_imgproc_set_parallel_hooks(ptr @lml_parallel_for, ptr @lml_parallel_num_threads)
  store atomic i32 1, ptr @g_io_hooks_init release, align 4
  ret void
ret_done:
  ret void
}

define internal %struct.Vec3f @rgb_to_vec3({ float, float, float } %t) nounwind memory(none) alwaysinline {
  %r = extractvalue { float, float, float } %t, 0
  %g = extractvalue { float, float, float } %t, 1
  %b = extractvalue { float, float, float } %t, 2
  %v0 = insertvalue %struct.Vec3f poison, float %r, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %g, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %b, 2
  ret %struct.Vec3f %v2
}

; ============================================================================
; Whole-File Read / Write Helpers (via lml/fs)
; ============================================================================

define dso_local ptr @pbrt_read_entire_file(ptr %path, ptr %out_len) nounwind alwaysinline {
  %p = call ptr @lml_fs_read_file_alloc(ptr %path, ptr %out_len)
  ret ptr %p
}

; Note: lml_fs_write_file_raw returns 0 on success (<0 on error);
; pbrt_write_entire_file returns 1 on success, 0 on failure.
define dso_local i32 @pbrt_write_entire_file(ptr %path, ptr %data, i64 %len) nounwind alwaysinline {
  %rc = call i32 @lml_fs_write_file_raw(ptr %path, ptr %data, i64 %len)
  %ok = icmp eq i32 %rc, 0
  %res = zext i1 %ok to i32
  ret i32 %res
}

; ============================================================================
; Image Core, Bilinear Sampling, and Tone Mapping Shims
; ============================================================================

define dso_local i32 @pbrt_image_init(ptr %img, i32 %w, i32 %h, i32 %ch, i32 %fmt, i32 %enc) nounwind alwaysinline {
  %r = call i32 @lml_img_init(ptr %img, i32 %w, i32 %h, i32 %ch, i32 %fmt, i32 %enc)
  ret i32 %r
}

define dso_local void @pbrt_image_free(ptr %img) nounwind alwaysinline {
  call void @lml_img_free(ptr %img)
  ret void
}

define dso_local float @pbrt_image_get_channel(ptr noalias captures(none) %img, i32 %x, i32 %y, i32 %c, i32 %wrap) nounwind memory(read) alwaysinline {
  %r = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 %wrap)
  ret float %r
}

define dso_local void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 %c, float %val) nounwind alwaysinline {
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 %c, float %val)
  ret void
}

define dso_local float @pbrt_image_bilerp(ptr noalias captures(none) %img, float %u, float %v, i32 %c, i32 %wrap) nounwind memory(read) alwaysinline {
  %r = call float @lml_img_bilerp_channel(ptr %img, float %u, float %v, i32 %c, i32 %wrap)
  ret float %r
}

define dso_local float @pbrt_image_bilerp_channel(ptr noalias captures(none) %img, float %u, float %v, i32 %c, i32 %wrap) nounwind memory(read) alwaysinline {
  %r = call float @lml_img_bilerp_channel(ptr %img, float %u, float %v, i32 %c, i32 %wrap)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_image_bilerp_rgb(ptr noalias captures(none) %img, float %u, float %v, i32 %wrap) nounwind memory(read) alwaysinline {
  %t = call { float, float, float } @lml_img_bilerp_rgb(ptr %img, float %u, float %v, i32 %wrap)
  %r = call %struct.Vec3f @rgb_to_vec3({ float, float, float } %t)
  ret %struct.Vec3f %r
}

define dso_local float @pbrt_aces_film(float %x) nounwind memory(none) alwaysinline {
  %r = call float @lml_aces_film(float %x)
  ret float %r
}

; ============================================================================
; OpenEXR Chromaticities Detection & ColorSpace -> Linear sRGB Conversion
; ============================================================================

define internal i1 @img_chroma_close(float %a, float %b) nounwind memory(none) {
entry:
  %eq = fcmp oeq float %a, %b
  br i1 %eq, label %yes, label %rel
yes:
  ret i1 true
rel:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ab = call float @llvm.fabs.f32(float %b)
  %bz = fcmp oeq float %ab, 0.0
  br i1 %bz, label %abs_c, label %rel_c
abs_c:
  %ok0 = fcmp olt float %ad, 0x3F50624DE0000000 ; 1e-3
  ret i1 %ok0
rel_c:
  %q = fdiv float %ad, %ab
  %ok1 = fcmp olt float %q, 0x3F50624DE0000000 ; 1e-3
  ret i1 %ok1
}

; Bounds-safe scan of an OpenEXR header for the 32-byte "chromaticities" attribute.
; Returns 0=unspecified/custom, 1=sRGB, 2=DCI-P3, 3=Rec2020, 4=ACES2065-1.
define internal i32 @exr_detect_colorspace(ptr %buf, i64 %len) nounwind memory(read) {
entry:
  %ge8 = icmp sge i64 %len, 8
  br i1 %ge8, label %hdr_loop, label %ret0
hdr_loop:
  %pos = phi i64 [ 8, %entry ], [ %next_pos, %attr_next ]
  %inb = icmp slt i64 %pos, %len
  br i1 %inb, label %chk_term, label %ret0
chk_term:
  %np = getelementptr i8, ptr %buf, i64 %pos
  %c0 = load i8, ptr %np, align 1
  %is0 = icmp eq i8 %c0, 0
  br i1 %is0, label %ret0, label %scan_name
scan_name:
  %sn_i = phi i64 [ %pos, %chk_term ], [ %sn_i1, %sn_step ]
  %sn_inb = icmp slt i64 %sn_i, %len
  br i1 %sn_inb, label %sn_step, label %ret0
sn_step:
  %sn_p = getelementptr i8, ptr %buf, i64 %sn_i
  %sn_c = load i8, ptr %sn_p, align 1
  %sn_z = icmp eq i8 %sn_c, 0
  %sn_i1 = add i64 %sn_i, 1
  br i1 %sn_z, label %scan_type_init, label %scan_name
scan_type_init:
  %nlen = sub i64 %sn_i, %pos
  br label %scan_type
scan_type:
  %st_i = phi i64 [ %sn_i1, %scan_type_init ], [ %st_i1, %st_step ]
  %st_inb = icmp slt i64 %st_i, %len
  br i1 %st_inb, label %st_step, label %ret0
st_step:
  %st_p = getelementptr i8, ptr %buf, i64 %st_i
  %st_c = load i8, ptr %st_p, align 1
  %st_z = icmp eq i8 %st_c, 0
  %st_i1 = add i64 %st_i, 1
  br i1 %st_z, label %read_sz, label %scan_type
read_sz:
  %v_off = add i64 %st_i1, 4
  %fit_s = icmp sle i64 %v_off, %len
  br i1 %fit_s, label %chk_sz, label %ret0
chk_sz:
  %szp = getelementptr i8, ptr %buf, i64 %st_i1
  %asz32 = load i32, ptr %szp, align 1
  %neg_sz = icmp slt i32 %asz32, 0
  br i1 %neg_sz, label %ret0, label %chk_v
chk_v:
  %asz = zext i32 %asz32 to i64
  %next_pos = add i64 %v_off, %asz
  %fit_v = icmp sle i64 %next_pos, %len
  br i1 %fit_v, label %chk_chroma, label %ret0
chk_chroma:
  %is_l14 = icmp eq i64 %nlen, 14
  %is_s32 = icmp eq i32 %asz32, 32
  %cand = and i1 %is_l14, %is_s32
  br i1 %cand, label %cmp_chroma, label %attr_next
cmp_chroma:
  %eq_ch = call i32 @lml_str_eq(ptr %np, ptr @s_exr_chroma)
  %is_ch = icmp ne i32 %eq_ch, 0
  br i1 %is_ch, label %match_init, label %attr_next
match_init:
  %vp = getelementptr i8, ptr %buf, i64 %v_off
  br label %match_row
match_row:
  %row = phi i64 [ 0, %match_init ], [ %row1, %match_next ]
  %row_done = icmp sge i64 %row, 4
  br i1 %row_done, label %ret0, label %match_elem
match_elem:
  %col = phi i64 [ 0, %match_row ], [ %col1, %match_col_ok ]
  %col_done = icmp sge i64 %col, 8
  br i1 %col_done, label %match_found, label %match_cmp
match_cmp:
  %fp = getelementptr float, ptr %vp, i64 %col
  %fv = load float, ptr %fp, align 1
  %rp = getelementptr [4 x [8 x float]], ptr @g_std_chroma, i64 0, i64 %row, i64 %col
  %rv = load float, ptr %rp, align 4
  %ok_c = call i1 @img_chroma_close(float %fv, float %rv)
  br i1 %ok_c, label %match_col_ok, label %match_next
match_col_ok:
  %col1 = add i64 %col, 1
  br label %match_elem
match_found:
  %id64 = add i64 %row, 1
  %id32 = trunc i64 %id64 to i32
  ret i32 %id32
match_next:
  %row1 = add i64 %row, 1
  br label %match_row
attr_next:
  br label %hdr_loop
ret0:
  ret i32 0
}

; In-place 3x3 color-space matrix conversion over contiguous pixel range [p_lo, p_hi)
define internal void @srgb_conv_range(ptr noalias captures(none) %pix, ptr noalias captures(none) %mat, i64 %p_lo, i64 %p_hi, i64 %ch64, i32 %fmt) nounwind alwaysinline {
entry:
  %empty = icmp sge i64 %p_lo, %p_hi
  br i1 %empty, label %done, label %load_mat
load_mat:
  %mp0 = getelementptr inbounds float, ptr %mat, i64 0
  %mp1 = getelementptr inbounds float, ptr %mat, i64 1
  %mp2 = getelementptr inbounds float, ptr %mat, i64 2
  %mp3 = getelementptr inbounds float, ptr %mat, i64 3
  %mp4 = getelementptr inbounds float, ptr %mat, i64 4
  %mp5 = getelementptr inbounds float, ptr %mat, i64 5
  %mp6 = getelementptr inbounds float, ptr %mat, i64 6
  %mp7 = getelementptr inbounds float, ptr %mat, i64 7
  %mp8 = getelementptr inbounds float, ptr %mat, i64 8
  %m00 = load float, ptr %mp0, align 4
  %m01 = load float, ptr %mp1, align 4
  %m02 = load float, ptr %mp2, align 4
  %m10 = load float, ptr %mp3, align 4
  %m11 = load float, ptr %mp4, align 4
  %m12 = load float, ptr %mp5, align 4
  %m20 = load float, ptr %mp6, align 4
  %m21 = load float, ptr %mp7, align 4
  %m22 = load float, ptr %mp8, align 4
  %off_start = mul nuw nsw i64 %p_lo, %ch64
  %off_end = mul nuw nsw i64 %p_hi, %ch64
  %is_f32 = icmp eq i32 %fmt, 2
  br i1 %is_f32, label %f32_loop, label %chk_f16
f32_loop:
  %foff = phi i64 [ %off_start, %load_mat ], [ %foff1, %f32_body ]
  %fd = icmp sge i64 %foff, %off_end
  br i1 %fd, label %done, label %f32_body
f32_body:
  %fp0 = getelementptr inbounds float, ptr %pix, i64 %foff
  %fp1 = getelementptr inbounds float, ptr %fp0, i64 1
  %fp2 = getelementptr inbounds float, ptr %fp0, i64 2
  %fr = load float, ptr %fp0, align 4
  %fg = load float, ptr %fp1, align 4
  %fb = load float, ptr %fp2, align 4
  %fr0 = fmul contract nsz float %m00, %fr
  %fr1 = call contract nsz float @llvm.fmuladd.f32(float %m01, float %fg, float %fr0)
  %fr2 = call contract nsz float @llvm.fmuladd.f32(float %m02, float %fb, float %fr1)
  %fg0 = fmul contract nsz float %m10, %fr
  %fg1 = call contract nsz float @llvm.fmuladd.f32(float %m11, float %fg, float %fg0)
  %fg2 = call contract nsz float @llvm.fmuladd.f32(float %m12, float %fb, float %fg1)
  %fb0 = fmul contract nsz float %m20, %fr
  %fb1 = call contract nsz float @llvm.fmuladd.f32(float %m21, float %fg, float %fb0)
  %fb2 = call contract nsz float @llvm.fmuladd.f32(float %m22, float %fb, float %fb1)
  store float %fr2, ptr %fp0, align 4
  store float %fg2, ptr %fp1, align 4
  store float %fb2, ptr %fp2, align 4
  %foff1 = add nuw nsw i64 %foff, %ch64
  br label %f32_loop
chk_f16:
  %is_f16 = icmp eq i32 %fmt, 1
  br i1 %is_f16, label %f16_loop, label %done
f16_loop:
  %hoff = phi i64 [ %off_start, %chk_f16 ], [ %hoff1, %f16_body ]
  %hd = icmp sge i64 %hoff, %off_end
  br i1 %hd, label %done, label %f16_body
f16_body:
  %hp0 = getelementptr inbounds half, ptr %pix, i64 %hoff
  %hp1 = getelementptr inbounds half, ptr %hp0, i64 1
  %hp2 = getelementptr inbounds half, ptr %hp0, i64 2
  %h0 = load half, ptr %hp0, align 2
  %h1 = load half, ptr %hp1, align 2
  %h2 = load half, ptr %hp2, align 2
  %hr = fpext half %h0 to float
  %hg = fpext half %h1 to float
  %hb = fpext half %h2 to float
  %hr0 = fmul contract nsz float %m00, %hr
  %hr1 = call contract nsz float @llvm.fmuladd.f32(float %m01, float %hg, float %hr0)
  %hr2 = call contract nsz float @llvm.fmuladd.f32(float %m02, float %hb, float %hr1)
  %hg0 = fmul contract nsz float %m10, %hr
  %hg1 = call contract nsz float @llvm.fmuladd.f32(float %m11, float %hg, float %hg0)
  %hg2 = call contract nsz float @llvm.fmuladd.f32(float %m12, float %hb, float %hg1)
  %hb0 = fmul contract nsz float %m20, %hr
  %hb1 = call contract nsz float @llvm.fmuladd.f32(float %m21, float %hg, float %hb0)
  %hb2 = call contract nsz float @llvm.fmuladd.f32(float %m22, float %hb, float %hb1)
  %o0 = fptrunc float %hr2 to half
  %o1 = fptrunc float %hg2 to half
  %o2 = fptrunc float %hb2 to half
  store half %o0, ptr %hp0, align 2
  store half %o1, ptr %hp1, align 2
  store half %o2, ptr %hp2, align 2
  %hoff1 = add nuw nsw i64 %hoff, %ch64
  br label %f16_loop
done:
  ret void
}

define internal void @srgb_conv_row_worker(i64 %y0, i64 %y1, i32 %tid, ptr %ctx) nounwind {
entry:
  %c0 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 4
  %pix = load ptr, ptr %c0, align 8
  %mat = load ptr, ptr %c1, align 8
  %w64 = load i64, ptr %c2, align 8
  %ch64 = load i64, ptr %c3, align 8
  %fmt = load i32, ptr %c4, align 4
  %p_lo = mul i64 %y0, %w64
  %p_hi = mul i64 %y1, %w64
  call void @srgb_conv_range(ptr %pix, ptr %mat, i64 %p_lo, i64 %p_hi, i64 %ch64, i32 %fmt)
  ret void
}

; Convert RGB pixels of a decoded non-sRGB image (DCI-P3=2, Rec2020=3, ACES2065-1=4)
; in-place into Linear sRGB and update img.colorspace to 1 (sRGB). No-op for sRGB/unspecified.
define dso_local void @pbrt_image_convert_to_srgb(ptr %img) nounwind {
entry:
  %ctx = alloca %struct.SrgbConvCtx, align 8
  %null_i = icmp eq ptr %img, null
  br i1 %null_i, label %done, label %chk_cs
chk_cs:
  %p0 = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 0
  %p1 = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %p2 = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %p3 = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %p5 = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 5
  %p6 = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %cs = load i32, ptr %p5, align 4
  %is_p3 = icmp eq i32 %cs, 2
  %is_r20 = icmp eq i32 %cs, 3
  %is_aces = icmp eq i32 %cs, 4
  %m0 = select i1 %is_p3, ptr @g_dcip3_to_srgb, ptr null
  %m1 = select i1 %is_r20, ptr @g_rec2020_to_srgb, ptr %m0
  %mat = select i1 %is_aces, ptr @g_aces_to_srgb, ptr %m1
  %no_conv = icmp eq ptr %mat, null
  br i1 %no_conv, label %done, label %chk_dims
chk_dims:
  %w = load i32, ptr %p0, align 4
  %h = load i32, ptr %p1, align 4
  %ch = load i32, ptr %p2, align 4
  %fmt = load i32, ptr %p3, align 4
  %pix = load ptr, ptr %p6, align 8
  %w_ok = icmp sgt i32 %w, 0
  %h_ok = icmp sgt i32 %h, 0
  %ch_ok = icmp sge i32 %ch, 3
  %px_ok = icmp ne ptr %pix, null
  %is_f32 = icmp eq i32 %fmt, 2
  %is_f16 = icmp eq i32 %fmt, 1
  %fmt_ok = or i1 %is_f32, %is_f16
  %ok0 = and i1 %w_ok, %h_ok
  %ok1 = and i1 %ch_ok, %px_ok
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %fmt_ok
  br i1 %ok, label %dispatch, label %done
dispatch:
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %ch64 = zext i32 %ch to i64
  %big = icmp sge i64 %npix, 16384
  %h_gt1 = icmp sgt i32 %h, 1
  %nt = call i32 @lml_parallel_num_threads()
  %has_mt = icmp sgt i32 %nt, 1
  %par0 = and i1 %big, %h_gt1
  %do_par = and i1 %par0, %has_mt
  br i1 %do_par, label %run_par, label %run_ser
run_par:
  %cp0 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 0
  %cp1 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 1
  %cp2 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 2
  %cp3 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 3
  %cp4 = getelementptr %struct.SrgbConvCtx, ptr %ctx, i64 0, i32 4
  store ptr %pix, ptr %cp0, align 8
  store ptr %mat, ptr %cp1, align 8
  store i64 %w64, ptr %cp2, align 8
  store i64 %ch64, ptr %cp3, align 8
  store i32 %fmt, ptr %cp4, align 4
  %chunk0 = udiv i64 4096, %w64
  %chunk_z = icmp eq i64 %chunk0, 0
  %chunk = select i1 %chunk_z, i64 1, i64 %chunk0
  call void @lml_parallel_for(i64 0, i64 %h64, i64 %chunk, ptr @srgb_conv_row_worker, ptr %ctx)
  br label %mark_srgb
run_ser:
  call void @srgb_conv_range(ptr %pix, ptr %mat, i64 0, i64 %npix, i64 %ch64, i32 %fmt)
  br label %mark_srgb
mark_srgb:
  store i32 1, ptr %p5, align 4
  br label %done
done:
  ret void
}

; ============================================================================
; Auto-Dispatch Image Read / Write (EXR + PNG, QOI, PFM, HDR)
; ============================================================================

define dso_local i32 @pbrt_image_read(ptr %path, ptr %out_img) nounwind {
entry:
  %flen = alloca i64, align 8
  %p_null = icmp eq ptr %path, null
  %o_null = icmp eq ptr %out_img, null
  %bad_in = or i1 %p_null, %o_null
  br i1 %bad_in, label %fail, label %do_read
do_read:
  call void @pbrt_ensure_io_hooks()
  %buf = call ptr @lml_fs_read_file_alloc(ptr %path, ptr %flen)
  %null_b = icmp eq ptr %buf, null
  br i1 %null_b, label %fail, label %sniff
sniff:
  %len = load i64, ptr %flen, align 8
  %ge4 = icmp sge i64 %len, 4
  br i1 %ge4, label %chk_exr, label %fail_free
chk_exr:
  %b0 = load i8, ptr %buf, align 1
  %p1 = getelementptr i8, ptr %buf, i64 1
  %p2 = getelementptr i8, ptr %buf, i64 2
  %p3 = getelementptr i8, ptr %buf, i64 3
  %b1 = load i8, ptr %p1, align 1
  %b2 = load i8, ptr %p2, align 1
  %b3 = load i8, ptr %p3, align 1
  ; OpenEXR magic: 0x76 0x2F 0x31 0x01
  %ex0 = icmp eq i8 %b0, 118
  %ex1 = icmp eq i8 %b1, 47
  %ex2 = icmp eq i8 %b2, 49
  %ex3 = icmp eq i8 %b3, 1
  %ea = and i1 %ex0, %ex1
  %eb = and i1 %ex2, %ex3
  %is_exr = and i1 %ea, %eb
  br i1 %is_exr, label %do_exr, label %do_img
do_exr:
  %r_exr = call i32 @lml_exr_decode(ptr %buf, i64 %len, ptr %out_img)
  %exr_ok = icmp ne i32 %r_exr, 0
  br i1 %exr_ok, label %exr_cs, label %exr_done
exr_cs:
  %cs_id = call i32 @exr_detect_colorspace(ptr %buf, i64 %len)
  %cs_p = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 5
  store i32 %cs_id, ptr %cs_p, align 4
  br label %exr_done
exr_done:
  call void @lml_free(ptr %buf)
  ret i32 %r_exr
do_img:
  %r_img = call i32 @lml_img_decode(ptr %buf, i64 %len, ptr %out_img)
  call void @lml_free(ptr %buf)
  ret i32 %r_img
fail_free:
  call void @lml_free(ptr %buf)
  br label %fail
fail:
  ret i32 0
}

define dso_local i32 @pbrt_image_write(ptr %path, ptr %img) nounwind {
entry:
  %out_buf = alloca ptr, align 8
  %out_len = alloca i64, align 8
  %p_null = icmp eq ptr %path, null
  %i_null = icmp eq ptr %img, null
  %bad_in = or i1 %p_null, %i_null
  br i1 %bad_in, label %fail, label %go
go:
  call void @pbrt_ensure_io_hooks()
  store ptr null, ptr %out_buf, align 8
  store i64 0, ptr %out_len, align 8
  %plen_32 = call i32 @lml_str_len(ptr %path)
  %plen = zext i32 %plen_32 to i64
  %ge4 = icmp sge i64 %plen, 4
  br i1 %ge4, label %chk_ext, label %fail
chk_ext:
  %eoff = sub i64 %plen, 4
  %ext = getelementptr i8, ptr %path, i64 %eoff

  %is_exr = call i32 @lml_str_eq_icase(ptr %ext, ptr @s_ext_exr)
  %b_exr = icmp ne i32 %is_exr, 0
  br i1 %b_exr, label %do_exr, label %c_png
do_exr:
  %ok_exr = call i32 @lml_exr_encode(ptr %img, ptr %out_buf, ptr %out_len)
  br label %flush

c_png:
  %is_png = call i32 @lml_str_eq_icase(ptr %ext, ptr @s_ext_png)
  %b_png = icmp ne i32 %is_png, 0
  br i1 %b_png, label %do_png, label %c_qoi
do_png:
  %ok_png = call i32 @lml_img_encode(ptr %img, i32 0, ptr %out_buf, ptr %out_len)
  br label %flush

c_qoi:
  %is_qoi = call i32 @lml_str_eq_icase(ptr %ext, ptr @s_ext_qoi)
  %b_qoi = icmp ne i32 %is_qoi, 0
  br i1 %b_qoi, label %do_qoi, label %c_pfm
do_qoi:
  %ok_qoi = call i32 @lml_img_encode(ptr %img, i32 1, ptr %out_buf, ptr %out_len)
  br label %flush

c_pfm:
  %is_pfm = call i32 @lml_str_eq_icase(ptr %ext, ptr @s_ext_pfm)
  %b_pfm = icmp ne i32 %is_pfm, 0
  br i1 %b_pfm, label %do_pfm, label %c_hdr
do_pfm:
  %ok_pfm = call i32 @lml_img_encode(ptr %img, i32 2, ptr %out_buf, ptr %out_len)
  br label %flush

c_hdr:
  %is_hdr = call i32 @lml_str_eq_icase(ptr %ext, ptr @s_ext_hdr)
  %b_hdr = icmp ne i32 %is_hdr, 0
  br i1 %b_hdr, label %do_hdr, label %fail
do_hdr:
  %ok_hdr = call i32 @lml_img_encode(ptr %img, i32 3, ptr %out_buf, ptr %out_len)
  br label %flush

flush:
  %enc_ok = phi i32 [ %ok_exr, %do_exr ], [ %ok_png, %do_png ], [ %ok_qoi, %do_qoi ], [ %ok_pfm, %do_pfm ], [ %ok_hdr, %do_hdr ]
  %eok = icmp ne i32 %enc_ok, 0
  br i1 %eok, label %write_disk, label %fail
write_disk:
  %buf = load ptr, ptr %out_buf, align 8
  %len = load i64, ptr %out_len, align 8
  %wok = call i32 @pbrt_write_entire_file(ptr %path, ptr %buf, i64 %len)
  call void @lml_free(ptr %buf)
  ret i32 %wok
fail:
  ret i32 0
}

; ============================================================================
; MIPMap Forwarding Shims (via lml-ext/imgproc)
; ============================================================================

; Image::FloatResizeUp: separable, normalized four-tap WindowedSinc with
; radius = tau = 2. LML's generic NPOT resize uses bilinear interpolation.
%ResizeTap = type { i32, <4 x float> }
%ResizeCtx = type { ptr, ptr, ptr, ptr, i64, i64, i32 }

declare float @lml_sinf(float) nounwind memory(none)
declare double @llvm.floor.f64(double)
declare float @llvm.maxnum.f32(float, float)
declare i32 @llvm.ctlz.i32(i32, i1)
declare ptr @lml_alloc(i64)
declare i32 @lml_img_validate(ptr captures(address_is_null)) nounwind memory(argmem: read)

define internal float @resize_sinc(float %x) nounwind memory(none) {
entry:
  %p = fmul float %x, 0x400921FB60000000
  %sq = fmul float %p, %p
  %test = fsub float 1.0, %sq
  %small = fcmp oeq float %test, 1.0
  br i1 %small, label %one, label %eval
one:
  ret float 1.0
eval:
  %sin = call float @lml_sinf(float %p)
  %v = fdiv float %sin, %p
  ret float %v
}

define internal %ResizeTap @resize_tap(i64 %i, i32 %old, i32 %new) nounwind memory(none) {
entry:
  ; Preserve v4's FP32 centers for ordinary images. Above 2^23, a float
  ; can lose the half texel or round the final center past the last row.
  ; Keep coordinates in double in that case, never the filter weights.
  %x = uitofp i64 %i to double
  %a = fadd double %x, 0.5
  %b = uitofp i32 %old to double
  %c = uitofp i32 %new to double
  %scaled = fmul double %a, %b
  %exact = fdiv double %scaled, %c
  %rounded = fptrunc double %exact to float
  %ordinary = fpext float %rounded to double
  %wide = icmp ugt i32 %new, 8388608
  %center = select i1 %wide, double %exact, double %ordinary
  %shift = fsub double %center, 1.5
  %start = call double @llvm.floor.f64(double %shift)
  %first = fptosi double %start to i32
  br label %tap
tap:
  %k = phi i32 [ 0, %entry ], [ %next, %store ]
  %sum = phi float [ 0.0, %entry ], [ %total, %store ]
  %weights = phi <4 x float> [ poison, %entry ], [ %values, %store ]
  %pixel = add i32 %first, %k
  %pos = sitofp i32 %pixel to double
  %offset = fadd double %pos, 0.5
  %delta = fsub double %offset, %center
  %distance = fptrunc double %delta to float
  %d = call float @llvm.fabs.f32(float %distance)
  %inside = fcmp ole float %d, 2.0
  br i1 %inside, label %filter, label %store
filter:
  %half = fmul float %d, 0.5
  %s1 = call float @resize_sinc(float %d)
  %s2 = call float @resize_sinc(float %half)
  %w = fmul float %s1, %s2
  br label %store
store:
  %weight = phi float [ %w, %filter ], [ 0.0, %tap ]
  %total = fadd float %sum, %weight
  %values = insertelement <4 x float> %weights, float %weight, i32 %k
  %next = add i32 %k, 1
  %more = icmp ult i32 %next, 4
  br i1 %more, label %tap, label %finish
finish:
  %inv = fdiv float 1.0, %total
  %lane = insertelement <4 x float> poison, float %inv, i32 0
  %factor = shufflevector <4 x float> %lane, <4 x float> poison, <4 x i32> zeroinitializer
  %norm = fmul <4 x float> %values, %factor
  %r0 = insertvalue %ResizeTap poison, i32 %first, 0
  %r = insertvalue %ResizeTap %r0, <4 x float> %norm, 1
  ret %ResizeTap %r
}

; Two extra source rows on either side let the horizontal pass resolve
; both coordinates together, including octahedral wrapping at a corner.
define internal void @resize_x(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %args = load %ResizeCtx, ptr %ctx, align 8
  %src = extractvalue %ResizeCtx %args, 0
  %taps = extractvalue %ResizeCtx %args, 1
  %tmp = extractvalue %ResizeCtx %args, 2
  %width = extractvalue %ResizeCtx %args, 4
  %channels = extractvalue %ResizeCtx %args, 5
  %wrap = extractvalue %ResizeCtx %args, 6
  %rgb = icmp eq i64 %channels, 3
  %rgba = icmp eq i64 %channels, 4
  %packed = or i1 %rgb, %rgba
  br label %row
row:
  %y = phi i64 [ %lo, %entry ], [ %yn, %endrow ]
  %in = icmp ult i64 %y, %hi
  br i1 %in, label %begin, label %done
begin:
  %y32 = trunc i64 %y to i32
  %sy = sub i32 %y32, 2
  %base = mul i64 %y, %width
  br label %col
col:
  %x = phi i64 [ 0, %begin ], [ %xn, %endcol ]
  %tp = getelementptr %ResizeTap, ptr %taps, i64 %x
  %tap = load %ResizeTap, ptr %tp, align 4
  %first = extractvalue %ResizeTap %tap, 0
  %w = extractvalue %ResizeTap %tap, 1
  %idx = add i64 %base, %x
  %off = mul i64 %idx, %channels
  br i1 %packed, label %color, label %channel
; Remap once per tap, not once per channel. Each lane keeps the scalar
; multiply/add order, sRGB decoding and linear alpha. The gathered fourth
; lane for RGB must not overwrite the next pixel (or the end of the row).
color:
  %k = phi i32 [ 0, %col ], [ %kn, %color ]
  %acc = phi <4 x float> [ zeroinitializer, %col ], [ %result, %color ]
  %px = add i32 %first, %k
  %texel = call <4 x float> @lml_img_get_channels_rgba(ptr %src, i32 %px, i32 %sy, i32 %wrap)
  %wk = extractelement <4 x float> %w, i32 %k
  %one = insertelement <4 x float> poison, float %wk, i32 0
  %weights = shufflevector <4 x float> %one, <4 x float> poison, <4 x i32> zeroinitializer
  %prod = fmul <4 x float> %texel, %weights
  %result = fadd <4 x float> %acc, %prod
  %kn = add i32 %k, 1
  %again = icmp ult i32 %kn, 4
  br i1 %again, label %color, label %store_color
store_color:
  %out = getelementptr float, ptr %tmp, i64 %off
  br i1 %rgba, label %store_rgba, label %store_rgb
store_rgba:
  store <4 x float> %result, ptr %out, align 4
  br label %endcol
store_rgb:
  %three = shufflevector <4 x float> %result, <4 x float> poison, <3 x i32> <i32 0, i32 1, i32 2>
  store <3 x float> %three, ptr %out, align 4
  br label %endcol
channel:
  %c = phi i64 [ 0, %col ], [ %cn, %save ]
  %c32 = trunc i64 %c to i32
  br label %filter
filter:
  %j = phi i32 [ 0, %channel ], [ %jn, %filter ]
  %sum = phi float [ 0.0, %channel ], [ %total, %filter ]
  %sx = add i32 %first, %j
  %v = call float @lml_img_get_channel(ptr %src, i32 %sx, i32 %sy, i32 %c32, i32 %wrap)
  %weight = extractelement <4 x float> %w, i32 %j
  %term = fmul float %v, %weight
  %total = fadd float %sum, %term
  %jn = add i32 %j, 1
  %more = icmp ult i32 %jn, 4
  br i1 %more, label %filter, label %save
save:
  %dst = add i64 %off, %c
  %p = getelementptr float, ptr %tmp, i64 %dst
  store float %total, ptr %p, align 4
  %cn = add i64 %c, 1
  %mc = icmp ult i64 %cn, %channels
  br i1 %mc, label %channel, label %endcol
endcol:
  %xn = add i64 %x, 1
  %mx = icmp ult i64 %xn, %width
  br i1 %mx, label %col, label %endrow
endrow:
  %yn = add i64 %y, 1
  br label %row
done:
  ret void
}

define internal void @resize_y(i64 %lo, i64 %hi, i32 %tid, ptr %ctx) nounwind {
entry:
  %args = load %ResizeCtx, ptr %ctx, align 8
  %src = extractvalue %ResizeCtx %args, 0
  %tmp = extractvalue %ResizeCtx %args, 2
  %dst = extractvalue %ResizeCtx %args, 3
  %width = extractvalue %ResizeCtx %args, 4
  %channels = extractvalue %ResizeCtx %args, 5
  %stride = mul i64 %width, %channels
  %hp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 1
  %old = load i32, ptr %hp, align 4
  %out = load %struct.LmlImage, ptr %dst, align 8
  %height = extractvalue %struct.LmlImage %out, 1
  %pixels = extractvalue %struct.LmlImage %out, 6
  br label %row
row:
  %y = phi i64 [ %lo, %entry ], [ %yn, %endrow ]
  %in = icmp ult i64 %y, %hi
  br i1 %in, label %begin, label %done
begin:
  %tap = call %ResizeTap @resize_tap(i64 %y, i32 %old, i32 %height)
  %first = extractvalue %ResizeTap %tap, 0
  %w = extractvalue %ResizeTap %tap, 1
  %start = add i32 %first, 2
  %row0 = zext i32 %start to i64
  %off = mul i64 %row0, %stride
  %dest = mul i64 %y, %stride
  br label %col
col:
  %i = phi i64 [ 0, %begin ], [ %next, %save ]
  %p = add i64 %off, %i
  br label %filter
filter:
  %j = phi i64 [ 0, %col ], [ %jn, %filter ]
  %sum = phi float [ 0.0, %col ], [ %total, %filter ]
  %delta = mul i64 %j, %stride
  %idx = add i64 %p, %delta
  %sp = getelementptr float, ptr %tmp, i64 %idx
  %v = load float, ptr %sp, align 4
  %weight = extractelement <4 x float> %w, i64 %j
  %term = fmul float %v, %weight
  %total = fadd float %sum, %term
  %jn = add i64 %j, 1
  %more = icmp ult i64 %jn, 4
  br i1 %more, label %filter, label %save
save:
  %value = call float @llvm.maxnum.f32(float 0.0, float %total)
  %di = add i64 %dest, %i
  %dp = getelementptr float, ptr %pixels, i64 %di
  store float %value, ptr %dp, align 4
  %next = add i64 %i, 1
  %mx = icmp ult i64 %next, %stride
  br i1 %mx, label %col, label %endrow
endrow:
  %yn = add i64 %y, 1
  br label %row
done:
  ret void
}

define internal i32 @resize_npot(ptr %src, i32 %wrap, ptr %dst) nounwind {
entry:
  %tmp = alloca %struct.LmlImage, align 8
  %ctx = alloca %ResizeCtx, align 8
  %valid = call i32 @lml_img_validate(ptr %src)
  %input = load %struct.LmlImage, ptr %src, align 8
  %w = extractvalue %struct.LmlImage %input, 0
  %h = extractvalue %struct.LmlImage %input, 1
  %ch = extractvalue %struct.LmlImage %input, 2
  %cs = extractvalue %struct.LmlImage %input, 5
  %ok = icmp ne i32 %valid, 0
  %wok = icmp ule i32 %w, 1073741824
  %hok = icmp ule i32 %h, 1073741824
  %dims = and i1 %wok, %hok
  %safe = and i1 %ok, %dims
  br i1 %safe, label %size, label %fail
size:
  %wm = sub i32 %w, 1
  %hm = sub i32 %h, 1
  %cw = call i32 @llvm.ctlz.i32(i32 %wm, i1 false)
  %chz = call i32 @llvm.ctlz.i32(i32 %hm, i1 false)
  %lw = sub i32 32, %cw
  %lh = sub i32 32, %chz
  %pw = shl i32 1, %lw
  %ph = shl i32 1, %lh
  %width = zext i32 %pw to i64
  %height = zext i32 %ph to i64
  %area = mul i64 %width, %height
  %fits = icmp ule i64 %area, 1073741824
  br i1 %fits, label %alloc, label %fail
alloc:
  %rows = add i32 %h, 4
  %a = call i32 @lml_img_init(ptr %tmp, i32 %pw, i32 %rows, i32 %ch, i32 2, i32 0)
  %ta = icmp ne i32 %a, 0
  br i1 %ta, label %alloc_taps, label %fail
alloc_taps:
  %bytes = mul i64 %width, ptrtoint (ptr getelementptr (%ResizeTap, ptr null, i64 1) to i64)
  %taps = call ptr @lml_alloc(i64 %bytes)
  %null = icmp eq ptr %taps, null
  br i1 %null, label %free_tmp, label %alloc_out
alloc_out:
  %b = call i32 @lml_img_init(ptr %dst, i32 %pw, i32 %ph, i32 %ch, i32 2, i32 0)
  %tb = icmp ne i32 %b, 0
  br i1 %tb, label %weights, label %free_taps
weights:
  %x = phi i64 [ 0, %alloc_out ], [ %next, %weights ]
  %wt = call %ResizeTap @resize_tap(i64 %x, i32 %w, i32 %pw)
  %pt = getelementptr %ResizeTap, ptr %taps, i64 %x
  store %ResizeTap %wt, ptr %pt, align 4
  %next = add i64 %x, 1
  %more = icmp ult i64 %next, %width
  br i1 %more, label %weights, label %run
run:
  %cp = getelementptr %struct.LmlImage, ptr %dst, i64 0, i32 5
  store i32 %cs, ptr %cp, align 4
  %tp = getelementptr %struct.LmlImage, ptr %tmp, i64 0, i32 6
  %buf = load ptr, ptr %tp, align 8
  %n = zext i32 %ch to i64
  %nr = zext i32 %rows to i64
  %c0 = insertvalue %ResizeCtx poison, ptr %src, 0
  %c1 = insertvalue %ResizeCtx %c0, ptr %taps, 1
  %c2 = insertvalue %ResizeCtx %c1, ptr %buf, 2
  %c3 = insertvalue %ResizeCtx %c2, ptr %dst, 3
  %c4 = insertvalue %ResizeCtx %c3, i64 %width, 4
  %c5 = insertvalue %ResizeCtx %c4, i64 %n, 5
  %c6 = insertvalue %ResizeCtx %c5, i32 %wrap, 6
  store %ResizeCtx %c6, ptr %ctx, align 8
  call void @lml_parallel_for(i64 0, i64 %nr, i64 16, ptr @resize_x, ptr %ctx)
  call void @lml_parallel_for(i64 0, i64 %height, i64 16, ptr @resize_y, ptr %ctx)
  br label %free_taps
free_taps:
  call void @lml_free(ptr %taps)
  br label %free_tmp
free_tmp:
  %res = phi i32 [ 0, %alloc_taps ], [ %b, %free_taps ]
  call void @lml_img_free(ptr %tmp)
  ret i32 %res
fail:
  ret i32 0
}

define dso_local i32 @pbrt_mipmap_init(ptr %mm, ptr %src, i32 %wrap, i32 %filter_mode, float %max_aniso) nounwind {
entry:
  %linear = alloca %struct.LmlImage, align 8
  %encoded = alloca %struct.LmlImage, align 8
  call void @pbrt_ensure_io_hooks()
  %no_src = icmp eq ptr %src, null
  %no_dst = icmp eq ptr %mm, null
  %missing = or i1 %no_src, %no_dst
  br i1 %missing, label %direct, label %format
format:
  %fp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 3
  %fmt = load i32, ptr %fp, align 4
  %u8 = icmp eq i32 %fmt, 0
  %w = load i32, ptr %src, align 4
  %hp = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 1
  %h = load i32, ptr %hp, align 4
  %wm = sub i32 %w, 1
  %hm = sub i32 %h, 1
  %xbits = and i32 %w, %wm
  %ybits = and i32 %h, %hm
  %bits = or i32 %xbits, %ybits
  %npot = icmp ne i32 %bits, 0
  %prepare = or i1 %npot, %u8
  br i1 %prepare, label %init, label %direct
direct:
  ; The library already builds Half and Float pyramids in linear FP32.
  %r = call i32 @lml_mipmap_init(ptr %mm, ptr %src, i32 %wrap, i32 %filter_mode, float %max_aniso)
  ret i32 %r

init:
  ; As in Image::GeneratePyramid, no rounded texel may feed the next
  ; reduction. Force the FP32 path, then encode only the finished levels.
  store %struct.LmlMIPMap zeroinitializer, ptr %mm, align 8
  br i1 %npot, label %resize, label %decode
resize:
  %resized = call i32 @resize_npot(ptr %src, i32 %wrap, ptr %linear)
  br label %check
decode:
  %converted_src = call i32 @lml_img_convert_format(ptr %src, i32 2, i32 0, ptr %linear)
  br label %check
check:
  %decoded = phi i32 [ %resized, %resize ], [ %converted_src, %decode ]
  %valid = icmp ne i32 %decoded, 0
  br i1 %valid, label %build, label %fail
build:
  %built = call i32 @lml_mipmap_init(ptr %mm, ptr %linear, i32 %wrap, i32 %filter_mode, float %max_aniso)
  call void @lml_img_free(ptr %linear)
  %ok = icmp ne i32 %built, 0
  br i1 %ok, label %storage, label %fail
storage:
  %fp32 = icmp eq i32 %fmt, 2
  br i1 %fp32, label %done, label %levels
levels:
  %ep = getelementptr %struct.LmlImage, ptr %src, i64 0, i32 4
  %enc = load i32, ptr %ep, align 4
  %count = load i32, ptr %mm, align 4
  %lp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 4
  %images = load ptr, ptr %lp, align 8
  ; Only the unchanged base can use the converter's byte-copy path.
  ; Compare width, height AND channels: the builder can resample NPOT
  ; images or strip opaque alpha. The copy must outlive the caller's image.
  %src_whc = load <3 x i32>, ptr %src, align 4
  %dst_whc = load <3 x i32>, ptr %images, align 4
  %same = icmp eq <3 x i32> %src_whc, %dst_whc
  %unchanged = call i1 @llvm.vector.reduce.and.v3i1(<3 x i1> %same)
  br label %encode
encode:
  %i = phi i32 [ 0, %levels ], [ %next, %replace ]
  %level = getelementptr %struct.LmlImage, ptr %images, i32 %i
  %base = icmp eq i32 %i, 0
  %copy = and i1 %base, %unchanged
  %input = select i1 %copy, ptr %src, ptr %level
  %converted = call i32 @lml_img_convert_format(ptr %input, i32 %fmt, i32 %enc, ptr %encoded)
  %success = icmp ne i32 %converted, 0
  br i1 %success, label %replace, label %cleanup
replace:
  call void @lml_img_free(ptr %level)
  %image = load %struct.LmlImage, ptr %encoded, align 8
  store %struct.LmlImage %image, ptr %level, align 8
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %count
  br i1 %more, label %encode, label %done
done:
  ret i32 1
cleanup:
  call void @lml_mipmap_free(ptr %mm)
  br label %fail
fail:
  ret i32 0
}

define dso_local void @pbrt_mipmap_free(ptr %mm) nounwind alwaysinline {
  call void @lml_mipmap_free(ptr %mm)
  ret void
}

declare float @llvm.maximum.f32(float, float)

; PBRT measures isotropic footprints in normalized UV, using Levels()-1
; for *both* axes. LML measures them in texels. Giving each axis the same
; maximum component selects the longer side of a rectangular pyramid.
; Preserve the full Jacobian for EWA, and LML's null/NaN fallback.
define internal <4 x float> @pbrt_mip_footprint(ptr captures(none) %mm, float %sx, float %tx, float %sy, float %ty) nounwind memory(read) alwaysinline {
entry:
  %null = icmp eq ptr %mm, null
  br i1 %null, label %original, label %mode
mode:
  %fp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 2
  %filter = load i32, ptr %fp, align 4
  %ewa = icmp eq i32 %filter, 3
  br i1 %ewa, label %original, label %isotropic
original:
  %a = insertelement <4 x float> poison, float %sx, i32 0
  %b = insertelement <4 x float> %a, float %tx, i32 1
  %c = insertelement <4 x float> %b, float %sy, i32 2
  %d = insertelement <4 x float> %c, float %ty, i32 3
  ret <4 x float> %d
isotropic:
  %asx = call float @llvm.fabs.f32(float %sx)
  %atx = call float @llvm.fabs.f32(float %tx)
  %asy = call float @llvm.fabs.f32(float %sy)
  %aty = call float @llvm.fabs.f32(float %ty)
  %x = call float @llvm.maximum.f32(float %asx, float %atx)
  %y = call float @llvm.maximum.f32(float %asy, float %aty)
  %m = call float @llvm.maximum.f32(float %x, float %y)
  %tri = icmp eq i32 %filter, 2
  br i1 %tri, label %trilinear, label %pack
trilinear:
  ; v4 MIPMap::Filter does not interpolate between levels 0 and 1.
  ; LOD < 1 iff max(abs(dst)) * 2^(Levels()-1) < 1.
  %nl = load i32, ptr %mm, align 4
  %exp = add i32 %nl, 126
  %bits = shl i32 %exp, 23
  %side = bitcast i32 %bits to float
  %span = fmul float %m, %side
  %base = fcmp olt float %span, 1.0
  %tm = select i1 %base, float 0.0, float %m
  br label %pack
pack:
  %width = phi float [ %m, %isotropic ], [ %tm, %trilinear ]
  %u = insertelement <4 x float> zeroinitializer, float %width, i32 0
  %uv = insertelement <4 x float> %u, float %width, i32 1
  ret <4 x float> %uv
}

define dso_local %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr noalias captures(none) %mm, float %s, float %t, float %dsdx, float %dtdx, float %dsdy, float %dtdy) nounwind memory(read) alwaysinline {
  %diff = call <4 x float> @pbrt_mip_footprint(ptr %mm, float %dsdx, float %dtdx, float %dsdy, float %dtdy)
  %d0 = extractelement <4 x float> %diff, i32 0
  %d1 = extractelement <4 x float> %diff, i32 1
  %d2 = extractelement <4 x float> %diff, i32 2
  %d3 = extractelement <4 x float> %diff, i32 3
  %c = call { float, float, float } @lml_mipmap_lookup_rgb(ptr %mm, float %s, float %t, float %d0, float %d1, float %d2, float %d3)
  %r = call %struct.Vec3f @rgb_to_vec3({ float, float, float } %c)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_mipmap_lookup_ewa(ptr noalias captures(none) %mm, float %s, float %t, float %dsdx, float %dtdx, float %dsdy, float %dtdy) nounwind memory(read) alwaysinline {
  %c = call { float, float, float } @lml_mipmap_lookup_ewa(ptr %mm, float %s, float %t, float %dsdx, float %dtdx, float %dsdy, float %dtdy)
  %r = call %struct.Vec3f @rgb_to_vec3({ float, float, float } %c)
  ret %struct.Vec3f %r
}

define dso_local float @pbrt_mipmap_lookup_float(ptr noalias captures(none) %mm, float %u, float %v, float %du0, float %dv0, float %du1, float %dv1) nounwind memory(read) alwaysinline {
  %diff = call <4 x float> @pbrt_mip_footprint(ptr %mm, float %du0, float %dv0, float %du1, float %dv1)
  %d0 = extractelement <4 x float> %diff, i32 0
  %d1 = extractelement <4 x float> %diff, i32 1
  %d2 = extractelement <4 x float> %diff, i32 2
  %d3 = extractelement <4 x float> %diff, i32 3
  %r = call float @lml_mipmap_lookup_float(ptr %mm, float %u, float %v, float %d0, float %d1, float %d2, float %d3)
  ret float %r
}

; ============================================================================
; OpenEXR Forwarding Shims (via lml-ext/exr)
; ============================================================================

define dso_local void @pbrt_exr_set_render_time(float %sec) nounwind alwaysinline {
  call void @lml_exr_set_render_time(float %sec)
  ret void
}

define dso_local i32 @pbrt_exr_decode(ptr %buf, i64 %len, ptr %out_img) nounwind {
entry:
  call void @pbrt_ensure_io_hooks()
  %r = call i32 @lml_exr_decode(ptr %buf, i64 %len, ptr %out_img)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %set_cs, label %done
set_cs:
  %cs_id = call i32 @exr_detect_colorspace(ptr %buf, i64 %len)
  %cs_p = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 5
  store i32 %cs_id, ptr %cs_p, align 4
  br label %done
done:
  ret i32 %r
}

define dso_local i32 @pbrt_exr_encode(ptr %img, ptr %out_buf, ptr %out_len) nounwind {
entry:
  call void @pbrt_ensure_io_hooks()
  %r = call i32 @lml_exr_encode(ptr %img, ptr %out_buf, ptr %out_len)
  ret i32 %r
}

define dso_local i32 @pbrt_exr_lines_per_block(i32 %comp) nounwind memory(none) alwaysinline {
  %r = call i32 @lml_exr_lines_per_block(i32 %comp)
  ret i32 %r
}

define dso_local i32 @pbrt_exr_huf_decompress(ptr %src, i64 %src_len, ptr %dst_u16, i64 %dst_count) nounwind alwaysinline {
  %r = call i32 @lml_exr_huf_decompress(ptr %src, i64 %src_len, ptr %dst_u16, i64 %dst_count)
  ret i32 %r
}

define dso_local void @pbrt_exr_wav2d_decode(ptr %buf, i64 %i0, i32 %nx, i32 %ox, i32 %ny, i32 %oy, i16 %mx) nounwind alwaysinline {
  call void @lml_exr_wav2d_decode(ptr %buf, i64 %i0, i32 %nx, i32 %ox, i32 %ny, i32 %oy, i16 %mx)
  ret void
}

define dso_local i32 @pbrt_exr_piz_decompress(ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %ch_types, i32 %n_ch, i32 %width, i32 %height) nounwind alwaysinline {
  %r = call i32 @lml_exr_piz_decompress(ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %ch_types, i32 %n_ch, i32 %width, i32 %height)
  ret i32 %r
}

define dso_local i32 @pbrt_exr_pxr24_decompress(ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %ch_types, i32 %n_ch, i32 %width, i32 %height) nounwind alwaysinline {
  %r = call i32 @lml_exr_pxr24_decompress(ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %ch_types, i32 %n_ch, i32 %width, i32 %height)
  ret i32 %r
}

define dso_local i16 @pbrt_exr_dwa_to_linear(i16 %h) nounwind alwaysinline {
  %r = call i16 @lml_exr_dwa_to_linear(i16 %h)
  ret i16 %r
}

define dso_local void @pbrt_exr_dwa_idct8x8(ptr %data, i32 %zeroed_rows) nounwind alwaysinline {
  call void @lml_exr_dwa_idct8x8(ptr %data, i32 %zeroed_rows)
  ret void
}

define dso_local i32 @pbrt_exr_dwa_decompress(ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %channels, i32 %n_ch, i32 %width, i32 %height) nounwind alwaysinline {
  %r = call i32 @lml_exr_dwa_decompress(ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %channels, i32 %n_ch, i32 %width, i32 %height)
  ret i32 %r
}

define dso_local i32 @pbrt_exr_decompress_block(i32 %comp, ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %channels, i32 %n_ch, i32 %width, i32 %height) nounwind alwaysinline {
  %r = call i32 @lml_exr_decompress_block(i32 %comp, ptr %src, i64 %src_len, ptr %dst, i64 %dst_len, ptr %channels, i32 %n_ch, i32 %width, i32 %height)
  ret i32 %r
}

define dso_local i32 @pbrt_exr_decode_raw(ptr %buf, i64 %len, ptr %out_w, ptr %out_h, ptr %out_nch, ptr %out_fmt, ptr %out_pixels_f32) nounwind {
entry:
  call void @pbrt_ensure_io_hooks()
  %r = call i32 @lml_exr_decode_raw(ptr %buf, i64 %len, ptr %out_w, ptr %out_h, ptr %out_nch, ptr %out_fmt, ptr %out_pixels_f32)
  ret i32 %r
}

; ============================================================================
; PLY Mesh Forwarding Shims (via lml-ext/ply)
; ============================================================================

define dso_local void @pbrt_trimesh_free(ptr %m) nounwind alwaysinline {
  call void @lml_ply_free(ptr %m)
  ret void
}

define dso_local i32 @pbrt_ply_read(ptr %path, ptr %out_mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_file(ptr %path, ptr %out_mesh)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_write_binary(ptr %path, ptr %mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_write_file(ptr %path, ptr %mesh)
  ret i32 %r
}

define dso_local void @pbrt_ply_free(ptr %m) nounwind alwaysinline {
  call void @lml_ply_free(ptr %m)
  ret void
}

define dso_local i32 @pbrt_ply_read_buf(ptr %data, i64 %len, ptr %out_mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_buf(ptr %data, i64 %len, ptr %out_mesh)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_read_file(ptr %path, ptr %out_mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_file(ptr %path, ptr %out_mesh)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_write_file(ptr %path, ptr %mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_write_file(ptr %path, ptr %mesh)
  ret i32 %r
}
