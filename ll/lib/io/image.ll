; lib/io/image.ll -- PBRT I/O dispatch, thread-safe parallel hook wiring, and
; forwarding shims to lml/fs, lml-ext/img, lml-ext/exr, lml-ext/imgproc, and lml-ext/ply.

%struct.Vec3f = type { float, float, float }
%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LmlMIPMap = type { i32, i32, i32, float, ptr }
%struct.SrgbConvCtx = type { ptr, ptr, i64, i64, i32 }

; Core / FS / Thread
declare ptr @lml_alloc(i64)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare float @llvm.floor.f32(float)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr)
declare ptr @lml_fs_read_file_alloc(ptr, ptr)
declare i32 @lml_fs_write_file_direct_status(ptr, ptr, i64)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare i32 @lml_parallel_num_threads()
declare void @lml_thread_yield()
declare float @llvm.fabs.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @pbrt_cpu_logf(float) nounwind memory(none)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)

; lml-ext/img
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @lml_img_decode(ptr, i64, ptr)
declare i32 @pbrt_texture_decode(ptr, i64, ptr, i32, ptr, ptr)
declare i32 @lml_img_encode(ptr, i32, ptr, ptr)

; lml-ext/exr
declare void @lml_exr_set_global_parallel_hooks(ptr, ptr, ptr)
declare void @lml_exr_set_default_render_time_sec(float)
%struct.LmlExrMetadata = type { i32, i32, [4 x i32], [4 x i32], [8 x float], float, i32, float }
declare i32 @lml_exr_read_transforms(ptr, i64, ptr, ptr)
declare i32 @lml_exr_decode_with_metadata(ptr, i64, ptr, ptr)
declare i32 @lml_exr_decode(ptr, i64, ptr)
declare i32 @lml_exr_encode(ptr, ptr, ptr)
declare i32 @lml_exr_encode_with_transforms(ptr, i32, ptr, ptr, ptr, ptr, ptr)
declare i32 @lml_exr_lines_per_block(i32)
declare i32 @lml_exr_huffman_decompress_u16(ptr, i64, ptr, i64)
declare void @lml_exr_wav2d_decode_inplace(ptr, i64, i32, i32, i32, i32, i16)
declare i32 @lml_exr_piz_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @lml_exr_pxr24_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i16 @lml_exr_dwa_to_linear(i16)
declare void @lml_exr_dwa_idct8x8_inplace(ptr, i32)
declare i32 @lml_exr_dwa_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @lml_exr_decompress_block(i32, ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @lml_exr_decode_interleaved_f32_alloc(ptr, i64, ptr, ptr, ptr, ptr, ptr)

; lml-ext/imgproc
declare void @lml_imgproc_set_global_parallel_hooks(ptr, ptr)
declare float @lml_aces_filmic_fit(float)
declare float @lml_img_bilerp_channel_f32(ptr captures(address_is_null), float, float, i32, i32) nounwind memory(read)
declare void @lml_mipmap_free(ptr)
declare float @pbrt_texture_channel(ptr, i32, i32, i32, i32) nounwind memory(read)
declare <4 x float> @pbrt_texture_bilerp(ptr, ptr, i32, i1, float, float) nounwind memory(read)
declare <4 x float> @pbrt_texture_filter(ptr, float, float, float, float, float, float, i1, i1) nounwind memory(read)
declare i32 @pbrt_texture_build(ptr, ptr, i32, i32, float, float, i1, i1)

; lml-ext/ply
declare void @lml_ply_free(ptr)
declare i32 @lml_ply_read_buf(ptr, i64, ptr)
declare i32 @lml_ply_read_file(ptr, ptr)
declare i32 @lml_ply_read_file_with_flags(ptr, ptr, i32)
declare i32 @lml_ply_write_file(ptr, ptr)

@g_io_hooks_init = internal global i32 0, align 4

@s_ext_png = private unnamed_addr constant [5 x i8] c".png\00", align 1
@s_ext_exr = private unnamed_addr constant [5 x i8] c".exr\00", align 1
@s_ext_pfm = private unnamed_addr constant [5 x i8] c".pfm\00", align 1
@s_ext_qoi = private unnamed_addr constant [5 x i8] c".qoi\00", align 1
@s_ext_hdr = private unnamed_addr constant [5 x i8] c".hdr\00", align 1

; Exact 3x3 sRGB.RGBFromXYZ * src.XYZFromRGB matrices matching pbrt-v4 ConvertRGBColorSpace:
@g_dcip3_to_srgb = private unnamed_addr constant [9 x float] [
  float f0x3F9CC984, float f0xBE664C1D, float 0.0,
  float f0xBD2C4AA9, float f0x3F856255, float 0.0,
  float f0xBCA0EE35, float f0xBDA1152B, float f0x3F8C950C
], align 4

@g_rec2020_to_srgb = private unnamed_addr constant [9 x float] [
  float f0x3FD486AF, float f0xBF1668E3, float f0xBD9523E0,
  float f0xBDFF1B53, float f0x3F910340, float f0xBC08C54C,
  float f0xBC94BD49, float f0xBDCE0857, float f0x3F8F337B
], align 4

@g_aces_to_srgb = private unnamed_addr constant [9 x float] [
  float f0x4023B56F, float f0xBF8F44F7, float f0xBEC892BE,
  float f0xBE8E54AB, float f0x3FAEDAD0, float f0xBDBF76F3,
  float f0xBC8CB1E3, float f0xBE18218A, float f0x3F8A66FF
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
  call void @lml_exr_set_global_parallel_hooks(ptr @lml_parallel_for, ptr @lml_parallel_num_threads, ptr @lml_thread_yield)
  call void @lml_imgproc_set_global_parallel_hooks(ptr @lml_parallel_for, ptr @lml_parallel_num_threads)
  store atomic i32 1, ptr @g_io_hooks_init release, align 4
  ret void
ret_done:
  ret void
}

define internal %struct.Vec3f @texture_rgb(<4 x float> %t) nounwind memory(none) alwaysinline {
  %r = extractelement <4 x float> %t, i64 0
  %g = extractelement <4 x float> %t, i64 1
  %b = extractelement <4 x float> %t, i64 2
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

; Note: lml_fs_write_file_direct_status returns 0 on success (<0 on error);
; pbrt_write_entire_file returns 1 on success, 0 on failure.
define dso_local i32 @pbrt_write_entire_file(ptr %path, ptr %data, i64 %len) nounwind alwaysinline {
  %rc = call i32 @lml_fs_write_file_direct_status(ptr %path, ptr %data, i64 %len)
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
  %r = call float @pbrt_texture_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 %wrap)
  ret float %r
}

define dso_local void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 %c, float %val) nounwind alwaysinline {
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 %c, float %val)
  ret void
}

define dso_local float @pbrt_image_bilerp(ptr noalias captures(none) %img, float %u, float %v, i32 %c, i32 %wrap) nounwind memory(read) alwaysinline {
  %r = call float @lml_img_bilerp_channel_f32(ptr %img, float %u, float %v, i32 %c, i32 %wrap)
  ret float %r
}

