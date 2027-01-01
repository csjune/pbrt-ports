; tests/test_io.ll -- Phase 3 unit & real-asset parity tests:
;   CRC32 / Adler32 / zlib roundtrip, PNG (real tex8.png + encode/decode),
;   EXR (real tex32.exr & env.exr + ZIP encode/decode), PFM/QOI/HDR, MIPMap, PLY.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtMIPMap = type { i32, i32, i32, float, ptr }
%struct.PbrtTriMeshData = type { i32, i32, ptr, ptr, ptr, ptr }

declare void @lml_test_record(ptr, i32)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare float @llvm.fabs.f32(float)

declare i32 @lml_crc32(ptr, i64, i32)
declare i32 @lml_adler32(ptr, i64)
declare i32 @lml_zlib_compress(ptr, i64, ptr, i64, ptr)
declare i32 @lml_zlib_decompress(ptr, i64, ptr, i64, ptr)

declare i32 @lml_img_convert_format(ptr, i32, i32, ptr)
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)

declare i32 @pbrt_normalmap_take(ptr, ptr)
declare %struct.Vec3f @pbrt_normalmap_rgb(ptr, float, float)
declare i32 @pbrt_mipmap_init(ptr, ptr, i32, i32, float)
declare void @pbrt_mipmap_free(ptr)
declare float @pbrt_mipmap_lookup_scalar(ptr, float, float, float, float, float, float)
declare %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr, float, float, float, float, float, float)

declare i32 @pbrt_ply_read(ptr, ptr)
declare i32 @pbrt_ply_write_binary(ptr, ptr)
declare void @pbrt_trimesh_free(ptr)
declare i32 @pbrt_exr_decode(ptr, i64, ptr)
declare i32 @pbrt_exr_encode(ptr, ptr, ptr)
declare i32 @pbrt_display_parse_hostport(ptr, ptr, ptr)

@g_io_name = internal global ptr null, align 8
@g_io_ok = internal global i32 1, align 4

@n_io1 = private unnamed_addr constant [22 x i8] c"io/crc32_adler32_zlib\00", align 1
@n_io2 = private unnamed_addr constant [26 x i8] c"io/png_real_and_roundtrip\00", align 1
@n_io3 = private unnamed_addr constant [26 x i8] c"io/exr_real_and_roundtrip\00", align 1
@n_io4 = private unnamed_addr constant [25 x i8] c"io/pfm_qoi_hdr_roundtrip\00", align 1
@n_io5 = private unnamed_addr constant [20 x i8] c"io/mipmap_trilinear\00", align 1
@n_io6 = private unnamed_addr constant [24 x i8] c"io/ply_bin_and_ascii_ok\00", align 1
@n_io7 = private unnamed_addr constant [30 x i8] c"io/mipmap_nonsq_nan_filter_fs\00", align 1
@n_io8 = private unnamed_addr constant [32 x i8] c"io/exr_2ch_encode_and_hardening\00", align 1
@n_io9 = private unnamed_addr constant [33 x i8] c"io/ply_hardening_gz_ngon_display\00", align 1

@p_tmp_neg = private unnamed_addr constant [31 x i8] c"build/test_tmp/pbrt_d1_neg.bin\00", align 1
@p_tmp_ply1 = private unnamed_addr constant [33 x i8] c"build/test_tmp/pbrt_d1_trunc.ply\00", align 1
@p_tmp_ply2 = private unnamed_addr constant [31 x i8] c"build/test_tmp/pbrt_d1_oob.ply\00", align 1
@p_tmp_ply3 = private unnamed_addr constant [33 x i8] c"build/test_tmp/pbrt_d1_ok.ply.gz\00", align 1
@p_tmp_ply4 = private unnamed_addr constant [34 x i8] c"build/test_tmp/pbrt_d1_bad.ply.gz\00", align 1
@p_tmp_ply5 = private unnamed_addr constant [32 x i8] c"build/test_tmp/pbrt_d1_ngon.ply\00", align 1
@s_hp_local = private unnamed_addr constant [16 x i8] c"localhost:14158\00", align 1
@s_hp_ip = private unnamed_addr constant [15 x i8] c"127.0.0.1:8080\00", align 1
@s_hp_bad_ip = private unnamed_addr constant [16 x i8] c"999.0.0.1:14158\00", align 1
@s_hp_bad_port = private unnamed_addr constant [12 x i8] c"127.0.0.1:0\00", align 1

@c_exr_comp6 = private unnamed_addr constant [132 x i8] c"\76\2F\31\01\02\00\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\59\00\01\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\01\00\00\00\06\64\61\74\61\57\69\6E\64\6F\77\00\62\6F\78\32\69\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\7A\00\00\00\00\00\00\00\00\00\00\00\02\00\00\00\00\3C", align 4
@c_exr_none_short = private unnamed_addr constant [131 x i8] c"\76\2F\31\01\02\00\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\59\00\01\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\01\00\00\00\00\64\61\74\61\57\69\6E\64\6F\77\00\62\6F\78\32\69\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\7A\00\00\00\00\00\00\00\00\00\00\00\01\00\00\00\00", align 4
@c_ply_bin_trunc = private unnamed_addr constant [179 x i8] c"\70\6C\79\0A\66\6F\72\6D\61\74\20\62\69\6E\61\72\79\5F\6C\69\74\74\6C\65\5F\65\6E\64\69\61\6E\20\31\2E\30\0A\65\6C\65\6D\65\6E\74\20\76\65\72\74\65\78\20\34\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\78\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\79\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\7A\0A\65\6C\65\6D\65\6E\74\20\66\61\63\65\20\31\0A\70\72\6F\70\65\72\74\79\20\6C\69\73\74\20\75\63\68\61\72\20\69\6E\74\20\76\65\72\74\65\78\5F\69\6E\64\69\63\65\73\0A\65\6E\64\5F\68\65\61\64\65\72\0A\00\00\00\00\00\00\00\00\00\00", align 4
@c_ply_bin_oob = private unnamed_addr constant [218 x i8] c"\70\6C\79\0A\66\6F\72\6D\61\74\20\62\69\6E\61\72\79\5F\6C\69\74\74\6C\65\5F\65\6E\64\69\61\6E\20\31\2E\30\0A\65\6C\65\6D\65\6E\74\20\76\65\72\74\65\78\20\33\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\78\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\79\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\7A\0A\65\6C\65\6D\65\6E\74\20\66\61\63\65\20\31\0A\70\72\6F\70\65\72\74\79\20\6C\69\73\74\20\75\63\68\61\72\20\69\6E\74\20\76\65\72\74\65\78\5F\69\6E\64\69\63\65\73\0A\65\6E\64\5F\68\65\61\64\65\72\0A\00\00\00\00\00\00\00\00\00\00\00\00\00\00\80\3F\00\00\00\00\00\00\00\00\00\00\00\00\00\00\80\3F\00\00\00\00\03\00\00\00\00\01\00\00\00\63\00\00\00", align 4
@c_ply_gz_ok = private unnamed_addr constant [129 x i8] c"\1F\8B\08\00\00\00\00\00\02\FF\5D\8D\E1\0A\C3\20\0C\84\FF\E7\29\EE\09\86\AE\0F\54\82\46\1A\B0\2A\EA\46\DD\D3\CF\F5\47\07\E5\20\77\7C\09\B9\12\07\85\5C\77\EE\E0\E6\54\61\1F\86\24\CA\2E\A9\E3\2D\B5\CB\81\85\4A\CD\65\E6\81\10\F3\BC\3C\EE\60\DC\C1\E7\FA\11\D8\09\EC\7F\1F\B5\75\BC\DC\C6\15\7A\55\AC\9A\BC\3A\69\24\C9\AF\9B\B0\97\4A\06\53\64\CF\69\30\9D\16\FC\FC\F9\05\B0\AE\C1\CE\B3\00\00\00", align 4
@c_ply_gz_bad = private unnamed_addr constant [129 x i8] c"\1F\8B\08\00\00\00\00\00\02\FF\5D\8D\51\0A\03\21\0C\44\FF\73\8A\39\41\51\F6\40\8B\68\64\03\AE\4A\B4\45\7B\FA\DA\7E\6C\61\19\C8\0C\2F\21\53\D3\A4\58\F4\74\1D\AE\79\11\D8\87\21\4E\7C\72\EE\78\B1\76\1E\D8\A8\6A\A9\2B\4F\C4\54\D6\E5\B8\83\79\07\EF\EB\47\74\9E\61\FF\FB\24\AD\E3\E9\0F\A7\90\AB\62\97\1C\C4\73\23\CE\61\3F\D8\05\56\32\58\22\FB\9B\06\CB\69\C3\D7\C7\18\1F\8F\FE\47\50\B5\00\00\00", align 4
@c_ply_line = private unnamed_addr constant [922 x i8] c"\70\6C\79\0A\66\6F\72\6D\61\74\20\61\73\63\69\69\20\31\2E\30\0A\65\6C\65\6D\65\6E\74\20\6A\75\6E\6B\20\32\0A\70\72\6F\70\65\72\74\79\20\69\6E\74\20\74\61\67\0A\70\72\6F\70\65\72\74\79\20\6C\69\73\74\20\75\63\68\61\72\20\66\6C\6F\61\74\20\77\65\69\67\68\74\73\0A\65\6C\65\6D\65\6E\74\20\76\65\72\74\65\78\20\37\30\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\78\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\79\0A\70\72\6F\70\65\72\74\79\20\66\6C\6F\61\74\20\7A\0A\65\6C\65\6D\65\6E\74\20\66\61\63\65\20\31\0A\70\72\6F\70\65\72\74\79\20\6C\69\73\74\20\75\63\68\61\72\20\69\6E\74\20\76\65\72\74\65\78\5F\69\6E\64\69\63\65\73\0A\65\6E\64\5F\68\65\61\64\65\72\0A\31\30\20\32\20\30\2E\35\20\31\2E\35\0A\32\30\20\30\0A\30\20\30\20\30\0A\31\20\30\20\30\0A\32\20\30\20\30\0A\33\20\30\20\30\0A\34\20\30\20\30\0A\35\20\30\20\30\0A\36\20\30\20\30\0A\37\20\30\20\30\0A\38\20\30\20\30\0A\39\20\30\20\30\0A\31\30\20\30\20\30\0A\31\31\20\30\20\30\0A\31\32\20\30\20\30\0A\31\33\20\30\20\30\0A\31\34\20\30\20\30\0A\31\35\20\30\20\30\0A\31\36\20\30\20\30\0A\31\37\20\30\20\30\0A\31\38\20\30\20\30\0A\31\39\20\30\20\30\0A\32\30\20\30\20\30\0A\32\31\20\30\20\30\0A\32\32\20\30\20\30\0A\32\33\20\30\20\30\0A\32\34\20\30\20\30\0A\32\35\20\30\20\30\0A\32\36\20\30\20\30\0A\32\37\20\30\20\30\0A\32\38\20\30\20\30\0A\32\39\20\30\20\30\0A\33\30\20\30\20\30\0A\33\31\20\30\20\30\0A\33\32\20\30\20\30\0A\33\33\20\30\20\30\0A\33\34\20\30\20\30\0A\33\35\20\30\20\30\0A\33\36\20\30\20\30\0A\33\37\20\30\20\30\0A\33\38\20\30\20\30\0A\33\39\20\30\20\30\0A\34\30\20\30\20\30\0A\34\31\20\30\20\30\0A\34\32\20\30\20\30\0A\34\33\20\30\20\30\0A\34\34\20\30\20\30\0A\34\35\20\30\20\30\0A\34\36\20\30\20\30\0A\34\37\20\30\20\30\0A\34\38\20\30\20\30\0A\34\39\20\30\20\30\0A\35\30\20\30\20\30\0A\35\31\20\30\20\30\0A\35\32\20\30\20\30\0A\35\33\20\30\20\30\0A\35\34\20\30\20\30\0A\35\35\20\30\20\30\0A\35\36\20\30\20\30\0A\35\37\20\30\20\30\0A\35\38\20\30\20\30\0A\35\39\20\30\20\30\0A\36\30\20\30\20\30\0A\36\31\20\30\20\30\0A\36\32\20\30\20\30\0A\36\33\20\30\20\30\0A\36\34\20\30\20\30\0A\36\35\20\30\20\30\0A\36\36\20\30\20\30\0A\36\37\20\30\20\30\0A\36\38\20\30\20\30\0A\36\39\20\30\20\30\0A\37\30\20\30\20\31\20\32\20\33\20\34\20\35\20\36\20\37\20\38\20\39\20\31\30\20\31\31\20\31\32\20\31\33\20\31\34\20\31\35\20\31\36\20\31\37\20\31\38\20\31\39\20\32\30\20\32\31\20\32\32\20\32\33\20\32\34\20\32\35\20\32\36\20\32\37\20\32\38\20\32\39\20\33\30\20\33\31\20\33\32\20\33\33\20\33\34\20\33\35\20\33\36\20\33\37\20\33\38\20\33\39\20\34\30\20\34\31\20\34\32\20\34\33\20\34\34\20\34\35\20\34\36\20\34\37\20\34\38\20\34\39\20\35\30\20\35\31\20\35\32\20\35\33\20\35\34\20\35\35\20\35\36\20\35\37\20\35\38\20\35\39\20\36\30\20\36\31\20\36\32\20\36\33\20\36\34\20\36\35\20\36\36\20\36\37\20\36\38\20\36\39\0A", align 4
@c_ply_ngon = private unnamed_addr constant [1086 x i8] c"ply\0Aformat ascii 1.0\0Aelement junk 2\0Aproperty int tag\0Aproperty list uchar float weights\0Aelement vertex 70\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A10 2 0.5 1.5\0A20 0\0A0 0 0\0A1 1 0\0A2 4 0\0A3 9 0\0A4 16 0\0A5 25 0\0A6 36 0\0A7 49 0\0A8 64 0\0A9 81 0\0A10 100 0\0A11 121 0\0A12 144 0\0A13 169 0\0A14 196 0\0A15 225 0\0A16 256 0\0A17 289 0\0A18 324 0\0A19 361 0\0A20 400 0\0A21 441 0\0A22 484 0\0A23 529 0\0A24 576 0\0A25 625 0\0A26 676 0\0A27 729 0\0A28 784 0\0A29 841 0\0A30 900 0\0A31 961 0\0A32 1024 0\0A33 1089 0\0A34 1156 0\0A35 1225 0\0A36 1296 0\0A37 1369 0\0A38 1444 0\0A39 1521 0\0A40 1600 0\0A41 1681 0\0A42 1764 0\0A43 1849 0\0A44 1936 0\0A45 2025 0\0A46 2116 0\0A47 2209 0\0A48 2304 0\0A49 2401 0\0A50 2500 0\0A51 2601 0\0A52 2704 0\0A53 2809 0\0A54 2916 0\0A55 3025 0\0A56 3136 0\0A57 3249 0\0A58 3364 0\0A59 3481 0\0A60 3600 0\0A61 3721 0\0A62 3844 0\0A63 3969 0\0A64 4096 0\0A65 4225 0\0A66 4356 0\0A67 4489 0\0A68 4624 0\0A69 4761 0\0A70 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69\0A", align 4

