; src/pbrt_main.ll -- `pbrt` CLI entrypoint (Zero-CRT pure LLVM IR).
; Full CLI: --nthreads, --spp, --outfile, --wavefront, --quiet, --stats,
; --compact-meshes, --no-compact-meshes, --seed, --pixelbounds, --cropwindow,
; --help, --version, <scene.pbrt>.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}
%struct.PbrtCamera = type {
  { i32, i32, ptr }, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
%struct.PowerAlias = type { ptr, ptr, ptr, double }
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}
%struct.PbrtScene = type {
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, float,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, float,
  i32, i32, i32, i32, i32, i32
}
%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare i32 @lml_parallel_num_threads()
declare void @pbrt_ensure_io_hooks()
declare void @pbrt_set_quiet(i32)
declare void @pbrt_out(ptr)
declare void @pbrt_err(ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare i32 @pbrt_parse_number_f32(ptr, i64, i1, ptr)
declare i32 @lml_str_len(ptr captures(none)) nounwind memory(read)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f32(ptr, float, i32)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare void @lml_stdout_write(ptr, i32)
declare i32 @lml_str_eq(ptr, ptr)
declare float @lml_ceilf(float)
declare float @pbrt_clampf(float, float, float)
declare float @llvm.fabs.f32(float)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64)
declare i32 @pbrt_stat_register(ptr, i32)
declare void @pbrt_stat_add(i32, i64)
declare void @pbrt_stat_print()

