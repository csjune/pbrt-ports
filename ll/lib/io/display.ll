; lib/io/display.ll -- Zero-CRT Linux x86-64 TCP DisplayServer (`tev` protocol)
; Uses raw Linux syscalls (socket=41, connect=42, sendto=44, setsockopt=54, close=3) with zero libc.

%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.LmlByteBuf = type { ptr, i32, i32 }
; sockaddr_in (16 bytes): sin_family (u16=2), sin_port (u16 BE), sin_addr (u32 BE), pad (8B)
%struct.SockAddrIn = type { i16, i16, i32, i64 }
; struct timeval (16 bytes): tv_sec (i64), tv_usec (i64)
%struct.TimeVal = type { i64, i64 }

declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)

@s_localhost = private unnamed_addr constant [10 x i8] c"localhost\00", align 1
@s_ch_y = private unnamed_addr constant [2 x i8] c"Y\00", align 1
@s_ch_r = private unnamed_addr constant [2 x i8] c"R\00", align 1
@s_ch_g = private unnamed_addr constant [2 x i8] c"G\00", align 1
@s_ch_b = private unnamed_addr constant [2 x i8] c"B\00", align 1
@s_ch_a = private unnamed_addr constant [2 x i8] c"A\00", align 1

; Raw Linux x86-64 syscalls
define internal i64 @sys_socket(i64 %domain, i64 %type, i64 %proto) nounwind {
entry:
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 41, i64 %domain, i64 %type, i64 %proto)
  ret i64 %r
}

define internal i64 @sys_setsockopt(i64 %fd, i64 %level, i64 %optname, ptr %optval, i64 %optlen) nounwind {
entry:
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},{r8},~{rcx},~{r11},~{memory}"(i64 54, i64 %fd, i64 %level, i64 %optname, ptr %optval, i64 %optlen)
  ret i64 %r
}

define internal i64 @sys_connect(i64 %fd, ptr %addr, i64 %len) nounwind {
entry:
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 42, i64 %fd, ptr %addr, i64 %len)
  ret i64 %r
}

define internal i64 @sys_sendto(i64 %fd, ptr %buf, i64 %len) nounwind {
entry:
  ; MSG_NOSIGNAL (0x4000 = 16384) avoids SIGPIPE crash if tev closes connection
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},{r8},{r9},~{rcx},~{r11},~{memory}"(i64 44, i64 %fd, ptr %buf, i64 %len, i64 16384, i64 0, i64 0)
  ret i64 %r
}

define internal i64 @sys_close(i64 %fd) nounwind {
entry:
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},~{rcx},~{r11},~{memory}"(i64 3, i64 %fd)
  ret i64 %r
}

define internal i32 @write_all_fd(i64 %fd, ptr %buf, i64 %len) nounwind {
entry:
  br label %loop
loop:
  %off = phi i64 [ 0, %entry ], [ %off1, %cont ], [ %off, %retry_eintr ]
  %done = icmp uge i64 %off, %len
  br i1 %done, label %ok, label %step
step:
  %p = getelementptr i8, ptr %buf, i64 %off
  %rem = sub i64 %len, %off
  %n = call i64 @sys_sendto(i64 %fd, ptr %p, i64 %rem)
  %is_eintr = icmp eq i64 %n, -4
  br i1 %is_eintr, label %retry_eintr, label %chk_n
retry_eintr:
  br label %loop
chk_n:
  %bad = icmp sle i64 %n, 0
  br i1 %bad, label %fail, label %cont
cont:
  %off1 = add i64 %off, %n
  br label %loop
ok:
  ret i32 1
fail:
  ret i32 0
}