@s_123456789 = private unnamed_addr constant [10 x i8] c"123456789\00", align 1
@s_wiki = private unnamed_addr constant [10 x i8] c"Wikipedia\00", align 1
@p_tex8 = private unnamed_addr constant [20 x i8] c"tests/data/tex8.png\00", align 1
@p_tex32 = private unnamed_addr constant [21 x i8] c"tests/data/tex32.exr\00", align 1
@p_env = private unnamed_addr constant [19 x i8] c"tests/data/env.exr\00", align 1
@p_out_png = private unnamed_addr constant [19 x i8] c"build/test_out.png\00", align 1
@p_out_exr = private unnamed_addr constant [19 x i8] c"build/test_out.exr\00", align 1
@p_out_pfm = private unnamed_addr constant [19 x i8] c"build/test_out.pfm\00", align 1
@p_out_qoi = private unnamed_addr constant [19 x i8] c"build/test_out.qoi\00", align 1
@p_out_hdr = private unnamed_addr constant [19 x i8] c"build/test_out.hdr\00", align 1
@p_out_ply = private unnamed_addr constant [19 x i8] c"build/test_out.ply\00", align 1
@p_asc_ply = private unnamed_addr constant [19 x i8] c"build/test_asc.ply\00", align 1

@s_asc_ply = private unnamed_addr constant [189 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 4\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 0\0A1 0 0\0A1 1 0\0A0 1 0\0A4 0 1 2 3\0A\00", align 1

define internal void @io_begin(ptr %n) nounwind {
entry:
  store ptr %n, ptr @g_io_name, align 8
  store i32 1, ptr @g_io_ok, align 4
  ret void
}

define internal void @io_check(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %fail
fail:
  store i32 0, ptr @g_io_ok, align 4
  ret void
ok:
  ret void
}

define internal void @io_end() nounwind {
entry:
  %nm = load ptr, ptr @g_io_name, align 8
  %ok = load i32, ptr @g_io_ok, align 4
  call void @lml_test_record(ptr %nm, i32 %ok)
  ret void
}

define internal i1 @near_f(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

; Compute average of channel c over full image
define internal float @img_avg_ch(ptr %img, i32 %c) nounwind {
entry:
  %p0 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %p1 = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %p0, align 4
  %h = load i32, ptr %p1, align 4
  br label %yloop
yloop:
  %y = phi i32 [ 0, %entry ], [ %y1, %ynext ]
  %sum = phi double [ 0.0, %entry ], [ %sx_n, %ynext ]
  %ydone = icmp sge i32 %y, %h
  br i1 %ydone, label %done, label %xloop
xloop:
  %x = phi i32 [ 0, %yloop ], [ %x1, %xloop ]
  %sum_x = phi double [ %sum, %yloop ], [ %sx_n, %xloop ]
  %v = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 1)
  %vd = fpext float %v to double
  %sx_n = fadd double %sum_x, %vd
  %x1 = add i32 %x, 1
  %xmore = icmp slt i32 %x1, %w
  br i1 %xmore, label %xloop, label %ynext
ynext:
  %y1 = add i32 %y, 1
  br label %yloop
done:
  %wh = mul i32 %w, %h
  %whd = sitofp i32 %wh to double
  %avgd = fdiv double %sum, %whd
  %avg = fptrunc double %avgd to float
  ret float %avg
}

; ============================================================================
; 1. CRC32, Adler32, zlib Compress / Decompress
; ============================================================================
define internal void @t_zlib() nounwind {
entry:
  %clen = alloca i64, align 8
  %dlen = alloca i64, align 8
  call void @io_begin(ptr @n_io1)

  ; CRC32("123456789") == 0xCBF43926 = -873187034
  %c = call i32 @lml_crc32(ptr @s_123456789, i64 9, i32 0)
  %c_ok = icmp eq i32 %c, -873187034
  call void @io_check(i1 %c_ok)

  ; Adler32("Wikipedia") == 0x11E60398 = 300286872
  %a = call i32 @lml_adler32(ptr @s_wiki, i64 9)
  %a_ok = icmp eq i32 %a, 300286872
  call void @io_check(i1 %a_ok)

  ; 8192-byte patterned buffer zlib compress -> decompress roundtrip
  %src = call ptr @lml_alloc_zero(i64 8192)
  %cmp = call ptr @lml_alloc_zero(i64 10000)
  %dec = call ptr @lml_alloc_zero(i64 8192)
  br label %fill
fill:
  %fi = phi i64 [ 0, %entry ], [ %fi1, %fill ]
  %v0 = srem i64 %fi, 37
  %v1 = mul i64 %v0, 7
  %vb = trunc i64 %v1 to i8
  %sp = getelementptr i8, ptr %src, i64 %fi
  store i8 %vb, ptr %sp, align 1
  %fi1 = add i64 %fi, 1
  %fmore = icmp slt i64 %fi1, 8192
  br i1 %fmore, label %fill, label %run_z

run_z:
  %cok = call i32 @lml_zlib_compress(ptr %src, i64 8192, ptr %cmp, i64 10000, ptr %clen)
  %cl = load i64, ptr %clen, align 8
  %cok_b = icmp ne i32 %cok, 0
  %shrank = icmp slt i64 %cl, 2000
  call void @io_check(i1 %cok_b)
  call void @io_check(i1 %shrank)

  %dok = call i32 @lml_zlib_decompress(ptr %cmp, i64 %cl, ptr %dec, i64 8192, ptr %dlen)
  %dl = load i64, ptr %dlen, align 8
  %dok_b = icmp ne i32 %dok, 0
  %dl_ok = icmp eq i64 %dl, 8192
  call void @io_check(i1 %dok_b)
  call void @io_check(i1 %dl_ok)
  br label %vloop

vloop:
  %vi = phi i64 [ 0, %run_z ], [ %vi1, %vloop ]
  %pa = getelementptr i8, ptr %src, i64 %vi
  %pb = getelementptr i8, ptr %dec, i64 %vi
  %ba = load i8, ptr %pa, align 1
  %bb = load i8, ptr %pb, align 1
  %eq = icmp eq i8 %ba, %bb
  call void @io_check(i1 %eq)
  %vi1 = add i64 %vi, 1
  %vmore = icmp slt i64 %vi1, 8192
  br i1 %vmore, label %vloop, label %done

done:
  call void @lml_free(ptr %src)
  call void @lml_free(ptr %cmp)
  call void @lml_free(ptr %dec)
  call void @io_end()
  ret void
}

; ============================================================================
; 2. Real PNG (tex8.png) Decode & Encode/Decode Roundtrip
; ============================================================================
define internal void @t_png() nounwind {
entry:
  %im = alloca %struct.PbrtImage, align 8
  %im2 = alloca %struct.PbrtImage, align 8
  call void @io_begin(ptr @n_io2)

  %rok = call i32 @pbrt_image_read(ptr @p_tex8, ptr %im)
  %r_b = icmp ne i32 %rok, 0
  call void @io_check(i1 %r_b)
  br i1 %r_b, label %verify, label %done

verify:
  %p0 = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 0
  %p1 = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 1
  %p2 = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 2
  %w = load i32, ptr %p0, align 4
  %h = load i32, ptr %p1, align 4
  %ch = load i32, ptr %p2, align 4
  %w_ok = icmp eq i32 %w, 256
  %h_ok = icmp eq i32 %h, 256
  %c_ok = icmp eq i32 %ch, 3
  call void @io_check(i1 %w_ok)
  call void @io_check(i1 %h_ok)
  call void @io_check(i1 %c_ok)

  ; Compare averages with pbrt-v4 imgtool info: R=0.499641, G=0.500743, B=0.524631
  %ar = call float @img_avg_ch(ptr %im, i32 0)
  %ag = call float @img_avg_ch(ptr %im, i32 1)
  %ab = call float @img_avg_ch(ptr %im, i32 2)
  %okr = call i1 @near_f(float %ar, float f0x3EFFD0EE, float f0x3B03126F) ; 0.499641 +- 0.002
  %okg = call i1 @near_f(float %ag, float f0x3F0030B1, float f0x3B03126F) ; 0.500743
  %okb = call i1 @near_f(float %ab, float f0x3F064DF4, float f0x3B03126F) ; 0.524631
  call void @io_check(i1 %okr)
  call void @io_check(i1 %okg)
  call void @io_check(i1 %okb)

  ; Encode -> build/test_out.png -> Read back and compare
  %wok = call i32 @pbrt_image_write(ptr @p_out_png, ptr %im)
  %w_b = icmp ne i32 %wok, 0
  call void @io_check(i1 %w_b)
  %r2ok = call i32 @pbrt_image_read(ptr @p_out_png, ptr %im2)
  %r2_b = icmp ne i32 %r2ok, 0
  call void @io_check(i1 %r2_b)
  br i1 %r2_b, label %cmp2, label %cleanup1

cmp2:
  %ar2 = call float @img_avg_ch(ptr %im2, i32 0)
  %ab2 = call float @img_avg_ch(ptr %im2, i32 2)
  %rt_r = call i1 @near_f(float %ar, float %ar2, float f0x38D1B717) ; 1e-4
  %rt_b = call i1 @near_f(float %ab, float %ab2, float f0x38D1B717)
  call void @io_check(i1 %rt_r)
  call void @io_check(i1 %rt_b)
  call void @lml_img_free(ptr %im2)
  br label %cleanup1

cleanup1:
  call void @lml_img_free(ptr %im)
  br label %done

done:
  call void @io_end()
  ret void
}

; ============================================================================
; 3. Real EXR (tex32.exr & env.exr) Decode & ZIP Float Encode Roundtrip
; ============================================================================
define internal void @t_exr() nounwind {
entry:
  %im1 = alloca %struct.PbrtImage, align 8
  %im2 = alloca %struct.PbrtImage, align 8
  %im3 = alloca %struct.PbrtImage, align 8
  call void @io_begin(ptr @n_io3)

  ; tex32.exr: 128x128 Float ZIP; pbrt-v4 avg R=0.52207, G=0.568428, B=0.324989
  %ok1 = call i32 @pbrt_image_read(ptr @p_tex32, ptr %im1)
  %b1 = icmp ne i32 %ok1, 0
  call void @io_check(i1 %b1)
  br i1 %b1, label %chk1, label %done

chk1:
  %ar1 = call float @img_avg_ch(ptr %im1, i32 0)
  %ag1 = call float @img_avg_ch(ptr %im1, i32 1)
  %ab1 = call float @img_avg_ch(ptr %im1, i32 2)
  %k1r = call i1 @near_f(float %ar1, float f0x3F05A660, float f0x3A83126F) ; 0.52207 +- 1e-3
  %k1g = call i1 @near_f(float %ag1, float f0x3F11847D, float f0x3A83126F) ; 0.568428
  %k1b = call i1 @near_f(float %ab1, float f0x3EA664F7, float f0x3A83126F) ; 0.324989
  call void @io_check(i1 %k1r)
  call void @io_check(i1 %k1g)
  call void @io_check(i1 %k1b)
  call void @lml_img_free(ptr %im1)

  ; env.exr: 128x128 Float ZIP HDR; pbrt-v4 avg R=0.71358, G=0.72177, B=0.789054
  %ok2 = call i32 @pbrt_image_read(ptr @p_env, ptr %im2)
  %b2 = icmp ne i32 %ok2, 0
  call void @io_check(i1 %b2)
  br i1 %b2, label %chk2, label %done

chk2:
  %ar2 = call float @img_avg_ch(ptr %im2, i32 0)
  %ag2 = call float @img_avg_ch(ptr %im2, i32 1)
  %ab2 = call float @img_avg_ch(ptr %im2, i32 2)
  %k2r = call i1 @near_f(float %ar2, float f0x3F36AD29, float f0x3A83126F) ; 0.71358
  %k2g = call i1 @near_f(float %ag2, float f0x3F38C5EA, float f0x3A83126F) ; 0.72177
  %k2b = call i1 @near_f(float %ab2, float f0x3F49FF74, float f0x3A83126F) ; 0.789054
  call void @io_check(i1 %k2r)
  call void @io_check(i1 %k2g)
  call void @io_check(i1 %k2b)

  ; Write build/test_out.exr (ZIP) and read back bit-exact!
  %wok = call i32 @pbrt_image_write(ptr @p_out_exr, ptr %im2)
  %wb = icmp ne i32 %wok, 0
  call void @io_check(i1 %wb)
  %ok3 = call i32 @pbrt_image_read(ptr @p_out_exr, ptr %im3)
  %b3 = icmp ne i32 %ok3, 0
  call void @io_check(i1 %b3)
  br i1 %b3, label %chk3, label %clean2

chk3:
  %v_orig = call float @lml_img_get_channel(ptr %im2, i32 73, i32 41, i32 1, i32 1)
  %v_rt = call float @lml_img_get_channel(ptr %im3, i32 73, i32 41, i32 1, i32 1)
  %exact = fcmp oeq float %v_orig, %v_rt
  call void @io_check(i1 %exact)
  call void @lml_img_free(ptr %im3)
  br label %clean2

clean2:
  call void @lml_img_free(ptr %im2)
  br label %done

done:
  call void @io_end()
  ret void
}

; ============================================================================
; 4. PFM, QOI, Radiance HDR Roundtrips
; ============================================================================
define internal void @t_pfm_qoi_hdr() nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %im = alloca %struct.PbrtImage, align 8
  call void @io_begin(ptr @n_io4)

  %ok0 = call i32 @lml_img_init(ptr %src, i32 16, i32 12, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %src, i32 5, i32 7, i32 0, float 0.75)
  call void @lml_img_set_channel(ptr %src, i32 5, i32 7, i32 1, float 0.5)
  call void @lml_img_set_channel(ptr %src, i32 5, i32 7, i32 2, float 0.25)

  ; PFM roundtrip (bit-exact float)
  %wp = call i32 @pbrt_image_write(ptr @p_out_pfm, ptr %src)
  %rp = call i32 @pbrt_image_read(ptr @p_out_pfm, ptr %im)
  %p_ok = icmp ne i32 %rp, 0
  call void @io_check(i1 %p_ok)
  br i1 %p_ok, label %chk_p, label %do_qoi
chk_p:
  %pr = call float @lml_img_get_channel(ptr %im, i32 5, i32 7, i32 0, i32 1)
  %pb = call float @lml_img_get_channel(ptr %im, i32 5, i32 7, i32 2, i32 1)
  %pok1 = call i1 @near_f(float %pr, float 0.75, float 0.0)
  %pok2 = call i1 @near_f(float %pb, float 0.25, float 0.0)
  call void @io_check(i1 %pok1)
  call void @io_check(i1 %pok2)
  call void @lml_img_free(ptr %im)
  br label %do_qoi

do_qoi:
  ; QOI roundtrip (8-bit sRGB)
  %wq = call i32 @pbrt_image_write(ptr @p_out_qoi, ptr %src)
  %rq = call i32 @pbrt_image_read(ptr @p_out_qoi, ptr %im)
  %q_ok = icmp ne i32 %rq, 0
  call void @io_check(i1 %q_ok)
  br i1 %q_ok, label %chk_q, label %do_hdr
chk_q:
  %qr = call float @lml_img_get_channel(ptr %im, i32 5, i32 7, i32 0, i32 1)
  %qok1 = call i1 @near_f(float %qr, float 0.75, float f0x3C23D70A) ; 0.01
  call void @io_check(i1 %qok1)
  call void @lml_img_free(ptr %im)
  br label %do_hdr

do_hdr:
  ; Radiance HDR roundtrip
  %wh = call i32 @pbrt_image_write(ptr @p_out_hdr, ptr %src)
  %rh = call i32 @pbrt_image_read(ptr @p_out_hdr, ptr %im)
  %h_ok = icmp ne i32 %rh, 0
  call void @io_check(i1 %h_ok)
  br i1 %h_ok, label %chk_h, label %done
chk_h:
  %hr = call float @lml_img_get_channel(ptr %im, i32 5, i32 7, i32 0, i32 1)
  %hok1 = call i1 @near_f(float %hr, float 0.75, float f0x3C23D70A)
  call void @io_check(i1 %hok1)
  call void @lml_img_free(ptr %im)
  br label %done

done:
  call void @lml_img_free(ptr %src)
  call void @io_end()
  ret void
}