declare void @pbrt_colorspace_init_builtins()
declare void @pbrt_scene_init(ptr)
declare i32 @pbrt_parse_scene_in_space(ptr, ptr, i32)
declare i32 @pbrt_render_space_for_name(ptr)
declare i1 @pbrt_force_diffuse_enabled(ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare void @pbrt_scene_compact_meshes(ptr)
declare void @pbrt_scene_free(ptr)
declare void @pbrt_set_disable_texture_filtering(i32)
declare void @pbrt_set_disable_image_textures(i32)
declare void @pbrt_set_quick_render(i32)
declare void @pbrt_set_displacement_edge_scale(float)
declare void @pbrt_film_free(ptr)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare i32 @pbrt_render_path(ptr, ptr)
declare i32 @pbrt_render_volpath(ptr, ptr)
declare i32 @pbrt_render_wavefront(ptr, ptr)
declare i32 @pbrt_render_ao(ptr, ptr)
declare i32 @pbrt_render_simplepath(ptr, ptr)
declare i32 @pbrt_render_lightpath(ptr, ptr)
declare i32 @pbrt_render_randomwalk(ptr, ptr)
declare i32 @pbrt_render_bdpt(ptr, ptr)
declare i32 @pbrt_render_mlt(ptr, ptr)
declare i32 @pbrt_render_sppm(ptr, ptr)
declare i32 @pbrt_render_function(ptr, ptr)
declare i32 @pbrt_scene_format_stdout(ptr, i32)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare void @lml_img_free(ptr)
declare i32 @pbrt_display_send_image(ptr, ptr, ptr)

@f_help = private unnamed_addr constant [7 x i8] c"--help\00", align 1
@f_h = private unnamed_addr constant [3 x i8] c"-h\00", align 1
@f_ver = private unnamed_addr constant [10 x i8] c"--version\00", align 1
@f_nt = private unnamed_addr constant [11 x i8] c"--nthreads\00", align 1
@f_spp = private unnamed_addr constant [6 x i8] c"--spp\00", align 1
@f_out = private unnamed_addr constant [10 x i8] c"--outfile\00", align 1
@f_compact = private unnamed_addr constant [17 x i8] c"--compact-meshes\00", align 1
@f_no_compact = private unnamed_addr constant [20 x i8] c"--no-compact-meshes\00", align 1
@f_wf = private unnamed_addr constant [12 x i8] c"--wavefront\00", align 1
@f_quiet = private unnamed_addr constant [8 x i8] c"--quiet\00", align 1
@f_stats = private unnamed_addr constant [8 x i8] c"--stats\00", align 1
@f_seed = private unnamed_addr constant [7 x i8] c"--seed\00", align 1
@f_pb = private unnamed_addr constant [14 x i8] c"--pixelbounds\00", align 1
@f_cw = private unnamed_addr constant [13 x i8] c"--cropwindow\00", align 1
@f_disp = private unnamed_addr constant [17 x i8] c"--display-server\00", align 1
@f_dj_pix = private unnamed_addr constant [23 x i8] c"--disable-pixel-jitter\00", align 1
@f_dj_wav = private unnamed_addr constant [28 x i8] c"--disable-wavelength-jitter\00", align 1
@f_dtf = private unnamed_addr constant [28 x i8] c"--disable-texture-filtering\00", align 1
@f_dit = private unnamed_addr constant [25 x i8] c"--disable-image-textures\00", align 1
@f_fd = private unnamed_addr constant [16 x i8] c"--force-diffuse\00", align 1
@f_quick = private unnamed_addr constant [8 x i8] c"--quick\00", align 1
@f_des = private unnamed_addr constant [26 x i8] c"--displacement-edge-scale\00", align 1
@f_pixel = private unnamed_addr constant [8 x i8] c"--pixel\00", align 1
@f_fmt = private unnamed_addr constant [9 x i8] c"--format\00", align 1
@f_upg = private unnamed_addr constant [10 x i8] c"--upgrade\00", align 1
@f_toply = private unnamed_addr constant [8 x i8] c"--toply\00", align 1
@s_disp_title = private unnamed_addr constant [5 x i8] c"pbrt\00", align 1

@s_banner = private unnamed_addr constant [43 x i8] c"pbrt version 4 (pbrt-ll zero-CRT LLVM IR)\0A\00", align 1
@s_usage = private unnamed_addr constant [488 x i8] c"usage: pbrt [--nthreads <n>] [--spp <n>] [--outfile <file>] [--pixel <x,y>] [--pixelbounds <...>] [--cropwindow <...>] [--quick] [--quiet] [--stats] [--render-coord-sys <camera|cameraworld|world>] [--seed <n>] [--wavefront] [--compact-meshes|--no-compact-meshes] [--disable-pixel-jitter] [--disable-wavelength-jitter] [--disable-texture-filtering] [--disable-image-textures] [--displacement-edge-scale <s>] [--force-diffuse] [--display-server <h:p>] [--format|--upgrade|--toply] <scene>\0A\00", align 1
@s_compact_on = private unnamed_addr constant [28 x i8] c"Mesh compaction option: on\0A\00", align 1
@s_compact_off = private unnamed_addr constant [29 x i8] c"Mesh compaction option: off\0A\00", align 1
@s_err_parse = private unnamed_addr constant [33 x i8] c"pbrt: failed to read scene file\0A\00", align 1
@s_err_args = private unnamed_addr constant [32 x i8] c"pbrt: invalid or missing flags\0A\00", align 1
@s_err_fd_wf = private unnamed_addr constant [66 x i8] c"pbrt: The wavefront integrator does not support --force-diffuse.\0A\00", align 1
@s_err_sppm = private unnamed_addr constant [43 x i8] c"pbrt: SPPM does not support spectral film\0A\00", align 1
@err_empty_bounds = private unnamed_addr constant [21 x i8] c"Empty pixel bounds.\0A\00"
@s_err_film = private unnamed_addr constant [37 x i8] c"pbrt: failed to initialize film/bvh\0A\00", align 1
@s_err_write = private unnamed_addr constant [36 x i8] c"pbrt: failed to write output image\0A\00", align 1
@s_threads_pfx = private unnamed_addr constant [19 x i8] c"  worker threads: \00", align 1
@s_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@s_stat_meshes = private unnamed_addr constant [13 x i8] c"Scene/Meshes\00", align 1
@s_stat_lights = private unnamed_addr constant [13 x i8] c"Scene/Lights\00", align 1
@s_stat_mats = private unnamed_addr constant [16 x i8] c"Scene/Materials\00", align 1
@s_stat_shapes = private unnamed_addr constant [13 x i8] c"Scene/Shapes\00", align 1

define internal i32 @parse_i64_strict(ptr %s, ptr %out) nounwind {
entry:
  %endp = alloca ptr, align 8
  %bad_s = icmp eq ptr %s, null
  br i1 %bad_s, label %ret0, label %chk_emp
chk_emp:
  %c0 = load i8, ptr %s, align 1
  %emp = icmp eq i8 %c0, 0
  br i1 %emp, label %ret0, label %do_parse
do_parse:
  store ptr null, ptr %endp, align 8
  %ok = call i32 @lml_parse_i64(ptr %s, ptr %endp, ptr %out)
  %ok_b = icmp ne i32 %ok, 0
  br i1 %ok_b, label %chk_end, label %ret0
chk_end:
  %ep = load ptr, ptr %endp, align 8
  %ep_ok = icmp ne ptr %ep, null
  br i1 %ep_ok, label %chk_nul, label %ret0
chk_nul:
  %ec = load i8, ptr %ep, align 1
  %at_nul = icmp eq i8 %ec, 0
  %res = zext i1 %at_nul to i32
  ret i32 %res
ret0:
  ret i32 0
}

define internal i32 @parse_f32_strict(ptr captures(none) %s, ptr captures(none) %out) nounwind {
entry:
  %null = icmp eq ptr %s, null
  br i1 %null, label %fail, label %parse

parse:
  %len = call i32 @lml_str_len(ptr %s)
  %length = zext i32 %len to i64
  %ok = call i32 @pbrt_parse_number_f32(ptr %s, i64 %length, i1 true, ptr %out)
  ret i32 %ok

fail:
  ret i32 0
}

define internal i32 @has_comma(ptr %s) nounwind memory(read) {
entry:
  %null_s = icmp eq ptr %s, null
  br i1 %null_s, label %ret0, label %loop
loop:
  %p = phi ptr [ %s, %entry ], [ %p1, %next ]
  %ch = load i8, ptr %p, align 1
  %is_nul = icmp eq i8 %ch, 0
  br i1 %is_nul, label %ret0, label %chk_c
chk_c:
  %is_c = icmp eq i8 %ch, 44 ; ','
  br i1 %is_c, label %ret1, label %next
next:
  %p1 = getelementptr i8, ptr %p, i64 1
  br label %loop
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define internal i32 @parse_csv_i64_n(ptr %s, ptr %out, i32 %n) nounwind {
entry:
  %tok = alloca [64 x i8], align 1
  %null_s = icmp eq ptr %s, null
  br i1 %null_s, label %fail, label %item_loop
item_loop:
  %idx = phi i32 [ 0, %entry ], [ %idx1, %item_next ]
  %cur = phi ptr [ %s, %entry ], [ %cur_next, %item_next ]
  br label %copy_loop
copy_loop:
  %cp = phi ptr [ %cur, %item_loop ], [ %cp1, %copy_step ]
  %len = phi i32 [ 0, %item_loop ], [ %len1, %copy_step ]
  %ch = load i8, ptr %cp, align 1
  %is_nul = icmp eq i8 %ch, 0
  %is_c = icmp eq i8 %ch, 44
  %at_end = or i1 %is_nul, %is_c
  br i1 %at_end, label %tok_done, label %chk_cap
chk_cap:
  %too_long = icmp sge i32 %len, 63
  br i1 %too_long, label %fail, label %copy_step
copy_step:
  %len64 = sext i32 %len to i64
  %dst_p = getelementptr [64 x i8], ptr %tok, i64 0, i64 %len64
  store i8 %ch, ptr %dst_p, align 1
  %cp1 = getelementptr i8, ptr %cp, i64 1
  %len1 = add i32 %len, 1
  br label %copy_loop
tok_done:
  %tlen64 = sext i32 %len to i64
  %nul_p = getelementptr [64 x i8], ptr %tok, i64 0, i64 %tlen64
  store i8 0, ptr %nul_p, align 1
  %idx64 = sext i32 %idx to i64
  %out_p = getelementptr i64, ptr %out, i64 %idx64
  %ok = call i32 @parse_i64_strict(ptr %tok, ptr %out_p)
  %ok_b = icmp ne i32 %ok, 0
  br i1 %ok_b, label %chk_sep, label %fail
chk_sep:
  %idx1 = add i32 %idx, 1
  %last = icmp sge i32 %idx1, %n
  br i1 %last, label %chk_final_nul, label %chk_comma
chk_final_nul:
  br i1 %is_nul, label %ret_ok, label %fail
chk_comma:
  br i1 %is_c, label %item_next, label %fail
item_next:
  %cur_next = getelementptr i8, ptr %cp, i64 1
  br label %item_loop
ret_ok:
  ret i32 1
fail:
  ret i32 0
}

; Convert slices directly, without a 63-byte temporary token limit.
define internal i32 @parse_csv_f32_n(ptr captures(none) %s, ptr captures(none) %out, i32 %n) nounwind {
entry:
  %null = icmp eq ptr %s, null
  br i1 %null, label %fail, label %item

item:
  %idx = phi i32 [ 0, %entry ], [ %next, %advance ]
  %first = phi ptr [ %s, %entry ], [ %after, %advance ]
  br label %scan

scan:
  %len = phi i64 [ 0, %item ], [ %longer, %scan ]
  %p = getelementptr i8, ptr %first, i64 %len
  %ch = load i8, ptr %p, align 1
  %nul = icmp eq i8 %ch, 0
  %comma = icmp eq i8 %ch, 44
  %end = or i1 %nul, %comma
  %longer = add i64 %len, 1
  br i1 %end, label %parse, label %scan

parse:
  %dest = getelementptr float, ptr %out, i32 %idx
  %ok = call i32 @pbrt_parse_number_f32(ptr %first, i64 %len, i1 true, ptr %dest)
  %valid = icmp ne i32 %ok, 0
  br i1 %valid, label %check, label %fail

check:
  %next = add i32 %idx, 1
  %last = icmp eq i32 %next, %n
  br i1 %last, label %finish, label %advance

advance:
  %after = getelementptr i8, ptr %p, i64 1
  br i1 %comma, label %item, label %fail

finish:
  %result = zext i1 %nul to i32
  ret i32 %result

fail:
  ret i32 0
}

@f_rendercoordsys = private unnamed_addr constant [15 x i8] c"rendercoordsys\00", align 1
@s_space_missing = private unnamed_addr constant [55 x i8] c"pbrt: missing value after --render-coord-sys argument\0A\00", align 1
@s_space_empty = private unnamed_addr constant [59 x i8] c"pbrt: invalid empty value for --render-coord-sys argument\0A\00", align 1
@s_space_bad = private unnamed_addr constant [40 x i8] c": unknown rendering coordinate system.\0A\00", align 1

; Accept the same case, dash and underscore variants as v4. An inline
; value begins after the canonical spelling's length, including dashes.
define internal ptr @render_space_option(ptr %arg) nounwind memory(read) {
entry:
  %first = load i8, ptr %arg, align 1
  %option = icmp eq i8 %first, 45
  br i1 %option, label %prefix, label %other
prefix:
  %next = getelementptr i8, ptr %arg, i64 1
  %second = load i8, ptr %next, align 1
  %dash = icmp eq i8 %second, 45
  %skip = select i1 %dash, i64 2, i64 1
  %start = getelementptr i8, ptr %arg, i64 %skip
  br label %scan
scan:
  %i = phi i64 [ 0, %prefix ], [ %i1, %advance ]
  %j = phi i64 [ 0, %prefix ], [ %j1, %advance ]
  %cursor = getelementptr i8, ptr %start, i64 %i
  %expected_p = getelementptr i8, ptr @f_rendercoordsys, i64 %j
  %ch = load i8, ptr %cursor, align 1
  %expected = load i8, ptr %expected_p, align 1
  %end = icmp eq i8 %ch, 0
  %equals = icmp eq i8 %ch, 61
  %stop = or i1 %end, %equals
  br i1 %stop, label %done, label %letter
letter:
  %hyphen = icmp eq i8 %ch, 45
  %underscore = icmp eq i8 %ch, 95
  %separator = or i1 %hyphen, %underscore
  %lower = or i8 %ch, 32
  %same = icmp eq i8 %lower, %expected
  %match = or i1 %same, %separator
  br i1 %match, label %advance, label %other
advance:
  %i1 = add i64 %i, 1
  %j0 = add i64 %j, 1
  %j1 = select i1 %separator, i64 %j, i64 %j0
  br label %scan
done:
  %all = icmp eq i8 %expected, 0
  %width = icmp eq i64 %i, 16
  %boundary = or i1 %end, %width
  %ok = and i1 %all, %boundary
  %result = select i1 %ok, ptr %cursor, ptr null
  ret ptr %result
other:
  ret ptr null
}

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %scene = alloca %struct.PbrtScene, align 16
  %flt_copy = alloca %struct.PbrtFilter, align 4
  %n_req = alloca i64, align 8
  %spp_req = alloca i64, align 8
  %seed_req = alloca i64, align 8
  %pb_v = alloca [4 x i64], align 8
  %cw_v = alloca [4 x float], align 4
  %buf = alloca %struct.LmlByteBuf, align 8
  %disp_img = alloca %struct.PbrtImage, align 8
  %disp_srv = alloca ptr, align 8
  %fmt_mode = alloca i32, align 4
  %compact = alloca i1, align 1
  %dj_pix = alloca i32, align 4
  %dj_wav = alloca i32, align 4
  %filter_off = alloca i32, align 4
  %do_fd = alloca i32, align 4
  %do_quick = alloca i32, align 4
  %des_tmp = alloca float, align 4
  %space_slot = alloca ptr, align 8
  %px_tmp = alloca [2 x i64], align 8

  store ptr null, ptr %space_slot, align 8
  store i1 true, ptr %compact, align 1
  store i32 0, ptr %dj_pix, align 4
  store i32 0, ptr %dj_wav, align 4
  store i32 0, ptr %filter_off, align 4
  store i32 0, ptr %do_fd, align 4
  store i32 0, ptr %do_quick, align 4
  store float 1.0, ptr %des_tmp, align 4
  call void @llvm.memset.p0.i64(ptr %px_tmp, i8 0, i64 16, i1 false)
  store i64 0, ptr %n_req, align 8
  store i64 -1, ptr %spp_req, align 8
  store i64 -1, ptr %seed_req, align 8
  call void @llvm.memset.p0.i64(ptr %pb_v, i8 0, i64 32, i1 false)
  call void @llvm.memset.p0.i64(ptr %cw_v, i8 0, i64 ptrtoint (ptr getelementptr ([4 x float], ptr null, i32 1) to i64), i1 false)
  store ptr null, ptr %disp_srv, align 8
  store i32 0, ptr %fmt_mode, align 4

  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  br label %arg_loop

arg_loop:
  %i = phi i32 [ 1, %entry ], [ %i_n, %arg_next ], [ %i_space, %store_space ]
  %scene_path = phi ptr [ null, %entry ], [ %sp_n, %arg_next ], [ %scene_path, %store_space ]
  %out_ov = phi ptr [ null, %entry ], [ %ov_n, %arg_next ], [ %out_ov, %store_space ]
  %use_wf = phi i32 [ 0, %entry ], [ %wf_n, %arg_next ], [ %use_wf, %store_space ]
  %quiet = phi i32 [ 0, %entry ], [ %qt_n, %arg_next ], [ %quiet, %store_space ]
  %show_stats = phi i32 [ 0, %entry ], [ %st_n, %arg_next ], [ %show_stats, %store_space ]
  %has_pb = phi i32 [ 0, %entry ], [ %hpb_n, %arg_next ], [ %has_pb, %store_space ]
  %has_cw = phi i32 [ 0, %entry ], [ %hcw_n, %arg_next ], [ %has_cw, %store_space ]

  %done = icmp sge i32 %i, %argc
  br i1 %done, label %run_main, label %chk_arg

chk_arg:
  %i64 = sext i32 %i to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8

  %eh1 = call i32 @lml_str_eq(ptr %arg, ptr @f_help)
  %eh2 = call i32 @lml_str_eq(ptr %arg, ptr @f_h)
  %oh = or i32 %eh1, %eh2
  %bh = icmp ne i32 %oh, 0
  br i1 %bh, label %do_help, label %c_ver
do_help:
  call void @pbrt_out(ptr @s_banner)
  call void @pbrt_out(ptr @s_usage)
  ret i32 0

c_ver:
  %ev = call i32 @lml_str_eq(ptr %arg, ptr @f_ver)
  %bv = icmp ne i32 %ev, 0
  br i1 %bv, label %do_ver, label %c_nt
do_ver:
  call void @pbrt_out(ptr @s_banner)
  ret i32 0

c_nt:
  %ip1 = add i32 %i, 1
  %has1 = icmp slt i32 %ip1, %argc
  %space_end = call ptr @render_space_option(ptr %arg)
  %is_space = icmp ne ptr %space_end, null
  br i1 %is_space, label %space_arg, label %check_threads
space_arg:
  %after_name = load i8, ptr %space_end, align 1
  %has_equals = icmp eq i8 %after_name, 61
  br i1 %has_equals, label %inline_space, label %check_space
inline_space:
  %inline_name = getelementptr i8, ptr %space_end, i64 1
  br label %validate_space
check_space:
  br i1 %has1, label %next_space, label %missing_space
missing_space:
  call void @pbrt_err(ptr @s_space_missing)
  ret i32 1
next_space:
  %name_p = getelementptr ptr, ptr %argv, i32 %ip1
  %next_name = load ptr, ptr %name_p, align 8
  %ip2_space = add i32 %ip1, 1
  br label %validate_space
validate_space:
  %supplied = phi ptr [ %inline_name, %inline_space ], [ %next_name, %next_space ]
  %i_space = phi i32 [ %ip1, %inline_space ], [ %ip2_space, %next_space ]
  %value_ch = load i8, ptr %supplied, align 1
  %empty = icmp eq i8 %value_ch, 0
  br i1 %empty, label %empty_space, label %store_space
empty_space:
  call void @pbrt_err(ptr @s_space_empty)
  ret i32 1
store_space:
  store ptr %supplied, ptr %space_slot, align 8
  br label %arg_loop
check_threads:
  %ent = call i32 @lml_str_eq(ptr %arg, ptr @f_nt)
  %bnt = icmp ne i32 %ent, 0
  br i1 %bnt, label %chk_nt_arg, label %c_spp
chk_nt_arg:
  br i1 %has1, label %p_nt, label %err_args
p_nt:
  %ip1_64 = sext i32 %ip1 to i64
  %vp_nt = getelementptr ptr, ptr %argv, i64 %ip1_64
  %vs_nt = load ptr, ptr %vp_nt, align 8
  %ok_nt = call i32 @parse_i64_strict(ptr %vs_nt, ptr %n_req)
  %nt_p_ok = icmp ne i32 %ok_nt, 0
  br i1 %nt_p_ok, label %chk_nt_rng, label %err_args
chk_nt_rng:
  %nt_v = load i64, ptr %n_req, align 8
  %nt_lo = icmp sge i64 %nt_v, 0
  %nt_hi = icmp sle i64 %nt_v, 1024
  %nt_ok = and i1 %nt_lo, %nt_hi
  br i1 %nt_ok, label %p_nt_ok, label %err_args
p_nt_ok:
  %i_nt = add i32 %i, 2
  br label %arg_next

c_spp:
  %espp = call i32 @lml_str_eq(ptr %arg, ptr @f_spp)
  %bspp = icmp ne i32 %espp, 0
  br i1 %bspp, label %chk_spp_arg, label %c_out
chk_spp_arg:
  br i1 %has1, label %p_spp, label %err_args
p_spp:
  %ip1_s = sext i32 %ip1 to i64
  %vp_sp = getelementptr ptr, ptr %argv, i64 %ip1_s
  %vs_sp = load ptr, ptr %vp_sp, align 8
  %ok_sp = call i32 @parse_i64_strict(ptr %vs_sp, ptr %spp_req)
  %sp_p_ok = icmp ne i32 %ok_sp, 0
  br i1 %sp_p_ok, label %chk_spp_rng, label %err_args
chk_spp_rng:
  %sp_v = load i64, ptr %spp_req, align 8
  %sp_lo = icmp sge i64 %sp_v, 1
  %sp_hi = icmp sle i64 %sp_v, 2147483647
  %sp_ok = and i1 %sp_lo, %sp_hi
  br i1 %sp_ok, label %p_spp_ok, label %err_args
p_spp_ok:
  %i_sp = add i32 %i, 2
  br label %arg_next

c_out:
  %eout = call i32 @lml_str_eq(ptr %arg, ptr @f_out)
  %bout = icmp ne i32 %eout, 0
  br i1 %bout, label %chk_out_arg, label %c_seed
chk_out_arg:
  br i1 %has1, label %p_out, label %err_args
p_out:
  %ip1_o = sext i32 %ip1 to i64
  %vp_o = getelementptr ptr, ptr %argv, i64 %ip1_o
  %vs_o = load ptr, ptr %vp_o, align 8
  %i_o = add i32 %i, 2
  br label %arg_next

c_seed:
  %esd = call i32 @lml_str_eq(ptr %arg, ptr @f_seed)
  %bsd = icmp ne i32 %esd, 0
  br i1 %bsd, label %chk_sd_arg, label %c_wf
chk_sd_arg:
  br i1 %has1, label %p_seed, label %err_args
p_seed:
  %ip1_sd = sext i32 %ip1 to i64
  %vp_sd = getelementptr ptr, ptr %argv, i64 %ip1_sd
  %vs_sd = load ptr, ptr %vp_sd, align 8
  %ok_sd = call i32 @parse_i64_strict(ptr %vs_sd, ptr %seed_req)
  %sd_p_ok = icmp ne i32 %ok_sd, 0
  br i1 %sd_p_ok, label %chk_sd_rng, label %err_args
chk_sd_rng:
  %sd_v = load i64, ptr %seed_req, align 8
  %sd_lo = icmp sge i64 %sd_v, 0
  %sd_hi = icmp sle i64 %sd_v, 2147483647
  %sd_ok = and i1 %sd_lo, %sd_hi
  br i1 %sd_ok, label %p_sd_ok, label %err_args
p_sd_ok:
  %i_sd = add i32 %i, 2
  br label %arg_next

c_wf:
  %ewf = call i32 @lml_str_eq(ptr %arg, ptr @f_wf)
  %bwf = icmp ne i32 %ewf, 0
  br i1 %bwf, label %p_wf, label %c_compact
c_compact:
  %ec = call i32 @lml_str_eq(ptr %arg, ptr @f_compact)
  %enc = call i32 @lml_str_eq(ptr %arg, ptr @f_no_compact)
  %either_compact = or i32 %ec, %enc
  %bc = icmp ne i32 %either_compact, 0
  br i1 %bc, label %p_compact, label %c_qt
p_compact:
  %enable_compact = icmp ne i32 %ec, 0
  store i1 %enable_compact, ptr %compact, align 1
  %i_compact = add i32 %i, 1
  br label %arg_next
p_wf:
  %i_wf = add i32 %i, 1
  br label %arg_next

c_qt:
  %eqt = call i32 @lml_str_eq(ptr %arg, ptr @f_quiet)
  %bqt = icmp ne i32 %eqt, 0
  br i1 %bqt, label %p_qt, label %c_st
p_qt:
  %i_qt = add i32 %i, 1
  br label %arg_next

c_st:
  %est = call i32 @lml_str_eq(ptr %arg, ptr @f_stats)
  %bst = icmp ne i32 %est, 0
  br i1 %bst, label %p_st, label %c_pb
p_st:
  %i_st = add i32 %i, 1
  br label %arg_next

c_pb:
  %ip4 = add i32 %i, 4
  %has4 = icmp slt i32 %ip4, %argc
  %epb = call i32 @lml_str_eq(ptr %arg, ptr @f_pb)
  %bpb = icmp ne i32 %epb, 0
  br i1 %bpb, label %chk_pb_arg, label %c_cw
chk_pb_arg:
  br i1 %has1, label %chk_pb_csv, label %err_args
chk_pb_csv:
  %ip1_pb = sext i32 %ip1 to i64
  %vp_pb0 = getelementptr ptr, ptr %argv, i64 %ip1_pb
  %vs_pb0 = load ptr, ptr %vp_pb0, align 8
  %pb_hc = call i32 @has_comma(ptr %vs_pb0)
  %pb_is_csv = icmp ne i32 %pb_hc, 0
  br i1 %pb_is_csv, label %p_pb_csv, label %chk_pb_4
p_pb_csv:
  %pb_cok = call i32 @parse_csv_i64_n(ptr %vs_pb0, ptr %pb_v, i32 4)
  %pb_cb = icmp ne i32 %pb_cok, 0
  br i1 %pb_cb, label %pb_csv_rng, label %err_args
pb_csv_rng:
  br label %pb_cr_loop
pb_cr_loop:
  %pcr = phi i32 [ 0, %pb_csv_rng ], [ %pcr1, %pb_cr_step ]
  %pcr64 = sext i32 %pcr to i64
  %pcr_p = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 %pcr64
  %pcr_v = load i64, ptr %pcr_p, align 8
  %pcr_lo = icmp sge i64 %pcr_v, -2147483648
  %pcr_hi = icmp sle i64 %pcr_v, 2147483647
  %pcr_ok = and i1 %pcr_lo, %pcr_hi
  br i1 %pcr_ok, label %pb_cr_step, label %err_args
pb_cr_step:
  %pcr1 = add i32 %pcr, 1
  %pcrm = icmp slt i32 %pcr1, 4
  br i1 %pcrm, label %pb_cr_loop, label %pb_csv_done
pb_csv_done:
  %i_pb_csv = add i32 %i, 2
  br label %arg_next
chk_pb_4:
  br i1 %has4, label %p_pb, label %err_args
p_pb:
  br label %pb_loop
pb_loop:
  %pi = phi i32 [ 0, %p_pb ], [ %pi1, %pb_step ]
  %ai = add i32 %ip1, %pi
  %ai64 = sext i32 %ai to i64
  %avp = getelementptr ptr, ptr %argv, i64 %ai64
  %avs = load ptr, ptr %avp, align 8
  %pi64 = sext i32 %pi to i64
  %dp = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 %pi64
  %pok = call i32 @parse_i64_strict(ptr %avs, ptr %dp)
  %pok_b = icmp ne i32 %pok, 0
  br i1 %pok_b, label %pb_rng, label %err_args
pb_rng:
  %pv_i = load i64, ptr %dp, align 8
  %pv_lo = icmp sge i64 %pv_i, -2147483648
  %pv_hi = icmp sle i64 %pv_i, 2147483647
  %pv_ok = and i1 %pv_lo, %pv_hi
  br i1 %pv_ok, label %pb_step, label %err_args
pb_step:
  %pi1 = add i32 %pi, 1
  %pm = icmp slt i32 %pi1, 4
  br i1 %pm, label %pb_loop, label %pb_done
pb_done:
  %i_pb = add i32 %i, 5
  br label %arg_next

c_cw:
  %ecw = call i32 @lml_str_eq(ptr %arg, ptr @f_cw)
  %bcw = icmp ne i32 %ecw, 0
  br i1 %bcw, label %chk_cw_arg, label %c_disp
chk_cw_arg:
  br i1 %has1, label %chk_cw_csv, label %err_args
chk_cw_csv:
  %ip1_cw = sext i32 %ip1 to i64
  %vp_cw0 = getelementptr ptr, ptr %argv, i64 %ip1_cw
  %vs_cw0 = load ptr, ptr %vp_cw0, align 8
  %cw_hc = call i32 @has_comma(ptr %vs_cw0)
  %cw_is_csv = icmp ne i32 %cw_hc, 0
  br i1 %cw_is_csv, label %p_cw_csv, label %chk_cw_4
p_cw_csv:
  %cw_cok = call i32 @parse_csv_f32_n(ptr %vs_cw0, ptr %cw_v, i32 4)
  %cw_cb = icmp ne i32 %cw_cok, 0
  br i1 %cw_cb, label %cw_csv_done, label %err_args
cw_csv_done:
  %i_cw_csv = add i32 %i, 2
  br label %arg_next
chk_cw_4:
  br i1 %has4, label %p_cw, label %err_args
p_cw:
  br label %cw_loop
cw_loop:
  %ci = phi i32 [ 0, %p_cw ], [ %ci1, %cw_step ]
  %cai = add i32 %ip1, %ci
  %cai64 = sext i32 %cai to i64
  %cavp = getelementptr ptr, ptr %argv, i64 %cai64
  %cavs = load ptr, ptr %cavp, align 8
  %ci64 = sext i32 %ci to i64
  %cdp = getelementptr [4 x float], ptr %cw_v, i64 0, i64 %ci64
  %cok = call i32 @parse_f32_strict(ptr %cavs, ptr %cdp)
  %cok_b = icmp ne i32 %cok, 0
  br i1 %cok_b, label %cw_step, label %err_args
cw_step:
  %ci1 = add i32 %ci, 1
  %cm = icmp slt i32 %ci1, 4
  br i1 %cm, label %cw_loop, label %cw_done
cw_done:
  %i_cw = add i32 %i, 5
  br label %arg_next

c_disp:
  %edisp = call i32 @lml_str_eq(ptr %arg, ptr @f_disp)
  %bdisp = icmp ne i32 %edisp, 0
  br i1 %bdisp, label %chk_disp_arg, label %c_dj_pix
chk_disp_arg:
  br i1 %has1, label %p_disp, label %err_args
p_disp:
  %ip1_d = sext i32 %ip1 to i64
  %vp_d = getelementptr ptr, ptr %argv, i64 %ip1_d
  %vs_d = load ptr, ptr %vp_d, align 8
  store ptr %vs_d, ptr %disp_srv, align 8
  %i_ds = add i32 %i, 2
  br label %arg_next

c_dj_pix:
  %edjp = call i32 @lml_str_eq(ptr %arg, ptr @f_dj_pix)
  %bdjp = icmp ne i32 %edjp, 0
  br i1 %bdjp, label %p_dj_pix, label %c_dj_wav
p_dj_pix:
  store i32 1, ptr %dj_pix, align 4
  %i_djp = add i32 %i, 1
  br label %arg_next

c_dj_wav:
  %edjw = call i32 @lml_str_eq(ptr %arg, ptr @f_dj_wav)
  %bdjw = icmp ne i32 %edjw, 0
  br i1 %bdjw, label %p_dj_wav, label %c_dtf
p_dj_wav:
  store i32 1, ptr %dj_wav, align 4
  %i_djw = add i32 %i, 1
  br label %arg_next

c_dtf:
  %edtf = call i32 @lml_str_eq(ptr %arg, ptr @f_dtf)
  %bdtf = icmp ne i32 %edtf, 0
  br i1 %bdtf, label %p_dtf, label %c_dit
p_dtf:
  store i32 1, ptr %filter_off, align 4
  %i_dtf = add i32 %i, 1
  br label %arg_next

c_dit:
  %edit = call i32 @lml_str_eq(ptr %arg, ptr @f_dit)
  %bdit = icmp ne i32 %edit, 0
  br i1 %bdit, label %p_dit, label %c_fd
p_dit:
  call void @pbrt_set_disable_image_textures(i32 1)
  %i_dit = add i32 %i, 1
  br label %arg_next

c_fd:
  %efd = call i32 @lml_str_eq(ptr %arg, ptr @f_fd)
  %bfd = icmp ne i32 %efd, 0
  br i1 %bfd, label %p_fd, label %c_quick
p_fd:
  store i32 1, ptr %do_fd, align 4
  %i_fd = add i32 %i, 1
  br label %arg_next

c_quick:
  %eqk = call i32 @lml_str_eq(ptr %arg, ptr @f_quick)
  %bqk = icmp ne i32 %eqk, 0
  br i1 %bqk, label %p_quick, label %c_des
p_quick:
  store i32 1, ptr %do_quick, align 4
  call void @pbrt_set_quick_render(i32 1)
  %i_qk = add i32 %i, 1
  br label %arg_next

c_des:
  %edes = call i32 @lml_str_eq(ptr %arg, ptr @f_des)
  %bdes = icmp ne i32 %edes, 0
  br i1 %bdes, label %chk_des_arg, label %c_pixel
chk_des_arg:
  br i1 %has1, label %p_des, label %err_args
p_des:
  %ip1_des = sext i32 %ip1 to i64
  %vp_des = getelementptr ptr, ptr %argv, i64 %ip1_des
  %vs_des = load ptr, ptr %vp_des, align 8
  %ok_des = call i32 @parse_f32_strict(ptr %vs_des, ptr %des_tmp)
  %des_pb = icmp ne i32 %ok_des, 0
  br i1 %des_pb, label %chk_des_pos, label %err_args
chk_des_pos:
  %des_v = load float, ptr %des_tmp, align 4
  %des_gt0 = fcmp ogt float %des_v, 0.0
  br i1 %des_gt0, label %p_des_ok, label %err_args
p_des_ok:
  call void @pbrt_set_displacement_edge_scale(float %des_v)
  %i_des = add i32 %i, 2
  br label %arg_next

c_pixel:
  %epx = call i32 @lml_str_eq(ptr %arg, ptr @f_pixel)
  %bpx = icmp ne i32 %epx, 0
  br i1 %bpx, label %chk_px_arg, label %c_fmt
chk_px_arg:
  br i1 %has1, label %p_pixel, label %err_args
p_pixel:
  %ip1_px = sext i32 %ip1 to i64
  %vp_px = getelementptr ptr, ptr %argv, i64 %ip1_px
  %vs_px = load ptr, ptr %vp_px, align 8
  %ok_px = call i32 @parse_csv_i64_n(ptr %vs_px, ptr %px_tmp, i32 2)
  %px_pb = icmp ne i32 %ok_px, 0
  br i1 %px_pb, label %chk_px_rng, label %err_args
chk_px_rng:
  %px0_p = getelementptr [2 x i64], ptr %px_tmp, i64 0, i64 0
  %px1_p = getelementptr [2 x i64], ptr %px_tmp, i64 0, i64 1
  %px_x = load i64, ptr %px0_p, align 8
  %px_y = load i64, ptr %px1_p, align 8
  %px_x_lo = icmp sge i64 %px_x, -2147483648
  %px_x_hi = icmp slt i64 %px_x, 2147483647
  %px_y_lo = icmp sge i64 %px_y, -2147483648
  %px_y_hi = icmp slt i64 %px_y, 2147483647
  %px_ok0 = and i1 %px_x_lo, %px_x_hi
  %px_ok1 = and i1 %px_y_lo, %px_y_hi
  %px_ok = and i1 %px_ok0, %px_ok1
  br i1 %px_ok, label %p_pixel_ok, label %err_args
p_pixel_ok:
  %px_x1 = add i64 %px_x, 1
  %px_y1 = add i64 %px_y, 1
  %pb_s0 = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 0
  %pb_s1 = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 1
  %pb_s2 = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 2
  %pb_s3 = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 3
  store i64 %px_x, ptr %pb_s0, align 8
  store i64 %px_x1, ptr %pb_s1, align 8
  store i64 %px_y, ptr %pb_s2, align 8
  store i64 %px_y1, ptr %pb_s3, align 8
  %i_px = add i32 %i, 2
  br label %arg_next

c_fmt:
  %efmt = call i32 @lml_str_eq(ptr %arg, ptr @f_fmt)
  %bfmt = icmp ne i32 %efmt, 0
  br i1 %bfmt, label %p_fmt, label %c_upg
p_fmt:
  store i32 1, ptr %fmt_mode, align 4
  %i_fm = add i32 %i, 1
  br label %arg_next

c_upg:
  %eupg = call i32 @lml_str_eq(ptr %arg, ptr @f_upg)
  %bupg = icmp ne i32 %eupg, 0
  br i1 %bupg, label %p_upg, label %c_toply
p_upg:
  store i32 2, ptr %fmt_mode, align 4
  %i_up = add i32 %i, 1
  br label %arg_next

c_toply:
  %etpl = call i32 @lml_str_eq(ptr %arg, ptr @f_toply)
  %btpl = icmp ne i32 %etpl, 0
  br i1 %btpl, label %p_toply, label %c_pos
p_toply:
  store i32 3, ptr %fmt_mode, align 4
  %i_tp = add i32 %i, 1
  br label %arg_next

c_pos:
  %c0 = load i8, ptr %arg, align 1
  %is_flag = icmp eq i8 %c0, 45 ; '-'
  br i1 %is_flag, label %err_args, label %pos_ok
pos_ok:
  %i_pos = add i32 %i, 1
  br label %arg_next

err_args:
  call void @pbrt_err(ptr @s_err_args)
  call void @pbrt_err(ptr @s_usage)
  ret i32 1

arg_next:
  %i_n = phi i32 [ %i_nt, %p_nt_ok ], [ %i_sp, %p_spp_ok ], [ %i_o, %p_out ], [ %i_sd, %p_sd_ok ], [ %i_wf, %p_wf ], [ %i_compact, %p_compact ], [ %i_qt, %p_qt ], [ %i_st, %p_st ], [ %i_pb_csv, %pb_csv_done ], [ %i_pb, %pb_done ], [ %i_cw_csv, %cw_csv_done ], [ %i_cw, %cw_done ], [ %i_ds, %p_disp ], [ %i_djp, %p_dj_pix ], [ %i_djw, %p_dj_wav ], [ %i_dtf, %p_dtf ], [ %i_dit, %p_dit ], [ %i_fd, %p_fd ], [ %i_qk, %p_quick ], [ %i_des, %p_des_ok ], [ %i_px, %p_pixel_ok ], [ %i_fm, %p_fmt ], [ %i_up, %p_upg ], [ %i_tp, %p_toply ], [ %i_pos, %pos_ok ]
  %sp_n = phi ptr [ %scene_path, %p_nt_ok ], [ %scene_path, %p_spp_ok ], [ %scene_path, %p_out ], [ %scene_path, %p_sd_ok ], [ %scene_path, %p_wf ], [ %scene_path, %p_compact ], [ %scene_path, %p_qt ], [ %scene_path, %p_st ], [ %scene_path, %pb_csv_done ], [ %scene_path, %pb_done ], [ %scene_path, %cw_csv_done ], [ %scene_path, %cw_done ], [ %scene_path, %p_disp ], [ %scene_path, %p_dj_pix ], [ %scene_path, %p_dj_wav ], [ %scene_path, %p_dtf ], [ %scene_path, %p_dit ], [ %scene_path, %p_fd ], [ %scene_path, %p_quick ], [ %scene_path, %p_des_ok ], [ %scene_path, %p_pixel_ok ], [ %scene_path, %p_fmt ], [ %scene_path, %p_upg ], [ %scene_path, %p_toply ], [ %arg, %pos_ok ]
  %ov_n = phi ptr [ %out_ov, %p_nt_ok ], [ %out_ov, %p_spp_ok ], [ %vs_o, %p_out ], [ %out_ov, %p_sd_ok ], [ %out_ov, %p_wf ], [ %out_ov, %p_compact ], [ %out_ov, %p_qt ], [ %out_ov, %p_st ], [ %out_ov, %pb_csv_done ], [ %out_ov, %pb_done ], [ %out_ov, %cw_csv_done ], [ %out_ov, %cw_done ], [ %out_ov, %p_disp ], [ %out_ov, %p_dj_pix ], [ %out_ov, %p_dj_wav ], [ %out_ov, %p_dtf ], [ %out_ov, %p_dit ], [ %out_ov, %p_fd ], [ %out_ov, %p_quick ], [ %out_ov, %p_des_ok ], [ %out_ov, %p_pixel_ok ], [ %out_ov, %p_fmt ], [ %out_ov, %p_upg ], [ %out_ov, %p_toply ], [ %out_ov, %pos_ok ]
  %wf_n = phi i32 [ %use_wf, %p_nt_ok ], [ %use_wf, %p_spp_ok ], [ %use_wf, %p_out ], [ %use_wf, %p_sd_ok ], [ 1, %p_wf ], [ %use_wf, %p_compact ], [ %use_wf, %p_qt ], [ %use_wf, %p_st ], [ %use_wf, %pb_csv_done ], [ %use_wf, %pb_done ], [ %use_wf, %cw_csv_done ], [ %use_wf, %cw_done ], [ %use_wf, %p_disp ], [ %use_wf, %p_dj_pix ], [ %use_wf, %p_dj_wav ], [ %use_wf, %p_dtf ], [ %use_wf, %p_dit ], [ %use_wf, %p_fd ], [ %use_wf, %p_quick ], [ %use_wf, %p_des_ok ], [ %use_wf, %p_pixel_ok ], [ %use_wf, %p_fmt ], [ %use_wf, %p_upg ], [ %use_wf, %p_toply ], [ %use_wf, %pos_ok ]
  %qt_n = phi i32 [ %quiet, %p_nt_ok ], [ %quiet, %p_spp_ok ], [ %quiet, %p_out ], [ %quiet, %p_sd_ok ], [ %quiet, %p_wf ], [ %quiet, %p_compact ], [ 1, %p_qt ], [ %quiet, %p_st ], [ %quiet, %pb_csv_done ], [ %quiet, %pb_done ], [ %quiet, %cw_csv_done ], [ %quiet, %cw_done ], [ %quiet, %p_disp ], [ %quiet, %p_dj_pix ], [ %quiet, %p_dj_wav ], [ %quiet, %p_dtf ], [ %quiet, %p_dit ], [ %quiet, %p_fd ], [ %quiet, %p_quick ], [ %quiet, %p_des_ok ], [ %quiet, %p_pixel_ok ], [ %quiet, %p_fmt ], [ %quiet, %p_upg ], [ %quiet, %p_toply ], [ %quiet, %pos_ok ]
  %st_n = phi i32 [ %show_stats, %p_nt_ok ], [ %show_stats, %p_spp_ok ], [ %show_stats, %p_out ], [ %show_stats, %p_sd_ok ], [ %show_stats, %p_wf ], [ %show_stats, %p_compact ], [ %show_stats, %p_qt ], [ 1, %p_st ], [ %show_stats, %pb_csv_done ], [ %show_stats, %pb_done ], [ %show_stats, %cw_csv_done ], [ %show_stats, %cw_done ], [ %show_stats, %p_disp ], [ %show_stats, %p_dj_pix ], [ %show_stats, %p_dj_wav ], [ %show_stats, %p_dtf ], [ %show_stats, %p_dit ], [ %show_stats, %p_fd ], [ %show_stats, %p_quick ], [ %show_stats, %p_des_ok ], [ %show_stats, %p_pixel_ok ], [ %show_stats, %p_fmt ], [ %show_stats, %p_upg ], [ %show_stats, %p_toply ], [ %show_stats, %pos_ok ]
  %hpb_n = phi i32 [ %has_pb, %p_nt_ok ], [ %has_pb, %p_spp_ok ], [ %has_pb, %p_out ], [ %has_pb, %p_sd_ok ], [ %has_pb, %p_wf ], [ %has_pb, %p_compact ], [ %has_pb, %p_qt ], [ %has_pb, %p_st ], [ 1, %pb_csv_done ], [ 1, %pb_done ], [ %has_pb, %cw_csv_done ], [ %has_pb, %cw_done ], [ %has_pb, %p_disp ], [ %has_pb, %p_dj_pix ], [ %has_pb, %p_dj_wav ], [ %has_pb, %p_dtf ], [ %has_pb, %p_dit ], [ %has_pb, %p_fd ], [ %has_pb, %p_quick ], [ %has_pb, %p_des_ok ], [ 1, %p_pixel_ok ], [ %has_pb, %p_fmt ], [ %has_pb, %p_upg ], [ %has_pb, %p_toply ], [ %has_pb, %pos_ok ]
  %hcw_n = phi i32 [ %has_cw, %p_nt_ok ], [ %has_cw, %p_spp_ok ], [ %has_cw, %p_out ], [ %has_cw, %p_sd_ok ], [ %has_cw, %p_wf ], [ %has_cw, %p_compact ], [ %has_cw, %p_qt ], [ %has_cw, %p_st ], [ %has_cw, %pb_csv_done ], [ %has_cw, %pb_done ], [ 1, %cw_csv_done ], [ 1, %cw_done ], [ %has_cw, %p_disp ], [ %has_cw, %p_dj_pix ], [ %has_cw, %p_dj_wav ], [ %has_cw, %p_dtf ], [ %has_cw, %p_dit ], [ %has_cw, %p_fd ], [ %has_cw, %p_quick ], [ %has_cw, %p_des_ok ], [ %has_cw, %p_pixel_ok ], [ %has_cw, %p_fmt ], [ %has_cw, %p_upg ], [ %has_cw, %p_toply ], [ %has_cw, %pos_ok ]
  br label %arg_loop

run_main:
  %space_name = load ptr, ptr %space_slot, align 8
  %space_set = icmp ne ptr %space_name, null
  br i1 %space_set, label %parse_space, label %start
parse_space:
  %mode = call i32 @pbrt_render_space_for_name(ptr %space_name)
  %valid_space = icmp sge i32 %mode, 0
  br i1 %valid_space, label %start, label %unknown_space
unknown_space:
  call void @pbrt_err(ptr %space_name)
  call void @pbrt_err(ptr @s_space_bad)
  ret i32 1
start:
  %render_space = phi i32 [ 0, %run_main ], [ %mode, %parse_space ]
  call void @pbrt_set_quiet(i32 %quiet)
  %nr64 = load i64, ptr %n_req, align 8
  %nr32 = trunc i64 %nr64 to i32
  call void @lml_parallel_init(i32 %nr32)
  call void @pbrt_ensure_io_hooks()

  %no_scene = icmp eq ptr %scene_path, null
  br i1 %no_scene, label %run_info, label %run_render

run_info:
  %actual = call i32 @lml_parallel_num_threads()
  call void @lml_buf_init(ptr %buf)
  %p1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_banner)
  %p2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_threads_pfx)
  %act64 = sext i32 %actual to i64
  call void @lml_fmt_i64(ptr %buf, i64 %act64)
  %p3 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nl)
  %bdp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %blp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %data = load ptr, ptr %bdp, align 8
  %len = load i32, ptr %blp, align 4
  call void @lml_stdout_write(ptr %data, i32 %len)
  call void @lml_buf_free(ptr %buf)
  call void @lml_parallel_cleanup()
  ret i32 0

