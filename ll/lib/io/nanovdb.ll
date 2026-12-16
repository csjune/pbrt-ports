; lib/io/nanovdb.ll -- Zero-CRT pure LLVM IR NanoVDB 32.x (.nvdb) grid reader,
; metadata/bounds/transform accessors, cached ReadAccessor, and trilinear sampler.
; Supports uncompressed (codec 0) and ZIP-compressed (codec 1) multi-segment files.

%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }

; Internal root-tile open-addressing hash slot (16 bytes)
%struct.NanoRootSlot = type { i64, i32, i32 }

; Loaded NanoVDB Grid handle (112 bytes, align 8)
%struct.PbrtNanoVDBGrid = type {
  ptr, i64,         ; 0: data (owned raw grid buffer), 1: data_size
  i64,              ; 2: root_offset
  i32, i32,         ; 3: grid_type (1=Float), 4: grid_class (2=FogVolume)
  i32, float,       ; 5: root_table_size, 6: background
  [9 x float],      ; 7: inv_mat_f (row-major 3x3 world->index)
  [3 x float],      ; 8: vec_f (world->index translation)
  i64,              ; 9: active_voxel_count
  ptr, i32, i32     ; 10: root_hash (%struct.NanoRootSlot*), 11: hash_mask, 12: pad
}

; Thread-safe stack-allocatable ReadAccessor node cache (72 bytes, align 8)
%struct.PbrtNanoVDBAccessor = type {
  ptr,              ; 0: grid
  i32, i32, i32,    ; 1,2,3: leaf_key_x/y/z
  i32, i32, i32,    ; 4,5,6: lower_key_x/y/z
  i32, i32, i32,    ; 7,8,9: upper_key_x/y/z
  i32,              ; 10: pad
  i64, i64, i64     ; 11: leaf_vals_ptr (direct LeafData::mValues ptr), 12: lower_off, 13: upper_off
}

; Internal probe result: ptr != null => LeafData::mValues[0]; ptr == null => constant tile/bg value
%struct.NanoLeafVals = type { ptr, float }

declare ptr @pbrt_alloc_dense(i64)
declare void @lml_free(ptr)
declare i32 @lml_str_len(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)
declare float @llvm.fmuladd.f32(float, float, float)
declare <2 x float> @llvm.fmuladd.v2f32(<2 x float>, <2 x float>, <2 x float>)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.floor.f32(float)
declare <4 x float> @llvm.floor.v4f32(<4 x float>)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare <2 x float> @llvm.maxnum.v2f32(<2 x float>, <2 x float>)
declare <4 x float> @llvm.maxnum.v4f32(<4 x float>, <4 x float>)
declare <8 x float> @llvm.maxnum.v8f32(<8 x float>, <8 x float>)
declare i1 @llvm.expect.i1(i1, i1)

declare ptr @pbrt_read_entire_file(ptr, ptr)
declare i32 @lml_zlib_decompress(ptr, i64, ptr, i64, ptr)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)

; ============================================================================
; NanoVDB stringHash() & Internal Helpers
; ============================================================================

define dso_local i64 @pbrt_nanovdb_string_hash(ptr readonly captures(none) %str) nounwind memory(argmem: read) {
entry:
  %is_null = icmp eq ptr %str, null
  br i1 %is_null, label %ret0, label %loop
ret0:
  ret i64 0
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %step ]
  %h = phi i64 [ 0, %entry ], [ %h2, %step ]
  %p = getelementptr i8, ptr %str, i64 %i
  %c8 = load i8, ptr %p, align 1
  %done = icmp eq i8 %c8, 0
  br i1 %done, label %fin, label %step
step:
  %ovf = lshr i64 %h, 56
  %h0 = mul i64 %h, 67
  %c64 = zext i8 %c8 to i64
  %h1 = add i64 %h0, %c64
  %h2 = add i64 %h1, %ovf
  %i1 = add i64 %i, 1
  br label %loop
fin:
  ret i64 %h
}

