; apps/plytool/triquad_ply.ll -- TriQuadMesh PLY forwarding shims (via lml-ext/ply)
; and TriQuadMesh::Displace (recursive edge-bisection refinement + parallel image
; displacement + smooth vertex normal recomputation).

%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
; Fields 0..13 match %struct.LmlPlyTriQuadMesh ABI (80 bytes); fields 14..16 split quad face_indices (#556).
%struct.TriQuadMesh = type {
  i32, i32, ; 0: n_verts, 1: v_cap
  ptr,      ; 2: p (3*n_verts float)
  ptr,      ; 3: n (3*n_verts float or null)
  ptr,      ; 4: uv (2*n_verts float or null)
  i32, i32, ; 5: n_tri_idx, 6: tri_cap
  ptr,      ; 7: tri_indices (i32*)
  i32, i32, ; 8: n_quad_idx, 9: quad_cap
  ptr,      ; 10: quad_indices (i32*)
  i32, i32, ; 11: n_tri_fi, 12: tfi_cap
  ptr,      ; 13: tri_face_indices (i32* or null)
  i32, i32, ; 14: n_quad_fi, 15: qfi_cap
  ptr       ; 16: quad_face_indices (i32* or null)
}
%struct.PlyScanElem = type { i32, i64, i32, i32 } ; is_face, count, n_props, prop_start
%struct.PlyScanProp = type { i32, i32, i32, i32 } ; is_list, cnt_tid, val_sz, is_vidx
%struct.EdgeMap = type { ptr, ptr, i64, i64 } ; keys(i64*), vals(i32*), cap, count
%struct.DispCtx = type { ptr, ptr, float, float } ; mesh*, img*, scale, uv_scale

declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare float @llvm.sqrt.f32(float)
declare i16 @llvm.bswap.i16(i16)
declare i32 @llvm.bswap.i32(i32)

declare i64 @lml_mix_bits(i64)
declare void @pbrt_err(ptr)
declare i32 @lml_str_eq(ptr captures(none), ptr captures(none)) nounwind memory(read)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare ptr @lml_fs_read_file_alloc(ptr, ptr)
declare i32 @lml_gzip_decompress_capped(ptr, i64, i64, ptr, ptr)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare float @pbrt_image_bilerp(ptr, float, float, i32, i32)

declare void @lml_ply_triquad_free(ptr)
declare i32 @lml_ply_triquad_read_file(ptr, ptr)
declare i32 @lml_ply_triquad_write_file(ptr, ptr)
declare i32 @lml_ply_triquad_to_triangles(ptr)
declare i32 @lml_ply_compute_smooth_normals(ptr)

@s_err_nouv = private unnamed_addr constant [57 x i8] c"Vertex uvs are currently required by Displace(). Sorry.\0A\00", align 1
@s_warn_fi_mismatch = private unnamed_addr constant [58 x i8] c"plytool: warning: face_indices count mismatch; ignoring.\0A\00", align 1
@s_ply_fmt = private unnamed_addr constant [7 x i8] c"format\00", align 1
@s_ply_ascii = private unnamed_addr constant [6 x i8] c"ascii\00", align 1
@s_ply_ble = private unnamed_addr constant [21 x i8] c"binary_little_endian\00", align 1
@s_ply_bbe = private unnamed_addr constant [18 x i8] c"binary_big_endian\00", align 1
@s_ply_elem = private unnamed_addr constant [8 x i8] c"element\00", align 1
@s_ply_face = private unnamed_addr constant [5 x i8] c"face\00", align 1
@s_ply_prop = private unnamed_addr constant [9 x i8] c"property\00", align 1
@s_ply_list = private unnamed_addr constant [5 x i8] c"list\00", align 1
@s_ply_endh = private unnamed_addr constant [11 x i8] c"end_header\00", align 1
@s_ply_vidxs = private unnamed_addr constant [15 x i8] c"vertex_indices\00", align 1
@s_ply_vidx = private unnamed_addr constant [13 x i8] c"vertex_index\00", align 1
@s_pt_char = private unnamed_addr constant [5 x i8] c"char\00", align 1
@s_pt_int8 = private unnamed_addr constant [5 x i8] c"int8\00", align 1
@s_pt_uchar = private unnamed_addr constant [6 x i8] c"uchar\00", align 1
@s_pt_uint8 = private unnamed_addr constant [6 x i8] c"uint8\00", align 1
@s_pt_short = private unnamed_addr constant [6 x i8] c"short\00", align 1
@s_pt_int16 = private unnamed_addr constant [6 x i8] c"int16\00", align 1
@s_pt_ushort = private unnamed_addr constant [7 x i8] c"ushort\00", align 1
@s_pt_uint16 = private unnamed_addr constant [7 x i8] c"uint16\00", align 1
@s_pt_int = private unnamed_addr constant [4 x i8] c"int\00", align 1
@s_pt_int32 = private unnamed_addr constant [6 x i8] c"int32\00", align 1
@s_pt_uint = private unnamed_addr constant [5 x i8] c"uint\00", align 1
@s_pt_uint32 = private unnamed_addr constant [7 x i8] c"uint32\00", align 1
@s_pt_float = private unnamed_addr constant [6 x i8] c"float\00", align 1
@s_pt_float32 = private unnamed_addr constant [8 x i8] c"float32\00", align 1
@s_pt_double = private unnamed_addr constant [7 x i8] c"double\00", align 1
@s_pt_float64 = private unnamed_addr constant [8 x i8] c"float64\00", align 1

; ============================================================================
; Lightweight PLY Face-Kind Scanner (for splitting mixed/skipped face_indices)
; ============================================================================

; Returns type id: 0=i8, 1=u8, 2=i16, 3=u16, 4=i32, 5=u32, 6=f32, 7=f64, -1=unknown
define internal i32 @ply_scan_tid(ptr %s) nounwind memory(read) {
entry:
  %c0 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_char)
  %c1 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_int8)
  %o0 = or i32 %c0, %c1
  %b0 = icmp ne i32 %o0, 0
  br i1 %b0, label %r0, label %t1
r0:
  ret i32 0
t1:
  %c2 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_uchar)
  %c3 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_uint8)
  %o1 = or i32 %c2, %c3
  %b1 = icmp ne i32 %o1, 0
  br i1 %b1, label %r1, label %t2
r1:
  ret i32 1
t2:
  %c4 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_short)
  %c5 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_int16)
  %o2 = or i32 %c4, %c5
  %b2 = icmp ne i32 %o2, 0
  br i1 %b2, label %r2, label %t3
r2:
  ret i32 2
t3:
  %c6 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_ushort)
  %c7 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_uint16)
  %o3 = or i32 %c6, %c7
  %b3 = icmp ne i32 %o3, 0
  br i1 %b3, label %r3, label %t4
r3:
  ret i32 3
t4:
  %c8 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_int)
  %c9 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_int32)
  %o4 = or i32 %c8, %c9
  %b4 = icmp ne i32 %o4, 0
  br i1 %b4, label %r4, label %t5
r4:
  ret i32 4
t5:
  %c10 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_uint)
  %c11 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_uint32)
  %o5 = or i32 %c10, %c11
  %b5 = icmp ne i32 %o5, 0
  br i1 %b5, label %r5, label %t6
r5:
  ret i32 5
t6:
  %c12 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_float)
  %c13 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_float32)
  %o6 = or i32 %c12, %c13
  %b6 = icmp ne i32 %o6, 0
  br i1 %b6, label %r6, label %t7
r6:
  ret i32 6
t7:
  %c14 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_double)
  %c15 = call i32 @lml_str_eq(ptr %s, ptr @s_pt_float64)
  %o7 = or i32 %c14, %c15
  %b7 = icmp ne i32 %o7, 0
  br i1 %b7, label %r7, label %runk
r7:
  ret i32 7
runk:
  ret i32 -1
}

define internal i32 @ply_scan_tid_size(i32 %tid) nounwind memory(none) {
entry:
  switch i32 %tid, label %unk [
    i32 0, label %s1
    i32 1, label %s1
    i32 2, label %s2
    i32 3, label %s2
    i32 4, label %s4
    i32 5, label %s4
    i32 6, label %s4
    i32 7, label %s8
  ]
s1:
  ret i32 1
s2:
  ret i32 2
s4:
  ret i32 4
s8:
  ret i32 8
unk:
  ret i32 0
}

; Read next whitespace-delimited token within current header line (does not cross '\n').
define internal i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos_p, ptr %dst) nounwind {
entry:
  %p0 = load i64, ptr %pos_p, align 8
  br label %skip_sp
skip_sp:
  %p = phi i64 [ %p0, %entry ], [ %p1, %sp_step ]
  %eof = icmp sge i64 %p, %len
  br i1 %eof, label %none, label %sp_chk
sp_chk:
  %cp = getelementptr i8, ptr %buf, i64 %p
  %ch = load i8, ptr %cp, align 1
  %is_sp = icmp eq i8 %ch, 32
  %is_tb = icmp eq i8 %ch, 9
  %is_cr = icmp eq i8 %ch, 13
  %w0 = or i1 %is_sp, %is_tb
  %w = or i1 %w0, %is_cr
  br i1 %w, label %sp_step, label %chk_nl
sp_step:
  %p1 = add i64 %p, 1
  br label %skip_sp
chk_nl:
  %is_nl = icmp eq i8 %ch, 10
  br i1 %is_nl, label %none, label %rd_loop
rd_loop:
  %q = phi i64 [ %p, %chk_nl ], [ %q1, %skip_c ]
  %k = phi i64 [ 0, %chk_nl ], [ %k_nxt, %skip_c ]
  %qeof = icmp sge i64 %q, %len
  br i1 %qeof, label %done, label %rd_chk
rd_chk:
  %qp = getelementptr i8, ptr %buf, i64 %q
  %qc = load i8, ptr %qp, align 1
  %q_ws = icmp ule i8 %qc, 32
  br i1 %q_ws, label %done, label %rd_step
rd_step:
  %fit = icmp slt i64 %k, 63
  br i1 %fit, label %st_c, label %skip_c
st_c:
  %dp = getelementptr i8, ptr %dst, i64 %k
  store i8 %qc, ptr %dp, align 1
  br label %skip_c
skip_c:
  %k_inc = add i64 %k, 1
  %k_nxt = select i1 %fit, i64 %k_inc, i64 %k
  %q1 = add i64 %q, 1
  br label %rd_loop
done:
  %q_fin = phi i64 [ %q, %rd_loop ], [ %q, %rd_chk ]
  %k_fin = phi i64 [ %k, %rd_loop ], [ %k, %rd_chk ]
  %np = getelementptr i8, ptr %dst, i64 %k_fin
  store i8 0, ptr %np, align 1
  store i64 %q_fin, ptr %pos_p, align 8
  ret i32 1
none:
  store i8 0, ptr %dst, align 1
  store i64 %p, ptr %pos_p, align 8
  ret i32 0
}

define internal void @scan_skip_line(ptr %buf, i64 %len, ptr %pos_p) nounwind {
entry:
  %p0 = load i64, ptr %pos_p, align 8
  br label %loop
loop:
  %p = phi i64 [ %p0, %entry ], [ %p1, %step ]
  %eof = icmp sge i64 %p, %len
  br i1 %eof, label %done, label %chk
chk:
  %cp = getelementptr i8, ptr %buf, i64 %p
  %ch = load i8, ptr %cp, align 1
  %p1 = add i64 %p, 1
  %is_nl = icmp eq i8 %ch, 10
  br i1 %is_nl, label %done, label %step
step:
  br label %loop
done:
  %pf = phi i64 [ %p, %loop ], [ %p1, %chk ]
  store i64 %pf, ptr %pos_p, align 8
  ret void
}