run_render:
  %fm_v = load i32, ptr %fmt_mode, align 4
  %do_fmt = icmp ne i32 %fm_v, 0
  br i1 %do_fmt, label %run_fmt, label %run_scene

run_fmt:
  %fmt_ok = call i32 @pbrt_scene_format_stdout(ptr %scene_path, i32 %fm_v)
  call void @lml_parallel_cleanup()
  %f_good = icmp ne i32 %fmt_ok, 0
  br i1 %f_good, label %ret_ok, label %err_fmt
err_fmt:
  call void @pbrt_err(ptr @s_err_parse)
  ret i32 1

run_scene:
  call void @pbrt_colorspace_init_builtins()
  call void @pbrt_scene_init(ptr %scene)
  ; As in v4, --seed supplies defaults for Sampler and Integrator. Explicit
  ; scene parameters are local to each of those two independent streams.
  %sd64 = load i64, ptr %seed_req, align 8
  %has_sd = icmp sge i64 %sd64, 0
  %sd32 = trunc i64 %sd64 to i32
  %default_sd = select i1 %has_sd, i32 %sd32, i32 0
  %sc_sd = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 32
  store i32 %default_sd, ptr %sc_sd, align 4
  ; Scene options can override the corresponding CLI defaults in either direction.
  %sc_wf = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 33
  store i32 %use_wf, ptr %sc_wf, align 4
  %djp_v = load i32, ptr %dj_pix, align 4
  %djw_v = load i32, ptr %dj_wav, align 4
  %djw_sh = shl i32 %djw_v, 1
  %dj_add = or i32 %djp_v, %djw_sh
  %tf_v = load i32, ptr %filter_off, align 4
  %tf_sh = shl i32 %tf_v, 2
  %fd_v = load i32, ptr %do_fd, align 4
  %fd_sh = shl i32 %fd_v, 3
  %tf_fd = or i32 %tf_sh, %fd_sh
  %options = or i32 %dj_add, %tf_fd
  %sc_djm = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 48
  store i32 %options, ptr %sc_djm, align 4
  %pok_s = call i32 @pbrt_parse_scene_in_space(ptr %scene_path, ptr %scene, i32 %render_space)
  %ok_parse = icmp ne i32 %pok_s, 0
  br i1 %ok_parse, label %apply_ov, label %err_parse