define internal i32 @nvdb_name_eq(ptr %raw_name, i64 %raw_len, ptr %want, i64 %want_len) nounwind memory(read) {
entry:
  ; Find actual length of raw_name up to first NUL byte or raw_len
  br label %len_loop
len_loop:
  %k = phi i64 [ 0, %entry ], [ %k1, %len_step ]
  %k_end = icmp sge i64 %k, %raw_len
  br i1 %k_end, label %cmp_len, label %len_chk
len_chk:
  %rp = getelementptr i8, ptr %raw_name, i64 %k
  %rb = load i8, ptr %rp, align 1
  %is_nul = icmp eq i8 %rb, 0
  br i1 %is_nul, label %cmp_len, label %len_step
len_step:
  %k1 = add i64 %k, 1
  br label %len_loop
cmp_len:
  %eq_len = icmp eq i64 %k, %want_len
  br i1 %eq_len, label %chk_empty, label %ret0
chk_empty:
  %is_z = icmp eq i64 %k, 0
  br i1 %is_z, label %ret1, label %cmp_loop
cmp_loop:
  %i = phi i64 [ 0, %chk_empty ], [ %i1, %cmp_next ]
  %ap = getelementptr i8, ptr %raw_name, i64 %i
  %bp = getelementptr i8, ptr %want, i64 %i
  %ab = load i8, ptr %ap, align 1
  %bb = load i8, ptr %bp, align 1
  %eq = icmp eq i8 %ab, %bb
  br i1 %eq, label %cmp_next, label %ret0
cmp_next:
  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, %k
  br i1 %more, label %cmp_loop, label %ret1
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define internal i64 @nvdb_hash_key(i64 %key) nounwind memory(none) {
entry:
  %s0 = lshr i64 %key, 33
  %x0 = xor i64 %key, %s0
  %m0 = mul i64 %x0, -49064778989728563 ; 0xff51afd7ed558ccd
  %s1 = lshr i64 %m0, 33
  %x1 = xor i64 %m0, %s1
  ret i64 %x1
}

; Initialize PbrtNanoVDBGrid fields and root-tile hash map from owned grid buffer.
define internal i32 @nvdb_init_from_buffer(ptr %data, i64 %data_size, ptr %out_grid) nounwind {
entry:
  ; Minimum size: GridData(672) + TreeData(64) = 736
  %ge_min = icmp sge i64 %data_size, 736
  br i1 %ge_min, label %rd_hdr, label %fail

rd_hdr:
  %gmagic = load i64, ptr %data, align 1
  %gm_ok = icmp eq i64 %gmagic, 3477417000310825294 ; "NanoVDB0"
  br i1 %gm_ok, label %rd_hdr_fields, label %fail

rd_hdr_fields:
  %p_gc = getelementptr i8, ptr %data, i64 632
  %p_gt = getelementptr i8, ptr %data, i64 636
  %p_rrel = getelementptr i8, ptr %data, i64 696 ; TreeOffset(672) + 24
  %p_avc = getelementptr i8, ptr %data, i64 728  ; TreeOffset(672) + 56
  %gclass = load i32, ptr %p_gc, align 1
  %gtype = load i32, ptr %p_gt, align 1
  %rrel = load i64, ptr %p_rrel, align 1
  %avc = load i64, ptr %p_avc, align 1

  %ro_rem0 = sub i64 %data_size, 672
  %ro_ok_r = icmp ule i64 %rrel, %ro_rem0
  %ro_ge64 = icmp uge i64 %rrel, 64
  %root_off = add i64 672, %rrel
  %ro_rem = sub i64 %data_size, %root_off
  %ro_ok_bbox = icmp sge i64 %ro_rem, 24
  %ro_ok_a = and i1 %ro_ok_r, %ro_ge64
  %ro_ok = and i1 %ro_ok_a, %ro_ok_bbox
  br i1 %ro_ok, label %chk_gtype, label %fail

chk_gtype:
  %is_f32 = icmp eq i32 %gtype, 1
  br i1 %is_f32, label %rd_root_chk, label %non_float_grid

non_float_grid:
  br label %store_grid

rd_root_chk:
  %ro_ok_f = icmp sge i64 %ro_rem, 64
  br i1 %ro_ok_f, label %rd_root, label %fail

rd_root:
  %ro_end = add i64 %root_off, 64
  %ts_off = add i64 %root_off, 24
  %bg_off = add i64 %root_off, 28
  %p_ts = getelementptr i8, ptr %data, i64 %ts_off
  %p_bg = getelementptr i8, ptr %data, i64 %bg_off
  %ts32 = load i32, ptr %p_ts, align 1
  %bg = load float, ptr %p_bg, align 1
  %ts64 = zext i32 %ts32 to i64
  %rem_tiles = sub i64 %data_size, %ro_end
  %max_tiles = lshr i64 %rem_tiles, 5
  %t_ok0 = icmp ule i64 %ts64, %max_tiles
  %t_ok1 = icmp ule i64 %ts64, 536870911 ; keep hash cap <= 2^30 (fits i32 mask)
  %t_ok = and i1 %t_ok0, %t_ok1
  br i1 %t_ok, label %build_hash, label %fail

build_hash:
  ; Choose hash capacity = power of 2 >= max(ts * 2, 16)
  %need0 = shl i64 %ts64, 1
  %lt16 = icmp ult i64 %need0, 16
  %need = select i1 %lt16, i64 16, i64 %need0
  br label %p2_loop

p2_loop:
  %cap = phi i64 [ 16, %build_hash ], [ %cap1, %p2_loop ]
  %small = icmp ult i64 %cap, %need
  %cap1 = shl i64 %cap, 1
  br i1 %small, label %p2_loop, label %alloc_hash

alloc_hash:
  %hbytes = shl i64 %cap, 4 ; sizeof(NanoRootSlot) == 16
  %htbl = call ptr @pbrt_alloc_dense(i64 %hbytes)
  %h_null = icmp eq ptr %htbl, null
  br i1 %h_null, label %fail, label %fill_hash_chk

fill_hash_chk:
  %mask64 = sub i64 %cap, 1
  %mask32 = trunc i64 %mask64 to i32
  %has_tiles = icmp ugt i64 %ts64, 0
  br i1 %has_tiles, label %fill_loop, label %store_grid

fill_loop:
  %ti = phi i64 [ 0, %fill_hash_chk ], [ %ti1, %fill_next ]
  %toff_rel = shl i64 %ti, 5
  %toff = add i64 %ro_end, %toff_rel
  %kp = getelementptr i8, ptr %data, i64 %toff
  %tkey = load i64, ptr %kp, align 1
  %hv = call i64 @nvdb_hash_key(i64 %tkey)
  %slot0 = and i64 %hv, %mask64
  br label %probe_loop

probe_loop:
  %sl = phi i64 [ %slot0, %fill_loop ], [ %sl_next, %probe_step ]
  %sp_k = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 0
  %sp_v = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 1
  %sp_o = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 2
  %occ = load i32, ptr %sp_o, align 4
  %empty = icmp eq i32 %occ, 0
  br i1 %empty, label %insert_slot, label %chk_dup

chk_dup:
  %ekey = load i64, ptr %sp_k, align 8
  %dup = icmp eq i64 %ekey, %tkey
  br i1 %dup, label %fill_next, label %probe_step

probe_step:
  %sl1 = add i64 %sl, 1
  %sl_next = and i64 %sl1, %mask64
  br label %probe_loop

insert_slot:
  %ti32 = trunc i64 %ti to i32
  store i64 %tkey, ptr %sp_k, align 8
  store i32 %ti32, ptr %sp_v, align 4
  store i32 1, ptr %sp_o, align 4
  br label %fill_next

fill_next:
  %ti1 = add i64 %ti, 1
  %tmore = icmp ult i64 %ti1, %ts64
  br i1 %tmore, label %fill_loop, label %store_grid

store_grid:
  %ts_fin = phi i32 [ 0, %non_float_grid ], [ %ts32, %fill_hash_chk ], [ %ts32, %fill_next ]
  %bg_fin = phi float [ 0.0, %non_float_grid ], [ %bg, %fill_hash_chk ], [ %bg, %fill_next ]
  %htbl_fin = phi ptr [ null, %non_float_grid ], [ %htbl, %fill_hash_chk ], [ %htbl, %fill_next ]
  %mask_fin = phi i32 [ 0, %non_float_grid ], [ %mask32, %fill_hash_chk ], [ %mask32, %fill_next ]

  %g0 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 0
  %g1 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 1
  %g2 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 2
  %g3 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 3
  %g4 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 4
  %g5 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 5
  %g6 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 6
  %g7 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 7, i64 0
  %g8 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 8, i64 0
  %g9 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 9
  %g10 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 10
  %g11 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 11
  %g12 = getelementptr %struct.PbrtNanoVDBGrid, ptr %out_grid, i64 0, i32 12

  store ptr %data, ptr %g0, align 8
  store i64 %data_size, ptr %g1, align 8
  store i64 %root_off, ptr %g2, align 8
  store i32 %gtype, ptr %g3, align 4
  store i32 %gclass, ptr %g4, align 4
  store i32 %ts_fin, ptr %g5, align 4
  store float %bg_fin, ptr %g6, align 4
  %inv_src = getelementptr i8, ptr %data, i64 332 ; MapOffset(296) + 36
  %vec_src = getelementptr i8, ptr %data, i64 368 ; MapOffset(296) + 72
  call void @llvm.memcpy.p0.p0.i64(ptr %g7, ptr %inv_src, i64 36, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %g8, ptr %vec_src, i64 12, i1 false)
  store i64 %avc, ptr %g9, align 8
  store ptr %htbl_fin, ptr %g10, align 8
  store i32 %mask_fin, ptr %g11, align 4
  store i32 0, ptr %g12, align 4
  ret i32 1

fail:
  ret i32 0
}

; ============================================================================
; Segment / File / Memory Readers
; ============================================================================

define dso_local i32 @pbrt_nanovdb_read_mem(ptr %buf, i64 %len, ptr %grid_name, ptr %out_grid) nounwind {
entry:
  %zlen = alloca i64, align 8
  %og_null = icmp eq ptr %out_grid, null
  br i1 %og_null, label %fail, label %init_out

init_out:
  call void @llvm.memset.p0.i8.i64(ptr %out_grid, i8 0, i64 112, i1 false)
  %buf_ok = icmp ne ptr %buf, null
  %len_ok = icmp sgt i64 %len, 0
  %in_ok = and i1 %buf_ok, %len_ok
  br i1 %in_ok, label %chk_nm_arg, label %fail

chk_nm_arg:
  %is_null_nm = icmp eq ptr %grid_name, null
  br i1 %is_null_nm, label %prep_any, label %chk_empty_nm

chk_empty_nm:
  %c0 = load i8, ptr %grid_name, align 1
  %is_emp = icmp eq i8 %c0, 0
  br i1 %is_emp, label %prep_any, label %prep_named

prep_any:
  br label %seg_start

prep_named:
  %wlen32 = call i32 @lml_str_len(ptr %grid_name)
  %wlen = zext i32 %wlen32 to i64
  %wkey = call i64 @pbrt_nanovdb_string_hash(ptr %grid_name)
  br label %seg_start

seg_start:
  %want_any = phi i1 [ true, %prep_any ], [ false, %prep_named ]
  %want_len = phi i64 [ 0, %prep_any ], [ %wlen, %prep_named ]
  %want_key = phi i64 [ 0, %prep_any ], [ %wkey, %prep_named ]
  br label %seg_loop

seg_loop:
  %pos = phi i64 [ 0, %seg_start ], [ %next_seg_pos, %seg_skip ]
  %at_eof = icmp sge i64 %pos, %len
  br i1 %at_eof, label %fail, label %read_seg_hdr

read_seg_hdr:
  %rem_seg = sub i64 %len, %pos
  %fit_hdr = icmp sge i64 %rem_seg, 16
  br i1 %fit_hdr, label %chk_seg_hdr, label %fail

chk_seg_hdr:
  %hdr_end = add i64 %pos, 16
  %mp = getelementptr i8, ptr %buf, i64 %pos
  %vp_off = add i64 %pos, 8
  %gp_off = add i64 %pos, 12
  %cp_off = add i64 %pos, 14
  %vp = getelementptr i8, ptr %buf, i64 %vp_off
  %gp = getelementptr i8, ptr %buf, i64 %gp_off
  %cp = getelementptr i8, ptr %buf, i64 %cp_off

  %magic = load i64, ptr %mp, align 1
  %ver = load i32, ptr %vp, align 1
  %gc16 = load i16, ptr %gp, align 1
  %codec16 = load i16, ptr %cp, align 1

  %ok_m = icmp eq i64 %magic, 3477417000310825294 ; 0x304244566f6e614e "NanoVDB0"
  %v_sh = lshr i32 %ver, 21
  %major = and i32 %v_sh, 2047
  %ok_v = icmp eq i32 %major, 32
  %codec = zext i16 %codec16 to i32
  %ok_seg = and i1 %ok_m, %ok_v
  br i1 %ok_seg, label %meta_init, label %fail

meta_init:
  %gcnt = zext i16 %gc16 to i32
  br label %meta_loop

meta_loop:
  %gi = phi i32 [ 0, %meta_init ], [ %gi1, %meta_next ]
  %mpos = phi i64 [ %hdr_end, %meta_init ], [ %mpos_n, %meta_next ]
  %tot_pay = phi i64 [ 0, %meta_init ], [ %tot_pay_n, %meta_next ]
  %found = phi i32 [ 0, %meta_init ], [ %found_n, %meta_next ]
  %f_gsz = phi i64 [ 0, %meta_init ], [ %f_gsz_n, %meta_next ]
  %f_fsz = phi i64 [ 0, %meta_init ], [ %f_fsz_n, %meta_next ]
  %f_rel = phi i64 [ 0, %meta_init ], [ %f_rel_n, %meta_next ]

  %m_done = icmp sge i32 %gi, %gcnt
  br i1 %m_done, label %after_meta, label %read_meta

read_meta:
  %rem_md = sub i64 %len, %mpos
  %fit_md = icmp sge i64 %rem_md, 176
  br i1 %fit_md, label %parse_md, label %fail

parse_md:
  %md_end = add i64 %mpos, 176
  %gs_p = getelementptr i8, ptr %buf, i64 %mpos
  %fs_off = add i64 %mpos, 8
  %nk_off = add i64 %mpos, 16
  %ns_off = add i64 %mpos, 136
  %fs_p = getelementptr i8, ptr %buf, i64 %fs_off
  %nk_p = getelementptr i8, ptr %buf, i64 %nk_off
  %ns_p = getelementptr i8, ptr %buf, i64 %ns_off

  %gsz = load i64, ptr %gs_p, align 1
  %fsz = load i64, ptr %fs_p, align 1
  %nkey = load i64, ptr %nk_p, align 1
  %nsz32 = load i32, ptr %ns_p, align 1
  %nsz = zext i32 %nsz32 to i64
  %rem_nm = sub i64 %len, %md_end
  %fit_nm = icmp ule i64 %nsz, %rem_nm
  %mpos_n = add i64 %md_end, %nsz
  %nn_gsz = icmp sge i64 %gsz, 0
  %nn_fsz = icmp sge i64 %fsz, 0
  %rem_pay = sub i64 %len, %tot_pay
  %le_fsz = icmp sle i64 %fsz, %rem_pay
  %m_ok0 = and i1 %fit_nm, %nn_gsz
  %m_ok1 = and i1 %nn_fsz, %le_fsz
  %m_ok = and i1 %m_ok0, %m_ok1
  br i1 %m_ok, label %chk_match, label %fail

chk_match:
  %not_found = icmp eq i32 %found, 0
  br i1 %not_found, label %try_match, label %no_match

try_match:
  br i1 %want_any, label %is_match, label %chk_key

chk_key:
  %key_eq = icmp eq i64 %nkey, %want_key
  br i1 %key_eq, label %chk_str, label %no_match

chk_str:
  %nm_ptr = getelementptr i8, ptr %buf, i64 %md_end
  %str_ok = call i32 @nvdb_name_eq(ptr %nm_ptr, i64 %nsz, ptr %grid_name, i64 %want_len)
  %s_eq = icmp ne i32 %str_ok, 0
  br i1 %s_eq, label %is_match, label %no_match

is_match:
  br label %meta_next

no_match:
  br label %meta_next

meta_next:
  %found_n = phi i32 [ 1, %is_match ], [ %found, %no_match ]
  %f_gsz_n = phi i64 [ %gsz, %is_match ], [ %f_gsz, %no_match ]
  %f_fsz_n = phi i64 [ %fsz, %is_match ], [ %f_fsz, %no_match ]
  %f_rel_n = phi i64 [ %tot_pay, %is_match ], [ %f_rel, %no_match ]
  %tot_pay_n = add i64 %tot_pay, %fsz
  %gi1 = add i32 %gi, 1
  br label %meta_loop

after_meta:
  %rem_after = sub i64 %len, %mpos
  %fit_pay = icmp sle i64 %tot_pay, %rem_after
  %next_seg_pos = add i64 %mpos, %tot_pay
  br i1 %fit_pay, label %chk_found, label %fail

chk_found:
  %got_one = icmp ne i32 %found, 0
  br i1 %got_one, label %load_payload, label %seg_skip

seg_skip:
  br label %seg_loop

load_payload:
  %ok_c = icmp ule i32 %codec, 1 ; 0=NONE, 1=ZIP (reject BLOSC=2)
  %pay_off = add i64 %mpos, %f_rel
  %rem_pay_o = sub i64 %len, %pay_off
  %pay_fit = icmp ule i64 %f_fsz, %rem_pay_o
  ; Enforce 672 <= f_gsz <= 2 GiB BEFORE allocating!
  %gsz_lo = icmp sge i64 %f_gsz, 672
  %gsz_hi = icmp sle i64 %f_gsz, 2147483648
  %gsz_ok = and i1 %gsz_lo, %gsz_hi
  %p_ok0 = and i1 %ok_c, %pay_fit
  %p_ok = and i1 %p_ok0, %gsz_ok
  br i1 %p_ok, label %precheck_pay, label %fail

precheck_pay:
  ; Pre-check raw size / zip header BEFORE allocating %f_gsz bytes (prevents allocation bombs)
  %pay_ptr = getelementptr i8, ptr %buf, i64 %pay_off
  %is_zip = icmp eq i32 %codec, 1
  br i1 %is_zip, label %pre_zip, label %pre_raw

pre_raw:
  %raw_ok = icmp sge i64 %f_fsz, %f_gsz
  br i1 %raw_ok, label %alloc_grid, label %fail

pre_zip:
  %ge8 = icmp sge i64 %f_fsz, 8
  br i1 %ge8, label %pre_zsz, label %fail
pre_zsz:
  %zsz = load i64, ptr %pay_ptr, align 1
  %f_fsz_m8 = sub i64 %f_fsz, 8
  %z_ok0 = icmp ule i64 %zsz, %f_fsz_m8
  br i1 %z_ok0, label %alloc_grid, label %fail

alloc_grid:
  %zsz_v = phi i64 [ 0, %pre_raw ], [ %zsz, %pre_zsz ]
  %gbuf = call ptr @pbrt_alloc_dense(i64 %f_gsz)
  %g_null = icmp eq ptr %gbuf, null
  br i1 %g_null, label %fail, label %decode_pay

decode_pay:
  br i1 %is_zip, label %run_z, label %copy_raw

copy_raw:
  call void @llvm.memcpy.p0.p0.i64(ptr %gbuf, ptr %pay_ptr, i64 %f_gsz, i1 false)
  br label %init_grid

run_z:
  %z_src = getelementptr i8, ptr %pay_ptr, i64 8
  %inf = call i32 @lml_zlib_decompress(ptr %z_src, i64 %zsz_v, ptr %gbuf, i64 %f_gsz, ptr %zlen)
  %dl = load i64, ptr %zlen, align 8
  %ig0 = icmp ne i32 %inf, 0
  %ig1 = icmp eq i64 %dl, %f_gsz
  %ig = and i1 %ig0, %ig1
  br i1 %ig, label %init_grid, label %fail_free_gbuf

init_grid:
  %iok = call i32 @nvdb_init_from_buffer(ptr %gbuf, i64 %f_gsz, ptr %out_grid)
  %ib = icmp ne i32 %iok, 0
  br i1 %ib, label %ret_ok, label %fail_free_gbuf

ret_ok:
  ret i32 1

fail_free_gbuf:
  call void @lml_free(ptr %gbuf)
  br label %fail

fail:
  ret i32 0
}

define dso_local i32 @pbrt_nanovdb_read_file(ptr %path, ptr %grid_name, ptr %out_grid) nounwind {
entry:
  %flen = alloca i64, align 8
  %og_null = icmp eq ptr %out_grid, null
  br i1 %og_null, label %ret0_raw, label %do_open
do_open:
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %is_null = icmp eq ptr %buf, null
  br i1 %is_null, label %fail, label %do_rd
do_rd:
  %len = load i64, ptr %flen, align 8
  %ok = call i32 @pbrt_nanovdb_read_mem(ptr %buf, i64 %len, ptr %grid_name, ptr %out_grid)
  call void @lml_free(ptr %buf)
  ret i32 %ok
fail:
  call void @llvm.memset.p0.i8.i64(ptr %out_grid, i8 0, i64 112, i1 false)
  br label %ret0_raw
ret0_raw:
  ret i32 0
}

define dso_local void @pbrt_nanovdb_free(ptr %grid) nounwind {
entry:
  %g_null = icmp eq ptr %grid, null
  br i1 %g_null, label %ret_void, label %do_free
do_free:
  %p0 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %p10 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 10
  %d = load ptr, ptr %p0, align 8
  %h = load ptr, ptr %p10, align 8
  %cd = icmp ne ptr %d, null
  br i1 %cd, label %fd, label %chk_h
fd:
  call void @lml_free(ptr %d)
  br label %chk_h
chk_h:
  %ch = icmp ne ptr %h, null
  br i1 %ch, label %fh, label %done
fh:
  call void @lml_free(ptr %h)
  br label %done
done:
  call void @llvm.memset.p0.i8.i64(ptr %grid, i8 0, i64 112, i1 false)
  br label %ret_void
ret_void:
  ret void
}

; ============================================================================
; Metadata, Bounds & World-to-Index Transform Accessors
; ============================================================================

define dso_local i32 @pbrt_nanovdb_grid_type(ptr readonly captures(none) %grid) nounwind memory(argmem: read) {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret0, label %go
go:
  %p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 3
  %v = load i32, ptr %p, align 4
  ret i32 %v
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_nanovdb_grid_class(ptr readonly captures(none) %grid) nounwind memory(argmem: read) {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret0, label %go
go:
  %p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 4
  %v = load i32, ptr %p, align 4
  ret i32 %v
ret0:
  ret i32 0
}

define dso_local i64 @pbrt_nanovdb_active_voxel_count(ptr readonly captures(none) %grid) nounwind memory(argmem: read) {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret0, label %go
go:
  %p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 9
  %v = load i64, ptr %p, align 8
  ret i64 %v
ret0:
  ret i64 0
}

define dso_local void @pbrt_nanovdb_world_bounds(ptr %grid, ptr %out_min_f64, ptr %out_max_f64) nounwind {
entry:
  %mn_n = icmp eq ptr %out_min_f64, null
  %mx_n = icmp eq ptr %out_max_f64, null
  %bad_o = or i1 %mn_n, %mx_n
  br i1 %bad_o, label %ret_v, label %chk_g
chk_g:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %zero, label %ld_d
ld_d:
  %p0 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %data = load ptr, ptr %p0, align 8
  %nz = icmp ne ptr %data, null
  br i1 %nz, label %do_rd, label %zero
do_rd:
  %mn_src = getelementptr i8, ptr %data, i64 560
  %mx_src = getelementptr i8, ptr %data, i64 584
  call void @llvm.memcpy.p0.p0.i64(ptr %out_min_f64, ptr %mn_src, i64 24, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %out_max_f64, ptr %mx_src, i64 24, i1 false)
  ret void
zero:
  call void @llvm.memset.p0.i8.i64(ptr %out_min_f64, i8 0, i64 24, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %out_max_f64, i8 0, i64 24, i1 false)
  ret void
ret_v:
  ret void
}

define dso_local %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid) nounwind memory(read) {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %zero, label %ld_d
ld_d:
  %p0 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %data = load ptr, ptr %p0, align 8
  %nz = icmp ne ptr %data, null
  br i1 %nz, label %do_rd, label %zero
do_rd:
  %p_x0 = getelementptr i8, ptr %data, i64 560
  %p_y0 = getelementptr i8, ptr %data, i64 568
  %p_z0 = getelementptr i8, ptr %data, i64 576
  %p_x1 = getelementptr i8, ptr %data, i64 584
  %p_y1 = getelementptr i8, ptr %data, i64 592
  %p_z1 = getelementptr i8, ptr %data, i64 600
  %dx0 = load double, ptr %p_x0, align 1
  %dy0 = load double, ptr %p_y0, align 1
  %dz0 = load double, ptr %p_z0, align 1
  %dx1 = load double, ptr %p_x1, align 1
  %dy1 = load double, ptr %p_y1, align 1
  %dz1 = load double, ptr %p_z1, align 1
  %fx0 = fptrunc double %dx0 to float
  %fy0 = fptrunc double %dy0 to float
  %fz0 = fptrunc double %dz0 to float
  %fx1 = fptrunc double %dx1 to float
  %fy1 = fptrunc double %dy1 to float
  %fz1 = fptrunc double %dz1 to float
  %v0 = call %struct.Vec3f @pbrt_vec3_make(float %fx0, float %fy0, float %fz0)
  %v1 = call %struct.Vec3f @pbrt_vec3_make(float %fx1, float %fy1, float %fz1)
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %v0, 0
  %b1 = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %v1, 1
  ret %struct.Bounds3f %b1
zero:
  ret %struct.Bounds3f zeroinitializer
}

define dso_local void @pbrt_nanovdb_index_bounds(ptr %grid, ptr %out_min_i32, ptr %out_max_i32) nounwind {
entry:
  %mn_n = icmp eq ptr %out_min_i32, null
  %mx_n = icmp eq ptr %out_max_i32, null
  %bad_o = or i1 %mn_n, %mx_n
  br i1 %bad_o, label %ret_v, label %chk_g
chk_g:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %zero, label %ld_d
ld_d:
  %p0 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %p2 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 2
  %data = load ptr, ptr %p0, align 8
  %ro = load i64, ptr %p2, align 8
  %nz = icmp ne ptr %data, null
  br i1 %nz, label %do_rd, label %zero
do_rd:
  %mn_src = getelementptr i8, ptr %data, i64 %ro
  %mx_off = add i64 %ro, 12
  %mx_src = getelementptr i8, ptr %data, i64 %mx_off
  call void @llvm.memcpy.p0.p0.i64(ptr %out_min_i32, ptr %mn_src, i64 12, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %out_max_i32, ptr %mx_src, i64 12, i1 false)
  ret void
zero:
  call void @llvm.memset.p0.i8.i64(ptr %out_min_i32, i8 0, i64 12, i1 false)
  call void @llvm.memset.p0.i8.i64(ptr %out_max_i32, i8 0, i64 12, i1 false)
  ret void
ret_v:
  ret void
}

define dso_local void @pbrt_nanovdb_extrema(ptr %grid, ptr %out_min, ptr %out_max) nounwind {
entry:
  %mn_n = icmp eq ptr %out_min, null
  %mx_n = icmp eq ptr %out_max, null
  %bad_o = or i1 %mn_n, %mx_n
  br i1 %bad_o, label %ret_v, label %chk_g
chk_g:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %zero, label %ld_d
ld_d:
  %p0 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %p2 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 2
  %p3 = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 3
  %data = load ptr, ptr %p0, align 8
  %ro = load i64, ptr %p2, align 8
  %gt = load i32, ptr %p3, align 4
  %nz = icmp ne ptr %data, null
  %is_f = icmp eq i32 %gt, 1
  %ok = and i1 %nz, %is_f
  br i1 %ok, label %do_rd, label %zero
do_rd:
  %mn_off = add i64 %ro, 32
  %mx_off = add i64 %ro, 36
  %mn_p = getelementptr i8, ptr %data, i64 %mn_off
  %mx_p = getelementptr i8, ptr %data, i64 %mx_off
  %mn = load float, ptr %mn_p, align 1
  %mx = load float, ptr %mx_p, align 1
  store float %mn, ptr %out_min, align 4
  store float %mx, ptr %out_max, align 4
  ret void
zero:
  store float 0.0, ptr %out_min, align 4
  store float 0.0, ptr %out_max, align 4
  ret void
ret_v:
  ret void
}

define dso_local %struct.Vec3f @pbrt_nanovdb_world_to_index(ptr readonly captures(none) %grid, %struct.Vec3f %p) nounwind memory(argmem: read) {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret_z, label %go
ret_z:
  ret %struct.Vec3f zeroinitializer
go:
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2

  %v0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 8, i64 0
  %v1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 8, i64 1
  %v2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 8, i64 2
  %vx = load float, ptr %v0p, align 4
  %vy = load float, ptr %v1p, align 4
  %vz = load float, ptr %v2p, align 4

  %x = fsub float %px, %vx
  %y = fsub float %py, %vy
  %z = fsub float %pz, %vz

  %m0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 0
  %m1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 1
  %m2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 2
  %m3p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 3
  %m4p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 4
  %m5p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 5
  %m6p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 6
  %m7p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 7
  %m8p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 8

  %m0 = load float, ptr %m0p, align 4
  %m1 = load float, ptr %m1p, align 4
  %m2 = load float, ptr %m2p, align 4
  %m3 = load float, ptr %m3p, align 4
  %m4 = load float, ptr %m4p, align 4
  %m5 = load float, ptr %m5p, align 4
  %m6 = load float, ptr %m6p, align 4
  %m7 = load float, ptr %m7p, align 4
  %m8 = load float, ptr %m8p, align 4

  %zm2 = fmul float %z, %m2
  %rx0 = call float @llvm.fmuladd.f32(float %y, float %m1, float %zm2)
  %rx = call float @llvm.fmuladd.f32(float %x, float %m0, float %rx0)

  %zm5 = fmul float %z, %m5
  %ry0 = call float @llvm.fmuladd.f32(float %y, float %m4, float %zm5)
  %ry = call float @llvm.fmuladd.f32(float %x, float %m3, float %ry0)

  %zm8 = fmul float %z, %m8
  %rz0 = call float @llvm.fmuladd.f32(float %y, float %m7, float %zm8)
  %rz = call float @llvm.fmuladd.f32(float %x, float %m6, float %rz0)

  %v0 = insertvalue %struct.Vec3f undef, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %res = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %res
}

; Transform world-space direction vector to NanoVDB index-space vector (M_inv * v, no translation)
define dso_local %struct.Vec3f @pbrt_nanovdb_world_to_index_vec(ptr readonly captures(none) %grid, %struct.Vec3f %v) nounwind memory(argmem: read) {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret_z, label %go
ret_z:
  ret %struct.Vec3f zeroinitializer
go:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2

  %m0p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 0
  %m1p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 1
  %m2p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 2
  %m3p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 3
  %m4p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 4
  %m5p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 5
  %m6p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 6
  %m7p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 7
  %m8p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 7, i64 8

  %m0 = load float, ptr %m0p, align 4
  %m1 = load float, ptr %m1p, align 4
  %m2 = load float, ptr %m2p, align 4
  %m3 = load float, ptr %m3p, align 4
  %m4 = load float, ptr %m4p, align 4
  %m5 = load float, ptr %m5p, align 4
  %m6 = load float, ptr %m6p, align 4
  %m7 = load float, ptr %m7p, align 4
  %m8 = load float, ptr %m8p, align 4

  %zm2 = fmul float %z, %m2
  %rx0 = call float @llvm.fmuladd.f32(float %y, float %m1, float %zm2)
  %rx = call float @llvm.fmuladd.f32(float %x, float %m0, float %rx0)

  %zm5 = fmul float %z, %m5
  %ry0 = call float @llvm.fmuladd.f32(float %y, float %m4, float %zm5)
  %ry = call float @llvm.fmuladd.f32(float %x, float %m3, float %ry0)

  %zm8 = fmul float %z, %m8
  %rz0 = call float @llvm.fmuladd.f32(float %y, float %m7, float %zm8)
  %rz = call float @llvm.fmuladd.f32(float %x, float %m6, float %rz0)

  %v0 = insertvalue %struct.Vec3f undef, float %rx, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %ry, 1
  %res = insertvalue %struct.Vec3f %v1, float %rz, 2
  ret %struct.Vec3f %res
}

; ============================================================================
; ReadAccessor (3-Level Node Cache) & Voxel Lookups
; ============================================================================

define dso_local void @pbrt_nanovdb_accessor_init(ptr captures(none) %acc, ptr %grid) nounwind memory(argmem: write) {
entry:
  %an = icmp eq ptr %acc, null
  br i1 %an, label %ret_v, label %go
go:
  %p0 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 0
  %p1 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 1
  %p2 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 2
  %p3 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 3
  %p4 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 4
  %p5 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 5
  %p6 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 6
  %p7 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 7
  %p8 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 8
  %p9 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 9
  %p10 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 10
  %p11 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 11
  %p12 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 12
  %p13 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 13
  store ptr %grid, ptr %p0, align 8
  store i32 2147483647, ptr %p1, align 4
  store i32 0, ptr %p2, align 4
  store i32 0, ptr %p3, align 4
  store i32 2147483647, ptr %p4, align 4
  store i32 0, ptr %p5, align 4
  store i32 0, ptr %p6, align 4
  store i32 2147483647, ptr %p7, align 4
  store i32 0, ptr %p8, align 4
  store i32 0, ptr %p9, align 4
  store i32 0, ptr %p10, align 4
  store i64 0, ptr %p11, align 8
  store i64 0, ptr %p12, align 8
  store i64 0, ptr %p13, align 8
  ret void
ret_v:
  ret void
}

; Cold tree-walk slow path on LeafNode cache miss (Lower -> Upper -> Root).
; Kept cold noinline so hot trilinear callers inline only the compact leaf-cache check!
define internal preserve_allcc %struct.NanoLeafVals @nvdb_probe_leaf_vals_slow(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, i32 %i, i32 %j, i32 %k, i32 %lkx, i32 %lky, i32 %lkz) nounwind cold noinline {
entry:
  %mkx = and i32 %i, -128
  %mky = and i32 %j, -128
  %mkz = and i32 %k, -128
  %a4 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 4
  %a5 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 5
  %a6 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 6
  %c_mx = load i32, ptr %a4, align 4
  %c_my = load i32, ptr %a5, align 4
  %c_mz = load i32, ptr %a6, align 4
  %mx_d = xor i32 %mkx, %c_mx
  %my_d = xor i32 %mky, %c_my
  %mz_d = xor i32 %mkz, %c_mz
  %mxy_d = or i32 %mx_d, %my_d
  %mxyz_d = or i32 %mxy_d, %mz_d
  %m_hit = icmp eq i32 %mxyz_d, 0
  br i1 %m_hit, label %lower_cached, label %chk_upper

lower_cached:
  %a12 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 12
  %lo_c = load i64, ptr %a12, align 8
  br label %eval_lower

chk_upper:
  %ukx = and i32 %i, -4096
  %uky = and i32 %j, -4096
  %ukz = and i32 %k, -4096
  %a7 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 7
  %a8 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 8
  %a9 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 9
  %c_ux = load i32, ptr %a7, align 4
  %c_uy = load i32, ptr %a8, align 4
  %c_uz = load i32, ptr %a9, align 4
  %ux_d = xor i32 %ukx, %c_ux
  %uy_d = xor i32 %uky, %c_uy
  %uz_d = xor i32 %ukz, %c_uz
  %uxy_d = or i32 %ux_d, %uy_d
  %uxyz_d = or i32 %uxy_d, %uz_d
  %u_hit = icmp eq i32 %uxyz_d, 0
  br i1 %u_hit, label %upper_cached, label %root_lookup

upper_cached:
  %a13 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 13
  %up_c = load i64, ptr %a13, align 8
  br label %eval_upper

root_lookup:
  ; Key = ((u32)k >> 12) | (((u32)j >> 12) << 21) | (((u32)i >> 12) << 42)
  %ks = lshr i32 %k, 12
  %js = lshr i32 %j, 12
  %is = lshr i32 %i, 12
  %k64 = zext i32 %ks to i64
  %j64 = zext i32 %js to i64
  %i64 = zext i32 %is to i64
  %jsh = shl i64 %j64, 21
  %ish = shl i64 %i64, 42
  %kj = or i64 %k64, %jsh
  %rkey = or i64 %kj, %ish

  %ht_p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 10
  %hm_p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 11
  %htbl = load ptr, ptr %ht_p, align 8
  %ht_null = icmp eq ptr %htbl, null
  br i1 %ht_null, label %ret_bg, label %rprobe_init

rprobe_init:
  %hmask32 = load i32, ptr %hm_p, align 4
  %hmask = zext i32 %hmask32 to i64
  %hv = call i64 @nvdb_hash_key(i64 %rkey)
  %sl0 = and i64 %hv, %hmask
  br label %rprobe

rprobe:
  %sl = phi i64 [ %sl0, %rprobe_init ], [ %sl_n, %rprobe_next ]
  %sp_k = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 0
  %sp_v = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 1
  %sp_o = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 2
  %occ = load i32, ptr %sp_o, align 4
  %is_emp = icmp eq i32 %occ, 0
  br i1 %is_emp, label %ret_bg, label %rprobe_chk

rprobe_chk:
  %ek = load i64, ptr %sp_k, align 8
  %eq = icmp eq i64 %ek, %rkey
  br i1 %eq, label %root_hit, label %rprobe_next

rprobe_next:
  %sl1 = add i64 %sl, 1
  %sl_n = and i64 %sl1, %hmask
  br label %rprobe

ret_bg:
  %bgp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 6
  %bgv = load float, ptr %bgp, align 4
  br label %ret_const

root_hit:
  %tidx32 = load i32, ptr %sp_v, align 4
  %tidx = zext i32 %tidx32 to i64
  %ro_p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 2
  %ro = load i64, ptr %ro_p, align 8
  %t_rel0 = shl i64 %tidx, 5
  %t_rel = add i64 64, %t_rel0
  %t_off = add i64 %ro, %t_rel
  %ch_off = add i64 %t_off, 8
  %ch_p = getelementptr i8, ptr %data, i64 %ch_off
  %child = load i64, ptr %ch_p, align 1
  %is_tile = icmp eq i64 %child, 0
  br i1 %is_tile, label %ret_rtile, label %cache_upper

ret_rtile:
  %tv_off = add i64 %t_off, 20
  %tv_p = getelementptr i8, ptr %data, i64 %tv_off
  %tv = load float, ptr %tv_p, align 1
  br label %ret_const

cache_upper:
  %u_dsz_ok = icmp sge i64 %dsz, 270400
  %u_max = sub i64 %dsz, 270400
  %up_new = add i64 %ro, %child
  %u_ge672 = icmp uge i64 %up_new, 672
  %u_inb = icmp ule i64 %up_new, %u_max
  %u_ok0 = and i1 %u_dsz_ok, %u_ge672
  %u_ok = and i1 %u_ok0, %u_inb
  br i1 %u_ok, label %st_upper, label %ret_bg

st_upper:
  %a13_s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 13
  store i64 %up_new, ptr %a13_s, align 8
  store i32 %ukx, ptr %a7, align 4
  store i32 %uky, ptr %a8, align 4
  store i32 %ukz, ptr %a9, align 4
  br label %eval_upper

eval_upper:
  %u_node = phi i64 [ %up_c, %upper_cached ], [ %up_new, %st_upper ]
  %ui0 = and i32 %i, 4095
  %uj0 = and i32 %j, 4095
  %uk0 = and i32 %k, 4095
  %ui1 = lshr i32 %ui0, 7
  %uj1 = lshr i32 %uj0, 7
  %uk1 = lshr i32 %uk0, 7
  %ui2 = shl i32 %ui1, 10
  %uj2 = shl i32 %uj1, 5
  %un0 = or i32 %ui2, %uj2
  %un = or i32 %un0, %uk1
  %un64 = zext i32 %un to i64

  ; Check child mask at u_node + 4128
  %um_w = lshr i64 %un64, 6
  %um_b = and i64 %un64, 63
  %um_wb = shl i64 %um_w, 3
  %um_off0 = add i64 %u_node, 4128
  %um_off = add i64 %um_off0, %um_wb
  %um_p = getelementptr i8, ptr %data, i64 %um_off
  %um_word = load i64, ptr %um_p, align 1
  %um_bit = lshr i64 %um_word, %um_b
  %um_on = and i64 %um_bit, 1
  %u_has_ch = icmp ne i64 %um_on, 0

  %ut_off0 = add i64 %u_node, 8256
  %ut_idx = shl i64 %un64, 3
  %ut_off = add i64 %ut_off0, %ut_idx
  %ut_p = getelementptr i8, ptr %data, i64 %ut_off
  br i1 %u_has_ch, label %cache_lower, label %ret_utile

ret_utile:
  %uv = load float, ptr %ut_p, align 1
  br label %ret_const

cache_lower:
  %l_rel = load i64, ptr %ut_p, align 1
  %l_dsz_ok = icmp sge i64 %dsz, 33856
  %l_max = sub i64 %dsz, 33856
  %lo_new = add i64 %u_node, %l_rel
  %l_ge672 = icmp uge i64 %lo_new, 672
  %l_inb = icmp ule i64 %lo_new, %l_max
  %l_ok0 = and i1 %l_dsz_ok, %l_ge672
  %l_ok = and i1 %l_ok0, %l_inb
  br i1 %l_ok, label %st_lower, label %ret_bg

st_lower:
  %a12_s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 12
  store i64 %lo_new, ptr %a12_s, align 8
  store i32 %mkx, ptr %a4, align 4
  store i32 %mky, ptr %a5, align 4
  store i32 %mkz, ptr %a6, align 4
  br label %eval_lower

eval_lower:
  %l_node = phi i64 [ %lo_c, %lower_cached ], [ %lo_new, %st_lower ]
  %li0 = and i32 %i, 127
  %lj0 = and i32 %j, 127
  %lk0 = and i32 %k, 127
  %li1 = lshr i32 %li0, 3
  %lj1 = lshr i32 %lj0, 3
  %lk1 = lshr i32 %lk0, 3
  %li2 = shl i32 %li1, 8
  %lj2 = shl i32 %lj1, 4
  %ln0 = or i32 %li2, %lj2
  %ln = or i32 %ln0, %lk1
  %ln64 = zext i32 %ln to i64

  ; Check child mask at l_node + 544
  %lm_w = lshr i64 %ln64, 6
  %lm_b = and i64 %ln64, 63
  %lm_wb = shl i64 %lm_w, 3
  %lm_off0 = add i64 %l_node, 544
  %lm_off = add i64 %lm_off0, %lm_wb
  %lm_p = getelementptr i8, ptr %data, i64 %lm_off
  %lm_word = load i64, ptr %lm_p, align 1
  %lm_bit = lshr i64 %lm_word, %lm_b
  %lm_on = and i64 %lm_bit, 1
  %l_has_ch = icmp ne i64 %lm_on, 0

  %lt_off0 = add i64 %l_node, 1088
  %lt_idx = shl i64 %ln64, 3
  %lt_off = add i64 %lt_off0, %lt_idx
  %lt_p = getelementptr i8, ptr %data, i64 %lt_off
  br i1 %l_has_ch, label %cache_leaf, label %ret_ltile

ret_ltile:
  %lv = load float, ptr %lt_p, align 1
  br label %ret_const

cache_leaf:
  %lf_rel = load i64, ptr %lt_p, align 1
  %lf_dsz_ok = icmp sge i64 %dsz, 2144
  %lf_max = sub i64 %dsz, 2144
  %lf_new = add i64 %l_node, %lf_rel
  %lf_ge672 = icmp uge i64 %lf_new, 672
  %lf_inb = icmp ule i64 %lf_new, %lf_max
  %lf_ok0 = and i1 %lf_dsz_ok, %lf_ge672
  %lf_ok = and i1 %lf_ok0, %lf_inb
  br i1 %lf_ok, label %st_leaf, label %ret_bg

st_leaf:
  %a1_s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 1
  %a2_s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 2
  %a3_s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 3
  %a11_s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 11
  %v_off0 = add i64 %lf_new, 96
  %v_base = getelementptr i8, ptr %data, i64 %v_off0
  store ptr %v_base, ptr %a11_s, align 8
  store i32 %lkx, ptr %a1_s, align 4
  store i32 %lky, ptr %a2_s, align 4
  store i32 %lkz, ptr %a3_s, align 4
  %rl0 = insertvalue %struct.NanoLeafVals poison, ptr %v_base, 0
  %rl1 = insertvalue %struct.NanoLeafVals %rl0, float 0.0, 1
  ret %struct.NanoLeafVals %rl1

ret_const:
  %cval = phi float [ %bgv, %ret_bg ], [ %tv, %ret_rtile ], [ %uv, %ret_utile ], [ %lv, %ret_ltile ]
  %rc0 = insertvalue %struct.NanoLeafVals poison, ptr null, 0
  %rc1 = insertvalue %struct.NanoLeafVals %rc0, float %cval, 1
  ret %struct.NanoLeafVals %rc1
}

; Fast inline LeafNode cache probe (caller already validated acc/grid/data/gtype == 1)
define internal %struct.NanoLeafVals @nvdb_probe_leaf_inline(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, i32 %i, i32 %j, i32 %k) nounwind alwaysinline {
entry:
  %lkx = and i32 %i, -8
  %lky = and i32 %j, -8
  %lkz = and i32 %k, -8
  %a1 = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 1
  %a2 = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 2
  %a3 = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 3
  %c_lx = load i32, ptr %a1, align 4
  %c_ly = load i32, ptr %a2, align 4
  %c_lz = load i32, ptr %a3, align 4
  %lx_d = xor i32 %lkx, %c_lx
  %ly_d = xor i32 %lky, %c_ly
  %lz_d = xor i32 %lkz, %c_lz
  %lxy_d = or i32 %lx_d, %ly_d
  %lxyz_d = or i32 %lxy_d, %lz_d
  %l_hit0 = icmp eq i32 %lxyz_d, 0
  %l_hit = call i1 @llvm.expect.i1(i1 %l_hit0, i1 true)
  br i1 %l_hit, label %hit, label %miss
hit:
  %a11 = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 11
  %v_base = load ptr, ptr %a11, align 8
  %r0 = insertvalue %struct.NanoLeafVals poison, ptr %v_base, 0
  %r1 = insertvalue %struct.NanoLeafVals %r0, float 0.0, 1
  ret %struct.NanoLeafVals %r1
miss:
  %slow = call preserve_allcc %struct.NanoLeafVals @nvdb_probe_leaf_vals_slow(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %i, i32 %j, i32 %k, i32 %lkx, i32 %lky, i32 %lkz)
  ret %struct.NanoLeafVals %slow
}

define internal float @nvdb_voxel_checked(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, i32 %i, i32 %j, i32 %k) nounwind alwaysinline {
entry:
  %pr = call %struct.NanoLeafVals @nvdb_probe_leaf_inline(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %i, i32 %j, i32 %k)
  %vbase = extractvalue %struct.NanoLeafVals %pr, 0
  %is_c = icmp eq ptr %vbase, null
  br i1 %is_c, label %ret_c, label %ld_vox
ret_c:
  %cv = extractvalue %struct.NanoLeafVals %pr, 1
  ret float %cv
ld_vox:
  %vi0 = and i32 %i, 7
  %vj0 = and i32 %j, 7
  %vk0 = and i32 %k, 7
  %vi1 = shl i32 %vi0, 6
  %vj1 = shl i32 %vj0, 3
  %vn0 = or i32 %vi1, %vj1
  %vn = or i32 %vn0, %vk0
  %vn64 = zext i32 %vn to i64
  %vp = getelementptr float, ptr %vbase, i64 %vn64
  %val = load float, ptr %vp, align 1
  ret float %val
}

define dso_local float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k) nounwind {
entry:
  %an = icmp eq ptr %acc, null
  br i1 %an, label %ret_zero, label %ld_g
ld_g:
  %gp = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 0
  %grid = load ptr, ptr %gp, align 8
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret_zero, label %chk_type
chk_type:
  %dp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %dsp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 1
  %gtp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 3
  %data = load ptr, ptr %dp, align 8
  %dsz = load i64, ptr %dsp, align 8
  %gtype = load i32, ptr %gtp, align 4
  %ok_d = icmp ne ptr %data, null
  %ok_t = icmp eq i32 %gtype, 1
  %ok = and i1 %ok_d, %ok_t
  br i1 %ok, label %do_get, label %ret_zero
do_get:
  %v = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %i, i32 %j, i32 %k)
  ret float %v