; ============================================================================
; 5. MIPMap Pyramid & Trilinear Lookup
; ============================================================================
@n_u8_base = private unnamed_addr constant [18 x i8] c"io/mipmap_u8_base\00"

; All sRGB and linear alpha codes must round-trip just like the original
; FP32-to-U8 converter. A mipmap must never borrow caller-owned pixels.
define internal void @t_u8_base() nounwind {
entry:
  %m = alloca %struct.PbrtMIPMap, align 8
  %src = alloca %struct.PbrtImage, align 8
  %lin = alloca %struct.PbrtImage, align 8
  %ref = alloca %struct.PbrtImage, align 8
  %bytes = alloca [256 x i32], align 4
  call void @io_begin(ptr @n_u8_base)
  store %struct.PbrtImage { i32 256, i32 1, i32 4, i32 0, i32 1, i32 1, ptr null, i64 1024 }, ptr %src, align 8
  %pixels = getelementptr %struct.PbrtImage, ptr %src, i64 0, i32 6
  store ptr %bytes, ptr %pixels, align 8
  br label %fill
fill:
  %x = phi i32 [ 0, %entry ], [ %nx, %fill ]
  %four = mul i32 %x, 16843009
  %at = getelementptr i32, ptr %bytes, i32 %x
  store i32 %four, ptr %at, align 4
  %nx = add i32 %x, 1
  %more = icmp ult i32 %nx, 256
  br i1 %more, label %fill, label %linear
linear:
  %r = call i32 @lml_img_convert_format(ptr %src, i32 2, i32 0, ptr %lin)
  %ok = icmp ne i32 %r, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %encode, label %done
encode:
  %q = call i32 @lml_img_convert_format(ptr %lin, i32 0, i32 1, ptr %ref)
  call void @lml_img_free(ptr %lin)
  %good = icmp ne i32 %q, 0
  call void @io_check(i1 %good)
  br i1 %good, label %build, label %done
build:
  %b = call i32 @pbrt_mipmap_init(ptr %m, ptr %src, i32 1, i32 2, float 8.0)
  %built = icmp ne i32 %b, 0
  call void @io_check(i1 %built)
  br i1 %built, label %base, label %free_ref
base:
  %lp = getelementptr %struct.PbrtMIPMap, ptr %m, i64 0, i32 4
  %l = load ptr, ptr %lp, align 8
  %ap = getelementptr %struct.PbrtImage, ptr %l, i64 0, i32 6
  %a = load ptr, ptr %ap, align 8
  %rp = getelementptr %struct.PbrtImage, ptr %ref, i64 0, i32 6
  %e = load ptr, ptr %rp, align 8
  %owned = icmp ne ptr %a, %bytes
  call void @io_check(i1 %owned)
  br i1 %owned, label %compare, label %free_ref
compare:
  %i = phi i32 [ 0, %base ], [ %next, %compare ]
  %pa = getelementptr i32, ptr %a, i32 %i
  %pe = getelementptr i32, ptr %e, i32 %i
  %actual = load i32, ptr %pa, align 1
  %expect = load i32, ptr %pe, align 1
  %match = icmp eq i32 %actual, %expect
  call void @io_check(i1 %match)
  %next = add i32 %i, 1
  %again = icmp ult i32 %next, 256
  br i1 %again, label %compare, label %free_map
free_map:
  call void @pbrt_mipmap_free(ptr %m)
  br label %free_ref
free_ref:
  call void @lml_img_free(ptr %ref)
  br label %done
done:
  call void @io_end()
  ret void
}