define dso_local float @pbrt_image_bilerp_channel(ptr noalias captures(none) %img, float %u, float %v, i32 %c, i32 %wrap) nounwind memory(read) alwaysinline {
  %r = call float @lml_img_bilerp_channel_f32(ptr %img, float %u, float %v, i32 %c, i32 %wrap)
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_image_bilerp_rgb(ptr noalias captures(none) %img, float %u, float %v, i32 %wrap) nounwind memory(read) alwaysinline {
  %t = call <4 x float> @pbrt_texture_bilerp(ptr %img, ptr null, i32 %wrap, i1 false, float %u, float %v)
  %r = call %struct.Vec3f @texture_rgb(<4 x float> %t)
  ret %struct.Vec3f %r
}

; Check raw binary16 (fmt=1) or binary32 (fmt=2) pixel storage for NaN/Inf.
; Pure integer ops keep this accurate in both FP32 and FP64 builds.
define dso_local i32 @pbrt_image_has_nonfinite(ptr readonly captures(none) %img) nounwind memory(read) {
entry:
  %is_null = icmp eq ptr %img, null
  br i1 %is_null, label %ret_ok, label %load_meta
load_meta:
  %wp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 2
  %fp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 3
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %cp, align 4
  %fmt = load i32, ptr %fp, align 4
  %pix = load ptr, ptr %pp, align 8
  %bw = icmp sle i32 %w, 0
  %bh = icmp sle i32 %h, 0
  %bc = icmp sle i32 %ch, 0
  %bp = icmp eq ptr %pix, null
  %bu = icmp eq i32 %fmt, 0
  %b0 = or i1 %bw, %bh
  %b1 = or i1 %bc, %bp
  %b2 = or i1 %b0, %b1
  %bad = or i1 %b2, %bu
  br i1 %bad, label %ret_ok, label %calc_n
calc_n:
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %c64 = zext i32 %ch to i64
  %wh = mul i64 %w64, %h64
  %total = mul i64 %wh, %c64
  %is_f16 = icmp eq i32 %fmt, 1
  br i1 %is_f16, label %loop_f16, label %chk_f32
loop_f16:
  %i16 = phi i64 [ 0, %calc_n ], [ %i16_n, %next_f16 ]
  %p16 = getelementptr i16, ptr %pix, i64 %i16
  %v16 = load i16, ptr %p16, align 2
  %e16 = and i16 %v16, 31744
  %nf16 = icmp eq i16 %e16, 31744
  br i1 %nf16, label %ret_bad, label %next_f16
next_f16:
  %i16_n = add nuw i64 %i16, 1
  %m16 = icmp ult i64 %i16_n, %total
  br i1 %m16, label %loop_f16, label %ret_ok
chk_f32:
  %is_f32 = icmp eq i32 %fmt, 2
  br i1 %is_f32, label %loop_f32, label %ret_ok
loop_f32:
  %i32 = phi i64 [ 0, %chk_f32 ], [ %i32_n, %next_f32 ]
  %p32 = getelementptr i32, ptr %pix, i64 %i32
  %v32 = load i32, ptr %p32, align 4
  %e32 = and i32 %v32, 2139095040
  %nf32 = icmp eq i32 %e32, 2139095040
  br i1 %nf32, label %ret_bad, label %next_f32
next_f32:
  %i32_n = add nuw i64 %i32, 1
  %m32 = icmp ult i64 %i32_n, %total
  br i1 %m32, label %loop_f32, label %ret_ok
ret_bad:
  ret i32 1
ret_ok:
  ret i32 0
}

define dso_local float @pbrt_aces_filmic_fit(float %x) nounwind memory(none) alwaysinline {
  %r = call float @lml_aces_filmic_fit(float %x)
  ret float %r
}

; ============================================================================
; OpenEXR Chromaticities Detection & ColorSpace -> Linear sRGB Conversion
; ============================================================================

declare i32 @lml_color_identify(ptr) nounwind memory(read)

; Returns 0 for unspecified/custom chromaticities.
define internal i32 @exr_detect_colorspace(ptr %raw) nounwind memory(read) {
entry:
  %flags = load i32, ptr %raw, align 4
  %bit = and i32 %flags, 4
  %has = icmp ne i32 %bit, 0
  br i1 %has, label %match_init, label %ret0
match_init:
  %vp = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 4
  %id = call i32 @lml_color_identify(ptr %vp)
  ret i32 %id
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
  %fr0 = fmul float %m00, %fr
  %fr1.mul = fmul float %m01, %fg
  %fr1 = fadd float %fr0, %fr1.mul
  %fr2.mul = fmul float %m02, %fb
  %fr2 = fadd float %fr1, %fr2.mul
  %fg0 = fmul float %m10, %fr
  %fg1.mul = fmul float %m11, %fg
  %fg1 = fadd float %fg0, %fg1.mul
  %fg2.mul = fmul float %m12, %fb
  %fg2 = fadd float %fg1, %fg2.mul
  %fb0 = fmul float %m20, %fr
  %fb1.mul = fmul float %m21, %fg
  %fb1 = fadd float %fb0, %fb1.mul
  %fb2.mul = fmul float %m22, %fb
  %fb2 = fadd float %fb1, %fb2.mul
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
  %hr0 = fmul float %m00, %hr
  %hr1.mul = fmul float %m01, %hg
  %hr1 = fadd float %hr0, %hr1.mul
  %hr2.mul = fmul float %m02, %hb
  %hr2 = fadd float %hr1, %hr2.mul
  %hg0 = fmul float %m10, %hr
  %hg1.mul = fmul float %m11, %hg
  %hg1 = fadd float %hg0, %hg1.mul
  %hg2.mul = fmul float %m12, %hb
  %hg2 = fadd float %hg1, %hg2.mul
  %hb0 = fmul float %m20, %hr
  %hb1.mul = fmul float %m21, %hg
  %hb1 = fadd float %hb0, %hb1.mul
  %hb2.mul = fmul float %m22, %hb
  %hb2 = fadd float %hb1, %hb2.mul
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

define dso_local i32 @pbrt_image_read_ex(ptr %path, ptr %out_img, i32 %force_linear) nounwind {
entry:
  %raw = alloca %struct.LmlExrMetadata, align 4
  %r = call i32 @pbrt_image_read_meta_ex(ptr %path, ptr %out_img, ptr %raw, i32 %force_linear)
  ret i32 %r
}

define dso_local i32 @pbrt_image_read(ptr %path, ptr %out_img) nounwind {
entry:
  %r = call i32 @pbrt_image_read_ex(ptr %path, ptr %out_img, i32 0)
  ret i32 %r
}

define dso_local i32 @pbrt_image_read_meta(ptr %path, ptr %out_img, ptr %raw) nounwind {
entry:
  %r = call i32 @pbrt_image_read_meta_ex(ptr %path, ptr %out_img, ptr %raw, i32 0)
  ret i32 %r
}

; The caller zeroes the optional transform record before decoding. Its two
; m44f matrices occupy 16 binary32 values each, even with a double renderer.
define dso_local void @pbrt_exr_read_transforms(ptr %buf, i64 %size, ptr %transforms) nounwind {
entry:
  %camera = getelementptr i32, ptr %transforms, i64 1
  %ndc = getelementptr i32, ptr %transforms, i64 17
  %flags = call i32 @lml_exr_read_transforms(ptr %buf, i64 %size, ptr %camera, ptr %ndc)
  %ok = icmp sgt i32 %flags, 0
  %present = select i1 %ok, i32 %flags, i32 0
  store i32 %present, ptr %transforms, align 4
  ret void
}

define dso_local i32 @pbrt_image_read_transforms(ptr %path, ptr %out_img, ptr %raw, ptr %transforms) nounwind {
entry:
  %r = call i32 @image_read_core(ptr %path, ptr %out_img, ptr %raw, i32 0, ptr null, ptr %transforms)
  ret i32 %r
}

; A zero mask indicates a non-EXR image. Encode PNG/QOI's implicit sRGB
; in the optional format tag for imgtool without reopening the file.
define dso_local i32 @pbrt_image_read_meta_ex(ptr %path, ptr %out_img, ptr %raw, i32 %force_linear) nounwind {
entry:
  %r = call i32 @image_read_core(ptr %path, ptr %out_img, ptr %raw, i32 %force_linear, ptr null, ptr null)
  ret i32 %r
}

define dso_local i32 @pbrt_texture_read(ptr %path, ptr %out_img, i32 %force_linear, ptr %options) nounwind {
entry:
  %raw = alloca %struct.LmlExrMetadata, align 8
  %r = call i32 @image_read_core(ptr %path, ptr %out_img, ptr %raw, i32 %force_linear, ptr %options, ptr null)
  ret i32 %r
}

define internal i32 @image_read_core(ptr %path, ptr %out_img, ptr %raw, i32 %force_linear, ptr %options, ptr %transforms) nounwind {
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
  %r_exr = call i32 @lml_exr_decode_with_metadata(ptr %buf, i64 %len, ptr %out_img, ptr %raw)
  %exr_ok = icmp ne i32 %r_exr, 0
  br i1 %exr_ok, label %exr_cs, label %exr_done
exr_cs:
  %cs_id = call i32 @exr_detect_colorspace(ptr %raw)
  %cs_p = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 5
  store i32 %cs_id, ptr %cs_p, align 4
  %want_matrices = icmp ne ptr %transforms, null
  br i1 %want_matrices, label %matrices, label %exr_done
matrices:
  call void @pbrt_exr_read_transforms(ptr %buf, i64 %len, ptr %transforms)
  br label %exr_done
exr_done:
  call void @lml_free(ptr %buf)
  ret i32 %r_exr
do_img:
  store %struct.LmlExrMetadata zeroinitializer, ptr %raw, align 4
  %signature = load i32, ptr %buf, align 1
  %png = icmp eq i32 %signature, 1196314761
  %qoi = icmp eq i32 %signature, 1718185841
  %srgb = or i1 %png, %qoi
  %tag = zext i1 %srgb to i32
  %tagp = getelementptr %struct.LmlExrMetadata, ptr %raw, i64 0, i32 1
  store i32 %tag, ptr %tagp, align 4
  %r_img = call i32 @pbrt_texture_decode(ptr %buf, i64 %len, ptr %out_img, i32 %force_linear, ptr %options, ptr %path)
  call void @lml_free(ptr %buf)
  ret i32 %r_img
fail_free:
  call void @lml_free(ptr %buf)
  br label %fail
fail:
  ret i32 0
}

; Parse single-part OpenEXR header channels attribute to verify R/G/B exist
; and recover exact source channel indices for non-standard layouts (e.g. BGRZ).
define internal i1 @exr_find_rgb_channels(ptr %buf, i64 %len, ptr %out_r, ptr %out_g, ptr %out_b, ptr %out_a, ptr %out_other, ptr %out_nch) nounwind {
entry:
  %ge9 = icmp sge i64 %len, 9
  br i1 %ge9, label %chk_flags, label %fail
chk_flags:
  ; Reject multi-part EXR (bit 12 = 0x10 in byte 5)
  %fp = getelementptr i8, ptr %buf, i64 5
  %fb = load i8, ptr %fp, align 1
  %mp = and i8 %fb, 16
  %is_mp = icmp ne i8 %mp, 0
  br i1 %is_mp, label %fail, label %attr_loop
attr_loop:
  %pos = phi i64 [ 8, %chk_flags ], [ %val_end, %attr_next ]
  %seen_ch = phi i1 [ false, %chk_flags ], [ %seen_ch_n, %attr_next ]
  %pos_ok = icmp slt i64 %pos, %len
  br i1 %pos_ok, label %attr_head, label %fail
attr_head:
  %np0 = getelementptr i8, ptr %buf, i64 %pos
  %nc0 = load i8, ptr %np0, align 1
  %hdr_end = icmp eq i8 %nc0, 0
  br i1 %hdr_end, label %hdr_done, label %scan_name
hdr_done:
  br i1 %seen_ch, label %ret_ok, label %fail
scan_name:
  %ne = phi i64 [ %pos, %attr_head ], [ %ne1, %scan_name_next ]
  %ne_ok = icmp slt i64 %ne, %len
  br i1 %ne_ok, label %scan_name_chk, label %fail
scan_name_chk:
  %nep = getelementptr i8, ptr %buf, i64 %ne
  %nec = load i8, ptr %nep, align 1
  %nz = icmp eq i8 %nec, 0
  br i1 %nz, label %scan_type_init, label %scan_name_next
scan_name_next:
  %ne1 = add nuw i64 %ne, 1
  br label %scan_name
scan_type_init:
  %nlen = sub i64 %ne, %pos
  %tstart = add nuw i64 %ne, 1
  br label %scan_type
scan_type:
  %te = phi i64 [ %tstart, %scan_type_init ], [ %te1, %scan_type_next ]
  %te_ok = icmp slt i64 %te, %len
  br i1 %te_ok, label %scan_type_chk, label %fail
scan_type_chk:
  %tep = getelementptr i8, ptr %buf, i64 %te
  %tec = load i8, ptr %tep, align 1
  %tz = icmp eq i8 %tec, 0
  br i1 %tz, label %read_size, label %scan_type_next
scan_type_next:
  %te1 = add nuw i64 %te, 1
  br label %scan_type
read_size:
  %tlen = sub i64 %te, %tstart
  %sp = add nuw i64 %te, 1
  %rem0 = sub i64 %len, %sp
  %has4 = icmp sge i64 %rem0, 4
  br i1 %has4, label %read_size_ok, label %fail
read_size_ok:
  %szp = getelementptr i8, ptr %buf, i64 %sp
  %sz32 = load i32, ptr %szp, align 1
  %sz64 = zext i32 %sz32 to i64
  %vstart = add nuw i64 %sp, 4
  %rem1 = sub i64 %len, %vstart
  %fit = icmp ule i64 %sz64, %rem1
  br i1 %fit, label %chk_attr, label %fail
chk_attr:
  %val_end = add nuw i64 %vstart, %sz64
  ; Match attr name == "channels" (8) and type == "chlist" (6)
  %nl8 = icmp eq i64 %nlen, 8
  %tl6 = icmp eq i64 %tlen, 6
  %is_ch_sz = and i1 %nl8, %tl6
  br i1 %is_ch_sz, label %cmp_ch, label %attr_next
cmp_ch:
  %anp = getelementptr i8, ptr %buf, i64 %pos
  %atp = getelementptr i8, ptr %buf, i64 %tstart
  %an64 = load i64, ptr %anp, align 1
  ; "channels" in little-endian: 0x736c656e6e616863
  %an_eq = icmp eq i64 %an64, 8317134136819148899
  %at0 = load i32, ptr %atp, align 1
  %atp4 = getelementptr i8, ptr %atp, i64 4
  %at1 = load i16, ptr %atp4, align 1
  ; "chli" = 0x696c6863 = 1768712291, "st" = 0x7473 = 29811
  %at0_eq = icmp eq i32 %at0, 1768712291
  %at1_eq = icmp eq i16 %at1, 29811
  %at_eq = and i1 %at0_eq, %at1_eq
  %match_ch = and i1 %an_eq, %at_eq
  br i1 %match_ch, label %ch_loop, label %attr_next
ch_loop:
  %cp = phi i64 [ %vstart, %cmp_ch ], [ %cnext, %ch_step_ok ]
  %ci = phi i32 [ 0, %cmp_ch ], [ %ci1, %ch_step_ok ]
  %ir = phi i32 [ -1, %cmp_ch ], [ %ir1, %ch_step_ok ]
  %ig = phi i32 [ -1, %cmp_ch ], [ %ig1, %ch_step_ok ]
  %ib = phi i32 [ -1, %cmp_ch ], [ %ib1, %ch_step_ok ]
  %ia = phi i32 [ -1, %cmp_ch ], [ %ia1, %ch_step_ok ]
  %ho = phi i32 [ 0, %cmp_ch ], [ %ho1, %ch_step_ok ]
  %cp_ok = icmp slt i64 %cp, %val_end
  br i1 %cp_ok, label %ch_head, label %fail
ch_head:
  %chp0 = getelementptr i8, ptr %buf, i64 %cp
  %chc0 = load i8, ptr %chp0, align 1
  %ch_end = icmp eq i8 %chc0, 0
  br i1 %ch_end, label %ch_done, label %ch_scan
ch_scan:
  %ce = phi i64 [ %cp, %ch_head ], [ %ce1, %ch_scan_next ]
  %ce_ok = icmp slt i64 %ce, %val_end
  br i1 %ce_ok, label %ch_scan_chk, label %fail
ch_scan_chk:
  %cep = getelementptr i8, ptr %buf, i64 %ce
  %cec = load i8, ptr %cep, align 1
  %cz = icmp eq i8 %cec, 0
  br i1 %cz, label %ch_classify, label %ch_scan_next
ch_scan_next:
  %ce1 = add nuw i64 %ce, 1
  br label %ch_scan
ch_classify:
  %clen = sub i64 %ce, %cp
  %c_meta = add nuw i64 %ce, 1
  %c_rem = sub i64 %val_end, %c_meta
  %has16 = icmp sge i64 %c_rem, 16
  br i1 %has16, label %ch_class_go, label %fail
ch_class_go:
  %cnext = add nuw i64 %c_meta, 16
  %is_l1 = icmp eq i64 %clen, 1
  br i1 %is_l1, label %ch_l1, label %ch_other
ch_l1:
  %is_R = icmp eq i8 %chc0, 82
  br i1 %is_R, label %ch_R, label %chk_G
ch_R:
  %dup_R = icmp sge i32 %ir, 0
  br i1 %dup_R, label %fail, label %ch_step_ok
chk_G:
  %is_G = icmp eq i8 %chc0, 71
  br i1 %is_G, label %ch_G, label %chk_B
ch_G:
  %dup_G = icmp sge i32 %ig, 0
  br i1 %dup_G, label %fail, label %ch_step_ok
chk_B:
  %is_B = icmp eq i8 %chc0, 66
  br i1 %is_B, label %ch_B, label %chk_A
ch_B:
  %dup_B = icmp sge i32 %ib, 0
  br i1 %dup_B, label %fail, label %ch_step_ok
chk_A:
  %is_A = icmp eq i8 %chc0, 65
  br i1 %is_A, label %ch_A, label %ch_other
ch_A:
  %dup_A = icmp sge i32 %ia, 0
  br i1 %dup_A, label %fail, label %ch_step_ok
ch_other:
  br label %ch_step_ok
ch_step_ok:
  %ir1 = phi i32 [ %ci, %ch_R ], [ %ir, %ch_G ], [ %ir, %ch_B ], [ %ir, %ch_A ], [ %ir, %ch_other ]
  %ig1 = phi i32 [ %ig, %ch_R ], [ %ci, %ch_G ], [ %ig, %ch_B ], [ %ig, %ch_A ], [ %ig, %ch_other ]
  %ib1 = phi i32 [ %ib, %ch_R ], [ %ib, %ch_G ], [ %ci, %ch_B ], [ %ib, %ch_A ], [ %ib, %ch_other ]
  %ia1 = phi i32 [ %ia, %ch_R ], [ %ia, %ch_G ], [ %ia, %ch_B ], [ %ci, %ch_A ], [ %ia, %ch_other ]
  %ho1 = phi i32 [ %ho, %ch_R ], [ %ho, %ch_G ], [ %ho, %ch_B ], [ %ho, %ch_A ], [ 1, %ch_other ]
  %ci1 = add i32 %ci, 1
  br label %ch_loop
ch_done:
  %ok_r = icmp sge i32 %ir, 0
  %ok_g = icmp sge i32 %ig, 0
  %ok_b = icmp sge i32 %ib, 0
  %ok_rg = and i1 %ok_r, %ok_g
  %ok_rgb = and i1 %ok_rg, %ok_b
  br i1 %ok_rgb, label %ch_store, label %fail
ch_store:
  store i32 %ir, ptr %out_r, align 4
  store i32 %ig, ptr %out_g, align 4
  store i32 %ib, ptr %out_b, align 4
  store i32 %ia, ptr %out_a, align 4
  store i32 %ho, ptr %out_other, align 4
  store i32 %ci, ptr %out_nch, align 4
  br label %attr_next
ret_ok:
  ret i1 true
attr_next:
  %seen_ch_n = phi i1 [ %seen_ch, %chk_attr ], [ %seen_ch, %cmp_ch ], [ true, %ch_store ]
  br label %attr_loop
fail:
  ret i1 false
}

; Read an image strictly requiring R, G, B channels (matching v4 SelectChannels({"R","G","B"})):
; - OpenEXR: requires R/G/B channels (rejects XYZ/Y/etc.), checks non-finite BEFORE channel
;   compaction, and extracts exact (R, G, B) for non-standard layouts like (B, G, R, Z).
; - PNG: rejects color_type 0 (Gray) and 4 (Gray+Alpha) before lml_img_decode_with_flags expands them.
; - Other formats: requires decoded ch >= 3; rejects NaN/Inf when reject_nonfinite != 0.
define dso_local i32 @pbrt_image_read_rgb(ptr %path, ptr %out_img, i32 %reject_nonfinite) nounwind {
entry:
  %flen = alloca i64, align 8
  %raw = alloca %struct.LmlExrMetadata, align 4
  %ir_a = alloca i32, align 4
  %ig_a = alloca i32, align 4
  %ib_a = alloca i32, align 4
  %ia_a = alloca i32, align 4
  %ho_a = alloca i32, align 4
  %nc_a = alloca i32, align 4
  %tmp = alloca %struct.LmlImage, align 8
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
  %ex0 = icmp eq i8 %b0, 118
  %ex1 = icmp eq i8 %b1, 47
  %ex2 = icmp eq i8 %b2, 49
  %ex3 = icmp eq i8 %b3, 1
  %ea = and i1 %ex0, %ex1
  %eb = and i1 %ex2, %ex3
  %is_exr = and i1 %ea, %eb
  br i1 %is_exr, label %do_exr, label %chk_png
do_exr:
  %ch_ok = call i1 @exr_find_rgb_channels(ptr %buf, i64 %len, ptr %ir_a, ptr %ig_a, ptr %ib_a, ptr %ia_a, ptr %ho_a, ptr %nc_a)
  br i1 %ch_ok, label %exr_dec, label %fail_free
exr_dec:
  %r_exr = call i32 @lml_exr_decode_with_metadata(ptr %buf, i64 %len, ptr %out_img, ptr %raw)
  call void @lml_free(ptr %buf)
  %exr_ok = icmp ne i32 %r_exr, 0
  br i1 %exr_ok, label %exr_cs, label %fail
exr_cs:
  %cs_id = call i32 @exr_detect_colorspace(ptr %raw)
  %cs_p = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 5
  store i32 %cs_id, ptr %cs_p, align 4
  %wp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 0
  %hp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 1
  %cp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 2
  %fp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 3
  %ep = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 4
  %pxp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 6
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %cp, align 4
  %fmt = load i32, ptr %fp, align 4
  %enc = load i32, ptr %ep, align 4
  %pix = load ptr, ptr %pxp, align 8
  %bw = icmp sle i32 %w, 0
  %bh = icmp sle i32 %h, 0
  %bc = icmp slt i32 %ch, 3
  %bp = icmp eq ptr %pix, null
  %b01 = or i1 %bw, %bh
  %b23 = or i1 %bc, %bp
  %b_exr = or i1 %b01, %b23
  br i1 %b_exr, label %fail_img, label %exr_nf_chk
exr_nf_chk:
  %want_nf = icmp ne i32 %reject_nonfinite, 0
  br i1 %want_nf, label %exr_nf_do, label %exr_map_chk
exr_nf_do:
  %nf_e = call i32 @pbrt_image_has_nonfinite(ptr %out_img)
  %has_nf_e = icmp ne i32 %nf_e, 0
  br i1 %has_nf_e, label %fail_img, label %exr_map_chk
exr_map_chk:
  %ir = load i32, ptr %ir_a, align 4
  %ig = load i32, ptr %ig_a, align 4
  %ib = load i32, ptr %ib_a, align 4
  %ia = load i32, ptr %ia_a, align 4
  %ho = load i32, ptr %ho_a, align 4
  %nch = load i32, ptr %nc_a, align 4
  %no_other = icmp eq i32 %ho, 0
  %nc_match = icmp eq i32 %nch, %ch
  %is_rgb3 = icmp eq i32 %ch, 3
  %no_a = icmp slt i32 %ia, 0
  %exact3 = and i1 %is_rgb3, %no_a
  %is_rgba4 = icmp eq i32 %ch, 4
  %has_a = icmp sge i32 %ia, 0
  %exact4 = and i1 %is_rgba4, %has_a
  %exact34 = or i1 %exact3, %exact4
  %std0 = and i1 %no_other, %nc_match
  %is_std = and i1 %std0, %exact34
  br i1 %is_std, label %ret_ok, label %exr_compact
exr_compact:
  %ir_ok = icmp slt i32 %ir, %ch
  %ig_ok = icmp slt i32 %ig, %ch
  %ib_ok = icmp slt i32 %ib, %ch
  %i_rg = and i1 %ir_ok, %ig_ok
  %i_rgb = and i1 %i_rg, %ib_ok
  %is_f16 = icmp eq i32 %fmt, 1
  %is_f32 = icmp eq i32 %fmt, 2
  %fmt_ok = or i1 %is_f16, %is_f32
  %c_ok = and i1 %i_rgb, %fmt_ok
  br i1 %c_ok, label %exr_compact_alloc, label %fail_img
exr_compact_alloc:
  %ti_ok = call i32 @lml_img_init(ptr %tmp, i32 %w, i32 %h, i32 3, i32 %fmt, i32 %enc)
  %t_good = icmp ne i32 %ti_ok, 0
  br i1 %t_good, label %exr_compact_go, label %fail_img
exr_compact_go:
  %t_csp = getelementptr %struct.LmlImage, ptr %tmp, i64 0, i32 5
  store i32 %cs_id, ptr %t_csp, align 4
  %t_pxp = getelementptr %struct.LmlImage, ptr %tmp, i64 0, i32 6
  %dst_px = load ptr, ptr %t_pxp, align 8
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %ch64 = zext i32 %ch to i64
  %ir64 = zext i32 %ir to i64
  %ig64 = zext i32 %ig to i64
  %ib64 = zext i32 %ib to i64
  br i1 %is_f16, label %cp16_loop, label %cp32_loop
cp16_loop:
  %k16 = phi i64 [ 0, %exr_compact_go ], [ %k16n, %cp16_loop ]
  %sb16 = mul nuw i64 %k16, %ch64
  %db16 = mul nuw i64 %k16, 3
  %sr16 = add nuw i64 %sb16, %ir64
  %sg16 = add nuw i64 %sb16, %ig64
  %sb_16 = add nuw i64 %sb16, %ib64
  %sp0_16 = getelementptr i16, ptr %pix, i64 %sr16
  %sp1_16 = getelementptr i16, ptr %pix, i64 %sg16
  %sp2_16 = getelementptr i16, ptr %pix, i64 %sb_16
  %vr16 = load i16, ptr %sp0_16, align 2
  %vg16 = load i16, ptr %sp1_16, align 2
  %vb16 = load i16, ptr %sp2_16, align 2
  %dp0_16 = getelementptr i16, ptr %dst_px, i64 %db16
  %dp1_16 = getelementptr i16, ptr %dp0_16, i64 1
  %dp2_16 = getelementptr i16, ptr %dp0_16, i64 2
  store i16 %vr16, ptr %dp0_16, align 2
  store i16 %vg16, ptr %dp1_16, align 2
  store i16 %vb16, ptr %dp2_16, align 2
  %k16n = add nuw i64 %k16, 1
  %m16 = icmp ult i64 %k16n, %npix
  br i1 %m16, label %cp16_loop, label %cp_done
cp32_loop:
  %k32 = phi i64 [ 0, %exr_compact_go ], [ %k32n, %cp32_loop ]
  %sb32 = mul nuw i64 %k32, %ch64
  %db32 = mul nuw i64 %k32, 3
  %sr32 = add nuw i64 %sb32, %ir64
  %sg32 = add nuw i64 %sb32, %ig64
  %sb_32 = add nuw i64 %sb32, %ib64
  %sp0_32 = getelementptr i32, ptr %pix, i64 %sr32
  %sp1_32 = getelementptr i32, ptr %pix, i64 %sg32
  %sp2_32 = getelementptr i32, ptr %pix, i64 %sb_32
  %vr32 = load i32, ptr %sp0_32, align 4
  %vg32 = load i32, ptr %sp1_32, align 4
  %vb32 = load i32, ptr %sp2_32, align 4
  %dp0_32 = getelementptr i32, ptr %dst_px, i64 %db32
  %dp1_32 = getelementptr i32, ptr %dp0_32, i64 1
  %dp2_32 = getelementptr i32, ptr %dp0_32, i64 2
  store i32 %vr32, ptr %dp0_32, align 4
  store i32 %vg32, ptr %dp1_32, align 4
  store i32 %vb32, ptr %dp2_32, align 4
  %k32n = add nuw i64 %k32, 1
  %m32 = icmp ult i64 %k32n, %npix
  br i1 %m32, label %cp32_loop, label %cp_done
cp_done:
  call void @lml_img_free(ptr %out_img)
  call void @llvm.memcpy.p0.p0.i64(ptr %out_img, ptr %tmp, i64 40, i1 false)
  br label %ret_ok
chk_png:
  %sig = load i32, ptr %buf, align 1
  %is_png = icmp eq i32 %sig, 1196314761
  br i1 %is_png, label %png_hdr, label %do_img
png_hdr:
  %ge26 = icmp sge i64 %len, 26
  br i1 %ge26, label %png_ihdr, label %fail_free
png_ihdr:
  %ihp = getelementptr i8, ptr %buf, i64 12
  %ih = load i32, ptr %ihp, align 1
  ; "IHDR" in little-endian: 0x52444849 = 1380206665
  %ih_ok = icmp eq i32 %ih, 1380206665
  br i1 %ih_ok, label %png_ct, label %fail_free
png_ct:
  %ctp = getelementptr i8, ptr %buf, i64 25
  %ct = load i8, ptr %ctp, align 1
  %is_gray = icmp eq i8 %ct, 0
  %is_ga = icmp eq i8 %ct, 4
  %bad_ct = or i1 %is_gray, %is_ga
  br i1 %bad_ct, label %fail_free, label %do_img
do_img:
  %r_img = call i32 @pbrt_texture_decode(ptr %buf, i64 %len, ptr %out_img, i32 0, ptr null, ptr %path)
  call void @lml_free(ptr %buf)
  %img_ok = icmp ne i32 %r_img, 0
  br i1 %img_ok, label %img_meta, label %fail
img_meta:
  %iwp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 0
  %ihp2 = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 1
  %icp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 2
  %ipxp = getelementptr %struct.LmlImage, ptr %out_img, i64 0, i32 6
  %iw = load i32, ptr %iwp, align 4
  %ih2 = load i32, ptr %ihp2, align 4
  %ich = load i32, ptr %icp, align 4
  %ipix = load ptr, ptr %ipxp, align 8
  %ibw = icmp sle i32 %iw, 0
  %ibh = icmp sle i32 %ih2, 0
  %ibc = icmp slt i32 %ich, 3
  %ibp = icmp eq ptr %ipix, null
  %ib01 = or i1 %ibw, %ibh
  %ib23 = or i1 %ibc, %ibp
  %ib_all = or i1 %ib01, %ib23
  br i1 %ib_all, label %fail_img, label %img_nf_chk
img_nf_chk:
  %iwant_nf = icmp ne i32 %reject_nonfinite, 0
  br i1 %iwant_nf, label %img_nf_do, label %ret_ok
img_nf_do:
  %inf = call i32 @pbrt_image_has_nonfinite(ptr %out_img)
  %has_inf = icmp ne i32 %inf, 0
  br i1 %has_inf, label %fail_img, label %ret_ok
fail_img:
  call void @lml_img_free(ptr %out_img)
  br label %fail
fail_free:
  call void @lml_free(ptr %buf)
  br label %fail
fail:
  ret i32 0
ret_ok:
  ret i32 1
}

; All encoders supported here have three-letter extensions.
define internal ptr @image_extension(ptr %path) nounwind {
entry:
  %plen_32 = call i32 @lml_str_len(ptr %path)
  %plen = zext i32 %plen_32 to i64
  %ge4 = icmp sge i64 %plen, 4
  br i1 %ge4, label %chk_ext, label %fail
chk_ext:
  %eoff = sub i64 %plen, 4
  %ext = getelementptr i8, ptr %path, i64 %eoff
  ret ptr %ext
fail:
  ret ptr null
}

define dso_local i1 @pbrt_image_is_exr(ptr %path) nounwind {
entry:
  %ext = call ptr @image_extension(ptr %path)
  %valid = icmp ne ptr %ext, null
  br i1 %valid, label %check, label %fail
check:
  %match = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @s_ext_exr)
  %exr = icmp ne i32 %match, 0
  ret i1 %exr
fail:
  ret i1 false
}

define dso_local i32 @pbrt_image_write(ptr %path, ptr %img) nounwind {
entry:
  %ok = call i32 @pbrt_image_write_meta(ptr %path, ptr %img, ptr null)
  ret i32 %ok
}

define dso_local i32 @pbrt_image_write_meta(ptr %path, ptr %img, ptr %metadata) nounwind {
entry:
  %ok = call i32 @pbrt_image_write_transforms(ptr %path, ptr %img, ptr %metadata, ptr null, ptr null)
  ret i32 %ok
}

define dso_local i32 @pbrt_image_write_transforms(ptr %path, ptr %img, ptr %metadata, ptr %camera, ptr %ndc) nounwind {
entry:
  %reason = call ptr @pbrt_image_write_error(ptr %path, ptr %img, ptr %metadata, ptr %camera, ptr %ndc)
  %ok = icmp eq ptr %reason, null
  %status = zext i1 %ok to i32
  ret i32 %status
}

@write_invalid = private unnamed_addr constant [22 x i8] c"missing path or image\00", align 1
@write_format = private unnamed_addr constant [25 x i8] c"unsupported image format\00", align 1
@write_encode = private unnamed_addr constant [22 x i8] c"image encoding failed\00", align 1
@write_dir = private unnamed_addr constant [27 x i8] c"output path is a directory\00", align 1
@write_missing = private unnamed_addr constant [26 x i8] c"no such file or directory\00", align 1
@write_component = private unnamed_addr constant [36 x i8] c"a path component is not a directory\00", align 1
@write_permission = private unnamed_addr constant [18 x i8] c"permission denied\00", align 1
@write_full = private unnamed_addr constant [24 x i8] c"no space left on device\00", align 1
@write_ro = private unnamed_addr constant [22 x i8] c"read-only file system\00", align 1
@write_size = private unnamed_addr constant [15 x i8] c"file too large\00", align 1
@write_io = private unnamed_addr constant [33 x i8] c"file open, write or close failed\00", align 1

declare i32 @lml_fs_is_dir(ptr)

; Preserve the original filesystem status through buffer and descriptor cleanup.
define hidden ptr @pbrt_file_write_error(ptr %path, i64 %status) nounwind {
entry:
  %ok = icmp eq i64 %status, 0
  br i1 %ok, label %saved, label %classify
saved:
  ret ptr null
classify:
  ; Windows can report permission denied when a directory blocks the file.
  %directory = call i32 @lml_fs_is_dir(ptr %path)
  %is_dir = icmp ne i32 %directory, 0
  br i1 %is_dir, label %dir, label %code
code:
  switch i64 %status, label %other [
    i64 -21, label %dir
    i64 -2, label %missing
    i64 -20, label %component
    i64 -13, label %permission
    i64 -28, label %full
    i64 -30, label %ro
    i64 -27, label %size
  ]
dir:
  ret ptr @write_dir
missing:
  ret ptr @write_missing
component:
  ret ptr @write_component
permission:
  ret ptr @write_permission
full:
  ret ptr @write_full
ro:
  ret ptr @write_ro
size:
  ret ptr @write_size
other:
  ret ptr @write_io
}

; A null result means success. Otherwise the caller gets a static reason.
define hidden ptr @pbrt_image_write_error(ptr %path, ptr %img, ptr %metadata, ptr %camera, ptr %ndc) nounwind {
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
  %ext = call ptr @image_extension(ptr %path)
  %valid_ext = icmp ne ptr %ext, null
  br i1 %valid_ext, label %chk_ext, label %unsupported
chk_ext:
  %is_exr = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @s_ext_exr)
  %b_exr = icmp ne i32 %is_exr, 0
  br i1 %b_exr, label %do_exr, label %c_png
do_exr:
  %no_meta = icmp eq ptr %metadata, null
  %no_camera = icmp eq ptr %camera, null
  %no_ndc = icmp eq ptr %ndc, null
  %no_matrices = and i1 %no_camera, %no_ndc
  %plain = and i1 %no_meta, %no_matrices
  br i1 %plain, label %plain_exr, label %film_exr
film_exr:
  %ok_film = call i32 @lml_exr_encode_with_transforms(ptr %img, i32 3, ptr %metadata, ptr %camera, ptr %ndc, ptr %out_buf, ptr %out_len)
  br label %flush
plain_exr:
  %ok_exr = call i32 @lml_exr_encode(ptr %img, ptr %out_buf, ptr %out_len)
  br label %flush

c_png:
  %is_png = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @s_ext_png)
  %b_png = icmp ne i32 %is_png, 0
  br i1 %b_png, label %do_png, label %c_qoi
