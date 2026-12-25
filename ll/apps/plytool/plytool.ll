; apps/plytool/plytool.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 plytool.
; Supports all subcommands: help, cat, info, split, displace.

%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.TriQuadMesh = type {
  i32, i32, ptr, ptr, ptr,
  i32, i32, ptr,
  i32, i32, ptr,
  i32, i32, ptr
}

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare i64 @lml_fs_write(i64, ptr, i64)
declare void @pbrt_out(ptr)
declare void @pbrt_err(ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare i32 @lml_parse_f64(ptr, ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_exit(i32)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare void @lml_buf_clear(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_starts_with(ptr, ptr)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)
declare double @llvm.fabs.f64(double)
declare double @llvm.floor.f64(double)

declare i32 @lml_ply_triquad_read_file(ptr, ptr)
declare i32 @lml_ply_triquad_write_file(ptr, ptr)
declare void @lml_ply_triquad_free(ptr)
declare i32 @lml_mesh_displace_triquad_from_image_inplace(ptr, ptr, float, float, float)
declare void @pbrt_ensure_io_hooks()
declare i32 @pbrt_image_read(ptr, ptr)
declare void @lml_img_free(ptr)

@s_err_nouv = private unnamed_addr constant [57 x i8] c"Vertex uvs are currently required by Displace(). Sorry.\0A\00", align 1

; Command names & options
@s_cmd_help = private unnamed_addr constant [5 x i8] c"help\00", align 1
@s_cmd_cat = private unnamed_addr constant [4 x i8] c"cat\00", align 1
@s_cmd_info = private unnamed_addr constant [5 x i8] c"info\00", align 1
@s_cmd_split = private unnamed_addr constant [6 x i8] c"split\00", align 1
@s_cmd_displace = private unnamed_addr constant [9 x i8] c"displace\00", align 1

@s_opt_scale = private unnamed_addr constant [6 x i8] c"scale\00", align 1
@s_opt_uvscale = private unnamed_addr constant [8 x i8] c"uvscale\00", align 1
@s_opt_image = private unnamed_addr constant [6 x i8] c"image\00", align 1
@s_opt_outfile = private unnamed_addr constant [8 x i8] c"outfile\00", align 1
@s_opt_edgelen = private unnamed_addr constant [12 x i8] c"edge-length\00", align 1
@s_opt_maxfaces = private unnamed_addr constant [9 x i8] c"maxfaces\00", align 1
@s_opt_outbase = private unnamed_addr constant [8 x i8] c"outbase\00", align 1

; Help texts
@s_help_main = private unnamed_addr constant [379 x i8] c"plytool provides a number of operations on PLY meshes.\0A\0Ausage: plytool <command> [options]\0A\0Awhere <command> is:\0A\0Acat: Print a text representation of the mesh.\0A\0Adisplace: Apply displacement mapping to a mesh.\0A\0Ainfo: Print general information about the mesh.\0A\0Asplit: Split the mesh into multiple PLY files.\0A\0A\22plytool help <command>\22 provides detailed information about <command>.\0A\00", align 1
@s_help_cat = private unnamed_addr constant [31 x i8] c"usage: plytool cat <filename>\0A\00", align 1
@s_help_info = private unnamed_addr constant [35 x i8] c"usage: plytool info <filename...>\0A\00", align 1
@s_help_displace = private unnamed_addr constant [489 x i8] c"usage: plytool displace [options] <filename>\0A\0Aoptions:\0A  --scale <s>       Scale to apply to displacement value in image.\0A                    (Default: 1)\0A  --uvscale <s>     Scale to apply to uv texture coordinates in image.\0A                    (Default: 1)\0A  --edge-length <s> Maximum length of an edge in the undisplaced mesh.\0A                    (Default: 1)\0A  --image <name>    Filename for image used to define displacements.\0A  --outfile <name>  Filename name for emitted PLY file.\0A\00", align 1
@s_help_split = private unnamed_addr constant [355 x i8] c"usage: plytool split [options] <filename>\0A\0Aoptions:\0A  --maxfaces <n>    Maximum number of faces in an output PLY file.\0A                    (Default: 1000000)\0A  --outbase <name>  Base name for emitted PLY files.  Consecutive numbers\0A                    and a \22.ply\22 suffix will be appended to <name>.\0A                    (Default: based on <source.ply>.)\0A\00", align 1

; Error & status messages
@s_pfx_err = private unnamed_addr constant [10 x i8] c"plytool: \00", align 1
@s_nl2 = private unnamed_addr constant [3 x i8] c"\0A\0A\00", align 1
@s_unk_cmd = private unnamed_addr constant [18 x i8] c": command unknown\00", align 1
@s_unexp_arg = private unnamed_addr constant [22 x i8] c": unexpected argument\00", align 1
@s_need_ply = private unnamed_addr constant [27 x i8] c"must specify PLY filename.\00", align 1
@s_need_src = private unnamed_addr constant [34 x i8] c"must specify source PLY filename.\00", align 1
@s_need_out = private unnamed_addr constant [34 x i8] c"must specify output PLY filename.\00", align 1
@s_need_img = private unnamed_addr constant [37 x i8] c"must specify image displacement map.\00", align 1
@s_miss_val = private unnamed_addr constant [25 x i8] c"missing value for option\00", align 1
@s_empty_val = private unnamed_addr constant [25 x i8] c"invalid value for option\00", align 1
@s_unk_opt = private unnamed_addr constant [17 x i8] c": unknown option\00", align 1
@s_bad_num = private unnamed_addr constant [26 x i8] c"invalid numeric parameter\00", align 1
@s_bad_maxfaces = private unnamed_addr constant [28 x i8] c"--maxfaces must be positive\00", align 1
@s_bad_edgelen = private unnamed_addr constant [31 x i8] c"--edge-length must be positive\00", align 1
@s_err_oom = private unnamed_addr constant [24 x i8] c"plytool: out of memory\0A\00", align 1
@s_nan = private unnamed_addr constant [4 x i8] c"NaN\00", align 1
@s_inf = private unnamed_addr constant [4 x i8] c"Inf\00", align 1
@s_ninf = private unnamed_addr constant [5 x i8] c"-Inf\00", align 1
@s_nzero = private unnamed_addr constant [3 x i8] c"-0\00", align 1
@c_pow10_d = private unnamed_addr constant [23 x double] [
  double 0x3FF0000000000000,
  double 0x4024000000000000,
  double 0x4059000000000000,
  double 0x408F400000000000,
  double 0x40C3880000000000,
  double 0x40F86A0000000000,
  double 0x412E848000000000,
  double 0x416312D000000000,
  double 0x4197D78400000000,
  double 0x41CDCD6500000000,
  double 0x4202A05F20000000,
  double 0x42374876E8000000,
  double 0x426D1A94A2000000,
  double 0x42A2309CE5400000,
  double 0x42D6BCC41E900000,
  double 0x430C6BF526340000,
  double 0x4341C37937E08000,
  double 0x4376345785D8A000,
  double 0x43ABC16D674EC800,
  double 0x43E158E460913D00,
  double 0x4415AF1D78B58C40,
  double 0x444B1AE4D6E2EF50,
  double 0x4480F0CF064DD592
], align 8
@c_pow10_i = private unnamed_addr constant [10 x i64] [
  i64 1, i64 10, i64 100, i64 1000, i64 10000,
  i64 100000, i64 1000000, i64 10000000, i64 100000000, i64 1000000000
], align 8
@c_steps = private unnamed_addr constant [6 x i32] [ i32 32, i32 16, i32 8, i32 4, i32 2, i32 1 ], align 4
@s_read_err = private unnamed_addr constant [27 x i8] c": unable to read PLY file\0A\00", align 1
@s_img_err = private unnamed_addr constant [29 x i8] c": unable to read image file\0A\00", align 1
@s_wr_err = private unnamed_addr constant [28 x i8] c": unable to write PLY file\0A\00", align 1
@s_split_quad = private unnamed_addr constant [80 x i8] c": sorry, mesh has quad faces. plytool currently only supports triangle meshes.\0A\00", align 1
@s_split_fi = private unnamed_addr constant [78 x i8] c": sorry, mesh has faceIndices, which are not currently supported by plytool.\0A\00", align 1
@s_split_n0 = private unnamed_addr constant [12 x i8] c": mesh has \00", align 1
@s_split_n1 = private unnamed_addr constant [38 x i8] c" faces and so has not been split up.\0A\00", align 1
@s_split_y1 = private unnamed_addr constant [31 x i8] c" faces and will be split into \00", align 1
@s_split_y2 = private unnamed_addr constant [10 x i8] c" meshes.\0A\00", align 1

; Cat / Info formatting strings
@s_cat_tri = private unnamed_addr constant [11 x i8] c"Triangle: \00", align 1
@s_cat_quad = private unnamed_addr constant [7 x i8] c"Quad: \00", align 1
@s_cat_vp = private unnamed_addr constant [17 x i8] c"Vertex position \00", align 1
@s_cat_vn = private unnamed_addr constant [15 x i8] c"Vertex normal \00", align 1
@s_cat_vu = private unnamed_addr constant [11 x i8] c"Vertex uv \00", align 1
@s_colon_br = private unnamed_addr constant [5 x i8] c": [ \00", align 1
@s_comma_sp = private unnamed_addr constant [3 x i8] c", \00", align 1
@s_end_br = private unnamed_addr constant [4 x i8] c" ]\0A\00", align 1
@s_colon_nl = private unnamed_addr constant [3 x i8] c":\0A\00", align 1
@s_inf_tri = private unnamed_addr constant [13 x i8] c"\09Triangles: \00", align 1
@s_inf_quad = private unnamed_addr constant [9 x i8] c"\09Quads: \00", align 1
@s_inf_vp = private unnamed_addr constant [20 x i8] c"\09Vertex positions: \00", align 1
@s_inf_vn = private unnamed_addr constant [18 x i8] c"\09Vertex normals: \00", align 1
@s_inf_vu = private unnamed_addr constant [14 x i8] c"\09Vertex uvs: \00", align 1
@s_inf_fi = private unnamed_addr constant [16 x i8] c"\09Face indices: \00", align 1
@s_inf_un0 = private unnamed_addr constant [16 x i8] c"Notice: vertex \00", align 1
@s_inf_un1 = private unnamed_addr constant [15 x i8] c" is not used.\0A\00", align 1
@s_inf_bb0 = private unnamed_addr constant [20 x i8] c"\09Bounding box: [ [ \00", align 1
@s_inf_bb1 = private unnamed_addr constant [8 x i8] c" ] - [ \00", align 1
@s_inf_bb2 = private unnamed_addr constant [6 x i8] c" ] ]\0A\00", align 1
@s_ply_ext = private unnamed_addr constant [5 x i8] c".ply\00", align 1

; ============================================================================
; Helpers
; ============================================================================

define internal void @flush_fd(i64 %fd, ptr %buf) nounwind {
entry:
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %len32 = load i32, ptr %lp, align 4
  %empty = icmp sle i32 %len32, 0
  br i1 %empty, label %done, label %wr_prep
wr_prep:
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %data = load ptr, ptr %dp, align 8
  %len64 = sext i32 %len32 to i64
  br label %wr_loop
wr_loop:
  %off = phi i64 [ 0, %wr_prep ], [ %off_n, %wr_adv ]
  %wr_done = icmp sge i64 %off, %len64
  br i1 %wr_done, label %wr_clear, label %wr_step
wr_step:
  %rem = sub i64 %len64, %off
  %big = icmp sgt i64 %rem, 1073741824
  %chunk = select i1 %big, i64 1073741824, i64 %rem
  %p = getelementptr i8, ptr %data, i64 %off
  %r = call i64 @lml_fs_write(i64 %fd, ptr %p, i64 %chunk)
  %bad_lo = icmp sle i64 %r, 0
  %bad_hi = icmp sgt i64 %r, %chunk
  %bad = or i1 %bad_lo, %bad_hi
  br i1 %bad, label %wr_clear, label %wr_adv
wr_adv:
  %off_n = add i64 %off, %r
  br label %wr_loop
wr_clear:
  call void @lml_buf_clear(ptr %buf)
  br label %done
done:
  ret void
}

define internal void @usage_msg2(ptr %a, ptr %b) nounwind {
entry:
  call void @pbrt_err(ptr @s_pfx_err)
  %ha = icmp ne ptr %a, null
  br i1 %ha, label %pa, label %chk_b
pa:
  call void @pbrt_err(ptr %a)
  br label %chk_b
chk_b:
  %hb = icmp ne ptr %b, null
  br i1 %hb, label %pb, label %tail
pb:
  call void @pbrt_err(ptr %b)
  br label %tail
tail:
  call void @pbrt_err(ptr @s_nl2)
  call void @pbrt_out(ptr @s_help_main)
  call void @lml_exit(i32 1)
  unreachable
}

; Multiply x by 10^p using exact IEEE-754 double powers 10^0..10^22
define internal double @mul_pow10_d(double %x0, i32 %p0) nounwind memory(none) {
entry:
  %is_z = icmp eq i32 %p0, 0
  br i1 %is_z, label %ret_x, label %chk_pos
ret_x:
  ret double %x0
chk_pos:
  %is_pos = icmp sgt i32 %p0, 0
  br i1 %is_pos, label %pos_loop, label %neg_init
pos_loop:
  %xp = phi double [ %x0, %chk_pos ], [ %xp1, %pos_big ]
  %pp = phi i32 [ %p0, %chk_pos ], [ %pp1, %pos_big ]
  %gt22 = icmp sgt i32 %pp, 22
  br i1 %gt22, label %pos_big, label %pos_last
pos_big:
  %xp1 = fmul double %xp, 0x4480F0CF064DD592 ; 1e22
  %pp1 = sub i32 %pp, 22
  br label %pos_loop
pos_last:
  %pp64 = sext i32 %pp to i64
  %tp = getelementptr [23 x double], ptr @c_pow10_d, i64 0, i64 %pp64
  %tv = load double, ptr %tp, align 8
  %rp = fmul double %xp, %tv
  ret double %rp
neg_init:
  %np0 = sub i32 0, %p0
  br label %neg_loop
neg_loop:
  %xn = phi double [ %x0, %neg_init ], [ %xn1, %neg_big ]
  %pn = phi i32 [ %np0, %neg_init ], [ %pn1, %neg_big ]
  %ngt22 = icmp sgt i32 %pn, 22
  br i1 %ngt22, label %neg_big, label %neg_last
neg_big:
  %xn1 = fdiv double %xn, 0x4480F0CF064DD592 ; 1e22
  %pn1 = sub i32 %pn, 22
  br label %neg_loop
neg_last:
  %pn64 = sext i32 %pn to i64
  %tnp = getelementptr [23 x double], ptr @c_pow10_d, i64 0, i64 %pn64
  %tnv = load double, ptr %tnp, align 8
  %rn = fdiv double %xn, %tnv
  ret double %rn
}

; Exact shortest round-trip IEEE-754 float formatter matching pbrt-v4 FloatToString
; Uses decimal notation for -6 <= exp <= 8, scientific notation ('e') otherwise.
define internal void @fmt_f32_compact(ptr %buf, float %v) nounwind {
entry:
  %rev_digs = alloca [16 x i8], align 1
  %digs = alloca [16 x i8], align 1
  %b = bitcast float %v to i32
  %sgn = lshr i32 %b, 31
  %is_neg = icmp ne i32 %sgn, 0
  %abs_b = and i32 %b, 2147483647
  %exp_bits = lshr i32 %abs_b, 23
  %is_special = icmp eq i32 %exp_bits, 255
  br i1 %is_special, label %do_special, label %chk_zero

do_special:
  %mant = and i32 %abs_b, 8388607
  %is_nan = icmp ne i32 %mant, 0
  br i1 %is_nan, label %emit_nan, label %emit_inf
emit_nan:
  %en = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nan)
  ret void
emit_inf:
  %is = select i1 %is_neg, ptr @s_ninf, ptr @s_inf
  %ei = call i32 @lml_buf_push_cstr(ptr %buf, ptr %is)
  ret void

chk_zero:
  %is_z = icmp eq i32 %abs_b, 0
  br i1 %is_z, label %emit_zero, label %find_e10
emit_zero:
  br i1 %is_neg, label %emit_nz, label %emit_pz
emit_nz:
  %enz = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nzero)
  ret void
emit_pz:
  %epz = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  ret void

find_e10:
  %abs_f = bitcast i32 %abs_b to float
  %d = fpext float %abs_f to double
  %ge10 = fcmp oge double %d, 10.0
  br i1 %ge10, label %lad_up, label %chk_lt1

lad_up:
  %ui = phi i64 [ 0, %find_e10 ], [ %ui1, %lad_up_next ]
  %eu = phi i32 [ 0, %find_e10 ], [ %eu1, %lad_up_next ]
  %ustp_p = getelementptr [6 x i32], ptr @c_steps, i64 0, i64 %ui
  %ustp = load i32, ptr %ustp_p, align 4
  %ecand_u = add i32 %eu, %ustp
  %p10_u = call double @mul_pow10_d(double 1.0, i32 %ecand_u)
  %u_ok = fcmp oge double %d, %p10_u
  %eu1 = select i1 %u_ok, i32 %ecand_u, i32 %eu
  br label %lad_up_next
lad_up_next:
  %ui1 = add i64 %ui, 1
  %umore = icmp slt i64 %ui1, 6
  br i1 %umore, label %lad_up, label %adj_up

chk_lt1:
  %lt1 = fcmp olt double %d, 1.0
  br i1 %lt1, label %lad_dn, label %adj_up

lad_dn:
  %di = phi i64 [ 0, %chk_lt1 ], [ %di1, %lad_dn_next ]
  %ed = phi i32 [ 0, %chk_lt1 ], [ %ed1, %lad_dn_next ]
  %dstp_p = getelementptr [6 x i32], ptr @c_steps, i64 0, i64 %di
  %dstp = load i32, ptr %dstp_p, align 4
  %ec0 = sub i32 %ed, %dstp
  %ec_cmp = add i32 %ec0, 1
  %p10_d = call double @mul_pow10_d(double 1.0, i32 %ec_cmp)
  %d_ok = fcmp olt double %d, %p10_d
  %ed1 = select i1 %d_ok, i32 %ec0, i32 %ed
  br label %lad_dn_next
lad_dn_next:
  %di1 = add i64 %di, 1
  %dmore = icmp slt i64 %di1, 6
  br i1 %dmore, label %lad_dn, label %adj_up

adj_up:
  %e_au = phi i32 [ %eu1, %lad_up_next ], [ 0, %chk_lt1 ], [ %ed1, %lad_dn_next ], [ %e_au1, %adj_up_step ]
  %e_au1 = add i32 %e_au, 1
  %p_au = call double @mul_pow10_d(double 1.0, i32 %e_au1)
  %need_au = fcmp oge double %d, %p_au
  br i1 %need_au, label %adj_up_step, label %adj_dn
adj_up_step:
  br label %adj_up

adj_dn:
  %e_ad = phi i32 [ %e_au, %adj_up ], [ %e_ad1, %adj_dn_step ]
  %p_ad = call double @mul_pow10_d(double 1.0, i32 %e_ad)
  %need_ad = fcmp olt double %d, %p_ad
  br i1 %need_ad, label %adj_dn_step, label %search_k
adj_dn_step:
  %e_ad1 = sub i32 %e_ad, 1
  br label %adj_dn

search_k:
  ; Try significant digit counts k = 1..9 until exact f32 round-trip succeeds
  br label %k_loop
k_loop:
  %k = phi i32 [ 1, %search_k ], [ %k1, %k_next ]
  %km1 = sub i32 %k, 1
  %p = sub i32 %e_ad, %km1
  %neg_p = sub i32 0, %p
  %scaled = call double @mul_pow10_d(double %d, i32 %neg_p)
  %s_half = fadd double %scaled, 0.5
  %s_fl = call double @llvm.floor.f64(double %s_half)
  %m0 = fptosi double %s_fl to i64
  %k64 = sext i32 %k to i64
  %km1_64 = sext i32 %km1 to i64
  %p10k_p = getelementptr [10 x i64], ptr @c_pow10_i, i64 0, i64 %k64
  %p10km1_p = getelementptr [10 x i64], ptr @c_pow10_i, i64 0, i64 %km1_64
  %p10k = load i64, ptr %p10k_p, align 8
  %p10km1 = load i64, ptr %p10km1_p, align 8
  br label %dm_loop

dm_loop:
  %dmi = phi i32 [ 0, %k_loop ], [ %dmi1, %dm_next ]
  %bfound = phi i32 [ 0, %k_loop ], [ %bfound_n, %dm_next ]
  %berr = phi double [ 0x7FEFFFFFFFFFFFFF, %k_loop ], [ %berr_n, %dm_next ]
  %bodd = phi i64 [ 2, %k_loop ], [ %bodd_n, %dm_next ]
  %bm = phi i64 [ 0, %k_loop ], [ %bm_n, %dm_next ]
  %bep = phi i32 [ 0, %k_loop ], [ %bep_n, %dm_next ]
  %dm_done = icmp sge i32 %dmi, 3
  br i1 %dm_done, label %dm_fin, label %dm_body

dm_body:
  %is_dm1 = icmp eq i32 %dmi, 1
  %is_dm2 = icmp eq i32 %dmi, 2
  %dm_v0 = select i1 %is_dm2, i64 1, i64 0
  %dm_v = select i1 %is_dm1, i64 -1, i64 %dm_v0
  %m_raw = add i64 %m0, %dm_v
  %m_pos = icmp sgt i64 %m_raw, 0
  br i1 %m_pos, label %dm_range, label %dm_skip

dm_range:
  %m_ov = icmp sge i64 %m_raw, %p10k
  br i1 %m_ov, label %dm_carry, label %dm_chk_lo
dm_carry:
  %m_c = sdiv i64 %m_raw, 10
  %ep_c = add i32 %e_ad, 1
  %peff_c = add i32 %p, 1
  br label %dm_eval
dm_chk_lo:
  %m_ok_lo = icmp sge i64 %m_raw, %p10km1
  br i1 %m_ok_lo, label %dm_eval, label %dm_skip

dm_eval:
  %m_cur = phi i64 [ %m_c, %dm_carry ], [ %m_raw, %dm_chk_lo ]
  %ep_cur = phi i32 [ %ep_c, %dm_carry ], [ %e_ad, %dm_chk_lo ]
  %peff_cur = phi i32 [ %peff_c, %dm_carry ], [ %p, %dm_chk_lo ]
  %m_dbl = sitofp i64 %m_cur to double
  %cand_d = call double @mul_pow10_d(double %m_dbl, i32 %peff_cur)
  %cand_f = fptrunc double %cand_d to float
  %cand_b = bitcast float %cand_f to i32
  %rt_ok = icmp eq i32 %cand_b, %abs_b
  br i1 %rt_ok, label %dm_cmp, label %dm_skip

dm_cmp:
  %diff_d = fsub double %cand_d, %d
  %err_d = call double @llvm.fabs.f64(double %diff_d)
  %odd_v = and i64 %m_cur, 1
  %first_hit = icmp eq i32 %bfound, 0
  %lt_err = fcmp olt double %err_d, %berr
  %eq_err = fcmp oeq double %err_d, %berr
  %lt_odd = icmp slt i64 %odd_v, %bodd
  %tie_win = and i1 %eq_err, %lt_odd
  %better0 = or i1 %first_hit, %lt_err
  %better = or i1 %better0, %tie_win
  %bf1 = select i1 %better, i32 1, i32 %bfound
  %be1 = select i1 %better, double %err_d, double %berr
  %bo1 = select i1 %better, i64 %odd_v, i64 %bodd
  %bm1 = select i1 %better, i64 %m_cur, i64 %bm
  %bep1 = select i1 %better, i32 %ep_cur, i32 %bep
  br label %dm_next

dm_skip:
  br label %dm_next

dm_next:
  %bfound_n = phi i32 [ %bf1, %dm_cmp ], [ %bfound, %dm_skip ]
  %berr_n = phi double [ %be1, %dm_cmp ], [ %berr, %dm_skip ]
  %bodd_n = phi i64 [ %bo1, %dm_cmp ], [ %bodd, %dm_skip ]
  %bm_n = phi i64 [ %bm1, %dm_cmp ], [ %bm, %dm_skip ]
  %bep_n = phi i32 [ %bep1, %dm_cmp ], [ %bep, %dm_skip ]
  %dmi1 = add i32 %dmi, 1
  br label %dm_loop

dm_fin:
  %got_one = icmp ne i32 %bfound, 0
  br i1 %got_one, label %strip_tz, label %k_next

k_next:
  %k1 = add i32 %k, 1
  %kmore = icmp sle i32 %k1, 9
  br i1 %kmore, label %k_loop, label %fallback_m

fallback_m:
  br label %strip_tz

strip_tz:
  %fin_m0 = phi i64 [ %bm, %dm_fin ], [ %m0, %fallback_m ]
  %fin_ep = phi i32 [ %bep, %dm_fin ], [ %e_ad, %fallback_m ]
  br label %tz_loop
tz_loop:
  %tm = phi i64 [ %fin_m0, %strip_tz ], [ %tm_q, %tz_div ]
  %ge10_m = icmp sge i64 %tm, 10
  br i1 %ge10_m, label %tz_chk, label %to_digits
tz_chk:
  %tm_r = srem i64 %tm, 10
  %rz = icmp eq i64 %tm_r, 0
  br i1 %rz, label %tz_div, label %to_digits
tz_div:
  %tm_q = sdiv i64 %tm, 10
  br label %tz_loop

to_digits:
  br label %dig_loop
dig_loop:
  %dm_cur = phi i64 [ %tm, %to_digits ], [ %dm_q, %dig_loop ]
  %nd = phi i32 [ 0, %to_digits ], [ %nd1, %dig_loop ]
  %rem = srem i64 %dm_cur, 10
  %dm_q = sdiv i64 %dm_cur, 10
  %dch32 = add i64 %rem, 48
  %dch = trunc i64 %dch32 to i8
  %nd64 = sext i32 %nd to i64
  %rp = getelementptr [16 x i8], ptr %rev_digs, i64 0, i64 %nd64
  store i8 %dch, ptr %rp, align 1
  %nd1 = add i32 %nd, 1
  %dmore_v = icmp sgt i64 %dm_q, 0
  br i1 %dmore_v, label %dig_loop, label %rev_copy

rev_copy:
  br label %rc_loop
rc_loop:
  %ri = phi i32 [ 0, %rev_copy ], [ %ri1, %rc_loop ]
  %src_i0 = sub i32 %nd1, 1
  %src_i = sub i32 %src_i0, %ri
  %src_i64 = sext i32 %src_i to i64
  %ri64 = sext i32 %ri to i64
  %sp_r = getelementptr [16 x i8], ptr %rev_digs, i64 0, i64 %src_i64
  %dp_r = getelementptr [16 x i8], ptr %digs, i64 0, i64 %ri64
  %rv = load i8, ptr %sp_r, align 1
  store i8 %rv, ptr %dp_r, align 1
  %ri1 = add i32 %ri, 1
  %rmore = icmp slt i32 %ri1, %nd1
  br i1 %rmore, label %rc_loop, label %emit_sign

emit_sign:
  br i1 %is_neg, label %push_minus, label %chk_dec_mode
push_minus:
  %em = call i32 @lml_buf_push_u8(ptr %buf, i8 45)
  br label %chk_dec_mode

chk_dec_mode:
  %ge_m6 = icmp sge i32 %fin_ep, -6
  %le_8 = icmp sle i32 %fin_ep, 8
  %use_dec = and i1 %ge_m6, %le_8
  br i1 %use_dec, label %dec_mode, label %sci_mode

dec_mode:
  %nd_m1 = sub i32 %nd1, 1
  %is_int_fmt = icmp sge i32 %fin_ep, %nd_m1
  br i1 %is_int_fmt, label %dec_int, label %chk_dec_mid
dec_int:
  %di_p = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digs, i32 %nd1)
  %n_tz = sub i32 %fin_ep, %nd_m1
  br label %tz_out_loop