define internal i32 @scan_ws_tok(ptr %buf, i64 %len, ptr %pos_p, ptr %dst) nounwind {
entry:
  %p0 = load i64, ptr %pos_p, align 8
  br label %skip_ws
skip_ws:
  %p = phi i64 [ %p0, %entry ], [ %p1, %ws_step ]
  %eof = icmp sge i64 %p, %len
  br i1 %eof, label %none, label %ws_chk
ws_chk:
  %cp = getelementptr i8, ptr %buf, i64 %p
  %ch = load i8, ptr %cp, align 1
  %is_ws = icmp ule i8 %ch, 32
  br i1 %is_ws, label %ws_step, label %rd_loop
ws_step:
  %p1 = add i64 %p, 1
  br label %skip_ws
rd_loop:
  %q = phi i64 [ %p, %ws_chk ], [ %q1, %rd_step ]
  %k = phi i64 [ 0, %ws_chk ], [ %k_nxt, %rd_step ]
  %qeof = icmp sge i64 %q, %len
  br i1 %qeof, label %done, label %rd_chk
rd_chk:
  %qp = getelementptr i8, ptr %buf, i64 %q
  %qc = load i8, ptr %qp, align 1
  %q_ws = icmp ule i8 %qc, 32
  br i1 %q_ws, label %done, label %rd_body
rd_body:
  %fit = icmp slt i64 %k, 63
  br i1 %fit, label %st_c, label %rd_step
st_c:
  %dp = getelementptr i8, ptr %dst, i64 %k
  store i8 %qc, ptr %dp, align 1
  br label %rd_step
rd_step:
  %k_inc = add i64 %k, 1
  %k_nxt = select i1 %fit, i64 %k_inc, i64 %k
  %q1 = add i64 %q, 1
  br label %rd_loop
done:
  %np = getelementptr i8, ptr %dst, i64 %k
  store i8 0, ptr %np, align 1
  store i64 %q, ptr %pos_p, align 8
  ret i32 1
none:
  store i8 0, ptr %dst, align 1
  store i64 %p, ptr %pos_p, align 8
  ret i32 0
}

define internal i32 @scan_ws_skip(ptr %buf, i64 %len, ptr %pos_p) nounwind {
entry:
  %p0 = load i64, ptr %pos_p, align 8
  br label %skip_ws
skip_ws:
  %p = phi i64 [ %p0, %entry ], [ %p1, %ws_step ]
  %eof = icmp sge i64 %p, %len
  br i1 %eof, label %none, label %ws_chk
ws_chk:
  %cp = getelementptr i8, ptr %buf, i64 %p
  %ch = load i8, ptr %cp, align 1
  %is_ws = icmp ule i8 %ch, 32
  br i1 %is_ws, label %ws_step, label %tok_loop
ws_step:
  %p1 = add i64 %p, 1
  br label %skip_ws
tok_loop:
  %q = phi i64 [ %p, %ws_chk ], [ %q1, %tok_step ]
  %qeof = icmp sge i64 %q, %len
  br i1 %qeof, label %done, label %tok_chk
tok_chk:
  %qp = getelementptr i8, ptr %buf, i64 %q
  %qc = load i8, ptr %qp, align 1
  %q_ws = icmp ule i8 %qc, 32
  br i1 %q_ws, label %done, label %tok_step
tok_step:
  %q1 = add i64 %q, 1
  br label %tok_loop
done:
  store i64 %q, ptr %pos_p, align 8
  ret i32 1
none:
  store i64 %p, ptr %pos_p, align 8
  ret i32 0
}

define internal i32 @scan_bin_int(ptr %buf, i64 %len, ptr %pos_p, i32 %fmt, i32 %tid, ptr %out_v) nounwind {
entry:
  %p = load i64, ptr %pos_p, align 8
  %is_be = icmp eq i32 %fmt, 2
  switch i32 %tid, label %fail [
    i32 0, label %r_i8
    i32 1, label %r_u8
    i32 2, label %r_i16
    i32 3, label %r_u16
    i32 4, label %r_i32
    i32 5, label %r_u32
  ]
r_i8:
  %e_i8 = add i64 %p, 1
  %o_i8 = icmp sgt i64 %e_i8, %len
  br i1 %o_i8, label %fail, label %d_i8
d_i8:
  %p_i8 = getelementptr i8, ptr %buf, i64 %p
  %v_i8 = load i8, ptr %p_i8, align 1
  %x_i8 = sext i8 %v_i8 to i64
  store i64 %x_i8, ptr %out_v, align 8
  store i64 %e_i8, ptr %pos_p, align 8
  ret i32 1
r_u8:
  %e_u8 = add i64 %p, 1
  %o_u8 = icmp sgt i64 %e_u8, %len
  br i1 %o_u8, label %fail, label %d_u8
d_u8:
  %p_u8 = getelementptr i8, ptr %buf, i64 %p
  %v_u8 = load i8, ptr %p_u8, align 1
  %x_u8 = zext i8 %v_u8 to i64
  store i64 %x_u8, ptr %out_v, align 8
  store i64 %e_u8, ptr %pos_p, align 8
  ret i32 1
r_i16:
  %e_i16 = add i64 %p, 2
  %o_i16 = icmp sgt i64 %e_i16, %len
  br i1 %o_i16, label %fail, label %d_i16
d_i16:
  %p_i16 = getelementptr i8, ptr %buf, i64 %p
  %raw_i16 = load i16, ptr %p_i16, align 1
  %sw_i16 = call i16 @llvm.bswap.i16(i16 %raw_i16)
  %v_i16 = select i1 %is_be, i16 %sw_i16, i16 %raw_i16
  %x_i16 = sext i16 %v_i16 to i64
  store i64 %x_i16, ptr %out_v, align 8
  store i64 %e_i16, ptr %pos_p, align 8
  ret i32 1
r_u16:
  %e_u16 = add i64 %p, 2
  %o_u16 = icmp sgt i64 %e_u16, %len
  br i1 %o_u16, label %fail, label %d_u16
d_u16:
  %p_u16 = getelementptr i8, ptr %buf, i64 %p
  %raw_u16 = load i16, ptr %p_u16, align 1
  %sw_u16 = call i16 @llvm.bswap.i16(i16 %raw_u16)
  %v_u16 = select i1 %is_be, i16 %sw_u16, i16 %raw_u16
  %x_u16 = zext i16 %v_u16 to i64
  store i64 %x_u16, ptr %out_v, align 8
  store i64 %e_u16, ptr %pos_p, align 8
  ret i32 1
r_i32:
  %e_i32 = add i64 %p, 4
  %o_i32 = icmp sgt i64 %e_i32, %len
  br i1 %o_i32, label %fail, label %d_i32
d_i32:
  %p_i32 = getelementptr i8, ptr %buf, i64 %p
  %raw_i32 = load i32, ptr %p_i32, align 1
  %sw_i32 = call i32 @llvm.bswap.i32(i32 %raw_i32)
  %v_i32 = select i1 %is_be, i32 %sw_i32, i32 %raw_i32
  %x_i32 = sext i32 %v_i32 to i64
  store i64 %x_i32, ptr %out_v, align 8
  store i64 %e_i32, ptr %pos_p, align 8
  ret i32 1
r_u32:
  %e_u32 = add i64 %p, 4
  %o_u32 = icmp sgt i64 %e_u32, %len
  br i1 %o_u32, label %fail, label %d_u32
d_u32:
  %p_u32 = getelementptr i8, ptr %buf, i64 %p
  %raw_u32 = load i32, ptr %p_u32, align 1
  %sw_u32 = call i32 @llvm.bswap.i32(i32 %raw_u32)
  %v_u32 = select i1 %is_be, i32 %sw_u32, i32 %raw_u32
  %x_u32 = zext i32 %v_u32 to i64
  store i64 %x_u32, ptr %out_v, align 8
  store i64 %e_u32, ptr %pos_p, align 8
  ret i32 1
fail:
  ret i32 0
}

; Scan a PLY file (ASCII, binary LE/BE, or .ply.gz) to record per-face kind (3=tri, 4=quad, 0=other).
define internal i32 @tq_scan_face_kinds(ptr %path, ptr %out_fk, ptr %out_nf) nounwind {
entry:
  %flen = alloca i64, align 8
  %dec_buf = alloca ptr, align 8
  %dec_len = alloca i64, align 8
  %pos = alloca i64, align 8
  %tok0 = alloca [64 x i8], align 1
  %tok1 = alloca [64 x i8], align 1
  %tok2 = alloca [64 x i8], align 1
  %tok3 = alloca [64 x i8], align 1
  %tmp_i64 = alloca i64, align 8
  %tmp_endp = alloca ptr, align 8
  %elems_p = alloca ptr, align 8
  %props_p = alloca ptr, align 8
  %n_elems_p = alloca i32, align 4
  %cap_elems_p = alloca i32, align 4
  %n_props_p = alloca i32, align 4
  %cap_props_p = alloca i32, align 4

  store ptr null, ptr %out_fk, align 8
  store i64 0, ptr %out_nf, align 8
  store i64 0, ptr %flen, align 8
  %raw = call ptr @lml_fs_read_file_alloc(ptr %path, ptr %flen)
  %no_raw = icmp eq ptr %raw, null
  br i1 %no_raw, label %ret0, label %chk_gz

chk_gz:
  %raw_len = load i64, ptr %flen, align 8
  %ge18 = icmp sge i64 %raw_len, 18
  br i1 %ge18, label %chk_gz_m, label %prep_hdr
chk_gz_m:
  %b0 = load i8, ptr %raw, align 1
  %p1 = getelementptr i8, ptr %raw, i64 1
  %b1 = load i8, ptr %p1, align 1
  %m0 = icmp eq i8 %b0, 31
  %m1 = icmp eq i8 %b1, -117
  %is_gz = and i1 %m0, %m1
  br i1 %is_gz, label %do_gz, label %prep_hdr
do_gz:
  store ptr null, ptr %dec_buf, align 8
  store i64 0, ptr %dec_len, align 8
  %gz_ok = call i32 @lml_gzip_decompress_capped(ptr %raw, i64 %raw_len, i64 2147483648, ptr %dec_buf, ptr %dec_len)
  call void @lml_free(ptr %raw)
  %gz_b = icmp ne i32 %gz_ok, 0
  br i1 %gz_b, label %gz_ok_b, label %ret0
gz_ok_b:
  %dbuf = load ptr, ptr %dec_buf, align 8
  %dlen = load i64, ptr %dec_len, align 8
  %db_n = icmp eq ptr %dbuf, null
  br i1 %db_n, label %ret0, label %prep_hdr

prep_hdr:
  %buf = phi ptr [ %raw, %chk_gz ], [ %raw, %chk_gz_m ], [ %dbuf, %gz_ok_b ]
  %len = phi i64 [ %raw_len, %chk_gz ], [ %raw_len, %chk_gz_m ], [ %dlen, %gz_ok_b ]
  store i64 0, ptr %pos, align 8
  %e_szp = getelementptr %struct.PlyScanElem, ptr null, i64 16
  %e_sz0 = ptrtoint ptr %e_szp to i64
  %p_szp = getelementptr %struct.PlyScanProp, ptr null, i64 64
  %p_sz0 = ptrtoint ptr %p_szp to i64
  %e0 = call ptr @lml_alloc_zero(i64 %e_sz0)
  %pr0 = call ptr @lml_alloc_zero(i64 %p_sz0)
  store ptr %e0, ptr %elems_p, align 8
  store ptr %pr0, ptr %props_p, align 8
  store i32 0, ptr %n_elems_p, align 4
  store i32 16, ptr %cap_elems_p, align 4
  store i32 0, ptr %n_props_p, align 4
  store i32 64, ptr %cap_props_p, align 4
  %en0 = icmp eq ptr %e0, null
  %pn0 = icmp eq ptr %pr0, null
  %oom0 = or i1 %en0, %pn0
  br i1 %oom0, label %fail_all, label %hdr_loop

hdr_loop:
  %fmt = phi i32 [ -1, %prep_hdr ], [ %fmt_n, %hdr_next ]
  %cur_p = load i64, ptr %pos, align 8
  %heof = icmp sge i64 %cur_p, %len
  br i1 %heof, label %fail_all, label %hdr_tok
hdr_tok:
  %got0 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok0)
  %has0 = icmp ne i32 %got0, 0
  br i1 %has0, label %hdr_disp, label %hdr_eol