do_png:
  %ok_png = call i32 @lml_img_encode(ptr %img, i32 0, ptr %out_buf, ptr %out_len)
  br label %flush

c_qoi:
  %is_qoi = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @s_ext_qoi)
  %b_qoi = icmp ne i32 %is_qoi, 0
  br i1 %b_qoi, label %do_qoi, label %c_pfm
do_qoi:
  %ok_qoi = call i32 @lml_img_encode(ptr %img, i32 1, ptr %out_buf, ptr %out_len)
  br label %flush

c_pfm:
  %is_pfm = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @s_ext_pfm)
  %b_pfm = icmp ne i32 %is_pfm, 0
  br i1 %b_pfm, label %do_pfm, label %c_hdr
do_pfm:
  %ok_pfm = call i32 @lml_img_encode(ptr %img, i32 2, ptr %out_buf, ptr %out_len)
  br label %flush

c_hdr:
  %is_hdr = call i32 @lml_str_eq_ascii_icase(ptr %ext, ptr @s_ext_hdr)
  %b_hdr = icmp ne i32 %is_hdr, 0
  br i1 %b_hdr, label %do_hdr, label %unsupported
do_hdr:
  %ok_hdr = call i32 @lml_img_encode(ptr %img, i32 3, ptr %out_buf, ptr %out_len)
  br label %flush