tz_out_loop:
  %tzi = phi i32 [ 0, %dec_int ], [ %tzi1, %tz_out_step ]
  %tzm = icmp slt i32 %tzi, %n_tz
  br i1 %tzm, label %tz_out_step, label %done
tz_out_step:
  %tzb = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %tzi1 = add i32 %tzi, 1
  br label %tz_out_loop

chk_dec_mid:
  %is_mid = icmp sge i32 %fin_ep, 0
  br i1 %is_mid, label %dec_mid, label %dec_frac
dec_mid:
  %n_pre = add i32 %fin_ep, 1
  %dm0 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digs, i32 %n_pre)
  %dm1 = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %n_pre64 = sext i32 %n_pre to i64
  %post_p = getelementptr [16 x i8], ptr %digs, i64 0, i64 %n_pre64
  %n_post = sub i32 %nd1, %n_pre
  %dm2 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %post_p, i32 %n_post)
  ret void

dec_frac:
  %df0 = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %df1 = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %neg_ep = sub i32 0, %fin_ep
  %n_lz = sub i32 %neg_ep, 1
  br label %lz_out_loop
lz_out_loop:
  %lzi = phi i32 [ 0, %dec_frac ], [ %lzi1, %lz_out_step ]
  %lzm = icmp slt i32 %lzi, %n_lz
  br i1 %lzm, label %lz_out_step, label %lz_done