hdr_disp:
  %is_eh = call i32 @lml_str_eq(ptr %tok0, ptr @s_ply_endh)
  %eh_b = icmp ne i32 %is_eh, 0
  br i1 %eh_b, label %hdr_done, label %chk_fmt
chk_fmt:
  %is_fm = call i32 @lml_str_eq(ptr %tok0, ptr @s_ply_fmt)
  %fm_b = icmp ne i32 %is_fm, 0
  br i1 %fm_b, label %do_fmt, label %chk_el
do_fmt:
  %gf1 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok1)
  %gf1_b = icmp ne i32 %gf1, 0
  br i1 %gf1_b, label %fmt_cmp, label %fail_all
fmt_cmp:
  %fa = call i32 @lml_str_eq(ptr %tok1, ptr @s_ply_ascii)
  %fl = call i32 @lml_str_eq(ptr %tok1, ptr @s_ply_ble)
  %fb = call i32 @lml_str_eq(ptr %tok1, ptr @s_ply_bbe)
  %ba = icmp ne i32 %fa, 0
  %bl = icmp ne i32 %fl, 0
  %bb = icmp ne i32 %fb, 0
  %f_v0 = select i1 %bb, i32 2, i32 -1
  %f_v1 = select i1 %bl, i32 1, i32 %f_v0
  %f_v2 = select i1 %ba, i32 0, i32 %f_v1
  br label %hdr_eol

chk_el:
  %is_el = call i32 @lml_str_eq(ptr %tok0, ptr @s_ply_elem)
  %el_b = icmp ne i32 %is_el, 0
  br i1 %el_b, label %do_el, label %chk_pr
do_el:
  %ge1 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok1)
  %ge2 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok2)
  %ge12 = and i32 %ge1, %ge2
  %ge_b = icmp ne i32 %ge12, 0
  br i1 %ge_b, label %el_cnt, label %fail_all
el_cnt:
  %ec_ok = call i32 @lml_parse_i64(ptr %tok2, ptr %tmp_endp, ptr %tmp_i64)
  %ec_b = icmp ne i32 %ec_ok, 0
  br i1 %ec_b, label %el_grow_chk, label %fail_all
el_grow_chk:
  %ec_val = load i64, ptr %tmp_i64, align 8
  %ec_neg = icmp slt i64 %ec_val, 0
  br i1 %ec_neg, label %fail_all, label %el_push
el_push:
  %ne = load i32, ptr %n_elems_p, align 4
  %ce = load i32, ptr %cap_elems_p, align 4
  %need_ge = icmp sge i32 %ne, %ce
  br i1 %need_ge, label %el_grow, label %el_store
el_grow:
  %nce = shl i32 %ce, 1
  %nce64 = sext i32 %nce to i64
  %egp = getelementptr %struct.PlyScanElem, ptr null, i64 %nce64
  %eb = ptrtoint ptr %egp to i64
  %oe = load ptr, ptr %elems_p, align 8
  %ne_p = call ptr @lml_realloc(ptr %oe, i64 %eb)
  %ne_n = icmp eq ptr %ne_p, null
  br i1 %ne_n, label %fail_all, label %el_grow_ok
el_grow_ok:
  store ptr %ne_p, ptr %elems_p, align 8
  store i32 %nce, ptr %cap_elems_p, align 4
  br label %el_store
el_store:
  %ea = load ptr, ptr %elems_p, align 8
  %ne64 = sext i32 %ne to i64
  %eslot = getelementptr %struct.PlyScanElem, ptr %ea, i64 %ne64
  %is_f = call i32 @lml_str_eq(ptr %tok1, ptr @s_ply_face)
  %np_cur = load i32, ptr %n_props_p, align 4
  %ef0 = getelementptr %struct.PlyScanElem, ptr %eslot, i64 0, i32 0
  %ef1 = getelementptr %struct.PlyScanElem, ptr %eslot, i64 0, i32 1
  %ef2 = getelementptr %struct.PlyScanElem, ptr %eslot, i64 0, i32 2
  %ef3 = getelementptr %struct.PlyScanElem, ptr %eslot, i64 0, i32 3
  store i32 %is_f, ptr %ef0, align 4
  store i64 %ec_val, ptr %ef1, align 8
  store i32 0, ptr %ef2, align 4
  store i32 %np_cur, ptr %ef3, align 4
  %ne1 = add i32 %ne, 1
  store i32 %ne1, ptr %n_elems_p, align 4
  br label %hdr_eol

chk_pr:
  %is_pr = call i32 @lml_str_eq(ptr %tok0, ptr @s_ply_prop)
  %pr_b = icmp ne i32 %is_pr, 0
  br i1 %pr_b, label %do_pr, label %hdr_eol
do_pr:
  %ne_c = load i32, ptr %n_elems_p, align 4
  %has_el = icmp sgt i32 %ne_c, 0
  br i1 %has_el, label %pr_rd0, label %hdr_eol
pr_rd0:
  %gp0 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok1)
  %gp0_b = icmp ne i32 %gp0, 0
  br i1 %gp0_b, label %pr_chk_list, label %fail_all
pr_chk_list:
  %is_ls = call i32 @lml_str_eq(ptr %tok1, ptr @s_ply_list)
  %ls_b = icmp ne i32 %is_ls, 0
  br i1 %ls_b, label %pr_list, label %pr_scalar
pr_list:
  %gl1 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok1)
  %gl2 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok2)
  %gl3 = call i32 @scan_hdr_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok3)
  %gl01 = and i32 %gl1, %gl2
  %gl_all = and i32 %gl01, %gl3
  %gl_b = icmp ne i32 %gl_all, 0
  br i1 %gl_b, label %pr_list_t, label %fail_all
pr_list_t:
  %ctid = call i32 @ply_scan_tid(ptr %tok1)
  %vtid_l = call i32 @ply_scan_tid(ptr %tok2)
  %vsz_l = call i32 @ply_scan_tid_size(i32 %vtid_l)
  %bad_ct = icmp slt i32 %ctid, 0
  %bad_vs = icmp sle i32 %vsz_l, 0
  %bad_lt = or i1 %bad_ct, %bad_vs
  br i1 %bad_lt, label %fail_all, label %pr_list_vi
pr_list_vi:
  %vi1 = call i32 @lml_str_eq(ptr %tok3, ptr @s_ply_vidxs)
  %vi2 = call i32 @lml_str_eq(ptr %tok3, ptr @s_ply_vidx)
  %vi_any = or i32 %vi1, %vi2
  %vi_flag = icmp ne i32 %vi_any, 0
  %vi_i = zext i1 %vi_flag to i32
  br label %pr_push

pr_scalar:
  %vtid_s = call i32 @ply_scan_tid(ptr %tok1)
  %vsz_s = call i32 @ply_scan_tid_size(i32 %vtid_s)
  %bad_sv = icmp sle i32 %vsz_s, 0
  br i1 %bad_sv, label %fail_all, label %pr_push

pr_push:
  %p_is_list = phi i32 [ 1, %pr_list_vi ], [ 0, %pr_scalar ]
  %p_ctid = phi i32 [ %ctid, %pr_list_vi ], [ 0, %pr_scalar ]
  %p_vsz = phi i32 [ %vsz_l, %pr_list_vi ], [ %vsz_s, %pr_scalar ]
  %p_vidx = phi i32 [ %vi_i, %pr_list_vi ], [ 0, %pr_scalar ]
  %np = load i32, ptr %n_props_p, align 4
  %cp = load i32, ptr %cap_props_p, align 4
  %need_gp = icmp sge i32 %np, %cp
  br i1 %need_gp, label %pr_grow, label %pr_store
pr_grow:
  %ncp = shl i32 %cp, 1
  %ncp64 = sext i32 %ncp to i64
  %pgp = getelementptr %struct.PlyScanProp, ptr null, i64 %ncp64
  %pb = ptrtoint ptr %pgp to i64
  %op = load ptr, ptr %props_p, align 8
  %np_new = call ptr @lml_realloc(ptr %op, i64 %pb)
  %np_n = icmp eq ptr %np_new, null
  br i1 %np_n, label %fail_all, label %pr_grow_ok
pr_grow_ok:
  store ptr %np_new, ptr %props_p, align 8
  store i32 %ncp, ptr %cap_props_p, align 4
  br label %pr_store
pr_store:
  %pa = load ptr, ptr %props_p, align 8
  %np64 = sext i32 %np to i64
  %pslot = getelementptr %struct.PlyScanProp, ptr %pa, i64 %np64
  %pf0 = getelementptr %struct.PlyScanProp, ptr %pslot, i64 0, i32 0
  %pf1 = getelementptr %struct.PlyScanProp, ptr %pslot, i64 0, i32 1
  %pf2 = getelementptr %struct.PlyScanProp, ptr %pslot, i64 0, i32 2
  %pf3 = getelementptr %struct.PlyScanProp, ptr %pslot, i64 0, i32 3
  store i32 %p_is_list, ptr %pf0, align 4
  store i32 %p_ctid, ptr %pf1, align 4
  store i32 %p_vsz, ptr %pf2, align 4
  store i32 %p_vidx, ptr %pf3, align 4
  %np1 = add i32 %np, 1
  store i32 %np1, ptr %n_props_p, align 4
  %ce_idx = sub i32 %ne_c, 1
  %ce_i64 = sext i32 %ce_idx to i64
  %ea2 = load ptr, ptr %elems_p, align 8
  %ce_p = getelementptr %struct.PlyScanElem, ptr %ea2, i64 %ce_i64, i32 2
  %ce_np = load i32, ptr %ce_p, align 4
  %ce_np1 = add i32 %ce_np, 1
  store i32 %ce_np1, ptr %ce_p, align 4
  br label %hdr_eol

hdr_eol:
  %fmt_n = phi i32 [ %fmt, %hdr_tok ], [ %f_v2, %fmt_cmp ], [ %fmt, %el_store ], [ %fmt, %chk_pr ], [ %fmt, %do_pr ], [ %fmt, %pr_store ]
  call void @scan_skip_line(ptr %buf, i64 %len, ptr %pos)
  br label %hdr_next
hdr_next:
  br label %hdr_loop

hdr_done:
  call void @scan_skip_line(ptr %buf, i64 %len, ptr %pos)
  %bad_fmt = icmp slt i32 %fmt, 0
  br i1 %bad_fmt, label %fail_all, label %body_init

body_init:
  %n_elems = load i32, ptr %n_elems_p, align 4
  %elems = load ptr, ptr %elems_p, align 8
  %props = load ptr, ptr %props_p, align 8
  %is_asc = icmp eq i32 %fmt, 0
  br label %el_loop

el_loop:
  %ei = phi i32 [ 0, %body_init ], [ %ei1, %el_next ]
  %el_more = icmp slt i32 %ei, %n_elems
  br i1 %el_more, label %el_body, label %fail_all