flush:
  %enc_ok = phi i32 [ %ok_exr, %plain_exr ], [ %ok_film, %film_exr ], [ %ok_png, %do_png ], [ %ok_qoi, %do_qoi ], [ %ok_pfm, %do_pfm ], [ %ok_hdr, %do_hdr ]
  %eok = icmp ne i32 %enc_ok, 0
  br i1 %eok, label %write_disk, label %encode_error
write_disk:
  %buf = load ptr, ptr %out_buf, align 8
  %len = load i64, ptr %out_len, align 8
  %rc = call i32 @lml_fs_write_file_direct_status(ptr %path, ptr %buf, i64 %len)
  call void @lml_free(ptr %buf)
  %status = sext i32 %rc to i64
  %reason = call ptr @pbrt_file_write_error(ptr %path, i64 %status)
  ret ptr %reason
encode_error:
  ret ptr @write_encode
unsupported:
  ret ptr @write_format
fail:
  ret ptr @write_invalid
}

; ============================================================================
; MIPMap Forwarding Shims (via lml-ext/imgproc)
; ============================================================================

@g_disable_img_tex = internal global i32 0, align 4

define dso_local void @pbrt_set_disable_image_textures(i32 %v) nounwind {
  store i32 %v, ptr @g_disable_img_tex, align 4
  ret void
}