; Parse "host:port" (supports "localhost:port" and dotted IPv4 "a.b.c.d:port")
; Outputs network-order IPv4 (u32) and host-order port (i32) ONLY on success; returns 1 on success.
define dso_local i32 @pbrt_display_parse_hostport(ptr %hp, ptr %out_ip_be, ptr %out_port) nounwind {
entry:
  %octs = alloca [4 x i32], align 4
  %null_h = icmp eq ptr %hp, null
  %null_i = icmp eq ptr %out_ip_be, null
  %null_p = icmp eq ptr %out_port, null
  %n01 = or i1 %null_h, %null_i
  %any_null = or i1 %n01, %null_p
  br i1 %any_null, label %fail, label %find_colon

find_colon:
  %p = phi ptr [ %hp, %entry ], [ %p1, %fc_next ]
  %ch = load i8, ptr %p, align 1
  %is_z = icmp eq i8 %ch, 0
  br i1 %is_z, label %fail, label %fc_chk
fc_chk:
  %is_col = icmp eq i8 %ch, 58 ; ':'
  br i1 %is_col, label %parse_port, label %fc_next
fc_next:
  %p1 = getelementptr i8, ptr %p, i64 1
  br label %find_colon

parse_port:
  %port_s = getelementptr i8, ptr %p, i64 1
  br label %pp_loop
pp_loop:
  %pp = phi ptr [ %port_s, %parse_port ], [ %pp1, %pp_step ]
  %pv = phi i32 [ 0, %parse_port ], [ %pv1, %pp_step ]
  %pd_cnt = phi i32 [ 0, %parse_port ], [ %pd_cnt1, %pp_step ]
  %pc = load i8, ptr %pp, align 1
  %is_d0 = icmp uge i8 %pc, 48
  %is_d1 = icmp ule i8 %pc, 57
  %is_d = and i1 %is_d0, %is_d1
  br i1 %is_d, label %pp_step, label %pp_done
pp_step:
  %d = sub i8 %pc, 48
  %d32 = zext i8 %d to i32
  %pv10 = mul i32 %pv, 10
  %pv1 = add i32 %pv10, %d32
  %pd_cnt1 = add i32 %pd_cnt, 1
  %too_big = icmp sgt i32 %pv1, 65535
  %pp1 = getelementptr i8, ptr %pp, i64 1
  br i1 %too_big, label %fail, label %pp_loop

pp_done:
  %end_nul = icmp eq i8 %pc, 0
  %has_pd = icmp sgt i32 %pd_cnt, 0
  %p_pos = icmp sgt i32 %pv, 0
  %p_le = icmp sle i32 %pv, 65535
  %p_ok0 = and i1 %end_nul, %has_pd
  %p_ok1 = and i1 %p_pos, %p_le
  %p_ok = and i1 %p_ok0, %p_ok1
  br i1 %p_ok, label %parse_ip, label %fail

parse_ip:
  ; Check exact "localhost" prefix (9 bytes before ':'); defer storing *out_port until IP succeeds
  %hlen = ptrtoint ptr %p to i64
  %h0 = ptrtoint ptr %hp to i64
  %diff = sub i64 %hlen, %h0
  %is_lh_len = icmp eq i64 %diff, 9
  br i1 %is_lh_len, label %chk_lh_loop, label %parse_dots

chk_lh_loop:
  %lhi = phi i64 [ 0, %parse_ip ], [ %lhi1, %chk_lh_next ]
  %lh_done = icmp sge i64 %lhi, 9
  br i1 %lh_done, label %set_loopback, label %chk_lh_step
chk_lh_step:
  %lhp = getelementptr i8, ptr %hp, i64 %lhi
  %lhc = load i8, ptr %lhp, align 1
  %lhr = getelementptr [10 x i8], ptr @s_localhost, i64 0, i64 %lhi
  %lhexp = load i8, ptr %lhr, align 1
  %lh_eq = icmp eq i8 %lhc, %lhexp
  br i1 %lh_eq, label %chk_lh_next, label %parse_dots
chk_lh_next:
  %lhi1 = add i64 %lhi, 1
  br label %chk_lh_loop

set_loopback:
  ; 127.0.0.1 in network byte order (big-endian bytes: 127, 0, 0, 1 -> little-endian u32 = 0x0100007F)
  store i32 16777343, ptr %out_ip_be, align 4
  store i32 %pv, ptr %out_port, align 4
  ret i32 1

parse_dots:
  br label %oct_loop
oct_loop:
  %oi = phi i32 [ 0, %parse_dots ], [ %oi1, %oct_next ]
  %op = phi ptr [ %hp, %parse_dots ], [ %op_n, %oct_next ]
  %odone = icmp sge i32 %oi, 4
  br i1 %odone, label %pack_ip, label %oct_num
oct_num:
  %np = phi ptr [ %op, %oct_loop ], [ %np1, %oct_d ]
  %nv = phi i32 [ 0, %oct_loop ], [ %nv1, %oct_d ]
  %nd_cnt = phi i32 [ 0, %oct_loop ], [ %nd_cnt1, %oct_d ]
  %nc = load i8, ptr %np, align 1
  %nd0 = icmp uge i8 %nc, 48
  %nd1 = icmp ule i8 %nc, 57
  %nd = and i1 %nd0, %nd1
  br i1 %nd, label %oct_d, label %oct_end
oct_d:
  %ndv = sub i8 %nc, 48
  %nd32 = zext i8 %ndv to i32
  %nv10 = mul i32 %nv, 10
  %nv1 = add i32 %nv10, %nd32
  %nd_cnt1 = add i32 %nd_cnt, 1
  %oct_ovf = icmp sgt i32 %nv1, 255
  %np1 = getelementptr i8, ptr %np, i64 1
  br i1 %oct_ovf, label %fail, label %oct_num
oct_end:
  %has_od = icmp sgt i32 %nd_cnt, 0
  %is_last = icmp eq i32 %oi, 3
  %is_dot = icmp eq i8 %nc, 46 ; '.'
  %is_col_e = icmp eq i8 %nc, 58 ; ':'
  %sep_ok = select i1 %is_last, i1 %is_col_e, i1 %is_dot
  %oct_ok = and i1 %has_od, %sep_ok
  br i1 %oct_ok, label %oct_store, label %fail
oct_store:
  %oi64 = sext i32 %oi to i64
  %dest = getelementptr [4 x i32], ptr %octs, i64 0, i64 %oi64
  store i32 %nv, ptr %dest, align 4
  %np_dot = getelementptr i8, ptr %np, i64 1
  %op_n = select i1 %is_dot, ptr %np_dot, ptr %np
  br label %oct_next
oct_next:
  %oi1 = add i32 %oi, 1
  br label %oct_loop

pack_ip:
  %q0p = getelementptr [4 x i32], ptr %octs, i64 0, i64 0
  %q1p = getelementptr [4 x i32], ptr %octs, i64 0, i64 1
  %q2p = getelementptr [4 x i32], ptr %octs, i64 0, i64 2
  %q3p = getelementptr [4 x i32], ptr %octs, i64 0, i64 3
  %b0 = load i32, ptr %q0p, align 4
  %b1 = load i32, ptr %q1p, align 4
  %b2 = load i32, ptr %q2p, align 4
  %b3 = load i32, ptr %q3p, align 4
  %s1 = shl i32 %b1, 8
  %s2 = shl i32 %b2, 16
  %s3 = shl i32 %b3, 24
  %ip0 = or i32 %b0, %s1
  %ip1 = or i32 %s2, %s3
  %ip = or i32 %ip0, %ip1
  store i32 %ip, ptr %out_ip_be, align 4
  store i32 %pv, ptr %out_port, align 4
  ret i32 1

fail:
  ret i32 0
}