el_body:
  %ei64 = sext i32 %ei to i64
  %ep = getelementptr %struct.PlyScanElem, ptr %elems, i64 %ei64
  %ef0_p = getelementptr %struct.PlyScanElem, ptr %ep, i64 0, i32 0
  %ef1_p = getelementptr %struct.PlyScanElem, ptr %ep, i64 0, i32 1
  %ef2_p = getelementptr %struct.PlyScanElem, ptr %ep, i64 0, i32 2
  %ef3_p = getelementptr %struct.PlyScanElem, ptr %ep, i64 0, i32 3
  %e_isf = load i32, ptr %ef0_p, align 4
  %e_cnt = load i64, ptr %ef1_p, align 8
  %e_np = load i32, ptr %ef2_p, align 4
  %e_ps = load i32, ptr %ef3_p, align 4
  %is_face_el = icmp ne i32 %e_isf, 0
  br i1 %is_face_el, label %alloc_fk, label %inst_loop_init
alloc_fk:
  %fk_z = icmp sle i64 %e_cnt, 0
  %fk_sz = select i1 %fk_z, i64 1, i64 %e_cnt
  %fk_mem = call ptr @lml_alloc_zero(i64 %fk_sz)
  %fk_null = icmp eq ptr %fk_mem, null
  br i1 %fk_null, label %fail_all, label %inst_loop_init
inst_loop_init:
  %fk = phi ptr [ null, %el_body ], [ %fk_mem, %alloc_fk ]
  br label %inst_loop

inst_loop:
  %ii = phi i64 [ 0, %inst_loop_init ], [ %ii1, %inst_next ]
  %im = icmp slt i64 %ii, %e_cnt
  br i1 %im, label %prop_loop_init, label %el_done
prop_loop_init:
  br label %prop_loop
prop_loop:
  %pi = phi i32 [ 0, %prop_loop_init ], [ %pi1, %prop_next ]
  %pm = icmp slt i32 %pi, %e_np
  br i1 %pm, label %prop_body, label %inst_next
prop_body:
  %pidx = add i32 %e_ps, %pi
  %pidx64 = sext i32 %pidx to i64
  %pp = getelementptr %struct.PlyScanProp, ptr %props, i64 %pidx64
  %pp0 = getelementptr %struct.PlyScanProp, ptr %pp, i64 0, i32 0
  %pp1 = getelementptr %struct.PlyScanProp, ptr %pp, i64 0, i32 1
  %pp2 = getelementptr %struct.PlyScanProp, ptr %pp, i64 0, i32 2
  %pp3 = getelementptr %struct.PlyScanProp, ptr %pp, i64 0, i32 3
  %pr_is_l = load i32, ptr %pp0, align 4
  %pr_ctid = load i32, ptr %pp1, align 4
  %pr_vsz = load i32, ptr %pp2, align 4
  %pr_vidx = load i32, ptr %pp3, align 4
  %is_l = icmp ne i32 %pr_is_l, 0
  br i1 %is_l, label %rd_list, label %rd_scal

rd_list:
  br i1 %is_asc, label %rd_lc_asc, label %rd_lc_bin
rd_lc_asc:
  %lta = call i32 @scan_ws_tok(ptr %buf, i64 %len, ptr %pos, ptr %tok0)
  %lta_b = icmp ne i32 %lta, 0
  br i1 %lta_b, label %rd_lc_ap, label %fail_fk
rd_lc_ap:
  %lpa = call i32 @lml_parse_i64(ptr %tok0, ptr %tmp_endp, ptr %tmp_i64)
  %lpa_b = icmp ne i32 %lpa, 0
  br i1 %lpa_b, label %got_lc, label %fail_fk
rd_lc_bin:
  %lpb = call i32 @scan_bin_int(ptr %buf, i64 %len, ptr %pos, i32 %fmt, i32 %pr_ctid, ptr %tmp_i64)
  %lpb_b = icmp ne i32 %lpb, 0
  br i1 %lpb_b, label %got_lc, label %fail_fk

got_lc:
  %lc = load i64, ptr %tmp_i64, align 8
  %lc_neg = icmp slt i64 %lc, 0
  br i1 %lc_neg, label %fail_fk, label %chk_rec_fk
chk_rec_fk:
  %vi_b = icmp ne i32 %pr_vidx, 0
  %rec_fk = and i1 %is_face_el, %vi_b
  br i1 %rec_fk, label %do_rec_fk, label %skip_list
do_rec_fk:
  %is3 = icmp eq i64 %lc, 3
  %is4 = icmp eq i64 %lc, 4
  %k0 = select i1 %is4, i8 4, i8 0
  %kv = select i1 %is3, i8 3, i8 %k0
  %fkp = getelementptr i8, ptr %fk, i64 %ii
  store i8 %kv, ptr %fkp, align 1
  br label %skip_list

skip_list:
  br i1 %is_asc, label %sk_asc_loop, label %sk_bin
sk_asc_loop:
  %sk = phi i64 [ 0, %skip_list ], [ %sk1, %sk_asc_step ]
  %skm = icmp slt i64 %sk, %lc
  br i1 %skm, label %sk_asc_step, label %prop_next
sk_asc_step:
  %sk_ok = call i32 @scan_ws_skip(ptr %buf, i64 %len, ptr %pos)
  %sk_b = icmp ne i32 %sk_ok, 0
  %sk1 = add i64 %sk, 1
  br i1 %sk_b, label %sk_asc_loop, label %fail_fk
sk_bin:
  %vsz64 = sext i32 %pr_vsz to i64
  %skip_b = mul i64 %lc, %vsz64
  %p_cur_b = load i64, ptr %pos, align 8
  %p_nxt_b = add i64 %p_cur_b, %skip_b
  %oob_b = icmp sgt i64 %p_nxt_b, %len
  br i1 %oob_b, label %fail_fk, label %sk_bin_ok
sk_bin_ok:
  store i64 %p_nxt_b, ptr %pos, align 8
  br label %prop_next

rd_scal:
  br i1 %is_asc, label %rs_asc, label %rs_bin
rs_asc:
  %rsa_ok = call i32 @scan_ws_skip(ptr %buf, i64 %len, ptr %pos)
  %rsa_b = icmp ne i32 %rsa_ok, 0
  br i1 %rsa_b, label %prop_next, label %fail_fk
rs_bin:
  %svsz64 = sext i32 %pr_vsz to i64
  %p_cur_s = load i64, ptr %pos, align 8
  %p_nxt_s = add i64 %p_cur_s, %svsz64
  %oob_s = icmp sgt i64 %p_nxt_s, %len
  br i1 %oob_s, label %fail_fk, label %rs_bin_ok
rs_bin_ok:
  store i64 %p_nxt_s, ptr %pos, align 8
  br label %prop_next

prop_next:
  %pi1 = add i32 %pi, 1
  br label %prop_loop

inst_next:
  %ii1 = add i64 %ii, 1
  br label %inst_loop

el_done:
  br i1 %is_face_el, label %ret_ok, label %el_next
el_next:
  %ei1 = add i32 %ei, 1
  br label %el_loop

ret_ok:
  store ptr %fk, ptr %out_fk, align 8
  store i64 %e_cnt, ptr %out_nf, align 8
  call void @lml_free(ptr %elems)
  call void @lml_free(ptr %props)
  call void @lml_free(ptr %buf)
  ret i32 1

fail_fk:
  call void @lml_free(ptr %fk)
  br label %fail_all
fail_all:
  %ep_f = load ptr, ptr %elems_p, align 8
  %pp_f = load ptr, ptr %props_p, align 8
  call void @lml_free(ptr %ep_f)
  call void @lml_free(ptr %pp_f)
  call void @lml_free(ptr %buf)
  br label %ret0
ret0:
  ret i32 0
}

; ============================================================================
; TriQuadMesh PLY I/O, Triangulation & Smooth Normals (via lml-ext/ply)
; ============================================================================

define internal i32 @tq_push_tri_fi(ptr %m, i32 %fi) nounwind {
entry:
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 11
  %cp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 12
  %dp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 13
  %n = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %n64 = sext i32 %n to i64
  %cap64 = sext i32 %cap to i64
  %need64 = add i64 %n64, 1
  %too_big = icmp sgt i64 %need64, 2147483647
  br i1 %too_big, label %ret0, label %chk_grow
chk_grow:
  %grow = icmp sgt i64 %need64, %cap64
  br i1 %grow, label %do_grow, label %store_it
do_grow:
  %c2 = shl i64 %cap64, 1
  %nc0 = icmp sgt i64 %c2, %need64
  %nc1 = select i1 %nc0, i64 %c2, i64 %need64
  %minc = icmp slt i64 %nc1, 64
  %nc2 = select i1 %minc, i64 64, i64 %nc1
  %hi_c = icmp sgt i64 %nc2, 2147483647
  %ncap64 = select i1 %hi_c, i64 2147483647, i64 %nc2
  %cur = load ptr, ptr %dp, align 8
  %nbytes = shl i64 %ncap64, 2
  %newp = call ptr @lml_realloc(ptr %cur, i64 %nbytes)
  %is_null = icmp eq ptr %newp, null
  br i1 %is_null, label %ret0, label %upd_cap
upd_cap:
  %ncap = trunc i64 %ncap64 to i32
  store ptr %newp, ptr %dp, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %store_it
store_it:
  %arr = load ptr, ptr %dp, align 8
  %e0 = getelementptr i32, ptr %arr, i64 %n64
  store i32 %fi, ptr %e0, align 4
  %need32 = trunc i64 %need64 to i32
  store i32 %need32, ptr %np, align 4
  ret i32 1
ret0:
  ret i32 0
}

define dso_local void @tq_mesh_free(ptr %m) nounwind {
entry:
  %is_null = icmp eq ptr %m, null
  br i1 %is_null, label %done, label %do_free
do_free:
  %nqfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 14
  %qcap_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 15
  %qfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 16
  %qfi = load ptr, ptr %qfi_p, align 8
  call void @lml_free(ptr %qfi)
  store i32 0, ptr %nqfi_p, align 4
  store i32 0, ptr %qcap_p, align 4
  store ptr null, ptr %qfi_p, align 8
  call void @lml_ply_triquad_free(ptr %m)
  br label %done
done:
  ret void
}