; A normal map owns exactly the original image. Transfer its storage to
; the existing mipmap owner so the same cleanup path handles both cases.
define dso_local i32 @pbrt_normalmap_take(ptr %mm, ptr %src) nounwind {
entry:
  ; Reserve the texture metadata trailer after this one image descriptor.
  %level = call ptr @lml_alloc_zero(i64 56)
  %failed = icmp eq ptr %level, null
  br i1 %failed, label %fail, label %move
move:
  %img = load %struct.LmlImage, ptr %src, align 8
  store %struct.LmlImage %img, ptr %level, align 8
  store %struct.LmlImage zeroinitializer, ptr %src, align 8
  %one = insertvalue %struct.LmlMIPMap zeroinitializer, i32 1, 0
  %repeat = insertvalue %struct.LmlMIPMap %one, i32 2, 1
  %bilinear = insertvalue %struct.LmlMIPMap %repeat, i32 1, 2
  %map = insertvalue %struct.LmlMIPMap %bilinear, ptr %level, 4
  store %struct.LmlMIPMap %map, ptr %mm, align 8
  ret i32 1
fail:
  ret i32 0
}

; v4 repeats the integer texels, not the UVs. Reducing UVs before
; scaling changes the fractional weights on non-power-of-two images.
define internal float @normal_channel(ptr %img, i32 %x, i32 %y, i32 %c, float %w00, float %w10, float %w01, float %w11) nounwind memory(read) alwaysinline {
entry:
  %x1 = add i32 %x, 1
  %y1 = add i32 %y, 1
  %a = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 2)
  %b = call float @pbrt_image_get_channel(ptr %img, i32 %x1, i32 %y, i32 %c, i32 2)
  %c0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y1, i32 %c, i32 2)
  %d = call float @pbrt_image_get_channel(ptr %img, i32 %x1, i32 %y1, i32 %c, i32 2)
  %wa = fmul float %w00, %a
  %wb = fmul float %w10, %b
  %wc = fmul float %w01, %c0
  %wd = fmul float %w11, %d
  %ab = fadd float %wa, %wb
  %abc = fadd float %ab, %wc
  %v = fadd float %abc, %wd
  ret float %v
}