lz_out_step:
  %lzb = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %lzi1 = add i32 %lzi, 1
  br label %lz_out_loop
lz_done:
  %df2 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digs, i32 %nd1)
  ret void

sci_mode:
  %d0 = load i8, ptr %digs, align 1
  %sc0 = call i32 @lml_buf_push_u8(ptr %buf, i8 %d0)
  %has_frac = icmp sgt i32 %nd1, 1
  br i1 %has_frac, label %sci_frac, label %sci_exp
sci_frac:
  %sc1 = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %sf_p = getelementptr [16 x i8], ptr %digs, i64 0, i64 1
  %sf_n = sub i32 %nd1, 1
  %sc2 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %sf_p, i32 %sf_n)
  br label %sci_exp
sci_exp:
  %sc3 = call i32 @lml_buf_push_u8(ptr %buf, i8 101) ; 'e'
  %ep64 = sext i32 %fin_ep to i64
  call void @lml_fmt_i64(ptr %buf, i64 %ep64)
  ret void

done:
  ret void
}

; Normalize ASCII char to lowercase for pbrt-v4 ParseArg option matching
define internal i8 @norm_opt_char(i8 %c) nounwind memory(none) {
entry:
  %geA = icmp uge i8 %c, 65
  %leZ = icmp ule i8 %c, 90
  %isU = and i1 %geA, %leZ
  %lo = add i8 %c, 32
  %r = select i1 %isU, i8 %lo, i8 %c
  ret i8 %r
}

; Match option matching pbrt-v4 ParseArg (case-insensitive, ignores '-' and '_').
; Returns: 1=matched, 0=not matched, -1=missing value, -2=empty value.
define internal i32 @match_opt(ptr %argv, i32 %argc, ptr %idx_ptr, ptr %name, ptr %out_val) nounwind {
entry:
  %idx = load i32, ptr %idx_ptr, align 4
  %i64 = sext i32 %idx to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %is_d0 = icmp eq i8 %c0, 45
  br i1 %is_d0, label %skip_d1, label %no
skip_d1:
  %p1 = getelementptr i8, ptr %arg, i64 1
  %c1 = load i8, ptr %p1, align 1
  %is_d1 = icmp eq i8 %c1, 45
  %p2 = getelementptr i8, ptr %arg, i64 2
  %body = select i1 %is_d1, ptr %p2, ptr %p1
  br label %cmp_loop

cmp_loop:
  %ai = phi i64 [ 0, %skip_d1 ], [ %ai_n, %cmp_adv ]
  %ni = phi i64 [ 0, %skip_d1 ], [ %ni_n, %cmp_adv ]
  br label %skip_a
skip_a:
  %ai_s = phi i64 [ %ai, %cmp_loop ], [ %ai_s1, %skip_a_step ]
  %ap_c = getelementptr i8, ptr %body, i64 %ai_s
  %ac = load i8, ptr %ap_c, align 1
  %a_dash = icmp eq i8 %ac, 45
  %a_us = icmp eq i8 %ac, 95
  %a_ign = or i1 %a_dash, %a_us
  br i1 %a_ign, label %skip_a_step, label %skip_n
skip_a_step:
  %ai_s1 = add i64 %ai_s, 1
  br label %skip_a

skip_n:
  %ni_s = phi i64 [ %ni, %skip_a ], [ %ni_s1, %skip_n_step ]
  %np_c = getelementptr i8, ptr %name, i64 %ni_s
  %nc = load i8, ptr %np_c, align 1
  %n_dash = icmp eq i8 %nc, 45
  %n_us = icmp eq i8 %nc, 95
  %n_ign = or i1 %n_dash, %n_us
  br i1 %n_ign, label %skip_n_step, label %cmp_ch
skip_n_step:
  %ni_s1 = add i64 %ni_s, 1
  br label %skip_n

cmp_ch:
  %n_end = icmp eq i8 %nc, 0
  br i1 %n_end, label %chk_term, label %chk_a_end
chk_a_end:
  %a_z = icmp eq i8 %ac, 0
  %a_eq = icmp eq i8 %ac, 61
  %a_stop = or i1 %a_z, %a_eq
  br i1 %a_stop, label %no, label %cmp_eq
cmp_eq:
  %an = call i8 @norm_opt_char(i8 %ac)
  %nn = call i8 @norm_opt_char(i8 %nc)
  %eq = icmp eq i8 %an, %nn
  br i1 %eq, label %cmp_adv, label %no
cmp_adv:
  %ai_n = add i64 %ai_s, 1
  %ni_n = add i64 %ni_s, 1
  br label %cmp_loop

chk_term:
  %is_eq = icmp eq i8 %ac, 61
  br i1 %is_eq, label %eq_val, label %chk_nul
eq_val:
  %vp_off = add i64 %ai_s, 1
  %vp = getelementptr i8, ptr %body, i64 %vp_off
  %vc0 = load i8, ptr %vp, align 1
  %v_emp = icmp eq i8 %vc0, 0
  br i1 %v_emp, label %empty_val, label %eq_ok
eq_ok:
  store ptr %vp, ptr %out_val, align 8
  ret i32 1
chk_nul:
  %is_nul = icmp eq i8 %ac, 0
  br i1 %is_nul, label %next_arg, label %no
next_arg:
  %next_i = add i32 %idx, 1
  %has_next = icmp slt i32 %next_i, %argc
  br i1 %has_next, label %take_next, label %missing
take_next:
  store i32 %next_i, ptr %idx_ptr, align 4
  %ni64 = sext i32 %next_i to i64
  %nap = getelementptr ptr, ptr %argv, i64 %ni64
  %nv = load ptr, ptr %nap, align 8
  %nvc0 = load i8, ptr %nv, align 1
  %nv_emp = icmp eq i8 %nvc0, 0
  br i1 %nv_emp, label %empty_val, label %take_ok
take_ok:
  store ptr %nv, ptr %out_val, align 8
  ret i32 1
empty_val:
  ret i32 -2
missing:
  ret i32 -1
no:
  ret i32 0
}

