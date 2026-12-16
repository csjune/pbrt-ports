; lib/io/ptex.ll -- Zero-CRT pure LLVM IR Disney Ptex reader & UV filter.
; Supports Ptex v1 Quad & Triangle meshes, UInt8/UInt16/Half/Float texels,
; Constant/Zipped/DiffZipped/Tiled face encodings, face edits, border modes
; (Clamp/Black/Periodic), cross-edge adjacent face lookups, point/bilinear/filtered eval.

%struct.Vec3f = type { float, float, float }

; On-disk 20-byte FaceInfo record (identical layout in memory)
%struct.PbrtPtexFaceInfo = type { i8, i8, i8, i8, i32, i32, i32, i32 }
; 0: ulog2 (i8), 1: vlog2 (i8), 2: adjedges (u8), 3: flags (u8)
; 4: adjface0, 5: adjface1, 6: adjface2, 7: adjface3

; On-disk 16-byte LevelInfo record
%struct.PbrtPtexLevelInfo = type { i64, i32, i32 }
; 0: leveldatasize, 1: levelheadersize, 2: nfaces

; Lazily decoded per-face cache entry (16 bytes)
%struct.PbrtPtexFaceData = type { ptr, i32, i8, i8, i8, i8 }
; 0: data, 1: data_bytes, 2: ulog2, 3: vlog2, 4: is_constant, 5: owned

; Main Ptex texture handle (112 bytes, align 8)
%struct.PbrtPtex = type {
  ptr, i64,       ; 0: file_buf, 1: file_len
  i32, i32,       ; 2: meshtype (0=Tri,1=Quad), 3: datatype (0=U8,1=U16,2=Half,3=Float)
  i32, i32,       ; 4: alphachan, 5: nchannels
  i32, i32,       ; 6: nlevels, 7: nfaces
  i32, i32,       ; 8: pixelsize, 9: ubordermode (0=Clamp,1=Black,2=Periodic)
  i32, i32,       ; 10: vbordermode, 11: edgefiltermode
  ptr,            ; 12: faceinfos (%struct.PbrtPtexFaceInfo[nfaces])
  ptr,            ; 13: constdata (u8[nfaces * pixelsize])
  ptr,            ; 14: levelinfos (%struct.PbrtPtexLevelInfo[nlevels])
  ptr,            ; 15: level_offsets (i64[nlevels])
  ptr,            ; 16: l0_fdh (u32[l0_nfaces])
  ptr,            ; 17: l0_offsets (i64[l0_nfaces])
  ptr             ; 18: l0_faces (%struct.PbrtPtexFaceData[nfaces])
}

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @llvm.floor.f32(float)
declare i1 @llvm.expect.i1(i1, i1)