define dso_local %struct.Vec3f @pbrt_normalmap_rgb(ptr %mm, float %u, float %v) nounwind memory(read) {
entry:
  %present = icmp ne ptr %mm, null
  br i1 %present, label %level, label %default
level:
  %lp = getelementptr %struct.LmlMIPMap, ptr %mm, i64 0, i32 4
  %img = load ptr, ptr %lp, align 8
  %loaded = icmp ne ptr %img, null
  br i1 %loaded, label %coords, label %default
coords:
  %w = load i32, ptr %img, align 4
  %hp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 1
  %h = load i32, ptr %hp, align 4
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %su = fmul float %u, %wf
  %sv = fmul float %v, %hf
  %x = fsub float %su, 0.5
  %y = fsub float %sv, 0.5
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %xok = fcmp olt float %ax, 2147483648.0
  %yok = fcmp olt float %ay, 2147483648.0
  %ok = and i1 %xok, %yok
  br i1 %ok, label %sample, label %default
sample:
  %xi = call float @llvm.floor.f32(float %x)
  %yi = call float @llvm.floor.f32(float %y)
  %ix = fptosi float %xi to i32
  %iy = fptosi float %yi to i32
  %dx = fsub float %x, %xi
  %dy = fsub float %y, %yi
  %sx = fsub float 1.0, %dx
  %sy = fsub float 1.0, %dy
  %w00 = fmul float %sx, %sy
  %w10 = fmul float %dx, %sy
  %w01 = fmul float %sx, %dy
  %w11 = fmul float %dx, %dy
  %r = call float @normal_channel(ptr %img, i32 %ix, i32 %iy, i32 0, float %w00, float %w10, float %w01, float %w11)
  %g = call float @normal_channel(ptr %img, i32 %ix, i32 %iy, i32 1, float %w00, float %w10, float %w01, float %w11)
  %b = call float @normal_channel(ptr %img, i32 %ix, i32 %iy, i32 2, float %w00, float %w10, float %w01, float %w11)
  %c1 = insertvalue %struct.Vec3f poison, float %r, 0
  %c2 = insertvalue %struct.Vec3f %c1, float %g, 1
  %rgb = insertvalue %struct.Vec3f %c2, float %b, 2
  ret %struct.Vec3f %rgb
default:
  ret %struct.Vec3f { float 0.5, float 0.5, float 1.0 }
}