; ============================================================================
; Subcommand: help
; ============================================================================

define internal i32 @cmd_help(i32 %argc, ptr %argv) nounwind {
entry:
  %no_args = icmp sle i32 %argc, 2
  br i1 %no_args, label %print_all, label %loop
print_all:
  call void @pbrt_out(ptr @s_help_main)
  ret i32 0
loop:
  %i = phi i32 [ 2, %entry ], [ %i1, %next ]
  %more = icmp slt i32 %i, %argc
  br i1 %more, label %body, label %done
body:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %cmd = load ptr, ptr %ap, align 8
  %c_cat = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_cat)
  %is_cat = icmp ne i32 %c_cat, 0
  br i1 %is_cat, label %h_cat, label %chk_info
h_cat:
  call void @pbrt_out(ptr @s_help_cat)
  br label %next
chk_info:
  %c_inf = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_info)
  %is_inf = icmp ne i32 %c_inf, 0
  br i1 %is_inf, label %h_info, label %chk_disp
h_info:
  call void @pbrt_out(ptr @s_help_info)
  br label %next
chk_disp:
  %c_disp = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_displace)
  %is_disp = icmp ne i32 %c_disp, 0
  br i1 %is_disp, label %h_disp, label %chk_split
h_disp:
  call void @pbrt_out(ptr @s_help_displace)
  br label %next
chk_split:
  %c_spl = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_split)
  %is_spl = icmp ne i32 %c_spl, 0
  br i1 %is_spl, label %h_split, label %h_unk
h_split:
  call void @pbrt_out(ptr @s_help_split)
  br label %next
h_unk:
  call void @usage_msg2(ptr %cmd, ptr @s_unk_cmd)
  unreachable
next:
  %i1 = add i32 %i, 1
  br label %loop
done:
  ret i32 0
}

; ============================================================================
; Subcommand: cat
; ============================================================================

define internal i32 @cmd_cat(i32 %argc, ptr %argv) nounwind {
entry:
  %mesh = alloca %struct.TriQuadMesh, align 8
  %obuf = alloca %struct.LmlByteBuf, align 8
  %no_arg = icmp sle i32 %argc, 2
  br i1 %no_arg, label %err_nofile, label %chk_extra
err_nofile:
  call void @usage_msg2(ptr @s_need_ply, ptr null)
  unreachable
chk_extra:
  %too_many = icmp sgt i32 %argc, 3
  br i1 %too_many, label %err_extra, label %do_read
err_extra:
  %a3p = getelementptr ptr, ptr %argv, i64 3
  %a3 = load ptr, ptr %a3p, align 8
  call void @usage_msg2(ptr %a3, ptr @s_unexp_arg)
  unreachable

do_read:
  %a2p = getelementptr ptr, ptr %argv, i64 2
  %fname = load ptr, ptr %a2p, align 8
  %ok = call i32 @lml_ply_triquad_read_file(ptr %fname, ptr %mesh)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %emit, label %err_read
err_read:
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_read_err)
  ret i32 1

emit:
  call void @lml_buf_init(ptr %obuf)
  %olp = getelementptr %struct.LmlByteBuf, ptr %obuf, i64 0, i32 1
  %nv_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 0
  %p_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 2
  %n_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 3
  %uv_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 4
  %nti_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 5
  %ti_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 7
  %nqi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 8
  %qi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 10

  %nv = load i32, ptr %nv_p, align 4
  %p_arr = load ptr, ptr %p_p, align 8
  %n_arr = load ptr, ptr %n_p, align 8
  %uv_arr = load ptr, ptr %uv_p, align 8
  %nti = load i32, ptr %nti_p, align 4
  %ti_arr = load ptr, ptr %ti_p, align 8
  %nqi = load i32, ptr %nqi_p, align 4
  %qi_arr = load ptr, ptr %qi_p, align 8
  br label %tri_loop

tri_loop:
  %ti = phi i32 [ 0, %emit ], [ %ti3, %tri_next ]
  %tm = icmp slt i32 %ti, %nti
  br i1 %tm, label %tri_body, label %quad_loop
tri_body:
  %t0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_cat_tri)
  %ti64 = sext i32 %ti to i64
  %ti1 = add i64 %ti64, 1
  %ti2 = add i64 %ti64, 2
  %tp0 = getelementptr i32, ptr %ti_arr, i64 %ti64
  %tp1 = getelementptr i32, ptr %ti_arr, i64 %ti1
  %tp2 = getelementptr i32, ptr %ti_arr, i64 %ti2
  %v0 = load i32, ptr %tp0, align 4
  %v1 = load i32, ptr %tp1, align 4
  %v2 = load i32, ptr %tp2, align 4
  %v0_64 = sext i32 %v0 to i64
  %v1_64 = sext i32 %v1 to i64
  %v2_64 = sext i32 %v2 to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %v0_64)
  %ts1 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @lml_fmt_i64(ptr %obuf, i64 %v1_64)
  %ts2 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @lml_fmt_i64(ptr %obuf, i64 %v2_64)
  %tnl = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %tlen = load i32, ptr %olp, align 4
  %tfl = icmp sge i32 %tlen, 65536
  br i1 %tfl, label %tri_fl, label %tri_next
tri_fl:
  call void @flush_fd(i64 1, ptr %obuf)
  br label %tri_next
tri_next:
  %ti3 = add i32 %ti, 3
  br label %tri_loop

quad_loop:
  %qi = phi i32 [ 0, %tri_loop ], [ %qi4, %quad_next ]
  %qm = icmp slt i32 %qi, %nqi
  br i1 %qm, label %quad_body, label %vp_loop
quad_body:
  %q0s = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_cat_quad)
  %qi64 = sext i32 %qi to i64
  %qi1 = add i64 %qi64, 1
  %qi2 = add i64 %qi64, 2
  %qi3 = add i64 %qi64, 3
  %qp0 = getelementptr i32, ptr %qi_arr, i64 %qi64
  %qp1 = getelementptr i32, ptr %qi_arr, i64 %qi1
  %qp2 = getelementptr i32, ptr %qi_arr, i64 %qi2
  %qp3 = getelementptr i32, ptr %qi_arr, i64 %qi3
  %qv0 = load i32, ptr %qp0, align 4
  %qv1 = load i32, ptr %qp1, align 4
  %qv2 = load i32, ptr %qp2, align 4
  %qv3 = load i32, ptr %qp3, align 4
  %qv0_64 = sext i32 %qv0 to i64
  %qv1_64 = sext i32 %qv1 to i64
  %qv2_64 = sext i32 %qv2 to i64
  %qv3_64 = sext i32 %qv3 to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %qv0_64)
  %qs1 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @lml_fmt_i64(ptr %obuf, i64 %qv1_64)
  %qs2 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @lml_fmt_i64(ptr %obuf, i64 %qv2_64)
  %qs3 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @lml_fmt_i64(ptr %obuf, i64 %qv3_64)
  %qnl = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %qlen = load i32, ptr %olp, align 4
  %qfl = icmp sge i32 %qlen, 65536
  br i1 %qfl, label %quad_fl, label %quad_next
quad_fl:
  call void @flush_fd(i64 1, ptr %obuf)
  br label %quad_next
quad_next:
  %qi4 = add i32 %qi, 4
  br label %quad_loop

vp_loop:
  %vi = phi i32 [ 0, %quad_loop ], [ %vi1, %vp_next ]
  %vm = icmp slt i32 %vi, %nv
  br i1 %vm, label %vp_body, label %vn_chk
vp_body:
  %vp0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_cat_vp)
  %vi64 = sext i32 %vi to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %vi64)
  %vp1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_colon_br)
  %b3 = mul i64 %vi64, 3
  %b3_1 = add i64 %b3, 1
  %b3_2 = add i64 %b3, 2
  %pxp = getelementptr float, ptr %p_arr, i64 %b3
  %pyp = getelementptr float, ptr %p_arr, i64 %b3_1
  %pzp = getelementptr float, ptr %p_arr, i64 %b3_2
  %px = load float, ptr %pxp, align 4
  %py = load float, ptr %pyp, align 4
  %pz = load float, ptr %pzp, align 4
  call void @fmt_f32_compact(ptr %obuf, float %px)
  %vc1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %py)
  %vc2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %pz)
  %ve = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_end_br)
  %vlen = load i32, ptr %olp, align 4
  %vfl = icmp sge i32 %vlen, 65536
  br i1 %vfl, label %vp_fl, label %vp_next
vp_fl:
  call void @flush_fd(i64 1, ptr %obuf)
  br label %vp_next
vp_next:
  %vi1 = add i32 %vi, 1
  br label %vp_loop

vn_chk:
  %has_n = icmp ne ptr %n_arr, null
  br i1 %has_n, label %vn_loop, label %vu_chk
vn_loop:
  %ni = phi i32 [ 0, %vn_chk ], [ %ni1, %vn_next ]
  %nm = icmp slt i32 %ni, %nv
  br i1 %nm, label %vn_body, label %vu_chk
vn_body:
  %vn0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_cat_vn)
  %ni64 = sext i32 %ni to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %ni64)
  %vn1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_colon_br)
  %nb3 = mul i64 %ni64, 3
  %nb3_1 = add i64 %nb3, 1
  %nb3_2 = add i64 %nb3, 2
  %nxp = getelementptr float, ptr %n_arr, i64 %nb3
  %nyp = getelementptr float, ptr %n_arr, i64 %nb3_1
  %nzp = getelementptr float, ptr %n_arr, i64 %nb3_2
  %nx = load float, ptr %nxp, align 4
  %ny = load float, ptr %nyp, align 4
  %nz = load float, ptr %nzp, align 4
  call void @fmt_f32_compact(ptr %obuf, float %nx)
  %nc1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %ny)
  %nc2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %nz)
  %ne = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_end_br)
  %nlen = load i32, ptr %olp, align 4
  %nfl = icmp sge i32 %nlen, 65536
  br i1 %nfl, label %vn_fl, label %vn_next
vn_fl:
  call void @flush_fd(i64 1, ptr %obuf)
  br label %vn_next
vn_next:
  %ni1 = add i32 %ni, 1
  br label %vn_loop

vu_chk:
  %has_uv = icmp ne ptr %uv_arr, null
  br i1 %has_uv, label %vu_loop, label %done
vu_loop:
  %ui = phi i32 [ 0, %vu_chk ], [ %ui1, %vu_next ]
  %um = icmp slt i32 %ui, %nv
  br i1 %um, label %vu_body, label %done