ret_zero:
  ret float 0.0
}

define dso_local float @pbrt_nanovdb_get_value(ptr %grid, i32 %i, i32 %j, i32 %k) nounwind {
entry:
  %acc = alloca %struct.PbrtNanoVDBAccessor, align 8
  call void @pbrt_nanovdb_accessor_init(ptr %acc, ptr %grid)
  %v = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k)
  ret float %v
}

; ============================================================================
; Fast Hierarchical Index-Space BBox Max (for 64x64x64 MajorantGrid Build)
; Skips absent Upper (4096^3) / Lower (128^3) / Leaf (8^3) subtrees in O(1),
; uses precomputed Node mMaximum (LeafData+84 / LowerData+1060 / UpperData+8228)
; when GridFlags::HasMinMax (GridData+20 & 4) & Node mFlags & 2 are set,
; and scans overlapping partial leaf slices directly in LeafData::mValues (+96).
; ============================================================================

define internal i64 @nvdb_max_i64(i64 %a, i64 %b) nounwind memory(none) alwaysinline {
entry:
  %gt = icmp sgt i64 %a, %b
  %r = select i1 %gt, i64 %a, i64 %b
  ret i64 %r
}

define internal i64 @nvdb_min_i64(i64 %a, i64 %b) nounwind memory(none) alwaysinline {
entry:
  %lt = icmp slt i64 %a, %b
  %r = select i1 %lt, i64 %a, i64 %b
  ret i64 %r
}