@n_normal_grid = private unnamed_addr constant [22 x i8] c"io/normal_native_grid\00"

define internal void @t_normal_grid() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  %img = alloca %struct.PbrtImage, align 8
  call void @io_begin(ptr @n_normal_grid)
  %init = call i32 @lml_img_init(ptr %img, i32 3, i32 1, i32 3, i32 1, i32 0)
  %ok = icmp ne i32 %init, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %fill, label %done
fill:
  ; A non-power-of-two image with a red, green and blue texel.
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 2, i32 0, i32 2, float 1.0)
  %own = call i32 @pbrt_normalmap_take(ptr %mm, ptr %img)
  %taken = icmp ne i32 %own, 0
  call void @io_check(i1 %taken)
  call void @lml_img_free(ptr %img)
  br i1 %taken, label %sample, label %done
sample:
  %center = call %struct.Vec3f @pbrt_normalmap_rgb(ptr %mm, float 0.5, float 0.5)
  %g = extractvalue %struct.Vec3f %center, 1
  %green = fcmp oeq float %g, 1.0
  call void @io_check(i1 %green)
  %edge = call %struct.Vec3f @pbrt_normalmap_rgb(ptr %mm, float -1.0, float 0.5)
  %r = extractvalue %struct.Vec3f %edge, 0
  %b = extractvalue %struct.Vec3f %edge, 2
  %red = fcmp oeq float %r, 0.5
  %blue = fcmp oeq float %b, 0.5
  call void @io_check(i1 %red)
  call void @io_check(i1 %blue)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @io_end()
  ret void
}

@n_npot = private unnamed_addr constant [18 x i8] c"io/mipmap_lanczos\00"
@impulse = private constant [9 x float] [float 1.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0]
@impulse_image = private constant %struct.PbrtImage { i32 3, i32 3, i32 1, i32 2, i32 0, i32 1, ptr @impulse, i64 36 }
@impulse8 = private constant [3 x i8] c"\FF\00\00"
@impulse8_image = private constant %struct.PbrtImage { i32 3, i32 1, i32 1, i32 0, i32 0, i32 1, ptr @impulse8, i64 3 }

@npot_half = private constant [3 x i16] [i16 15360, i16 0, i16 0]
@npot_half_image = private constant %struct.PbrtImage { i32 1, i32 3, i32 1, i32 1, i32 0, i32 1, ptr @npot_half, i64 6 }
@npot_rgba = private constant [12 x i8] c"\FF\00\00\FF\00\00\00\00\00\00\00\00"
@npot_rgba_image = private constant %struct.PbrtImage { i32 1, i32 3, i32 4, i32 0, i32 1, i32 1, ptr @npot_rgba, i64 12 }

; The first red and alpha texels are both one. At y=1, their linear
; value is .392065; only red is sRGB-encoded. Half rounds once on store.
define internal void @check_resize_format(ptr %src, i32 %fmt) nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  %built = call i32 @pbrt_mipmap_init(ptr %mm, ptr %src, i32 2, i32 1, float 8.0)
  %ok = icmp ne i32 %built, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %sample, label %done
sample:
  %lp = getelementptr %struct.PbrtMIPMap, ptr %mm, i64 0, i32 4
  %base = load ptr, ptr %lp, align 8
  %img = load %struct.PbrtImage, ptr %base, align 8
  %storage = extractvalue %struct.PbrtImage %img, 3
  %match = icmp eq i32 %storage, %fmt
  call void @io_check(i1 %match)
  %r = call float @lml_img_get_channel(ptr %base, i32 0, i32 1, i32 0, i32 2)
  %red = call i1 @near_f(float %r, float f0x3EC8BCC0, float 0.00390625)
  call void @io_check(i1 %red)
  %rgba = icmp eq i32 %fmt, 0
  br i1 %rgba, label %alpha, label %free
alpha:
  %a = call float @lml_img_get_channel(ptr %base, i32 0, i32 1, i32 3, i32 2)
  %code = fmul float %a, 255.0
  %linear = call i1 @near_f(float %code, float 100.0, float f0x38D1B717)
  call void @io_check(i1 %linear)
  br label %free
free:
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  ret void
}

; Image::FloatResizeUp on a corner impulse, radius = tau = 2. At (2,2)
; two negative lobes multiply: clipping after the horizontal pass loses it.
define internal void @check_lanczos(i32 %wrap, float %center, float %tail) nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  %built = call i32 @pbrt_mipmap_init(ptr %mm, ptr @impulse_image, i32 %wrap, i32 1, float 8.0)
  %ok = icmp ne i32 %built, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %sample, label %done
sample:
  %a = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.375, float 0.375, float 0.0, float 0.0, float 0.0, float 0.0)
  %b = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.625, float 0.625, float 0.0, float 0.0, float 0.0, float 0.0)
  %c = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.375, float 0.625, float 0.0, float 0.0, float 0.0, float 0.0)
  %ca = call i1 @near_f(float %a, float %center, float f0x360637BD)
  %cb = call i1 @near_f(float %b, float %tail, float f0x360637BD)
  %cc = fcmp oeq float %c, 0.0
  call void @io_check(i1 %ca)
  call void @io_check(i1 %cb)
  call void @io_check(i1 %cc)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  ret void
}

declare float @pbrt_proc_tex_eval_float_diff(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, i32) nounwind
@n_height = private unnamed_addr constant [24 x i8] c"io/height_interpolation\00"
@height_bytes = private constant [4 x i8] [i8 21, i8 141, i8 202, i8 106]
@height_image = private constant %struct.PbrtImage { i32 2, i32 2, i32 1, i32 0, i32 1, i32 0, ptr @height_bytes, i64 4 }

@n_bump_rgb = private unnamed_addr constant [16 x i8] c"io/bump_rgb_lod\00"
@bump_bytes = private constant [48 x i8] [
  i8 -1, i8 0, i8 0, i8 -1, i8 0, i8 0, i8 0, i8 -1, i8 -1, i8 0, i8 -1, i8 -1,
  i8 -1, i8 0, i8 0, i8 -1, i8 0, i8 0, i8 0, i8 -1, i8 -1, i8 0, i8 -1, i8 -1,
  i8 0, i8 0, i8 0, i8 0, i8 0, i8 0, i8 -1, i8 -1, i8 -1, i8 -1, i8 -1, i8 -1,
  i8 0, i8 0, i8 0, i8 0, i8 0, i8 0, i8 -1, i8 -1, i8 -1, i8 -1, i8 -1, i8 -1
]
@bump_image = private constant %struct.PbrtImage { i32 4, i32 4, i32 3, i32 0, i32 1, i32 0, ptr @bump_bytes, i64 48 }

define internal void @t_bump_rgb_lod() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 16
  %tex = alloca %struct.PbrtTexture, align 16
  call void @io_begin(ptr @n_bump_rgb)
  %built = call i32 @pbrt_mipmap_init(ptr %mm, ptr @bump_image, i32 2, i32 1, float 8.0)
  %ok = icmp ne i32 %built, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %sample, label %done
sample:
  store %struct.PbrtTexture { i32 1, i32 0, %struct.Vec3f zeroinitializer, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null }, ptr %tex, align 16
  %mp = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 7
  store ptr %mm, ptr %mp, align 8
  ; The differential selects level one. The four RGB sums 1, 2, 0, 3
  ; have bilinear weights (9, 3, 3, 1)/16. Divide their sum by three.
  %diff = insertvalue %struct.TextureDiffs zeroinitializer, <4 x float> <float 0.3125, float 0.0, float 0.0, float 0.125>, 0
  %height = call float @pbrt_proc_tex_eval_float_diff(ptr %tex, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.375, float 0.625}, %struct.TextureDiffs %diff, i32 -1)
  %matches = fcmp oeq float %height, 0.375
  call void @io_check(i1 %matches)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @io_end()
  ret void
}

define internal void @t_height_interpolation() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 16
  %tex = alloca %struct.PbrtTexture, align 16
  call void @io_begin(ptr @n_height)
  %built = call i32 @pbrt_mipmap_init(ptr %mm, ptr @height_image, i32 2, i32 3, float 8.0)
  %ok = icmp ne i32 %built, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %sample, label %done
sample:
  store %struct.PbrtTexture { i32 1, i32 0, %struct.Vec3f zeroinitializer, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null }, ptr %tex, align 16
  %mp = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 7
  store ptr %mm, ptr %mp, align 8
  ; v4 BilerpChannel at (1/2, 29/64) after the lower-left UV flip.
  %height = call float @pbrt_proc_tex_eval_float_diff(ptr %tex, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.5, float 0.546875 }, %struct.TextureDiffs zeroinitializer, i32 -1)
  %delta = fsub float %height, f0x3E6C144C
  %error = call float @llvm.fabs.f32(float %delta)
  %correct = fcmp ole float %error, 0.0
  call void @io_check(i1 %correct)
  ; A roughness texture and a displaced vertex use the same scalar
  ; image. With a subpixel footprint both sample the same four texels.
  %filter = getelementptr %struct.PbrtMIPMap, ptr %mm, i64 0, i32 2
  store i32 1, ptr %filter, align 4
  %rough = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.5, float 0.453125, float 0.03125, float 0.0, float 0.0, float 0.03125)
  %same = fcmp oeq float %rough, %height
  call void @io_check(i1 %same)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @io_end()
  ret void
}

define internal void @t_mip_lanczos() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  call void @io_begin(ptr @n_npot)
  call void @check_resize_format(ptr @npot_half_image, i32 1)
  call void @check_resize_format(ptr @npot_rgba_image, i32 0)
  call void @check_lanczos(i32 0, float f0x3E1D6777, float f0x3BD704B0)
  call void @check_lanczos(i32 1, float f0x3DFFA699, float f0x3BD704B0)
  call void @check_lanczos(i32 2, float f0x3E1D6777, float f0x3C6AFAAD)
  ; Repeat reaches the impulse across the right edge. Store round(.099025*255).
  %built = call i32 @pbrt_mipmap_init(ptr %mm, ptr @impulse8_image, i32 2, i32 1, float 8.0)
  %ok = icmp ne i32 %built, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %sample, label %done
sample:
  %v = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.875, float 0.5, float 0.0, float 0.0, float 0.0, float 0.0)
  %code = fmul float %v, 255.0
  %c = call i1 @near_f(float %code, float 25.0, float f0x38D1B717)
  call void @io_check(i1 %c)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @io_end()
  ret void
}