define dso_local i32 @tq_ply_read(ptr %path, ptr %out_mesh) nounwind {
entry:
  %fk_ptr = alloca ptr, align 8
  %nf_val = alloca i64, align 8
  %null_m = icmp eq ptr %out_mesh, null
  br i1 %null_m, label %ret0, label %init_qfi
init_qfi:
  %nqfi_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 14
  %qcap_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 15
  %qfi_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 16
  store i32 0, ptr %nqfi_p, align 4
  store i32 0, ptr %qcap_p, align 4
  store ptr null, ptr %qfi_p, align 8
  %r = call i32 @lml_ply_triquad_read_file(ptr %path, ptr %out_mesh)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %chk_fi, label %ret0

chk_fi:
  %nti_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 5
  %nqi_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 8
  %nfi_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 11
  %fcap_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 12
  %fi_p = getelementptr %struct.TriQuadMesh, ptr %out_mesh, i64 0, i32 13
  %n_raw_fi = load i32, ptr %nfi_p, align 4
  %raw_fi = load ptr, ptr %fi_p, align 8
  %has_fi0 = icmp sgt i32 %n_raw_fi, 0
  %has_fi1 = icmp ne ptr %raw_fi, null
  %has_fi = and i1 %has_fi0, %has_fi1
  br i1 %has_fi, label %classify_fi, label %ret1

classify_fi:
  %nti = load i32, ptr %nti_p, align 4
  %nqi = load i32, ptr %nqi_p, align 4
  %ntris = sdiv i32 %nti, 3
  %nquads = sdiv i32 %nqi, 4
  ; Fast path 1: pure triangles matching face_indices count -> already in tri_face_indices
  %no_q = icmp eq i32 %nquads, 0
  %eq_t = icmp eq i32 %n_raw_fi, %ntris
  %pure_t = and i1 %no_q, %eq_t
  br i1 %pure_t, label %ret1, label %chk_pure_q
chk_pure_q:
  ; Fast path 2: pure quads matching face_indices count -> move to quad_face_indices
  %no_t = icmp eq i32 %ntris, 0
  %eq_q = icmp eq i32 %n_raw_fi, %nquads
  %pure_q = and i1 %no_t, %eq_q
  br i1 %pure_q, label %move_to_q, label %scan_mixed
move_to_q:
  %raw_fcap = load i32, ptr %fcap_p, align 4
  store i32 %n_raw_fi, ptr %nqfi_p, align 4
  store i32 %raw_fcap, ptr %qcap_p, align 4
  store ptr %raw_fi, ptr %qfi_p, align 8
  store i32 0, ptr %nfi_p, align 4
  store i32 0, ptr %fcap_p, align 4
  store ptr null, ptr %fi_p, align 8
  ret i32 1

scan_mixed:
  ; Mixed tri/quad and/or skipped non-tri/quad faces: split face_indices by original face kind (#556)
  %sc_ok = call i32 @tq_scan_face_kinds(ptr %path, ptr %fk_ptr, ptr %nf_val)
  %sc_b = icmp ne i32 %sc_ok, 0
  br i1 %sc_b, label %chk_match, label %discard_fi
chk_match:
  %fk = load ptr, ptr %fk_ptr, align 8
  %nf = load i64, ptr %nf_val, align 8
  %nraw64 = sext i32 %n_raw_fi to i64
  %cnt_eq = icmp eq i64 %nraw64, %nf
  br i1 %cnt_eq, label %split_alloc, label %mismatch_fi
mismatch_fi:
  call void @lml_free(ptr %fk)
  call void @pbrt_err(ptr @s_warn_fi_mismatch)
  br label %discard_fi
discard_fi:
  call void @lml_free(ptr %raw_fi)
  store i32 0, ptr %nfi_p, align 4
  store i32 0, ptr %fcap_p, align 4
  store ptr null, ptr %fi_p, align 8
  ret i32 1

split_alloc:
  %has_t = icmp sgt i32 %ntris, 0
  br i1 %has_t, label %al_tfi, label %chk_al_qfi
al_tfi:
  %nt64 = sext i32 %ntris to i64
  %tb = shl i64 %nt64, 2
  %tfi_m = call ptr @lml_alloc_zero(i64 %tb)
  br label %chk_al_qfi
chk_al_qfi:
  %tfi = phi ptr [ null, %split_alloc ], [ %tfi_m, %al_tfi ]
  %has_q = icmp sgt i32 %nquads, 0
  br i1 %has_q, label %al_qfi, label %chk_al_oom
al_qfi:
  %nq64 = sext i32 %nquads to i64
  %qb = shl i64 %nq64, 2
  %qfi_m = call ptr @lml_alloc_zero(i64 %qb)
  br label %chk_al_oom
chk_al_oom:
  %qfi = phi ptr [ null, %chk_al_qfi ], [ %qfi_m, %al_qfi ]
  %tn = icmp eq ptr %tfi, null
  %qn = icmp eq ptr %qfi, null
  %t_oom = and i1 %has_t, %tn
  %q_oom = and i1 %has_q, %qn
  %any_oom = or i1 %t_oom, %q_oom
  br i1 %any_oom, label %split_oom, label %split_loop
split_oom:
  call void @lml_free(ptr %tfi)
  call void @lml_free(ptr %qfi)
  call void @lml_free(ptr %fk)
  call void @tq_mesh_free(ptr %out_mesh)
  ret i32 0

split_loop:
  %si = phi i32 [ 0, %chk_al_oom ], [ %si1, %split_next ]
  %ti = phi i32 [ 0, %chk_al_oom ], [ %ti_n, %split_next ]
  %qi = phi i32 [ 0, %chk_al_oom ], [ %qi_n, %split_next ]
  %sm = icmp slt i32 %si, %n_raw_fi
  br i1 %sm, label %split_body, label %split_done
split_body:
  %si64 = sext i32 %si to i64
  %fkp = getelementptr i8, ptr %fk, i64 %si64
  %fkv = load i8, ptr %fkp, align 1
  %is3 = icmp eq i8 %fkv, 3
  br i1 %is3, label %put_t, label %chk_put_q
put_t:
  %t_in = icmp slt i32 %ti, %ntris
  br i1 %t_in, label %do_put_t, label %split_next
do_put_t:
  %src_tp = getelementptr i32, ptr %raw_fi, i64 %si64
  %src_tv = load i32, ptr %src_tp, align 4
  %ti64 = sext i32 %ti to i64
  %dst_tp = getelementptr i32, ptr %tfi, i64 %ti64
  store i32 %src_tv, ptr %dst_tp, align 4
  %ti1 = add i32 %ti, 1
  br label %split_next
chk_put_q:
  %is4 = icmp eq i8 %fkv, 4
  br i1 %is4, label %put_q, label %split_next
put_q:
  %q_in = icmp slt i32 %qi, %nquads
  br i1 %q_in, label %do_put_q, label %split_next
do_put_q:
  %src_qp = getelementptr i32, ptr %raw_fi, i64 %si64
  %src_qv = load i32, ptr %src_qp, align 4
  %qi64 = sext i32 %qi to i64
  %dst_qp = getelementptr i32, ptr %qfi, i64 %qi64
  store i32 %src_qv, ptr %dst_qp, align 4
  %qi1 = add i32 %qi, 1
  br label %split_next
split_next:
  %ti_n = phi i32 [ %ti, %put_t ], [ %ti1, %do_put_t ], [ %ti, %chk_put_q ], [ %ti, %put_q ], [ %ti, %do_put_q ]
  %qi_n = phi i32 [ %qi, %put_t ], [ %qi, %do_put_t ], [ %qi, %chk_put_q ], [ %qi, %put_q ], [ %qi1, %do_put_q ]
  %si1 = add i32 %si, 1
  br label %split_loop

split_done:
  call void @lml_free(ptr %raw_fi)
  call void @lml_free(ptr %fk)
  store i32 %ti, ptr %nfi_p, align 4
  store i32 %ntris, ptr %fcap_p, align 4
  store ptr %tfi, ptr %fi_p, align 8
  store i32 %qi, ptr %nqfi_p, align 4
  store i32 %nquads, ptr %qcap_p, align 4
  store ptr %qfi, ptr %qfi_p, align 8
  ret i32 1

ret1:
  ret i32 1
ret0:
  ret i32 0
}

define dso_local i32 @tq_ply_write(ptr %path, ptr %m) nounwind {
entry:
  %null_m = icmp eq ptr %m, null
  br i1 %null_m, label %ret0, label %chk_qfi
chk_qfi:
  %ntfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 11
  %tfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 13
  %nqfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 14
  %qfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 16
  %nqfi = load i32, ptr %nqfi_p, align 4
  %qfi = load ptr, ptr %qfi_p, align 8
  %hq0 = icmp sgt i32 %nqfi, 0
  %hq1 = icmp ne ptr %qfi, null
  %has_qfi = and i1 %hq0, %hq1
  br i1 %has_qfi, label %merge_fi, label %direct_wr

direct_wr:
  %rd = call i32 @lml_ply_triquad_write_file(ptr %path, ptr %m)
  ret i32 %rd

merge_fi:
  %ntfi = load i32, ptr %ntfi_p, align 4
  %tfi = load ptr, ptr %tfi_p, align 8
  %ntfi64 = sext i32 %ntfi to i64
  %nqfi64 = sext i32 %nqfi to i64
  %tot64 = add i64 %ntfi64, %nqfi64
  %tot_bytes = shl i64 %tot64, 2
  %merged = call ptr @lml_alloc_zero(i64 %tot_bytes)
  %m_null = icmp eq ptr %merged, null
  br i1 %m_null, label %ret0, label %cp_t
cp_t:
  %ht0 = icmp sgt i32 %ntfi, 0
  %ht1 = icmp ne ptr %tfi, null
  %has_tfi = and i1 %ht0, %ht1
  br i1 %has_tfi, label %do_cp_t, label %cp_q
do_cp_t:
  %tbytes = shl i64 %ntfi64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %merged, ptr %tfi, i64 %tbytes, i1 false)
  br label %cp_q
cp_q:
  %qdst = getelementptr i32, ptr %merged, i64 %ntfi64
  %qbytes = shl i64 %nqfi64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %qdst, ptr %qfi, i64 %qbytes, i1 false)
  %tot32 = trunc i64 %tot64 to i32
  store i32 %tot32, ptr %ntfi_p, align 4
  store ptr %merged, ptr %tfi_p, align 8
  %rm = call i32 @lml_ply_triquad_write_file(ptr %path, ptr %m)
  store i32 %ntfi, ptr %ntfi_p, align 4
  store ptr %tfi, ptr %tfi_p, align 8
  call void @lml_free(ptr %merged)
  ret i32 %rm
ret0:
  ret i32 0
}