define internal float @nvdb_leaf_box_max(ptr noalias readonly captures(none) %data, i64 %lf_node, i64 %vx0, i64 %vx1, i64 %vy0, i64 %vy1, i64 %vz0, i64 %vz1, i1 %has_minmax, float %bg_pos, float %cur_max) nounwind memory(argmem: read) alwaysinline {
entry:
  br i1 %has_minmax, label %chk_lff, label %scan_init

chk_lff:
  ; LeafData::mFlags at offset 15 (bit 1 == contains active values)
  %f_off = add nuw nsw i64 %lf_node, 15
  %f_p = getelementptr inbounds i8, ptr %data, i64 %f_off
  %f8 = load i8, ptr %f_p, align 1
  %f_act = and i8 %f8, 2
  %has_act = icmp ne i8 %f_act, 0
  br i1 %has_act, label %chk_lf_max, label %scan_init

chk_lf_max:
  ; LeafData::mMaximum at offset 84 (verified against NanoVDB.h LeafData<float,Coord,Mask,3>)
  %m_off = add nuw nsw i64 %lf_node, 84
  %m_p = getelementptr inbounds i8, ptr %data, i64 %m_off
  %lf_mx = load float, ptr %m_p, align 1
  %lf_hi = call float @llvm.maxnum.f32(float %lf_mx, float %bg_pos)
  %can_prune = fcmp ole float %lf_hi, %cur_max
  br i1 %can_prune, label %ret_cur, label %chk_full

chk_full:
  %c0 = icmp eq i64 %vx0, 0
  %c1 = icmp eq i64 %vx1, 7
  %c2 = icmp eq i64 %vy0, 0
  %c3 = icmp eq i64 %vy1, 7
  %c4 = icmp eq i64 %vz0, 0
  %c5 = icmp eq i64 %vz1, 7
  %ca = and i1 %c0, %c1
  %cb = and i1 %c2, %c3
  %cc = and i1 %c4, %c5
  %cab = and i1 %ca, %cb
  %full = and i1 %cab, %cc
  br i1 %full, label %ret_hi, label %scan_init

ret_cur:
  ret float %cur_max

ret_hi:
  %hi_fin = call float @llvm.maxnum.f32(float %cur_max, float %lf_hi)
  ret float %hi_fin

scan_init:
  ; Vectorized 8-wide Z-row scan across LeafData::mValues (512 contiguous floats)
  %vbase_off = add nuw nsw i64 %lf_node, 96
  %vbase = getelementptr inbounds i8, ptr %data, i64 %vbase_off
  %vz0_32 = trunc i64 %vz0 to i32
  %vz1_32 = trunc i64 %vz1 to i32
  %vz0_s = insertelement <8 x i32> poison, i32 %vz0_32, i32 0
  %vz0_v = shufflevector <8 x i32> %vz0_s, <8 x i32> poison, <8 x i32> zeroinitializer
  %vz1_s = insertelement <8 x i32> poison, i32 %vz1_32, i32 0
  %vz1_v = shufflevector <8 x i32> %vz1_s, <8 x i32> poison, <8 x i32> zeroinitializer
  %zge = icmp sge <8 x i32> <i32 0, i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7>, %vz0_v
  %zle = icmp sle <8 x i32> <i32 0, i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7>, %vz1_v
  %zmask = and <8 x i1> %zge, %zle
  %cm_s = insertelement <8 x float> poison, float %cur_max, i32 0
  %vmax_init = shufflevector <8 x float> %cm_s, <8 x float> poison, <8 x i32> zeroinitializer
  br label %vx_loop

vx_loop:
  %vx = phi i64 [ %vx0, %scan_init ], [ %vx_n, %vx_next ]
  %mx_x = phi <8 x float> [ %vmax_init, %scan_init ], [ %mx_y, %vx_next ]
  %vx_d = icmp sgt i64 %vx, %vx1
  br i1 %vx_d, label %scan_done, label %vy_init

vy_init:
  %vx_sh = shl nuw nsw i64 %vx, 6
  br label %vy_loop

vy_loop:
  %vy = phi i64 [ %vy0, %vy_init ], [ %vy_n, %vy_body ]
  %mx_y = phi <8 x float> [ %mx_x, %vy_init ], [ %mx_yn, %vy_body ]
  %vy_d = icmp sgt i64 %vy, %vy1
  br i1 %vy_d, label %vx_next, label %vy_body

vy_body:
  %vy_sh = shl nuw nsw i64 %vy, 3
  %vxy = or i64 %vx_sh, %vy_sh
  %vp = getelementptr inbounds float, ptr %vbase, i64 %vxy
  %row8 = load <8 x float>, ptr %vp, align 1
  %row_m = select <8 x i1> %zmask, <8 x float> %row8, <8 x float> %mx_y
  %mx_yn = call <8 x float> @llvm.maxnum.v8f32(<8 x float> %mx_y, <8 x float> %row_m)
  %vy_n = add nuw nsw i64 %vy, 1
  br label %vy_loop

vx_next:
  %vx_n = add nuw nsw i64 %vx, 1
  br label %vx_loop

scan_done:
  %lo4 = shufflevector <8 x float> %mx_x, <8 x float> poison, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %hi4 = shufflevector <8 x float> %mx_x, <8 x float> poison, <4 x i32> <i32 4, i32 5, i32 6, i32 7>
  %m4 = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %lo4, <4 x float> %hi4)
  %lo2 = shufflevector <4 x float> %m4, <4 x float> poison, <2 x i32> <i32 0, i32 1>
  %hi2 = shufflevector <4 x float> %m4, <4 x float> poison, <2 x i32> <i32 2, i32 3>
  %m2 = call <2 x float> @llvm.maxnum.v2f32(<2 x float> %lo2, <2 x float> %hi2)
  %s0 = extractelement <2 x float> %m2, i32 0
  %s1 = extractelement <2 x float> %m2, i32 1
  %sfin = call float @llvm.maxnum.f32(float %s0, float %s1)
  ret float %sfin
}