define dso_local i32 @pbrt_mipmap_init(ptr %mm, ptr %src, i32 %wrap, i32 %filter_mode, float %max_aniso) nounwind {
entry:
  %r = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr %src, i32 %wrap, i32 %filter_mode, float %max_aniso, float 0.0, i1 false)
  ret i32 %r
}

define dso_local i32 @pbrt_mipmap_init_ex(ptr %mm, ptr %src, i32 %wrap, i32 %filter_mode, float %max_aniso, float %gamma, i1 %keep_alpha) nounwind {
entry:
  call void @pbrt_ensure_io_hooks()
  ; A disabled footprint does not change the requested interpolation.
  %dit = load i32, ptr @g_disable_img_tex, align 4
  %collapse = icmp ne i32 %dit, 0
  %r = call i32 @pbrt_texture_build(ptr %mm, ptr %src, i32 %wrap, i32 %filter_mode, float %max_aniso, float %gamma, i1 %keep_alpha, i1 %collapse)
  ret i32 %r
}

define dso_local void @pbrt_mipmap_free(ptr %mm) nounwind alwaysinline {
  call void @lml_mipmap_free(ptr %mm)
  ret void
}

define dso_local %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr captures(address_is_null) %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty) nounwind memory(read) {
  %sample = call <4 x float> @pbrt_texture_filter(ptr %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty, i1 false, i1 false)
  %result = call %struct.Vec3f @texture_rgb(<4 x float> %sample)
  ret %struct.Vec3f %result
}