define dso_local i32 @tq_convert_to_only_triangles(ptr %m) nounwind {
entry:
  %r = call i32 @lml_ply_triquad_to_triangles(ptr %m)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %chk_qfi, label %ret0
chk_qfi:
  %nqfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 14
  %qcap_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 15
  %qfi_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 16
  %nqfi = load i32, ptr %nqfi_p, align 4
  %qfi = load ptr, ptr %qfi_p, align 8
  %hq0 = icmp sgt i32 %nqfi, 0
  %hq1 = icmp ne ptr %qfi, null
  %has_q = and i1 %hq0, %hq1
  br i1 %has_q, label %dup_loop, label %ret1
dup_loop:
  ; Both triangles split from a quad inherit the quad's face index (#556)
  %i = phi i32 [ 0, %chk_qfi ], [ %i1, %dup_next ]
  %more = icmp slt i32 %i, %nqfi
  br i1 %more, label %dup_body, label %clear_qfi
dup_body:
  %i64 = sext i32 %i to i64
  %qp = getelementptr i32, ptr %qfi, i64 %i64
  %qv = load i32, ptr %qp, align 4
  %p0 = call i32 @tq_push_tri_fi(ptr %m, i32 %qv)
  %p1 = call i32 @tq_push_tri_fi(ptr %m, i32 %qv)
  %p01 = and i32 %p0, %p1
  %p_bad = icmp eq i32 %p01, 0
  br i1 %p_bad, label %ret0, label %dup_next
dup_next:
  %i1 = add i32 %i, 1
  br label %dup_loop
clear_qfi:
  call void @lml_free(ptr %qfi)
  store i32 0, ptr %nqfi_p, align 4
  store i32 0, ptr %qcap_p, align 4
  store ptr null, ptr %qfi_p, align 8
  br label %ret1
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define dso_local i32 @tq_compute_normals(ptr %m) nounwind {
entry:
  %r = call i32 @lml_ply_compute_smooth_normals(ptr %m)
  ret i32 %r
}

; ============================================================================
; Dynamic Mesh Append Helpers (for Displace Edge-Bisection Refinement)
; ============================================================================

define internal i32 @tq_push_tri(ptr %m, i32 %v0, i32 %v1, i32 %v2) nounwind {
entry:
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 5
  %cp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 6
  %dp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 7
  %n = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %n64 = sext i32 %n to i64
  %cap64 = sext i32 %cap to i64
  %need64 = add i64 %n64, 3
  %too_big = icmp sgt i64 %need64, 2147483647
  br i1 %too_big, label %ret0, label %chk_grow
chk_grow:
  %grow = icmp sgt i64 %need64, %cap64
  br i1 %grow, label %do_grow, label %store_it
do_grow:
  %c2 = shl i64 %cap64, 1
  %nc0 = icmp sgt i64 %c2, %need64
  %nc1 = select i1 %nc0, i64 %c2, i64 %need64
  %minc = icmp slt i64 %nc1, 192
  %nc2 = select i1 %minc, i64 192, i64 %nc1
  %hi_c = icmp sgt i64 %nc2, 2147483647
  %ncap64 = select i1 %hi_c, i64 2147483647, i64 %nc2
  %cur = load ptr, ptr %dp, align 8
  %nbytes = shl i64 %ncap64, 2
  %newp = call ptr @lml_realloc(ptr %cur, i64 %nbytes)
  %is_null = icmp eq ptr %newp, null
  br i1 %is_null, label %ret0, label %upd_cap
upd_cap:
  %ncap = trunc i64 %ncap64 to i32
  store ptr %newp, ptr %dp, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %store_it
store_it:
  %arr = load ptr, ptr %dp, align 8
  %i1 = add i64 %n64, 1
  %i2 = add i64 %n64, 2
  %e0 = getelementptr i32, ptr %arr, i64 %n64
  %e1 = getelementptr i32, ptr %arr, i64 %i1
  %e2 = getelementptr i32, ptr %arr, i64 %i2
  store i32 %v0, ptr %e0, align 4
  store i32 %v1, ptr %e1, align 4
  store i32 %v2, ptr %e2, align 4
  %need32 = trunc i64 %need64 to i32
  store i32 %need32, ptr %np, align 4
  ret i32 1
ret0:
  ret i32 0
}

define internal i32 @tq_append_vert(ptr %m, float %px, float %py, float %pz, float %nx, float %ny, float %nz, float %u, float %v) nounwind {
entry:
  %nvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 0
  %vcp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 1
  %pp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 2
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %nv = load i32, ptr %nvp, align 4
  %vc = load i32, ptr %vcp, align 4
  %nv64 = sext i32 %nv to i64
  %vc64 = sext i32 %vc to i64
  %need64 = add i64 %nv64, 1
  %too_big = icmp sgt i64 %need64, 178956970
  br i1 %too_big, label %ret_fail, label %chk_grow
chk_grow:
  %grow = icmp sgt i64 %need64, %vc64
  br i1 %grow, label %do_grow, label %store_v
do_grow:
  %c2 = shl i64 %vc64, 1
  %nc0 = icmp sgt i64 %c2, %need64
  %nc1 = select i1 %nc0, i64 %c2, i64 %need64
  %minc = icmp slt i64 %nc1, 64
  %nc2 = select i1 %minc, i64 64, i64 %nc1
  %hi_c = icmp sgt i64 %nc2, 178956970
  %nc64 = select i1 %hi_c, i64 178956970, i64 %nc2
  %p_cur = load ptr, ptr %pp, align 8
  %p_bytes = mul i64 %nc64, 12
  %p_new = call ptr @lml_realloc(ptr %p_cur, i64 %p_bytes)
  %p_null = icmp eq ptr %p_new, null
  br i1 %p_null, label %ret_fail, label %st_p_new
st_p_new:
  store ptr %p_new, ptr %pp, align 8
  %n_cur = load ptr, ptr %np, align 8
  %has_n = icmp ne ptr %n_cur, null
  br i1 %has_n, label %grow_n, label %chk_uv
grow_n:
  %n_new = call ptr @lml_realloc(ptr %n_cur, i64 %p_bytes)
  %n_null = icmp eq ptr %n_new, null
  br i1 %n_null, label %ret_fail, label %st_n_new
st_n_new:
  store ptr %n_new, ptr %np, align 8
  br label %chk_uv
chk_uv:
  %uv_cur = load ptr, ptr %uvp, align 8
  %has_uv = icmp ne ptr %uv_cur, null
  br i1 %has_uv, label %grow_uv, label %set_cap
grow_uv:
  %uv_bytes = shl i64 %nc64, 3
  %uv_new = call ptr @lml_realloc(ptr %uv_cur, i64 %uv_bytes)
  %uv_null = icmp eq ptr %uv_new, null
  br i1 %uv_null, label %ret_fail, label %st_uv_new
st_uv_new:
  store ptr %uv_new, ptr %uvp, align 8
  br label %set_cap
set_cap:
  %ncap = trunc i64 %nc64 to i32
  store i32 %ncap, ptr %vcp, align 4
  br label %store_v
store_v:
  %p_arr = load ptr, ptr %pp, align 8
  %b3 = mul i64 %nv64, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %pe0 = getelementptr float, ptr %p_arr, i64 %b3
  %pe1 = getelementptr float, ptr %p_arr, i64 %b3_1
  %pe2 = getelementptr float, ptr %p_arr, i64 %b3_2
  store float %px, ptr %pe0, align 4
  store float %py, ptr %pe1, align 4
  store float %pz, ptr %pe2, align 4
  %n_arr = load ptr, ptr %np, align 8
  %hn = icmp ne ptr %n_arr, null
  br i1 %hn, label %st_n, label %st_uv_chk
st_n:
  %ne0 = getelementptr float, ptr %n_arr, i64 %b3
  %ne1 = getelementptr float, ptr %n_arr, i64 %b3_1
  %ne2 = getelementptr float, ptr %n_arr, i64 %b3_2
  store float %nx, ptr %ne0, align 4
  store float %ny, ptr %ne1, align 4
  store float %nz, ptr %ne2, align 4
  br label %st_uv_chk
st_uv_chk:
  %uv_arr = load ptr, ptr %uvp, align 8
  %huv = icmp ne ptr %uv_arr, null
  br i1 %huv, label %st_uv, label %fin
st_uv:
  %b2 = shl i64 %nv64, 1
  %b2_1 = add i64 %b2, 1
  %ue0 = getelementptr float, ptr %uv_arr, i64 %b2
  %ue1 = getelementptr float, ptr %uv_arr, i64 %b2_1
  store float %u, ptr %ue0, align 4
  store float %v, ptr %ue1, align 4
  br label %fin
fin:
  %need32 = trunc i64 %need64 to i32
  store i32 %need32, ptr %nvp, align 4
  ret i32 %nv
ret_fail:
  ret i32 -1
}

; ============================================================================
; Growing Edge-Split Hash Map (u64 edge_key -> i32 midpoint_vertex)
; ============================================================================

define internal i32 @emap_init(ptr %em, i64 %cap) nounwind {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %f2 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 2
  %f3 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 3
  store ptr null, ptr %f0, align 8
  store ptr null, ptr %f1, align 8
  store i64 0, ptr %f2, align 8
  store i64 0, ptr %f3, align 8
  %kb = shl i64 %cap, 3
  %vb = shl i64 %cap, 2
  %keys = call ptr @lml_alloc_zero(i64 %kb)
  %vals = call ptr @lml_alloc_zero(i64 %vb)
  %nk = icmp eq ptr %keys, null
  %nv = icmp eq ptr %vals, null
  %any_n = or i1 %nk, %nv
  br i1 %any_n, label %fail, label %fill
fail:
  call void @lml_free(ptr %keys)
  call void @lml_free(ptr %vals)
  ret i32 0
fill:
  %i = phi i64 [ 0, %entry ], [ %i1, %fill ]
  %vp = getelementptr i32, ptr %vals, i64 %i
  store i32 -1, ptr %vp, align 4
  %i1 = add i64 %i, 1
  %m = icmp ult i64 %i1, %cap
  br i1 %m, label %fill, label %st
st:
  store ptr %keys, ptr %f0, align 8
  store ptr %vals, ptr %f1, align 8
  store i64 %cap, ptr %f2, align 8
  store i64 0, ptr %f3, align 8
  ret i32 1
}

define internal void @emap_free(ptr %em) nounwind {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %k = load ptr, ptr %f0, align 8
  %v = load ptr, ptr %f1, align 8
  call void @lml_free(ptr %k)
  call void @lml_free(ptr %v)
  ret void
}

define internal i32 @emap_get(ptr %em, i64 %key) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %f2 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 2
  %keys = load ptr, ptr %f0, align 8
  %vals = load ptr, ptr %f1, align 8
  %cap = load i64, ptr %f2, align 8
  %mask = sub i64 %cap, 1
  %h = call i64 @lml_mix_bits(i64 %key)
  %s0 = and i64 %h, %mask
  br label %probe
probe:
  %s = phi i64 [ %s0, %entry ], [ %sn, %next ]
  %vp = getelementptr i32, ptr %vals, i64 %s
  %v = load i32, ptr %vp, align 4
  %emp = icmp eq i32 %v, -1
  br i1 %emp, label %miss, label %chk
chk:
  %kp = getelementptr i64, ptr %keys, i64 %s
  %k = load i64, ptr %kp, align 8
  %hit = icmp eq i64 %k, %key
  br i1 %hit, label %found, label %next
next:
  %s1 = add i64 %s, 1
  %sn = and i64 %s1, %mask
  br label %probe
found:
  ret i32 %v
miss:
  ret i32 -1
}

define internal void @emap_insert_raw(ptr %keys, ptr %vals, i64 %mask, i64 %key, i32 %val) nounwind {
entry:
  %h = call i64 @lml_mix_bits(i64 %key)
  %s0 = and i64 %h, %mask
  br label %probe
probe:
  %s = phi i64 [ %s0, %entry ], [ %sn, %next ]
  %vp = getelementptr i32, ptr %vals, i64 %s
  %v = load i32, ptr %vp, align 4
  %emp = icmp eq i32 %v, -1
  br i1 %emp, label %put, label %next
next:
  %s1 = add i64 %s, 1
  %sn = and i64 %s1, %mask
  br label %probe
put:
  %kp = getelementptr i64, ptr %keys, i64 %s
  store i64 %key, ptr %kp, align 8
  store i32 %val, ptr %vp, align 4
  ret void
}