vu_body:
  %vu0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_cat_vu)
  %ui64 = sext i32 %ui to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %ui64)
  %vu1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_colon_br)
  %ub2 = shl i64 %ui64, 1
  %ub2_1 = add i64 %ub2, 1
  %uxp = getelementptr float, ptr %uv_arr, i64 %ub2
  %uyp = getelementptr float, ptr %uv_arr, i64 %ub2_1
  %ux = load float, ptr %uxp, align 4
  %uy = load float, ptr %uyp, align 4
  call void @fmt_f32_compact(ptr %obuf, float %ux)
  %uc1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %uy)
  %ue = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_end_br)
  %ulen = load i32, ptr %olp, align 4
  %ufl = icmp sge i32 %ulen, 65536
  br i1 %ufl, label %vu_fl, label %vu_next
vu_fl:
  call void @flush_fd(i64 1, ptr %obuf)
  br label %vu_next
vu_next:
  %ui1 = add i32 %ui, 1
  br label %vu_loop

done:
  call void @flush_fd(i64 1, ptr %obuf)
  call void @lml_buf_free(ptr %obuf)
  call void @lml_ply_triquad_free(ptr %mesh)
  ret i32 0
}

; ============================================================================
; Subcommand: info
; ============================================================================

define internal i32 @cmd_info(i32 %argc, ptr %argv) nounwind {
entry:
  %mesh = alloca %struct.TriQuadMesh, align 8
  %obuf = alloca %struct.LmlByteBuf, align 8
  call void @lml_buf_init(ptr %obuf)
  br label %file_loop

file_loop:
  %fi = phi i32 [ 2, %entry ], [ %fi1, %file_next ]
  %fmore = icmp slt i32 %fi, %argc
  br i1 %fmore, label %file_body, label %all_done

file_body:
  %fi64 = sext i32 %fi to i64
  %ap = getelementptr ptr, ptr %argv, i64 %fi64
  %fname = load ptr, ptr %ap, align 8
  %ok = call i32 @lml_ply_triquad_read_file(ptr %fname, ptr %mesh)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %print_info, label %err_read
err_read:
  call void @flush_fd(i64 1, ptr %obuf)
  call void @lml_buf_free(ptr %obuf)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_read_err)
  ret i32 1

print_info:
  %nv_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 0
  %p_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 2
  %n_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 3
  %uv_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 4
  %nti_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 5
  %ti_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 7
  %nqi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 8
  %qi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 10
  %nfi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 11

  %nv = load i32, ptr %nv_p, align 4
  %p_arr = load ptr, ptr %p_p, align 8
  %n_arr = load ptr, ptr %n_p, align 8
  %uv_arr = load ptr, ptr %uv_p, align 8
  %nti = load i32, ptr %nti_p, align 4
  %ti_arr = load ptr, ptr %ti_p, align 8
  %nqi = load i32, ptr %nqi_p, align 4
  %qi_arr = load ptr, ptr %qi_p, align 8
  %nfi = load i32, ptr %nfi_p, align 4

  %ntris = sdiv i32 %nti, 3
  %nquads = sdiv i32 %nqi, 4
  %has_n = icmp ne ptr %n_arr, null
  %has_uv = icmp ne ptr %uv_arr, null
  %n_cnt = select i1 %has_n, i32 %nv, i32 0
  %uv_cnt = select i1 %has_uv, i32 %nv, i32 0

  %o0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr %fname)
  %o1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_colon_nl)
  %o2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_tri)
  %nt64 = sext i32 %ntris to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %nt64)
  %o3 = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %o4 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_quad)
  %nq64 = sext i32 %nquads to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %nq64)
  %o5 = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %o6 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_vp)
  %nv64 = sext i32 %nv to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %nv64)
  %o7 = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %o8 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_vn)
  %nc64 = sext i32 %n_cnt to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %nc64)
  %o9 = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %o10 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_vu)
  %uc64 = sext i32 %uv_cnt to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %uc64)
  %o11 = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  %o12 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_fi)
  %nfi64 = sext i32 %nfi to i64
  call void @lml_fmt_i64(ptr %obuf, i64 %nfi64)
  %o13 = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)

  ; Mark used vertices
  %u_sz0 = icmp sle i64 %nv64, 0
  %u_sz = select i1 %u_sz0, i64 1, i64 %nv64
  %used = call ptr @lml_alloc_zero(i64 %u_sz)
  %u_null = icmp eq ptr %used, null
  br i1 %u_null, label %err_info_oom, label %mt_loop
err_info_oom:
  call void @lml_buf_free(ptr %obuf)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @pbrt_err(ptr @s_err_oom)
  ret i32 1
mt_loop:
  %mti = phi i32 [ 0, %print_info ], [ %mti1, %mt_step ]
  %mtm = icmp slt i32 %mti, %nti
  br i1 %mtm, label %mt_step, label %mq_loop
mt_step:
  %mti64 = sext i32 %mti to i64
  %mtp = getelementptr i32, ptr %ti_arr, i64 %mti64
  %mtv = load i32, ptr %mtp, align 4
  %mtv64 = sext i32 %mtv to i64
  %up_t = getelementptr i8, ptr %used, i64 %mtv64
  store i8 1, ptr %up_t, align 1
  %mti1 = add i32 %mti, 1
  br label %mt_loop

mq_loop:
  %mqi = phi i32 [ 0, %mt_loop ], [ %mqi1, %mq_step ]
  %mqm = icmp slt i32 %mqi, %nqi
  br i1 %mqm, label %mq_step, label %unused_loop
mq_step:
  %mqi64 = sext i32 %mqi to i64
  %mqp = getelementptr i32, ptr %qi_arr, i64 %mqi64
  %mqv = load i32, ptr %mqp, align 4
  %mqv64 = sext i32 %mqv to i64
  %up_q = getelementptr i8, ptr %used, i64 %mqv64
  store i8 1, ptr %up_q, align 1
  %mqi1 = add i32 %mqi, 1
  br label %mq_loop

unused_loop:
  %ui = phi i32 [ 0, %mq_loop ], [ %ui1, %unused_next ]
  %um = icmp slt i32 %ui, %nv
  br i1 %um, label %unused_chk, label %bounds_init
unused_chk:
  %ui64 = sext i32 %ui to i64
  %up_u = getelementptr i8, ptr %used, i64 %ui64
  %uv_b = load i8, ptr %up_u, align 1
  %not_used = icmp eq i8 %uv_b, 0
  br i1 %not_used, label %emit_unused, label %unused_next
emit_unused:
  %un0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_un0)
  call void @lml_fmt_i64(ptr %obuf, i64 %ui64)
  %un1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_un1)
  br label %unused_next
unused_next:
  %ui1 = add i32 %ui, 1
  br label %unused_loop

bounds_init:
  call void @lml_free(ptr %used)
  br label %bb_loop
bb_loop:
  %bi = phi i32 [ 0, %bounds_init ], [ %bi1, %bb_step ]
  %mnx = phi float [ 0x7FF0000000000000, %bounds_init ], [ %mnx1, %bb_step ]
  %mny = phi float [ 0x7FF0000000000000, %bounds_init ], [ %mny1, %bb_step ]
  %mnz = phi float [ 0x7FF0000000000000, %bounds_init ], [ %mnz1, %bb_step ]
  %mxx = phi float [ 0xFFF0000000000000, %bounds_init ], [ %mxx1, %bb_step ]
  %mxy = phi float [ 0xFFF0000000000000, %bounds_init ], [ %mxy1, %bb_step ]
  %mxz = phi float [ 0xFFF0000000000000, %bounds_init ], [ %mxz1, %bb_step ]
  %bm = icmp slt i32 %bi, %nv
  br i1 %bm, label %bb_step, label %emit_bb
bb_step:
  %bi64 = sext i32 %bi to i64
  %bb3 = mul i64 %bi64, 3
  %bb3_1 = add i64 %bb3, 1
  %bb3_2 = add i64 %bb3, 2
  %pxp = getelementptr float, ptr %p_arr, i64 %bb3
  %pyp = getelementptr float, ptr %p_arr, i64 %bb3_1
  %pzp = getelementptr float, ptr %p_arr, i64 %bb3_2
  %px = load float, ptr %pxp, align 4
  %py = load float, ptr %pyp, align 4
  %pz = load float, ptr %pzp, align 4
  %lx = fcmp olt float %px, %mnx
  %ly = fcmp olt float %py, %mny
  %lz = fcmp olt float %pz, %mnz
  %gx = fcmp ogt float %px, %mxx
  %gy = fcmp ogt float %py, %mxy
  %gz = fcmp ogt float %pz, %mxz
  %mnx1 = select i1 %lx, float %px, float %mnx
  %mny1 = select i1 %ly, float %py, float %mny
  %mnz1 = select i1 %lz, float %pz, float %mnz
  %mxx1 = select i1 %gx, float %px, float %mxx
  %mxy1 = select i1 %gy, float %py, float %mxy
  %mxz1 = select i1 %gz, float %pz, float %mxz
  %bi1 = add i32 %bi, 1
  br label %bb_loop

emit_bb:
  %b0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_bb0)
  call void @fmt_f32_compact(ptr %obuf, float %mnx)
  %bc0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %mny)
  %bc1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %mnz)
  %b1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_bb1)
  call void @fmt_f32_compact(ptr %obuf, float %mxx)
  %bc2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %mxy)
  %bc3 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f32_compact(ptr %obuf, float %mxz)
  %b2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_inf_bb2)
  call void @flush_fd(i64 1, ptr %obuf)
  call void @lml_ply_triquad_free(ptr %mesh)
  br label %file_next

file_next:
  %fi1 = add i32 %fi, 1
  br label %file_loop

all_done:
  call void @lml_buf_free(ptr %obuf)
  ret i32 0
}

; ============================================================================
; Subcommand: split
; ============================================================================

define internal i32 @cmd_split(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %opt_val = alloca ptr, align 8
  %tmp_i64 = alloca i64, align 8
  %tmp_endp = alloca ptr, align 8
  %mesh = alloca %struct.TriQuadMesh, align 8
  %sub = alloca %struct.TriQuadMesh, align 8
  %ebuf = alloca %struct.LmlByteBuf, align 8
  %base_buf = alloca %struct.LmlByteBuf, align 8
  %path_buf = alloca %struct.LmlByteBuf, align 8

  store i32 2, ptr %idx, align 4
  br label %arg_loop

arg_loop:
  %in_ply = phi ptr [ null, %entry ], [ %in_ply_n, %arg_next ]
  %out_base = phi ptr [ null, %entry ], [ %out_base_n, %arg_next ]
  %max_faces = phi i32 [ 1000000, %entry ], [ %max_faces_n, %arg_next ]
  %ci = load i32, ptr %idx, align 4
  %am = icmp slt i32 %ci, %argc
  br i1 %am, label %arg_body, label %args_done

arg_body:
  %m_mf = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_maxfaces, ptr %opt_val)
  %mf_emp = icmp eq i32 %m_mf, -2
  br i1 %mf_emp, label %err_empty, label %chk_mf_miss
chk_mf_miss:
  %mf_miss = icmp slt i32 %m_mf, 0
  br i1 %mf_miss, label %err_miss, label %chk_mf_hit
chk_mf_hit:
  %mf_hit = icmp sgt i32 %m_mf, 0
  br i1 %mf_hit, label %take_mf, label %chk_ob
take_mf:
  %mf_s = load ptr, ptr %opt_val, align 8
  %mf_ok = call i32 @lml_parse_i64(ptr %mf_s, ptr %tmp_endp, ptr %tmp_i64)
  %mf_bad = icmp eq i32 %mf_ok, 0
  br i1 %mf_bad, label %err_num, label %mf_chk_end