; Compare every resized RGB(A) lane to an independent one-channel resize.
; Distinct fractional values catch lane swaps, the RGB stride, and changes
; in rounding across the negative filter lobes at the repeat boundary.
@n_resize_lanes = private unnamed_addr constant [23 x i8] c"io/mipmap_resize_lanes\00"
@lanes = private constant [12 x float] [float 0.25, float 0.5, float 1.25, float 0.125, float 7.0, float 2.5, float 0.75, float 0.0625, float 0.375, float 0.25, float 0.0, float 0.875]

define internal void @check_resize_lanes(i32 %nc) nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %channel = alloca %struct.PbrtImage, align 8
  %values = alloca [3 x float], align 4
  %packed = alloca %struct.PbrtMIPMap, align 8
  %single = alloca %struct.PbrtMIPMap, align 8
  %a = insertvalue %struct.PbrtImage { i32 3, i32 1, i32 0, i32 2, i32 0, i32 1, ptr @lanes, i64 48 }, i32 %nc, 2
  store %struct.PbrtImage %a, ptr %src, align 8
  %b = insertvalue %struct.PbrtImage { i32 3, i32 1, i32 1, i32 2, i32 0, i32 1, ptr null, i64 12 }, ptr %values, 6
  store %struct.PbrtImage %b, ptr %channel, align 8
  %r = call i32 @pbrt_mipmap_init(ptr %packed, ptr %src, i32 2, i32 1, float 8.0)
  %ok = icmp ne i32 %r, 0
  call void @io_check(i1 %ok)
  br i1 %ok, label %lane, label %done
lane:
  %c = phi i32 [ 0, %entry ], [ %next, %free ]
  br label %copy
copy:
  %i = phi i32 [ 0, %lane ], [ %in, %copy ]
  %v = call float @lml_img_get_channel(ptr %src, i32 %i, i32 0, i32 %c, i32 2)
  %p = getelementptr float, ptr %values, i32 %i
  store float %v, ptr %p, align 4
  %in = add i32 %i, 1
  %more = icmp ult i32 %in, 3
  br i1 %more, label %copy, label %resize
resize:
  %res = call i32 @pbrt_mipmap_init(ptr %single, ptr %channel, i32 2, i32 1, float 8.0)
  %valid = icmp ne i32 %res, 0
  call void @io_check(i1 %valid)
  br i1 %valid, label %base, label %finish
base:
  %pp = getelementptr %struct.PbrtMIPMap, ptr %packed, i64 0, i32 4
  %ps = getelementptr %struct.PbrtMIPMap, ptr %single, i64 0, i32 4
  %rgb = load ptr, ptr %pp, align 8
  %gray = load ptr, ptr %ps, align 8
  br label %compare
compare:
  %x = phi i32 [ 0, %base ], [ %xn, %compare ]
  %ref = call float @lml_img_get_channel(ptr %gray, i32 %x, i32 0, i32 0, i32 2)
  %got = call float @lml_img_get_channel(ptr %rgb, i32 %x, i32 0, i32 %c, i32 2)
  %rb = bitcast float %ref to i32
  %gb = bitcast float %got to i32
  %same = icmp eq i32 %rb, %gb
  call void @io_check(i1 %same)
  %xn = add i32 %x, 1
  %mx = icmp ult i32 %xn, 4
  br i1 %mx, label %compare, label %free
free:
  call void @pbrt_mipmap_free(ptr %single)
  %next = add i32 %c, 1
  %mc = icmp ult i32 %next, %nc
  br i1 %mc, label %lane, label %finish
finish:
  call void @pbrt_mipmap_free(ptr %packed)
  br label %done
done:
  ret void
}

@n_rect_mip = private unnamed_addr constant [20 x i8] c"io/mipmap_footprint\00"
@rect_pixels = private constant [8 x float] [float 1.0, float 1.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0]
@rect_image = private constant %struct.PbrtImage { i32 2, i32 4, i32 1, i32 2, i32 0, i32 1, ptr @rect_pixels, i64 32 }

define internal void @t_mip_footprint() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  call void @io_begin(ptr @n_rect_mip)
  %ok = call i32 @pbrt_mipmap_init(ptr %mm, ptr @rect_image, i32 1, i32 1, float 8.0)
  %built = icmp ne i32 %ok, 0
  call void @io_check(i1 %built)
  br i1 %built, label %check, label %done
check:
  ; Both axes use Levels()-1 + log2(2 * max(abs(dst))). A 1/4
  ; derivative selects level 1 even along the shorter dimension.
  %rgb = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.125, float 0.25, float 0.0, float 0.0, float 0.0)
  %r = extractvalue %struct.Vec3f %rgb, 0
  %rgb_ok = fcmp oeq float %r, 0.5
  call void @io_check(i1 %rgb_ok)
  %v = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.5, float 0.125, float 0.0, float 0.0, float -0.25, float 0.0)
  %float_ok = fcmp oeq float %v, 0.5
  call void @io_check(i1 %float_ok)
  ; Trilinear blends levels 0 and 1 when 0 < lod < 1 (ISS-49).
  ; dst = 0.1875 -> width = 0.375 -> lod = log2(3) - 1 = 0.5849625 -> Lerp(lod, 1.0, 0.5) = 0.70751875.
  %mode = getelementptr %struct.PbrtMIPMap, ptr %mm, i64 0, i32 2
  store i32 2, ptr %mode, align 4
  %base = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.5, float 0.125, float 0.0, float 0.1875, float 0.0, float 0.0)
  %base_err = fsub float %base, f0x3F351FF3
  %base_abs = call float @llvm.fabs.f32(float %base_err)
  %base_ok = fcmp olt float %base_abs, f0x38D1B717
  call void @io_check(i1 %base_ok)
  ; The shorter axis must also select the same upper pair. 3/8
  ; gives LOD 1 + log2(1.5), blending 0.5 and 0.25.
  %upper = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.5, float 0.125, float 0.0, float 0.0, float -0.375, float 0.0)
  %tall = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.125, float 0.0, float 0.375, float 0.0, float 0.0)
  %long = extractvalue %struct.Vec3f %tall, 0
  %upper_eq = fcmp oeq float %upper, %long
  call void @io_check(i1 %upper_eq)
  %upper_err = fsub float %upper, f0x3EB51FF3
  %upper_abs = call float @llvm.fabs.f32(float %upper_err)
  %upper_ok = fcmp olt float %upper_abs, f0x38D1B717
  call void @io_check(i1 %upper_ok)
  ; dst = 0.125 -> width = 0.25 -> lod = 0 -> level 0 (1.0).
  %at0 = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.5, float 0.125, float 0.0, float 0.125, float 0.0, float 0.0)
  %at0_ok = fcmp oeq float %at0, 1.0
  call void @io_check(i1 %at0_ok)
  ; Rectangular EWA uses normalized axes to choose LOD, then scales
  ; the ellipse by the dimensions of each selected level. v4 at 3/8.
  store i32 3, ptr %mode, align 4
  %ewa_value = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float 0.5, float 0.125, float 0.375, float 0.0, float 0.0, float 0.375)
  %ewa_rgb = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.125, float 0.0, float -0.375, float 0.375, float 0.0)
  %ewa_r = extractvalue %struct.Vec3f %ewa_rgb, 0
  %ewa_same = fcmp oeq float %ewa_value, %ewa_r
  call void @io_check(i1 %ewa_same)
  %ewa_delta = fsub float %ewa_value, f0x3F1C5C28
  %ewa_abs = call float @llvm.fabs.f32(float %ewa_delta)
  %ewa_ok = fcmp olt float %ewa_abs, f0x358637BD
  call void @io_check(i1 %ewa_ok)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @io_end()
  ret void
}

@n_u8_mip = private unnamed_addr constant [24 x i8] c"io/mipmap_u8_reductions\00", align 1

; The two left 2x2 blocks average half a code each. Rounding those
; before the final average gives code 1 instead of round(1/4) = 0.
@u8_codes = private constant [16 x i8] c"\01\01\00\00\00\00\00\00\01\01\00\00\00\00\00\00"
@u8_image = private constant %struct.PbrtImage { i32 4, i32 4, i32 1, i32 0, i32 0, i32 1, ptr @u8_codes, i64 16 }
; Average black and white in linear light, but never gamma-correct alpha.
@rgba_codes = private constant [8 x i8] c"\FF\FF\FF\FF\00\00\00\00"
@rgba_image = private constant %struct.PbrtImage { i32 2, i32 1, i32 4, i32 0, i32 1, i32 1, ptr @rgba_codes, i64 8 }

define internal void @t_u8_mipmap() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  call void @io_begin(ptr @n_u8_mip)
  %ok = call i32 @pbrt_mipmap_init(ptr %mm, ptr @u8_image, i32 2, i32 2, float 8.0)
  %built = icmp ne i32 %ok, 0
  call void @io_check(i1 %built)
  br i1 %built, label %linear, label %done
linear:
  %lp = getelementptr %struct.PbrtMIPMap, ptr %mm, i64 0, i32 4
  %levels = load ptr, ptr %lp, align 8
  %mid = getelementptr %struct.PbrtImage, ptr %levels, i64 1
  %m = call float @lml_img_get_channel(ptr %mid, i32 0, i32 0, i32 0, i32 1)
  %one = fdiv float 1.0, 255.0
  %rounds_up = fcmp oeq float %m, %one
  call void @io_check(i1 %rounds_up)
  %top = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.5, float 1.0, float 0.0, float 0.0, float 1.0)
  %r = extractvalue %struct.Vec3f %top, 0
  %rounds_down = fcmp oeq float %r, 0.0
  call void @io_check(i1 %rounds_down)
  call void @pbrt_mipmap_free(ptr %mm)
  %ok2 = call i32 @pbrt_mipmap_init(ptr %mm, ptr @rgba_image, i32 1, i32 2, float 8.0)
  %built2 = icmp ne i32 %ok2, 0
  call void @io_check(i1 %built2)
  br i1 %built2, label %srgb, label %done
srgb:
  %rgba = load ptr, ptr %lp, align 8
  %last = getelementptr %struct.PbrtImage, ptr %rgba, i64 1
  %rgb = call float @lml_img_get_channel(ptr %last, i32 0, i32 0, i32 0, i32 1)
  %a = call float @lml_img_get_channel(ptr %last, i32 0, i32 0, i32 3, i32 1)
  ; sRGB(0.5) rounds to 188, linear(0.5) to 128.
  %rgb_ok = call i1 @near_f(float %rgb, float f0x3F00BD2B, float f0x38D1B717)
  %expected_a = fdiv float 128.0, 255.0
  %a_ok = fcmp oeq float %a, %expected_a
  call void @io_check(i1 %rgb_ok)
  call void @io_check(i1 %a_ok)
  call void @pbrt_mipmap_free(ptr %mm)
  br label %done
done:
  call void @io_end()
  ret void
}

define internal void @t_mipmap() nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %mm = alloca %struct.PbrtMIPMap, align 8
  call void @io_begin(ptr @n_io5)

  ; 8x8 checkerboard (0.0 and 1.0) -> coarsest MIP level average == 0.5
  %ok0 = call i32 @lml_img_init(ptr %src, i32 8, i32 8, i32 3, i32 2, i32 0)
  br label %yloop