define internal i32 @emap_put(ptr %em, i64 %key, i32 %val) nounwind {
entry:
  %f0 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 0
  %f1 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 1
  %f2 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 2
  %f3 = getelementptr %struct.EdgeMap, ptr %em, i64 0, i32 3
  %cap = load i64, ptr %f2, align 8
  %cnt = load i64, ptr %f3, align 8
  %cnt2 = shl i64 %cnt, 1
  %need_grow = icmp uge i64 %cnt2, %cap
  br i1 %need_grow, label %rehash, label %ins
rehash:
  %cap_hi = icmp uge i64 %cap, 536870912
  br i1 %cap_hi, label %fail, label %rehash_go
rehash_go:
  %okeys = load ptr, ptr %f0, align 8
  %ovals = load ptr, ptr %f1, align 8
  %ncap = shl i64 %cap, 1
  %nmask = sub i64 %ncap, 1
  %nkb = shl i64 %ncap, 3
  %nvb = shl i64 %ncap, 2
  %nkeys = call ptr @lml_alloc_zero(i64 %nkb)
  %nvals = call ptr @lml_alloc_zero(i64 %nvb)
  %nk_n = icmp eq ptr %nkeys, null
  %nv_n = icmp eq ptr %nvals, null
  %r_oom = or i1 %nk_n, %nv_n
  br i1 %r_oom, label %rehash_fail, label %rfill
rehash_fail:
  call void @lml_free(ptr %nkeys)
  call void @lml_free(ptr %nvals)
  ret i32 0
rfill:
  %ri = phi i64 [ 0, %rehash_go ], [ %ri1, %rfill ]
  %rvp = getelementptr i32, ptr %nvals, i64 %ri
  store i32 -1, ptr %rvp, align 4
  %ri1 = add i64 %ri, 1
  %rm = icmp ult i64 %ri1, %ncap
  br i1 %rm, label %rfill, label %rmove
rmove:
  %mi = phi i64 [ 0, %rfill ], [ %mi1, %rmove_next ]
  %mm = icmp ult i64 %mi, %cap
  br i1 %mm, label %rmove_body, label %rdone
rmove_body:
  %ovp = getelementptr i32, ptr %ovals, i64 %mi
  %ov = load i32, ptr %ovp, align 4
  %has_v = icmp ne i32 %ov, -1
  br i1 %has_v, label %rins, label %rmove_next
rins:
  %okp = getelementptr i64, ptr %okeys, i64 %mi
  %ok = load i64, ptr %okp, align 8
  call void @emap_insert_raw(ptr %nkeys, ptr %nvals, i64 %nmask, i64 %ok, i32 %ov)
  br label %rmove_next
rmove_next:
  %mi1 = add i64 %mi, 1
  br label %rmove
rdone:
  call void @lml_free(ptr %okeys)
  call void @lml_free(ptr %ovals)
  store ptr %nkeys, ptr %f0, align 8
  store ptr %nvals, ptr %f1, align 8
  store i64 %ncap, ptr %f2, align 8
  br label %ins
ins:
  %keys = load ptr, ptr %f0, align 8
  %vals = load ptr, ptr %f1, align 8
  %cur_cap = load i64, ptr %f2, align 8
  %mask = sub i64 %cur_cap, 1
  call void @emap_insert_raw(ptr %keys, ptr %vals, i64 %mask, i64 %key, i32 %val)
  %cnt1 = add i64 %cnt, 1
  store i64 %cnt1, ptr %f3, align 8
  ret i32 1
fail:
  ret i32 0
}

; ============================================================================
; Recursive Edge-Bisection Refinement + Parallel Displacement
; ============================================================================

define internal float @vert_dist(ptr %p_arr, i32 %a, i32 %b) nounwind memory(read) alwaysinline {
entry:
  %a64 = sext i32 %a to i64
  %b64 = sext i32 %b to i64
  %oa = mul i64 %a64, 3
  %ob = mul i64 %b64, 3
  %oa1 = add i64 %oa, 1
  %oa2 = add i64 %oa, 2
  %ob1 = add i64 %ob, 1
  %ob2 = add i64 %ob, 2
  %paxp = getelementptr float, ptr %p_arr, i64 %oa
  %payp = getelementptr float, ptr %p_arr, i64 %oa1
  %pazp = getelementptr float, ptr %p_arr, i64 %oa2
  %pbxp = getelementptr float, ptr %p_arr, i64 %ob
  %pbyp = getelementptr float, ptr %p_arr, i64 %ob1
  %pbzp = getelementptr float, ptr %p_arr, i64 %ob2
  %ax = load float, ptr %paxp, align 4
  %ay = load float, ptr %payp, align 4
  %az = load float, ptr %pazp, align 4
  %bx = load float, ptr %pbxp, align 4
  %by = load float, ptr %pbyp, align 4
  %bz = load float, ptr %pbzp, align 4
  %dx = fsub float %ax, %bx
  %dy = fsub float %ay, %by
  %dz = fsub float %az, %bz
  %x2 = fmul float %dx, %dx
  %y2 = fmul float %dy, %dy
  %z2 = fmul float %dz, %dz
  %s0 = fadd float %x2, %y2
  %s = fadd float %s0, %z2
  %d = call float @llvm.sqrt.f32(float %s)
  ret float %d
}

define internal void @tq_refine(ptr %m, ptr %em, float %max_dist, i32 %v0, i32 %v1, i32 %v2, i32 %depth, ptr %err_p) nounwind {
entry:
  %ef = load i32, ptr %err_p, align 4
  %has_err = icmp ne i32 %ef, 0
  br i1 %has_err, label %ret_abort, label %check_edges
ret_abort:
  ret void

check_edges:
  %pp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 2
  %p_arr = load ptr, ptr %pp, align 8
  %d01 = call float @vert_dist(ptr %p_arr, i32 %v0, i32 %v1)
  %d12 = call float @vert_dist(ptr %p_arr, i32 %v1, i32 %v2)
  %d20 = call float @vert_dist(ptr %p_arr, i32 %v2, i32 %v0)

  ; Stop if depth >= 32, max_dist <= 0 / NaN / Inf, any edge non-finite, or all edges < max_dist
  %at_cap = icmp sge i32 %depth, 32
  %nf0 = fcmp uge float %d01, 0x7FF0000000000000
  %nf1 = fcmp uge float %d12, 0x7FF0000000000000
  %nf2 = fcmp uge float %d20, 0x7FF0000000000000
  %nf01 = or i1 %nf0, %nf1
  %any_nf = or i1 %nf01, %nf2
  %c0 = fcmp ult float %d01, %max_dist
  %c1 = fcmp ult float %d12, %max_dist
  %c2 = fcmp ult float %d20, %max_dist
  %c01 = and i1 %c0, %c1
  %all_ok = and i1 %c01, %c2
  %bad_md0 = fcmp ule float %max_dist, 0.0
  %bad_md1 = fcmp uge float %max_dist, 0x7FF0000000000000
  %bad_md = or i1 %bad_md0, %bad_md1
  %stop0 = or i1 %all_ok, %bad_md
  %stop1 = or i1 %stop0, %at_cap
  %stop = or i1 %stop1, %any_nf
  br i1 %stop, label %emit, label %pick_longest
emit:
  %pok = call i32 @tq_push_tri(ptr %m, i32 %v0, i32 %v1, i32 %v2)
  %pbad = icmp eq i32 %pok, 0
  br i1 %pbad, label %set_err, label %ret_ok
set_err:
  store i32 1, ptr %err_p, align 4
  ret void
ret_ok:
  ret void

pick_longest:
  %g01_12 = fcmp ogt float %d01, %d12
  br i1 %g01_12, label %cmp01_20, label %cmp12_20
cmp01_20:
  %g01_20 = fcmp ogt float %d01, %d20
  %a0 = select i1 %g01_20, i32 %v0, i32 %v2
  %b0 = select i1 %g01_20, i32 %v1, i32 %v0
  %c0_v = select i1 %g01_20, i32 %v2, i32 %v1
  %dmax0 = select i1 %g01_20, float %d01, float %d20
  br label %got_order
cmp12_20:
  %g12_20 = fcmp ogt float %d12, %d20
  %a1 = select i1 %g12_20, i32 %v1, i32 %v2
  %b1 = select i1 %g12_20, i32 %v2, i32 %v0
  %c1_v = select i1 %g12_20, i32 %v0, i32 %v1
  %dmax1 = select i1 %g12_20, float %d12, float %d20
  br label %got_order

got_order:
  %va = phi i32 [ %a0, %cmp01_20 ], [ %a1, %cmp12_20 ]
  %vb = phi i32 [ %b0, %cmp01_20 ], [ %b1, %cmp12_20 ]
  %vc = phi i32 [ %c0_v, %cmp01_20 ], [ %c1_v, %cmp12_20 ]
  %dmax = phi float [ %dmax0, %cmp01_20 ], [ %dmax1, %cmp12_20 ]
  %swap = icmp sgt i32 %va, %vb
  %elo = select i1 %swap, i32 %vb, i32 %va
  %ehi = select i1 %swap, i32 %va, i32 %vb
  %elo64 = zext i32 %elo to i64
  %ehi64 = zext i32 %ehi to i64
  %ek0 = shl i64 %elo64, 32
  %ekey = or i64 %ek0, %ehi64
  %found = call i32 @emap_get(ptr %em, i64 %ekey)
  %has_mid = icmp ne i32 %found, -1
  br i1 %has_mid, label %chk_shorten, label %make_mid

make_mid:
  ; Compute midpoint p, n, uv
  %p_arr2 = load ptr, ptr %pp, align 8
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %n_arr = load ptr, ptr %np, align 8
  %uv_arr = load ptr, ptr %uvp, align 8
  %va64 = sext i32 %va to i64
  %vb64 = sext i32 %vb to i64
  %oa = mul i64 %va64, 3
  %ob = mul i64 %vb64, 3
  %oa1 = add i64 %oa, 1
  %oa2 = add i64 %oa, 2
  %ob1 = add i64 %ob, 1
  %ob2 = add i64 %ob, 2

  %paxp = getelementptr float, ptr %p_arr2, i64 %oa
  %payp = getelementptr float, ptr %p_arr2, i64 %oa1
  %pazp = getelementptr float, ptr %p_arr2, i64 %oa2
  %pbxp = getelementptr float, ptr %p_arr2, i64 %ob
  %pbyp = getelementptr float, ptr %p_arr2, i64 %ob1
  %pbzp = getelementptr float, ptr %p_arr2, i64 %ob2
  %pax = load float, ptr %paxp, align 4
  %pay = load float, ptr %payp, align 4
  %paz = load float, ptr %pazp, align 4
  %pbx = load float, ptr %pbxp, align 4
  %pby = load float, ptr %pbyp, align 4
  %pbz = load float, ptr %pbzp, align 4
  %spx = fadd float %pax, %pbx
  %spy = fadd float %pay, %pby
  %spz = fadd float %paz, %pbz
  %mpx = fmul float %spx, 0.5
  %mpy = fmul float %spy, 0.5
  %mpz = fmul float %spz, 0.5

  ; Midpoint normal (normalized if nonzero)
  %naxp = getelementptr float, ptr %n_arr, i64 %oa
  %nayp = getelementptr float, ptr %n_arr, i64 %oa1
  %nazp = getelementptr float, ptr %n_arr, i64 %oa2
  %nbxp = getelementptr float, ptr %n_arr, i64 %ob
  %nbyp = getelementptr float, ptr %n_arr, i64 %ob1
  %nbzp = getelementptr float, ptr %n_arr, i64 %ob2
  %nax = load float, ptr %naxp, align 4
  %nay = load float, ptr %nayp, align 4
  %naz = load float, ptr %nazp, align 4
  %nbx = load float, ptr %nbxp, align 4
  %nby = load float, ptr %nbyp, align 4
  %nbz = load float, ptr %nbzp, align 4
  %snx = fadd float %nax, %nbx
  %sny = fadd float %nay, %nby
  %snz = fadd float %naz, %nbz
  %nx2 = fmul float %snx, %snx
  %ny2 = fmul float %sny, %sny
  %nz2 = fmul float %snz, %snz
  %ns0 = fadd float %nx2, %ny2
  %nlsq = fadd float %ns0, %nz2
  %npos = fcmp ogt float %nlsq, 0.0
  %nlen = call float @llvm.sqrt.f32(float %nlsq)
  %qnx = fdiv float %snx, %nlen
  %qny = fdiv float %sny, %nlen
  %qnz = fdiv float %snz, %nlen
  %mnx = select i1 %npos, float %qnx, float %snx
  %mny = select i1 %npos, float %qny, float %sny
  %mnz = select i1 %npos, float %qnz, float %snz

  ; Midpoint UV
  %ua = shl i64 %va64, 1
  %ub = shl i64 %vb64, 1
  %ua1 = add i64 %ua, 1
  %ub1 = add i64 %ub, 1
  %uaxp = getelementptr float, ptr %uv_arr, i64 %ua
  %uayp = getelementptr float, ptr %uv_arr, i64 %ua1
  %ubxp = getelementptr float, ptr %uv_arr, i64 %ub
  %ubyp = getelementptr float, ptr %uv_arr, i64 %ub1
  %uax = load float, ptr %uaxp, align 4
  %uay = load float, ptr %uayp, align 4
  %ubx = load float, ptr %ubxp, align 4
  %uby = load float, ptr %ubyp, align 4
  %sux = fadd float %uax, %ubx
  %suy = fadd float %uay, %uby
  %mux = fmul float %sux, 0.5
  %muy = fmul float %suy, 0.5

  %new_mid = call i32 @tq_append_vert(ptr %m, float %mpx, float %mpy, float %mpz, float %mnx, float %mny, float %mnz, float %mux, float %muy)
  %mid_bad = icmp slt i32 %new_mid, 0
  br i1 %mid_bad, label %set_err, label %put_mid
put_mid:
  %em_ok = call i32 @emap_put(ptr %em, i64 %ekey, i32 %new_mid)
  %em_bad = icmp eq i32 %em_ok, 0
  br i1 %em_bad, label %set_err, label %chk_shorten

chk_shorten:
  %vmid = phi i32 [ %found, %got_order ], [ %new_mid, %put_mid ]
  ; Stop splitting if midpoint does not strictly shorten the split edge
  %p_arr3 = load ptr, ptr %pp, align 8
  %da_m = call float @vert_dist(ptr %p_arr3, i32 %va, i32 %vmid)
  %db_m = call float @vert_dist(ptr %p_arr3, i32 %vmid, i32 %vb)
  %sh_a = fcmp olt float %da_m, %dmax
  %sh_b = fcmp olt float %db_m, %dmax
  %shortened = and i1 %sh_a, %sh_b
  br i1 %shortened, label %recurse, label %emit

recurse:
  %depth1 = add i32 %depth, 1
  call void @tq_refine(ptr %m, ptr %em, float %max_dist, i32 %va, i32 %vmid, i32 %vc, i32 %depth1, ptr %err_p)
  call void @tq_refine(ptr %m, ptr %em, float %max_dist, i32 %vmid, i32 %vb, i32 %vc, i32 %depth1, ptr %err_p)
  ret void
}