err_parse:
  call void @pbrt_err(ptr @s_err_parse)
  call void @pbrt_scene_free(ptr %scene)
  call void @lml_parallel_cleanup()
  ret i32 1

apply_ov:
  %sr64 = load i64, ptr %spp_req, align 8
  %ov_spp = icmp sgt i64 %sr64, 0
  br i1 %ov_spp, label %set_spp, label %chk_wf_ov
set_spp:
  %sr32 = trunc i64 %sr64 to i32
  %sc_spp = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 3
  store i32 %sr32, ptr %sc_spp, align 4
  ; An explicit --spp replaces both Stratified axes even for equal products.
  %sx_override = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 46
  store i32 0, ptr %sx_override, align 4
  br label %chk_wf_ov

chk_wf_ov:
  %wavefront = load i32, ptr %sc_wf, align 4
  %do_wf = icmp ne i32 %wavefront, 0
  %fd_on = call i1 @pbrt_force_diffuse_enabled(ptr %scene)
  %conflict = and i1 %fd_on, %do_wf
  br i1 %conflict, label %err_fd_wf, label %set_filter
err_fd_wf:
  call void @pbrt_err(ptr @s_err_fd_wf)
  call void @pbrt_scene_free(ptr %scene)
  call void @lml_parallel_cleanup()
  ret i32 1