define internal float @nvdb_lower_box_max(ptr noalias readonly captures(none) %data, i64 %dsz, i64 %l_node, i64 %lx_base, i64 %ly_base, i64 %lz_base, i64 %bx0, i64 %by0, i64 %bz0, i64 %bx1, i64 %by1, i64 %bz1, i1 %has_minmax, float %bg_pos, float %cur_max) nounwind memory(argmem: read) {
entry:
  %lx_hi = add i64 %lx_base, 127
  %ly_hi = add i64 %ly_base, 127
  %lz_hi = add i64 %lz_base, 127
  %dx0 = call i64 @nvdb_max_i64(i64 %bx0, i64 %lx_base)
  %dx1 = call i64 @nvdb_min_i64(i64 %bx1, i64 %lx_hi)
  %dy0 = call i64 @nvdb_max_i64(i64 %by0, i64 %ly_base)
  %dy1 = call i64 @nvdb_min_i64(i64 %by1, i64 %ly_hi)
  %dz0 = call i64 @nvdb_max_i64(i64 %bz0, i64 %lz_base)
  %dz1 = call i64 @nvdb_min_i64(i64 %bz1, i64 %lz_hi)
  br i1 %has_minmax, label %chk_lm, label %prep_loops

chk_lm:
  ; LowerData::mFlags at offset 24, mMaximum at offset 1060
  %lf_off = add i64 %l_node, 24
  %lf_p = getelementptr i8, ptr %data, i64 %lf_off
  %lf64 = load i64, ptr %lf_p, align 1
  %l_act = and i64 %lf64, 2
  %l_has_act = icmp ne i64 %l_act, 0
  br i1 %l_has_act, label %chk_lmax, label %prep_loops

chk_lmax:
  %lmax_off = add i64 %l_node, 1060
  %lmax_p = getelementptr i8, ptr %data, i64 %lmax_off
  %l_mx = load float, ptr %lmax_p, align 1
  %l_hi = call float @llvm.maxnum.f32(float %l_mx, float %bg_pos)
  %l_prune = fcmp ole float %l_hi, %cur_max
  br i1 %l_prune, label %ret_cur, label %chk_lfull

chk_lfull:
  %fc0 = icmp eq i64 %dx0, %lx_base
  %fc1 = icmp eq i64 %dx1, %lx_hi
  %fc2 = icmp eq i64 %dy0, %ly_base
  %fc3 = icmp eq i64 %dy1, %ly_hi
  %fc4 = icmp eq i64 %dz0, %lz_base
  %fc5 = icmp eq i64 %dz1, %lz_hi
  %fca = and i1 %fc0, %fc1
  %fcb = and i1 %fc2, %fc3
  %fcc = and i1 %fc4, %fc5
  %fcab = and i1 %fca, %fcb
  %lfull = and i1 %fcab, %fcc
  br i1 %lfull, label %ret_lhi, label %prep_loops

ret_cur:
  ret float %cur_max

ret_lhi:
  %lhi_f = call float @llvm.maxnum.f32(float %cur_max, float %l_hi)
  ret float %lhi_f

prep_loops:
  %rx0 = sub i64 %dx0, %lx_base
  %rx1 = sub i64 %dx1, %lx_base
  %ry0 = sub i64 %dy0, %ly_base
  %ry1 = sub i64 %dy1, %ly_base
  %rz0 = sub i64 %dz0, %lz_base
  %rz1 = sub i64 %dz1, %lz_base
  %li0 = lshr i64 %rx0, 3
  %li1 = lshr i64 %rx1, 3
  %lj0 = lshr i64 %ry0, 3
  %lj1 = lshr i64 %ry1, 3
  %lk0 = lshr i64 %rz0, 3
  %lk1 = lshr i64 %rz1, 3
  %lf_dsz_ok = icmp sge i64 %dsz, 2144
  %lf_max_off = sub i64 %dsz, 2144
  %cm_base = add i64 %l_node, 544
  %tb_base = add i64 %l_node, 1088
  br label %li_loop

li_loop:
  %li = phi i64 [ %li0, %prep_loops ], [ %li_n, %li_next ]
  %mx_i = phi float [ %cur_max, %prep_loops ], [ %mx_j, %li_next ]
  %li_d = icmp sgt i64 %li, %li1
  br i1 %li_d, label %done, label %lj_init

lj_init:
  %li_sh = shl i64 %li, 8
  %fx_rel = shl i64 %li, 3
  %fx_base = add i64 %lx_base, %fx_rel
  %fx_hi = add i64 %fx_base, 7
  %vx0_g = call i64 @nvdb_max_i64(i64 %bx0, i64 %fx_base)
  %vx1_g = call i64 @nvdb_min_i64(i64 %bx1, i64 %fx_hi)
  %vx0 = sub i64 %vx0_g, %fx_base
  %vx1 = sub i64 %vx1_g, %fx_base
  br label %lj_loop

lj_loop:
  %lj = phi i64 [ %lj0, %lj_init ], [ %lj_n, %lj_next ]
  %mx_j = phi float [ %mx_i, %lj_init ], [ %mx_k, %lj_next ]
  %lj_d = icmp sgt i64 %lj, %lj1
  br i1 %lj_d, label %li_next, label %lk_init

lk_init:
  %lj_sh = shl i64 %lj, 4
  %lij = or i64 %li_sh, %lj_sh
  %fy_rel = shl i64 %lj, 3
  %fy_base = add i64 %ly_base, %fy_rel
  %fy_hi = add i64 %fy_base, 7
  %vy0_g = call i64 @nvdb_max_i64(i64 %by0, i64 %fy_base)
  %vy1_g = call i64 @nvdb_min_i64(i64 %by1, i64 %fy_hi)
  %vy0 = sub i64 %vy0_g, %fy_base
  %vy1 = sub i64 %vy1_g, %fy_base
  br label %lk_loop

lk_loop:
  %lk = phi i64 [ %lk0, %lk_init ], [ %lk_n, %lk_merge ]
  %mx_k = phi float [ %mx_j, %lk_init ], [ %mx_kn, %lk_merge ]
  %lk_d = icmp sgt i64 %lk, %lk1
  br i1 %lk_d, label %lj_next, label %lk_step

lk_step:
  %ln = or i64 %lij, %lk
  %lm_w = lshr i64 %ln, 6
  %lm_b = and i64 %ln, 63
  %lm_wb = shl i64 %lm_w, 3
  %lm_off = add i64 %cm_base, %lm_wb
  %lm_p = getelementptr i8, ptr %data, i64 %lm_off
  %lm_word = load i64, ptr %lm_p, align 1
  %lm_bit = lshr i64 %lm_word, %lm_b
  %lm_on = and i64 %lm_bit, 1
  %has_lf = icmp ne i64 %lm_on, 0
  %lt_idx = shl i64 %ln, 3
  %lt_off = add i64 %tb_base, %lt_idx
  %lt_p = getelementptr i8, ptr %data, i64 %lt_off
  br i1 %has_lf, label %lk_child, label %lk_tile

lk_tile:
  %lv = load float, ptr %lt_p, align 1
  %mx_t = call float @llvm.maxnum.f32(float %mx_k, float %lv)
  br label %lk_merge

lk_child:
  %lf_rel = load i64, ptr %lt_p, align 1
  %lf_node = add i64 %l_node, %lf_rel
  %lf_ge = icmp uge i64 %lf_node, 672
  %lf_le = icmp ule i64 %lf_node, %lf_max_off
  %lf_ok0 = and i1 %lf_dsz_ok, %lf_ge
  %lf_ok = and i1 %lf_ok0, %lf_le
  br i1 %lf_ok, label %lk_leaf, label %lk_bad

lk_bad:
  %mx_b = call float @llvm.maxnum.f32(float %mx_k, float %bg_pos)
  br label %lk_merge

lk_leaf:
  %fz_rel = shl i64 %lk, 3
  %fz_base = add i64 %lz_base, %fz_rel
  %fz_hi = add i64 %fz_base, 7
  %vz0_g = call i64 @nvdb_max_i64(i64 %bz0, i64 %fz_base)
  %vz1_g = call i64 @nvdb_min_i64(i64 %bz1, i64 %fz_hi)
  %vz0 = sub i64 %vz0_g, %fz_base
  %vz1 = sub i64 %vz1_g, %fz_base
  %mx_lf = call float @nvdb_leaf_box_max(ptr %data, i64 %lf_node, i64 %vx0, i64 %vx1, i64 %vy0, i64 %vy1, i64 %vz0, i64 %vz1, i1 %has_minmax, float %bg_pos, float %mx_k)
  br label %lk_merge

lk_merge:
  %mx_kn = phi float [ %mx_t, %lk_tile ], [ %mx_b, %lk_bad ], [ %mx_lf, %lk_leaf ]
  %lk_n = add i64 %lk, 1
  br label %lk_loop

lj_next:
  %lj_n = add i64 %lj, 1
  br label %lj_loop

li_next:
  %li_n = add i64 %li, 1
  br label %li_loop

done:
  ret float %mx_i
}