define internal void @displace_worker(i64 %start, i64 %end, i32 %tid, ptr %vctx) nounwind {
entry:
  %f0 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 0
  %f1 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 1
  %f2 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 2
  %f3 = getelementptr %struct.DispCtx, ptr %vctx, i64 0, i32 3
  %m = load ptr, ptr %f0, align 8
  %img = load ptr, ptr %f1, align 8
  %scale = load float, ptr %f2, align 4
  %uv_scale = load float, ptr %f3, align 4

  %pp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 2
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %p_arr = load ptr, ptr %pp, align 8
  %n_arr = load ptr, ptr %np, align 8
  %uv_arr = load ptr, ptr %uvp, align 8

  %chp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %nch = load i32, ptr %chp, align 4
  %nch_f = sitofp i32 %nch to float
  br label %loop

loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %more = icmp slt i64 %i, %end
  br i1 %more, label %body, label %done
body:
  %b2 = shl i64 %i, 1
  %b2_1 = add i64 %b2, 1
  %up = getelementptr float, ptr %uv_arr, i64 %b2
  %vp = getelementptr float, ptr %uv_arr, i64 %b2_1
  %u0 = load float, ptr %up, align 4
  %v0 = load float, ptr %vp, align 4
  %su = fmul float %uv_scale, %u0
  %sv0 = fmul float %uv_scale, %v0
  %sv = fsub float 1.0, %sv0
  ; Average across all image channels with WrapMode::Repeat (2)
  br label %ch_loop
ch_loop:
  %c = phi i32 [ 0, %body ], [ %c1, %ch_loop ]
  %acc = phi float [ 0.0, %body ], [ %acc1, %ch_loop ]
  %cv = call float @pbrt_image_bilerp(ptr %img, float %su, float %sv, i32 %c, i32 2)
  %acc1 = fadd float %acc, %cv
  %c1 = add i32 %c, 1
  %cm = icmp slt i32 %c1, %nch
  br i1 %cm, label %ch_loop, label %apply
apply:
  %d = fdiv float %acc1, %nch_f
  %ds = fmul float %d, %scale
  %b3 = mul i64 %i, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %pxp = getelementptr float, ptr %p_arr, i64 %b3
  %pyp = getelementptr float, ptr %p_arr, i64 %b3_1
  %pzp = getelementptr float, ptr %p_arr, i64 %b3_2
  %nxp = getelementptr float, ptr %n_arr, i64 %b3
  %nyp = getelementptr float, ptr %n_arr, i64 %b3_1
  %nzp = getelementptr float, ptr %n_arr, i64 %b3_2
  %px = load float, ptr %pxp, align 4
  %py = load float, ptr %pyp, align 4
  %pz = load float, ptr %pzp, align 4
  %nx = load float, ptr %nxp, align 4
  %ny = load float, ptr %nyp, align 4
  %nz = load float, ptr %nzp, align 4
  %dx = fmul float %ds, %nx
  %dy = fmul float %ds, %ny
  %dz = fmul float %ds, %nz
  %rx = fadd float %px, %dx
  %ry = fadd float %py, %dy
  %rz = fadd float %pz, %dz
  store float %rx, ptr %pxp, align 4
  store float %ry, ptr %pyp, align 4
  store float %rz, ptr %pzp, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
done:
  ret void
}

define dso_local i32 @tq_displace(ptr %m, ptr %img, float %scale, float %uv_scale, float %edge_len) nounwind {
entry:
  %em = alloca %struct.EdgeMap, align 8
  %ctx = alloca %struct.DispCtx, align 8
  %ref_err = alloca i32, align 4
  %uvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 4
  %uv = load ptr, ptr %uvp, align 8
  %no_uv = icmp eq ptr %uv, null
  br i1 %no_uv, label %fail_uv, label %prep
fail_uv:
  call void @pbrt_err(ptr @s_err_nouv)
  ret i32 0

prep:
  %conv_ok = call i32 @tq_convert_to_only_triangles(ptr %m)
  %conv_bad = icmp eq i32 %conv_ok, 0
  br i1 %conv_bad, label %ret_fail, label %chk_n
chk_n:
  %np = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 3
  %n_cur = load ptr, ptr %np, align 8
  %no_n = icmp eq ptr %n_cur, null
  br i1 %no_n, label %comp_n, label %save_tris
comp_n:
  %cn_ok = call i32 @tq_compute_normals(ptr %m)
  %cn_bad = icmp eq i32 %cn_ok, 0
  br i1 %cn_bad, label %ret_fail, label %save_tris

save_tris:
  %ntip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 5
  %tip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 7
  %old_nti = load i32, ptr %ntip, align 4
  %old_ti_src = load ptr, ptr %tip, align 8
  %old_bytes0 = sext i32 %old_nti to i64
  %old_bytes = shl i64 %old_bytes0, 2
  %oz = icmp sle i64 %old_bytes, 0
  %alloc_b = select i1 %oz, i64 4, i64 %old_bytes
  %old_ti = call ptr @lml_alloc_zero(i64 %alloc_b)
  %oti_null = icmp eq ptr %old_ti, null
  br i1 %oti_null, label %ret_fail, label %chk_copy
chk_copy:
  br i1 %oz, label %do_ref_prep, label %do_copy
do_copy:
  call void @llvm.memcpy.p0.p0.i64(ptr %old_ti, ptr %old_ti_src, i64 %old_bytes, i1 false)
  br label %do_ref_prep
do_ref_prep:
  store i32 0, ptr %ntip, align 4
  %em_ok = call i32 @emap_init(ptr %em, i64 256)
  %em_bad = icmp eq i32 %em_ok, 0
  br i1 %em_bad, label %fail_em, label %ref_start
fail_em:
  call void @lml_free(ptr %old_ti)
  ret i32 0
ref_start:
  store i32 0, ptr %ref_err, align 4
  %ntris = sdiv i32 %old_nti, 3
  %nfip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 11
  %ficap_p = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 12
  %fip = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 13
  %old_nfi = load i32, ptr %nfip, align 4
  %old_fi = load ptr, ptr %fip, align 8
  store i32 0, ptr %nfip, align 4
  store i32 0, ptr %ficap_p, align 4
  store ptr null, ptr %fip, align 8
  br label %ref_loop

ref_loop:
  %ri = phi i32 [ 0, %ref_start ], [ %ri1, %ref_next ]
  %rm = icmp slt i32 %ri, %ntris
  br i1 %rm, label %ref_step, label %ref_done
ref_step:
  %ri64 = sext i32 %ri to i64
  %b3 = mul i64 %ri64, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %p0 = getelementptr i32, ptr %old_ti, i64 %b3
  %p1 = getelementptr i32, ptr %old_ti, i64 %b3_1
  %p2 = getelementptr i32, ptr %old_ti, i64 %b3_2
  %v0 = load i32, ptr %p0, align 4
  %v1 = load i32, ptr %p1, align 4
  %v2 = load i32, ptr %p2, align 4
  call void @tq_refine(ptr %m, ptr %em, float %edge_len, i32 %v0, i32 %v1, i32 %v2, i32 0, ptr %ref_err)
  ; All triangles generated from this one inherit its face index (#556)
  %ofi_nn = icmp ne ptr %old_fi, null
  %ofi_in = icmp slt i32 %ri, %old_nfi
  %has_ofi = and i1 %ofi_nn, %ofi_in
  br i1 %has_ofi, label %inh_fi_init, label %ref_next
inh_fi_init:
  %ofi_p = getelementptr i32, ptr %old_fi, i64 %ri64
  %orig_fi = load i32, ptr %ofi_p, align 4
  %cur_nti = load i32, ptr %ntip, align 4
  %cur_ntris = sdiv i32 %cur_nti, 3
  br label %inh_fi_loop
inh_fi_loop:
  %cur_nfi = load i32, ptr %nfip, align 4
  %need_fi = icmp slt i32 %cur_nfi, %cur_ntris
  br i1 %need_fi, label %inh_fi_push, label %ref_next
inh_fi_push:
  %fi_ok = call i32 @tq_push_tri_fi(ptr %m, i32 %orig_fi)
  %fi_bad = icmp eq i32 %fi_ok, 0
  br i1 %fi_bad, label %inh_fi_err, label %inh_fi_loop
inh_fi_err:
  store i32 1, ptr %ref_err, align 4
  br label %ref_next
ref_next:
  %ri1 = add i32 %ri, 1
  br label %ref_loop

ref_done:
  call void @lml_free(ptr %old_fi)
  call void @lml_free(ptr %old_ti)
  call void @emap_free(ptr %em)
  %rerr = load i32, ptr %ref_err, align 4
  %rerr_bad = icmp ne i32 %rerr, 0
  br i1 %rerr_bad, label %ret_fail, label %do_disp

do_disp:
  ; Parallel vertex displacement
  %c0 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.DispCtx, ptr %ctx, i64 0, i32 3
  store ptr %m, ptr %c0, align 8
  store ptr %img, ptr %c1, align 8
  store float %scale, ptr %c2, align 4
  store float %uv_scale, ptr %c3, align 4
  %nvp = getelementptr %struct.TriQuadMesh, ptr %m, i64 0, i32 0
  %nv = load i32, ptr %nvp, align 4
  %nv64 = sext i32 %nv to i64
  call void @lml_parallel_for(i64 0, i64 %nv64, i64 64, ptr @displace_worker, ptr %ctx)

  ; Recompute smooth normals
  %cn2_ok = call i32 @tq_compute_normals(ptr %m)
  %cn2_bad = icmp eq i32 %cn2_ok, 0
  br i1 %cn2_bad, label %ret_fail, label %finish_disp
finish_disp:
  ret i32 1
ret_fail:
  ret i32 0
}