mf_chk_end:
  %mf_ep = load ptr, ptr %tmp_endp, align 8
  %mf_ep_n = icmp eq ptr %mf_ep, null
  br i1 %mf_ep_n, label %err_num, label %mf_chk_c
mf_chk_c:
  %mf_ec = load i8, ptr %mf_ep, align 1
  %mf_ebad = icmp ne i8 %mf_ec, 0
  %mf64 = load i64, ptr %tmp_i64, align 8
  %mf_lo = icmp slt i64 %mf64, -2147483648
  %mf_hi = icmp sgt i64 %mf64, 2147483647
  %mf_oor = or i1 %mf_lo, %mf_hi
  %mf_inv = or i1 %mf_ebad, %mf_oor
  br i1 %mf_inv, label %err_num, label %mf_val
mf_val:
  %mf32 = trunc i64 %mf64 to i32
  br label %arg_next

chk_ob:
  %m_ob = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_outbase, ptr %opt_val)
  %ob_emp = icmp eq i32 %m_ob, -2
  br i1 %ob_emp, label %err_empty, label %chk_ob_miss
chk_ob_miss:
  %ob_miss = icmp slt i32 %m_ob, 0
  br i1 %ob_miss, label %err_miss, label %chk_ob_hit
chk_ob_hit:
  %ob_hit = icmp sgt i32 %m_ob, 0
  br i1 %ob_hit, label %take_ob, label %pos_arg
take_ob:
  %ob_s = load ptr, ptr %opt_val, align 8
  br label %arg_next

pos_arg:
  %ci64 = sext i32 %ci to i64
  %ap = getelementptr ptr, ptr %argv, i64 %ci64
  %arg = load ptr, ptr %ap, align 8
  %ac0 = load i8, ptr %arg, align 1
  %is_opt = icmp eq i8 %ac0, 45
  br i1 %is_opt, label %err_unk_opt, label %chk_has_in
chk_has_in:
  %has_in = icmp ne ptr %in_ply, null
  br i1 %has_in, label %err_extra, label %arg_next
err_unk_opt:
  call void @usage_msg2(ptr %arg, ptr @s_unk_opt)
  unreachable
err_extra:
  call void @usage_msg2(ptr %arg, ptr @s_unexp_arg)
  unreachable
err_miss:
  call void @usage_msg2(ptr @s_miss_val, ptr null)
  unreachable
err_empty:
  call void @usage_msg2(ptr @s_empty_val, ptr null)
  unreachable
err_num:
  call void @usage_msg2(ptr @s_bad_num, ptr null)
  unreachable

arg_next:
  %in_ply_n = phi ptr [ %in_ply, %mf_val ], [ %in_ply, %take_ob ], [ %arg, %chk_has_in ]
  %out_base_n = phi ptr [ %out_base, %mf_val ], [ %ob_s, %take_ob ], [ %out_base, %chk_has_in ]
  %max_faces_n = phi i32 [ %mf32, %mf_val ], [ %max_faces, %take_ob ], [ %max_faces, %chk_has_in ]
  %ci_c = load i32, ptr %idx, align 4
  %ci_n = add i32 %ci_c, 1
  store i32 %ci_n, ptr %idx, align 4
  br label %arg_loop

args_done:
  %no_in = icmp eq ptr %in_ply, null
  br i1 %no_in, label %err_noin, label %chk_mf_pos
err_noin:
  call void @usage_msg2(ptr @s_need_src, ptr null)
  unreachable
chk_mf_pos:
  %mf_le0 = icmp sle i32 %max_faces, 0
  br i1 %mf_le0, label %err_bad_mf, label %prep_base
err_bad_mf:
  call void @usage_msg2(ptr @s_bad_maxfaces, ptr null)
  unreachable

prep_base:
  call void @lml_buf_init(ptr %base_buf)
  %has_ob = icmp ne ptr %out_base, null
  br i1 %has_ob, label %use_ob, label %strip_ext
use_ob:
  %bo = call i32 @lml_buf_push_cstr(ptr %base_buf, ptr %out_base)
  br label %do_read
strip_ext:
  ; Strip extension after last '/' (if a '.' follows the last '/')
  %in_len = call i32 @lml_str_len(ptr %in_ply)
  br label %se_loop
se_loop:
  %si = phi i32 [ %in_len, %strip_ext ], [ %si1, %se_chk_sl ]
  %gt0 = icmp sgt i32 %si, 0
  br i1 %gt0, label %se_step, label %se_copy_all
se_step:
  %si1 = sub i32 %si, 1
  %si64 = sext i32 %si1 to i64
  %sp = getelementptr i8, ptr %in_ply, i64 %si64
  %sc = load i8, ptr %sp, align 1
  %is_dot = icmp eq i8 %sc, 46
  br i1 %is_dot, label %se_cut, label %se_chk_sl
se_chk_sl:
  %is_sl = icmp eq i8 %sc, 47
  %is_bsl = icmp eq i8 %sc, 92
  %is_sep = or i1 %is_sl, %is_bsl
  br i1 %is_sep, label %se_copy_all, label %se_loop
se_cut:
  %bc = call i32 @lml_buf_push_bytes(ptr %base_buf, ptr %in_ply, i32 %si1)
  br label %do_read
se_copy_all:
  %ba = call i32 @lml_buf_push_bytes(ptr %base_buf, ptr %in_ply, i32 %in_len)
  br label %do_read

do_read:
  %bz = call i32 @lml_buf_push_u8(ptr %base_buf, i8 0)
  %bb_dp = getelementptr %struct.LmlByteBuf, ptr %base_buf, i64 0, i32 0
  %base_str = load ptr, ptr %bb_dp, align 8
  %ok = call i32 @lml_ply_triquad_read_file(ptr %in_ply, ptr %mesh)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %chk_mesh, label %err_read
err_read:
  call void @lml_buf_free(ptr %base_buf)
  call void @pbrt_err(ptr %in_ply)
  call void @pbrt_err(ptr @s_read_err)
  ret i32 1

chk_mesh:
  %nqi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 8
  %nfi_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 11
  %nqi = load i32, ptr %nqi_p, align 4
  %nfi = load i32, ptr %nfi_p, align 4
  %has_q = icmp sgt i32 %nqi, 0
  br i1 %has_q, label %err_quad, label %chk_fi
err_quad:
  call void @pbrt_err(ptr %in_ply)
  call void @pbrt_err(ptr @s_split_quad)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 1
chk_fi:
  %has_fi = icmp sgt i32 %nfi, 0
  br i1 %has_fi, label %err_fi, label %chk_nfaces
err_fi:
  call void @pbrt_err(ptr %in_ply)
  call void @pbrt_err(ptr @s_split_fi)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 1

chk_nfaces:
  %nv_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 0
  %p_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 2
  %n_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 3
  %uv_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 4
  %nti_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 5
  %ti_p = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 7
  %nv = load i32, ptr %nv_p, align 4
  %p_arr = load ptr, ptr %p_p, align 8
  %n_arr = load ptr, ptr %n_p, align 8
  %uv_arr = load ptr, ptr %uv_p, align 8
  %nti = load i32, ptr %nti_p, align 4
  %ti_arr = load ptr, ptr %ti_p, align 8
  %nfaces = sdiv i32 %nti, 3
  call void @lml_buf_init(ptr %ebuf)
  %no_split = icmp sle i32 %nfaces, %max_faces
  br i1 %no_split, label %emit_nosplit, label %do_split
emit_nosplit:
  %e0 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr %in_ply)
  %e1 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr @s_split_n0)
  %nf64 = sext i32 %nfaces to i64
  call void @lml_fmt_i64(ptr %ebuf, i64 %nf64)
  %e2 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr @s_split_n1)
  call void @flush_fd(i64 2, ptr %ebuf)
  call void @lml_buf_free(ptr %ebuf)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 0

do_split:
  %nf64_2 = sext i32 %nfaces to i64
  %mf64_2 = sext i32 %max_faces to i64
  %num0 = add i64 %nf64_2, %mf64_2
  %num1 = sub i64 %num0, 1
  %nm64 = sdiv i64 %num1, %mf64_2
  %nmeshes = trunc i64 %nm64 to i32
  %e3 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr %in_ply)
  %e4 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr @s_split_n0)
  call void @lml_fmt_i64(ptr %ebuf, i64 %nf64_2)
  %e5 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr @s_split_y1)
  call void @lml_fmt_i64(ptr %ebuf, i64 %nm64)
  %e6 = call i32 @lml_buf_push_cstr(ptr %ebuf, ptr @s_split_y2)
  call void @flush_fd(i64 2, ptr %ebuf)
  call void @lml_buf_free(ptr %ebuf)

  %nfpm = sdiv i32 %nfaces, %nmeshes
  %rem = srem i32 %nfaces, %nmeshes
  %nv64 = sext i32 %nv to i64
  %rm_bytes0 = shl i64 %nv64, 2
  %rm_z = icmp sle i64 %rm_bytes0, 0
  %rm_bytes = select i1 %rm_z, i64 4, i64 %rm_bytes0
  %remap = call ptr @lml_alloc_zero(i64 %rm_bytes)
  %rm_null = icmp eq ptr %remap, null
  br i1 %rm_null, label %err_split_oom0, label %split_init
err_split_oom0:
  call void @pbrt_err(ptr @s_err_oom)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 1
split_init:
  %has_n = icmp ne ptr %n_arr, null
  %has_uv = icmp ne ptr %uv_arr, null
  call void @lml_buf_init(ptr %path_buf)
  br label %mesh_loop

mesh_loop:
  %mi = phi i32 [ 0, %split_init ], [ %mi1, %mesh_next ]
  %mm = icmp slt i32 %mi, %nmeshes
  br i1 %mm, label %mesh_body, label %split_done

mesh_body:
  ; Fill remap with -1 (0xFF bytes)
  call void @llvm.memset.p0.i8.i64(ptr %remap, i8 -1, i64 %rm_bytes, i1 false)
  %mi_lt_rem = icmp slt i32 %mi, %rem
  %extra_before = select i1 %mi_lt_rem, i32 %mi, i32 %rem
  %extra_here = select i1 %mi_lt_rem, i32 1, i32 0
  %first_f0 = mul i32 %mi, %nfpm
  %first_f = add i32 %first_f0, %extra_before
  %last_f0 = add i32 %first_f, %nfpm
  %last_f = add i32 %last_f0, %extra_here
  %sub_nf = sub i32 %last_f, %first_f
  %sub_ni = mul i32 %sub_nf, 3
  %sub_ni64 = sext i32 %sub_ni to i64
  %sub_ibytes0 = shl i64 %sub_ni64, 2
  %sub_iz = icmp sle i64 %sub_ibytes0, 0
  %sub_ibytes = select i1 %sub_iz, i64 4, i64 %sub_ibytes0
  %sub_ti = call ptr @lml_alloc_zero(i64 %sub_ibytes)
  ; Max verts in this chunk <= min(nv, sub_ni)
  %mv_lt = icmp slt i32 %sub_ni, %nv
  %max_sv = select i1 %mv_lt, i32 %sub_ni, i32 %nv
  %max_sv64 = sext i32 %max_sv to i64
  %svp_b0 = mul i64 %max_sv64, 12
  %svp_z = icmp sle i64 %svp_b0, 0
  %svp_b = select i1 %svp_z, i64 12, i64 %svp_b0
  %sub_p = call ptr @lml_alloc_zero(i64 %svp_b)
  br i1 %has_n, label %al_sn, label %no_sn
al_sn:
  %sn_ptr = call ptr @lml_alloc_zero(i64 %svp_b)
  br label %chk_suv