set_filter:
  %opt_bits = load i32, ptr %sc_djm, align 4
  %tf_bit = and i32 %opt_bits, 4
  %tf_off = lshr i32 %tf_bit, 2
  call void @pbrt_set_disable_texture_filtering(i32 %tf_off)

  ; Ensure --quick forces spp=1 even when the scene omits Sampler (non-MLT)
  %qk_v = load i32, ptr %do_quick, align 4
  %qk_on = icmp ne i32 %qk_v, 0
  %no_spp_ov = icmp sle i64 %sr64, 0
  %qk_chk_ik = and i1 %qk_on, %no_spp_ov
  %ik_qk_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 4
  %ik_qk = load i32, ptr %ik_qk_p, align 4
  %not_mlt_qk = icmp ne i32 %ik_qk, 8
  %qk_force1 = and i1 %qk_chk_ik, %not_mlt_qk
  br i1 %qk_force1, label %qk_set1, label %chk_bounds_ov
qk_set1:
  %sc_spp_qk = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 3
  store i32 1, ptr %sc_spp_qk, align 4
  %sx_qk = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 46
  store i32 0, ptr %sx_qk, align 4
  br label %chk_bounds_ov
chk_bounds_ov:

  ; Optional CLI --pixelbounds / --cropwindow override
  %ov_b = or i32 %has_pb, %has_cw
  %do_ovb = icmp ne i32 %ov_b, 0
  br i1 %do_ovb, label %reinit_film, label %do_fin