yloop:
  %y = phi i32 [ 0, %entry ], [ %y1, %ynext ]
  %ydone = icmp sge i32 %y, 8
  br i1 %ydone, label %build_mm, label %xloop
xloop:
  %x = phi i32 [ 0, %yloop ], [ %x1, %xloop ]
  %xy = add i32 %x, %y
  %odd = and i32 %xy, 1
  %is1 = icmp ne i32 %odd, 0
  %val = select i1 %is1, float 1.0, float 0.0
  call void @lml_img_set_channel(ptr %src, i32 %x, i32 %y, i32 0, float %val)
  call void @lml_img_set_channel(ptr %src, i32 %x, i32 %y, i32 1, float %val)
  call void @lml_img_set_channel(ptr %src, i32 %x, i32 %y, i32 2, float %val)
  %x1 = add i32 %x, 1
  %xmore = icmp slt i32 %x1, 8
  br i1 %xmore, label %xloop, label %ynext
ynext:
  %y1 = add i32 %y, 1
  br label %yloop

build_mm:
  %mok = call i32 @pbrt_mipmap_init(ptr %mm, ptr %src, i32 2, i32 2, float 8.0)
  %mb = icmp ne i32 %mok, 0
  call void @io_check(i1 %mb)
  ; Wide footprint -> top level (1x1) == 0.5
  %c_top = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.5, float 1.0, float 0.0, float 0.0, float 1.0)
  %tr = extractvalue %struct.Vec3f %c_top, 0
  %ok_top = call i1 @near_f(float %tr, float 0.5, float f0x38D1B717)
  call void @io_check(i1 %ok_top)

  call void @pbrt_mipmap_free(ptr %mm)
  call void @lml_img_free(ptr %src)
  call void @io_end()
  ret void
}

; ============================================================================
; 6. PLY Binary Write/Read & ASCII Quad Fan Triangulation
; ============================================================================
define internal void @t_ply() nounwind {
entry:
  %m_in = alloca %struct.PbrtTriMeshData, align 8
  %m_bin = alloca %struct.PbrtTriMeshData, align 8
  %m_asc = alloca %struct.PbrtTriMeshData, align 8
  %P = alloca [12 x float], align 4
  %UV = alloca [8 x float], align 4
  %idx = alloca [6 x i32], align 4
  call void @io_begin(ptr @n_io6)

  ; Populate 4 vertices + 2 triangles
  %p0 = getelementptr [12 x float], ptr %P, i64 0, i64 0
  %p3 = getelementptr [12 x float], ptr %P, i64 0, i64 3
  %p6 = getelementptr [12 x float], ptr %P, i64 0, i64 6
  %p7 = getelementptr [12 x float], ptr %P, i64 0, i64 7
  %p9 = getelementptr [12 x float], ptr %P, i64 0, i64 9
  %p10 = getelementptr [12 x float], ptr %P, i64 0, i64 10
  store [12 x float] zeroinitializer, ptr %P, align 4
  store float 2.0, ptr %p3, align 4
  store float 2.0, ptr %p6, align 4
  store float 3.0, ptr %p7, align 4
  store float 3.0, ptr %p10, align 4

  store [8 x float] zeroinitializer, ptr %UV, align 4
  %u6 = getelementptr [8 x float], ptr %UV, i64 0, i64 6
  store float 0.5, ptr %u6, align 4

  %i0 = getelementptr [6 x i32], ptr %idx, i64 0, i64 0
  %i1 = getelementptr [6 x i32], ptr %idx, i64 0, i64 1
  %i2 = getelementptr [6 x i32], ptr %idx, i64 0, i64 2
  %i3 = getelementptr [6 x i32], ptr %idx, i64 0, i64 3
  %i4 = getelementptr [6 x i32], ptr %idx, i64 0, i64 4
  %i5 = getelementptr [6 x i32], ptr %idx, i64 0, i64 5
  store i32 0, ptr %i0, align 4
  store i32 1, ptr %i1, align 4
  store i32 2, ptr %i2, align 4
  store i32 0, ptr %i3, align 4
  store i32 2, ptr %i4, align 4
  store i32 3, ptr %i5, align 4

  %mi0 = getelementptr %struct.PbrtTriMeshData, ptr %m_in, i64 0, i32 0
  %mi1 = getelementptr %struct.PbrtTriMeshData, ptr %m_in, i64 0, i32 1
  %mi2 = getelementptr %struct.PbrtTriMeshData, ptr %m_in, i64 0, i32 2
  %mi3 = getelementptr %struct.PbrtTriMeshData, ptr %m_in, i64 0, i32 3
  %mi4 = getelementptr %struct.PbrtTriMeshData, ptr %m_in, i64 0, i32 4
  %mi5 = getelementptr %struct.PbrtTriMeshData, ptr %m_in, i64 0, i32 5
  store i32 4, ptr %mi0, align 4
  store i32 2, ptr %mi1, align 4
  store ptr %p0, ptr %mi2, align 8
  store ptr null, ptr %mi3, align 8
  %u0 = getelementptr [8 x float], ptr %UV, i64 0, i64 0
  store ptr %u0, ptr %mi4, align 8
  store ptr %i0, ptr %mi5, align 8

  %wok = call i32 @pbrt_ply_write_binary(ptr @p_out_ply, ptr %m_in)
  %wb = icmp ne i32 %wok, 0
  call void @io_check(i1 %wb)

  %rok = call i32 @pbrt_ply_read(ptr @p_out_ply, ptr %m_bin)
  %rb = icmp ne i32 %rok, 0
  call void @io_check(i1 %rb)
  br i1 %rb, label %chk_bin, label %do_asc

chk_bin:
  %bv_p = getelementptr %struct.PbrtTriMeshData, ptr %m_bin, i64 0, i32 0
  %bt_p = getelementptr %struct.PbrtTriMeshData, ptr %m_bin, i64 0, i32 1
  %bp_p = getelementptr %struct.PbrtTriMeshData, ptr %m_bin, i64 0, i32 2
  %bu_p = getelementptr %struct.PbrtTriMeshData, ptr %m_bin, i64 0, i32 4
  %bv = load i32, ptr %bv_p, align 4
  %bt = load i32, ptr %bt_p, align 4
  %bp = load ptr, ptr %bp_p, align 8
  %bu = load ptr, ptr %bu_p, align 8
  %bv_ok = icmp eq i32 %bv, 4
  %bt_ok = icmp eq i32 %bt, 2
  call void @io_check(i1 %bv_ok)
  call void @io_check(i1 %bt_ok)
  %bp7 = getelementptr float, ptr %bp, i64 7
  %v7 = load float, ptr %bp7, align 4
  %v7_ok = call i1 @near_f(float %v7, float 3.0, float 0.0)
  call void @io_check(i1 %v7_ok)
  %bu6 = getelementptr float, ptr %bu, i64 6
  %uv6 = load float, ptr %bu6, align 4
  %uv6_ok = call i1 @near_f(float %uv6, float 0.5, float 0.0)
  call void @io_check(i1 %uv6_ok)
  call void @pbrt_trimesh_free(ptr %m_bin)
  br label %do_asc

do_asc:
  ; ASCII PLY with 1 quad -> fan triangulated into 2 triangles
  %wa = call i32 @pbrt_write_entire_file(ptr @p_asc_ply, ptr @s_asc_ply, i64 188)
  %ra = call i32 @pbrt_ply_read(ptr @p_asc_ply, ptr %m_asc)
  %rab = icmp ne i32 %ra, 0
  call void @io_check(i1 %rab)
  br i1 %rab, label %chk_asc, label %done

chk_asc:
  %av_p = getelementptr %struct.PbrtTriMeshData, ptr %m_asc, i64 0, i32 0
  %at_p = getelementptr %struct.PbrtTriMeshData, ptr %m_asc, i64 0, i32 1
  %ai_p = getelementptr %struct.PbrtTriMeshData, ptr %m_asc, i64 0, i32 5
  %av = load i32, ptr %av_p, align 4
  %at = load i32, ptr %at_p, align 4
  %ai = load ptr, ptr %ai_p, align 8
  %av_ok = icmp eq i32 %av, 4
  %at_ok = icmp eq i32 %at, 2
  call void @io_check(i1 %av_ok)
  call void @io_check(i1 %at_ok)
  %ai5p = getelementptr i32, ptr %ai, i64 5
  %ai5 = load i32, ptr %ai5p, align 4
  %ai5_ok = icmp eq i32 %ai5, 3
  call void @io_check(i1 %ai5_ok)
  call void @pbrt_trimesh_free(ptr %m_asc)
  br label %done

done:
  call void @io_end()
  ret void
}

; ============================================================================
; 7. MIPMap Non-Square WrapMode::Black, NaN Differentials, Filter Modes, File I/O
; ============================================================================
define internal void @t_io_mipmap_and_fs_regressions() nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %src2 = alloca %struct.PbrtImage, align 8
  %mm = alloca %struct.PbrtMIPMap, align 8
  %mm_pt = alloca %struct.PbrtMIPMap, align 8
  %mm_bl = alloca %struct.PbrtMIPMap, align 8
  %mm_ew = alloca %struct.PbrtMIPMap, align 8
  call void @io_begin(ptr @n_io7)

  ; A. Non-square 8x2 all-1.0 image under WrapMode::Black (0): top level must preserve 1.0 energy (D1-H11)
  %ok0 = call i32 @lml_img_init(ptr %src, i32 8, i32 2, i32 3, i32 2, i32 0)
  %b0 = icmp ne i32 %ok0, 0
  call void @io_check(i1 %b0)
  br i1 %b0, label %fill_ns, label %chk_fs

fill_ns:
  br label %ns_y
ns_y:
  %ny = phi i32 [ 0, %fill_ns ], [ %ny1, %ns_yn ]
  %ny_done = icmp sge i32 %ny, 2
  br i1 %ny_done, label %build_ns, label %ns_x
ns_x:
  %nx = phi i32 [ 0, %ns_y ], [ %nx1, %ns_x ]
  call void @lml_img_set_channel(ptr %src, i32 %nx, i32 %ny, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %src, i32 %nx, i32 %ny, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %src, i32 %nx, i32 %ny, i32 2, float 1.0)
  %nx1 = add i32 %nx, 1
  %nxm = icmp slt i32 %nx1, 8
  br i1 %nxm, label %ns_x, label %ns_yn
ns_yn:
  %ny1 = add i32 %ny, 1
  br label %ns_y

build_ns:
  %mok = call i32 @pbrt_mipmap_init(ptr %mm, ptr %src, i32 0, i32 2, float 8.0) ; WrapMode::Black, Trilinear
  %mb = icmp ne i32 %mok, 0
  call void @io_check(i1 %mb)
  br i1 %mb, label %test_ns, label %free_src