no_sn:
  br label %chk_suv
chk_suv:
  %sub_n = phi ptr [ %sn_ptr, %al_sn ], [ null, %no_sn ]
  br i1 %has_uv, label %al_suv, label %no_suv
al_suv:
  %suv_b0 = shl i64 %max_sv64, 3
  %suv_z = icmp sle i64 %suv_b0, 0
  %suv_b = select i1 %suv_z, i64 8, i64 %suv_b0
  %suv_ptr = call ptr @lml_alloc_zero(i64 %suv_b)
  br label %chk_sub_alloc
no_suv:
  br label %chk_sub_alloc
chk_sub_alloc:
  %sub_uv = phi ptr [ %suv_ptr, %al_suv ], [ null, %no_suv ]
  %sti_n = icmp eq ptr %sub_ti, null
  %sp_n = icmp eq ptr %sub_p, null
  %sn_n0 = icmp eq ptr %sub_n, null
  %sn_n = and i1 %has_n, %sn_n0
  %su_n0 = icmp eq ptr %sub_uv, null
  %su_n = and i1 %has_uv, %su_n0
  %sa0 = or i1 %sti_n, %sp_n
  %sa1 = or i1 %sn_n, %su_n
  %sub_oom = or i1 %sa0, %sa1
  br i1 %sub_oom, label %err_sub_oom, label %remap_init
err_sub_oom:
  call void @lml_free(ptr %sub_ti)
  call void @lml_free(ptr %sub_p)
  call void @lml_free(ptr %sub_n)
  call void @lml_free(ptr %sub_uv)
  call void @pbrt_err(ptr @s_err_oom)
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_free(ptr %remap)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 1

remap_init:
  %vi_start = mul i32 %first_f, 3
  %vi_end = mul i32 %last_f, 3
  br label %rm_loop

rm_loop:
  %vi = phi i32 [ %vi_start, %remap_init ], [ %vi1, %rm_next ]
  %sub_nv = phi i32 [ 0, %remap_init ], [ %sub_nv1, %rm_next ]
  %rmm = icmp slt i32 %vi, %vi_end
  br i1 %rmm, label %rm_body, label %write_sub

rm_body:
  %vi64 = sext i32 %vi to i64
  %orig_ip = getelementptr i32, ptr %ti_arr, i64 %vi64
  %orig_i = load i32, ptr %orig_ip, align 4
  %oi64 = sext i32 %orig_i to i64
  %rmp = getelementptr i32, ptr %remap, i64 %oi64
  %mapped = load i32, ptr %rmp, align 4
  %seen = icmp ne i32 %mapped, -1
  br i1 %seen, label %use_mapped, label %add_vert

use_mapped:
  br label %st_idx

add_vert:
  store i32 %sub_nv, ptr %rmp, align 4
  %snv64 = sext i32 %sub_nv to i64
  %sb3 = mul i64 %snv64, 3
  %ob3 = mul i64 %oi64, 3
  %sp_dst = getelementptr float, ptr %sub_p, i64 %sb3
  %sp_src = getelementptr float, ptr %p_arr, i64 %ob3
  call void @llvm.memcpy.p0.p0.i64(ptr %sp_dst, ptr %sp_src, i64 12, i1 false)
  br i1 %has_n, label %cp_n, label %chk_cp_uv
cp_n:
  %sn_dst = getelementptr float, ptr %sub_n, i64 %sb3
  %sn_src = getelementptr float, ptr %n_arr, i64 %ob3
  call void @llvm.memcpy.p0.p0.i64(ptr %sn_dst, ptr %sn_src, i64 12, i1 false)
  br label %chk_cp_uv
chk_cp_uv:
  br i1 %has_uv, label %cp_uv, label %inc_snv
cp_uv:
  %sb2 = shl i64 %snv64, 1
  %ob2 = shl i64 %oi64, 1
  %su_dst = getelementptr float, ptr %sub_uv, i64 %sb2
  %su_src = getelementptr float, ptr %uv_arr, i64 %ob2
  call void @llvm.memcpy.p0.p0.i64(ptr %su_dst, ptr %su_src, i64 8, i1 false)
  br label %inc_snv
inc_snv:
  %sub_nv_inc = add i32 %sub_nv, 1
  br label %st_idx

st_idx:
  %out_idx = phi i32 [ %mapped, %use_mapped ], [ %sub_nv, %inc_snv ]
  %sub_nv1 = phi i32 [ %sub_nv, %use_mapped ], [ %sub_nv_inc, %inc_snv ]
  %local_i = sub i32 %vi, %vi_start
  %local_i64 = sext i32 %local_i to i64
  %dst_ip = getelementptr i32, ptr %sub_ti, i64 %local_i64
  store i32 %out_idx, ptr %dst_ip, align 4
  br label %rm_next

rm_next:
  %vi1 = add i32 %vi, 1
  br label %rm_loop

write_sub:
  store %struct.TriQuadMesh zeroinitializer, ptr %sub, align 8
  %sf0 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 0
  %sf1 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 1
  %sf2 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 2
  %sf3 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 3
  %sf4 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 4
  %sf5 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 5
  %sf6 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 6
  %sf7 = getelementptr %struct.TriQuadMesh, ptr %sub, i64 0, i32 7
  store i32 %sub_nv, ptr %sf0, align 4
  store i32 %sub_nv, ptr %sf1, align 4
  store ptr %sub_p, ptr %sf2, align 8
  store ptr %sub_n, ptr %sf3, align 8
  store ptr %sub_uv, ptr %sf4, align 8
  store i32 %sub_ni, ptr %sf5, align 4
  store i32 %sub_ni, ptr %sf6, align 4
  store ptr %sub_ti, ptr %sf7, align 8

  ; Build path: <base_str>-<mi:03d>.ply
  call void @lml_buf_clear(ptr %path_buf)
  %p0 = call i32 @lml_buf_push_cstr(ptr %path_buf, ptr %base_str)
  %p1 = call i32 @lml_buf_push_u8(ptr %path_buf, i8 45) ; '-'
  %lt100 = icmp slt i32 %mi, 100
  br i1 %lt100, label %pad0, label %emit_mi
pad0:
  %pz0 = call i32 @lml_buf_push_u8(ptr %path_buf, i8 48)
  %lt10 = icmp slt i32 %mi, 10
  br i1 %lt10, label %pad1, label %emit_mi
pad1:
  %pz1 = call i32 @lml_buf_push_u8(ptr %path_buf, i8 48)
  br label %emit_mi
emit_mi:
  %mi64 = sext i32 %mi to i64
  call void @lml_fmt_i64(ptr %path_buf, i64 %mi64)
  %pe = call i32 @lml_buf_push_cstr(ptr %path_buf, ptr @s_ply_ext)
  %pn = call i32 @lml_buf_push_u8(ptr %path_buf, i8 0)
  %pdp = getelementptr %struct.LmlByteBuf, ptr %path_buf, i64 0, i32 0
  %out_path = load ptr, ptr %pdp, align 8

  %w_ok = call i32 @lml_ply_triquad_write_file(ptr %out_path, ptr %sub)
  call void @lml_ply_triquad_free(ptr %sub)
  %w_bad = icmp eq i32 %w_ok, 0
  br i1 %w_bad, label %err_wr, label %mesh_next
err_wr:
  call void @pbrt_err(ptr %out_path)
  call void @pbrt_err(ptr @s_wr_err)
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_free(ptr %remap)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 1

mesh_next:
  %mi1 = add i32 %mi, 1
  br label %mesh_loop

split_done:
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_free(ptr %remap)
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @lml_buf_free(ptr %base_buf)
  ret i32 0
}

; ============================================================================
; Subcommand: displace
; ============================================================================

define internal i32 @cmd_displace(i32 %argc, ptr %argv) nounwind {
entry:
  %idx = alloca i32, align 4
  %opt_val = alloca ptr, align 8
  %tmp_f64 = alloca double, align 8
  %tmp_endp = alloca ptr, align 8
  %mesh = alloca %struct.TriQuadMesh, align 8
  %img = alloca %struct.PbrtImage, align 8

  store i32 2, ptr %idx, align 4
  br label %arg_loop

arg_loop:
  %fname = phi ptr [ null, %entry ], [ %fname_n, %arg_next ]
  %img_fn = phi ptr [ null, %entry ], [ %img_fn_n, %arg_next ]
  %out_fn = phi ptr [ null, %entry ], [ %out_fn_n, %arg_next ]
  %scale = phi float [ 1.0, %entry ], [ %scale_n, %arg_next ]
  %uv_scale = phi float [ 1.0, %entry ], [ %uv_scale_n, %arg_next ]
  %edge_len = phi float [ 1.0, %entry ], [ %edge_len_n, %arg_next ]
  %ci = load i32, ptr %idx, align 4
  %am = icmp slt i32 %ci, %argc
  br i1 %am, label %arg_body, label %args_done

arg_body:
  %m0 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_scale, ptr %opt_val)
  %m0_emp = icmp eq i32 %m0, -2
  br i1 %m0_emp, label %err_empty, label %chk_m0_miss
chk_m0_miss:
  %m0_miss = icmp slt i32 %m0, 0
  br i1 %m0_miss, label %err_miss, label %chk_m0
chk_m0:
  %m0_hit = icmp sgt i32 %m0, 0
  br i1 %m0_hit, label %take_sc, label %opt1
take_sc:
  %s0 = load ptr, ptr %opt_val, align 8
  %ok0 = call i32 @lml_parse_f64(ptr %s0, ptr %tmp_endp, ptr %tmp_f64)
  %b0 = icmp eq i32 %ok0, 0
  br i1 %b0, label %err_num, label %sc_chk_end
sc_chk_end:
  %ep0 = load ptr, ptr %tmp_endp, align 8
  %ep0_n = icmp eq ptr %ep0, null
  br i1 %ep0_n, label %err_num, label %sc_chk_fin
sc_chk_fin:
  %ec0 = load i8, ptr %ep0, align 1
  %eb0 = icmp ne i8 %ec0, 0
  %d0 = load double, ptr %tmp_f64, align 8
  %f0 = fptrunc double %d0 to float
  %af0 = call double @llvm.fabs.f64(double %d0)
  %d0_nf = fcmp uge double %af0, 0x7FF0000000000000
  %f0_nf = fcmp uge float %f0, 0x7FF0000000000000
  %f0_nnf = fcmp ule float %f0, 0xFFF0000000000000
  %sc_b0 = or i1 %eb0, %d0_nf
  %sc_b1 = or i1 %f0_nf, %f0_nnf
  %sc_bad = or i1 %sc_b0, %sc_b1
  br i1 %sc_bad, label %err_num, label %sc_ok
sc_ok:
  br label %arg_next

opt1:
  %m1 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_uvscale, ptr %opt_val)
  %m1_emp = icmp eq i32 %m1, -2
  br i1 %m1_emp, label %err_empty, label %chk_m1_miss
chk_m1_miss:
  %m1_miss = icmp slt i32 %m1, 0
  br i1 %m1_miss, label %err_miss, label %chk_m1
chk_m1:
  %m1_hit = icmp sgt i32 %m1, 0
  br i1 %m1_hit, label %take_uvs, label %opt2
take_uvs:
  %s1 = load ptr, ptr %opt_val, align 8
  %ok1 = call i32 @lml_parse_f64(ptr %s1, ptr %tmp_endp, ptr %tmp_f64)
  %b1 = icmp eq i32 %ok1, 0
  br i1 %b1, label %err_num, label %uvs_chk_end