reinit_film:
  %flm = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 1
  %fwp = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 0
  %fhp = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 1
  %fmcp = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 7
  %ffkp = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 8
  %fflt = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 11
  %fw = load i32, ptr %fwp, align 4
  %fh = load i32, ptr %fhp, align 4
  %fw_pos = icmp sgt i32 %fw, 0
  %fh_pos = icmp sgt i32 %fh, 0
  %fwh_pos = and i1 %fw_pos, %fh_pos
  br i1 %fwh_pos, label %reinit_chk_cap, label %err_film
reinit_chk_cap:
  %fw64 = sext i32 %fw to i64
  %fh64 = sext i32 %fh to i64
  %fpx_ov = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %fw64, i64 %fh64)
  %fpx = extractvalue { i64, i1 } %fpx_ov, 0
  %fov = extractvalue { i64, i1 } %fpx_ov, 1
  %fbig = icmp sgt i64 %fpx, 268435456
  %fbad_dim = or i1 %fov, %fbig
  br i1 %fbad_dim, label %err_film, label %reinit_load
reinit_load:
  %fir_p = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 6
  %fir_save = load float, ptr %fir_p, align 4
  %fmc = load float, ptr %fmcp, align 4
  %opt_p = getelementptr %struct.PbrtFilm, ptr %flm, i64 0, i32 12
  %saved_opts = load %struct.FilmOptions, ptr %opt_p, align 8
  %ffk_save = load i32, ptr %ffkp, align 4
  %flt_v = load %struct.PbrtFilter, ptr %fflt, align 4
  store %struct.PbrtFilter %flt_v, ptr %flt_copy, align 4
  %is_pb = icmp ne i32 %has_pb, 0
  br i1 %is_pb, label %ov_pb_b, label %ov_cw_b