define internal float @nvdb_upper_box_max(ptr noalias readonly captures(none) %data, i64 %dsz, i64 %u_node, i64 %ux, i64 %uy, i64 %uz, i64 %bx0, i64 %by0, i64 %bz0, i64 %bx1, i64 %by1, i64 %bz1, i1 %has_minmax, float %bg_pos, float %cur_max) nounwind memory(argmem: read) {
entry:
  %ux_hi = add i64 %ux, 4095
  %uy_hi = add i64 %uy, 4095
  %uz_hi = add i64 %uz, 4095
  %cx0 = call i64 @nvdb_max_i64(i64 %bx0, i64 %ux)
  %cx1 = call i64 @nvdb_min_i64(i64 %bx1, i64 %ux_hi)
  %cy0 = call i64 @nvdb_max_i64(i64 %by0, i64 %uy)
  %cy1 = call i64 @nvdb_min_i64(i64 %by1, i64 %uy_hi)
  %cz0 = call i64 @nvdb_max_i64(i64 %bz0, i64 %uz)
  %cz1 = call i64 @nvdb_min_i64(i64 %bz1, i64 %uz_hi)
  br i1 %has_minmax, label %chk_um, label %prep_loops

chk_um:
  ; UpperData::mFlags at offset 24, mMaximum at offset 8228
  %uf_off = add i64 %u_node, 24
  %uf_p = getelementptr i8, ptr %data, i64 %uf_off
  %uf64 = load i64, ptr %uf_p, align 1
  %u_act = and i64 %uf64, 2
  %u_has_act = icmp ne i64 %u_act, 0
  br i1 %u_has_act, label %chk_umax, label %prep_loops

chk_umax:
  %umax_off = add i64 %u_node, 8228
  %umax_p = getelementptr i8, ptr %data, i64 %umax_off
  %u_mx = load float, ptr %umax_p, align 1
  %u_hi = call float @llvm.maxnum.f32(float %u_mx, float %bg_pos)
  %u_prune = fcmp ole float %u_hi, %cur_max
  br i1 %u_prune, label %ret_cur, label %chk_ufull

chk_ufull:
  %fc0 = icmp eq i64 %cx0, %ux
  %fc1 = icmp eq i64 %cx1, %ux_hi
  %fc2 = icmp eq i64 %cy0, %uy
  %fc3 = icmp eq i64 %cy1, %uy_hi
  %fc4 = icmp eq i64 %cz0, %uz
  %fc5 = icmp eq i64 %cz1, %uz_hi
  %fca = and i1 %fc0, %fc1
  %fcb = and i1 %fc2, %fc3
  %fcc = and i1 %fc4, %fc5
  %fcab = and i1 %fca, %fcb
  %ufull = and i1 %fcab, %fcc
  br i1 %ufull, label %ret_uhi, label %prep_loops

ret_cur:
  ret float %cur_max

ret_uhi:
  %uhi_f = call float @llvm.maxnum.f32(float %cur_max, float %u_hi)
  ret float %uhi_f

prep_loops:
  %rx0 = sub i64 %cx0, %ux
  %rx1 = sub i64 %cx1, %ux
  %ry0 = sub i64 %cy0, %uy
  %ry1 = sub i64 %cy1, %uy
  %rz0 = sub i64 %cz0, %uz
  %rz1 = sub i64 %cz1, %uz
  %ui0 = lshr i64 %rx0, 7
  %ui1 = lshr i64 %rx1, 7
  %uj0 = lshr i64 %ry0, 7
  %uj1 = lshr i64 %ry1, 7
  %uk0 = lshr i64 %rz0, 7
  %uk1 = lshr i64 %rz1, 7
  %lo_dsz_ok = icmp sge i64 %dsz, 33856
  %lo_max_off = sub i64 %dsz, 33856
  %cm_base = add i64 %u_node, 4128
  %tb_base = add i64 %u_node, 8256
  br label %ui_loop

ui_loop:
  %ui = phi i64 [ %ui0, %prep_loops ], [ %ui_n, %ui_next ]
  %mx_i = phi float [ %cur_max, %prep_loops ], [ %mx_j, %ui_next ]
  %ui_d = icmp sgt i64 %ui, %ui1
  br i1 %ui_d, label %done, label %uj_init

uj_init:
  %ui_sh = shl i64 %ui, 10
  %lx_rel = shl i64 %ui, 7
  %lx_base = add i64 %ux, %lx_rel
  br label %uj_loop

uj_loop:
  %uj = phi i64 [ %uj0, %uj_init ], [ %uj_n, %uj_next ]
  %mx_j = phi float [ %mx_i, %uj_init ], [ %mx_k, %uj_next ]
  %uj_d = icmp sgt i64 %uj, %uj1
  br i1 %uj_d, label %ui_next, label %uk_init

uk_init:
  %uj_sh = shl i64 %uj, 5
  %uij = or i64 %ui_sh, %uj_sh
  %ly_rel = shl i64 %uj, 7
  %ly_base = add i64 %uy, %ly_rel
  br label %uk_loop

uk_loop:
  %uk = phi i64 [ %uk0, %uk_init ], [ %uk_n, %uk_merge ]
  %mx_k = phi float [ %mx_j, %uk_init ], [ %mx_kn, %uk_merge ]
  %uk_d = icmp sgt i64 %uk, %uk1
  br i1 %uk_d, label %uj_next, label %uk_step

uk_step:
  %un = or i64 %uij, %uk
  %um_w = lshr i64 %un, 6
  %um_b = and i64 %un, 63
  %um_wb = shl i64 %um_w, 3
  %um_off = add i64 %cm_base, %um_wb
  %um_p = getelementptr i8, ptr %data, i64 %um_off
  %um_word = load i64, ptr %um_p, align 1
  %um_bit = lshr i64 %um_word, %um_b
  %um_on = and i64 %um_bit, 1
  %has_lo = icmp ne i64 %um_on, 0
  %ut_idx = shl i64 %un, 3
  %ut_off = add i64 %tb_base, %ut_idx
  %ut_p = getelementptr i8, ptr %data, i64 %ut_off
  br i1 %has_lo, label %uk_child, label %uk_tile

uk_tile:
  %uv = load float, ptr %ut_p, align 1
  %mx_t = call float @llvm.maxnum.f32(float %mx_k, float %uv)
  br label %uk_merge

uk_child:
  %l_rel = load i64, ptr %ut_p, align 1
  %l_node = add i64 %u_node, %l_rel
  %l_ge = icmp uge i64 %l_node, 672
  %l_le = icmp ule i64 %l_node, %lo_max_off
  %l_ok0 = and i1 %lo_dsz_ok, %l_ge
  %l_ok = and i1 %l_ok0, %l_le
  br i1 %l_ok, label %uk_lower, label %uk_bad

uk_bad:
  %mx_b = call float @llvm.maxnum.f32(float %mx_k, float %bg_pos)
  br label %uk_merge

uk_lower:
  %lz_rel = shl i64 %uk, 7
  %lz_base = add i64 %uz, %lz_rel
  %mx_lo = call float @nvdb_lower_box_max(ptr %data, i64 %dsz, i64 %l_node, i64 %lx_base, i64 %ly_base, i64 %lz_base, i64 %bx0, i64 %by0, i64 %bz0, i64 %bx1, i64 %by1, i64 %bz1, i1 %has_minmax, float %bg_pos, float %mx_k)
  br label %uk_merge

uk_merge:
  %mx_kn = phi float [ %mx_t, %uk_tile ], [ %mx_b, %uk_bad ], [ %mx_lo, %uk_lower ]
  %uk_n = add i64 %uk, 1
  br label %uk_loop

uj_next:
  %uj_n = add i64 %uj, 1
  br label %uj_loop

ui_next:
  %ui_n = add i64 %ui, 1
  br label %ui_loop

done:
  ret float %mx_i
}

define dso_local float @pbrt_nanovdb_bbox_max(ptr %grid, ptr %acc, i32 %x0, i32 %y0, i32 %z0, i32 %x1, i32 %y1, i32 %z1) nounwind {
entry:
  %gn = icmp eq ptr %grid, null
  %ex = icmp sgt i32 %x0, %x1
  %ey = icmp sgt i32 %y0, %y1
  %ez = icmp sgt i32 %z0, %z1
  %e0 = or i1 %gn, %ex
  %e1 = or i1 %ey, %ez
  %bad = or i1 %e0, %e1
  br i1 %bad, label %ret0, label %ld_grid

ret0:
  ret float 0.0

ld_grid:
  %dp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %dsp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 1
  %rop = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 2
  %gtp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 3
  %bgp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 6
  %htp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 10
  %hmp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 11
  %data = load ptr, ptr %dp, align 8
  %dsz = load i64, ptr %dsp, align 8
  %ro = load i64, ptr %rop, align 8
  %gtype = load i32, ptr %gtp, align 4
  %bg = load float, ptr %bgp, align 4
  %htbl = load ptr, ptr %htp, align 8
  %hmask32 = load i32, ptr %hmp, align 4
  %ok_d = icmp ne ptr %data, null
  %ok_t = icmp eq i32 %gtype, 1
  %ok = and i1 %ok_d, %ok_t
  br i1 %ok, label %chk_ht, label %ret0

chk_ht:
  %bg_pos = call float @llvm.maxnum.f32(float 0.0, float %bg)
  %ht_null = icmp eq ptr %htbl, null
  br i1 %ht_null, label %ret_bg_only, label %prep_root

ret_bg_only:
  ret float %bg_pos

prep_root:
  ; GridData::mFlags at offset 20 (bit 2 == GridFlags::HasMinMax)
  %gf_p = getelementptr i8, ptr %data, i64 20
  %gf32 = load i32, ptr %gf_p, align 1
  %gf_mm = and i32 %gf32, 4
  %has_minmax = icmp ne i32 %gf_mm, 0

  %bx0 = sext i32 %x0 to i64
  %by0 = sext i32 %y0 to i64
  %bz0 = sext i32 %z0 to i64
  %bx1 = sext i32 %x1 to i64
  %by1 = sext i32 %y1 to i64
  %bz1 = sext i32 %z1 to i64
  %ux0 = and i64 %bx0, -4096
  %ux1 = and i64 %bx1, -4096
  %uy0 = and i64 %by0, -4096
  %uy1 = and i64 %by1, -4096
  %uz0 = and i64 %bz0, -4096
  %uz1 = and i64 %bz1, -4096
  %hmask = zext i32 %hmask32 to i64
  %u_dsz_ok = icmp sge i64 %dsz, 270400
  %u_max_off = sub i64 %dsz, 270400
  %has_acc = icmp ne ptr %acc, null
  br label %ux_loop

ux_loop:
  %ux = phi i64 [ %ux0, %prep_root ], [ %ux_n, %ux_next ]
  %mx_x = phi float [ 0.0, %prep_root ], [ %mx_y, %ux_next ]
  %ux_d = icmp sgt i64 %ux, %ux1
  br i1 %ux_d, label %done, label %uy_init

uy_init:
  %ux32 = trunc i64 %ux to i32
  %is_sh = lshr i32 %ux32, 12
  %is64 = zext i32 %is_sh to i64
  %rkey_x = shl i64 %is64, 42
  br label %uy_loop

uy_loop:
  %uy = phi i64 [ %uy0, %uy_init ], [ %uy_n, %uy_next ]
  %mx_y = phi float [ %mx_x, %uy_init ], [ %mx_z, %uy_next ]
  %uy_d = icmp sgt i64 %uy, %uy1
  br i1 %uy_d, label %ux_next, label %uz_init

uz_init:
  %uy32 = trunc i64 %uy to i32
  %js_sh = lshr i32 %uy32, 12
  %js64 = zext i32 %js_sh to i64
  %rkey_y = shl i64 %js64, 21
  %rkey_xy = or i64 %rkey_x, %rkey_y
  br label %uz_loop

uz_loop:
  %uz = phi i64 [ %uz0, %uz_init ], [ %uz_n, %uz_merge ]
  %mx_z = phi float [ %mx_y, %uz_init ], [ %mx_zn, %uz_merge ]
  %uz_d = icmp sgt i64 %uz, %uz1
  br i1 %uz_d, label %uy_next, label %uz_chk_acc

uz_chk_acc:
  %uz32 = trunc i64 %uz to i32
  br i1 %has_acc, label %acc_try, label %do_rhash

acc_try:
  %a7 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 7
  %a8 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 8
  %a9 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 9
  %c_ux = load i32, ptr %a7, align 4
  %c_uy = load i32, ptr %a8, align 4
  %c_uz = load i32, ptr %a9, align 4
  %ad0 = xor i32 %ux32, %c_ux
  %ad1 = xor i32 %uy32, %c_uy
  %ad2 = xor i32 %uz32, %c_uz
  %ad01 = or i32 %ad0, %ad1
  %ad = or i32 %ad01, %ad2
  %a_hit = icmp eq i32 %ad, 0
  br i1 %a_hit, label %acc_hit, label %do_rhash

acc_hit:
  %a13 = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 13
  %u_cached = load i64, ptr %a13, align 8
  br label %call_upper

do_rhash:
  %ks_sh = lshr i32 %uz32, 12
  %ks64 = zext i32 %ks_sh to i64
  %rkey = or i64 %rkey_xy, %ks64
  %hv = call i64 @nvdb_hash_key(i64 %rkey)
  %sl0 = and i64 %hv, %hmask
  br label %rprobe

rprobe:
  %sl = phi i64 [ %sl0, %do_rhash ], [ %sl_n, %rprobe_next ]
  %sp_k = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 0
  %sp_v = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 1
  %sp_o = getelementptr %struct.NanoRootSlot, ptr %htbl, i64 %sl, i32 2
  %occ = load i32, ptr %sp_o, align 4
  %is_emp = icmp eq i32 %occ, 0
  br i1 %is_emp, label %r_miss, label %rprobe_chk

rprobe_chk:
  %ek = load i64, ptr %sp_k, align 8
  %eq = icmp eq i64 %ek, %rkey
  br i1 %eq, label %r_hit, label %rprobe_next

rprobe_next:
  %sl1 = add i64 %sl, 1
  %sl_n = and i64 %sl1, %hmask
  br label %rprobe

r_miss:
  %mx_rm = call float @llvm.maxnum.f32(float %mx_z, float %bg_pos)
  br label %uz_merge

r_hit:
  %tidx32 = load i32, ptr %sp_v, align 4
  %tidx = zext i32 %tidx32 to i64
  %t_rel0 = shl i64 %tidx, 5
  %t_rel = add i64 64, %t_rel0
  %t_off = add i64 %ro, %t_rel
  %ch_off = add i64 %t_off, 8
  %ch_p = getelementptr i8, ptr %data, i64 %ch_off
  %child = load i64, ptr %ch_p, align 1
  %is_rtile = icmp eq i64 %child, 0
  br i1 %is_rtile, label %r_tile, label %r_upper

r_tile:
  %tv_off = add i64 %t_off, 20
  %tv_p = getelementptr i8, ptr %data, i64 %tv_off
  %tv = load float, ptr %tv_p, align 1
  %mx_rt = call float @llvm.maxnum.f32(float %mx_z, float %tv)
  br label %uz_merge

r_upper:
  %u_new = add i64 %ro, %child
  %u_ge = icmp uge i64 %u_new, 672
  %u_le = icmp ule i64 %u_new, %u_max_off
  %u_ok0 = and i1 %u_dsz_ok, %u_ge
  %u_ok = and i1 %u_ok0, %u_le
  br i1 %u_ok, label %r_st_acc, label %r_miss

r_st_acc:
  br i1 %has_acc, label %do_st_acc, label %call_upper

do_st_acc:
  %a7s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 7
  %a8s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 8
  %a9s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 9
  %a13s = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 13
  store i64 %u_new, ptr %a13s, align 8
  store i32 %ux32, ptr %a7s, align 4
  store i32 %uy32, ptr %a8s, align 4
  store i32 %uz32, ptr %a9s, align 4
  br label %call_upper

call_upper:
  %u_node = phi i64 [ %u_cached, %acc_hit ], [ %u_new, %r_st_acc ], [ %u_new, %do_st_acc ]
  %mx_up = call float @nvdb_upper_box_max(ptr %data, i64 %dsz, i64 %u_node, i64 %ux, i64 %uy, i64 %uz, i64 %bx0, i64 %by0, i64 %bz0, i64 %bx1, i64 %by1, i64 %bz1, i1 %has_minmax, float %bg_pos, float %mx_z)
  br label %uz_merge

uz_merge:
  %mx_zn = phi float [ %mx_rm, %r_miss ], [ %mx_rt, %r_tile ], [ %mx_up, %call_upper ]
  %uz_n = add i64 %uz, 4096
  br label %uz_loop

uy_next:
  %uy_n = add i64 %uy, 4096
  br label %uy_loop

ux_next:
  %ux_n = add i64 %ux, 4096
  br label %ux_loop

done:
  ret float %mx_x
}