uvs_chk_end:
  %ep1 = load ptr, ptr %tmp_endp, align 8
  %ep1_n = icmp eq ptr %ep1, null
  br i1 %ep1_n, label %err_num, label %uvs_chk_fin
uvs_chk_fin:
  %ec1 = load i8, ptr %ep1, align 1
  %eb1 = icmp ne i8 %ec1, 0
  %d1 = load double, ptr %tmp_f64, align 8
  %f1 = fptrunc double %d1 to float
  %af1 = call double @llvm.fabs.f64(double %d1)
  %d1_nf = fcmp uge double %af1, 0x7FF0000000000000
  %f1_nf = fcmp uge float %f1, 0x7FF0000000000000
  %f1_nnf = fcmp ule float %f1, 0xFFF0000000000000
  %uvs_b0 = or i1 %eb1, %d1_nf
  %uvs_b1 = or i1 %f1_nf, %f1_nnf
  %uvs_bad = or i1 %uvs_b0, %uvs_b1
  br i1 %uvs_bad, label %err_num, label %uvs_ok
uvs_ok:
  br label %arg_next

opt2:
  %m2 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_edgelen, ptr %opt_val)
  %m2_emp = icmp eq i32 %m2, -2
  br i1 %m2_emp, label %err_empty, label %chk_m2_miss
chk_m2_miss:
  %m2_miss = icmp slt i32 %m2, 0
  br i1 %m2_miss, label %err_miss, label %chk_m2
chk_m2:
  %m2_hit = icmp sgt i32 %m2, 0
  br i1 %m2_hit, label %take_el, label %opt3
take_el:
  %s2 = load ptr, ptr %opt_val, align 8
  %ok2 = call i32 @lml_parse_f64(ptr %s2, ptr %tmp_endp, ptr %tmp_f64)
  %b2 = icmp eq i32 %ok2, 0
  br i1 %b2, label %err_num, label %el_chk_end
el_chk_end:
  %ep2 = load ptr, ptr %tmp_endp, align 8
  %ep2_n = icmp eq ptr %ep2, null
  br i1 %ep2_n, label %err_num, label %el_chk_fin
el_chk_fin:
  %ec2 = load i8, ptr %ep2, align 1
  %eb2 = icmp ne i8 %ec2, 0
  br i1 %eb2, label %err_num, label %el_chk_pos
el_chk_pos:
  %d2 = load double, ptr %tmp_f64, align 8
  %f2 = fptrunc double %d2 to float
  %el_gt0 = fcmp ogt float %f2, 0.0
  %el_fin = fcmp olt float %f2, 0x7FF0000000000000
  %el_valid = and i1 %el_gt0, %el_fin
  br i1 %el_valid, label %el_ok, label %err_el
err_el:
  call void @usage_msg2(ptr @s_bad_edgelen, ptr null)
  unreachable
el_ok:
  br label %arg_next

opt3:
  %m3 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_image, ptr %opt_val)
  %m3_emp = icmp eq i32 %m3, -2
  br i1 %m3_emp, label %err_empty, label %chk_m3_miss
chk_m3_miss:
  %m3_miss = icmp slt i32 %m3, 0
  br i1 %m3_miss, label %err_miss, label %chk_m3
chk_m3:
  %m3_hit = icmp sgt i32 %m3, 0
  br i1 %m3_hit, label %take_img, label %opt4
take_img:
  %s3 = load ptr, ptr %opt_val, align 8
  br label %arg_next

opt4:
  %m4 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_outfile, ptr %opt_val)
  %m4_emp = icmp eq i32 %m4, -2
  br i1 %m4_emp, label %err_empty, label %chk_m4_miss
chk_m4_miss:
  %m4_miss = icmp slt i32 %m4, 0
  br i1 %m4_miss, label %err_miss, label %chk_m4
chk_m4:
  %m4_hit = icmp sgt i32 %m4, 0
  br i1 %m4_hit, label %take_out, label %pos_arg
take_out:
  %s4 = load ptr, ptr %opt_val, align 8
  br label %arg_next

pos_arg:
  %ci64 = sext i32 %ci to i64
  %ap = getelementptr ptr, ptr %argv, i64 %ci64
  %arg = load ptr, ptr %ap, align 8
  %ac0 = load i8, ptr %arg, align 1
  %is_opt = icmp eq i8 %ac0, 45
  br i1 %is_opt, label %err_unk_opt, label %chk_has_fn
chk_has_fn:
  %has_fn = icmp ne ptr %fname, null
  br i1 %has_fn, label %err_extra, label %arg_next
err_unk_opt:
  call void @usage_msg2(ptr %arg, ptr @s_unk_opt)
  unreachable
err_extra:
  call void @usage_msg2(ptr %arg, ptr @s_unexp_arg)
  unreachable
err_miss:
  call void @usage_msg2(ptr @s_miss_val, ptr null)
  unreachable
err_empty:
  call void @usage_msg2(ptr @s_empty_val, ptr null)
  unreachable
err_num:
  call void @usage_msg2(ptr @s_bad_num, ptr null)
  unreachable

arg_next:
  %fname_n = phi ptr [ %fname, %sc_ok ], [ %fname, %uvs_ok ], [ %fname, %el_ok ], [ %fname, %take_img ], [ %fname, %take_out ], [ %arg, %chk_has_fn ]
  %img_fn_n = phi ptr [ %img_fn, %sc_ok ], [ %img_fn, %uvs_ok ], [ %img_fn, %el_ok ], [ %s3, %take_img ], [ %img_fn, %take_out ], [ %img_fn, %chk_has_fn ]
  %out_fn_n = phi ptr [ %out_fn, %sc_ok ], [ %out_fn, %uvs_ok ], [ %out_fn, %el_ok ], [ %out_fn, %take_img ], [ %s4, %take_out ], [ %out_fn, %chk_has_fn ]
  %scale_n = phi float [ %f0, %sc_ok ], [ %scale, %uvs_ok ], [ %scale, %el_ok ], [ %scale, %take_img ], [ %scale, %take_out ], [ %scale, %chk_has_fn ]
  %uv_scale_n = phi float [ %uv_scale, %sc_ok ], [ %f1, %uvs_ok ], [ %uv_scale, %el_ok ], [ %uv_scale, %take_img ], [ %uv_scale, %take_out ], [ %uv_scale, %chk_has_fn ]
  %edge_len_n = phi float [ %edge_len, %sc_ok ], [ %edge_len, %uvs_ok ], [ %f2, %el_ok ], [ %edge_len, %take_img ], [ %edge_len, %take_out ], [ %edge_len, %chk_has_fn ]
  %ci_c = load i32, ptr %idx, align 4
  %ci_n = add i32 %ci_c, 1
  store i32 %ci_n, ptr %idx, align 4
  br label %arg_loop

args_done:
  %no_fn = icmp eq ptr %fname, null
  br i1 %no_fn, label %err_nofn, label %chk_out
err_nofn:
  call void @usage_msg2(ptr @s_need_src, ptr null)
  unreachable
chk_out:
  %no_out = icmp eq ptr %out_fn, null
  br i1 %no_out, label %err_noout, label %chk_img
err_noout:
  call void @usage_msg2(ptr @s_need_out, ptr null)
  unreachable
chk_img:
  %no_img = icmp eq ptr %img_fn, null
  br i1 %no_img, label %err_noimg, label %run_disp
err_noimg:
  call void @usage_msg2(ptr @s_need_img, ptr null)
  unreachable

run_disp:
  %m_ok = call i32 @lml_ply_triquad_read_file(ptr %fname, ptr %mesh)
  %m_good = icmp ne i32 %m_ok, 0
  br i1 %m_good, label %rd_img, label %err_rd_ply
err_rd_ply:
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_read_err)
  ret i32 1

rd_img:
  store %struct.PbrtImage zeroinitializer, ptr %img, align 8
  %i_ok = call i32 @pbrt_image_read(ptr %img_fn, ptr %img)
  %i_good = icmp ne i32 %i_ok, 0
  br i1 %i_good, label %do_disp, label %err_rd_img
err_rd_img:
  call void @lml_ply_triquad_free(ptr %mesh)
  call void @pbrt_err(ptr %img_fn)
  call void @pbrt_err(ptr @s_img_err)
  ret i32 1

do_disp:
  %uvp = getelementptr %struct.TriQuadMesh, ptr %mesh, i64 0, i32 4
  %uv = load ptr, ptr %uvp, align 8
  %missing_uv = icmp eq ptr %uv, null
  br i1 %missing_uv, label %err_no_uv, label %run_displace
err_no_uv:
  call void @pbrt_err(ptr @s_err_nouv)
  call void @lml_img_free(ptr %img)
  br label %fail_disp
run_displace:
  call void @lml_parallel_init(i32 0)
  call void @pbrt_ensure_io_hooks()
  %d_ok = call i32 @lml_mesh_displace_triquad_from_image_inplace(ptr %mesh, ptr %img, float %scale, float %uv_scale, float %edge_len)
  call void @lml_parallel_cleanup()
  call void @lml_img_free(ptr %img)
  %d_good = icmp ne i32 %d_ok, 0
  br i1 %d_good, label %do_wr, label %fail_disp
fail_disp:
  call void @lml_ply_triquad_free(ptr %mesh)
  ret i32 1

do_wr:
  %w_ok = call i32 @lml_ply_triquad_write_file(ptr %out_fn, ptr %mesh)
  call void @lml_ply_triquad_free(ptr %mesh)
  %w_good = icmp ne i32 %w_ok, 0
  br i1 %w_good, label %ret0, label %err_wr
err_wr:
  call void @pbrt_err(ptr %out_fn)
  call void @pbrt_err(ptr @s_wr_err)
  ret i32 1
ret0:
  ret i32 0
}

; ============================================================================
; Entrypoint
; ============================================================================

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  %no_cmd = icmp slt i32 %argc, 2
  br i1 %no_cmd, label %show_help, label %dispatch
show_help:
  call void @pbrt_out(ptr @s_help_main)
  ret i32 0

dispatch:
  %a1p = getelementptr ptr, ptr %argv, i64 1
  %cmd = load ptr, ptr %a1p, align 8
  %e_help = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_help)
  %is_help = icmp ne i32 %e_help, 0
  br i1 %is_help, label %do_help, label %c_cat
do_help:
  %rh = call i32 @cmd_help(i32 %argc, ptr %argv)
  ret i32 %rh

c_cat:
  %e_cat = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_cat)
  %is_cat = icmp ne i32 %e_cat, 0
  br i1 %is_cat, label %do_cat, label %c_info
do_cat:
  %rc = call i32 @cmd_cat(i32 %argc, ptr %argv)
  ret i32 %rc

c_info:
  %e_info = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_info)
  %is_info = icmp ne i32 %e_info, 0
  br i1 %is_info, label %do_info, label %c_split
do_info:
  %ri = call i32 @cmd_info(i32 %argc, ptr %argv)
  ret i32 %ri

c_split:
  %e_split = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_split)
  %is_split = icmp ne i32 %e_split, 0
  br i1 %is_split, label %do_split, label %c_disp
do_split:
  %rs = call i32 @cmd_split(i32 %argc, ptr %argv)
  ret i32 %rs

c_disp:
  %e_disp = call i32 @lml_str_eq(ptr %cmd, ptr @s_cmd_displace)
  %is_disp = icmp ne i32 %e_disp, 0
  br i1 %is_disp, label %do_disp, label %unk
do_disp:
  %rd = call i32 @cmd_displace(i32 %argc, ptr %argv)
  ret i32 %rd

unk:
  call void @usage_msg2(ptr %cmd, ptr @s_unk_cmd)
  unreachable
}