ov_pb_b:
  %pb0p = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 0
  %pb1p = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 1
  %pb2p = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 2
  %pb3p = getelementptr [4 x i64], ptr %pb_v, i64 0, i64 3
  %bx0_64 = load i64, ptr %pb0p, align 8
  %bx1_64 = load i64, ptr %pb1p, align 8
  %by0_64 = load i64, ptr %pb2p, align 8
  %by1_64 = load i64, ptr %pb3p, align 8
  %bx0_p = trunc i64 %bx0_64 to i32
  %bx1_p = trunc i64 %bx1_64 to i32
  %by0_p = trunc i64 %by0_64 to i32
  %by1_p = trunc i64 %by1_64 to i32
  br label %do_reinit
ov_cw_b:
  %cw0p = getelementptr [4 x float], ptr %cw_v, i64 0, i64 0
  %cw1p = getelementptr [4 x float], ptr %cw_v, i64 0, i64 1
  %cw2p = getelementptr [4 x float], ptr %cw_v, i64 0, i64 2
  %cw3p = getelementptr [4 x float], ptr %cw_v, i64 0, i64 3
  %c0f_r = load float, ptr %cw0p, align 4
  %c1f_r = load float, ptr %cw1p, align 4
  %c2f_r = load float, ptr %cw2p, align 4
  %c3f_r = load float, ptr %cw3p, align 4
  %c0f = call float @pbrt_clampf(float %c0f_r, float 0.0, float 1.0)
  %c1f = call float @pbrt_clampf(float %c1f_r, float 0.0, float 1.0)
  %c2f = call float @pbrt_clampf(float %c2f_r, float 0.0, float 1.0)
  %c3f = call float @pbrt_clampf(float %c3f_r, float 0.0, float 1.0)
  %fwf = sitofp i32 %fw to float
  %fhf = sitofp i32 %fh to float
  %m0 = fmul float %c0f, %fwf
  %m1 = fmul float %c1f, %fwf
  %m2 = fmul float %c2f, %fhf
  %m3 = fmul float %c3f, %fhf
  %c0c = call float @lml_ceilf(float %m0)
  %c1c = call float @lml_ceilf(float %m1)
  %c2c = call float @lml_ceilf(float %m2)
  %c3c = call float @lml_ceilf(float %m3)
  %bx0_c = fptosi float %c0c to i32
  %bx1_c = fptosi float %c1c to i32
  %by0_c = fptosi float %c2c to i32
  %by1_c = fptosi float %c3c to i32
  br label %do_reinit
do_reinit:
  %rx0_r = phi i32 [ %bx0_p, %ov_pb_b ], [ %bx0_c, %ov_cw_b ]
  %rx1_r = phi i32 [ %bx1_p, %ov_pb_b ], [ %bx1_c, %ov_cw_b ]
  %ry0_r = phi i32 [ %by0_p, %ov_pb_b ], [ %by0_c, %ov_cw_b ]
  %ry1_r = phi i32 [ %by1_p, %ov_pb_b ], [ %by1_c, %ov_cw_b ]

  %rx0_lo = icmp slt i32 %rx0_r, 0
  %rx0_a = select i1 %rx0_lo, i32 0, i32 %rx0_r
  %rx0_hi = icmp sgt i32 %rx0_a, %fw
  %rx0 = select i1 %rx0_hi, i32 %fw, i32 %rx0_a

  %rx1_lo = icmp slt i32 %rx1_r, 0
  %rx1_a = select i1 %rx1_lo, i32 0, i32 %rx1_r
  %rx1_hi = icmp sgt i32 %rx1_a, %fw
  %rx1 = select i1 %rx1_hi, i32 %fw, i32 %rx1_a

  %ry0_lo = icmp slt i32 %ry0_r, 0
  %ry0_a = select i1 %ry0_lo, i32 0, i32 %ry0_r
  %ry0_hi = icmp sgt i32 %ry0_a, %fh
  %ry0 = select i1 %ry0_hi, i32 %fh, i32 %ry0_a

  %ry1_lo = icmp slt i32 %ry1_r, 0
  %ry1_a = select i1 %ry1_lo, i32 0, i32 %ry1_r
  %ry1_hi = icmp sgt i32 %ry1_a, %fh
  %ry1 = select i1 %ry1_hi, i32 %fh, i32 %ry1_a

  %emp_rx = icmp sge i32 %rx0, %rx1
  %emp_ry = icmp sge i32 %ry0, %ry1
  %emp_r = or i1 %emp_rx, %emp_ry
  br i1 %emp_r, label %empty_bounds, label %call_reinit