define dso_local %struct.Vec3f @pbrt_mipmap_lookup_ewa(ptr captures(address_is_null) %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty) nounwind memory(read) {
  %sample = call <4 x float> @pbrt_texture_filter(ptr %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty, i1 false, i1 true)
  %result = call %struct.Vec3f @texture_rgb(<4 x float> %sample)
  ret %struct.Vec3f %result
}

define dso_local float @pbrt_mipmap_lookup_scalar(ptr captures(address_is_null) %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty) nounwind memory(read) {
  %sample = call <4 x float> @pbrt_texture_filter(ptr %mm, float %s, float %t, float %sx, float %tx, float %sy, float %ty, i1 true, i1 false)
  %result = extractelement <4 x float> %sample, i64 0
  ret float %result
}

; ============================================================================
; OpenEXR Forwarding Shims (via lml-ext/exr)
; ============================================================================

@film_seconds = internal global float 0.0, align 4

define dso_local float @pbrt_film_render_time() nounwind memory(read) {
entry:
  %v = load float, ptr @film_seconds, align 4
  ret float %v
}

define dso_local void @pbrt_exr_set_default_render_time_sec(float %sec) nounwind alwaysinline {
  store float %sec, ptr @film_seconds, align 4
  call void @lml_exr_set_default_render_time_sec(float %sec)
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

define dso_local i32 @pbrt_exr_huffman_decompress_u16(ptr %src, i64 %src_len, ptr %dst_u16, i64 %dst_count) nounwind alwaysinline {
  %r = call i32 @lml_exr_huffman_decompress_u16(ptr %src, i64 %src_len, ptr %dst_u16, i64 %dst_count)
  ret i32 %r
}

define dso_local void @pbrt_exr_wav2d_decode_inplace(ptr %buf, i64 %i0, i32 %nx, i32 %ox, i32 %ny, i32 %oy, i16 %mx) nounwind alwaysinline {
  call void @lml_exr_wav2d_decode_inplace(ptr %buf, i64 %i0, i32 %nx, i32 %ox, i32 %ny, i32 %oy, i16 %mx)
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

define dso_local void @pbrt_exr_dwa_idct8x8_inplace(ptr %data, i32 %zeroed_rows) nounwind alwaysinline {
  call void @lml_exr_dwa_idct8x8_inplace(ptr %data, i32 %zeroed_rows)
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

define dso_local i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %buf, i64 %len, ptr %out_w, ptr %out_h, ptr %out_nch, ptr %out_fmt, ptr %out_pixels_f32) nounwind {
entry:
  call void @pbrt_ensure_io_hooks()
  %r = call i32 @lml_exr_decode_interleaved_f32_alloc(ptr %buf, i64 %len, ptr %out_w, ptr %out_h, ptr %out_nch, ptr %out_fmt, ptr %out_pixels_f32)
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
  %r = call i32 @pbrt_ply_read_with_flags(ptr %path, ptr %out_mesh, i32 0)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_read_with_flags(ptr %path, ptr %out_mesh, i32 %flags) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_file_with_flags(ptr %path, ptr %out_mesh, i32 %flags)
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