; ============================================================================
; Trilinear Sampling (Exact NanoVDB SampleFromVoxels<FloatTree, 1, false>)
; with Same-Leaf / Constant-Tile Single-Probe Fast Path (67%+ of samples)
; ============================================================================

define internal float @nvdb_lerp(float %a, float %b, float %w) nounwind memory(none) alwaysinline {
entry:
  %d = fsub float %b, %a
  %r = call float @llvm.fmuladd.f32(float %w, float %d, float %a)
  ret float %r
}

; Cold 2-axis / 3-axis leaf-edge/corner trilinear fallback (~4.3% of lookups)
define internal preserve_allcc float @nvdb_trilinear_multi_slow(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, i32 %ci, i32 %cj, i32 %ck, float %ux, float %uy, float %uz) nounwind cold noinline {
entry:
  %ci1 = add i32 %ci, 1
  %cj1 = add i32 %cj, 1
  %ck1 = add i32 %ck, 1

  %v000 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci, i32 %cj, i32 %ck)
  %v001 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci, i32 %cj, i32 %ck1)
  %vy0 = call float @nvdb_lerp(float %v000, float %v001, float %uz)

  %v011 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci, i32 %cj1, i32 %ck1)
  %v010 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci, i32 %cj1, i32 %ck)
  %vy1 = call float @nvdb_lerp(float %v010, float %v011, float %uz)

  %vx0 = call float @nvdb_lerp(float %vy0, float %vy1, float %uy)

  %v110 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci1, i32 %cj1, i32 %ck)
  %v111 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci1, i32 %cj1, i32 %ck1)
  %vy1_b = call float @nvdb_lerp(float %v110, float %v111, float %uz)

  %v101 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci1, i32 %cj, i32 %ck1)
  %v100 = call float @nvdb_voxel_checked(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci1, i32 %cj, i32 %ck)
  %vy0_b = call float @nvdb_lerp(float %v100, float %v101, float %uz)

  %vx1 = call float @nvdb_lerp(float %vy0_b, float %vy1_b, float %uy)

  %res = call float @nvdb_lerp(float %vx0, float %vx1, float %ux)
  ret float %res
}

; Cold 1-axis / multi-axis leaf-boundary trilinear handler (all args in registers via SIMD vectors!)
define internal preserve_allcc float @nvdb_trilinear_boundary_slow(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, <4 x i32> %vi, <4 x i32> %vl, <4 x float> %vu) nounwind cold noinline {
entry:
  %ci = extractelement <4 x i32> %vi, i32 0
  %cj = extractelement <4 x i32> %vi, i32 1
  %ck = extractelement <4 x i32> %vi, i32 2
  %lx = extractelement <4 x i32> %vl, i32 0
  %ly = extractelement <4 x i32> %vl, i32 1
  %lz = extractelement <4 x i32> %vl, i32 2
  %ux = extractelement <4 x float> %vu, i32 0
  %uy = extractelement <4 x float> %vu, i32 1
  %uz = extractelement <4 x float> %vu, i32 2
  %x7 = icmp eq i32 %lx, 7
  %y7 = icmp eq i32 %ly, 7
  %z7 = icmp eq i32 %lz, 7
  %bx = zext i1 %x7 to i32
  %by = zext i1 %y7 to i32
  %bz = zext i1 %z7 to i32
  %c_xy = add nuw nsw i32 %bx, %by
  %c_all = add nuw nsw i32 %c_xy, %bz
  %is_1ax = icmp eq i32 %c_all, 1
  br i1 %is_1ax, label %fast_2leaf, label %multi_slow

; 1-axis leaf boundary fast path: at most 2 leaf probes total (zero leaf-cache thrashing!)
fast_2leaf:
  %pr0 = call %struct.NanoLeafVals @nvdb_probe_leaf_inline(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci, i32 %cj, i32 %ck)
  %ni = add i32 %ci, %bx
  %nj = add i32 %cj, %by
  %nk = add i32 %ck, %bz
  %pr1 = call %struct.NanoLeafVals @nvdb_probe_leaf_inline(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ni, i32 %nj, i32 %nk)
  %vb0 = extractvalue %struct.NanoLeafVals %pr0, 0
  %c0 = extractvalue %struct.NanoLeafVals %pr0, 1
  %vb1 = extractvalue %struct.NanoLeafVals %pr1, 0
  %c1 = extractvalue %struct.NanoLeafVals %pr1, 1
  %n0 = icmp eq ptr %vb0, null
  %n1 = icmp eq ptr %vb1, null
  %both_c = and i1 %n0, %n1
  br i1 %both_c, label %c2_const, label %c2_dispatch

c2_const:
  %w_yz = select i1 %y7, float %uy, float %uz
  %w_2c = select i1 %x7, float %ux, float %w_yz
  %d_2c = fsub float %c1, %c0
  %r_2c = call float @llvm.fmuladd.f32(float %w_2c, float %d_2c, float %c0)
  ret float %r_2c

c2_dispatch:
  br i1 %x7, label %c2_x, label %c2_chk_y
c2_chk_y:
  br i1 %y7, label %c2_y, label %c2_z

c2_x:
  %ly3_x = shl i32 %ly, 3
  %lyz_x = or i32 %ly3_x, %lz
  br i1 %n0, label %c2_x0_c, label %c2_x0_l
c2_x0_c:
  %s0_x = insertelement <4 x float> poison, float %c0, i32 0
  %vx0_xc = shufflevector <4 x float> %s0_x, <4 x float> poison, <4 x i32> zeroinitializer
  br label %c2_x1_chk
c2_x0_l:
  %idx0_x = or i32 448, %lyz_x
  %idx0_x64 = zext i32 %idx0_x to i64
  %bp0_x = getelementptr float, ptr %vb0, i64 %idx0_x64
  %p01_x = getelementptr float, ptr %bp0_x, i64 8
  %q00_x = load <2 x float>, ptr %bp0_x, align 1
  %q01_x = load <2 x float>, ptr %p01_x, align 1
  %vx0_xl = shufflevector <2 x float> %q00_x, <2 x float> %q01_x, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  br label %c2_x1_chk
c2_x1_chk:
  %vx0_x = phi <4 x float> [ %vx0_xc, %c2_x0_c ], [ %vx0_xl, %c2_x0_l ]
  br i1 %n1, label %c2_x1_c, label %c2_x1_l
c2_x1_c:
  %s1_x = insertelement <4 x float> poison, float %c1, i32 0
  %vx1_xc = shufflevector <4 x float> %s1_x, <4 x float> poison, <4 x i32> zeroinitializer
  br label %c2_x_done
c2_x1_l:
  %lyz_x64 = zext i32 %lyz_x to i64
  %bp1_x = getelementptr float, ptr %vb1, i64 %lyz_x64
  %p11_x = getelementptr float, ptr %bp1_x, i64 8
  %q10_x = load <2 x float>, ptr %bp1_x, align 1
  %q11_x = load <2 x float>, ptr %p11_x, align 1
  %vx1_xl = shufflevector <2 x float> %q10_x, <2 x float> %q11_x, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  br label %c2_x_done
c2_x_done:
  %vx1_x = phi <4 x float> [ %vx1_xc, %c2_x1_c ], [ %vx1_xl, %c2_x1_l ]
  br label %tri_simd

c2_y:
  %lx6_y = shl i32 %lx, 6
  %lxz_y = or i32 %lx6_y, %lz
  br i1 %n0, label %c2_y0_c, label %c2_y0_l
c2_y0_c:
  %s0_y = insertelement <2 x float> poison, float %c0, i32 0
  %q0_yc = shufflevector <2 x float> %s0_y, <2 x float> poison, <2 x i32> zeroinitializer
  br label %c2_y1_chk
c2_y0_l:
  %idx0_y = or i32 %lxz_y, 56
  %idx0_y64 = zext i32 %idx0_y to i64
  %bp0_y = getelementptr float, ptr %vb0, i64 %idx0_y64
  %p10_y = getelementptr float, ptr %bp0_y, i64 64
  %q00_yl = load <2 x float>, ptr %bp0_y, align 1
  %q10_yl = load <2 x float>, ptr %p10_y, align 1
  br label %c2_y1_chk
c2_y1_chk:
  %q00_y = phi <2 x float> [ %q0_yc, %c2_y0_c ], [ %q00_yl, %c2_y0_l ]
  %q10_y = phi <2 x float> [ %q0_yc, %c2_y0_c ], [ %q10_yl, %c2_y0_l ]
  br i1 %n1, label %c2_y1_c, label %c2_y1_l
c2_y1_c:
  %s1_y = insertelement <2 x float> poison, float %c1, i32 0
  %q1_yc = shufflevector <2 x float> %s1_y, <2 x float> poison, <2 x i32> zeroinitializer
  br label %c2_y_done
c2_y1_l:
  %lxz_y64 = zext i32 %lxz_y to i64
  %bp1_y = getelementptr float, ptr %vb1, i64 %lxz_y64
  %p11_y = getelementptr float, ptr %bp1_y, i64 64
  %q01_yl = load <2 x float>, ptr %bp1_y, align 1
  %q11_yl = load <2 x float>, ptr %p11_y, align 1
  br label %c2_y_done
c2_y_done:
  %q01_y = phi <2 x float> [ %q1_yc, %c2_y1_c ], [ %q01_yl, %c2_y1_l ]
  %q11_y = phi <2 x float> [ %q1_yc, %c2_y1_c ], [ %q11_yl, %c2_y1_l ]
  %vx0_y = shufflevector <2 x float> %q00_y, <2 x float> %q01_y, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %vx1_y = shufflevector <2 x float> %q10_y, <2 x float> %q11_y, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  br label %tri_simd

c2_z:
  %lx6_z = shl i32 %lx, 6
  %ly3_z = shl i32 %ly, 3
  %lxy_z = or i32 %lx6_z, %ly3_z
  br i1 %n0, label %c2_z0_c, label %c2_z0_l
c2_z0_c:
  br label %c2_z1_chk
c2_z0_l:
  %idx0_z = or i32 %lxy_z, 7
  %idx0_z64 = zext i32 %idx0_z to i64
  %bp0_z = getelementptr float, ptr %vb0, i64 %idx0_z64
  %p0_z01 = getelementptr float, ptr %bp0_z, i64 8
  %p0_z10 = getelementptr float, ptr %bp0_z, i64 64
  %p0_z11 = getelementptr float, ptr %bp0_z, i64 72
  %z0_00l = load float, ptr %bp0_z, align 1
  %z0_01l = load float, ptr %p0_z01, align 1
  %z0_10l = load float, ptr %p0_z10, align 1
  %z0_11l = load float, ptr %p0_z11, align 1
  br label %c2_z1_chk
c2_z1_chk:
  %z0_00 = phi float [ %c0, %c2_z0_c ], [ %z0_00l, %c2_z0_l ]
  %z0_01 = phi float [ %c0, %c2_z0_c ], [ %z0_01l, %c2_z0_l ]
  %z0_10 = phi float [ %c0, %c2_z0_c ], [ %z0_10l, %c2_z0_l ]
  %z0_11 = phi float [ %c0, %c2_z0_c ], [ %z0_11l, %c2_z0_l ]
  br i1 %n1, label %c2_z1_c, label %c2_z1_l
c2_z1_c:
  br label %c2_z_done
c2_z1_l:
  %lxy_z64 = zext i32 %lxy_z to i64
  %bp1_z = getelementptr float, ptr %vb1, i64 %lxy_z64
  %p1_z01 = getelementptr float, ptr %bp1_z, i64 8
  %p1_z10 = getelementptr float, ptr %bp1_z, i64 64
  %p1_z11 = getelementptr float, ptr %bp1_z, i64 72
  %z1_00l = load float, ptr %bp1_z, align 1
  %z1_01l = load float, ptr %p1_z01, align 1
  %z1_10l = load float, ptr %p1_z10, align 1
  %z1_11l = load float, ptr %p1_z11, align 1
  br label %c2_z_done
c2_z_done:
  %z1_00 = phi float [ %c1, %c2_z1_c ], [ %z1_00l, %c2_z1_l ]
  %z1_01 = phi float [ %c1, %c2_z1_c ], [ %z1_01l, %c2_z1_l ]
  %z1_10 = phi float [ %c1, %c2_z1_c ], [ %z1_10l, %c2_z1_l ]
  %z1_11 = phi float [ %c1, %c2_z1_c ], [ %z1_11l, %c2_z1_l ]
  %vz0_a = insertelement <4 x float> poison, float %z0_00, i32 0
  %vz0_b = insertelement <4 x float> %vz0_a, float %z1_00, i32 1
  %vz0_c = insertelement <4 x float> %vz0_b, float %z0_01, i32 2
  %vx0_z = insertelement <4 x float> %vz0_c, float %z1_01, i32 3
  %vz1_a = insertelement <4 x float> poison, float %z0_10, i32 0
  %vz1_b = insertelement <4 x float> %vz1_a, float %z1_10, i32 1
  %vz1_c = insertelement <4 x float> %vz1_b, float %z0_11, i32 2
  %vx1_z = insertelement <4 x float> %vz1_c, float %z1_11, i32 3
  br label %tri_simd

tri_simd:
  %vx0_4 = phi <4 x float> [ %vx0_x, %c2_x_done ], [ %vx0_y, %c2_y_done ], [ %vx0_z, %c2_z_done ]
  %vx1_4 = phi <4 x float> [ %vx1_x, %c2_x_done ], [ %vx1_y, %c2_y_done ], [ %vx1_z, %c2_z_done ]

  %ux0 = insertelement <4 x float> poison, float %ux, i32 0
  %vux = shufflevector <4 x float> %ux0, <4 x float> poison, <4 x i32> zeroinitializer
  %dx4 = fsub <4 x float> %vx1_4, %vx0_4
  %fx4 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vux, <4 x float> %dx4, <4 x float> %vx0_4)

  %cy0 = shufflevector <4 x float> %fx4, <4 x float> poison, <2 x i32> <i32 0, i32 1>
  %cy1 = shufflevector <4 x float> %fx4, <4 x float> poison, <2 x i32> <i32 2, i32 3>
  %uy0 = insertelement <2 x float> poison, float %uy, i32 0
  %vuy = shufflevector <2 x float> %uy0, <2 x float> poison, <2 x i32> zeroinitializer
  %dy2 = fsub <2 x float> %cy1, %cy0
  %fy2 = call <2 x float> @llvm.fmuladd.v2f32(<2 x float> %vuy, <2 x float> %dy2, <2 x float> %cy0)

  %cz0 = extractelement <2 x float> %fy2, i32 0
  %cz1 = extractelement <2 x float> %fy2, i32 1
  %dz1 = fsub float %cz1, %cz0
  %fres = call float @llvm.fmuladd.f32(float %uz, float %dz1, float %cz0)
  ret float %fres