test_ns:
  %c_top = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.5, float 1.0, float 0.0, float 0.0, float 1.0)
  %r_top = extractvalue %struct.Vec3f %c_top, 0
  %g_top = extractvalue %struct.Vec3f %c_top, 1
  %b_top = extractvalue %struct.Vec3f %c_top, 2
  %kr = call i1 @near_f(float %r_top, float 1.0, float f0x38D1B717)
  %kg = call i1 @near_f(float %g_top, float 1.0, float f0x38D1B717)
  %kb = call i1 @near_f(float %b_top, float 1.0, float f0x38D1B717)
  call void @io_check(i1 %kr)
  call void @io_check(i1 %kg)
  call void @io_check(i1 %kb)

  ; B. NaN ray differentials & NaN UV in pbrt_mipmap_lookup_rgb must not SIGSEGV (D1-H10)
  %qnan = bitcast i32 2143289344 to float ; 0x7FC00000
  %c_nan = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float 0.5, float 0.5, float %qnan, float %qnan, float %qnan, float %qnan)
  %rn = extractvalue %struct.Vec3f %c_nan, 0
  %rn_ok = fcmp oeq float %rn, %rn
  call void @io_check(i1 %rn_ok)
  %c_nan2 = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float %qnan, float %qnan, float 0.125, float 0.0, float 0.0, float 0.125)
  %rn2 = extractvalue %struct.Vec3f %c_nan2, 0
  %rn2_ok = fcmp oeq float %rn2, %rn2
  call void @io_check(i1 %rn2_ok)
  call void @pbrt_mipmap_free(ptr %mm)

  ; C. Filter mode dispatch (0=Point, 1=Bilinear, 3=EWA) (D1-M6)
  %ok2 = call i32 @lml_img_init(ptr %src2, i32 2, i32 2, i32 3, i32 2, i32 0)
  %b2 = icmp ne i32 %ok2, 0
  call void @io_check(i1 %b2)
  br i1 %b2, label %test_modes, label %free_src

test_modes:
  ; Left column (x=0) = 0.0, Right column (x=1) = 1.0
  call void @lml_img_set_channel(ptr %src2, i32 0, i32 0, i32 0, float 0.0)
  call void @lml_img_set_channel(ptr %src2, i32 0, i32 1, i32 0, float 0.0)
  call void @lml_img_set_channel(ptr %src2, i32 1, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %src2, i32 1, i32 1, i32 0, float 1.0)

  %mpt_ok = call i32 @pbrt_mipmap_init(ptr %mm_pt, ptr %src2, i32 2, i32 0, float 8.0) ; Repeat, Point
  %mbl_ok = call i32 @pbrt_mipmap_init(ptr %mm_bl, ptr %src2, i32 2, i32 1, float 8.0) ; Repeat, Bilinear
  %mew_ok = call i32 @pbrt_mipmap_init(ptr %mm_ew, ptr %src, i32 1, i32 3, float 8.0)  ; Clamp, EWA on const 1.0
  %m_ok_all0 = and i32 %mpt_ok, %mbl_ok
  %m_ok_all = and i32 %m_ok_all0, %mew_ok
  %m_ok_b = icmp ne i32 %m_ok_all, 0
  call void @io_check(i1 %m_ok_b)
  br i1 %m_ok_b, label %run_modes, label %free_src2

run_modes:
  ; Point at s=0.125 with zero differentials stays 0.0 (level 0, not 0.5!)
  %c_pt0 = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm_pt, float 0.125, float 0.125, float 0.0, float 0.0, float 0.0, float 0.0)
  %r_pt0 = extractvalue %struct.Vec3f %c_pt0, 0
  %k_pt0 = call i1 @near_f(float %r_pt0, float 0.0, float f0x38D1B717)
  call void @io_check(i1 %k_pt0)
  ; Point at s=0.125 with wide differentials selects coarse MIP level -> 0.5 (matches pbrt-v4)
  %c_pt = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm_pt, float 0.125, float 0.125, float 1.0, float 0.0, float 0.0, float 1.0)
  %r_pt = extractvalue %struct.Vec3f %c_pt, 0
  %k_pt = call i1 @near_f(float %r_pt, float 0.5, float f0x38D1B717)
  call void @io_check(i1 %k_pt)
  ; Bilinear at s=0.5 with zero differentials gives 0.5
  %c_bl = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm_bl, float 0.5, float 0.5, float 0.0, float 0.0, float 0.0, float 0.0)
  %r_bl = extractvalue %struct.Vec3f %c_bl, 0
  %k_bl = call i1 @near_f(float %r_bl, float 0.5, float f0x38D1B717)
  call void @io_check(i1 %k_bl)
  ; EWA on all-1.0 image with anisotropic differentials preserves 1.0
  %c_ew = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm_ew, float 0.5, float 0.5, float 0.03125, float 0.0, float 0.0, float 0.5)
  %r_ew = extractvalue %struct.Vec3f %c_ew, 0
  %k_ew = call i1 @near_f(float %r_ew, float 1.0, float f0x38D1B717)
  call void @io_check(i1 %k_ew)

  call void @pbrt_mipmap_free(ptr %mm_pt)
  call void @pbrt_mipmap_free(ptr %mm_bl)
  call void @pbrt_mipmap_free(ptr %mm_ew)
  br label %free_src2

free_src2:
  call void @lml_img_free(ptr %src2)
  br label %free_src

free_src:
  call void @lml_img_free(ptr %src)
  br label %chk_fs

chk_fs:
  ; D. pbrt_write_entire_file negative len & NULL data guards (D1-M7)
  %wn = call i32 @pbrt_write_entire_file(ptr @p_tmp_neg, ptr @s_wiki, i64 -22)
  %wn_ok = icmp eq i32 %wn, 0
  call void @io_check(i1 %wn_ok)
  %wnull = call i32 @pbrt_write_entire_file(ptr @p_tmp_neg, ptr null, i64 4)
  %wnull_ok = icmp eq i32 %wnull, 0
  call void @io_check(i1 %wnull_ok)
  call void @io_end()
  ret void
}

; ============================================================================
; 8. EXR 2-Channel Encode Roundtrip & Unsupported Codec / Short-Raw Hardening
; ============================================================================
define internal void @t_io_exr_2ch_and_codec_regressions() nounwind {
entry:
  %src = alloca %struct.PbrtImage, align 8
  %dec = alloca %struct.PbrtImage, align 8
  %ebuf = alloca ptr, align 8
  %elen = alloca i64, align 8
  call void @io_begin(ptr @n_io8)

  ; A. 2-channel Float EXR encode -> decode roundtrip (D1-H5)
  %ok0 = call i32 @lml_img_init(ptr %src, i32 4, i32 3, i32 2, i32 2, i32 0)
  %b0 = icmp ne i32 %ok0, 0
  call void @io_check(i1 %b0)
  br i1 %b0, label %run_2ch, label %chk_bad

run_2ch:
  call void @lml_img_set_channel(ptr %src, i32 1, i32 2, i32 0, float 1.25)
  call void @lml_img_set_channel(ptr %src, i32 1, i32 2, i32 1, float 2.5)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 0, i32 0, float 0.5)
  call void @lml_img_set_channel(ptr %src, i32 3, i32 0, i32 1, float 3.75)

  store ptr null, ptr %ebuf, align 8
  store i64 0, ptr %elen, align 8
  %eok = call i32 @pbrt_exr_encode(ptr %src, ptr %ebuf, ptr %elen)
  %eb = icmp ne i32 %eok, 0
  call void @io_check(i1 %eb)
  br i1 %eb, label %dec_2ch, label %free_src

dec_2ch:
  %bp = load ptr, ptr %ebuf, align 8
  %bl = load i64, ptr %elen, align 8
  %dok = call i32 @pbrt_exr_decode(ptr %bp, i64 %bl, ptr %dec)
  call void @lml_free(ptr %bp)
  %db = icmp ne i32 %dok, 0
  call void @io_check(i1 %db)
  br i1 %db, label %chk_2ch, label %free_src

chk_2ch:
  %pw = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 0
  %ph = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 1
  %pc = getelementptr %struct.PbrtImage, ptr %dec, i64 0, i32 2
  %dw = load i32, ptr %pw, align 4
  %dh = load i32, ptr %ph, align 4
  %dc = load i32, ptr %pc, align 4
  %kw = icmp eq i32 %dw, 4
  %kh = icmp eq i32 %dh, 3
  %kc = icmp eq i32 %dc, 2
  call void @io_check(i1 %kw)
  call void @io_check(i1 %kh)
  call void @io_check(i1 %kc)
  %v0 = call float @lml_img_get_channel(ptr %dec, i32 1, i32 2, i32 0, i32 1)
  %v1 = call float @lml_img_get_channel(ptr %dec, i32 1, i32 2, i32 1, i32 1)
  %v2 = call float @lml_img_get_channel(ptr %dec, i32 3, i32 0, i32 0, i32 1)
  %v3 = call float @lml_img_get_channel(ptr %dec, i32 3, i32 0, i32 1, i32 1)
  %k0 = fcmp oeq float %v0, 1.25
  %k1 = fcmp oeq float %v1, 2.5
  %k2 = fcmp oeq float %v2, 0.5
  %k3 = fcmp oeq float %v3, 3.75
  call void @io_check(i1 %k0)
  call void @io_check(i1 %k1)
  call void @io_check(i1 %k2)
  call void @io_check(i1 %k3)
  call void @lml_img_free(ptr %dec)
  br label %free_src

free_src:
  call void @lml_img_free(ptr %src)
  br label %chk_bad

chk_bad:
  ; B. Unsupported comp=6 (B44) with psize==uncomp_sz rejected (D1-H6)
  %r_c6 = call i32 @pbrt_exr_decode(ptr @c_exr_comp6, i64 132, ptr %dec)
  %k_c6 = icmp eq i32 %r_c6, 0
  call void @io_check(i1 %k_c6)
  ; C. comp=0 (NONE) with short psize != uncomp_sz rejected (D1-L4)
  %r_ns = call i32 @pbrt_exr_decode(ptr @c_exr_none_short, i64 131, ptr %dec)
  %k_ns = icmp eq i32 %r_ns, 0
  call void @io_check(i1 %k_ns)
  ; D. NULL guards (D1-L2)
  %r_en = call i32 @pbrt_exr_encode(ptr null, ptr %ebuf, ptr %elen)
  %k_en = icmp eq i32 %r_en, 0
  call void @io_check(i1 %k_en)
  %r_dn = call i32 @pbrt_exr_decode(ptr null, i64 16, ptr %dec)
  %k_dn = icmp eq i32 %r_dn, 0
  call void @io_check(i1 %k_dn)
  call void @io_end()
  ret void
}