empty_bounds:
  call void @pbrt_err(ptr @err_empty_bounds)
  br label %err_film
call_reinit:
  call void @pbrt_film_free(ptr %flm)
  %fok_r = call i32 @pbrt_film_init(ptr %flm, i32 %fw, i32 %fh, i32 %rx0, i32 %ry0, i32 %rx1, i32 %ry1, float %fmc, ptr %flt_copy)
  %fok_bad = icmp eq i32 %fok_r, 0
  br i1 %fok_bad, label %err_film, label %reinit_ok
reinit_ok:
  store float %fir_save, ptr %fir_p, align 4
  store %struct.FilmOptions %saved_opts, ptr %opt_p, align 8
  store i32 %ffk_save, ptr %ffkp, align 4
  br label %do_fin

do_fin:
  %fin_ok = call i32 @pbrt_scene_finalize(ptr %scene)
  %fin_bad = icmp eq i32 %fin_ok, 0
  br i1 %fin_bad, label %err_film, label %check_compact
check_compact:
  %drop_positions = load i1, ptr %compact, align 1
  br i1 %drop_positions, label %do_compact, label %do_render
do_compact:
  call void @pbrt_scene_compact_meshes(ptr %scene)
  br label %do_render

err_film:
  call void @pbrt_err(ptr @s_err_film)
  call void @pbrt_scene_free(ptr %scene)
  call void @lml_parallel_cleanup()
  ret i32 1

do_render:
  br i1 %do_wf, label %call_wf, label %chk_ik
call_wf:
  %wok_wf = call i32 @pbrt_render_wavefront(ptr %scene, ptr %out_ov)
  br label %after_render
chk_ik:
  %ik_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 4
  %ik = load i32, ptr %ik_p, align 4
  switch i32 %ik, label %call_path [
    i32 0, label %call_path
    i32 1, label %call_vp
    i32 2, label %call_sp
    i32 3, label %call_vp
    i32 4, label %call_ao
    i32 5, label %call_lp
    i32 6, label %call_rw
    i32 7, label %call_bdpt
    i32 8, label %call_mlt
    i32 9, label %check_sppm
    i32 10, label %call_function
  ]
call_function:
  ; This diagnostic integrator writes a text report and an optional preview.
  %function_result = call i32 @pbrt_render_function(ptr %scene, ptr %out_ov)
  %function_ok = icmp ne i32 %function_result, 0
  br label %finish_render
call_vp:
  %wok_vp = call i32 @pbrt_render_volpath(ptr %scene, ptr %out_ov)
  br label %after_render
call_sp:
  %wok_sp = call i32 @pbrt_render_simplepath(ptr %scene, ptr %out_ov)
  br label %after_render
call_ao:
  %wok_ao = call i32 @pbrt_render_ao(ptr %scene, ptr %out_ov)
  br label %after_render
call_lp:
  %wok_lp = call i32 @pbrt_render_lightpath(ptr %scene, ptr %out_ov)
  br label %after_render
call_rw:
  %wok_rw = call i32 @pbrt_render_randomwalk(ptr %scene, ptr %out_ov)
  br label %after_render
call_bdpt:
  %wok_bdpt = call i32 @pbrt_render_bdpt(ptr %scene, ptr %out_ov)
  br label %after_render
call_mlt:
  %wok_mlt = call i32 @pbrt_render_mlt(ptr %scene, ptr %out_ov)
  br label %after_render
check_sppm:
  %sf = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 1, i32 8
  %sf_flags = load i32, ptr %sf, align 4
  %sf_kind = and i32 %sf_flags, 7
  %no_rgb = icmp eq i32 %sf_kind, 2
  br i1 %no_rgb, label %err_sppm, label %call_sppm
err_sppm:
  call void @pbrt_err(ptr @s_err_sppm)
  call void @pbrt_scene_free(ptr %scene)
  call void @lml_parallel_cleanup()
  ret i32 1
call_sppm:
  %wok_sppm = call i32 @pbrt_render_sppm(ptr %scene, ptr %out_ov)
  br label %after_render
call_path:
  %wok_p = call i32 @pbrt_render_path(ptr %scene, ptr %out_ov)
  br label %after_render
after_render:
  %wok = phi i32 [ %wok_wf, %call_wf ], [ %wok_vp, %call_vp ], [ %wok_sp, %call_sp ], [ %wok_ao, %call_ao ], [ %wok_lp, %call_lp ], [ %wok_rw, %call_rw ], [ %wok_bdpt, %call_bdpt ], [ %wok_mlt, %call_mlt ], [ %wok_sppm, %call_sppm ], [ %wok_p, %call_path ]
  %image_ok = icmp ne i32 %wok, 0
  %ds_p = load ptr, ptr %disp_srv, align 8
  %has_ds = icmp ne ptr %ds_p, null
  %do_ds = and i1 %image_ok, %has_ds
  br i1 %do_ds, label %send_disp, label %finish_render

send_disp:
  %flm_d = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 1
  %dok = call i32 @pbrt_film_to_image(ptr %flm_d, float 1.0, ptr %disp_img)
  %d_good = icmp ne i32 %dok, 0
  br i1 %d_good, label %do_disp_tx, label %finish_render
do_disp_tx:
  %sc_of_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 7
  %sc_of = load ptr, ptr %sc_of_p, align 8
  %has_ov_t = icmp ne ptr %out_ov, null
  %has_sc_t = icmp ne ptr %sc_of, null
  %t0 = select i1 %has_sc_t, ptr %sc_of, ptr @s_disp_title
  %dtitle = select i1 %has_ov_t, ptr %out_ov, ptr %t0
  %ds_res = call i32 @pbrt_display_send_image(ptr %ds_p, ptr %dtitle, ptr %disp_img)
  call void @lml_img_free(ptr %disp_img)
  br label %finish_render

finish_render:
  %ok_w = phi i1 [ %image_ok, %after_render ], [ %image_ok, %send_disp ], [ %image_ok, %do_disp_tx ], [ %function_ok, %call_function ]
  %do_st = icmp ne i32 %show_stats, 0
  br i1 %do_st, label %print_stats, label %cleanup_render
print_stats:
  %compact_msg = select i1 %drop_positions, ptr @s_compact_on, ptr @s_compact_off
  call void @pbrt_out(ptr %compact_msg)
  %nm_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 10
  %nmat_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 16
  %nlt_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 19
  %nsh_p = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 30
  %nm_v = load i32, ptr %nm_p, align 4
  %nmat_v = load i32, ptr %nmat_p, align 4
  %nlt_v = load i32, ptr %nlt_p, align 4
  %nsh_v = load i32, ptr %nsh_p, align 4
  %nm_64 = sext i32 %nm_v to i64
  %nmat_64 = sext i32 %nmat_v to i64
  %nlt_64 = sext i32 %nlt_v to i64
  %nsh_64 = sext i32 %nsh_v to i64
  %s_m = call i32 @pbrt_stat_register(ptr @s_stat_meshes, i32 0)
  %s_l = call i32 @pbrt_stat_register(ptr @s_stat_lights, i32 0)
  %s_mt = call i32 @pbrt_stat_register(ptr @s_stat_mats, i32 0)
  %s_sh = call i32 @pbrt_stat_register(ptr @s_stat_shapes, i32 0)
  call void @pbrt_stat_add(i32 %s_m, i64 %nm_64)
  call void @pbrt_stat_add(i32 %s_l, i64 %nlt_64)
  call void @pbrt_stat_add(i32 %s_mt, i64 %nmat_64)
  call void @pbrt_stat_add(i32 %s_sh, i64 %nsh_64)
  call void @pbrt_stat_print()
  br label %cleanup_render
cleanup_render:
  ; Skip pbrt_scene_free on CLI exit so the OS kernel reclaims all pages in one
  ; bulk exit teardown without single-threaded munmap + TLB shootdowns (matching pbrt-v4).
  call void @lml_parallel_cleanup()
  br i1 %ok_w, label %ret_ok, label %err_write

err_write:
  call void @pbrt_err(ptr @s_err_write)
  ret i32 1

ret_ok:
  ret i32 0
}