multi_slow:
  %mres = call preserve_allcc float @nvdb_trilinear_multi_slow(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci, i32 %cj, i32 %ck, float %ux, float %uy, float %uz)
  ret float %mres
}

; Lean alwaysinline <4 x float> trilinear sampler for pre-validated (acc, grid, data, dsz) callers.
; Caller passes vxyz = {x, y, z, 0.0} directly in an XMM register (zero scalar-to-vector packing per step!).
; Single combined SIMD interior check ((lx < 7) & (ly < 7) & (lz < 7)), vectorized <4 x i32>
; leaf key compare + direct leaf pointer cache hit, and cold noinline boundary/miss helpers.
define dso_local float @pbrt_nanovdb_sample_trilinear_fast_v4(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, <4 x float> %vxyz) nounwind alwaysinline {
entry:
  ; Vectorized floor + finite/range guard: single vroundps + vandps + vcmpps + vmovmskps
  %vf = call <4 x float> @llvm.floor.v4f32(<4 x float> %vxyz)
  %vabs = call <4 x float> @llvm.fabs.v4f32(<4 x float> %vf)
  %vok = fcmp ole <4 x float> %vabs, <float 0x41DFFFFFE0000000, float 0x41DFFFFFE0000000, float 0x41DFFFFFE0000000, float 0x41DFFFFFE0000000>
  %vok_bits = bitcast <4 x i1> %vok to i4
  %ok_xyz0 = icmp eq i4 %vok_bits, -1
  %ok_xyz = call i1 @llvm.expect.i1(i1 %ok_xyz0, i1 true)
  br i1 %ok_xyz, label %do_tri, label %do_bg_fb

do_bg_fb:
  %bgp_fb = getelementptr inbounds %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 6
  %bgv_fb = load float, ptr %bgp_fb, align 4
  ret float %bgv_fb

do_tri:
  %vu = fsub contract nsz <4 x float> %vxyz, %vf
  %vi = fptosi <4 x float> %vf to <4 x i32>
  %vl = and <4 x i32> %vi, <i32 7, i32 7, i32 7, i32 0>

  ; Single combined interior check: none of (lx, ly, lz) == 7 (67%+ of lookups!)
  %v7 = icmp eq <4 x i32> %vl, <i32 7, i32 7, i32 7, i32 7>
  %v7_bits = bitcast <4 x i1> %v7 to i4
  %is_in0 = icmp eq i4 %v7_bits, 0
  %is_in = call i1 @llvm.expect.i1(i1 %is_in0, i1 true)
  br i1 %is_in, label %fast_leaf, label %boundary_slow

fast_leaf:
  ; Vectorized <4 x i32> leaf key compare (reads fields 1..4 at offset 8, masks lane 3)
  %vlk = and <4 x i32> %vi, <i32 -8, i32 -8, i32 -8, i32 0>
  %a1 = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 1
  %vc_raw = load <4 x i32>, ptr %a1, align 8
  %veq = icmp eq <4 x i32> %vlk, %vc_raw
  %veq_b = bitcast <4 x i1> %veq to i4
  %veq_3 = and i4 %veq_b, 7
  %l_hit0 = icmp eq i4 %veq_3, 7
  %l_hit = call i1 @llvm.expect.i1(i1 %l_hit0, i1 true)
  br i1 %l_hit, label %leaf_hit, label %leaf_miss

leaf_hit:
  %a11 = getelementptr inbounds %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 11
  %vb_hit = load ptr, ptr %a11, align 8
  br label %fast_interp

leaf_miss:
  %ci_m = extractelement <4 x i32> %vi, i32 0
  %cj_m = extractelement <4 x i32> %vi, i32 1
  %ck_m = extractelement <4 x i32> %vi, i32 2
  %lkx = extractelement <4 x i32> %vlk, i32 0
  %lky = extractelement <4 x i32> %vlk, i32 1
  %lkz = extractelement <4 x i32> %vlk, i32 2
  %pr = call preserve_allcc %struct.NanoLeafVals @nvdb_probe_leaf_vals_slow(ptr %acc, ptr %grid, ptr %data, i64 %dsz, i32 %ci_m, i32 %cj_m, i32 %ck_m, i32 %lkx, i32 %lky, i32 %lkz)
  %vb_miss = extractvalue %struct.NanoLeafVals %pr, 0
  %is_const = icmp eq ptr %vb_miss, null
  br i1 %is_const, label %fast_const, label %fast_interp

fast_const:
  %cval = extractvalue %struct.NanoLeafVals %pr, 1
  ret float %cval

fast_interp:
  %vbase = phi ptr [ %vb_hit, %leaf_hit ], [ %vb_miss, %leaf_miss ]
  %lx = extractelement <4 x i32> %vl, i32 0
  %ly = extractelement <4 x i32> %vl, i32 1
  %lz = extractelement <4 x i32> %vl, i32 2
  %lx6 = shl nuw nsw i32 %lx, 6
  %ly3 = shl nuw nsw i32 %ly, 3
  %lxy = or i32 %lx6, %ly3
  %lidx = or i32 %lxy, %lz
  %lidx64 = zext nneg i32 %lidx to i64
  %bp = getelementptr inbounds float, ptr %vbase, i64 %lidx64
  %p01 = getelementptr inbounds float, ptr %bp, i64 8
  %p10 = getelementptr inbounds float, ptr %bp, i64 64
  %p11 = getelementptr inbounds float, ptr %bp, i64 72

  %q00 = load <2 x float>, ptr %bp, align 1
  %q01 = load <2 x float>, ptr %p01, align 1
  %q10 = load <2 x float>, ptr %p10, align 1
  %q11 = load <2 x float>, ptr %p11, align 1

  %vx0_4 = shufflevector <2 x float> %q00, <2 x float> %q01, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  %vx1_4 = shufflevector <2 x float> %q10, <2 x float> %q11, <4 x i32> <i32 0, i32 1, i32 2, i32 3>

  ; Axis 1 (X): 4-wide SIMD FMA -> <c(y0,z0), c(y0,z1), c(y1,z0), c(y1,z1)>
  %vux = shufflevector <4 x float> %vu, <4 x float> poison, <4 x i32> zeroinitializer
  %dx4 = fsub contract nsz <4 x float> %vx1_4, %vx0_4
  %fx4 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vux, <4 x float> %dx4, <4 x float> %vx0_4)

  ; Axis 2 (Y): 2-wide SIMD FMA -> <d(z0), d(z1)>
  %cy0 = shufflevector <4 x float> %fx4, <4 x float> poison, <2 x i32> <i32 0, i32 1>
  %cy1 = shufflevector <4 x float> %fx4, <4 x float> poison, <2 x i32> <i32 2, i32 3>
  %vuy = shufflevector <4 x float> %vu, <4 x float> poison, <2 x i32> <i32 1, i32 1>
  %dy2 = fsub contract nsz <2 x float> %cy1, %cy0
  %fy2 = call contract nsz <2 x float> @llvm.fmuladd.v2f32(<2 x float> %vuy, <2 x float> %dy2, <2 x float> %cy0)

  ; Axis 3 (Z): scalar FMA
  %uz = extractelement <4 x float> %vu, i32 2
  %cz0 = extractelement <2 x float> %fy2, i32 0
  %cz1 = extractelement <2 x float> %fy2, i32 1
  %dz1 = fsub contract nsz float %cz1, %cz0
  %fres = call contract nsz float @llvm.fmuladd.f32(float %uz, float %dz1, float %cz0)
  ret float %fres

boundary_slow:
  %bres = call preserve_allcc float @nvdb_trilinear_boundary_slow(ptr %acc, ptr %grid, ptr %data, i64 %dsz, <4 x i32> %vi, <4 x i32> %vl, <4 x float> %vu)
  ret float %bres
}

define dso_local float @pbrt_nanovdb_sample_trilinear_fast(ptr noalias captures(none) %acc, ptr readonly captures(none) %grid, ptr readonly captures(none) %data, i64 %dsz, float %x, float %y, float %z) nounwind alwaysinline {
entry:
  %v0 = insertelement <4 x float> zeroinitializer, float %x, i32 0
  %v1 = insertelement <4 x float> %v0, float %y, i32 1
  %vxyz = insertelement <4 x float> %v1, float %z, i32 2
  %r = call float @pbrt_nanovdb_sample_trilinear_fast_v4(ptr %acc, ptr %grid, ptr %data, i64 %dsz, <4 x float> %vxyz)
  ret float %r
}

define dso_local float @pbrt_nanovdb_sample_trilinear_acc(ptr captures(none) %acc, %struct.Vec3f %idx_xyz) nounwind {
entry:
  %an = icmp eq ptr %acc, null
  br i1 %an, label %ret_zero, label %ld_grid

ld_grid:
  %gp = getelementptr %struct.PbrtNanoVDBAccessor, ptr %acc, i64 0, i32 0
  %grid = load ptr, ptr %gp, align 8
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret_zero, label %chk_grid

chk_grid:
  %dp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 0
  %dsp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 1
  %gtp = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 3
  %data = load ptr, ptr %dp, align 8
  %dsz = load i64, ptr %dsp, align 8
  %gtype = load i32, ptr %gtp, align 4
  %ok_d = icmp ne ptr %data, null
  %ok_t = icmp eq i32 %gtype, 1
  %ok_g = and i1 %ok_d, %ok_t
  br i1 %ok_g, label %do_fast, label %ret_zero

do_fast:
  %x = extractvalue %struct.Vec3f %idx_xyz, 0
  %y = extractvalue %struct.Vec3f %idx_xyz, 1
  %z = extractvalue %struct.Vec3f %idx_xyz, 2
  %res = call float @pbrt_nanovdb_sample_trilinear_fast(ptr %acc, ptr %grid, ptr %data, i64 %dsz, float %x, float %y, float %z)
  ret float %res

ret_zero:
  ret float 0.0
}

define dso_local float @pbrt_nanovdb_sample_trilinear(ptr %grid, %struct.Vec3f %idx_xyz) nounwind {
entry:
  %acc = alloca %struct.PbrtNanoVDBAccessor, align 8
  call void @pbrt_nanovdb_accessor_init(ptr %acc, ptr %grid)
  %v = call float @pbrt_nanovdb_sample_trilinear_acc(ptr %acc, %struct.Vec3f %idx_xyz)
  ret float %v
}

define dso_local float @pbrt_nanovdb_sample_world(ptr %grid, %struct.Vec3f %world_p) nounwind {
entry:
  %gn = icmp eq ptr %grid, null
  br i1 %gn, label %ret0, label %go
go:
  %idx = call %struct.Vec3f @pbrt_nanovdb_world_to_index(ptr %grid, %struct.Vec3f %world_p)
  %v = call float @pbrt_nanovdb_sample_trilinear(ptr %grid, %struct.Vec3f %idx)
  ret float %v
ret0:
  ret float 0.0
}