; ============================================================================
; 9. PLY Hardening (Trunc/OOB/Non-NUL .ply.gz/70-gon) & display parse_hostport
; ============================================================================
define internal void @t_io_ply_and_display_regressions() nounwind {
entry:
  %m = alloca %struct.PbrtTriMeshData, align 8
  %ip = alloca i32, align 4
  %port = alloca i32, align 4
  call void @io_begin(ptr @n_io9)

  ; A. Truncated binary PLY rejected cleanly (D1-C2)
  %w1 = call i32 @pbrt_write_entire_file(ptr @p_tmp_ply1, ptr @c_ply_bin_trunc, i64 179)
  %r1 = call i32 @pbrt_ply_read(ptr @p_tmp_ply1, ptr %m)
  %k1 = icmp eq i32 %r1, 0
  call void @io_check(i1 %k1)

  ; B. Binary PLY with OOB vertex index rejected cleanly (D1-C4)
  %w2 = call i32 @pbrt_write_entire_file(ptr @p_tmp_ply2, ptr @c_ply_bin_oob, i64 218)
  %r2 = call i32 @pbrt_ply_read(ptr @p_tmp_ply2, ptr %m)
  %k2 = icmp eq i32 %r2, 0
  call void @io_check(i1 %k2)

  ; C. Valid non-NUL .ply.gz succeeds (D1-C3)
  %w3 = call i32 @pbrt_write_entire_file(ptr @p_tmp_ply3, ptr @c_ply_gz_ok, i64 129)
  %r3 = call i32 @pbrt_ply_read(ptr @p_tmp_ply3, ptr %m)
  %k3 = icmp ne i32 %r3, 0
  call void @io_check(i1 %k3)
  br i1 %k3, label %chk_gz_ok, label %do_gz_bad
chk_gz_ok:
  %v3p = getelementptr %struct.PbrtTriMeshData, ptr %m, i64 0, i32 0
  %t3p = getelementptr %struct.PbrtTriMeshData, ptr %m, i64 0, i32 1
  %v3 = load i32, ptr %v3p, align 4
  %t3 = load i32, ptr %t3p, align 4
  %kv3 = icmp eq i32 %v3, 3
  %kt3 = icmp eq i32 %t3, 1
  call void @io_check(i1 %kv3)
  call void @io_check(i1 %kt3)
  call void @pbrt_trimesh_free(ptr %m)
  br label %do_gz_bad

do_gz_bad:
  ; D. Malformed non-NUL .ply.gz rejected cleanly (D1-C3)
  %w4 = call i32 @pbrt_write_entire_file(ptr @p_tmp_ply4, ptr @c_ply_gz_bad, i64 129)
  %r4 = call i32 @pbrt_ply_read(ptr @p_tmp_ply4, ptr %m)
  %k4 = icmp eq i32 %r4, 0
  call void @io_check(i1 %k4)

  ; E. Reject an all-collinear ring, but skip the unknown preceding element
  ; and triangulate the nondegenerate convex 70-gon into 68 triangles (D1-M1).
  %wl = call i32 @pbrt_write_entire_file(ptr @p_tmp_ply5, ptr @c_ply_line, i64 922)
  %rl = call i32 @pbrt_ply_read(ptr @p_tmp_ply5, ptr %m)
  %kl = icmp eq i32 %rl, 0
  call void @io_check(i1 %kl)
  %w5 = call i32 @pbrt_write_entire_file(ptr @p_tmp_ply5, ptr @c_ply_ngon, i64 1086)
  %r5 = call i32 @pbrt_ply_read(ptr @p_tmp_ply5, ptr %m)
  %k5 = icmp ne i32 %r5, 0
  call void @io_check(i1 %k5)
  br i1 %k5, label %chk_ngon, label %do_disp
chk_ngon:
  %v5p = getelementptr %struct.PbrtTriMeshData, ptr %m, i64 0, i32 0
  %t5p = getelementptr %struct.PbrtTriMeshData, ptr %m, i64 0, i32 1
  %i5p = getelementptr %struct.PbrtTriMeshData, ptr %m, i64 0, i32 5
  %v5 = load i32, ptr %v5p, align 4
  %t5 = load i32, ptr %t5p, align 4
  %i5 = load ptr, ptr %i5p, align 8
  %kv5 = icmp eq i32 %v5, 70
  %kt5 = icmp eq i32 %t5, 68
  call void @io_check(i1 %kv5)
  call void @io_check(i1 %kt5)
  ; Last triangle (index 67*3 + 2 = 203) must reference vertex 69
  %last_p = getelementptr i32, ptr %i5, i64 203
  %last_v = load i32, ptr %last_p, align 4
  %klv = icmp eq i32 %last_v, 69
  call void @io_check(i1 %klv)
  call void @pbrt_trimesh_free(ptr %m)
  br label %do_disp

do_disp:
  ; F. display.ll parse_hostport valid, invalid (no port clobber), NULL guards (D1-L5, D1-L2)
  store i32 0, ptr %ip, align 4
  store i32 0, ptr %port, align 4
  %dp1 = call i32 @pbrt_display_parse_hostport(ptr @s_hp_local, ptr %ip, ptr %port)
  %dip1 = load i32, ptr %ip, align 4
  %dpt1 = load i32, ptr %port, align 4
  %kd1 = icmp eq i32 %dp1, 1
  %kdi1 = icmp eq i32 %dip1, 16777343 ; 127.0.0.1 network byte order 0x0100007F
  %kdp1 = icmp eq i32 %dpt1, 14158
  call void @io_check(i1 %kd1)
  call void @io_check(i1 %kdi1)
  call void @io_check(i1 %kdp1)

  %dp2 = call i32 @pbrt_display_parse_hostport(ptr @s_hp_ip, ptr %ip, ptr %port)
  %dip2 = load i32, ptr %ip, align 4
  %dpt2 = load i32, ptr %port, align 4
  %kd2 = icmp eq i32 %dp2, 1
  %kdi2 = icmp eq i32 %dip2, 16777343
  %kdp2 = icmp eq i32 %dpt2, 8080
  call void @io_check(i1 %kd2)
  call void @io_check(i1 %kdi2)
  call void @io_check(i1 %kdp2)

  ; Invalid IPv4 octet 999 must fail AND NOT clobber *out_port (sentinel 4242)
  store i32 4242, ptr %port, align 4
  %dp3 = call i32 @pbrt_display_parse_hostport(ptr @s_hp_bad_ip, ptr %ip, ptr %port)
  %dpt3 = load i32, ptr %port, align 4
  %kd3 = icmp eq i32 %dp3, 0
  %kdp3 = icmp eq i32 %dpt3, 4242
  call void @io_check(i1 %kd3)
  call void @io_check(i1 %kdp3)

  ; Port 0 invalid AND sentinel preserved; NULL args rejected
  %dp4 = call i32 @pbrt_display_parse_hostport(ptr @s_hp_bad_port, ptr %ip, ptr %port)
  %dpt4 = load i32, ptr %port, align 4
  %kd4 = icmp eq i32 %dp4, 0
  %kdp4 = icmp eq i32 %dpt4, 4242
  %dp5 = call i32 @pbrt_display_parse_hostport(ptr null, ptr %ip, ptr %port)
  %kd5 = icmp eq i32 %dp5, 0
  call void @io_check(i1 %kd4)
  call void @io_check(i1 %kdp4)
  call void @io_check(i1 %kd5)

  call void @io_end()
  ret void
}

@p_piz16 = private unnamed_addr constant [38 x i8] c"../cs/tests/Pbrt.Tests/Data/piz16.exr\00"
@n_piz16 = private unnamed_addr constant [9 x i8] c"io/piz16\00"

; More than 2^14 distinct half words force the 16-bit PIZ inverse
; wavelet. Verify every word, including the wrap at pixel 18000.
define internal void @t_piz16() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  call void @io_begin(ptr @n_piz16)
  %status = call i32 @pbrt_image_read(ptr @p_piz16, ptr %img)
  %loaded = icmp ne i32 %status, 0
  call void @io_check(i1 %loaded)
  br i1 %loaded, label %header, label %done
header:
  %data = load %struct.PbrtImage, ptr %img, align 8
  %w = extractvalue %struct.PbrtImage %data, 0
  %h = extractvalue %struct.PbrtImage %data, 1
  %n = extractvalue %struct.PbrtImage %data, 2
  %fmt = extractvalue %struct.PbrtImage %data, 3
  %pixels = extractvalue %struct.PbrtImage %data, 6
  %bytes = extractvalue %struct.PbrtImage %data, 7
  %width = icmp eq i32 %w, 1024
  %height = icmp eq i32 %h, 32
  %gray = icmp eq i32 %n, 1
  %half = icmp eq i32 %fmt, 1
  %present = icmp ne ptr %pixels, null
  %size = icmp eq i64 %bytes, 65536
  %shape = and i1 %width, %height
  %layout = and i1 %gray, %half
  %buffer = and i1 %present, %size
  %format = and i1 %shape, %layout
  %valid = and i1 %format, %buffer
  call void @io_check(i1 %valid)
  br i1 %valid, label %loop, label %release
loop:
  %i = phi i64 [ 0, %header ], [ %next, %loop ]
  %ptr = getelementptr i16, ptr %pixels, i64 %i
  %actual = load i16, ptr %ptr, align 2
  %remainder = urem i64 %i, 18000
  %expected = trunc i64 %remainder to i16
  %equal = icmp eq i16 %actual, %expected
  call void @io_check(i1 %equal)
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, 32768
  br i1 %more, label %loop, label %release
release:
  call void @lml_img_free(ptr %img)
  br label %done
done:
  call void @io_end()
  ret void
}

@p_dwaa_idct = private unnamed_addr constant [42 x i8] c"../cs/tests/Pbrt.Tests/Data/dwaa-idct.exr\00"
@n_dwaa_idct = private unnamed_addr constant [17 x i8] c"io/dwaa_rounding\00"

declare float @pbrt_image_bilerp(ptr, float, float, i32, i32)
declare float @pbrt_image_bilerp_channel(ptr, float, float, i32, i32)

; The two inverse DCT passes can round differently before conversion to
; linear Y. Check the affected texel and its midpoint with the next texel.
define internal void @t_dwaa_rounding() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  call void @io_begin(ptr @n_dwaa_idct)
  %status = call i32 @pbrt_image_read(ptr @p_dwaa_idct, ptr %img)
  %loaded = icmp ne i32 %status, 0
  call void @io_check(i1 %loaded)
  br i1 %loaded, label %read, label %done
read:
  %w = load i32, ptr %img, align 4
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %h = load i32, ptr %hp, align 4
  %n = load i32, ptr %cp, align 4
  %width = icmp eq i32 %w, 8
  %height = icmp eq i32 %h, 8
  %gray = icmp eq i32 %n, 1
  call void @io_check(i1 %width)
  call void @io_check(i1 %height)
  call void @io_check(i1 %gray)
  %y = call float @lml_img_get_channel(ptr %img, i32 5, i32 6, i32 0, i32 3)
  %center = call float @pbrt_image_bilerp(ptr %img, float 0.6875, float 0.8125, i32 0, i32 3)
  %mid = call float @pbrt_image_bilerp_channel(ptr %img, float 0.75, float 0.8125, i32 0, i32 3)
  %exact = fcmp oeq float %y, 0.845703125
  %same = fcmp oeq float %center, %y
  %blend = fcmp oeq float %mid, 0.8896484375
  call void @io_check(i1 %exact)
  call void @io_check(i1 %same)
  call void @io_check(i1 %blend)
  call void @lml_img_free(ptr %img)
  br label %done
done:
  call void @io_end()
  ret void
}

define dso_local void @test_io_all() nounwind {
entry:
  call void @t_zlib()
  call void @t_png()
  call void @t_exr()
  call void @t_pfm_qoi_hdr()
  call void @t_piz16()
  call void @t_dwaa_rounding()
  call void @t_mipmap()
  call void @t_u8_base()
  call void @t_normal_grid()
  call void @t_height_interpolation()
  call void @t_bump_rgb_lod()
  call void @t_mip_lanczos()
  call void @io_begin(ptr @n_resize_lanes)
  call void @check_resize_lanes(i32 3)
  call void @check_resize_lanes(i32 4)
  call void @io_end()
  call void @t_mip_footprint()
  call void @t_u8_mipmap()
  call void @t_ply()
  call void @t_io_mipmap_and_fs_regressions()
  call void @t_io_exr_2ch_and_codec_regressions()
  call void @t_io_ply_and_display_regressions()
  ret void
}