declare ptr @pbrt_read_entire_file(ptr, ptr)
declare i32 @lml_zlib_decompress(ptr, i64, ptr, i64, ptr)
declare float @pbrt_clampf(float, float, float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare void @lml_thread_yield()

; ============================================================================
; Internal Helpers: DataSize, DecodeDifference, Interleave, Texel Conversion
; ============================================================================

define internal i32 @ptex_data_size(i32 %dt) nounwind memory(none) {
entry:
  %is0 = icmp eq i32 %dt, 0
  %is3 = icmp eq i32 %dt, 3
  %s0 = select i1 %is3, i32 4, i32 2
  %s1 = select i1 %is0, i32 1, i32 %s0
  ret i32 %s1
}

define internal void @ptex_decode_diff(ptr %data, i64 %size, i32 %dt) nounwind {
entry:
  %is_u8 = icmp eq i32 %dt, 0
  br i1 %is_u8, label %u8_chk, label %chk_u16

u8_chk:
  %u8_ok = icmp sgt i64 %size, 0
  br i1 %u8_ok, label %u8_loop, label %done
u8_loop:
  %i = phi i64 [ 0, %u8_chk ], [ %i1, %u8_loop ]
  %prev8 = phi i8 [ 0, %u8_chk ], [ %v8, %u8_loop ]
  %p8 = getelementptr i8, ptr %data, i64 %i
  %cur8 = load i8, ptr %p8, align 1
  %v8 = add i8 %cur8, %prev8
  store i8 %v8, ptr %p8, align 1
  %i1 = add i64 %i, 1
  %m8 = icmp slt i64 %i1, %size
  br i1 %m8, label %u8_loop, label %done

chk_u16:
  %is_u16 = icmp eq i32 %dt, 1
  br i1 %is_u16, label %u16_chk, label %done
u16_chk:
  %n16 = lshr i64 %size, 1
  %u16_ok = icmp sgt i64 %n16, 0
  br i1 %u16_ok, label %u16_loop, label %done
u16_loop:
  %j = phi i64 [ 0, %u16_chk ], [ %j1, %u16_loop ]
  %prev16 = phi i16 [ 0, %u16_chk ], [ %v16, %u16_loop ]
  %p16 = getelementptr i16, ptr %data, i64 %j
  %cur16 = load i16, ptr %p16, align 1
  %v16 = add i16 %cur16, %prev16
  store i16 %v16, ptr %p16, align 1
  %j1 = add i64 %j, 1
  %m16 = icmp slt i64 %j1, %n16
  br i1 %m16, label %u16_loop, label %done

done:
  ret void
}

; Interleave planar channel block (src) into interleaved row-major dst with byte stride dstride.
; src layout: channel c, row y, col x -> element index ((c * vw + y) * uw + x).
define internal void @ptex_interleave(ptr %src, i32 %uw, i32 %vw, ptr %dst, i64 %dstride, i32 %dt, i32 %nchan) nounwind {
entry:
  %dsz32 = call i32 @ptex_data_size(i32 %dt)
  %dsz = sext i32 %dsz32 to i64
  %uw64 = sext i32 %uw to i64
  %vw64 = sext i32 %vw to i64
  %nc64 = sext i32 %nchan to i64
  %pxsz = mul i64 %nc64, %dsz
  %plane_elems = mul i64 %uw64, %vw64
  %plane_bytes = mul i64 %plane_elems, %dsz
  %row_src_bytes = mul i64 %uw64, %dsz
  br label %c_loop

c_loop:
  %c = phi i64 [ 0, %entry ], [ %c1, %c_next ]
  %c_done = icmp sge i64 %c, %nc64
  br i1 %c_done, label %fin, label %y_init

y_init:
  %src_c_off = mul i64 %c, %plane_bytes
  %dst_c_off = mul i64 %c, %dsz
  br label %y_loop

y_loop:
  %y = phi i64 [ 0, %y_init ], [ %y1, %y_next ]
  %y_done = icmp sge i64 %y, %vw64
  br i1 %y_done, label %c_next, label %x_init

x_init:
  %sy_off = mul i64 %y, %row_src_bytes
  %srow_off = add i64 %src_c_off, %sy_off
  %dy_off = mul i64 %y, %dstride
  %drow_off = add i64 %dy_off, %dst_c_off
  br label %x_loop

x_loop:
  %x = phi i64 [ 0, %x_init ], [ %x1, %x_next ]
  %x_done = icmp sge i64 %x, %uw64
  br i1 %x_done, label %y_next, label %x_copy

x_copy:
  %sx_off = mul i64 %x, %dsz
  %s_off = add i64 %srow_off, %sx_off
  %dx_off = mul i64 %x, %pxsz
  %d_off = add i64 %drow_off, %dx_off
  %sp = getelementptr i8, ptr %src, i64 %s_off
  %dp = getelementptr i8, ptr %dst, i64 %d_off
  %is1 = icmp eq i64 %dsz, 1
  br i1 %is1, label %cp1, label %chk2
cp1:
  %v1 = load i8, ptr %sp, align 1
  store i8 %v1, ptr %dp, align 1
  br label %x_next
chk2:
  %is2 = icmp eq i64 %dsz, 2
  br i1 %is2, label %cp2, label %cp4
cp2:
  %v2 = load i16, ptr %sp, align 1
  store i16 %v2, ptr %dp, align 1
  br label %x_next
cp4:
  %v4 = load i32, ptr %sp, align 1
  store i32 %v4, ptr %dp, align 1
  br label %x_next

x_next:
  %x1 = add i64 %x, 1
  br label %x_loop

y_next:
  %y1 = add i64 %y, 1
  br label %y_loop

c_next:
  %c1 = add i64 %c, 1
  br label %c_loop

fin:
  ret void
}

; Convert one interleaved pixel at %px_bytes to normalized float values in %out_floats.
define internal void @ptex_convert_pixel(ptr noalias captures(none) %px_bytes, i32 %dt, i32 %total_ch, i32 %first_chan, i32 %n_out, ptr noalias captures(none) %out_floats) nounwind {
entry:
  %n_ok = icmp sgt i32 %n_out, 0
  br i1 %n_ok, label %zero_loop, label %ret_done

zero_loop:
  %zi = phi i32 [ 0, %entry ], [ %zi1, %zero_loop ]
  %zi64 = zext nneg i32 %zi to i64
  %zp = getelementptr inbounds float, ptr %out_floats, i64 %zi64
  store float 0.0, ptr %zp, align 4
  %zi1 = add nuw nsw i32 %zi, 1
  %zm = icmp slt i32 %zi1, %n_out
  br i1 %zm, label %zero_loop, label %chk_range

chk_range:
  %fc_ok = icmp sge i32 %first_chan, 0
  %rem = sub i32 %total_ch, %first_chan
  %has_rem = icmp sgt i32 %rem, 0
  %go = and i1 %fc_ok, %has_rem
  br i1 %go, label %conv_init, label %ret_done

conv_init:
  %lt_rem = icmp slt i32 %n_out, %rem
  %cnt = select i1 %lt_rem, i32 %n_out, i32 %rem
  %dsz32 = call i32 @ptex_data_size(i32 %dt)
  %dsz = zext nneg i32 %dsz32 to i64
  %fc64 = zext nneg i32 %first_chan to i64
  %base_off = mul nuw nsw i64 %fc64, %dsz
  %base_p = getelementptr inbounds i8, ptr %px_bytes, i64 %base_off
  br label %conv_loop

conv_loop:
  %i = phi i32 [ 0, %conv_init ], [ %i1, %conv_next ]
  %i64 = zext nneg i32 %i to i64
  %off = mul nuw nsw i64 %i64, %dsz
  %sp = getelementptr inbounds i8, ptr %base_p, i64 %off
  %is_u8 = icmp eq i32 %dt, 0
  br i1 %is_u8, label %ld_u8, label %chk_u16

ld_u8:
  %b8 = load i8, ptr %sp, align 1
  %u8f = uitofp i8 %b8 to float
  %v_u8 = fmul contract nsz float %u8f, 0x3F70101020000000 ; 1/255
  br label %st_val

chk_u16:
  %is_u16 = icmp eq i32 %dt, 1
  br i1 %is_u16, label %ld_u16, label %chk_half

ld_u16:
  %b16 = load i16, ptr %sp, align 1
  %u16f = uitofp i16 %b16 to float
  %v_u16 = fmul contract nsz float %u16f, 0x3EF0001000000000 ; 1/65535
  br label %st_val

chk_half:
  %is_half = icmp eq i32 %dt, 2
  br i1 %is_half, label %ld_half, label %ld_f32

ld_half:
  %h16 = load half, ptr %sp, align 1
  %v_half = fpext half %h16 to float
  br label %st_val

ld_f32:
  %v_f32 = load float, ptr %sp, align 1
  br label %st_val

st_val:
  %val = phi float [ %v_u8, %ld_u8 ], [ %v_u16, %ld_u16 ], [ %v_half, %ld_half ], [ %v_f32, %ld_f32 ]
  %dp = getelementptr inbounds float, ptr %out_floats, i64 %i64
  store float %val, ptr %dp, align 4
  br label %conv_next

conv_next:
  %i1 = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %i1, %cnt
  br i1 %more, label %conv_loop, label %ret_done

ret_done:
  ret void
}

; Convert single channel %ch of pixel at %px to float (inlined into interior fast paths)
define internal float @ptex_load_chan(ptr noalias captures(none) %px, i32 %dt, i64 %ch) nounwind memory(read) alwaysinline {
entry:
  switch i32 %dt, label %ld_f32 [
    i32 0, label %ld_u8
    i32 1, label %ld_u16
    i32 2, label %ld_half
  ]
ld_u8:
  %p8 = getelementptr inbounds i8, ptr %px, i64 %ch
  %b8 = load i8, ptr %p8, align 1
  %u8f = uitofp i8 %b8 to float
  %v8 = fmul contract nsz float %u8f, 0x3F70101020000000
  ret float %v8
ld_u16:
  %p16 = getelementptr inbounds i16, ptr %px, i64 %ch
  %b16 = load i16, ptr %p16, align 1
  %u16f = uitofp i16 %b16 to float
  %v16 = fmul contract nsz float %u16f, 0x3EF0001000000000
  ret float %v16
ld_half:
  %ph = getelementptr inbounds half, ptr %px, i64 %ch
  %bh = load half, ptr %ph, align 1
  %vh = fpext half %bh to float
  ret float %vh
ld_f32:
  %pf = getelementptr inbounds float, ptr %px, i64 %ch
  %vf = load float, ptr %pf, align 1
  ret float %vf
}

; Direct 4-tap bilinear interpolation of channel %ch across 4 in-tile pixel pointers
define internal float @ptex_bilerp_chan(ptr captures(none) %p00, ptr captures(none) %p10, ptr captures(none) %p01, ptr captures(none) %p11, i32 %dt, i64 %ch, float %w00, float %w10, float %w01, float %w11) nounwind memory(read) alwaysinline {
entry:
  switch i32 %dt, label %b_f32 [
    i32 0, label %b_u8
    i32 1, label %b_u16
    i32 2, label %b_half
  ]
b_u8:
  %u8p00 = getelementptr inbounds i8, ptr %p00, i64 %ch
  %u8p10 = getelementptr inbounds i8, ptr %p10, i64 %ch
  %u8p01 = getelementptr inbounds i8, ptr %p01, i64 %ch
  %u8p11 = getelementptr inbounds i8, ptr %p11, i64 %ch
  %u8_00 = load i8, ptr %u8p00, align 1
  %u8_10 = load i8, ptr %u8p10, align 1
  %u8_01 = load i8, ptr %u8p01, align 1
  %u8_11 = load i8, ptr %u8p11, align 1
  %f8_00 = uitofp i8 %u8_00 to float
  %f8_10 = uitofp i8 %u8_10 to float
  %f8_01 = uitofp i8 %u8_01 to float
  %f8_11 = uitofp i8 %u8_11 to float
  %s8_0 = fmul contract nsz float %w00, %f8_00
  %s8_1 = call contract nsz float @llvm.fmuladd.f32(float %w10, float %f8_10, float %s8_0)
  %s8_2 = call contract nsz float @llvm.fmuladd.f32(float %w01, float %f8_01, float %s8_1)
  %s8_3 = call contract nsz float @llvm.fmuladd.f32(float %w11, float %f8_11, float %s8_2)
  %r8 = fmul contract nsz float %s8_3, 0x3F70101020000000
  ret float %r8
b_u16:
  %u16p00 = getelementptr inbounds i16, ptr %p00, i64 %ch
  %u16p10 = getelementptr inbounds i16, ptr %p10, i64 %ch
  %u16p01 = getelementptr inbounds i16, ptr %p01, i64 %ch
  %u16p11 = getelementptr inbounds i16, ptr %p11, i64 %ch
  %u16_00 = load i16, ptr %u16p00, align 1
  %u16_10 = load i16, ptr %u16p10, align 1
  %u16_01 = load i16, ptr %u16p01, align 1
  %u16_11 = load i16, ptr %u16p11, align 1
  %f16_00 = uitofp i16 %u16_00 to float
  %f16_10 = uitofp i16 %u16_10 to float
  %f16_01 = uitofp i16 %u16_01 to float
  %f16_11 = uitofp i16 %u16_11 to float
  %s16_0 = fmul contract nsz float %w00, %f16_00
  %s16_1 = call contract nsz float @llvm.fmuladd.f32(float %w10, float %f16_10, float %s16_0)
  %s16_2 = call contract nsz float @llvm.fmuladd.f32(float %w01, float %f16_01, float %s16_1)
  %s16_3 = call contract nsz float @llvm.fmuladd.f32(float %w11, float %f16_11, float %s16_2)
  %r16 = fmul contract nsz float %s16_3, 0x3EF0001000000000
  ret float %r16
b_half:
  %hp00 = getelementptr inbounds half, ptr %p00, i64 %ch
  %hp10 = getelementptr inbounds half, ptr %p10, i64 %ch
  %hp01 = getelementptr inbounds half, ptr %p01, i64 %ch
  %hp11 = getelementptr inbounds half, ptr %p11, i64 %ch
  %h00 = load half, ptr %hp00, align 1
  %h10 = load half, ptr %hp10, align 1
  %h01 = load half, ptr %hp01, align 1
  %h11 = load half, ptr %hp11, align 1
  %fh00 = fpext half %h00 to float
  %fh10 = fpext half %h10 to float
  %fh01 = fpext half %h01 to float
  %fh11 = fpext half %h11 to float
  %sh0 = fmul contract nsz float %w00, %fh00
  %sh1 = call contract nsz float @llvm.fmuladd.f32(float %w10, float %fh10, float %sh0)
  %sh2 = call contract nsz float @llvm.fmuladd.f32(float %w01, float %fh01, float %sh1)
  %sh3 = call contract nsz float @llvm.fmuladd.f32(float %w11, float %fh11, float %sh2)
  ret float %sh3
b_f32:
  %fp00 = getelementptr inbounds float, ptr %p00, i64 %ch
  %fp10 = getelementptr inbounds float, ptr %p10, i64 %ch
  %fp01 = getelementptr inbounds float, ptr %p01, i64 %ch
  %fp11 = getelementptr inbounds float, ptr %p11, i64 %ch
  %ff00 = load float, ptr %fp00, align 1
  %ff10 = load float, ptr %fp10, align 1
  %ff01 = load float, ptr %fp01, align 1
  %ff11 = load float, ptr %fp11, align 1
  %sf0 = fmul contract nsz float %w00, %ff00
  %sf1 = call contract nsz float @llvm.fmuladd.f32(float %w10, float %ff10, float %sf0)
  %sf2 = call contract nsz float @llvm.fmuladd.f32(float %w01, float %ff01, float %sf1)
  %sf3 = call contract nsz float @llvm.fmuladd.f32(float %w11, float %ff11, float %sf2)
  ret float %sf3
}

; ============================================================================
; Open & Close Ptex File / Memory Buffer
; ============================================================================

define dso_local i32 @pbrt_ptex_open_mem(ptr %buf, i64 %len, ptr %out_ptex) nounwind {
entry:
  %zlen = alloca i64, align 8
  %ext_buf = alloca [40 x i8], align 8
  %op_null = icmp eq ptr %out_ptex, null
  br i1 %op_null, label %fail, label %init_out

init_out:
  call void @llvm.memset.p0.i8.i64(ptr %out_ptex, i8 0, i64 112, i1 false)

  %buf_ok = icmp ne ptr %buf, null
  %ge64 = icmp sge i64 %len, 64
  %in_ok = and i1 %buf_ok, %ge64
  br i1 %in_ok, label %chk_hdr, label %fail

chk_hdr:
  %magic = load i32, ptr %buf, align 1
  %p_ver = getelementptr i8, ptr %buf, i64 4
  %p_mt = getelementptr i8, ptr %buf, i64 8
  %p_dt = getelementptr i8, ptr %buf, i64 12
  %p_ac = getelementptr i8, ptr %buf, i64 16
  %p_nc = getelementptr i8, ptr %buf, i64 20
  %p_nl = getelementptr i8, ptr %buf, i64 22
  %p_nf = getelementptr i8, ptr %buf, i64 24
  %p_ehs = getelementptr i8, ptr %buf, i64 28
  %p_fis = getelementptr i8, ptr %buf, i64 32
  %p_cds = getelementptr i8, ptr %buf, i64 36
  %p_lis = getelementptr i8, ptr %buf, i64 40
  %p_lds = getelementptr i8, ptr %buf, i64 48
  %p_mdz = getelementptr i8, ptr %buf, i64 56

  %ver = load i32, ptr %p_ver, align 1
  %mt = load i32, ptr %p_mt, align 1
  %dt = load i32, ptr %p_dt, align 1
  %ac = load i32, ptr %p_ac, align 1
  %nc16 = load i16, ptr %p_nc, align 1
  %nl16 = load i16, ptr %p_nl, align 1
  %nf = load i32, ptr %p_nf, align 1
  %ehs = load i32, ptr %p_ehs, align 1
  %fis = load i32, ptr %p_fis, align 1
  %cds = load i32, ptr %p_cds, align 1
  %lis = load i32, ptr %p_lis, align 1
  %lds = load i64, ptr %p_lds, align 1
  %mdz = load i32, ptr %p_mdz, align 1

  %ok_m = icmp eq i32 %magic, 2019914832 ; 'Ptex' LE 0x78657450
  %ok_v = icmp eq i32 %ver, 1
  %ok_mt = icmp ule i32 %mt, 1
  %ok_dt = icmp ule i32 %dt, 3
  %nc = zext i16 %nc16 to i32
  %nl = zext i16 %nl16 to i32
  ; Conservative DoS caps: 1 <= nchans <= 64, 1 <= nfaces <= 16777216
  %ok_nc0 = icmp sgt i32 %nc, 0
  %ok_nc1 = icmp sle i32 %nc, 64
  %ok_nc = and i1 %ok_nc0, %ok_nc1
  %ok_nl = icmp sgt i32 %nl, 0
  %ok_nf0 = icmp sgt i32 %nf, 0
  %ok_nf1 = icmp sle i32 %nf, 16777216
  %ok_nf = and i1 %ok_nf0, %ok_nf1
  %a0 = and i1 %ok_m, %ok_v
  %a1 = and i1 %ok_mt, %ok_dt
  %a2 = and i1 %ok_nc, %ok_nl
  %a01 = and i1 %a0, %a1
  %a23 = and i1 %a2, %ok_nf
  %hdr_ok = and i1 %a01, %a23
  br i1 %hdr_ok, label %read_ext, label %fail

read_ext:
  ; Copy extended header (up to 40 bytes)
  %ext_p0 = getelementptr [40 x i8], ptr %ext_buf, i64 0, i64 0
  call void @llvm.memset.p0.i8.i64(ptr %ext_p0, i8 0, i64 40, i1 false)
  %ehs64 = zext i32 %ehs to i64
  %rem_eh = sub i64 %len, 64
  %eh_fit = icmp ule i64 %ehs64, %rem_eh
  br i1 %eh_fit, label %copy_ext, label %fail

copy_ext:
  %gt40 = icmp ugt i64 %ehs64, 40
  %eh_cpy = select i1 %gt40, i64 40, i64 %ehs64
  %eh_src = getelementptr i8, ptr %buf, i64 64
  call void @llvm.memcpy.p0.p0.i64(ptr %ext_p0, ptr %eh_src, i64 %eh_cpy, i1 false)

  %ub_p = getelementptr i8, ptr %ext_p0, i64 0
  %vb_p = getelementptr i8, ptr %ext_p0, i64 4
  %ef_p = getelementptr i8, ptr %ext_p0, i64 6
  %lmdhz_p = getelementptr i8, ptr %ext_p0, i64 8
  %lmdd_p = getelementptr i8, ptr %ext_p0, i64 16
  %eds_p = getelementptr i8, ptr %ext_p0, i64 24
  %edp_p = getelementptr i8, ptr %ext_p0, i64 32

  %ub16 = load i16, ptr %ub_p, align 1
  %vb16 = load i16, ptr %vb_p, align 1
  %ef16 = load i16, ptr %ef_p, align 1
  %lmdhz32 = load i32, ptr %lmdhz_p, align 1
  %lmdd = load i64, ptr %lmdd_p, align 1
  %eds = load i64, ptr %eds_p, align 1
  %edp_hdr = load i64, ptr %edp_p, align 1

  %ub = zext i16 %ub16 to i32
  %vb = zext i16 %vb16 to i32
  %ef = zext i16 %ef16 to i32

  ; Compute section file offsets & validate bounds without signed overflow
  %fis64 = zext i32 %fis to i64
  %cds64 = zext i32 %cds to i64
  %lis64 = zext i32 %lis to i64
  %mdz64 = zext i32 %mdz to i64
  %lmdhz64 = zext i32 %lmdhz32 to i64

  %fi_pos = add i64 64, %ehs64
  %rem_fi = sub i64 %len, %fi_pos
  %ok_fi_b = icmp ule i64 %fis64, %rem_fi
  br i1 %ok_fi_b, label %chk_cd_b, label %fail

chk_cd_b:
  %cd_pos = add i64 %fi_pos, %fis64
  %rem_cd = sub i64 %len, %cd_pos
  %ok_cd_b = icmp ule i64 %cds64, %rem_cd
  br i1 %ok_cd_b, label %chk_li_b, label %fail

chk_li_b:
  %li_pos = add i64 %cd_pos, %cds64
  %rem_li = sub i64 %len, %li_pos
  %nl64 = sext i32 %nl to i64
  %need_lis = mul i64 %nl64, 16
  %ok_lis0 = icmp uge i64 %lis64, %need_lis
  %ok_lis1 = icmp ule i64 %lis64, %rem_li
  %ok_li_b = and i1 %ok_lis0, %ok_lis1
  br i1 %ok_li_b, label %chk_ld_b, label %fail

chk_ld_b:
  %ld_pos = add i64 %li_pos, %lis64
  %rem_ld = sub i64 %len, %ld_pos
  %ok_lds = icmp ule i64 %lds, %rem_ld
  br i1 %ok_lds, label %alloc_core, label %fail

alloc_core:
  %ld_end = add i64 %ld_pos, %lds
  ; Copy input buffer so PbrtPtex owns its backing bytes cleanly
  %fcopy = call ptr @lml_alloc_zero(i64 %len)
  %fc_null = icmp eq ptr %fcopy, null
  br i1 %fc_null, label %fail, label %init_fields

init_fields:
  call void @llvm.memcpy.p0.p0.i64(ptr %fcopy, ptr %buf, i64 %len, i1 false)
  %dsz = call i32 @ptex_data_size(i32 %dt)
  %pxsz = mul i32 %dsz, %nc

  %o0 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 0
  %o1 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 1
  %o2 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 2
  %o3 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 3
  %o4 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 4
  %o5 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 5
  %o6 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 6
  %o7 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 7
  %o8 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 8
  %o9 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 9
  %o10 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 10
  %o11 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 11
  store ptr %fcopy, ptr %o0, align 8
  store i64 %len, ptr %o1, align 8
  store i32 %mt, ptr %o2, align 4
  store i32 %dt, ptr %o3, align 4
  store i32 %ac, ptr %o4, align 4
  store i32 %nc, ptr %o5, align 4
  store i32 %nl, ptr %o6, align 4
  store i32 %nf, ptr %o7, align 4
  store i32 %pxsz, ptr %o8, align 4
  store i32 %ub, ptr %o9, align 4
  store i32 %vb, ptr %o10, align 4
  store i32 %ef, ptr %o11, align 4

  ; 1. Decompress FaceInfo array (nfaces * 20 bytes)
  %nf64 = sext i32 %nf to i64
  %fi_uncomp = mul i64 %nf64, 20
  %fi_arr = call ptr @lml_alloc_zero(i64 %fi_uncomp)
  %o12 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 12
  store ptr %fi_arr, ptr %o12, align 8
  %fi_null = icmp eq ptr %fi_arr, null
  br i1 %fi_null, label %fail_free, label %decomp_fi

decomp_fi:
  %fi_src = getelementptr i8, ptr %fcopy, i64 %fi_pos
  %fi_ok = call i32 @lml_zlib_decompress(ptr %fi_src, i64 %fis64, ptr %fi_arr, i64 %fi_uncomp, ptr %zlen)
  %fi_dl = load i64, ptr %zlen, align 8
  %fi_g0 = icmp ne i32 %fi_ok, 0
  %fi_g1 = icmp eq i64 %fi_dl, %fi_uncomp
  %fi_good = and i1 %fi_g0, %fi_g1
  br i1 %fi_good, label %read_const, label %fail_free

read_const:
  ; 2. Decompress ConstData (nfaces * pixelsize bytes; cap at 256 MiB)
  %pxsz64 = sext i32 %pxsz to i64
  %cd_uncomp = mul i64 %nf64, %pxsz64
  %cd_cap_ok = icmp sle i64 %cd_uncomp, 268435456
  br i1 %cd_cap_ok, label %alloc_cd, label %fail_free
alloc_cd:
  %cd_arr = call ptr @lml_alloc_zero(i64 %cd_uncomp)
  %o13 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 13
  store ptr %cd_arr, ptr %o13, align 8
  %cd_null = icmp eq ptr %cd_arr, null
  br i1 %cd_null, label %fail_free, label %decomp_cd

decomp_cd:
  %cd_src = getelementptr i8, ptr %fcopy, i64 %cd_pos
  %cd_ok = call i32 @lml_zlib_decompress(ptr %cd_src, i64 %cds64, ptr %cd_arr, i64 %cd_uncomp, ptr %zlen)
  %cd_dl = load i64, ptr %zlen, align 8
  %cd_g0 = icmp ne i32 %cd_ok, 0
  %cd_g1 = icmp eq i64 %cd_dl, %cd_uncomp
  %cd_good = and i1 %cd_g0, %cd_g1
  br i1 %cd_good, label %read_levels, label %fail_free

read_levels:
  ; 3. Read LevelInfo array & compute per-level file offsets
  %li_arr = call ptr @lml_alloc_zero(i64 %need_lis)
  %lo_bytes = shl i64 %nl64, 3
  %lo_arr = call ptr @lml_alloc_zero(i64 %lo_bytes)
  %o14 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 14
  %o15 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 15
  store ptr %li_arr, ptr %o14, align 8
  store ptr %lo_arr, ptr %o15, align 8
  %li_ok = icmp ne ptr %li_arr, null
  %lo_ok = icmp ne ptr %lo_arr, null
  %lilo_ok = and i1 %li_ok, %lo_ok
  br i1 %lilo_ok, label %copy_levels, label %fail_free

copy_levels:
  %li_src = getelementptr i8, ptr %fcopy, i64 %li_pos
  call void @llvm.memcpy.p0.p0.i64(ptr %li_arr, ptr %li_src, i64 %need_lis, i1 false)
  br label %lv_loop

lv_loop:
  %li = phi i64 [ 0, %copy_levels ], [ %li1, %lv_loop ]
  %lpos = phi i64 [ %ld_pos, %copy_levels ], [ %lpos1, %lv_loop ]
  %lop = getelementptr i64, ptr %lo_arr, i64 %li
  store i64 %lpos, ptr %lop, align 8
  %lip_sz = getelementptr %struct.PbrtPtexLevelInfo, ptr %li_arr, i64 %li, i32 0
  %lv_sz = load i64, ptr %lip_sz, align 1
  %lpos1 = add i64 %lpos, %lv_sz
  %li1 = add i64 %li, 1
  %lmore = icmp slt i64 %li1, %nl64
  br i1 %lmore, label %lv_loop, label %read_l0

read_l0:
  ; 4. Read Level 0 FaceDataHeaders & compute Level 0 face data offsets
  %l0_lhs_p = getelementptr %struct.PbrtPtexLevelInfo, ptr %li_arr, i64 0, i32 1
  %l0_nf_p = getelementptr %struct.PbrtPtexLevelInfo, ptr %li_arr, i64 0, i32 2
  %l0_lhs32 = load i32, ptr %l0_lhs_p, align 1
  %l0_nf32 = load i32, ptr %l0_nf_p, align 1
  %l0_lhs = zext i32 %l0_lhs32 to i64
  %l0_nf = zext i32 %l0_nf32 to i64
  %l0_ok_nf = icmp eq i64 %l0_nf, %nf64
  %rem_l0 = sub i64 %len, %ld_pos
  %l0_ok_b = icmp ule i64 %l0_lhs, %rem_l0
  %l0_ok = and i1 %l0_ok_nf, %l0_ok_b
  br i1 %l0_ok, label %decomp_l0, label %fail_free

decomp_l0:
  %l0_hdr_end = add i64 %ld_pos, %l0_lhs
  %fdh_bytes = shl i64 %nf64, 2
  %fdh_arr = call ptr @lml_alloc_zero(i64 %fdh_bytes)
  %off_bytes = shl i64 %nf64, 3
  %off_arr = call ptr @lml_alloc_zero(i64 %off_bytes)
  %faces_bytes = shl i64 %nf64, 4 ; sizeof(PbrtPtexFaceData) == 16
  %faces_arr = call ptr @lml_alloc_zero(i64 %faces_bytes)
  %o16 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 16
  %o17 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 17
  %o18 = getelementptr %struct.PbrtPtex, ptr %out_ptex, i64 0, i32 18
  store ptr %fdh_arr, ptr %o16, align 8
  store ptr %off_arr, ptr %o17, align 8
  store ptr %faces_arr, ptr %o18, align 8
  %al_f0 = icmp ne ptr %fdh_arr, null
  %al_f1 = icmp ne ptr %off_arr, null
  %al_f2 = icmp ne ptr %faces_arr, null
  %al_f01 = and i1 %al_f0, %al_f1
  %al_all = and i1 %al_f01, %al_f2
  br i1 %al_all, label %decomp_l0_run, label %fail_free

decomp_l0_run:
  %l0_src = getelementptr i8, ptr %fcopy, i64 %ld_pos
  %fdh_ok = call i32 @lml_zlib_decompress(ptr %l0_src, i64 %l0_lhs, ptr %fdh_arr, i64 %fdh_bytes, ptr %zlen)
  %fdh_dl = load i64, ptr %zlen, align 8
  %fdh_g0 = icmp ne i32 %fdh_ok, 0
  %fdh_g1 = icmp eq i64 %fdh_dl, %fdh_bytes
  %fdh_good = and i1 %fdh_g0, %fdh_g1
  br i1 %fdh_good, label %comp_offs, label %fail_free

comp_offs:
  br label %off_loop
off_loop:
  %oi = phi i64 [ 0, %comp_offs ], [ %oi1, %off_loop ]
  %cur_off = phi i64 [ %l0_hdr_end, %comp_offs ], [ %next_off, %off_loop ]
  %ofp = getelementptr i64, ptr %off_arr, i64 %oi
  store i64 %cur_off, ptr %ofp, align 8
  %fdp = getelementptr i32, ptr %fdh_arr, i64 %oi
  %fdv = load i32, ptr %fdp, align 4
  %bsz32 = and i32 %fdv, 1073741823 ; 0x3FFFFFFF
  %bsz64 = zext i32 %bsz32 to i64
  %next_off = add i64 %cur_off, %bsz64
  %oi1 = add i64 %oi, 1
  %omore = icmp slt i64 %oi1, %nf64
  br i1 %omore, label %off_loop, label %scan_edits

scan_edits:
  ; 5. Apply optional EditData section safely without signed overflow or negative offsets
  %rem_e0 = sub i64 %len, %ld_end
  %fit_md = icmp ule i64 %mdz64, %rem_e0
  br i1 %fit_md, label %se_s1, label %se_no_base
se_s1:
  %rem_e1 = sub i64 %rem_e0, %mdz64
  %fit_bar = icmp uge i64 %rem_e1, 8
  br i1 %fit_bar, label %se_s2, label %se_no_base
se_s2:
  %rem_e2 = sub i64 %rem_e1, 8
  %fit_lmdh = icmp ule i64 %lmdhz64, %rem_e2
  br i1 %fit_lmdh, label %se_s3, label %se_no_base
se_s3:
  %rem_e3 = sub i64 %rem_e2, %lmdhz64
  %fit_lmdd = icmp ule i64 %lmdd, %rem_e3
  br i1 %fit_lmdd, label %se_have_base, label %se_no_base
se_have_base:
  %rem_e4 = sub i64 %rem_e3, %lmdd
  %p_a3_ok = sub i64 %len, %rem_e4
  br label %se_pick_start
se_no_base:
  br label %se_pick_start

se_pick_start:
  %p_a3 = phi i64 [ %p_a3_ok, %se_have_base ], [ %len, %se_no_base ]
  ; Reject negative or out-of-range edp_hdr; only advance ed_start if edp_hdr in (p_a3, len]
  %edp_in_range0 = icmp ule i64 %edp_hdr, %len
  %edp_gt_base = icmp ugt i64 %edp_hdr, %p_a3
  %use_hdr_edp = and i1 %edp_in_range0, %edp_gt_base
  %ed_start = select i1 %use_hdr_edp, i64 %edp_hdr, i64 %p_a3
  ; If edp_hdr < 0 or edp_hdr > len, skip edits cleanly (corrupt extheader editdatapos)
  %edp_bad = icmp ugt i64 %edp_hdr, %len
  br i1 %edp_bad, label %ok_ret, label %se_pick_end

se_pick_end:
  %has_ed_sz = icmp ugt i64 %edp_hdr, 0
  %rem_ed = sub i64 %len, %ed_start
  %eds_fits = icmp ule i64 %eds, %rem_ed
  %ed_hdr_end = add i64 %ed_start, %eds
  %ed_lim = select i1 %eds_fits, i64 %ed_hdr_end, i64 %len
  %ed_end = select i1 %has_ed_sz, i64 %ed_lim, i64 %len
  br label %ed_loop

ed_loop:
  %ep = phi i64 [ %ed_start, %se_pick_end ], [ %ep_next, %ed_step_done ]
  %ep_rem = sub i64 %ed_end, %ep
  %ed_inb = icmp sge i64 %ep_rem, 5
  br i1 %ed_inb, label %ed_read, label %ok_ret

ed_read:
  %ep5 = add i64 %ep, 5
  %et_p = getelementptr i8, ptr %fcopy, i64 %ep
  %et = load i8, ptr %et_p, align 1
  %es_off = add i64 %ep, 1
  %es_p = getelementptr i8, ptr %fcopy, i64 %es_off
  %es32 = load i32, ptr %es_p, align 1
  %es_z = icmp eq i32 %es32, 0
  br i1 %es_z, label %ok_ret, label %ed_body

ed_body:
  %es64 = zext i32 %es32 to i64
  %rem_body = sub i64 %ed_end, %ep5
  %fit_ed = icmp ule i64 %es64, %rem_body
  %ep_next = add i64 %ep5, %es64
  br i1 %fit_ed, label %ed_chk_face, label %ok_ret

ed_chk_face:
  %is_fe = icmp eq i8 %et, 0
  br i1 %is_fe, label %ed_face, label %ed_step_done

ed_face:
  %need_fe = add i64 28, %pxsz64
  %fe_end = add i64 %ep5, %need_fe
  %fe_fit = icmp sle i64 %fe_end, %ep_next
  br i1 %fe_fit, label %ed_face_apply, label %ed_step_done

ed_face_apply:
  %fid_p = getelementptr i8, ptr %fcopy, i64 %ep5
  %efid = load i32, ptr %fid_p, align 1
  %efid_ok = icmp ult i32 %efid, %nf
  br i1 %efid_ok, label %ed_face_do, label %ed_step_done

ed_face_do:
  %efid64 = zext i32 %efid to i64
  %efi_src_off = add i64 %ep5, 4
  %efi_src = getelementptr i8, ptr %fcopy, i64 %efi_src_off
  %efi_dst = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %efid64
  call void @llvm.memcpy.p0.p0.i64(ptr %efi_dst, ptr %efi_src, i64 20, i1 false)
  %efl_p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %efid64, i32 3
  %efl0 = load i8, ptr %efl_p, align 1
  %efl1 = or i8 %efl0, 2 ; flag_hasedits
  store i8 %efl1, ptr %efl_p, align 1

  %ecd_src_off = add i64 %ep5, 28
  %ecd_src = getelementptr i8, ptr %fcopy, i64 %ecd_src_off
  %ecd_dst_off = mul i64 %efid64, %pxsz64
  %ecd_dst = getelementptr i8, ptr %cd_arr, i64 %ecd_dst_off
  call void @llvm.memcpy.p0.p0.i64(ptr %ecd_dst, ptr %ecd_src, i64 %pxsz64, i1 false)

  %e_const = and i8 %efl1, 1
  %e_not_const = icmp eq i8 %e_const, 0
  br i1 %e_not_const, label %ed_face_data, label %ed_step_done

ed_face_data:
  %efdh_off = add i64 %ep5, 24
  %efdh_p = getelementptr i8, ptr %fcopy, i64 %efdh_off
  %efdh_v = load i32, ptr %efdh_p, align 1
  %efdh_dst = getelementptr i32, ptr %fdh_arr, i64 %efid64
  store i32 %efdh_v, ptr %efdh_dst, align 4
  %eoff_dst = getelementptr i64, ptr %off_arr, i64 %efid64
  store i64 %fe_end, ptr %eoff_dst, align 8
  br label %ed_step_done

ed_step_done:
  br label %ed_loop

ok_ret:
  ret i32 1

fail_free:
  call void @pbrt_ptex_free(ptr %out_ptex)
  br label %fail

fail:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_open(ptr %path, ptr %out_ptex) nounwind {
entry:
  %flen = alloca i64, align 8
  %op_null = icmp eq ptr %out_ptex, null
  br i1 %op_null, label %ret0_raw, label %do_rd
do_rd:
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %is_null = icmp eq ptr %buf, null
  br i1 %is_null, label %fail, label %do_open
do_open:
  %len = load i64, ptr %flen, align 8
  %ok = call i32 @pbrt_ptex_open_mem(ptr %buf, i64 %len, ptr %out_ptex)
  call void @lml_free(ptr %buf)
  ret i32 %ok
fail:
  call void @llvm.memset.p0.i8.i64(ptr %out_ptex, i8 0, i64 112, i1 false)
  br label %ret0_raw
ret0_raw:
  ret i32 0
}

define dso_local void @pbrt_ptex_free(ptr %ptex) nounwind {
entry:
  %pt_null = icmp eq ptr %ptex, null
  br i1 %pt_null, label %ret_void, label %start_free
start_free:
  %p_nf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %p_faces = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 18
  %nf = load i32, ptr %p_nf, align 4
  %faces = load ptr, ptr %p_faces, align 8
  %has_f = icmp ne ptr %faces, null
  %pos_nf = icmp sgt i32 %nf, 0
  %do_f = and i1 %has_f, %pos_nf
  br i1 %do_f, label %floop, label %free_arrs

floop:
  %i = phi i32 [ 0, %start_free ], [ %i1, %fnext ]
  %i64 = sext i32 %i to i64
  %dp = getelementptr %struct.PbrtPtexFaceData, ptr %faces, i64 %i64, i32 0
  %op = getelementptr %struct.PbrtPtexFaceData, ptr %faces, i64 %i64, i32 5
  %d = load ptr, ptr %dp, align 8
  %state = load i8, ptr %op, align 1
  %nz_d = icmp ne ptr %d, null
  %is_o = icmp eq i8 %state, 3 ; 3 = ready_owned
  %do_fr = and i1 %nz_d, %is_o
  br i1 %do_fr, label %fr_one, label %fnext
fr_one:
  call void @lml_free(ptr %d)
  br label %fnext
fnext:
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, %nf
  br i1 %more, label %floop, label %free_arrs

free_arrs:
  %p0 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 0
  %p12 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %p13 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 13
  %p14 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 14
  %p15 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 15
  %p16 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 16
  %p17 = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 17
  %v0 = load ptr, ptr %p0, align 8
  %v12 = load ptr, ptr %p12, align 8
  %v13 = load ptr, ptr %p13, align 8
  %v14 = load ptr, ptr %p14, align 8
  %v15 = load ptr, ptr %p15, align 8
  %v16 = load ptr, ptr %p16, align 8
  %v17 = load ptr, ptr %p17, align 8
  %c0 = icmp ne ptr %v0, null
  br i1 %c0, label %f0, label %s12
f0:
  call void @lml_free(ptr %v0)
  br label %s12
s12:
  %c12 = icmp ne ptr %v12, null
  br i1 %c12, label %f12, label %s13
f12:
  call void @lml_free(ptr %v12)
  br label %s13
s13:
  %c13 = icmp ne ptr %v13, null
  br i1 %c13, label %f13, label %s14
f13:
  call void @lml_free(ptr %v13)
  br label %s14
s14:
  %c14 = icmp ne ptr %v14, null
  br i1 %c14, label %f14, label %s15
f14:
  call void @lml_free(ptr %v14)
  br label %s15
s15:
  %c15 = icmp ne ptr %v15, null
  br i1 %c15, label %f15, label %s16
f15:
  call void @lml_free(ptr %v15)
  br label %s16
s16:
  %c16 = icmp ne ptr %v16, null
  br i1 %c16, label %f16, label %s17
f16:
  call void @lml_free(ptr %v16)
  br label %s17
s17:
  %c17 = icmp ne ptr %v17, null
  br i1 %c17, label %f17, label %s18
f17:
  call void @lml_free(ptr %v17)
  br label %s18
s18:
  br i1 %has_f, label %f18, label %fin
f18:
  call void @lml_free(ptr %faces)
  br label %fin
fin:
  call void @llvm.memset.p0.i8.i64(ptr %ptex, i8 0, i64 112, i1 false)
  br label %ret_void
ret_void:
  ret void
}

; ============================================================================
; Accessors
; ============================================================================

define dso_local i32 @pbrt_ptex_num_faces(ptr captures(none) %ptex) nounwind memory(read) {
entry:
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret0, label %go
go:
  %p = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %v = load i32, ptr %p, align 4
  ret i32 %v
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_num_channels(ptr captures(none) %ptex) nounwind memory(read) {
entry:
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret0, label %go
go:
  %p = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %v = load i32, ptr %p, align 4
  ret i32 %v
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_mesh_type(ptr captures(none) %ptex) nounwind memory(read) {
entry:
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret0, label %go
go:
  %p = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 2
  %v = load i32, ptr %p, align 4
  ret i32 %v
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_data_type(ptr captures(none) %ptex) nounwind memory(read) {
entry:
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret0, label %go
go:
  %p = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %v = load i32, ptr %p, align 4
  ret i32 %v
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_face_res(ptr %ptex, i32 %faceid, ptr %out_u, ptr %out_v) nounwind {
entry:
  %pn = icmp eq ptr %ptex, null
  %un = icmp eq ptr %out_u, null
  %vn = icmp eq ptr %out_v, null
  %b0 = or i1 %pn, %un
  %bad_arg = or i1 %b0, %vn
  br i1 %bad_arg, label %fail_raw, label %chk_fid
chk_fid:
  %p_nf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %nf = load i32, ptr %p_nf, align 4
  %ok0 = icmp sge i32 %faceid, 0
  %ok1 = icmp slt i32 %faceid, %nf
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %do_get, label %fail
do_get:
  %p_fi = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %fi = load ptr, ptr %p_fi, align 8
  %fi_null = icmp eq ptr %fi, null
  br i1 %fi_null, label %fail, label %rd_fi
rd_fi:
  %f64 = sext i32 %faceid to i64
  %up = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 0
  %vp = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 1
  %ul = load i8, ptr %up, align 1
  %vl = load i8, ptr %vp, align 1
  %ul_ok = icmp ule i8 %ul, 20
  %vl_ok = icmp ule i8 %vl, 20
  %res_ok = and i1 %ul_ok, %vl_ok
  br i1 %res_ok, label %res_valid, label %fail
res_valid:
  %ul32 = zext i8 %ul to i32
  %vl32 = zext i8 %vl to i32
  %ru = shl i32 1, %ul32
  %rv = shl i32 1, %vl32
  store i32 %ru, ptr %out_u, align 4
  store i32 %rv, ptr %out_v, align 4
  ret i32 1
fail:
  store i32 0, ptr %out_u, align 4
  store i32 0, ptr %out_v, align 4
  ret i32 0
fail_raw:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_face_is_constant(ptr %ptex, i32 %faceid) nounwind memory(read) {
entry:
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret0, label %chk_fid
chk_fid:
  %p_nf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %nf = load i32, ptr %p_nf, align 4
  %ok0 = icmp sge i32 %faceid, 0
  %ok1 = icmp slt i32 %faceid, %nf
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %do_get, label %ret0
do_get:
  %p_fi = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %fi = load ptr, ptr %p_fi, align 8
  %fi_null = icmp eq ptr %fi, null
  br i1 %fi_null, label %ret0, label %rd_fl
rd_fl:
  %f64 = sext i32 %faceid to i64
  %fp = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 3
  %fl = load i8, ptr %fp, align 1
  %c = and i8 %fl, 1
  %r = zext i8 %c to i32
  ret i32 %r
ret0:
  ret i32 0
}

; ============================================================================
; Lazy Face Decoder (Constant / Zipped / DiffZipped / Tiled)
; ============================================================================

; Decode one non-tiled block (Constant/Zipped/DiffZipped) into dst with byte stride dstride.
define internal i32 @ptex_decode_block_into(ptr %ptex, i64 %file_off, i32 %fdh, i32 %uw, i32 %vw, ptr %dst, i64 %dstride) nounwind {
entry:
  %zlen = alloca i64, align 8
  %p_buf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 0
  %p_len = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 1
  %p_dt = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %p_nc = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %p_px = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %fbuf = load ptr, ptr %p_buf, align 8
  %flen = load i64, ptr %p_len, align 8
  %dt = load i32, ptr %p_dt, align 4
  %nc = load i32, ptr %p_nc, align 4
  %pxsz = load i32, ptr %p_px, align 4
  %pxsz64 = sext i32 %pxsz to i64

  %bsz32 = and i32 %fdh, 1073741823
  %bsz = zext i32 %bsz32 to i64
  %enc = lshr i32 %fdh, 30
  %off_ok = icmp ule i64 %file_off, %flen
  %rem_f = sub i64 %flen, %file_off
  %bsz_ok = icmp ule i64 %bsz, %rem_f
  %inb = and i1 %off_ok, %bsz_ok
  br i1 %inb, label %dispatch, label %fail

dispatch:
  %src = getelementptr i8, ptr %fbuf, i64 %file_off
  %is_const = icmp eq i32 %enc, 0
  br i1 %is_const, label %do_const, label %chk_zip

do_const:
  %c_fit = icmp sge i64 %bsz, %pxsz64
  br i1 %c_fit, label %fill_const, label %fail
fill_const:
  %uw64c = sext i32 %uw to i64
  %vw64c = sext i32 %vw to i64
  br label %cy_loop
cy_loop:
  %cy = phi i64 [ 0, %fill_const ], [ %cy1, %cy_next ]
  %cy_done = icmp sge i64 %cy, %vw64c
  br i1 %cy_done, label %ok, label %cx_init
cx_init:
  %crow = mul i64 %cy, %dstride
  br label %cx_loop
cx_loop:
  %cx = phi i64 [ 0, %cx_init ], [ %cx1, %cx_loop ]
  %cx_off = mul i64 %cx, %pxsz64
  %cd_off = add i64 %crow, %cx_off
  %cdp = getelementptr i8, ptr %dst, i64 %cd_off
  call void @llvm.memcpy.p0.p0.i64(ptr %cdp, ptr %src, i64 %pxsz64, i1 false)
  %cx1 = add i64 %cx, 1
  %cx_m = icmp slt i64 %cx1, %uw64c
  br i1 %cx_m, label %cx_loop, label %cy_next
cy_next:
  %cy1 = add i64 %cy, 1
  br label %cy_loop

chk_zip:
  %is_z = icmp eq i32 %enc, 1
  %is_dz = icmp eq i32 %enc, 2
  %ok_z = or i1 %is_z, %is_dz
  br i1 %ok_z, label %do_zip, label %fail

do_zip:
  %uw64 = sext i32 %uw to i64
  %vw64 = sext i32 %vw to i64
  %npix = mul i64 %uw64, %vw64
  %unpacked = mul i64 %npix, %pxsz64
  %tmp = call ptr @lml_alloc_zero(i64 %unpacked)
  %t_null = icmp eq ptr %tmp, null
  br i1 %t_null, label %fail, label %run_inf

run_inf:
  %inf_ok = call i32 @lml_zlib_decompress(ptr %src, i64 %bsz, ptr %tmp, i64 %unpacked, ptr %zlen)
  %dl = load i64, ptr %zlen, align 8
  %ig0 = icmp ne i32 %inf_ok, 0
  %ig1 = icmp eq i64 %dl, %unpacked
  %ig = and i1 %ig0, %ig1
  br i1 %ig, label %maybe_diff, label %fail_tmp

maybe_diff:
  br i1 %is_dz, label %run_diff, label %run_il

run_diff:
  call void @ptex_decode_diff(ptr %tmp, i64 %unpacked, i32 %dt)
  br label %run_il

run_il:
  call void @ptex_interleave(ptr %tmp, i32 %uw, i32 %vw, ptr %dst, i64 %dstride, i32 %dt, i32 %nc)
  call void @lml_free(ptr %tmp)
  br label %ok

fail_tmp:
  call void @lml_free(ptr %tmp)
  br label %fail

ok:
  ret i32 1
fail:
  ret i32 0
}

; Ensure level-0 face %faceid is decoded and cached in l0_faces[%faceid] (thread-safe).
; Field 5 state machine: 0=uninit, 1=loading, 2=ready_borrowed, 3=ready_owned, 4=error.
define internal ptr @ptex_load_face(ptr %ptex, i32 %faceid) nounwind {
entry:
  %zlen = alloca i64, align 8
  %p_nf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %nf = load i32, ptr %p_nf, align 4
  %ok0 = icmp sge i32 %faceid, 0
  %ok1 = icmp slt i32 %faceid, %nf
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %chk_cache_init, label %ret_null

chk_cache_init:
  %p_faces = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 18
  %faces = load ptr, ptr %p_faces, align 8
  %f64 = sext i32 %faceid to i64
  %entry_p = getelementptr %struct.PbrtPtexFaceData, ptr %faces, i64 %f64
  %dp = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 0
  %state_p = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 5
  br label %chk_cache

chk_cache:
  %st = load atomic i8, ptr %state_p acquire, align 1
  %is_rdy2 = icmp eq i8 %st, 2
  %is_rdy3 = icmp eq i8 %st, 3
  %is_rdy = or i1 %is_rdy2, %is_rdy3
  br i1 %is_rdy, label %ret_entry, label %chk_err

chk_err:
  %is_err = icmp eq i8 %st, 4
  br i1 %is_err, label %ret_null, label %chk_busy

chk_busy:
  %is_busy = icmp eq i8 %st, 1
  br i1 %is_busy, label %wait_yield, label %try_claim

wait_yield:
  call void @lml_thread_yield()
  br label %chk_cache

try_claim:
  %cx = cmpxchg ptr %state_p, i8 0, i8 1 acq_rel acquire, align 1
  %won = extractvalue { i8, i1 } %cx, 1
  br i1 %won, label %decode, label %chk_cache

ret_entry:
  ret ptr %entry_p

decode:
  %p_buf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 0
  %p_len = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 1
  %p_px = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %p_fi = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %p_cd = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 13
  %p_fdh = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 16
  %p_off = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 17

  %fbuf = load ptr, ptr %p_buf, align 8
  %flen = load i64, ptr %p_len, align 8
  %pxsz = load i32, ptr %p_px, align 4
  %pxsz64 = sext i32 %pxsz to i64
  %fi_arr = load ptr, ptr %p_fi, align 8
  %cd_arr = load ptr, ptr %p_cd, align 8
  %fdh_arr = load ptr, ptr %p_fdh, align 8
  %off_arr = load ptr, ptr %p_off, align 8

  %ul_p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 0
  %vl_p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 1
  %fl_p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 3
  %ul8 = load i8, ptr %ul_p, align 1
  %vl8 = load i8, ptr %vl_p, align 1
  %fl8 = load i8, ptr %fl_p, align 1

  %is_cf = and i8 %fl8, 1
  %b_cf = icmp ne i8 %is_cf, 0
  %u0 = icmp eq i8 %ul8, 0
  %v0 = icmp eq i8 %vl8, 0
  %r00 = and i1 %u0, %v0
  %use_const = or i1 %b_cf, %r00
  br i1 %use_const, label %bind_const, label %decode_l0

bind_const:
  %cd_off = mul i64 %f64, %pxsz64
  %cd_ptr = getelementptr i8, ptr %cd_arr, i64 %cd_off
  %e1 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 1
  %e2 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 2
  %e3 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 3
  %e4 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 4
  store ptr %cd_ptr, ptr %dp, align 8
  store i32 %pxsz, ptr %e1, align 4
  store i8 0, ptr %e2, align 1
  store i8 0, ptr %e3, align 1
  store i8 1, ptr %e4, align 1
  store atomic i8 2, ptr %state_p release, align 1 ; 2 = ready_borrowed
  ret ptr %entry_p

decode_l0:
  %fdp = getelementptr i32, ptr %fdh_arr, i64 %f64
  %ofp = getelementptr i64, ptr %off_arr, i64 %f64
  %fdh = load i32, ptr %fdp, align 4
  %foff = load i64, ptr %ofp, align 8
  %enc = lshr i32 %fdh, 30
  %ul32 = zext i8 %ul8 to i32
  %vl32 = zext i8 %vl8 to i32
  %ul_ok = icmp ule i32 %ul32, 20
  %vl_ok = icmp ule i32 %vl32, 20
  %uv_sum = add i32 %ul32, %vl32
  %uv_cap = icmp ule i32 %uv_sum, 24 ; <= 16M pixels per face (prevents i32 ntiles/size overflow)
  %uv_ok0 = and i1 %ul_ok, %vl_ok
  %uv_ok = and i1 %uv_ok0, %uv_cap
  br i1 %uv_ok, label %decode_l0_sz, label %decode_fail

decode_l0_sz:
  %uw = shl i32 1, %ul32
  %vw = shl i32 1, %vl32
  %uw64 = sext i32 %uw to i64
  %vw64 = sext i32 %vw to i64
  %stride = mul i64 %uw64, %pxsz64
  %tot_bytes = mul i64 %stride, %vw64
  ; Cap per-face decoded size to 256 MiB (also guarantees tot_bytes fits i32 data_bytes!)
  %tot_ok = icmp sle i64 %tot_bytes, 268435456
  br i1 %tot_ok, label %chk_const_enc, label %decode_fail

chk_const_enc:
  %is_const_enc = icmp eq i32 %enc, 0
  br i1 %is_const_enc, label %dec_const_enc, label %chk_tiled

dec_const_enc:
  ; Verify blocksize >= pxsz and fits within file buffer
  %ce_bsz32 = and i32 %fdh, 1073741823
  %ce_bsz = zext i32 %ce_bsz32 to i64
  %ce_off_ok = icmp ule i64 %foff, %flen
  %ce_rem = sub i64 %flen, %foff
  %ce_blk_ge = icmp uge i64 %ce_bsz, %pxsz64
  %ce_blk_in = icmp ule i64 %ce_bsz, %ce_rem
  %ce_ok0 = and i1 %ce_off_ok, %ce_blk_ge
  %ce_ok = and i1 %ce_ok0, %ce_blk_in
  br i1 %ce_ok, label %ce_copy, label %decode_fail
ce_copy:
  %cbuf = call ptr @lml_alloc_zero(i64 %pxsz64)
  %cb_null = icmp eq ptr %cbuf, null
  br i1 %cb_null, label %decode_fail, label %ce_store
ce_store:
  %csrc = getelementptr i8, ptr %fbuf, i64 %foff
  call void @llvm.memcpy.p0.p0.i64(ptr %cbuf, ptr %csrc, i64 %pxsz64, i1 false)
  %ce1 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 1
  %ce2 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 2
  %ce3 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 3
  %ce4 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 4
  store ptr %cbuf, ptr %dp, align 8
  store i32 %pxsz, ptr %ce1, align 4
  store i8 0, ptr %ce2, align 1
  store i8 0, ptr %ce3, align 1
  store i8 1, ptr %ce4, align 1
  store atomic i8 3, ptr %state_p release, align 1 ; 3 = ready_owned
  ret ptr %entry_p

chk_tiled:
  %is_tiled = icmp eq i32 %enc, 3
  br i1 %is_tiled, label %dec_tiled, label %dec_packed

dec_packed:
  %pbuf = call ptr @lml_alloc_zero(i64 %tot_bytes)
  %pb_null = icmp eq ptr %pbuf, null
  br i1 %pb_null, label %decode_fail, label %run_packed
run_packed:
  %pok = call i32 @ptex_decode_block_into(ptr %ptex, i64 %foff, i32 %fdh, i32 %uw, i32 %vw, ptr %pbuf, i64 %stride)
  %pb_ok = icmp ne i32 %pok, 0
  br i1 %pb_ok, label %store_packed, label %free_packed
free_packed:
  call void @lml_free(ptr %pbuf)
  br label %decode_fail
store_packed:
  %pe1 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 1
  %pe2 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 2
  %pe3 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 3
  %pe4 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 4
  %tot32 = trunc i64 %tot_bytes to i32
  store ptr %pbuf, ptr %dp, align 8
  store i32 %tot32, ptr %pe1, align 4
  store i8 %ul8, ptr %pe2, align 1
  store i8 %vl8, ptr %pe3, align 1
  store i8 0, ptr %pe4, align 1
  store atomic i8 3, ptr %state_p release, align 1
  ret ptr %entry_p

dec_tiled:
  %th_off_ok = icmp ule i64 %foff, %flen
  %th_rem = sub i64 %flen, %foff
  %th_sz_ok = icmp uge i64 %th_rem, 6
  %th_fit = and i1 %th_off_ok, %th_sz_ok
  br i1 %th_fit, label %read_thdr, label %decode_fail
read_thdr:
  %th_hdr_end = add i64 %foff, 6
  %tr_p = getelementptr i8, ptr %fbuf, i64 %foff
  %tr16 = load i16, ptr %tr_p, align 1
  %ths_off = add i64 %foff, 2
  %ths_p = getelementptr i8, ptr %fbuf, i64 %ths_off
  %ths32 = load i32, ptr %ths_p, align 1
  %ths64 = zext i32 %ths32 to i64
  %tul = and i16 %tr16, 255
  %tvl = lshr i16 %tr16, 8
  %tul32 = zext i16 %tul to i32
  %tvl32 = zext i16 %tvl to i32
  %ok_tu = icmp ule i32 %tul32, %ul32
  %ok_tv = icmp ule i32 %tvl32, %vl32
  %th_rem2 = sub i64 %flen, %th_hdr_end
  %ok_tb = icmp ule i64 %ths64, %th_rem2
  %t01 = and i1 %ok_tu, %ok_tv
  %t_ok = and i1 %t01, %ok_tb
  br i1 %t_ok, label %decomp_tfdh, label %decode_fail

decomp_tfdh:
  %th_data_start = add i64 %th_hdr_end, %ths64
  %du_l = sub i32 %ul32, %tul32
  %dv_l = sub i32 %vl32, %tvl32
  %ntu = shl i32 1, %du_l
  %ntv = shl i32 1, %dv_l
  %ntiles = mul i32 %ntu, %ntv
  %tw = shl i32 1, %tul32
  %th = shl i32 1, %tvl32
  %nt64 = zext i32 %ntiles to i64
  %tfdh_bytes = shl i64 %nt64, 2
  %tfdh_arr = call ptr @lml_alloc_zero(i64 %tfdh_bytes)
  %tbuf = call ptr @lml_alloc_zero(i64 %tot_bytes)
  %tf_ok0 = icmp ne ptr %tfdh_arr, null
  %tf_ok1 = icmp ne ptr %tbuf, null
  %tf_al = and i1 %tf_ok0, %tf_ok1
  br i1 %tf_al, label %decomp_tfdh_run, label %tile_fail

decomp_tfdh_run:
  %th_src = getelementptr i8, ptr %fbuf, i64 %th_hdr_end
  %th_inf = call i32 @lml_zlib_decompress(ptr %th_src, i64 %ths64, ptr %tfdh_arr, i64 %tfdh_bytes, ptr %zlen)
  %th_dl = load i64, ptr %zlen, align 8
  %th_g0 = icmp ne i32 %th_inf, 0
  %th_g1 = icmp eq i64 %th_dl, %tfdh_bytes
  %th_good = and i1 %th_g0, %th_g1
  br i1 %th_good, label %tile_loop, label %tile_fail

tile_loop:
  %ti = phi i32 [ 0, %decomp_tfdh_run ], [ %ti1, %tile_next ]
  %toff = phi i64 [ %th_data_start, %decomp_tfdh_run ], [ %toff_n, %tile_next ]
  %t_done = icmp sge i32 %ti, %ntiles
  br i1 %t_done, label %tile_ok, label %tile_step

tile_step:
  %ti64 = sext i32 %ti to i64
  %tfdp = getelementptr i32, ptr %tfdh_arr, i64 %ti64
  %tfdv = load i32, ptr %tfdp, align 4
  %tbsz32 = and i32 %tfdv, 1073741823
  %tbsz64 = zext i32 %tbsz32 to i64
  %toff_n = add i64 %toff, %tbsz64

  %tv_i = sdiv i32 %ti, %ntu
  %tu_i = srem i32 %ti, %ntu
  %bx = mul i32 %tu_i, %tw
  %by = mul i32 %tv_i, %th
  %bx64 = sext i32 %bx to i64
  %by64 = sext i32 %by to i64
  %by_off = mul i64 %by64, %stride
  %bx_off = mul i64 %bx64, %pxsz64
  %t_dst_off = add i64 %by_off, %bx_off
  %t_dst = getelementptr i8, ptr %tbuf, i64 %t_dst_off

  %tok = call i32 @ptex_decode_block_into(ptr %ptex, i64 %toff, i32 %tfdv, i32 %tw, i32 %th, ptr %t_dst, i64 %stride)
  %tb_ok = icmp ne i32 %tok, 0
  br i1 %tb_ok, label %tile_next, label %tile_fail

tile_next:
  %ti1 = add i32 %ti, 1
  br label %tile_loop

tile_ok:
  call void @lml_free(ptr %tfdh_arr)
  %te1 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 1
  %te2 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 2
  %te3 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 3
  %te4 = getelementptr %struct.PbrtPtexFaceData, ptr %entry_p, i64 0, i32 4
  %ttot32 = trunc i64 %tot_bytes to i32
  store ptr %tbuf, ptr %dp, align 8
  store i32 %ttot32, ptr %te1, align 4
  store i8 %ul8, ptr %te2, align 1
  store i8 %vl8, ptr %te3, align 1
  store i8 0, ptr %te4, align 1
  store atomic i8 3, ptr %state_p release, align 1
  ret ptr %entry_p

tile_fail:
  %tfa_nz = icmp ne ptr %tfdh_arr, null
  br i1 %tfa_nz, label %tf_fr0, label %tf_chk1
tf_fr0:
  call void @lml_free(ptr %tfdh_arr)
  br label %tf_chk1
tf_chk1:
  %tfb_nz = icmp ne ptr %tbuf, null
  br i1 %tfb_nz, label %tf_fr1, label %decode_fail
tf_fr1:
  call void @lml_free(ptr %tbuf)
  br label %decode_fail

decode_fail:
  store atomic i8 4, ptr %state_p release, align 1 ; 4 = error
  br label %ret_null

ret_null:
  ret ptr null
}

; ============================================================================
; Pixel & Constant Lookups
; ============================================================================

define dso_local i32 @pbrt_ptex_get_const(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %pn = icmp eq ptr %ptex, null
  %on = icmp eq ptr %out_floats, null
  %bad_nc = icmp sle i32 %n_chans, 0
  %b0 = or i1 %pn, %on
  %bad_in = or i1 %b0, %bad_nc
  br i1 %bad_in, label %fail, label %chk_fid
chk_fid:
  %p_dt = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %p_nc = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %p_nf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %p_px = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %p_cd = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 13
  %nf = load i32, ptr %p_nf, align 4
  %cd = load ptr, ptr %p_cd, align 8
  %ok0 = icmp sge i32 %faceid, 0
  %ok1 = icmp slt i32 %faceid, %nf
  %ok2 = icmp ne ptr %cd, null
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok2
  br i1 %ok, label %do_read, label %fail
do_read:
  %dt = load i32, ptr %p_dt, align 4
  %nc = load i32, ptr %p_nc, align 4
  %pxsz = load i32, ptr %p_px, align 4
  %f64 = sext i32 %faceid to i64
  %px64 = sext i32 %pxsz to i64
  %off = mul i64 %f64, %px64
  %pxp = getelementptr i8, ptr %cd, i64 %off
  call void @ptex_convert_pixel(ptr %pxp, i32 %dt, i32 %nc, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 1
fail:
  ret i32 0
}

define dso_local i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %u, i32 %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %pn = icmp eq ptr %ptex, null
  %on = icmp eq ptr %out_floats, null
  %bad_nc = icmp sle i32 %n_chans, 0
  %b0 = or i1 %pn, %on
  %bad_in = or i1 %b0, %bad_nc
  br i1 %bad_in, label %fail, label %load_f
load_f:
  %fd = call ptr @ptex_load_face(ptr %ptex, i32 %faceid)
  %bad = icmp eq ptr %fd, null
  br i1 %bad, label %fail, label %read_px

read_px:
  %p_dt = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %p_nc = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %p_px = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %dt = load i32, ptr %p_dt, align 4
  %nc = load i32, ptr %p_nc, align 4
  %pxsz = load i32, ptr %p_px, align 4

  %dp = getelementptr %struct.PbrtPtexFaceData, ptr %fd, i64 0, i32 0
  %up = getelementptr %struct.PbrtPtexFaceData, ptr %fd, i64 0, i32 2
  %vp = getelementptr %struct.PbrtPtexFaceData, ptr %fd, i64 0, i32 3
  %cp = getelementptr %struct.PbrtPtexFaceData, ptr %fd, i64 0, i32 4
  %data = load ptr, ptr %dp, align 8
  %ul8 = load i8, ptr %up, align 1
  %vl8 = load i8, ptr %vp, align 1
  %isc = load i8, ptr %cp, align 1

  %is_const = icmp ne i8 %isc, 0
  br i1 %is_const, label %do_const, label %do_grid

do_const:
  call void @ptex_convert_pixel(ptr %data, i32 %dt, i32 %nc, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 1

do_grid:
  %ul = zext i8 %ul8 to i32
  %vl = zext i8 %vl8 to i32
  %resu = shl i32 1, %ul
  %resv = shl i32 1, %vl
  %um1 = sub i32 %resu, 1
  %vm1 = sub i32 %resv, 1
  %u_lt0 = icmp slt i32 %u, 0
  %u0 = select i1 %u_lt0, i32 0, i32 %u
  %u_gt = icmp sgt i32 %u0, %um1
  %uc = select i1 %u_gt, i32 %um1, i32 %u0
  %v_lt0 = icmp slt i32 %v, 0
  %v0 = select i1 %v_lt0, i32 0, i32 %v
  %v_gt = icmp sgt i32 %v0, %vm1
  %vc = select i1 %v_gt, i32 %vm1, i32 %v0

  %vc64 = sext i32 %vc to i64
  %ru64 = sext i32 %resu to i64
  %uc64 = sext i32 %uc to i64
  %px64 = sext i32 %pxsz to i64
  %vr = mul i64 %vc64, %ru64
  %idx = add i64 %vr, %uc64
  %boff = mul i64 %idx, %px64
  %pxp = getelementptr i8, ptr %data, i64 %boff
  call void @ptex_convert_pixel(ptr %pxp, i32 %dt, i32 %nc, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 1

fail:
  ret i32 0
}

; ============================================================================
; Point, Bilinear (with Cross-Edge Adjacent Face Lookup), and Filtered UV Eval
; ============================================================================

define dso_local i32 @pbrt_ptex_eval_point(ptr %ptex, i32 %faceid, float %u, float %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %ru_a = alloca i32, align 4
  %rv_a = alloca i32, align 4
  %pn = icmp eq ptr %ptex, null
  %on = icmp eq ptr %out_floats, null
  %bad_nc = icmp sle i32 %n_chans, 0
  %b0 = or i1 %pn, %on
  %bad_in = or i1 %b0, %bad_nc
  br i1 %bad_in, label %fail, label %chk_fin
chk_fin:
  ; Reject NaN / +-Inf UV before fptosi using ordered predicate
  %au = call float @llvm.fabs.f32(float %u)
  %av = call float @llvm.fabs.f32(float %v)
  %ufin = fcmp olt float %au, 0x7FF0000000000000
  %vfin = fcmp olt float %av, 0x7FF0000000000000
  %uvfin = and i1 %ufin, %vfin
  br i1 %uvfin, label %chk_res, label %fail_zero
chk_res:
  %ok_r = call i32 @pbrt_ptex_face_res(ptr %ptex, i32 %faceid, ptr %ru_a, ptr %rv_a)
  %rok = icmp ne i32 %ok_r, 0
  br i1 %rok, label %do_eval, label %fail_zero

do_eval:
  %resu = load i32, ptr %ru_a, align 4
  %resv = load i32, ptr %rv_a, align 4
  %p_mt = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 2
  %mt = load i32, ptr %p_mt, align 4
  %ruf = sitofp i32 %resu to float
  %rvf = sitofp i32 %resv to float
  %ut = fmul float %u, %ruf
  %vt = fmul float %v, %rvf
  %um1 = sub i32 %resu, 1
  %vm1 = sub i32 %resv, 1
  %um1f = sitofp i32 %um1 to float
  %vm1f = sitofp i32 %vm1 to float
  %uf_fl = call float @llvm.floor.f32(float %ut)
  %vf_fl = call float @llvm.floor.f32(float %vt)
  ; Clamp float floor into [0, res-1] before fptosi (completely UB-free for all finite floats)
  %uf_c0 = call float @pbrt_clampf(float %uf_fl, float 0.0, float %um1f)
  %vf_c0 = call float @pbrt_clampf(float %vf_fl, float 0.0, float %vm1f)
  %ui = fptosi float %uf_c0 to i32
  %vi = fptosi float %vf_c0 to i32

  %is_tri = icmp eq i32 %mt, 0
  br i1 %is_tri, label %tri_eval, label %quad_eval

tri_eval:
  %uif = sitofp i32 %ui to float
  %vif = sitofp i32 %vi to float
  %uf = fsub float %ut, %uif
  %vf = fsub float %vt, %vif
  %uvs = fadd float %uf, %vf
  %even = fcmp ole float %uvs, 1.0
  %odd_u = sub i32 %um1, %vi
  %odd_v = sub i32 %um1, %ui
  %fu = select i1 %even, i32 %ui, i32 %odd_u
  %fv = select i1 %even, i32 %vi, i32 %odd_v
  %rt = call i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %fu, i32 %fv, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rt

quad_eval:
  %rq = call i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %ui, i32 %vi, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rq

fail_zero:
  %nz64 = sext i32 %n_chans to i64
  %zb = shl i64 %nz64, 2
  call void @llvm.memset.p0.i8.i64(ptr %out_floats, i8 0, i64 %zb, i1 false)
  br label %fail
fail:
  ret i32 0
}

; Read adjacent face id and adjacent edge id for (%faceid, %eid) from FaceInfo array.
define internal void @ptex_get_adj(ptr %fi_arr, i32 %faceid, i32 %eid, ptr %out_afid, ptr %out_aeid) nounwind {
entry:
  %f64 = sext i32 %faceid to i64
  %ae_p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 2
  %adjedges = load i8, ptr %ae_p, align 1
  %ae32 = zext i8 %adjedges to i32
  %sh = shl i32 %eid, 1
  %ae_sh = lshr i32 %ae32, %sh
  %aeid = and i32 %ae_sh, 3

  %af0p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 4
  %af1p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 5
  %af2p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 6
  %af3p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 7
  %af0 = load i32, ptr %af0p, align 4
  %af1 = load i32, ptr %af1p, align 4
  %af2 = load i32, ptr %af2p, align 4
  %af3 = load i32, ptr %af3p, align 4
  %is_e1 = icmp eq i32 %eid, 1
  %is_e2 = icmp eq i32 %eid, 2
  %is_e3 = icmp eq i32 %eid, 3
  %af_a = select i1 %is_e1, i32 %af1, i32 %af0
  %af_b = select i1 %is_e2, i32 %af2, i32 %af_a
  %afid = select i1 %is_e3, i32 %af3, i32 %af_b
  store i32 %afid, ptr %out_afid, align 4
  store i32 %aeid, ptr %out_aeid, align 4
  ret void
}

; Fetch rotated tap (%wx, %wy) from adjacent face %afid (rot CCW steps),
; box-averaging (stride-capped to <= 16x16 taps) when %afid has higher resolution.
define internal i32 @ptex_fetch_rotated_tap(ptr %ptex, i32 %afid, i32 %wx, i32 %wy, i32 %resu, i32 %resv, i32 %rot_in, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %af_ru_a = alloca i32, align 4
  %af_rv_a = alloca i32, align 4
  %tmp_px = alloca [64 x float], align 4
  %acc_px = alloca [64 x float], align 4

  %ok_af = call i32 @pbrt_ptex_face_res(ptr %ptex, i32 %afid, ptr %af_ru_a, ptr %af_rv_a)
  %af_ok = icmp ne i32 %ok_af, 0
  br i1 %af_ok, label %chk_const, label %fail

chk_const:
  %isc = call i32 @pbrt_ptex_face_is_constant(ptr %ptex, i32 %afid)
  %b_isc = icmp ne i32 %isc, 0
  br i1 %b_isc, label %do_const, label %do_rot

do_const:
  %rc0 = call i32 @pbrt_ptex_get_const(ptr %ptex, i32 %afid, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rc0

do_rot:
  %rot = and i32 %rot_in, 3
  %rum1 = sub i32 %resu, 1
  %rvm1 = sub i32 %resv, 1
  %fx = sub i32 %rum1, %wx
  %fy = sub i32 %rvm1, %wy
  %r_is1 = icmp eq i32 %rot, 1
  %r_is2 = icmp eq i32 %rot, 2
  %r_is3 = icmp eq i32 %rot, 3

  %rx_a = select i1 %r_is1, i32 %wy, i32 %wx
  %rx_b = select i1 %r_is2, i32 %fx, i32 %rx_a
  %rx = select i1 %r_is3, i32 %fy, i32 %rx_b

  %ry_a = select i1 %r_is1, i32 %fx, i32 %wy
  %ry_b = select i1 %r_is2, i32 %fy, i32 %ry_a
  %ry = select i1 %r_is3, i32 %wx, i32 %ry_b

  %odd_rot = or i1 %r_is1, %r_is3
  %src_ru = select i1 %odd_rot, i32 %resv, i32 %resu
  %src_rv = select i1 %odd_rot, i32 %resu, i32 %resv

  %af_ru = load i32, ptr %af_ru_a, align 4
  %af_rv = load i32, ptr %af_rv_a, align 4
  ; Compute coordinate remapping in i64 to avoid rx * af_ru i32 overflow
  %rx64 = sext i32 %rx to i64
  %ry64 = sext i32 %ry to i64
  %af_ru64 = sext i32 %af_ru to i64
  %af_rv64 = sext i32 %af_rv to i64
  %src_ru64 = sext i32 %src_ru to i64
  %src_rv64 = sext i32 %src_rv to i64
  %hi_u = icmp sgt i32 %af_ru, %src_ru
  %hi_v = icmp sgt i32 %af_rv, %src_rv
  %need_box = or i1 %hi_u, %hi_v
  br i1 %need_box, label %box_avg, label %single_px

single_px:
  %tx_n64 = mul i64 %rx64, %af_ru64
  %tx64 = sdiv i64 %tx_n64, %src_ru64
  %ty_n64 = mul i64 %ry64, %af_rv64
  %ty64 = sdiv i64 %ty_n64, %src_rv64
  %tx = trunc i64 %tx64 to i32
  %ty = trunc i64 %ty64 to i32
  %rp = call i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %afid, i32 %tx, i32 %ty, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rp

box_avg:
  %du0 = sdiv i32 %af_ru, %src_ru
  %dv0 = sdiv i32 %af_rv, %src_rv
  %du = select i1 %hi_u, i32 %du0, i32 1
  %dv = select i1 %hi_v, i32 %dv0, i32 1
  %du64 = sext i32 %du to i64
  %dv64 = sext i32 %dv to i64
  %tx_hi64 = mul i64 %rx64, %du64
  %tx_lo_n64 = mul i64 %rx64, %af_ru64
  %tx_lo64 = sdiv i64 %tx_lo_n64, %src_ru64
  %tx0_64 = select i1 %hi_u, i64 %tx_hi64, i64 %tx_lo64
  %ty_hi64 = mul i64 %ry64, %dv64
  %ty_lo_n64 = mul i64 %ry64, %af_rv64
  %ty_lo64 = sdiv i64 %ty_lo_n64, %src_rv64
  %ty0_64 = select i1 %hi_v, i64 %ty_hi64, i64 %ty_lo64
  %tx0 = trunc i64 %tx0_64 to i32
  %ty0 = trunc i64 %ty0_64 to i32

  ; Cap box taps to <= 16x16 = 256 via power-of-2 stride sampling (prevents algorithmic DoS)
  %du_big = icmp sgt i32 %du, 16
  %du_sh = lshr i32 %du, 4
  %step_u = select i1 %du_big, i32 %du_sh, i32 1
  %su_cnt = select i1 %du_big, i32 16, i32 %du
  %dv_big = icmp sgt i32 %dv, 16
  %dv_sh = lshr i32 %dv, 4
  %step_v = select i1 %dv_big, i32 %dv_sh, i32 1
  %sv_cnt = select i1 %dv_big, i32 16, i32 %dv

  %gt64 = icmp sgt i32 %n_chans, 64
  %nc_use = select i1 %gt64, i32 64, i32 %n_chans
  %acc0 = getelementptr [64 x float], ptr %acc_px, i64 0, i64 0
  %tmp0 = getelementptr [64 x float], ptr %tmp_px, i64 0, i64 0
  call void @llvm.memset.p0.i8.i64(ptr %acc0, i8 0, i64 256, i1 false)
  br label %by_loop

by_loop:
  %sy = phi i32 [ 0, %box_avg ], [ %sy1, %by_next ]
  %by_done = icmp sge i32 %sy, %sv_cnt
  br i1 %by_done, label %box_norm, label %bx_loop

bx_loop:
  %sx = phi i32 [ 0, %by_loop ], [ %sx1, %bx_next ]
  %bx_done = icmp sge i32 %sx, %su_cnt
  br i1 %bx_done, label %by_next, label %b_tap

b_tap:
  %dx_off = mul i32 %sx, %step_u
  %dy_off = mul i32 %sy, %step_v
  %px_x = add i32 %tx0, %dx_off
  %px_y = add i32 %ty0, %dy_off
  %rb = call i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %afid, i32 %px_x, i32 %px_y, i32 %first_chan, i32 %nc_use, ptr %tmp0)
  %rb_ok = icmp ne i32 %rb, 0
  br i1 %rb_ok, label %b_acc, label %fail

b_acc:
  %ci = phi i32 [ 0, %b_tap ], [ %ci1, %b_acc ]
  %ci64 = sext i32 %ci to i64
  %ap = getelementptr [64 x float], ptr %acc_px, i64 0, i64 %ci64
  %tp = getelementptr [64 x float], ptr %tmp_px, i64 0, i64 %ci64
  %av = load float, ptr %ap, align 4
  %tv = load float, ptr %tp, align 4
  %nv = fadd float %av, %tv
  store float %nv, ptr %ap, align 4
  %ci1 = add i32 %ci, 1
  %cm = icmp slt i32 %ci1, %nc_use
  br i1 %cm, label %b_acc, label %bx_next

bx_next:
  %sx1 = add i32 %sx, 1
  br label %bx_loop

by_next:
  %sy1 = add i32 %sy, 1
  br label %by_loop

box_norm:
  %cnt_i = mul i32 %su_cnt, %sv_cnt
  %cnt_f = sitofp i32 %cnt_i to float
  %inv_cnt = fdiv float 1.0, %cnt_f
  br label %bn_loop

bn_loop:
  %ni = phi i32 [ 0, %box_norm ], [ %ni1, %bn_loop ]
  %ni64 = sext i32 %ni to i64
  %nap = getelementptr [64 x float], ptr %acc_px, i64 0, i64 %ni64
  %nav = load float, ptr %nap, align 4
  %scaled = fmul float %nav, %inv_cnt
  %op = getelementptr float, ptr %out_floats, i64 %ni64
  store float %scaled, ptr %op, align 4
  %ni1 = add i32 %ni, 1
  %nm = icmp slt i32 %ni1, %nc_use
  br i1 %nm, label %bn_loop, label %bn_tail

bn_tail:
  ; Zero-fill any extra requested channels beyond 64
  %has_extra = icmp sgt i32 %n_chans, %nc_use
  br i1 %has_extra, label %bn_zloop, label %ret1
bn_zloop:
  %zi = phi i32 [ %nc_use, %bn_tail ], [ %zi1, %bn_zloop ]
  %zi64 = sext i32 %zi to i64
  %zp = getelementptr float, ptr %out_floats, i64 %zi64
  store float 0.0, ptr %zp, align 4
  %zi1 = add i32 %zi, 1
  %zm = icmp slt i32 %zi1, %n_chans
  br i1 %zm, label %bn_zloop, label %ret1

ret1:
  ret i32 1
fail:
  ret i32 0
}

; Fetch a single quad texel tap (ix, iy) that may cross a face edge or corner,
; resolving adjacent faces (rotation + resolution remap), corner valence (exact Disney Ptex
; valence 2/3 weight exclusion, valence 4 diagonal face, valence 5+ average), or border modes.
; Returns 1 if tap is valid (wrote out_floats), or 0 if tap should be excluded from weight sum.
define internal i32 @ptex_fetch_quad_tap(ptr %ptex, i32 %faceid, i32 %resu, i32 %resv, i32 %ix, i32 %iy, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %af_a = alloca i32, align 4
  %ae_a = alloca i32, align 4
  %afu_a = alloca i32, align 4
  %aeu_a = alloca i32, align 4
  %afv_a = alloca i32, align 4
  %aev_a = alloca i32, align 4
  %cfaces = alloca [10 x i32], align 4
  %cedges = alloca [10 x i32], align 4
  %c_tmp = alloca [64 x float], align 4
  %c_acc = alloca [64 x float], align 4

  %p_nf = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %p_ub = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 9
  %p_vb = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 10
  %p_fi = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %nf = load i32, ptr %p_nf, align 4
  %ub = load i32, ptr %p_ub, align 4
  %vb = load i32, ptr %p_vb, align 4
  %fi_arr = load ptr, ptr %p_fi, align 8

  %x_lo = icmp slt i32 %ix, 0
  %x_hi = icmp sge i32 %ix, %resu
  %y_lo = icmp slt i32 %iy, 0
  %y_hi = icmp sge i32 %iy, %resv
  %x_oob = or i1 %x_lo, %x_hi
  %y_oob = or i1 %y_lo, %y_hi
  %any_oob = or i1 %x_oob, %y_oob
  br i1 %any_oob, label %chk_near, label %local_tap

local_tap:
  %r0 = call i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %ix, i32 %iy, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %r0

chk_near:
  ; Only cross into adjacent faces when tap is 1 texel outside [0, res-1]
  %x_m1 = icmp sge i32 %ix, -1
  %x_p1 = icmp sle i32 %ix, %resu
  %y_m1 = icmp sge i32 %iy, -1
  %y_p1 = icmp sle i32 %iy, %resv
  %nx_ok = and i1 %x_m1, %x_p1
  %ny_ok = and i1 %y_m1, %y_p1
  %near_ok = and i1 %nx_ok, %ny_ok
  br i1 %near_ok, label %chk_corner, label %border_fallback

chk_corner:
  %both_oob = and i1 %x_oob, %y_oob
  br i1 %both_oob, label %handle_corner, label %find_edge

find_edge:
  ; EdgeId: 0=Bottom (y<0), 1=Right (x>=resu), 2=Top (y>=resv), 3=Left (x<0)
  %e0 = select i1 %y_lo, i32 0, i32 2
  %e1 = select i1 %x_hi, i32 1, i32 %e0
  %eid = select i1 %x_lo, i32 3, i32 %e1
  call void @ptex_get_adj(ptr %fi_arr, i32 %faceid, i32 %eid, ptr %af_a, ptr %ae_a)
  %afid = load i32, ptr %af_a, align 4
  %aeid = load i32, ptr %ae_a, align 4
  %has_adj = icmp sge i32 %afid, 0
  br i1 %has_adj, label %do_single_cross, label %border_fallback

do_single_cross:
  %wx_lo = add i32 %ix, %resu
  %wx_hi = sub i32 %ix, %resu
  %wx0 = select i1 %x_lo, i32 %wx_lo, i32 %ix
  %wx = select i1 %x_hi, i32 %wx_hi, i32 %wx0
  %wy_lo = add i32 %iy, %resv
  %wy_hi = sub i32 %iy, %resv
  %wy0 = select i1 %y_lo, i32 %wy_lo, i32 %iy
  %wy = select i1 %y_hi, i32 %wy_hi, i32 %wy0
  %rot0 = sub i32 %eid, %aeid
  %rot = add i32 %rot0, 2
  %rok = call i32 @ptex_fetch_rotated_tap(ptr %ptex, i32 %afid, i32 %wx, i32 %wy, i32 %resu, i32 %resv, i32 %rot, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  %r_good = icmp ne i32 %rok, 0
  br i1 %r_good, label %ret_valid, label %border_fallback

handle_corner:
  %u_eid = select i1 %x_hi, i32 1, i32 3 ; Right(1) or Left(3)
  %v_eid = select i1 %y_hi, i32 2, i32 0 ; Top(2) or Bottom(0)
  call void @ptex_get_adj(ptr %fi_arr, i32 %faceid, i32 %u_eid, ptr %afu_a, ptr %aeu_a)
  call void @ptex_get_adj(ptr %fi_arr, i32 %faceid, i32 %v_eid, ptr %afv_a, ptr %aev_a)
  %afu = load i32, ptr %afu_a, align 4
  %aeu = load i32, ptr %aeu_a, align 4
  %afv = load i32, ptr %afv_a, align 4
  %aev = load i32, ptr %aev_a, align 4
  %hu = icmp sge i32 %afu, 0
  %hv = icmp sge i32 %afv, 0
  %both_adj = and i1 %hu, %hv
  br i1 %both_adj, label %corner_walk_init, label %corner_partial

corner_partial:
  br i1 %hu, label %corner_only_u, label %chk_only_v

corner_only_u:
  %vb_is_blk = icmp eq i32 %vb, 1
  br i1 %vb_is_blk, label %ret_black, label %corner_u_cross
corner_u_cross:
  %wx_u = select i1 %x_lo, i32 %resu, i32 0
  %wx_u1 = sub i32 %wx_u, 1
  %wx_uf = select i1 %x_lo, i32 %wx_u1, i32 0
  %vm1_u = sub i32 %resv, 1
  %wy_uf = select i1 %y_lo, i32 0, i32 %vm1_u
  %rotu0 = sub i32 %u_eid, %aeu
  %rotu = add i32 %rotu0, 2
  %ru_ok = call i32 @ptex_fetch_rotated_tap(ptr %ptex, i32 %afu, i32 %wx_uf, i32 %wy_uf, i32 %resu, i32 %resv, i32 %rotu, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  %ru_g = icmp ne i32 %ru_ok, 0
  br i1 %ru_g, label %ret_valid, label %border_fallback

chk_only_v:
  br i1 %hv, label %corner_only_v, label %border_fallback

corner_only_v:
  %ub_is_blk = icmp eq i32 %ub, 1
  br i1 %ub_is_blk, label %ret_black, label %corner_v_cross
corner_v_cross:
  %wy_v1 = sub i32 %resv, 1
  %wy_vf = select i1 %y_lo, i32 %wy_v1, i32 0
  %um1_v = sub i32 %resu, 1
  %wx_vf = select i1 %x_lo, i32 0, i32 %um1_v
  %rotv0 = sub i32 %v_eid, %aev
  %rotv = add i32 %rotv0, 2
  %rv_ok = call i32 @ptex_fetch_rotated_tap(ptr %ptex, i32 %afv, i32 %wx_vf, i32 %wy_vf, i32 %resu, i32 %resv, i32 %rotv, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  %rv_g = icmp ne i32 %rv_ok, 0
  br i1 %rv_g, label %ret_valid, label %border_fallback

corner_walk_init:
  ; Match PtexSeparableFilter::applyToCorner starting edge id:
  ; Right+Top -> Top(2), Right+Bottom -> Right(1), Left+Top -> Left(3), Left+Bottom -> Bottom(0)
  %ce_r = select i1 %y_hi, i32 2, i32 1
  %ce_l = select i1 %y_hi, i32 3, i32 0
  %c_eid = select i1 %x_hi, i32 %ce_r, i32 %ce_l

  %c_um1 = sub i32 %resu, 1
  %c_vm1 = sub i32 %resv, 1
  %c_wx = select i1 %x_lo, i32 %c_um1, i32 0
  %c_wy = select i1 %y_lo, i32 %c_vm1, i32 0
  br label %cw_loop

cw_loop:
  %wi = phi i32 [ 0, %corner_walk_init ], [ %wi1, %cw_step ]
  %cur_f = phi i32 [ %faceid, %corner_walk_init ], [ %nxt_f, %cw_step ]
  %cur_e = phi i32 [ %c_eid, %corner_walk_init ], [ %nxt_e, %cw_step ]
  %w_done = icmp sge i32 %wi, 10
  br i1 %w_done, label %cw_after, label %cw_adv

cw_adv:
  call void @ptex_get_adj(ptr %fi_arr, i32 %cur_f, i32 %cur_e, ptr %af_a, ptr %ae_a)
  %nxt_f = load i32, ptr %af_a, align 4
  %nxt_ae0 = load i32, ptr %ae_a, align 4
  %nxt_ae1 = add i32 %nxt_ae0, 1
  %nxt_e = and i32 %nxt_ae1, 3
  %nf_bad0 = icmp slt i32 %nxt_f, 0
  %nf_bad1 = icmp sge i32 %nxt_f, %nf
  %back_f = icmp eq i32 %nxt_f, %faceid
  %back_e = icmp eq i32 %nxt_e, %c_eid
  %back = and i1 %back_f, %back_e
  %stop0 = or i1 %nf_bad0, %nf_bad1
  %stop = or i1 %stop0, %back
  br i1 %stop, label %cw_stopped, label %cw_step

cw_stopped:
  %nc_stop = sub i32 %wi, 2
  br label %cw_after

cw_step:
  %wi64 = sext i32 %wi to i64
  %cfp = getelementptr [10 x i32], ptr %cfaces, i64 0, i64 %wi64
  %cep = getelementptr [10 x i32], ptr %cedges, i64 0, i64 %wi64
  store i32 %nxt_f, ptr %cfp, align 4
  store i32 %nxt_e, ptr %cep, align 4
  %wi1 = add i32 %wi, 1
  br label %cw_loop

cw_after:
  %num_c = phi i32 [ 0, %cw_loop ], [ %nc_stop, %cw_stopped ]
  %is_val4 = icmp eq i32 %num_c, 1
  br i1 %is_val4, label %corner_val4, label %chk_val5

corner_val4:
  %cf1p = getelementptr [10 x i32], ptr %cfaces, i64 0, i64 1
  %ce1p = getelementptr [10 x i32], ptr %cedges, i64 0, i64 1
  %cf1 = load i32, ptr %cf1p, align 4
  %ce1 = load i32, ptr %ce1p, align 4
  %crot0 = sub i32 %c_eid, %ce1
  %crot = add i32 %crot0, 2
  %v4ok = call i32 @ptex_fetch_rotated_tap(ptr %ptex, i32 %cf1, i32 %c_wx, i32 %c_wy, i32 %resu, i32 %resv, i32 %crot, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  %v4g = icmp ne i32 %v4ok, 0
  br i1 %v4g, label %ret_valid, label %ret_excluded

chk_val5:
  %is_val5 = icmp sgt i32 %num_c, 1
  br i1 %is_val5, label %corner_val5, label %ret_excluded

corner_val5:
  %gt64c = icmp sgt i32 %n_chans, 64
  %nc_c = select i1 %gt64c, i32 64, i32 %n_chans
  %ca0 = getelementptr [64 x float], ptr %c_acc, i64 0, i64 0
  %ct0 = getelementptr [64 x float], ptr %c_tmp, i64 0, i64 0
  call void @llvm.memset.p0.i8.i64(ptr %ca0, i8 0, i64 256, i1 false)
  br label %v5_loop

v5_loop:
  %vk = phi i32 [ 1, %corner_val5 ], [ %vk1, %v5_next ]
  %v5_cnt = phi i32 [ 0, %corner_val5 ], [ %v5_cnt_n, %v5_next ]
  %v5_done = icmp sgt i32 %vk, %num_c
  br i1 %v5_done, label %v5_norm, label %v5_step

v5_step:
  %vk64 = sext i32 %vk to i64
  %vk_fp = getelementptr [10 x i32], ptr %cfaces, i64 0, i64 %vk64
  %vk_ep = getelementptr [10 x i32], ptr %cedges, i64 0, i64 %vk64
  %vk_f = load i32, ptr %vk_fp, align 4
  %vk_e = load i32, ptr %vk_ep, align 4
  %v5_r0 = sub i32 %c_eid, %vk_e
  %v5_r = add i32 %v5_r0, 2
  %v5_ok = call i32 @ptex_fetch_rotated_tap(ptr %ptex, i32 %vk_f, i32 %c_wx, i32 %c_wy, i32 %resu, i32 %resv, i32 %v5_r, i32 %first_chan, i32 %nc_c, ptr %ct0)
  %v5_good = icmp ne i32 %v5_ok, 0
  br i1 %v5_good, label %v5_acc, label %v5_next

v5_acc:
  %vci = phi i32 [ 0, %v5_step ], [ %vci1, %v5_acc ]
  %vci64 = sext i32 %vci to i64
  %vap = getelementptr [64 x float], ptr %c_acc, i64 0, i64 %vci64
  %vtp = getelementptr [64 x float], ptr %c_tmp, i64 0, i64 %vci64
  %vav = load float, ptr %vap, align 4
  %vtv = load float, ptr %vtp, align 4
  %vnv = fadd float %vav, %vtv
  store float %vnv, ptr %vap, align 4
  %vci1 = add i32 %vci, 1
  %vcm = icmp slt i32 %vci1, %nc_c
  br i1 %vcm, label %v5_acc, label %v5_acc_done

v5_acc_done:
  %v5_cnt1 = add i32 %v5_cnt, 1
  br label %v5_next

v5_next:
  %v5_cnt_n = phi i32 [ %v5_cnt, %v5_step ], [ %v5_cnt1, %v5_acc_done ]
  %vk1 = add i32 %vk, 1
  br label %v5_loop

v5_norm:
  %v5_any = icmp sgt i32 %v5_cnt, 0
  br i1 %v5_any, label %v5_nloop, label %ret_excluded

v5_nloop:
  %vni = phi i32 [ 0, %v5_norm ], [ %vni1, %v5_nloop ]
  %vni64 = sext i32 %vni to i64
  %vnap = getelementptr [64 x float], ptr %c_acc, i64 0, i64 %vni64
  %vnav = load float, ptr %vnap, align 4
  %vop = getelementptr float, ptr %out_floats, i64 %vni64
  store float %vnav, ptr %vop, align 4
  %vni1 = add i32 %vni, 1
  %vnm = icmp slt i32 %vni1, %nc_c
  br i1 %vnm, label %v5_nloop, label %v5_tail

v5_tail:
  %v5_ext = icmp sgt i32 %n_chans, %nc_c
  br i1 %v5_ext, label %v5_zloop, label %ret_val5
v5_zloop:
  %vzi = phi i32 [ %nc_c, %v5_tail ], [ %vzi1, %v5_zloop ]
  %vzi64 = sext i32 %vzi to i64
  %vzp = getelementptr float, ptr %out_floats, i64 %vzi64
  store float 0.0, ptr %vzp, align 4
  %vzi1 = add i32 %vzi, 1
  %vzm = icmp slt i32 %vzi1, %n_chans
  br i1 %vzm, label %v5_zloop, label %ret_val5

ret_val5:
  ret i32 %v5_cnt

ret_excluded:
  ret i32 0

border_fallback:
  ; If either out-of-bounds axis has BorderMode::Black (1), output zero
  %ub_blk = icmp eq i32 %ub, 1
  %vb_blk = icmp eq i32 %vb, 1
  %xb = and i1 %x_oob, %ub_blk
  %yb = and i1 %y_oob, %vb_blk
  %is_blk = or i1 %xb, %yb
  br i1 %is_blk, label %ret_black, label %remap_border

ret_black:
  %n_pos = icmp sgt i32 %n_chans, 0
  br i1 %n_pos, label %blk_loop, label %ret_valid
blk_loop:
  %bi = phi i32 [ 0, %ret_black ], [ %bi1, %blk_loop ]
  %bi64 = sext i32 %bi to i64
  %bp = getelementptr float, ptr %out_floats, i64 %bi64
  store float 0.0, ptr %bp, align 4
  %bi1 = add i32 %bi, 1
  %bm = icmp slt i32 %bi1, %n_chans
  br i1 %bm, label %blk_loop, label %ret_valid

remap_border:
  ; Match Disney Ptex PtexSeparableKernel::mergeL/R/B/T: non-black border edges clamp
  %um1b = sub i32 %resu, 1
  %vm1b = sub i32 %resv, 1
  %x_cl0 = select i1 %x_lo, i32 0, i32 %ix
  %fx_b = select i1 %x_hi, i32 %um1b, i32 %x_cl0
  %y_cl0 = select i1 %y_lo, i32 0, i32 %iy
  %fy_b = select i1 %y_hi, i32 %vm1b, i32 %y_cl0

  %rb = call i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %fx_b, i32 %fy_b, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rb

ret_valid:
  ret i32 1
}

define dso_local i32 @pbrt_ptex_eval_bilinear(ptr %ptex, i32 %faceid, float %u_in, float %v_in, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %ru_a = alloca i32, align 4
  %rv_a = alloca i32, align 4
  %t00 = alloca [64 x float], align 4
  %t10 = alloca [64 x float], align 4
  %t01 = alloca [64 x float], align 4
  %t11 = alloca [64 x float], align 4

  %pn = icmp eq ptr %ptex, null
  %on = icmp eq ptr %out_floats, null
  %bad_nc = icmp sle i32 %n_chans, 0
  %b0 = or i1 %pn, %on
  %bad_in = or i1 %b0, %bad_nc
  br i1 %bad_in, label %fail, label %chk_fin

chk_fin:
  ; Reject NaN / +-Inf UV with ordered predicates before border/fptosi
  %au_i = call float @llvm.fabs.f32(float %u_in)
  %av_i = call float @llvm.fabs.f32(float %v_in)
  %ufin = fcmp olt float %au_i, 0x7FF0000000000000
  %vfin = fcmp olt float %av_i, 0x7FF0000000000000
  %uvfin = and i1 %ufin, %vfin
  br i1 %uvfin, label %chk_face, label %fail_zero

chk_face:
  %ok_r = call i32 @pbrt_ptex_face_res(ptr %ptex, i32 %faceid, ptr %ru_a, ptr %rv_a)
  %rok = icmp ne i32 %ok_r, 0
  br i1 %rok, label %apply_border, label %fail_zero

apply_border:
  %p_mt = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 2
  %p_ub = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 9
  %p_vb = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 10
  %p_fi = getelementptr %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %mt = load i32, ptr %p_mt, align 4
  %ub = load i32, ptr %p_ub, align 4
  %vb = load i32, ptr %p_vb, align 4
  %fi_arr = load ptr, ptr %p_fi, align 8

  ; Apply border modes BEFORE flag_nbconstant shortcut
  %ub_cl = icmp eq i32 %ub, 0
  %ub_pe = icmp eq i32 %ub, 2
  %u_cl = call float @pbrt_clampf(float %u_in, float 0.0, float 1.0)
  %u_fl = call float @llvm.floor.f32(float %u_in)
  %u_pe = fsub float %u_in, %u_fl
  %u0 = select i1 %ub_pe, float %u_pe, float %u_in
  %u = select i1 %ub_cl, float %u_cl, float %u0

  %vb_cl = icmp eq i32 %vb, 0
  %vb_pe = icmp eq i32 %vb, 2
  %v_cl = call float @pbrt_clampf(float %v_in, float 0.0, float 1.0)
  %v_fl = call float @llvm.floor.f32(float %v_in)
  %v_pe = fsub float %v_in, %v_fl
  %v0 = select i1 %vb_pe, float %v_pe, float %v_in
  %v = select i1 %vb_cl, float %v_cl, float %v0

  %ub_blk = icmp eq i32 %ub, 1
  %vb_blk = icmp eq i32 %vb, 1
  %u_bad0 = fcmp ule float %u, -1.0
  %u_bad1 = fcmp uge float %u, 2.0
  %u_bad = or i1 %u_bad0, %u_bad1
  %v_bad0 = fcmp ule float %v, -1.0
  %v_bad1 = fcmp uge float %v, 2.0
  %v_bad = or i1 %v_bad0, %v_bad1
  %blk_u = and i1 %ub_blk, %u_bad
  %blk_v = and i1 %vb_blk, %v_bad
  %ret_blk = or i1 %blk_u, %blk_v
  br i1 %ret_blk, label %out_zero, label %chk_const

out_zero:
  br label %oz_loop
oz_loop:
  %zi = phi i32 [ 0, %out_zero ], [ %zi1, %oz_loop ]
  %zi64 = sext i32 %zi to i64
  %zp = getelementptr float, ptr %out_floats, i64 %zi64
  store float 0.0, ptr %zp, align 4
  %zi1 = add i32 %zi, 1
  %zm = icmp slt i32 %zi1, %n_chans
  br i1 %zm, label %oz_loop, label %ret_ok

chk_const:
  %f64 = sext i32 %faceid to i64
  %fl_p = getelementptr %struct.PbrtPtexFaceInfo, ptr %fi_arr, i64 %f64, i32 3
  %fl = load i8, ptr %fl_p, align 1
  %nbc = and i8 %fl, 4 ; flag_nbconstant
  %is_nbc = icmp ne i8 %nbc, 0
  ; Only take constant fast-path when neither axis uses BorderMode::Black (so black border blends accurately)
  %any_blk_mode = or i1 %ub_blk, %vb_blk
  %no_blk_mode = xor i1 %any_blk_mode, true
  %use_nbc = and i1 %is_nbc, %no_blk_mode
  br i1 %use_nbc, label %ret_const, label %chk_mt

ret_const:
  %rc = call i32 @pbrt_ptex_get_const(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rc

chk_mt:
  %is_tri = icmp eq i32 %mt, 0
  br i1 %is_tri, label %do_tri, label %do_quad

do_tri:
  %rt = call i32 @pbrt_ptex_eval_point(ptr %ptex, i32 %faceid, float %u, float %v, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rt

do_quad:
  %resu = load i32, ptr %ru_a, align 4
  %resv = load i32, ptr %rv_a, align 4
  %ruf = sitofp i32 %resu to float
  %rvf = sitofp i32 %resv to float
  %fu = call float @llvm.fmuladd.f32(float %u, float %ruf, float -0.5)
  %fv = call float @llvm.fmuladd.f32(float %v, float %rvf, float -0.5)
  %fu_fl = call float @llvm.floor.f32(float %fu)
  %fv_fl = call float @llvm.floor.f32(float %fv)
  ; Guard finite range [-2^30, 2^30] before fptosi
  %fu_ok0 = fcmp oge float %fu_fl, -1073741824.0
  %fu_ok1 = fcmp ole float %fu_fl, 1073741824.0
  %fv_ok0 = fcmp oge float %fv_fl, -1073741824.0
  %fv_ok1 = fcmp ole float %fv_fl, 1073741824.0
  %fu_ok = and i1 %fu_ok0, %fu_ok1
  %fv_ok = and i1 %fv_ok0, %fv_ok1
  %fuv_ok = and i1 %fu_ok, %fv_ok
  br i1 %fuv_ok, label %do_quad_taps, label %fail_zero

do_quad_taps:
  %iu0 = fptosi float %fu_fl to i32
  %iv0 = fptosi float %fv_fl to i32
  %iu1 = add nsw i32 %iu0, 1
  %iv1 = add nsw i32 %iv0, 1
  %du = fsub contract nsz float %fu, %fu_fl
  %dv = fsub contract nsz float %fv, %fv_fl
  %omdu = fsub contract nsz float 1.0, %du
  %omdv = fsub contract nsz float 1.0, %dv
  %w00 = fmul contract nsz float %omdu, %omdv
  %w10 = fmul contract nsz float %du, %omdv
  %w01 = fmul contract nsz float %omdu, %dv
  %w11 = fmul contract nsz float %du, %dv

  ; Interior (non-border) fast path: all 4 taps lie strictly inside [0,resu)x[0,resv) of this face
  ; Avoids 4x memset, 4x ptex_load_face atomic acquire, and border/corner dispatch
  %in_u0 = icmp sge i32 %iu0, 0
  %in_u1 = icmp slt i32 %iu1, %resu
  %in_v0 = icmp sge i32 %iv0, 0
  %in_v1 = icmp slt i32 %iv1, %resv
  %in_u = and i1 %in_u0, %in_u1
  %in_v = and i1 %in_v0, %in_v1
  %is_int_raw = and i1 %in_u, %in_v
  %is_int = call i1 @llvm.expect.i1(i1 %is_int_raw, i1 true)
  br i1 %is_int, label %int_fast, label %border_taps

int_fast:
  %fd_i = call ptr @ptex_load_face(ptr %ptex, i32 %faceid)
  %fd_null = icmp eq ptr %fd_i, null
  br i1 %fd_null, label %fail_zero, label %int_loaded

int_loaded:
  %p_dt_i = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %p_nc_i = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %p_px_i = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %dt_i = load i32, ptr %p_dt_i, align 4
  %nc_i = load i32, ptr %p_nc_i, align 4
  %pxsz_i = load i32, ptr %p_px_i, align 4
  %dp_i = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %fd_i, i64 0, i32 0
  %cp_i = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %fd_i, i64 0, i32 4
  %data_i = load ptr, ptr %dp_i, align 8
  %isc_i = load i8, ptr %cp_i, align 1
  %is_c_i = icmp ne i8 %isc_i, 0
  br i1 %is_c_i, label %int_const, label %int_grid

int_const:
  call void @ptex_convert_pixel(ptr %data_i, i32 %dt_i, i32 %nc_i, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 1

int_grid:
  %fc_ok_i = icmp sge i32 %first_chan, 0
  %rem_i = sub i32 %nc_i, %first_chan
  %has_rem_i = icmp sgt i32 %rem_i, 0
  %go_i = and i1 %fc_ok_i, %has_rem_i
  br i1 %go_i, label %int_grid_setup, label %out_zero

int_grid_setup:
  %lt_rem_i = icmp slt i32 %n_chans, %rem_i
  %cnt_i = select i1 %lt_rem_i, i32 %n_chans, i32 %rem_i
  %px64_i = zext nneg i32 %pxsz_i to i64
  %ru64_i = zext nneg i32 %resu to i64
  %row_b_i = mul nuw nsw i64 %ru64_i, %px64_i
  %iv0_64 = zext nneg i32 %iv0 to i64
  %iu0_64 = zext nneg i32 %iu0 to i64
  %r0_off_i = mul nuw nsw i64 %iv0_64, %row_b_i
  %u0_off_i = mul nuw nsw i64 %iu0_64, %px64_i
  %o00_i = add nuw nsw i64 %r0_off_i, %u0_off_i
  %o10_i = add nuw nsw i64 %o00_i, %px64_i
  %o01_i = add nuw nsw i64 %o00_i, %row_b_i
  %o11_i = add nuw nsw i64 %o01_i, %px64_i
  %ip00 = getelementptr inbounds i8, ptr %data_i, i64 %o00_i
  %ip10 = getelementptr inbounds i8, ptr %data_i, i64 %o10_i
  %ip01 = getelementptr inbounds i8, ptr %data_i, i64 %o01_i
  %ip11 = getelementptr inbounds i8, ptr %data_i, i64 %o11_i
  %fc64_i = zext nneg i32 %first_chan to i64
  br label %int_grid_loop

int_grid_loop:
  %ici = phi i32 [ 0, %int_grid_setup ], [ %ici1, %int_grid_loop ]
  %ici64 = zext nneg i32 %ici to i64
  %ch_i = add nuw nsw i64 %fc64_i, %ici64
  %bv_i = call float @ptex_bilerp_chan(ptr %ip00, ptr %ip10, ptr %ip01, ptr %ip11, i32 %dt_i, i64 %ch_i, float %w00, float %w10, float %w01, float %w11)
  %iop = getelementptr inbounds float, ptr %out_floats, i64 %ici64
  store float %bv_i, ptr %iop, align 4
  %ici1 = add nuw nsw i32 %ici, 1
  %icm = icmp slt i32 %ici1, %cnt_i
  br i1 %icm, label %int_grid_loop, label %int_grid_tail

int_grid_tail:
  %has_ext_i = icmp sgt i32 %n_chans, %cnt_i
  br i1 %has_ext_i, label %int_zloop, label %ret_ok

int_zloop:
  %izi = phi i32 [ %cnt_i, %int_grid_tail ], [ %izi1, %int_zloop ]
  %izi64 = zext nneg i32 %izi to i64
  %izp = getelementptr inbounds float, ptr %out_floats, i64 %izi64
  store float 0.0, ptr %izp, align 4
  %izi1 = add nuw nsw i32 %izi, 1
  %izm = icmp slt i32 %izi1, %n_chans
  br i1 %izm, label %int_zloop, label %ret_ok

border_taps:

  %gt64 = icmp sgt i32 %n_chans, 64
  %nc_use = select i1 %gt64, i32 64, i32 %n_chans
  %p00 = getelementptr [64 x float], ptr %t00, i64 0, i64 0
  %p10 = getelementptr [64 x float], ptr %t10, i64 0, i64 0
  %p01 = getelementptr [64 x float], ptr %t01, i64 0, i64 0
  %p11 = getelementptr [64 x float], ptr %t11, i64 0, i64 0
  ; Zero tap buffers so excluded/failed taps never contribute uninit NaN via 0.0*NaN
  %nc_bytes = shl i32 %nc_use, 2
  %nc_bytes64 = zext i32 %nc_bytes to i64
  call void @llvm.memset.p0.i8.i64(ptr %p00, i8 0, i64 %nc_bytes64, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %p10, i8 0, i64 %nc_bytes64, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %p01, i8 0, i64 %nc_bytes64, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %p11, i8 0, i64 %nc_bytes64, i1 false)

  %ok00 = call i32 @ptex_fetch_quad_tap(ptr %ptex, i32 %faceid, i32 %resu, i32 %resv, i32 %iu0, i32 %iv0, i32 %first_chan, i32 %nc_use, ptr %p00)
  %ok10 = call i32 @ptex_fetch_quad_tap(ptr %ptex, i32 %faceid, i32 %resu, i32 %resv, i32 %iu1, i32 %iv0, i32 %first_chan, i32 %nc_use, ptr %p10)
  %ok01 = call i32 @ptex_fetch_quad_tap(ptr %ptex, i32 %faceid, i32 %resu, i32 %resv, i32 %iu0, i32 %iv1, i32 %first_chan, i32 %nc_use, ptr %p01)
  %ok11 = call i32 @ptex_fetch_quad_tap(ptr %ptex, i32 %faceid, i32 %resu, i32 %resv, i32 %iu1, i32 %iv1, i32 %first_chan, i32 %nc_use, ptr %p11)

  %b00 = icmp ne i32 %ok00, 0
  %b10 = icmp ne i32 %ok10, 0
  %b01 = icmp ne i32 %ok01, 0
  %b11 = icmp ne i32 %ok11, 0
  %fw00 = select i1 %b00, float %w00, float 0.0
  %fw10 = select i1 %b10, float %w10, float 0.0
  %fw01 = select i1 %b01, float %w01, float 0.0
  %fw11 = select i1 %b11, float %w11, float 0.0
  %c00_f = sitofp i32 %ok00 to float
  %c10_f = sitofp i32 %ok10 to float
  %c01_f = sitofp i32 %ok01 to float
  %c11_f = sitofp i32 %ok11 to float
  %tw00 = fmul float %w00, %c00_f
  %tw10 = fmul float %w10, %c10_f
  %tw01 = fmul float %w01, %c01_f
  %tw11 = fmul float %w11, %c11_f
  %ws0 = fadd float %tw00, %tw10
  %ws1 = fadd float %tw01, %tw11
  %wsum = fadd float %ws0, %ws1
  %wsum_pos = fcmp ogt float %wsum, 0.0
  br i1 %wsum_pos, label %blend_init, label %fail_zero

blend_init:
  %inv_w = fdiv float 1.0, %wsum
  br label %blend_loop

blend_loop:
  %bi = phi i32 [ 0, %blend_init ], [ %bi1, %blend_loop ]
  %bi64 = sext i32 %bi to i64
  %q00 = getelementptr [64 x float], ptr %t00, i64 0, i64 %bi64
  %q10 = getelementptr [64 x float], ptr %t10, i64 0, i64 %bi64
  %q01 = getelementptr [64 x float], ptr %t01, i64 0, i64 %bi64
  %q11 = getelementptr [64 x float], ptr %t11, i64 0, i64 %bi64
  %v00 = load float, ptr %q00, align 4
  %v10 = load float, ptr %q10, align 4
  %v01 = load float, ptr %q01, align 4
  %v11 = load float, ptr %q11, align 4
  %s0 = fmul float %fw00, %v00
  %s1 = call float @llvm.fmuladd.f32(float %fw10, float %v10, float %s0)
  %s2 = call float @llvm.fmuladd.f32(float %fw01, float %v01, float %s1)
  %s3 = call float @llvm.fmuladd.f32(float %fw11, float %v11, float %s2)
  %s_fin = fmul float %s3, %inv_w
  %op = getelementptr float, ptr %out_floats, i64 %bi64
  store float %s_fin, ptr %op, align 4
  %bi1 = add i32 %bi, 1
  %bmore = icmp slt i32 %bi1, %nc_use
  br i1 %bmore, label %blend_loop, label %blend_tail

blend_tail:
  %bl_ext = icmp sgt i32 %n_chans, %nc_use
  br i1 %bl_ext, label %bl_zloop, label %ret_ok
bl_zloop:
  %bzi = phi i32 [ %nc_use, %blend_tail ], [ %bzi1, %bl_zloop ]
  %bzi64 = sext i32 %bzi to i64
  %bzp = getelementptr float, ptr %out_floats, i64 %bzi64
  store float 0.0, ptr %bzp, align 4
  %bzi1 = add i32 %bzi, 1
  %bzm = icmp slt i32 %bzi1, %n_chans
  br i1 %bzm, label %bl_zloop, label %ret_ok

ret_ok:
  ret i32 1
fail_zero:
  %fz64 = sext i32 %n_chans to i64
  %fzb = shl i64 %fz64, 2
  call void @llvm.memset.p0.i8.i64(ptr %out_floats, i8 0, i64 %fzb, i1 false)
  br label %fail
fail:
  ret i32 0
}

; Filtered Ptex evaluation with ray differential footprint (du1,dv1,du2,dv2).
define dso_local i32 @pbrt_ptex_eval_filtered(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind {
entry:
  %ru_a = alloca i32, align 4
  %rv_a = alloca i32, align 4
  %tap = alloca [64 x float], align 4
  %acc = alloca [64 x float], align 4

  %pn = icmp eq ptr %ptex, null
  %on = icmp eq ptr %out_floats, null
  %bad_nc = icmp sle i32 %n_chans, 0
  %b0 = or i1 %pn, %on
  %bad_in = or i1 %b0, %bad_nc
  br i1 %bad_in, label %fail, label %chk_res

chk_res:
  %ok_r = call i32 @pbrt_ptex_face_res(ptr %ptex, i32 %faceid, ptr %ru_a, ptr %rv_a)
  %rok = icmp ne i32 %ok_r, 0
  br i1 %rok, label %chk_width, label %fail_zero

chk_width:
  ; Reject NaN ray differentials by falling back to bilinear
  %dn0 = fcmp uno float %du1, %dv1
  %dn1 = fcmp uno float %du2, %dv2
  %dnan = or i1 %dn0, %dn1
  br i1 %dnan, label %do_bilerp, label %calc_width

calc_width:
  %au1 = call float @llvm.fabs.f32(float %du1)
  %au2 = call float @llvm.fabs.f32(float %du2)
  %av1 = call float @llvm.fabs.f32(float %dv1)
  %av2 = call float @llvm.fabs.f32(float %dv2)
  %uw = fadd float %au1, %au2
  %vw = fadd float %av1, %av2

  ; Full-face footprint -> return constant face average (only if non-Black border or in-bounds)
  %uw_ge1 = fcmp oge float %uw, 1.0
  %vw_ge1 = fcmp oge float %vw, 1.0
  %full = and i1 %uw_ge1, %vw_ge1
  br i1 %full, label %ret_const, label %chk_small

ret_const:
  %rc = call i32 @pbrt_ptex_get_const(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rc

chk_small:
  %resu = load i32, ptr %ru_a, align 4
  %resv = load i32, ptr %rv_a, align 4
  %ruf = sitofp i32 %resu to float
  %rvf = sitofp i32 %resv to float
  %tu_w = fmul float %uw, %ruf
  %tv_w = fmul float %vw, %rvf
  %sm_u = fcmp ule float %tu_w, 1.0
  %sm_v = fcmp ule float %tv_w, 1.0
  %is_small = and i1 %sm_u, %sm_v
  br i1 %is_small, label %do_bilerp, label %do_box

do_bilerp:
  %rb = call i32 @pbrt_ptex_eval_bilinear(ptr %ptex, i32 %faceid, float %u, float %v, i32 %first_chan, i32 %n_chans, ptr %out_floats)
  ret i32 %rb

do_box:
  ; 4x4 stratified box integration across [u - 0.5*uw, u + 0.5*uw] x [v - 0.5*vw, v + 0.5*vw]
  %gt64 = icmp sgt i32 %n_chans, 64
  %nc_use = select i1 %gt64, i32 64, i32 %n_chans
  %acc0 = getelementptr [64 x float], ptr %acc, i64 0, i64 0
  %tap0 = getelementptr [64 x float], ptr %tap, i64 0, i64 0
  call void @llvm.memset.p0.i8.i64(ptr %acc0, i8 0, i64 256, i1 false)
  %huw = fmul float %uw, 0.5
  %hvw = fmul float %vw, 0.5
  %u_start = fsub float %u, %huw
  %v_start = fsub float %v, %hvw
  %du_step = fmul float %uw, 0.25
  %dv_step = fmul float %vw, 0.25
  br label %sy_loop

sy_loop:
  %sy = phi i32 [ 0, %do_box ], [ %sy1, %sy_next ]
  %sy_done = icmp sge i32 %sy, 4
  br i1 %sy_done, label %norm_loop, label %sx_loop

sx_loop:
  %sx = phi i32 [ 0, %sy_loop ], [ %sx1, %sx_next ]
  %sx_done = icmp sge i32 %sx, 4
  br i1 %sx_done, label %sy_next, label %sample_tap

sample_tap:
  %sxf = sitofp i32 %sx to float
  %syf = sitofp i32 %sy to float
  %sxf5 = fadd float %sxf, 0.5
  %syf5 = fadd float %syf, 0.5
  %su = call float @llvm.fmuladd.f32(float %sxf5, float %du_step, float %u_start)
  %sv = call float @llvm.fmuladd.f32(float %syf5, float %dv_step, float %v_start)
  %rt = call i32 @pbrt_ptex_eval_bilinear(ptr %ptex, i32 %faceid, float %su, float %sv, i32 %first_chan, i32 %nc_use, ptr %tap0)
  %rt_ok = icmp ne i32 %rt, 0
  br i1 %rt_ok, label %acc_loop, label %fail_zero

acc_loop:
  %ci = phi i32 [ 0, %sample_tap ], [ %ci1, %acc_loop ]
  %ci64 = sext i32 %ci to i64
  %ap = getelementptr [64 x float], ptr %acc, i64 0, i64 %ci64
  %tp = getelementptr [64 x float], ptr %tap, i64 0, i64 %ci64
  %av = load float, ptr %ap, align 4
  %tv = load float, ptr %tp, align 4
  %acc_v1 = fadd float %av, %tv
  store float %acc_v1, ptr %ap, align 4
  %ci1 = add i32 %ci, 1
  %cm = icmp slt i32 %ci1, %nc_use
  br i1 %cm, label %acc_loop, label %sx_next

sx_next:
  %sx1 = add i32 %sx, 1
  br label %sx_loop

sy_next:
  %sy1 = add i32 %sy, 1
  br label %sy_loop

norm_loop:
  %ni = phi i32 [ 0, %sy_loop ], [ %ni1, %norm_loop ]
  %ni64 = sext i32 %ni to i64
  %nap = getelementptr [64 x float], ptr %acc, i64 0, i64 %ni64
  %nav = load float, ptr %nap, align 4
  %avg = fmul float %nav, 0.0625 ; 1/16
  %op = getelementptr float, ptr %out_floats, i64 %ni64
  store float %avg, ptr %op, align 4
  %ni1 = add i32 %ni, 1
  %nm = icmp slt i32 %ni1, %nc_use
  br i1 %nm, label %norm_loop, label %norm_tail

norm_tail:
  %f_ext = icmp sgt i32 %n_chans, %nc_use
  br i1 %f_ext, label %f_zloop, label %ok
f_zloop:
  %fzi = phi i32 [ %nc_use, %norm_tail ], [ %fzi1, %f_zloop ]
  %fzi64 = sext i32 %fzi to i64
  %fzp = getelementptr float, ptr %out_floats, i64 %fzi64
  store float 0.0, ptr %fzp, align 4
  %fzi1 = add i32 %fzi, 1
  %fzm = icmp slt i32 %fzi1, %n_chans
  br i1 %fzm, label %f_zloop, label %ok

ok:
  ret i32 1
fail_zero:
  %z64 = sext i32 %n_chans to i64
  %zb = shl i64 %z64, 2
  call void @llvm.memset.p0.i8.i64(ptr %out_floats, i8 0, i64 %zb, i1 false)
  br label %fail
fail:
  ret i32 0
}

; Convenience RGB evaluator matching pbrt_mipmap_lookup_rgb convention.
; Interior (non-border, quad, small-footprint, cached-face) fast path avoids
; 4x memset, 4x atomic acquire, and filtered/bilinear stack buffers.
define dso_local %struct.Vec3f @pbrt_ptex_eval_rgb(ptr captures(none) %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2) nounwind {
entry:
  %rgb = alloca [3 x float], align 4
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret_z, label %fast_chk

fast_chk:
  %p_nf = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %nf = load i32, ptr %p_nf, align 4
  %fid_ok = icmp ult i32 %faceid, %nf
  %p_mt = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 2
  %mt = load i32, ptr %p_mt, align 4
  %is_quad = icmp eq i32 %mt, 1
  %u_ge0 = fcmp oge float %u, 0.0
  %u_lt1 = fcmp olt float %u, 1.0
  %v_ge0 = fcmp oge float %v, 0.0
  %v_lt1 = fcmp olt float %v, 1.0
  %uv0 = and i1 %u_ge0, %u_lt1
  %uv1 = and i1 %v_ge0, %v_lt1
  %uv_in = and i1 %uv0, %uv1
  %c0 = and i1 %fid_ok, %is_quad
  %c1 = and i1 %c0, %uv_in
  %c1_exp = call i1 @llvm.expect.i1(i1 %c1, i1 true)
  br i1 %c1_exp, label %fast_res, label %slow_path

fast_res:
  %p_fi = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %fi = load ptr, ptr %p_fi, align 8
  %fi_ok = icmp ne ptr %fi, null
  br i1 %fi_ok, label %fast_dims, label %ret_z

fast_dims:
  %f64 = zext nneg i32 %faceid to i64
  %up_fi = getelementptr inbounds %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 0
  %vp_fi = getelementptr inbounds %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 1
  %ul8 = load i8, ptr %up_fi, align 1
  %vl8 = load i8, ptr %vp_fi, align 1
  %ul_lo = icmp uge i8 %ul8, 1
  %ul_hi = icmp ule i8 %ul8, 20
  %vl_lo = icmp uge i8 %vl8, 1
  %vl_hi = icmp ule i8 %vl8, 20
  %ul_ok = and i1 %ul_lo, %ul_hi
  %vl_ok = and i1 %vl_lo, %vl_hi
  %res_ok = and i1 %ul_ok, %vl_ok
  br i1 %res_ok, label %fast_coords, label %slow_path

fast_coords:
  %ul32 = zext i8 %ul8 to i32
  %vl32 = zext i8 %vl8 to i32
  %resu = shl nuw nsw i32 1, %ul32
  %resv = shl nuw nsw i32 1, %vl32
  %ruf = uitofp i32 %resu to float
  %rvf = uitofp i32 %resv to float
  ; Verify ray differential footprint <= 1 texel (ordered predicates reject NaN; res>=2 ensures uw,vw<=0.5<1)
  %au1 = call float @llvm.fabs.f32(float %du1)
  %au2 = call float @llvm.fabs.f32(float %du2)
  %av1 = call float @llvm.fabs.f32(float %dv1)
  %av2 = call float @llvm.fabs.f32(float %dv2)
  %uw_d = fadd float %au1, %au2
  %vw_d = fadd float %av1, %av2
  %tu_w = fmul float %uw_d, %ruf
  %tv_w = fmul float %vw_d, %rvf
  %sm_u = fcmp ole float %tu_w, 1.0
  %sm_v = fcmp ole float %tv_w, 1.0
  %sm_ok = and i1 %sm_u, %sm_v
  br i1 %sm_ok, label %fast_tap_chk, label %slow_path

fast_tap_chk:
  %fu = call contract nsz float @llvm.fmuladd.f32(float %u, float %ruf, float -0.5)
  %fv = call contract nsz float @llvm.fmuladd.f32(float %v, float %rvf, float -0.5)
  %fu_fl = call float @llvm.floor.f32(float %fu)
  %fv_fl = call float @llvm.floor.f32(float %fv)
  %iu0 = fptosi float %fu_fl to i32
  %iv0 = fptosi float %fv_fl to i32
  %iu1 = add nsw i32 %iu0, 1
  %iv1 = add nsw i32 %iv0, 1
  %in_u0 = icmp sge i32 %iu0, 0
  %in_u1 = icmp slt i32 %iu1, %resu
  %in_v0 = icmp sge i32 %iv0, 0
  %in_v1 = icmp slt i32 %iv1, %resv
  %in_u = and i1 %in_u0, %in_u1
  %in_v = and i1 %in_v0, %in_v1
  %in_all = and i1 %in_u, %in_v
  %in_exp = call i1 @llvm.expect.i1(i1 %in_all, i1 true)
  br i1 %in_exp, label %fast_face, label %slow_path

fast_face:
  ; Single inline atomic acquire check on cached face entry
  %p_faces = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 18
  %faces = load ptr, ptr %p_faces, align 8
  %ep = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %faces, i64 %f64
  %st_p = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %ep, i64 0, i32 5
  %st = load atomic i8, ptr %st_p acquire, align 1
  %st2 = icmp eq i8 %st, 2
  %st3 = icmp eq i8 %st, 3
  %rdy = or i1 %st2, %st3
  %rdy_exp = call i1 @llvm.expect.i1(i1 %rdy, i1 true)
  br i1 %rdy_exp, label %fast_eval, label %fast_load_face

fast_load_face:
  %fd_l = call ptr @ptex_load_face(ptr %ptex, i32 %faceid)
  %fd_bad = icmp eq ptr %fd_l, null
  br i1 %fd_bad, label %ret_z, label %fast_eval

fast_eval:
  %p_dt = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %p_nc = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %p_px = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %dt = load i32, ptr %p_dt, align 4
  %nc = load i32, ptr %p_nc, align 4
  %pxsz = load i32, ptr %p_px, align 4
  %dp = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %ep, i64 0, i32 0
  %cp = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %ep, i64 0, i32 4
  %data = load ptr, ptr %dp, align 8
  %isc = load i8, ptr %cp, align 1
  %is_const = icmp ne i8 %isc, 0
  br i1 %is_const, label %fast_const, label %fast_grid

fast_const:
  %cr0 = call float @ptex_load_chan(ptr %data, i32 %dt, i64 0)
  %fc_is1 = icmp eq i32 %nc, 1
  br i1 %fc_is1, label %fast_const_1, label %fast_const_multi

fast_const_1:
  %cr1_v = call %struct.Vec3f @pbrt_vec3_make(float %cr0, float %cr0, float %cr0)
  ret %struct.Vec3f %cr1_v

fast_const_multi:
  %cg0 = call float @ptex_load_chan(ptr %data, i32 %dt, i64 1)
  %fc_ge3 = icmp sge i32 %nc, 3
  br i1 %fc_ge3, label %fast_const_3, label %fast_const_2

fast_const_3:
  %cb0 = call float @ptex_load_chan(ptr %data, i32 %dt, i64 2)
  %cr3_v = call %struct.Vec3f @pbrt_vec3_make(float %cr0, float %cg0, float %cb0)
  ret %struct.Vec3f %cr3_v

fast_const_2:
  %cr2_v = call %struct.Vec3f @pbrt_vec3_make(float %cr0, float %cg0, float 0.0)
  ret %struct.Vec3f %cr2_v

fast_grid:
  %du = fsub contract nsz float %fu, %fu_fl
  %dv = fsub contract nsz float %fv, %fv_fl
  %omdu = fsub contract nsz float 1.0, %du
  %omdv = fsub contract nsz float 1.0, %dv
  %w00 = fmul contract nsz float %omdu, %omdv
  %w10 = fmul contract nsz float %du, %omdv
  %w01 = fmul contract nsz float %omdu, %dv
  %w11 = fmul contract nsz float %du, %dv
  %px64 = zext nneg i32 %pxsz to i64
  %ru64 = zext nneg i32 %resu to i64
  %row_b = mul nuw nsw i64 %ru64, %px64
  %iv0_64 = zext nneg i32 %iv0 to i64
  %iu0_64 = zext nneg i32 %iu0 to i64
  %r0_off = mul nuw nsw i64 %iv0_64, %row_b
  %u0_off = mul nuw nsw i64 %iu0_64, %px64
  %o00 = add nuw nsw i64 %r0_off, %u0_off
  %o10 = add nuw nsw i64 %o00, %px64
  %o01 = add nuw nsw i64 %o00, %row_b
  %o11 = add nuw nsw i64 %o01, %px64
  %fp00 = getelementptr inbounds i8, ptr %data, i64 %o00
  %fp10 = getelementptr inbounds i8, ptr %data, i64 %o10
  %fp01 = getelementptr inbounds i8, ptr %data, i64 %o01
  %fp11 = getelementptr inbounds i8, ptr %data, i64 %o11
  %fr = call float @ptex_bilerp_chan(ptr %fp00, ptr %fp10, ptr %fp01, ptr %fp11, i32 %dt, i64 0, float %w00, float %w10, float %w01, float %w11)
  %fg_is1 = icmp eq i32 %nc, 1
  br i1 %fg_is1, label %fast_grid_1, label %fast_grid_multi

fast_grid_1:
  %fg1_v = call %struct.Vec3f @pbrt_vec3_make(float %fr, float %fr, float %fr)
  ret %struct.Vec3f %fg1_v

fast_grid_multi:
  %fg = call float @ptex_bilerp_chan(ptr %fp00, ptr %fp10, ptr %fp01, ptr %fp11, i32 %dt, i64 1, float %w00, float %w10, float %w01, float %w11)
  %fg_ge3 = icmp sge i32 %nc, 3
  br i1 %fg_ge3, label %fast_grid_3, label %fast_grid_2

fast_grid_3:
  %fb = call float @ptex_bilerp_chan(ptr %fp00, ptr %fp10, ptr %fp01, ptr %fp11, i32 %dt, i64 2, float %w00, float %w10, float %w01, float %w11)
  %fg3_v = call %struct.Vec3f @pbrt_vec3_make(float %fr, float %fg, float %fb)
  ret %struct.Vec3f %fg3_v

fast_grid_2:
  %fg2_v = call %struct.Vec3f @pbrt_vec3_make(float %fr, float %fg, float 0.0)
  ret %struct.Vec3f %fg2_v

slow_path:
  %p0 = getelementptr inbounds [3 x float], ptr %rgb, i64 0, i64 0
  %p1 = getelementptr inbounds [3 x float], ptr %rgb, i64 0, i64 1
  %p2 = getelementptr inbounds [3 x float], ptr %rgb, i64 0, i64 2
  store float 0.0, ptr %p0, align 4
  store float 0.0, ptr %p1, align 4
  store float 0.0, ptr %p2, align 4
  %nc_s = call i32 @pbrt_ptex_num_channels(ptr %ptex)
  %is1 = icmp eq i32 %nc_s, 1
  %req = select i1 %is1, i32 1, i32 3
  %ok = call i32 @pbrt_ptex_eval_filtered(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2, i32 0, i32 %req, ptr %p0)
  %ok_b = icmp ne i32 %ok, 0
  br i1 %ok_b, label %emit, label %ret_z
emit:
  %r = load float, ptr %p0, align 4
  %g0 = load float, ptr %p1, align 4
  %b0 = load float, ptr %p2, align 4
  %g = select i1 %is1, float %r, float %g0
  %b = select i1 %is1, float %r, float %b0
  %res = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  ret %struct.Vec3f %res
ret_z:
  %z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  ret %struct.Vec3f %z
}

; Dedicated scalar Ptex evaluator: 1-channel Ptex evaluates channel 0 directly
; without RGB broadcast or /3.0 averaging; multi-channel averages RGB.
define dso_local float @pbrt_ptex_eval_float(ptr captures(none) %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2) nounwind {
entry:
  %val_a = alloca float, align 4
  %pn = icmp eq ptr %ptex, null
  br i1 %pn, label %ret_z, label %chk_nc

chk_nc:
  %p_nc = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 5
  %nc = load i32, ptr %p_nc, align 4
  %is1 = icmp eq i32 %nc, 1
  br i1 %is1, label %ch1_chk, label %multi_ch

ch1_chk:
  %p_nf = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 7
  %nf = load i32, ptr %p_nf, align 4
  %fid_ok = icmp ult i32 %faceid, %nf
  %p_mt = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 2
  %mt = load i32, ptr %p_mt, align 4
  %is_quad = icmp eq i32 %mt, 1
  %u_ge0 = fcmp oge float %u, 0.0
  %u_lt1 = fcmp olt float %u, 1.0
  %v_ge0 = fcmp oge float %v, 0.0
  %v_lt1 = fcmp olt float %v, 1.0
  %uv0 = and i1 %u_ge0, %u_lt1
  %uv1 = and i1 %v_ge0, %v_lt1
  %uv_in = and i1 %uv0, %uv1
  %c0 = and i1 %fid_ok, %is_quad
  %c1 = and i1 %c0, %uv_in
  %c1_exp = call i1 @llvm.expect.i1(i1 %c1, i1 true)
  br i1 %c1_exp, label %ch1_res, label %ch1_slow

ch1_res:
  %p_fi = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 12
  %fi = load ptr, ptr %p_fi, align 8
  %fi_ok = icmp ne ptr %fi, null
  br i1 %fi_ok, label %ch1_dims, label %ret_z

ch1_dims:
  %f64 = zext nneg i32 %faceid to i64
  %up_fi = getelementptr inbounds %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 0
  %vp_fi = getelementptr inbounds %struct.PbrtPtexFaceInfo, ptr %fi, i64 %f64, i32 1
  %ul8 = load i8, ptr %up_fi, align 1
  %vl8 = load i8, ptr %vp_fi, align 1
  %ul_lo = icmp uge i8 %ul8, 1
  %ul_hi = icmp ule i8 %ul8, 20
  %vl_lo = icmp uge i8 %vl8, 1
  %vl_hi = icmp ule i8 %vl8, 20
  %ul_ok = and i1 %ul_lo, %ul_hi
  %vl_ok = and i1 %vl_lo, %vl_hi
  %res_ok = and i1 %ul_ok, %vl_ok
  br i1 %res_ok, label %ch1_coords, label %ch1_slow

ch1_coords:
  %ul32 = zext i8 %ul8 to i32
  %vl32 = zext i8 %vl8 to i32
  %resu = shl nuw nsw i32 1, %ul32
  %resv = shl nuw nsw i32 1, %vl32
  %ruf = uitofp i32 %resu to float
  %rvf = uitofp i32 %resv to float
  %au1 = call float @llvm.fabs.f32(float %du1)
  %au2 = call float @llvm.fabs.f32(float %du2)
  %av1 = call float @llvm.fabs.f32(float %dv1)
  %av2 = call float @llvm.fabs.f32(float %dv2)
  %uw_d = fadd float %au1, %au2
  %vw_d = fadd float %av1, %av2
  %tu_w = fmul float %uw_d, %ruf
  %tv_w = fmul float %vw_d, %rvf
  %sm_u = fcmp ole float %tu_w, 1.0
  %sm_v = fcmp ole float %tv_w, 1.0
  %sm_ok = and i1 %sm_u, %sm_v
  br i1 %sm_ok, label %ch1_tap_chk, label %ch1_slow

ch1_tap_chk:
  %fu = call contract nsz float @llvm.fmuladd.f32(float %u, float %ruf, float -0.5)
  %fv = call contract nsz float @llvm.fmuladd.f32(float %v, float %rvf, float -0.5)
  %fu_fl = call float @llvm.floor.f32(float %fu)
  %fv_fl = call float @llvm.floor.f32(float %fv)
  %iu0 = fptosi float %fu_fl to i32
  %iv0 = fptosi float %fv_fl to i32
  %iu1 = add nsw i32 %iu0, 1
  %iv1 = add nsw i32 %iv0, 1
  %in_u0 = icmp sge i32 %iu0, 0
  %in_u1 = icmp slt i32 %iu1, %resu
  %in_v0 = icmp sge i32 %iv0, 0
  %in_v1 = icmp slt i32 %iv1, %resv
  %in_u = and i1 %in_u0, %in_u1
  %in_v = and i1 %in_v0, %in_v1
  %in_all = and i1 %in_u, %in_v
  %in_exp = call i1 @llvm.expect.i1(i1 %in_all, i1 true)
  br i1 %in_exp, label %ch1_face, label %ch1_slow

ch1_face:
  %p_faces = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 18
  %faces = load ptr, ptr %p_faces, align 8
  %ep = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %faces, i64 %f64
  %st_p = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %ep, i64 0, i32 5
  %st = load atomic i8, ptr %st_p acquire, align 1
  %st2 = icmp eq i8 %st, 2
  %st3 = icmp eq i8 %st, 3
  %rdy = or i1 %st2, %st3
  %rdy_exp = call i1 @llvm.expect.i1(i1 %rdy, i1 true)
  br i1 %rdy_exp, label %ch1_eval, label %ch1_load_face

ch1_load_face:
  %fd_l = call ptr @ptex_load_face(ptr %ptex, i32 %faceid)
  %fd_bad = icmp eq ptr %fd_l, null
  br i1 %fd_bad, label %ret_z, label %ch1_eval

ch1_eval:
  %p_dt = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 3
  %p_px = getelementptr inbounds %struct.PbrtPtex, ptr %ptex, i64 0, i32 8
  %dt = load i32, ptr %p_dt, align 4
  %pxsz = load i32, ptr %p_px, align 4
  %dp = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %ep, i64 0, i32 0
  %cp = getelementptr inbounds %struct.PbrtPtexFaceData, ptr %ep, i64 0, i32 4
  %data = load ptr, ptr %dp, align 8
  %isc = load i8, ptr %cp, align 1
  %is_const = icmp ne i8 %isc, 0
  br i1 %is_const, label %ch1_const, label %ch1_grid

ch1_const:
  %cv = call float @ptex_load_chan(ptr %data, i32 %dt, i64 0)
  ret float %cv

ch1_grid:
  %du = fsub contract nsz float %fu, %fu_fl
  %dv = fsub contract nsz float %fv, %fv_fl
  %omdu = fsub contract nsz float 1.0, %du
  %omdv = fsub contract nsz float 1.0, %dv
  %w00 = fmul contract nsz float %omdu, %omdv
  %w10 = fmul contract nsz float %du, %omdv
  %w01 = fmul contract nsz float %omdu, %dv
  %w11 = fmul contract nsz float %du, %dv
  %px64 = zext nneg i32 %pxsz to i64
  %ru64 = zext nneg i32 %resu to i64
  %row_b = mul nuw nsw i64 %ru64, %px64
  %iv0_64 = zext nneg i32 %iv0 to i64
  %iu0_64 = zext nneg i32 %iu0 to i64
  %r0_off = mul nuw nsw i64 %iv0_64, %row_b
  %u0_off = mul nuw nsw i64 %iu0_64, %px64
  %o00 = add nuw nsw i64 %r0_off, %u0_off
  %o10 = add nuw nsw i64 %o00, %px64
  %o01 = add nuw nsw i64 %o00, %row_b
  %o11 = add nuw nsw i64 %o01, %px64
  %fp00 = getelementptr inbounds i8, ptr %data, i64 %o00
  %fp10 = getelementptr inbounds i8, ptr %data, i64 %o10
  %fp01 = getelementptr inbounds i8, ptr %data, i64 %o01
  %fp11 = getelementptr inbounds i8, ptr %data, i64 %o11
  %gv = call float @ptex_bilerp_chan(ptr %fp00, ptr %fp10, ptr %fp01, ptr %fp11, i32 %dt, i64 0, float %w00, float %w10, float %w01, float %w11)
  ret float %gv

ch1_slow:
  store float 0.0, ptr %val_a, align 4
  %ok = call i32 @pbrt_ptex_eval_filtered(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2, i32 0, i32 1, ptr %val_a)
  %ok_b = icmp ne i32 %ok, 0
  br i1 %ok_b, label %ch1_emit, label %ret_z
ch1_emit:
  %sv = load float, ptr %val_a, align 4
  ret float %sv

multi_ch:
  %rgb_m = call %struct.Vec3f @pbrt_ptex_eval_rgb(ptr %ptex, i32 %faceid, float %u, float %v, float %du1, float %dv1, float %du2, float %dv2)
  %mr = extractvalue %struct.Vec3f %rgb_m, 0
  %mg = extractvalue %struct.Vec3f %rgb_m, 1
  %mb = extractvalue %struct.Vec3f %rgb_m, 2
  %ms0 = fadd float %mr, %mg
  %ms1 = fadd float %ms0, %mb
  %mavg = fdiv float %ms1, 3.0
  ret float %mavg

ret_z:
  ret float 0.0
}