define internal i32 @push_u32_le(ptr %buf, i32 %v) nounwind {
entry:
  %tmp = alloca i32, align 4
  store i32 %v, ptr %tmp, align 4
  %r = call i32 @lml_buf_push_bytes(ptr %buf, ptr %tmp, i32 4)
  ret i32 %r
}

define internal i32 @push_f32_le(ptr %buf, float %v) nounwind {
entry:
  %tmp = alloca float, align 4
  store float %v, ptr %tmp, align 4
  %r = call i32 @lml_buf_push_bytes(ptr %buf, ptr %tmp, i32 4)
  ret i32 %r
}

define internal ptr @display_ch_name(i32 %nch, i32 %ch) nounwind memory(none) {
entry:
  %is1 = icmp eq i32 %nch, 1
  br i1 %is1, label %ret_y, label %chk_rgba
ret_y:
  ret ptr @s_ch_y
chk_rgba:
  switch i32 %ch, label %ret_a [
    i32 0, label %ret_r
    i32 1, label %ret_g
    i32 2, label %ret_b
  ]
ret_r:
  ret ptr @s_ch_r
ret_g:
  ret ptr @s_ch_g
ret_b:
  ret ptr @s_ch_b
ret_a:
  ret ptr @s_ch_a
}

; Connect to tev DisplayServer and stream CreateImage + bounded 128x128 tiled UpdateImage packets.
; Returns 1 on success, 0 on error/unreachable.
define dso_local i32 @pbrt_display_send_image(ptr %host_port, ptr %title, ptr %img) nounwind {
entry:
  %ip_a = alloca i32, align 4
  %port_a = alloca i32, align 4
  %sa = alloca %struct.SockAddrIn, align 8
  %tv = alloca %struct.TimeVal, align 8
  %pkt = alloca %struct.LmlByteBuf, align 8

  %bad_hp = icmp eq ptr %host_port, null
  %bad_img = icmp eq ptr %img, null
  %bad_t = icmp eq ptr %title, null
  %b0 = or i1 %bad_hp, %bad_img
  %bad_in = or i1 %b0, %bad_t
  br i1 %bad_in, label %ret0, label %chk_wh
chk_wh:
  %wp_c = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp_c = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %cp_c = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %px_c = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %w = load i32, ptr %wp_c, align 4
  %h = load i32, ptr %hp_c, align 4
  %img_ch = load i32, ptr %cp_c, align 4
  %img_pix = load ptr, ptr %px_c, align 8
  %w_pos = icmp sgt i32 %w, 0
  %h_pos = icmp sgt i32 %h, 0
  %c_pos = icmp sgt i32 %img_ch, 0
  %p_nn = icmp ne ptr %img_pix, null
  %wh_pos = and i1 %w_pos, %h_pos
  %cp_pos = and i1 %c_pos, %p_nn
  %img_ok = and i1 %wh_pos, %cp_pos
  br i1 %img_ok, label %parse_hp, label %ret0
parse_hp:
  %pok = call i32 @pbrt_display_parse_hostport(ptr %host_port, ptr %ip_a, ptr %port_a)
  %ok_p = icmp ne i32 %pok, 0
  br i1 %ok_p, label %open_sock, label %ret0

open_sock:
  ; AF_INET=2, SOCK_STREAM|SOCK_CLOEXEC = 1 | 0x80000 = 524289
  %fd = call i64 @sys_socket(i64 2, i64 524289, i64 0)
  %bad_fd = icmp slt i64 %fd, 0
  br i1 %bad_fd, label %ret0, label %set_timeo

set_timeo:
  ; Set SO_SNDTIMEO = 5s (SOL_SOCKET=1, SO_SNDTIMEO=21) to prevent indefinite hang
  %tv0 = getelementptr %struct.TimeVal, ptr %tv, i64 0, i32 0
  %tv1 = getelementptr %struct.TimeVal, ptr %tv, i64 0, i32 1
  store i64 5, ptr %tv0, align 8
  store i64 0, ptr %tv1, align 8
  %_to = call i64 @sys_setsockopt(i64 %fd, i64 1, i64 21, ptr %tv, i64 16)
  br label %do_conn

do_conn:
  %ip_be = load i32, ptr %ip_a, align 4
  %port_h = load i32, ptr %port_a, align 4
  %p16 = trunc i32 %port_h to i16
  %hi = lshr i16 %p16, 8
  %lo = shl i16 %p16, 8
  %port_be = or i16 %hi, %lo
  %s0 = getelementptr %struct.SockAddrIn, ptr %sa, i64 0, i32 0
  %s1 = getelementptr %struct.SockAddrIn, ptr %sa, i64 0, i32 1
  %s2 = getelementptr %struct.SockAddrIn, ptr %sa, i64 0, i32 2
  %s3 = getelementptr %struct.SockAddrIn, ptr %sa, i64 0, i32 3
  store i16 2, ptr %s0, align 2
  store i16 %port_be, ptr %s1, align 2
  store i32 %ip_be, ptr %s2, align 4
  store i64 0, ptr %s3, align 8
  br label %conn_loop

conn_loop:
  %cr = call i64 @sys_connect(i64 %fd, ptr %sa, i64 16)
  %is_eintr_c = icmp eq i64 %cr, -4
  br i1 %is_eintr_c, label %conn_loop, label %chk_conn
chk_conn:
  %bad_c = icmp slt i64 %cr, 0
  br i1 %bad_c, label %close_fail, label %send_create

send_create:
  ; Send min(img.ch, 4) channels (1="Y", 2="R,G", 3="R,G,B", >=4="R,G,B,A")
  %gt4 = icmp sgt i32 %img_ch, 4
  %nch = select i1 %gt4, i32 4, i32 %img_ch

  ; tev CreateImage packet: [u32 total_len][u8 type=4][u8 grab_focus=1][cstr title + NUL][i32 w][i32 h][i32 nch][ch_names...]
  call void @lml_buf_init(ptr %pkt)
  %c0 = call i32 @push_u32_le(ptr %pkt, i32 0)
  %c1 = call i32 @lml_buf_push_u8(ptr %pkt, i8 4)
  %c2 = call i32 @lml_buf_push_u8(ptr %pkt, i8 1)
  %c3 = call i32 @lml_buf_push_cstr(ptr %pkt, ptr %title)
  %c4 = call i32 @lml_buf_push_u8(ptr %pkt, i8 0)
  %c5 = call i32 @push_u32_le(ptr %pkt, i32 %w)
  %c6 = call i32 @push_u32_le(ptr %pkt, i32 %h)
  %c7 = call i32 @push_u32_le(ptr %pkt, i32 %nch)
  %ca0 = and i32 %c0, %c1
  %ca1 = and i32 %c2, %c3
  %ca2 = and i32 %c4, %c5
  %ca3 = and i32 %c6, %c7
  %ca01 = and i32 %ca0, %ca1
  %ca23 = and i32 %ca2, %ca3
  %ca_all = and i32 %ca01, %ca23
  %c_hdr_ok = icmp ne i32 %ca_all, 0
  br i1 %c_hdr_ok, label %cr_ch_loop, label %free_pkt_fail

cr_ch_loop:
  %cci = phi i32 [ 0, %send_create ], [ %cci1, %cr_ch_ok ]
  %cc_done = icmp sge i32 %cci, %nch
  br i1 %cc_done, label %cr_flush, label %cr_ch_step
cr_ch_step:
  %ccn = call ptr @display_ch_name(i32 %nch, i32 %cci)
  %ce0 = call i32 @lml_buf_push_cstr(ptr %pkt, ptr %ccn)
  %ce1 = call i32 @lml_buf_push_u8(ptr %pkt, i8 0)
  %ce = and i32 %ce0, %ce1
  %ce_ok = icmp ne i32 %ce, 0
  br i1 %ce_ok, label %cr_ch_ok, label %free_pkt_fail
cr_ch_ok:
  %cci1 = add i32 %cci, 1
  br label %cr_ch_loop

cr_flush:
  %dp0 = getelementptr %struct.LmlByteBuf, ptr %pkt, i64 0, i32 0
  %lp0 = getelementptr %struct.LmlByteBuf, ptr %pkt, i64 0, i32 1
  %data0 = load ptr, ptr %dp0, align 8
  %len0 = load i32, ptr %lp0, align 4
  %d0_nn = icmp ne ptr %data0, null
  %l0_ge4 = icmp sge i32 %len0, 4
  %p0_ok = and i1 %d0_nn, %l0_ge4
  br i1 %p0_ok, label %cr_send, label %free_pkt_fail
cr_send:
  store i32 %len0, ptr %data0, align 4
  %len0_64 = sext i32 %len0 to i64
  %ok_w0 = call i32 @write_all_fd(i64 %fd, ptr %data0, i64 %len0_64)
  call void @lml_buf_free(ptr %pkt)
  %w0_b = icmp ne i32 %ok_w0, 0
  br i1 %w0_b, label %send_update, label %close_fail

send_update:
  ; Tile UpdateImage (type=3) packets into bounded 128x128 tiles per channel (eliminates 128 MiB cap):
  ; [u32 len][u8 3][u8 grab=0][cstr title\0][cstr ch_name\0][i32 tx][i32 ty][i32 tw][i32 th][float pixels[tw*th]]
  br label %ch_loop

ch_loop:
  %ch = phi i32 [ 0, %send_update ], [ %ch1, %ch_next ]
  %ch_done = icmp sge i32 %ch, %nch
  br i1 %ch_done, label %send_ok, label %ch_step

ch_step:
  %ch_name = call ptr @display_ch_name(i32 %nch, i32 %ch)
  br label %ty_loop

ty_loop:
  %ty = phi i32 [ 0, %ch_step ], [ %ty1, %ty_next ]
  %ty_done = icmp sge i32 %ty, %h
  br i1 %ty_done, label %ch_next, label %ty_body
ty_body:
  %rem_h = sub i32 %h, %ty
  %gt_128h = icmp sgt i32 %rem_h, 128
  %th = select i1 %gt_128h, i32 128, i32 %rem_h
  br label %tx_loop

tx_loop:
  %tx = phi i32 [ 0, %ty_body ], [ %tx1, %tx_next ]
  %tx_done = icmp sge i32 %tx, %w
  br i1 %tx_done, label %ty_next, label %tile_send

tile_send:
  %rem_w = sub i32 %w, %tx
  %gt_128w = icmp sgt i32 %rem_w, 128
  %tw = select i1 %gt_128w, i32 128, i32 %rem_w

  call void @lml_buf_init(ptr %pkt)
  %u0 = call i32 @push_u32_le(ptr %pkt, i32 0)
  %u1 = call i32 @lml_buf_push_u8(ptr %pkt, i8 3)
  %u2 = call i32 @lml_buf_push_u8(ptr %pkt, i8 0)
  %u3 = call i32 @lml_buf_push_cstr(ptr %pkt, ptr %title)
  %u4 = call i32 @lml_buf_push_u8(ptr %pkt, i8 0)
  %u5 = call i32 @lml_buf_push_cstr(ptr %pkt, ptr %ch_name)
  %u6 = call i32 @lml_buf_push_u8(ptr %pkt, i8 0)
  %u7 = call i32 @push_u32_le(ptr %pkt, i32 %tx)
  %u8 = call i32 @push_u32_le(ptr %pkt, i32 %ty)
  %u9 = call i32 @push_u32_le(ptr %pkt, i32 %tw)
  %u10 = call i32 @push_u32_le(ptr %pkt, i32 %th)
  %ua0 = and i32 %u0, %u1
  %ua1 = and i32 %u2, %u3
  %ua2 = and i32 %u4, %u5
  %ua3 = and i32 %u6, %u7
  %ua4 = and i32 %u8, %u9
  %ua01 = and i32 %ua0, %ua1
  %ua23 = and i32 %ua2, %ua3
  %ua45 = and i32 %ua4, %u10
  %ua03 = and i32 %ua01, %ua23
  %ua_all = and i32 %ua03, %ua45
  %uh_ok = icmp ne i32 %ua_all, 0
  br i1 %uh_ok, label %y_loop, label %free_pkt_fail

y_loop:
  %ly = phi i32 [ 0, %tile_send ], [ %ly1, %y_next ]
  %yd = icmp sge i32 %ly, %th
  br i1 %yd, label %flush_upd, label %x_loop
x_loop:
  %lx = phi i32 [ 0, %y_loop ], [ %lx1, %x_ok ]
  %xd = icmp sge i32 %lx, %tw
  br i1 %xd, label %y_next, label %x_step
x_step:
  %px = add i32 %tx, %lx
  %py = add i32 %ty, %ly
  %vc = call float @lml_img_get_channel(ptr %img, i32 %px, i32 %py, i32 %ch, i32 1)
  %pf_ok = call i32 @push_f32_le(ptr %pkt, float %vc)
  %pfb = icmp ne i32 %pf_ok, 0
  br i1 %pfb, label %x_ok, label %free_pkt_fail
x_ok:
  %lx1 = add i32 %lx, 1
  br label %x_loop
y_next:
  %ly1 = add i32 %ly, 1
  br label %y_loop

flush_upd:
  %dp1 = getelementptr %struct.LmlByteBuf, ptr %pkt, i64 0, i32 0
  %lp1 = getelementptr %struct.LmlByteBuf, ptr %pkt, i64 0, i32 1
  %data1 = load ptr, ptr %dp1, align 8
  %len1 = load i32, ptr %lp1, align 4
  %d1_nn = icmp ne ptr %data1, null
  %l1_ge4 = icmp sge i32 %len1, 4
  %p1_ok = and i1 %d1_nn, %l1_ge4
  br i1 %p1_ok, label %do_send_tile, label %free_pkt_fail
do_send_tile:
  store i32 %len1, ptr %data1, align 4
  %len1_64 = sext i32 %len1 to i64
  %ok_w1 = call i32 @write_all_fd(i64 %fd, ptr %data1, i64 %len1_64)
  call void @lml_buf_free(ptr %pkt)
  %w1_ok = icmp ne i32 %ok_w1, 0
  br i1 %w1_ok, label %tx_next, label %close_fail

tx_next:
  %tx1 = add i32 %tx, 128
  br label %tx_loop
ty_next:
  %ty1 = add i32 %ty, 128
  br label %ty_loop

ch_next:
  %ch1 = add i32 %ch, 1
  br label %ch_loop

send_ok:
  %c_ok = call i64 @sys_close(i64 %fd)
  ret i32 1

free_pkt_fail:
  call void @lml_buf_free(ptr %pkt)
  br label %close_fail
close_fail:
  %c_f = call i64 @sys_close(i64 %fd)
  ret i32 0
ret0:
  ret i32 0
}
