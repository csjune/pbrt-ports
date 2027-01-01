; tests/test_io_ext.ll -- Phase 6 Extended I/O unit & real-asset parity tests:
;   - Ptex (real test.ptx + synthetic DiffZipped/Tiled/EditData/Triangle/Half/Borders + errors)
;   - NanoVDB (uncompressed & ZIP multi-segment grids, ReadAccessor, trilinear, bounds, errors)
;   - OpenEXR PIZ (Huffman short+long codes+RLE, 2D wavelet w14+w16, LUT), PXR24 (UINT/HALF/FLOAT),
;     DwaToLinear 65536-entry bit-exact LUT, and real DWAA/DWAB/Tiled/Multipart EXR files.

%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtPtex = type { ptr, i64, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, ptr, ptr, ptr, ptr, ptr, ptr, ptr }
%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32 }
%struct.PbrtNanoVDBAccessor = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, i64, i64, i64 }
%struct.PbrtExrChannelDesc = type { ptr, i32, i32 }
%struct.PbrtThread = type { ptr, i64, i32, i32 }

declare void @lml_test_record(ptr, i32)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i8.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)
declare i32 @lml_thread_spawn(ptr, ptr, ptr, i64)
declare void @lml_thread_join(ptr)
declare void @lml_thread_yield()

declare i32 @lml_crc32(ptr, i64, i32)
declare i32 @lml_zlib_compress(ptr, i64, ptr, i64, ptr)
declare ptr @pbrt_read_entire_file(ptr, ptr)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)

; Ptex API (lib/io/ptex.ll)
declare i32 @pbrt_ptex_open(ptr, ptr)
declare i32 @pbrt_ptex_open_mem(ptr, i64, ptr)
declare void @pbrt_ptex_free(ptr)
declare i32 @pbrt_ptex_num_faces(ptr)
declare i32 @pbrt_ptex_num_channels(ptr)
declare i32 @pbrt_ptex_mesh_type(ptr)
declare i32 @pbrt_ptex_data_type(ptr)
declare i32 @pbrt_ptex_face_resolution(ptr, i32, ptr, ptr)
declare i32 @pbrt_ptex_get_face_constant(ptr, i32, i32, i32, ptr)
declare i32 @pbrt_ptex_get_pixel(ptr, i32, i32, i32, i32, i32, ptr)
declare i32 @pbrt_ptex_eval_point(ptr, i32, float, float, i32, i32, ptr)
declare i32 @pbrt_ptex_eval_bilinear(ptr, i32, float, float, i32, i32, ptr)
declare i32 @pbrt_ptex_eval_filtered(ptr, i32, float, float, float, float, float, float, i32, i32, ptr)
declare %struct.Vec3f @pbrt_ptex_eval_rgb(ptr, i32, float, float, float, float, float, float)

; NanoVDB API (lib/io/nanovdb.ll)
declare i64 @pbrt_nanovdb_string_hash(ptr)
declare i32 @pbrt_nanovdb_read_file(ptr, ptr, ptr)
declare i32 @pbrt_nanovdb_read_mem(ptr, i64, ptr, ptr)
declare void @pbrt_nanovdb_free(ptr)
declare i32 @pbrt_nanovdb_grid_type(ptr)
declare i32 @pbrt_nanovdb_grid_class(ptr)
declare i64 @pbrt_nanovdb_active_voxel_count(ptr)
declare void @pbrt_nanovdb_world_bounds_f64(ptr, ptr, ptr)
declare %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr)
declare void @pbrt_nanovdb_index_bounds(ptr, ptr, ptr)
declare void @pbrt_nanovdb_extrema(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr, %struct.Vec3f)
declare float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr, ptr, ptr, i64, <4 x float>)
declare void @pbrt_nanovdb_accessor_init(ptr, ptr)
declare float @pbrt_nanovdb_accessor_get(ptr, i32, i32, i32)
declare float @pbrt_nanovdb_get_value(ptr, i32, i32, i32)
declare float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr, %struct.Vec3f)
declare float @pbrt_nanovdb_max_nonnegative_in_index_box(ptr, ptr, i32, i32, i32, i32, i32, i32)
declare float @pbrt_nanovdb_sample_trilinear_index(ptr, %struct.Vec3f)
declare float @pbrt_nanovdb_sample_trilinear_world(ptr, %struct.Vec3f)

; OpenEXR Extended API (lib/io/exr_dwa.ll)
declare i32 @pbrt_exr_lines_per_block(i32)
declare i32 @pbrt_exr_huffman_decompress_u16(ptr, i64, ptr, i64)
declare void @pbrt_exr_wav2d_decode_inplace(ptr, i64, i32, i32, i32, i32, i16)
declare i32 @pbrt_exr_piz_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @pbrt_exr_pxr24_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i16 @pbrt_exr_dwa_to_linear(i16)
declare i32 @pbrt_exr_dwa_decompress(ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @pbrt_exr_decompress_block(i32, ptr, i64, ptr, i64, ptr, i32, i32, i32)
declare i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr, i64, ptr, ptr, ptr, ptr, ptr)
declare i32 @pbrt_exr_decode(ptr, i64, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)

@g_ie_name = internal global ptr null, align 8
@g_ie_ok = internal global i32 1, align 4
@g_mt_ptex = internal global %struct.PbrtPtex zeroinitializer, align 8
@g_mt_go = internal global i32 0, align 4
@g_mt_errs = internal global i32 0, align 4

@n_ie1 = private unnamed_addr constant [26 x i8] c"io_ext/ptex_real_test_ptx\00", align 1
@n_ie2 = private unnamed_addr constant [32 x i8] c"io_ext/ptex_synth_tiled_tri_err\00", align 1
@n_ie3 = private unnamed_addr constant [32 x i8] c"io_ext/nanovdb_uncomp_zip_triln\00", align 1
@n_ie4 = private unnamed_addr constant [29 x i8] c"io_ext/exr_dwa_to_linear_lut\00", align 1
@n_ie5 = private unnamed_addr constant [29 x i8] c"io_ext/exr_huf_piz_w16_pxr24\00", align 1
@n_ie6 = private unnamed_addr constant [26 x i8] c"io_ext/exr_real_dwaa_rgba\00", align 1
@n_ie7 = private unnamed_addr constant [23 x i8] c"io_ext/exr_real_dwab_y\00", align 1
@n_ie8 = private unnamed_addr constant [32 x i8] c"io_ext/exr_real_tiled_multipart\00", align 1
@n_ie9 = private unnamed_addr constant [33 x i8] c"io_ext/exr_official_piz_dwa_fuzz\00", align 1
@n_ie10 = private unnamed_addr constant [35 x i8] c"io_ext/security_overflow_hardening\00", align 1
@n_ie11 = private unnamed_addr constant [34 x i8] c"io_ext/ptex_corner_valence_parity\00", align 1
@n_ie12 = private unnamed_addr constant [29 x i8] c"io_ext/multithread_lazy_init\00", align 1
@n_ie13 = private unnamed_addr constant [39 x i8] c"io_ext/d1_exr_nanovdb_ptex_regressions\00", align 1

@p_test_ptx = private unnamed_addr constant [20 x i8] c"tests/data/test.ptx\00", align 1
@p_missing_ptx = private unnamed_addr constant [29 x i8] c"build/test_tmp/no_such_1.ptx\00", align 1
@p_missing_nvdb = private unnamed_addr constant [30 x i8] c"build/test_tmp/no_such_1.nvdb\00", align 1
@p_dwaa_rgba = private unnamed_addr constant [42 x i8] c"../cs/tests/Pbrt.Tests/Data/dwaa-rgba.exr\00", align 1
@p_dwab_y = private unnamed_addr constant [39 x i8] c"../cs/tests/Pbrt.Tests/Data/dwab-y.exr\00", align 1
@p_dwaa_tiled = private unnamed_addr constant [50 x i8] c"../cs/tests/Pbrt.Tests/Data/dwaa-tiled-layers.exr\00", align 1
@p_multipart = private unnamed_addr constant [42 x i8] c"../cs/tests/Pbrt.Tests/Data/multipart.exr\00", align 1
@p_off_piz = private unnamed_addr constant [24 x i8] c"tests/data/comp_piz.exr\00", align 1
@p_off_da1 = private unnamed_addr constant [28 x i8] c"tests/data/comp_dwaa_v1.exr\00", align 1
@p_off_da2 = private unnamed_addr constant [28 x i8] c"tests/data/comp_dwaa_v2.exr\00", align 1
@p_bad_piz1 = private unnamed_addr constant [35 x i8] c"tests/data/comp_bad_bounds_piz.exr\00", align 1
@p_bad_piz2 = private unnamed_addr constant [34 x i8] c"tests/data/comp_early_eof_piz.exr\00", align 1
@p_bad_pxr = private unnamed_addr constant [41 x i8] c"tests/data/comp_bad_pos_bounds_pxr24.exr\00", align 1
@p_bad_inv = private unnamed_addr constant [23 x i8] c"tests/data/invalid.exr\00", align 1

@s_density = private unnamed_addr constant [8 x i8] c"density\00", align 1
@s_temp = private unnamed_addr constant [12 x i8] c"temperature\00", align 1
@s_extra = private unnamed_addr constant [6 x i8] c"extra\00", align 1
@s_vel = private unnamed_addr constant [9 x i8] c"velocity\00", align 1
@s_empty = private unnamed_addr constant [1 x i8] c"\00", align 1
@s_ch_h = private unnamed_addr constant [2 x i8] c"H\00", align 1
@s_ch_f = private unnamed_addr constant [2 x i8] c"F\00", align 1
@s_ch_u = private unnamed_addr constant [2 x i8] c"U\00", align 1
@s_ch_r = private unnamed_addr constant [2 x i8] c"R\00", align 1

; Regression security & edge-case vectors
@c_exr_no_nul = private unnamed_addr constant [32 x i8] c"\76\2F\31\01\02\00\00\00\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41\41", align 4
@c_exr_trunc_ch = private unnamed_addr constant [30 x i8] c"\76\2F\31\01\02\00\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\02\00\00\00\52\00", align 4
@c_exr_boff_wrap = private unnamed_addr constant [93 x i8] c"\76\2F\31\01\02\00\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\52\00\01\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00\64\61\74\61\57\69\6E\64\6F\77\00\62\6F\78\32\69\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\FF\FF\FF\FF\FF\FF\FF\7F", align 4
@c_exr_nchunks_ovf = private unnamed_addr constant [113 x i8] c"\76\2F\31\01\02\02\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\52\00\01\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00\64\61\74\61\57\69\6E\64\6F\77\00\62\6F\78\32\69\00\10\00\00\00\00\00\00\00\00\00\00\00\FF\FF\00\00\FF\FF\00\00\74\69\6C\65\73\00\74\69\6C\65\64\65\73\63\00\09\00\00\00\01\00\00\00\01\00\00\00\00\00", align 4
@c_exr_xsamp2 = private unnamed_addr constant [48 x i8] c"\76\2F\31\01\02\00\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\52\00\01\00\00\00\00\00\00\00\02\00\00\00\01\00\00\00\00\00", align 4
@c_piz_zero_bad = private unnamed_addr constant [8 x i8] c"\00\20\00\00\00\00\00\00", align 4
@c_piz_zero_ok = private unnamed_addr constant [32 x i8] c"\00\20\00\00\18\00\00\00\00\00\00\00\01\00\00\00\02\00\00\00\0A\00\00\00\00\00\00\00\04\10\43\C0", align 4
@c_dwa_v2_66r = private unnamed_addr constant [496 x i8] c"\02\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\0C\00\00\00\00\00\00\00\04\00\00\00\00\00\00\00\04\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\8C\01\58\30\30\00\00\01\58\30\31\00\00\01\58\30\32\00\00\01\58\30\33\00\00\01\58\30\34\00\00\01\58\30\35\00\00\01\58\30\36\00\00\01\58\30\37\00\00\01\58\30\38\00\00\01\58\30\39\00\00\01\58\31\30\00\00\01\58\31\31\00\00\01\58\31\32\00\00\01\58\31\33\00\00\01\58\31\34\00\00\01\58\31\35\00\00\01\58\31\36\00\00\01\58\31\37\00\00\01\58\31\38\00\00\01\58\31\39\00\00\01\58\32\30\00\00\01\58\32\31\00\00\01\58\32\32\00\00\01\58\32\33\00\00\01\58\32\34\00\00\01\58\32\35\00\00\01\58\32\36\00\00\01\58\32\37\00\00\01\58\32\38\00\00\01\58\32\39\00\00\01\58\33\30\00\00\01\58\33\31\00\00\01\58\33\32\00\00\01\58\33\33\00\00\01\58\33\34\00\00\01\58\33\35\00\00\01\58\33\36\00\00\01\58\33\37\00\00\01\58\33\38\00\00\01\58\33\39\00\00\01\58\34\30\00\00\01\58\34\31\00\00\01\58\34\32\00\00\01\58\34\33\00\00\01\58\34\34\00\00\01\58\34\35\00\00\01\58\34\36\00\00\01\58\34\37\00\00\01\58\34\38\00\00\01\58\34\39\00\00\01\58\35\30\00\00\01\58\35\31\00\00\01\58\35\32\00\00\01\58\35\33\00\00\01\58\35\34\00\00\01\58\35\35\00\00\01\58\35\36\00\00\01\58\35\37\00\00\01\58\35\38\00\00\01\58\35\39\00\00\01\58\36\30\00\00\01\58\36\31\00\00\01\58\36\32\00\00\01\58\36\33\00\00\01\58\36\34\00\00\01\52\00\08\01\78\9C\63\64\60\B4\01\00\00\46\00\3F", align 4
@c_ptex_bad_ext = private unnamed_addr constant [158 x i8] c"\50\74\65\78\01\00\00\00\01\00\00\00\00\00\00\00\FF\FF\FF\FF\03\00\01\00\01\00\00\00\28\00\00\00\0F\00\00\00\0B\00\00\00\10\00\00\00\00\00\00\00\0C\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\36\65\C4\FF\FF\FF\FF\10\00\00\00\00\00\00\00\00\36\65\C4\FF\FF\FF\FF\78\9C\FB\FF\9F\81\F1\3F\1A\00\00\AE\76\11\F0\78\9C\E3\12\91\03\00\00\67\00\3D\0C\00\00\00\00\00\00\00\0C\00\00\00\01\00\00\00\78\9C\63\60\60\60\00\00\00\04\00\01", align 4

; Self-contained real compressed test vectors (PIZ w14+RLE, Huffman >14-bit long codes, W16 wavelet, PXR24, synthetic Ptex)
@c_piz_chunk = private unnamed_addr constant [655 x i8] c"\80\07\F1\07\81\48\62\10\8E\34\06\21\08\40\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\49\12\15\02\00\00\00\00\00\00\00\00\01\00\D2\01\00\00\75\01\00\00\00\00\00\00\08\40\07\00\71\C7\00\50\05\00\71\80\1C\01\80\1C\01\C7\1C\01\7F\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\61\86\14\50\C3\0C\60\06\8A\65\D5\ED\1F\90\3A\06\F5\48\0B\3F\0A\83\06\5D\41\08\9A\79\81\31\43\FC\AB\CB\F7\77\D3\27\EF\74\51\3F\2F\BB\79\BB\E5\3B\C5\3B\CA\10\63\F8", align 4

@c_huf_long = private unnamed_addr constant [59 x i8] c"\01\00\00\00\12\00\00\00\0E\00\00\00\C8\00\00\00\00\00\00\00\04\20\C4\14\61\C8\24\A2\CC\34\E3\D0\45\10\A0\00\20\00\00\00\08\28\00\10\00\10\00\01\00\04\00\08\00\08\00\02\00\01\04", align 4

@c_w16_enc = private unnamed_addr constant [70 x i8] c"\DC\F5\39\B6\72\AC\39\B6\31\D3\39\B6\6B\9D\8F\3B\00\80\8F\3B\00\80\8F\3B\00\80\8F\3B\1E\F7\39\B6\00\80\39\B6\1E\F7\39\B6\4D\26\8F\3B\00\80\8F\3B\00\80\8F\3B\00\80\8F\3B\30\57\39\76\BE\6A\39\76\4C\7E\39\76\F7\4C", align 4

@c_pxr24_chunk = private unnamed_addr constant [82 x i8] c"\78\9C\63\60\60\60\60\60\04\11\6D\72\72\72\72\0B\12\13\13\13\6D\40\5C\06\5E\5E\5E\5E\07\10\23\90\83\83\83\83\9F\01\06\98\40\04\48\AD\5C\2B\5C\B1\23\5C\71\25\3B\0B\0B\0B\7F\05\8A\E2\6D\20\C5\59\70\C5\4D\70\C5\13\58\58\58\58\DA\41\2C\00\AB\CB\0E\70", align 4

@c_ptex_synth = private unnamed_addr constant [301 x i8] c"\50\74\65\78\01\00\00\00\01\00\00\00\00\00\00\00\FF\FF\FF\FF\02\00\01\00\02\00\00\00\28\00\00\00\12\00\00\00\0C\00\00\00\10\00\00\00\00\00\00\00\5D\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\02\00\00\00\01\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\32\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\78\9C\63\62\62\60\F8\8F\06\98\B0\88\01\00\4E\E2\1F\E9\78\9C\63\64\8C\8A\07\00\01\1E\00\BC\5D\00\00\00\00\00\00\00\10\00\00\00\02\00\00\00\78\9C\E3\66\60\68\70\62\60\38\00\00\04\A8\01\8E\78\9C\63\64\C0\0F\00\00\40\00\02\01\01\18\00\00\00\78\9C\63\62\60\60\10\60\60\70\10\60\60\68\60\62\60\60\00\00\06\38\00\E5\14\28\78\9C\33\B2\71\0B\98\B6\60\D5\16\00\0C\B0\03\99\78\9C\E3\12\11\11\91\13\11\11\01\00\02\B0\00\A1\C8\64\00\00\00\00\00\00\00\00\00\2D\00\00\00\00\00\00\00\02\02\00\00\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\FF\0F\00\00\80\80\7F\78\9C\63\10\44\05\0C\EF\51\01\00\88\10\0F\01", align 4

@c_ptex_tri = private unnamed_addr constant [169 x i8] c"\50\74\65\78\01\00\00\00\00\00\00\00\02\00\00\00\FF\FF\FF\FF\01\00\01\00\01\00\00\00\28\00\00\00\0E\00\00\00\0A\00\00\00\10\00\00\00\00\00\00\00\19\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\78\9C\63\62\62\60\F8\8F\06\00\87\DA\0F\F5\78\9C\63\B0\00\00\00\3A\00\39\19\00\00\00\00\00\00\00\0C\00\00\00\01\00\00\00\78\9C\E3\65\60\70\00\00\00\78\00\4E\78\9C\63\B0\60\C0\07\AD\00\38\22\03\83", align 4
@c_exr_deep_sp = private unnamed_addr constant [132 x i8] c"\76\2F\31\01\02\08\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\59\00\01\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\01\00\00\00\00\64\61\74\61\57\69\6E\64\6F\77\00\62\6F\78\32\69\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\7A\00\00\00\00\00\00\00\00\00\00\00\02\00\00\00\00\3C", align 4
@c_exr_mp_deep = private unnamed_addr constant [165 x i8] c"\76\2F\31\01\02\10\00\00\63\68\61\6E\6E\65\6C\73\00\63\68\6C\69\73\74\00\13\00\00\00\59\00\01\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\63\6F\6D\70\72\65\73\73\69\6F\6E\00\01\00\00\00\00\64\61\74\61\57\69\6E\64\6F\77\00\62\6F\78\32\69\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\74\79\70\65\00\73\74\72\69\6E\67\00\0C\00\00\00\64\65\65\70\73\63\61\6E\6C\69\6E\65\00\00\97\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\02\00\00\00\00\3C", align 4
@c_ptex_cap_ch = private unnamed_addr constant [104 x i8] c"\50\74\65\78\01\00\00\00\01\00\00\00\02\00\00\00\FF\FF\FF\FF\41\00\01\00\01\00\00\00\28\00\00\00\10\00\00\00\10\00\00\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00", align 4
@c_ptex_cap_nf = private unnamed_addr constant [104 x i8] c"\50\74\65\78\01\00\00\00\01\00\00\00\02\00\00\00\FF\FF\FF\FF\03\00\01\00\00\2D\31\01\28\00\00\00\10\00\00\00\10\00\00\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00", align 4
@c_ptex_black_nbconst = private unnamed_addr constant [162 x i8] c"\50\74\65\78\01\00\00\00\01\00\00\00\03\00\00\00\FF\FF\FF\FF\01\00\01\00\01\00\00\00\28\00\00\00\0E\00\00\00\0C\00\00\00\10\00\00\00\00\00\00\00\10\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\02\00\00\00\01\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\78\9C\63\60\60\60\FD\8F\06\00\87\E1\0F\F6\78\9C\63\60\60\B0\07\00\00\43\00\40\10\00\00\00\00\00\00\00\0C\00\00\00\01\00\00\00\78\9C\63\61\60\60\00\00\00\14\00\05\00\00\00\3F", align 4

define internal void @ie_begin(ptr %n) nounwind {
entry:
  store ptr %n, ptr @g_ie_name, align 8
  store i32 1, ptr @g_ie_ok, align 4
  ret void
}

define internal void @ie_check(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %fail
fail:
  store i32 0, ptr @g_ie_ok, align 4
  ret void
ok:
  ret void
}

define internal void @ie_end() nounwind {
entry:
  %nm = load ptr, ptr @g_ie_name, align 8
  %ok = load i32, ptr @g_ie_ok, align 4
  call void @lml_test_record(ptr %nm, i32 %ok)
  ret void
}

define internal i1 @ie_near(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

define internal i1 @ie_f32_bits_eq(float %v, i32 %exp_bits) nounwind memory(none) {
entry:
  %b = bitcast float %v to i32
  %eq = icmp eq i32 %b, %exp_bits
  ret i1 %eq
}

; ============================================================================
; 1. Real Ptex File (test.ptx) Verification
; ============================================================================

define internal void @t_ptex_real() nounwind {
entry:
  %pt = alloca %struct.PbrtPtex, align 8
  %ru = alloca i32, align 4
  %rv = alloca i32, align 4
  %px = alloca [3 x float], align 4
  call void @ie_begin(ptr @n_ie1)

  %ok = call i32 @pbrt_ptex_open(ptr @p_test_ptx, ptr %pt)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %verify, label %done

verify:
  %nf = call i32 @pbrt_ptex_num_faces(ptr %pt)
  %nc = call i32 @pbrt_ptex_num_channels(ptr %pt)
  %mt = call i32 @pbrt_ptex_mesh_type(ptr %pt)
  %dt = call i32 @pbrt_ptex_data_type(ptr %pt)
  %k0 = icmp eq i32 %nf, 4
  %k1 = icmp eq i32 %nc, 3
  %k2 = icmp eq i32 %mt, 1 ; Quad
  %k3 = icmp eq i32 %dt, 3 ; Float
  call void @ie_check(i1 %k0)
  call void @ie_check(i1 %k1)
  call void @ie_check(i1 %k2)
  call void @ie_check(i1 %k3)

  %rok = call i32 @pbrt_ptex_face_resolution(ptr %pt, i32 0, ptr %ru, ptr %rv)
  %ruv = load i32, ptr %ru, align 4
  %rvv = load i32, ptr %rv, align 4
  %kr0 = icmp ne i32 %rok, 0
  %kr1 = icmp eq i32 %ruv, 16
  %kr2 = icmp eq i32 %rvv, 16
  call void @ie_check(i1 %kr0)
  call void @ie_check(i1 %kr1)
  call void @ie_check(i1 %kr2)

  %p0 = getelementptr [3 x float], ptr %px, i64 0, i64 0
  %p1 = getelementptr [3 x float], ptr %px, i64 0, i64 1
  %p2 = getelementptr [3 x float], ptr %px, i64 0, i64 2

  ; Face 0 const average: (0.234375, 0.51249975, 0.5137146)
  %cok = call i32 @pbrt_ptex_get_face_constant(ptr %pt, i32 0, i32 0, i32 3, ptr %p0)
  %c0 = load float, ptr %p0, align 4
  %c1 = load float, ptr %p1, align 4
  %c2 = load float, ptr %p2, align 4
  %kc0 = call i1 @ie_near(float %c0, float f0x3E700000, float f0x3727C5AC)
  %kc1 = call i1 @ie_near(float %c1, float f0x3F03332F, float f0x3727C5AC)
  %kc2 = call i1 @ie_near(float %c2, float f0x3F0382CD, float f0x3727C5AC)
  call void @ie_check(i1 %kc0)
  call void @ie_check(i1 %kc1)
  call void @ie_check(i1 %kc2)

  ; Face 0 px(0,0) = (0.0, 0.2, 0.5)
  %g0 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 0, i32 0, i32 0, i32 0, i32 3, ptr %p0)
  %v00_r = load float, ptr %p0, align 4
  %v00_g = load float, ptr %p1, align 4
  %v00_b = load float, ptr %p2, align 4
  %kp0 = call i1 @ie_near(float %v00_r, float 0.0, float f0x358637BD)
  %kp1 = call i1 @ie_near(float %v00_g, float f0x3E4CCCCD, float f0x3727C5AC)
  %kp2 = call i1 @ie_near(float %v00_b, float 0.5, float f0x358637BD)
  call void @ie_check(i1 %kp0)
  call void @ie_check(i1 %kp1)
  call void @ie_check(i1 %kp2)

  ; Face 0 px(8,8) = (0.25, 0.53333336, 0.89574)
  %g1 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 0, i32 8, i32 8, i32 0, i32 3, ptr %p0)
  %v88_r = load float, ptr %p0, align 4
  %v88_g = load float, ptr %p1, align 4
  %v88_b = load float, ptr %p2, align 4
  %kp3 = call i1 @ie_near(float %v88_r, float 0.25, float f0x358637BD)
  %kp4 = call i1 @ie_near(float %v88_g, float f0x3F088889, float f0x38D1B717)
  %kp5 = call i1 @ie_near(float %v88_b, float f0x3F654F37, float f0x38D1B717)
  call void @ie_check(i1 %kp3)
  call void @ie_check(i1 %kp4)
  call void @ie_check(i1 %kp5)

  ; Face 3 px(15,15): R=1.06875, G=0.825
  %g3 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 3, i32 15, i32 15, i32 0, i32 3, ptr %p0)
  %v3_r = load float, ptr %p0, align 4
  %v3_g = load float, ptr %p1, align 4
  %kp6 = call i1 @ie_near(float %v3_r, float f0x3F88CCCD, float f0x38D1B717) ; 1.06875
  %kp7 = call i1 @ie_near(float %v3_g, float f0x3F533333, float f0x38D1B717) ; 0.825
  call void @ie_check(i1 %kp6)
  call void @ie_check(i1 %kp7)

  ; Point & Bilinear eval at texel center (8.5/16 = 0.53125, 8.5/16) matches px(8,8)
  %ep = call i32 @pbrt_ptex_eval_point(ptr %pt, i32 0, float 0.53125, float 0.53125, i32 0, i32 3, ptr %p0)
  %pr0 = load float, ptr %p0, align 4
  %k_pt = call i1 @ie_near(float %pr0, float 0.25, float f0x358637BD)
  call void @ie_check(i1 %k_pt)

  %eb = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float 0.53125, float 0.53125, i32 0, i32 3, ptr %p0)
  %br0 = load float, ptr %p0, align 4
  %k_bl = call i1 @ie_near(float %br0, float 0.25, float f0x358637BD)
  call void @ie_check(i1 %k_bl)

  ; Bilinear across bottom edge of face 0 (v=0.0, u=0.53125) blends with adjacent face 1!
  %eb_edge = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float 0.53125, float 0.0, i32 0, i32 3, ptr %p0)
  %be_ok = icmp ne i32 %eb_edge, 0
  %be_r = load float, ptr %p0, align 4
  %be_gt = fcmp ogt float %be_r, 0.0
  call void @ie_check(i1 %be_ok)
  call void @ie_check(i1 %be_gt)

  ; Filtered eval with wide footprint (>= 1.0) returns face const average
  %ef = call i32 @pbrt_ptex_eval_filtered(ptr %pt, i32 0, float 0.5, float 0.5, float 1.0, float 0.0, float 0.0, float 1.0, i32 0, i32 3, ptr %p0)
  %fr0 = load float, ptr %p0, align 4
  %k_fl = call i1 @ie_near(float %fr0, float f0x3E700000, float f0x3727C5AC)
  call void @ie_check(i1 %k_fl)

  ; Filtered intermediate footprint via eval_rgb
  %rgb = call %struct.Vec3f @pbrt_ptex_eval_rgb(ptr %pt, i32 1, float 0.5, float 0.5, float 0.25, float 0.0, float 0.0, float 0.25)
  %rgbr = extractvalue %struct.Vec3f %rgb, 0
  %k_rgb0 = fcmp ogt float %rgbr, 0.25
  %k_rgb1 = fcmp olt float %rgbr, 0.75
  call void @ie_check(i1 %k_rgb0)
  call void @ie_check(i1 %k_rgb1)

  call void @pbrt_ptex_free(ptr %pt)
  br label %done

done:
  call void @ie_end()
  ret void
}

; ============================================================================
; 2. Synthetic Ptex (DiffZipped, Tiled, EditData, Triangle+Half, Borders, Errors)
; ============================================================================

define internal void @t_ptex_synth() nounwind {
entry:
  %pt = alloca %struct.PbrtPtex, align 8
  %px = alloca [2 x float], align 4
  %bad_buf = alloca [64 x i8], align 4
  call void @ie_begin(ptr @n_ie2)

  %p0 = getelementptr [2 x float], ptr %px, i64 0, i64 0
  %p1 = getelementptr [2 x float], ptr %px, i64 0, i64 1

  ; A. c_ptex_synth: Quad UInt8 2ch, Face 0 edited (DiffZipped ramp i*17, 255-i*17), Face 1 Tiled 2x2
  %ok1 = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_synth, i64 301, ptr %pt)
  %b1 = icmp ne i32 %ok1, 0
  call void @ie_check(i1 %b1)
  br i1 %b1, label %chk_s1, label %do_tri

chk_s1:
  ; Face 0 edited const = [128/255, 127/255]
  %gc0 = call i32 @pbrt_ptex_get_face_constant(ptr %pt, i32 0, i32 0, i32 2, ptr %p0)
  %ec0 = load float, ptr %p0, align 4
  %k_ec = call i1 @ie_near(float %ec0, float 0.5, float f0x3C23D70A) ; ~0.502 +- 0.01
  call void @ie_check(i1 %k_ec)

  ; Face 0 edited DiffZipped pixel (3,3) -> idx 15 -> ch0=255/255=1.0, ch1=0/255=0.0
  %g0 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 0, i32 3, i32 3, i32 0, i32 2, ptr %p0)
  %f0r = load float, ptr %p0, align 4
  %f0g = load float, ptr %p1, align 4
  %kf0 = call i1 @ie_near(float %f0r, float 1.0, float f0x358637BD)
  %kf1 = call i1 @ie_near(float %f0g, float 0.0, float f0x358637BD)
  call void @ie_check(i1 %kf0)
  call void @ie_check(i1 %kf1)

  ; Face 1 Tiled:
  ;   tile 0 (0,0) Constant [20/255, 40/255]
  ;   tile 1 (2,0) Zipped [50/255, 150/255], (3,1) [80/255, 180/255]
  ;   tile 2 (1,3) DiffZipped [70/255, 160/255]
  ;   tile 3 (3,3) Constant [200/255, 100/255]
  %gt0 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 1, i32 0, i32 0, i32 0, i32 2, ptr %p0)
  %t0r = load float, ptr %p0, align 4
  %t0g = load float, ptr %p1, align 4
  %e20 = fmul float 20.0, f0x3B808081
  %e40 = fmul float 40.0, f0x3B808081
  %kt0 = call i1 @ie_near(float %t0r, float %e20, float f0x3727C5AC)
  %kt1 = call i1 @ie_near(float %t0g, float %e40, float f0x3727C5AC)
  call void @ie_check(i1 %kt0)
  call void @ie_check(i1 %kt1)

  %gt1 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 1, i32 3, i32 1, i32 0, i32 2, ptr %p0)
  %t1r = load float, ptr %p0, align 4
  %e80 = fmul float 80.0, f0x3B808081
  %kt2 = call i1 @ie_near(float %t1r, float %e80, float f0x3727C5AC)
  call void @ie_check(i1 %kt2)

  %gt2 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 1, i32 1, i32 3, i32 0, i32 2, ptr %p0)
  %t2r = load float, ptr %p0, align 4
  %e70 = fmul float 70.0, f0x3B808081
  %kt3 = call i1 @ie_near(float %t2r, float %e70, float f0x3727C5AC)
  call void @ie_check(i1 %kt3)

  %gt3 = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 1, i32 3, i32 3, i32 0, i32 2, ptr %p0)
  %t3r = load float, ptr %p0, align 4
  %e200 = fmul float 200.0, f0x3B808081
  %kt4 = call i1 @ie_near(float %t3r, float %e200, float f0x3727C5AC)
  call void @ie_check(i1 %kt4)

  ; BorderMode::Black on v: v = 2.5 -> returns 0.0
  %eb_blk = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 1, float 0.5, float 2.5, i32 0, i32 2, ptr %p0)
  %blv = load float, ptr %p0, align 4
  %k_blk = call i1 @ie_near(float %blv, float 0.0, float 0.0)
  call void @ie_check(i1 %k_blk)

  ; BorderMode::Periodic on u: u = 1.125 == u = 0.125 (tile 0 -> 20/255)
  %eb_per = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 1, float 1.125, float 0.125, i32 0, i32 2, ptr %p0)
  %prv = load float, ptr %p0, align 4
  %k_per = call i1 @ie_near(float %prv, float %e20, float f0x3727C5AC)
  call void @ie_check(i1 %k_per)

  ; Out-of-bounds faceid returns 0
  %oob = call i32 @pbrt_ptex_get_pixel(ptr %pt, i32 99, i32 0, i32 0, i32 0, i32 1, ptr %p0)
  %k_oob = icmp eq i32 %oob, 0
  call void @ie_check(i1 %k_oob)
  call void @pbrt_ptex_free(ptr %pt)
  br label %do_tri

do_tri:
  ; B. c_ptex_tri: Triangle Half, even sub-triangle (u=0.1,v=0.1) == 0.5, odd (u=0.2,v=0.2) == 0.75
  %ok2 = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_tri, i64 169, ptr %pt)
  %b2 = icmp ne i32 %ok2, 0
  call void @ie_check(i1 %b2)
  br i1 %b2, label %chk_tri, label %do_errs

chk_tri:
  %tmt = call i32 @pbrt_ptex_mesh_type(ptr %pt)
  %tdt = call i32 @pbrt_ptex_data_type(ptr %pt)
  %ktm = icmp eq i32 %tmt, 0 ; Triangle
  %ktd = icmp eq i32 %tdt, 2 ; Half
  call void @ie_check(i1 %ktm)
  call void @ie_check(i1 %ktd)
  %te1 = call i32 @pbrt_ptex_eval_point(ptr %pt, i32 0, float f0x3DCCCCCD, float f0x3DCCCCCD, i32 0, i32 1, ptr %p0) ; 0.1, 0.1
  %tv1 = load float, ptr %p0, align 4
  %k_ev = call i1 @ie_near(float %tv1, float 0.5, float 0.0)
  call void @ie_check(i1 %k_ev)
  %te2 = call i32 @pbrt_ptex_eval_point(ptr %pt, i32 0, float f0x3E4CCCCD, float f0x3E4CCCCD, i32 0, i32 1, ptr %p0) ; 0.2, 0.2
  %tv2 = load float, ptr %p0, align 4
  %k_od = call i1 @ie_near(float %tv2, float 0.75, float 0.0)
  call void @ie_check(i1 %k_od)
  call void @pbrt_ptex_free(ptr %pt)
  br label %do_errs

do_errs:
  ; Missing file & corrupt header fail cleanly
  %em1 = call i32 @pbrt_ptex_open(ptr @p_missing_ptx, ptr %pt)
  %km1 = icmp eq i32 %em1, 0
  call void @ie_check(i1 %km1)
  store [64 x i8] zeroinitializer, ptr %bad_buf, align 4
  %em2 = call i32 @pbrt_ptex_open_mem(ptr %bad_buf, i64 64, ptr %pt)
  %km2 = icmp eq i32 %em2, 0
  call void @ie_check(i1 %km2)

  call void @ie_end()
  ret void
}

; ============================================================================
; 3. NanoVDB Uncompressed + ZIP + Multi-Segment + ReadAccessor + Trilinear
; ============================================================================

define internal float @nvdb_test_leaf_val(i32 %i, i32 %j, i32 %k) nounwind memory(none) {
entry:
  %j8 = shl i32 %j, 3
  %k64 = shl i32 %k, 6
  %s0 = add i32 %i, %j8
  %s1 = add i32 %s0, %k64
  %sf = sitofp i32 %s1 to float
  %p = fmul float %sf, f0x3C23D70A ; 0.01
  %r = fadd float %p, 0.5
  ret float %r
}

; Build NanoVDB grid buffer matching NanoVDBTests.cs MakeGrid() (307296 bytes)
define internal ptr @nvdb_make_test_grid(i32 %gclass, i32 %gtype) nounwind {
entry:
  ; Offsets: grid=0, tree=672, root=736, tiles=800, upper=896, lower=271296, leaf=305152, size=307296
  %b = call ptr @lml_alloc_zero(i64 307296)

  ; GridData
  store i64 3477417000310825294, ptr %b, align 1 ; "NanoVDB0"
  %p28 = getelementptr i8, ptr %b, i64 28
  %p32 = getelementptr i8, ptr %b, i64 32
  store i32 1, ptr %p28, align 1
  store i64 307296, ptr %p32, align 1

  ; Map: invMat = diag(2,2,2) at 332, vecF = (1,0,0) at 368
  %im0 = getelementptr i8, ptr %b, i64 332
  %im4 = getelementptr i8, ptr %b, i64 348
  %im8 = getelementptr i8, ptr %b, i64 364
  %vf0 = getelementptr i8, ptr %b, i64 368
  store float 2.0, ptr %im0, align 1
  store float 2.0, ptr %im4, align 1
  store float 2.0, ptr %im8, align 1
  store float 1.0, ptr %vf0, align 1

  ; WorldBBox: min=(1,0,0), max=(5,4,4)
  %wb0 = getelementptr i8, ptr %b, i64 560
  %wb3 = getelementptr i8, ptr %b, i64 584
  %wb4 = getelementptr i8, ptr %b, i64 592
  %wb5 = getelementptr i8, ptr %b, i64 600
  store double 1.0, ptr %wb0, align 1
  store double 5.0, ptr %wb3, align 1
  store double 4.0, ptr %wb4, align 1
  store double 4.0, ptr %wb5, align 1

  %pgc = getelementptr i8, ptr %b, i64 632
  %pgt = getelementptr i8, ptr %b, i64 636
  store i32 %gclass, ptr %pgc, align 1
  store i32 %gtype, ptr %pgt, align 1

  ; TreeData at 672: root_rel = 64 at +24, activeVoxelCount = 512 at +56
  %prr = getelementptr i8, ptr %b, i64 696
  %pav = getelementptr i8, ptr %b, i64 728
  store i64 64, ptr %prr, align 1
  store i64 512, ptr %pav, align 1

  ; RootData at 736: indexBBox=(0,0,0)..(7,7,7), tableSize=3, bg=0.25, min=0, max=10
  %rb3 = getelementptr i8, ptr %b, i64 748
  %rb4 = getelementptr i8, ptr %b, i64 752
  %rb5 = getelementptr i8, ptr %b, i64 756
  %rts = getelementptr i8, ptr %b, i64 760
  %rbg = getelementptr i8, ptr %b, i64 764
  %rmn = getelementptr i8, ptr %b, i64 768
  %rmx = getelementptr i8, ptr %b, i64 772
  store i32 7, ptr %rb3, align 1
  store i32 7, ptr %rb4, align 1
  store i32 7, ptr %rb5, align 1
  store i32 3, ptr %rts, align 1
  store float 0.25, ptr %rbg, align 1
  store float 0.0, ptr %rmn, align 1
  store float 10.0, ptr %rmx, align 1

  ; Root tiles at 800:
  ; tile 0: key=0, child=upper-root=160
  %t0_ch = getelementptr i8, ptr %b, i64 808
  store i64 160, ptr %t0_ch, align 1
  ; tile 1 (at 832): key = 1<<42 (4096,0,0), state=1, val=3.0
  %t1_k = getelementptr i8, ptr %b, i64 832
  %t1_s = getelementptr i8, ptr %b, i64 848
  %t1_v = getelementptr i8, ptr %b, i64 852
  store i64 4398046511104, ptr %t1_k, align 1 ; 1 << 42
  store i32 1, ptr %t1_s, align 1
  store float 3.0, ptr %t1_v, align 1
  ; tile 2 (at 864): duplicate key=0, val=99.0 (must be ignored by first-match!)
  %t2_v = getelementptr i8, ptr %b, i64 884
  store float 99.0, ptr %t2_v, align 1

  ; Upper node at 896: childMask[0]=1 (at 896+4128=5024), table[0]=lower-upper=270400 (at 896+8256=9152),
  ;   table[1024] (128,0,0) = 5.0 (at 9152+8192=17344)
  %um0 = getelementptr i8, ptr %b, i64 5024
  %ut0 = getelementptr i8, ptr %b, i64 9152
  %ut1 = getelementptr i8, ptr %b, i64 17344
  store i64 1, ptr %um0, align 1
  store i64 270400, ptr %ut0, align 1
  store float 5.0, ptr %ut1, align 1

  ; Lower node at 271296: childMask[0]=1 (at 271296+544=271840), table[0]=leaf-lower=33856 (at 271296+1088=272384),
  ;   table[256] (8,0,0) = 7.0 (at 272384+2048=274432)
  %lm0 = getelementptr i8, ptr %b, i64 271840
  %lt0 = getelementptr i8, ptr %b, i64 272384
  %lt1 = getelementptr i8, ptr %b, i64 274432
  store i64 1, ptr %lm0, align 1
  store i64 33856, ptr %lt0, align 1
  store float 7.0, ptr %lt1, align 1

  ; Leaf values at 305152 + 96 = 305248
  br label %li_loop
li_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %li_next ]
  %i_done = icmp sge i32 %i, 8
  br i1 %i_done, label %fin, label %lj_loop
lj_loop:
  %j = phi i32 [ 0, %li_loop ], [ %j1, %lj_next ]
  %j_done = icmp sge i32 %j, 8
  br i1 %j_done, label %li_next, label %lk_loop
lk_loop:
  %k = phi i32 [ 0, %lj_loop ], [ %k1, %lk_loop ]
  %val = call float @nvdb_test_leaf_val(i32 %i, i32 %j, i32 %k)
  %is = shl i32 %i, 6
  %js = shl i32 %j, 3
  %o0 = or i32 %is, %js
  %idx = or i32 %o0, %k
  %idx64 = zext i32 %idx to i64
  %boff = shl i64 %idx64, 2
  %off = add i64 305248, %boff
  %vp = getelementptr i8, ptr %b, i64 %off
  store float %val, ptr %vp, align 1
  %k1 = add i32 %k, 1
  %km = icmp slt i32 %k1, 8
  br i1 %km, label %lk_loop, label %lj_next
lj_next:
  %j1 = add i32 %j, 1
  br label %lj_loop
li_next:
  %i1 = add i32 %i, 1
  br label %li_loop
fin:
  ret ptr %b
}

; Wrap two grids ("temperature" and "density") into a NanoVDB file buffer with codec (0=raw, 1=ZIP, 2=BLOSC).
define internal ptr @nvdb_make_test_file(i16 %codec, ptr %g1, ptr %g2, ptr %out_len) nounwind {
entry:
  %zlen1 = alloca i64, align 8
  %zlen2 = alloca i64, align 8
  %is_zip = icmp eq i16 %codec, 1
  br i1 %is_zip, label %comp_zip, label %use_raw

comp_zip:
  %zbuf1 = call ptr @lml_alloc_zero(i64 320000)
  %zbuf2 = call ptr @lml_alloc_zero(i64 320000)
  %okz1 = call i32 @lml_zlib_compress(ptr %g1, i64 307296, ptr %zbuf1, i64 320000, ptr %zlen1)
  %okz2 = call i32 @lml_zlib_compress(ptr %g2, i64 307296, ptr %zbuf2, i64 320000, ptr %zlen2)
  %zl1 = load i64, ptr %zlen1, align 8
  %zl2 = load i64, ptr %zlen2, align 8
  %f1z = add i64 %zl1, 8
  %f2z = add i64 %zl2, 8
  br label %assemble

use_raw:
  br label %assemble

assemble:
  %pay1 = phi ptr [ %zbuf1, %comp_zip ], [ %g1, %use_raw ]
  %pay2 = phi ptr [ %zbuf2, %comp_zip ], [ %g2, %use_raw ]
  %fsz1 = phi i64 [ %f1z, %comp_zip ], [ 307296, %use_raw ]
  %fsz2 = phi i64 [ %f2z, %comp_zip ], [ 307296, %use_raw ]
  %zl1_u = phi i64 [ %zl1, %comp_zip ], [ 0, %use_raw ]
  %zl2_u = phi i64 [ %zl2, %comp_zip ], [ 0, %use_raw ]

  ; Header (16) + Meta1 (176+12=188) + Meta2 (176+8=184) = 388 bytes + fsz1 + fsz2
  %s0 = add i64 388, %fsz1
  %tot = add i64 %s0, %fsz2
  %fbuf = call ptr @lml_alloc_zero(i64 %tot)

  ; Segment header
  store i64 3477417000310825294, ptr %fbuf, align 1
  %pver = getelementptr i8, ptr %fbuf, i64 8
  %pgc = getelementptr i8, ptr %fbuf, i64 12
  %pcd = getelementptr i8, ptr %fbuf, i64 14
  store i32 67111939, ptr %pver, align 1 ; (32<<21)|(3<<10)|3
  store i16 2, ptr %pgc, align 1
  store i16 %codec, ptr %pcd, align 1

  ; Meta 1 ("temperature", len 12 with NUL) at offset 16
  %m1 = getelementptr i8, ptr %fbuf, i64 16
  %m1_fs = getelementptr i8, ptr %fbuf, i64 24
  %m1_nk = getelementptr i8, ptr %fbuf, i64 32
  %m1_ns = getelementptr i8, ptr %fbuf, i64 152
  %m1_nm = getelementptr i8, ptr %fbuf, i64 192
  %k_temp = call i64 @pbrt_nanovdb_string_hash(ptr @s_temp)
  store i64 307296, ptr %m1, align 1
  store i64 %fsz1, ptr %m1_fs, align 1
  store i64 %k_temp, ptr %m1_nk, align 1
  store i32 12, ptr %m1_ns, align 1
  call void @llvm.memcpy.p0.p0.i64(ptr %m1_nm, ptr @s_temp, i64 12, i1 false)

  ; Meta 2 ("density", len 8 with NUL) at offset 204
  %m2 = getelementptr i8, ptr %fbuf, i64 204
  %m2_fs = getelementptr i8, ptr %fbuf, i64 212
  %m2_nk = getelementptr i8, ptr %fbuf, i64 220
  %m2_ns = getelementptr i8, ptr %fbuf, i64 340
  %m2_nm = getelementptr i8, ptr %fbuf, i64 380
  %k_dens = call i64 @pbrt_nanovdb_string_hash(ptr @s_density)
  store i64 307296, ptr %m2, align 1
  store i64 %fsz2, ptr %m2_fs, align 1
  store i64 %k_dens, ptr %m2_nk, align 1
  store i32 8, ptr %m2_ns, align 1
  call void @llvm.memcpy.p0.p0.i64(ptr %m2_nm, ptr @s_density, i64 8, i1 false)

  ; Payloads starting at 388
  %d1 = getelementptr i8, ptr %fbuf, i64 388
  %d2_off = add i64 388, %fsz1
  %d2 = getelementptr i8, ptr %fbuf, i64 %d2_off
  br i1 %is_zip, label %write_zip, label %write_raw

write_zip:
  store i64 %zl1_u, ptr %d1, align 1
  %d1_b = getelementptr i8, ptr %d1, i64 8
  call void @llvm.memcpy.p0.p0.i64(ptr %d1_b, ptr %pay1, i64 %zl1_u, i1 false)
  store i64 %zl2_u, ptr %d2, align 1
  %d2_b = getelementptr i8, ptr %d2, i64 8
  call void @llvm.memcpy.p0.p0.i64(ptr %d2_b, ptr %pay2, i64 %zl2_u, i1 false)
  call void @lml_free(ptr %pay1)
  call void @lml_free(ptr %pay2)
  br label %done

write_raw:
  call void @llvm.memcpy.p0.p0.i64(ptr %d1, ptr %pay1, i64 307296, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %d2, ptr %pay2, i64 307296, i1 false)
  br label %done

done:
  store i64 %tot, ptr %out_len, align 8
  ret ptr %fbuf
}

%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}

declare void @lml_xform_identity(ptr) nounwind
declare void @pbrt_seed_medium_rng(ptr, float, float) nounwind
declare float @pbrt_rng_uniform_f32(ptr) nounwind
declare void @pbrt_medium_build_majorant(ptr) nounwind
declare void @pbrt_medium_bake(ptr) nounwind
declare void @pbrt_medium_free(ptr) nounwind
declare float @lml_next_float_up(float) nounwind memory(none)
declare i32 @pbrt_medium_event_mode(float, float, float, float) nounwind memory(none)
declare i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, float, float, float, ptr, ptr, ptr) nounwind
declare i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr, %struct.Vec3f, %struct.Vec3f, float, float, float, ptr, ptr, ptr, <4 x float>, i32, <4 x float>, <4 x float>, ptr, ptr, ptr, ptr) nounwind

declare { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f, float) nounwind memory(none)
declare float @pbrt_shadow_boundary_parameter(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)

; Squaring d can lose its length while this ray still travels one unit.
define internal void @check_majorant_range(float %length) nounwind {
entry:
  %half = fmul float %length, 0.5
  %limit = fdiv float 1.0, %length
  %d = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %length, float 0.0)
  %hit = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %half, float 0.0)
  %t = call float @pbrt_shadow_boundary_parameter(%struct.Vec3f zeroinitializer, %struct.Vec3f %d, %struct.Vec3f %hit)
  %boundary = fcmp oeq float %t, 0.5
  call void @ie_check(i1 %boundary)
  %t0 = call float @pbrt_shadow_boundary_parameter(%struct.Vec3f %hit, %struct.Vec3f %d, %struct.Vec3f %hit)
  %at_origin = fcmp oeq float %t0, 0.0
  call void @ie_check(i1 %at_origin)
  %mr = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %d, float %limit)
  %y = extractvalue { %struct.Vec3f, float } %mr, 0, 1
  %dist = extractvalue { %struct.Vec3f, float } %mr, 1
  %unit = fcmp oeq float %y, 1.0
  %one = fcmp oeq float %dist, 1.0
  call void @ie_check(i1 %unit)
  call void @ie_check(i1 %one)
  ret void
}

; Use the same sparse grid for shadow and wavefront probes.
; The origin maps to voxel (1,1,1). Its y and z faces coincide.
define internal void @nvdb_tracking_checks(ptr %grid, ptr %acc) nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 32
  %rng = alloca [2 x i64], align 8
  %ref = alloca [2 x i64], align 8
  %L = alloca <4 x float>, align 32
  %rl = alloca <4 x float>, align 32
  %t = alloca float, align 8
  %g = alloca float, align 8
  %tr = alloca float, align 8
  %out_rl = alloca float, align 8
  %out_ru = alloca float, align 8
  store %struct.PbrtMedium zeroinitializer, ptr %med, align 32
  %xf = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %bounds = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %a = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %s = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %scale = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %phase = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %density = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  store i32 4, ptr %med, align 4
  call void @lml_xform_identity(ptr %xf)
  %b = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid)
  store %struct.Bounds3f %b, ptr %bounds, align 4
  store %struct.Vec3f {float 0.25, float 0.25, float 0.25}, ptr %a, align 4
  store %struct.Vec3f {float 0.75, float 0.75, float 0.75}, ptr %s, align 4
  store float 1.0, ptr %scale, align 4
  store float 0.125, ptr %phase, align 4
  store ptr %grid, ptr %density, align 8
  call void @pbrt_medium_build_majorant(ptr %med)
  call void @pbrt_medium_bake(ptr %med)
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 1.5, float 0.5, float 0.5)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0x3F3504F3, float f0x3F3504F3)
  %lam = insertelement <4 x float> <float 550.0, float 550.0, float 550.0, float 550.0>, float 550.0, i32 0
  %one = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float 1.0, i32 0
  store <4 x float> zeroinitializer, ptr %L, align 32
  store <4 x float> %one, ptr %rl, align 32
  store float -1.0, ptr %t, align 8
  store float -1.0, ptr %g, align 8
  %tiny = fmul float 4.0, f0x00800000
  %huge = fdiv float 1.0, %tiny
  call void @check_majorant_range(float %tiny)
  call void @check_majorant_range(float %huge)
  call void @check_majorant_range(float 8.0)
  ; An exact endpoint cannot select a zero-probability null event.
  %edge = call i32 @pbrt_medium_event_mode(float 0.25, float 0.75, float 1.0, float 1.0)
  %edge_ok = icmp eq i32 %edge, 1
  call void @ie_check(i1 %edge_ok)
  ; u=0 yields an immediate event. Wavefront uses the prefetched mode.
  call void @pbrt_seed_medium_rng(ptr %rng, float 0.25, float 0.75)
  call void @pbrt_seed_medium_rng(ptr %ref, float 0.25, float 0.75)
  %sc = call i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.03125, float 0.0, float 0.3125, ptr %acc, ptr null, ptr %rng, <4 x float> %lam, i32 0, <4 x float> %one, <4 x float> %one, ptr %L, ptr %t, ptr %rl, ptr %g)
  %one_draw = call float @pbrt_rng_uniform_f32(ptr %ref)
  %r1 = load i64, ptr %ref, align 8
  %s1 = load i64, ptr %rng, align 8
  %sc_rng = icmp eq i64 %r1, %s1
  %sc_ok = icmp eq i32 %sc, 1
  %st = load float, ptr %t, align 8
  %sg = load float, ptr %g, align 8
  %sc_t = fcmp oeq float %st, 0.0
  %sc_g = fcmp oeq float %sg, 0.125
  call void @ie_check(i1 %sc_ok)
  call void @ie_check(i1 %sc_t)
  call void @ie_check(i1 %sc_g)
  call void @ie_check(i1 %sc_rng)
  ; A null event draws both the next distance and the next mode.
  call void @pbrt_seed_medium_rng(ptr %rng, float 0.25, float 0.75)
  %nc = call i32 @pbrt_medium_nvdb_delta_track_achrom_emit(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.03125, float 0.0, float 0.96875, ptr %acc, ptr null, ptr %rng, <4 x float> %lam, i32 0, <4 x float> %one, <4 x float> %one, ptr %L, ptr %t, ptr %rl, ptr %g)
  %draw2 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %draw3 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %r3 = load i64, ptr %ref, align 8
  %s3 = load i64, ptr %rng, align 8
  %null_rng = icmp eq i64 %r3, %s3
  %null_ok = icmp eq i32 %nc, 0
  %weight = load float, ptr %rl, align 4
  %weighted = fcmp ogt float %weight, 1.0
  call void @ie_check(i1 %null_ok)
  call void @ie_check(i1 %null_rng)
  call void @ie_check(i1 %weighted)
  ; A shadow crossing two faces visits three segments including a
  ; zero-length one. Its initial sample plus three steps use four draws.
  call void @pbrt_seed_medium_rng(ptr %rng, float 0.25, float 0.75)
  %hit = call i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.09375, ptr %acc, ptr %rng, float 1.0, float 1.0, float 1.0, ptr %tr, ptr %out_rl, ptr %out_ru)
  %draw4 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %r4 = load i64, ptr %ref, align 8
  %s4 = load i64, ptr %rng, align 8
  %shadow_rng = icmp eq i64 %r4, %s4
  %shadow_ok = icmp eq i32 %hit, 1
  %tr0 = load float, ptr %tr, align 8
  %unchanged = fcmp oeq float %tr0, 1.0
  call void @ie_check(i1 %shadow_ok)
  call void @ie_check(i1 %shadow_rng)
  call void @ie_check(i1 %unchanged)

  ; PCG (2,3) forces a null event, a long next flight and roulette survival.
  ; Two ULPs above 1/20 is above 0.05f in FP32 but below it in FP64.
  store [2 x i64] [i64 2, i64 3], ptr %rng, align 8
  store [2 x i64] [i64 2, i64 3], ptr %ref, align 8
  %rr_base = fdiv float 1.0, 20.0
  %rr_next = call float @lml_next_float_up(float %rr_base)
  %rr_init = call float @lml_next_float_up(float %rr_next)
  %rr_hit = call i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.03125, ptr %acc, ptr %rng, float %rr_init, float 0.0, float 1.0, ptr %tr, ptr %out_rl, ptr %out_ru)
  %rr_ok = icmp eq i32 %rr_hit, 1
  %rr_u0 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %rr_u1 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %rr_u2 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %rr_keep = load i64, ptr %ref, align 8
  %rr_u3 = call float @pbrt_rng_uniform_f32(ptr %ref)
  %rr_survive = load i64, ptr %ref, align 8
  %rr_cutoff = fdiv float 13421773.0, 268435456.0
  %rr_below = fcmp olt float %rr_init, %rr_cutoff
  %rr_expected = select i1 %rr_below, i64 %rr_survive, i64 %rr_keep
  %rr_actual = load i64, ptr %rng, align 8
  %rr_rng = icmp eq i64 %rr_actual, %rr_expected
  %rr_value = load float, ptr %tr, align 8
  %rr_ratio = load float, ptr %out_ru, align 8
  %rr_weight = fmul float %rr_init, %rr_ratio
  %rr_boost = fmul float %rr_weight, 4.0
  %rr_want = select i1 %rr_below, float %rr_boost, float %rr_weight
  %rr_tr = fcmp oeq float %rr_value, %rr_want
  call void @ie_check(i1 %rr_ok)
  call void @ie_check(i1 %rr_rng)
  call void @ie_check(i1 %rr_tr)
  store ptr null, ptr %density, align 8
  call void @pbrt_medium_free(ptr %med)
  ret void
}

define internal void @t_nanovdb() nounwind {
entry:
  %grid = alloca %struct.PbrtNanoVDBGrid, align 8
  %acc = alloca %struct.PbrtNanoVDBAccessor, align 8
  %flen = alloca i64, align 8
  %wmin = alloca [3 x double], align 8
  %wmax = alloca [3 x double], align 8
  %imin = alloca [3 x i32], align 4
  %imax = alloca [3 x i32], align 4
  %emin = alloca float, align 4
  %emax = alloca float, align 4
  call void @ie_begin(ptr @n_ie3)

  ; 1. StringHash exact check
  %hd = call i64 @pbrt_nanovdb_string_hash(ptr @s_density)
  %he = call i64 @pbrt_nanovdb_string_hash(ptr @s_empty)
  %kh0 = icmp eq i64 %hd, 9184452543000
  %kh1 = icmp eq i64 %he, 0
  call void @ie_check(i1 %kh0)
  call void @ie_check(i1 %kh1)

  %g1 = call ptr @nvdb_make_test_grid(i32 2, i32 1) ; FogVolume, Float
  %g2 = call ptr @nvdb_make_test_grid(i32 2, i32 1)

  ; Loop codec = 0 (uncompressed) and codec = 1 (ZIP)
  br label %codec_loop

codec_loop:
  %cod = phi i16 [ 0, %entry ], [ 1, %codec_next ]
  %fbuf = call ptr @nvdb_make_test_file(i16 %cod, ptr %g1, ptr %g2, ptr %flen)
  %fl = load i64, ptr %flen, align 8

  ; Missing grid name fails
  %miss = call i32 @pbrt_nanovdb_read_mem(ptr %fbuf, i64 %fl, ptr @s_vel, ptr %grid)
  %km = icmp eq i32 %miss, 0
  call void @ie_check(i1 %km)

  ; Read "density"
  %ok = call i32 @pbrt_nanovdb_read_mem(ptr %fbuf, i64 %fl, ptr @s_density, ptr %grid)
  call void @lml_free(ptr %fbuf)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %verify_grid, label %codec_next

verify_grid:
  %gt = call i32 @pbrt_nanovdb_grid_type(ptr %grid)
  %gc = call i32 @pbrt_nanovdb_grid_class(ptr %grid)
  %av = call i64 @pbrt_nanovdb_active_voxel_count(ptr %grid)
  %kgt = icmp eq i32 %gt, 1
  %kgc = icmp eq i32 %gc, 2
  %kav = icmp eq i64 %av, 512
  call void @ie_check(i1 %kgt)
  call void @ie_check(i1 %kgc)
  call void @ie_check(i1 %kav)

  ; Voxel lookups at every tree level
  %v_123 = call float @pbrt_nanovdb_get_value(ptr %grid, i32 1, i32 2, i32 3)
  %e_123 = call float @nvdb_test_leaf_val(i32 1, i32 2, i32 3)
  %kv0 = fcmp oeq float %v_123, %e_123
  call void @ie_check(i1 %kv0)

  %v_777 = call float @pbrt_nanovdb_get_value(ptr %grid, i32 7, i32 7, i32 7)
  %e_777 = call float @nvdb_test_leaf_val(i32 7, i32 7, i32 7)
  %kv1 = fcmp oeq float %v_777, %e_777
  call void @ie_check(i1 %kv1)

  %v_lo = call float @pbrt_nanovdb_get_value(ptr %grid, i32 8, i32 0, i32 0)
  %v_lo0 = call float @pbrt_nanovdb_get_value(ptr %grid, i32 16, i32 0, i32 0)
  %v_up = call float @pbrt_nanovdb_get_value(ptr %grid, i32 130, i32 3, i32 4)
  %v_rt = call float @pbrt_nanovdb_get_value(ptr %grid, i32 4113, i32 5, i32 9)
  %v_bg1 = call float @pbrt_nanovdb_get_value(ptr %grid, i32 -1, i32 0, i32 0)
  %v_bg2 = call float @pbrt_nanovdb_get_value(ptr %grid, i32 0, i32 4096, i32 0)
  %kv2 = fcmp oeq float %v_lo, 7.0
  %kv3 = fcmp oeq float %v_lo0, 0.0
  %kv4 = fcmp oeq float %v_up, 5.0
  %kv5 = fcmp oeq float %v_rt, 3.0
  %kv6 = fcmp oeq float %v_bg1, 0.25
  %kv7 = fcmp oeq float %v_bg2, 0.25
  call void @ie_check(i1 %kv2)
  call void @ie_check(i1 %kv3)
  call void @ie_check(i1 %kv4)
  call void @ie_check(i1 %kv5)
  call void @ie_check(i1 %kv6)
  call void @ie_check(i1 %kv7)

  ; ReadAccessor parity over 200 pseudo-random queries
  call void @pbrt_nanovdb_accessor_init(ptr %acc, ptr %grid)
  br label %acc_loop

acc_loop:
  %an = phi i32 [ 0, %verify_grid ], [ %an1, %acc_loop ]
  %rng = phi i32 [ 123456789, %verify_grid ], [ %rng3, %acc_loop ]
  %r1_0 = mul i32 %rng, 1664525
  %rng1 = add i32 %r1_0, 1013904223
  %r2_0 = mul i32 %rng1, 1664525
  %rng2 = add i32 %r2_0, 1013904223
  %r3_0 = mul i32 %rng2, 1664525
  %rng3 = add i32 %r3_0, 1013904223
  %qx0 = urem i32 %rng1, 300
  %qx = sub i32 %qx0, 20
  %qy0 = urem i32 %rng2, 20
  %qy = sub i32 %qy0, 4
  %qz0 = urem i32 %rng3, 20
  %qz = sub i32 %qz0, 4
  %va = call float @pbrt_nanovdb_accessor_get(ptr %acc, i32 %qx, i32 %qy, i32 %qz)
  %vg = call float @pbrt_nanovdb_get_value(ptr %grid, i32 %qx, i32 %qy, i32 %qz)
  %ka = fcmp oeq float %va, %vg
  call void @ie_check(i1 %ka)
  %an1 = add i32 %an, 1
  %am = icmp slt i32 %an1, 200
  br i1 %am, label %acc_loop, label %chk_bounds

chk_bounds:
  %wm0 = getelementptr [3 x double], ptr %wmin, i64 0, i64 0
  %wx0 = getelementptr [3 x double], ptr %wmax, i64 0, i64 0
  call void @pbrt_nanovdb_world_bounds_f64(ptr %grid, ptr %wm0, ptr %wx0)
  %wmin_x = load double, ptr %wm0, align 8
  %wmax_x = load double, ptr %wx0, align 8
  %kw0 = fcmp oeq double %wmin_x, 1.0
  %kw1 = fcmp oeq double %wmax_x, 5.0
  call void @ie_check(i1 %kw0)
  call void @ie_check(i1 %kw1)

  %bf = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid)
  %bf_mx = extractvalue %struct.Bounds3f %bf, 1, 0
  %kbf = fcmp oeq float %bf_mx, 5.0
  call void @ie_check(i1 %kbf)

  %im0 = getelementptr [3 x i32], ptr %imin, i64 0, i64 0
  %ix0 = getelementptr [3 x i32], ptr %imax, i64 0, i64 0
  call void @pbrt_nanovdb_index_bounds(ptr %grid, ptr %im0, ptr %ix0)
  %ib_min0 = load i32, ptr %im0, align 4
  %ib_max0 = load i32, ptr %ix0, align 4
  %kib0 = icmp eq i32 %ib_min0, 0
  %kib1 = icmp eq i32 %ib_max0, 7
  call void @ie_check(i1 %kib0)
  call void @ie_check(i1 %kib1)

  call void @pbrt_nanovdb_extrema(ptr %grid, ptr %emin, ptr %emax)
  %ev0 = load float, ptr %emin, align 4
  %ev1 = load float, ptr %emax, align 4
  %ke0 = fcmp oeq float %ev0, 0.0
  %ke1 = fcmp oeq float %ev1, 10.0
  call void @ie_check(i1 %ke0)
  call void @ie_check(i1 %ke1)

  ; WorldToIndex((1.5, 0.5, 1.5)) == (1.0, 1.0, 3.0)
  %wp = call %struct.Vec3f @pbrt_vec3_make(float 1.5, float 0.5, float 1.5)
  %ip = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %grid, %struct.Vec3f %wp)
  %ipx = extractvalue %struct.Vec3f %ip, 0
  %ipy = extractvalue %struct.Vec3f %ip, 1
  %ipz = extractvalue %struct.Vec3f %ip, 2
  %kwti0 = fcmp oeq float %ipx, 1.0
  %kwti1 = fcmp oeq float %ipy, 1.0
  %kwti2 = fcmp oeq float %ipz, 3.0
  call void @ie_check(i1 %kwti0)
  call void @ie_check(i1 %kwti1)
  call void @ie_check(i1 %kwti2)
  ; A vector uses the same inverse scale, but omits the translation.
  %iv = call %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr %grid, %struct.Vec3f %wp)
  %ivx = extractvalue %struct.Vec3f %iv, 0
  %ivy = extractvalue %struct.Vec3f %iv, 1
  %ivz = extractvalue %struct.Vec3f %iv, 2
  %iv0 = fcmp oeq float %ivx, 3.0
  %iv1 = fcmp oeq float %ivy, 1.0
  %iv2 = fcmp oeq float %ivz, 3.0
  call void @ie_check(i1 %iv0)
  call void @ie_check(i1 %iv1)
  call void @ie_check(i1 %iv2)
  call void @nvdb_tracking_checks(ptr %grid, ptr %acc)

  ; Probe both cached leaf and tile-edge interpolation. Rounding each
  ; product separately changes the final bit in both renderer precisions.
  %pt_leaf = call %struct.Vec3f @pbrt_vec3_make(float f0x3FD013D5, float f0x402FC78B, float f0x407998C2)
  %val_leaf = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc, %struct.Vec3f %pt_leaf)
  %want_leaf = fptrunc double f0x4009DB0742AE5D32 to float
  %same_leaf = fcmp oeq float %val_leaf, %want_leaf
  call void @ie_check(i1 %same_leaf)
  %pt_edge = call %struct.Vec3f @pbrt_vec3_make(float f0x40EC10B0, float f0x4000507B, float f0x4048A57D)
  %val_edge = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc, %struct.Vec3f %pt_edge)
  %want_edge = fptrunc double f0x4011607B34E3FEB2 to float
  %same_edge = fcmp oeq float %val_edge, %want_edge
  call void @ie_check(i1 %same_edge)

  ; Packed coordinates use xyz only. Revisit both stencils through the
  ; prevalidated path after the accessor has crossed the tile boundary.
  %stencil_buf = load ptr, ptr %grid, align 8
  %stencil_size_p = getelementptr %struct.PbrtNanoVDBGrid, ptr %grid, i64 0, i32 1
  %stencil_size = load i64, ptr %stencil_size_p, align 8
  %packed_leaf = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr %acc, ptr %grid, ptr %stencil_buf, i64 %stencil_size, <4 x float> <float f0x3FD013D5, float f0x402FC78B, float f0x407998C2, float -37.0>)
  %packed_edge = call float @pbrt_nanovdb_sample_trilinear_prevalidated_f32x4(ptr %acc, ptr %grid, ptr %stencil_buf, i64 %stencil_size, <4 x float> <float f0x40EC10B0, float f0x4000507B, float f0x4048A57D, float 19.0>)
  %leaf_match = fcmp oeq float %packed_leaf, %want_leaf
  %edge_match = fcmp oeq float %packed_edge, %want_edge
  call void @ie_check(i1 %leaf_match)
  call void @ie_check(i1 %edge_match)

  ; The synthetic leaf has no active voxels, but stores nonzero values.
  %stored_max = call float @pbrt_nanovdb_max_nonnegative_in_index_box(ptr %grid, ptr %acc, i32 0, i32 0, i32 0, i32 7, i32 7, i32 7)
  %max_expected = call float @nvdb_test_leaf_val(i32 7, i32 7, i32 7)
  %max_ok = fcmp oeq float %stored_max, %max_expected
  call void @ie_check(i1 %max_ok)

  ; Trilinear at voxel center (5,6,1) == LeafValue(5,6,1)
  %vc = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 6.0, float 1.0)
  %tr_c = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %vc)
  %ec = call float @nvdb_test_leaf_val(i32 5, i32 6, i32 1)
  %ktr0 = fcmp oeq float %tr_c, %ec
  call void @ie_check(i1 %ktr0)

  ; Trilinear across leaf edge (7.5, 0, 0) == lerp(LeafValue(7,0,0), 7.0, 0.5)
  %ve = call %struct.Vec3f @pbrt_vec3_make(float 7.5, float 0.0, float 0.0)
  %tr_e = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %ve)
  %lv7 = call float @nvdb_test_leaf_val(i32 7, i32 0, i32 0)
  %ed0 = fsub float 7.0, %lv7
  %ed1 = fmul float 0.5, %ed0
  %exp_e = fadd float %lv7, %ed1
  %ktr1 = fcmp oeq float %tr_e, %exp_e
  call void @ie_check(i1 %ktr1)

  ; SampleWorld((1.5, 0.5, 1.5)) == LeafValue(1, 1, 3)
  %sw = call float @pbrt_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %wp)
  %e113 = call float @nvdb_test_leaf_val(i32 1, i32 1, i32 3)
  %ksw = fcmp oeq float %sw, %e113
  call void @ie_check(i1 %ksw)

  call void @pbrt_nanovdb_free(ptr %grid)
  br label %codec_next

codec_next:
  %was0 = icmp eq i16 %cod, 0
  br i1 %was0, label %codec_loop, label %nvdb_errs

nvdb_errs:
  ; Distinct FP64 world samples must survive a translation above 2^24.
  ; FP32 sees both at the rounded grid origin. Use the original map bytes
  ; for each precision and compare the world and index entry points.
  ; Half-unit voxels and a 1+x ramp on the sampled axis (#326).
  %ramp0 = getelementptr i8, ptr %g1, i64 305248
  %ramp2 = getelementptr i8, ptr %g1, i64 305760
  %ramp3 = getelementptr i8, ptr %g1, i64 306016
  store float 1.0, ptr %ramp0, align 1
  store float 3.0, ptr %ramp2, align 1
  store float 4.0, ptr %ramp3, align 1
  %map_368 = getelementptr i8, ptr %g1, i64 368
  store float 100000000.0, ptr %map_368, align 1
  %map_456 = getelementptr i8, ptr %g1, i64 456
  store double 2.0, ptr %map_456, align 1
  %map_488 = getelementptr i8, ptr %g1, i64 488
  store double 2.0, ptr %map_488, align 1
  %map_520 = getelementptr i8, ptr %g1, i64 520
  store double 2.0, ptr %map_520, align 1
  %map_528 = getelementptr i8, ptr %g1, i64 528
  store double 100000004.0, ptr %map_528, align 1
  %shift_file = call ptr @nvdb_make_test_file(i16 0, ptr %g1, ptr %g2, ptr %flen)
  %shift_len = load i64, ptr %flen, align 8
  %shift_read = call i32 @pbrt_nanovdb_read_mem(ptr %shift_file, i64 %shift_len, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %shift_file)
  %shift_ok = icmp ne i32 %shift_read, 0
  call void @ie_check(i1 %shift_ok)
  br i1 %shift_ok, label %shift_test, label %after_shift

shift_test:
  %origin = fadd float 100000000.0, 4.0
  %shift_wx0 = fadd float %origin, 1.125
  %local0 = fsub float %shift_wx0, %origin
  %shift_ix0 = fmul float %local0, 2.0
  %shift_world0 = call %struct.Vec3f @pbrt_vec3_make(float %shift_wx0, float 0.0, float 0.0)
  %shift_index0 = call %struct.Vec3f @pbrt_vec3_make(float %shift_ix0, float 0.0, float 0.0)
  %world_val0 = call float @pbrt_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %shift_world0)
  %index_val0 = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %shift_index0)
  %shift_match0 = fcmp oeq float %world_val0, %index_val0
  call void @ie_check(i1 %shift_match0)
  %expected_shift0 = fadd float %shift_ix0, 1.0
  %shift_exact0 = fcmp oeq float %world_val0, %expected_shift0
  call void @ie_check(i1 %shift_exact0)
  %shift_wx1 = fadd float %origin, 1.375
  %local1 = fsub float %shift_wx1, %origin
  %shift_ix1 = fmul float %local1, 2.0
  %shift_world1 = call %struct.Vec3f @pbrt_vec3_make(float %shift_wx1, float 0.0, float 0.0)
  %shift_index1 = call %struct.Vec3f @pbrt_vec3_make(float %shift_ix1, float 0.0, float 0.0)
  %world_val1 = call float @pbrt_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %shift_world1)
  %index_val1 = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %shift_index1)
  %shift_match1 = fcmp oeq float %world_val1, %index_val1
  call void @ie_check(i1 %shift_match1)
  %expected_shift1 = fadd float %shift_ix1, 1.0
  %shift_exact1 = fcmp oeq float %world_val1, %expected_shift1
  call void @ie_check(i1 %shift_exact1)
  call void @pbrt_nanovdb_free(ptr %grid)
  br label %after_shift

after_shift:
  ; BLOSC (codec=2) must be rejected
  %f_blosc = call ptr @nvdb_make_test_file(i16 2, ptr %g1, ptr %g2, ptr %flen)
  %fl_b = load i64, ptr %flen, align 8
  %e_blosc = call i32 @pbrt_nanovdb_read_mem(ptr %f_blosc, i64 %fl_b, ptr @s_density, ptr %grid)
  call void @lml_free(ptr %f_blosc)
  %kbl = icmp eq i32 %e_blosc, 0
  call void @ie_check(i1 %kbl)

  ; Missing file & empty buffer rejected
  %e_nf = call i32 @pbrt_nanovdb_read_file(ptr @p_missing_nvdb, ptr @s_density, ptr %grid)
  %knf = icmp eq i32 %e_nf, 0
  call void @ie_check(i1 %knf)

  %e_emp = call i32 @pbrt_nanovdb_read_mem(ptr %g1, i64 0, ptr @s_density, ptr %grid)
  %kemp = icmp eq i32 %e_emp, 0
  call void @ie_check(i1 %kemp)

  %e_null = call i32 @pbrt_nanovdb_read_mem(ptr null, i64 64, ptr @s_density, ptr %grid)
  %knul = icmp eq i32 %e_null, 0
  call void @ie_check(i1 %knul)

  ; Corrupted GridData magic inside valid segment rejected
  %gbad = call ptr @nvdb_make_test_grid(i32 2, i32 1)
  store i64 12345, ptr %gbad, align 1
  %f_badm = call ptr @nvdb_make_test_file(i16 0, ptr %gbad, ptr %g2, ptr %flen)
  %fl_bm = load i64, ptr %flen, align 8
  %e_badm = call i32 @pbrt_nanovdb_read_mem(ptr %f_badm, i64 %fl_bm, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %f_badm)
  call void @lml_free(ptr %gbad)
  %kbadm = icmp eq i32 %e_badm, 0
  call void @ie_check(i1 %kbadm)

  ; Non-Float grid (Double, type=2) loads cleanly and get_value returns 0.0 safely
  %gd = call ptr @nvdb_make_test_grid(i32 2, i32 2)
  %f_dbl = call ptr @nvdb_make_test_file(i16 0, ptr %gd, ptr %g2, ptr %flen)
  %fl_d = load i64, ptr %flen, align 8
  %ok_d = call i32 @pbrt_nanovdb_read_mem(ptr %f_dbl, i64 %fl_d, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %f_dbl)
  call void @lml_free(ptr %gd)
  %kd0 = icmp ne i32 %ok_d, 0
  call void @ie_check(i1 %kd0)
  br i1 %kd0, label %chk_dbl, label %cleanup_nvdb
chk_dbl:
  %dt_v = call i32 @pbrt_nanovdb_grid_type(ptr %grid)
  %dv_v = call float @pbrt_nanovdb_get_value(ptr %grid, i32 0, i32 0, i32 0)
  %kd1 = icmp eq i32 %dt_v, 2
  %kd2 = fcmp oeq float %dv_v, 0.0
  call void @ie_check(i1 %kd1)
  call void @ie_check(i1 %kd2)
  call void @pbrt_nanovdb_free(ptr %grid)
  br label %cleanup_nvdb

cleanup_nvdb:
  call void @lml_free(ptr %g1)
  call void @lml_free(ptr %g2)
  call void @ie_end()
  ret void
}

; ============================================================================
; 4. Exhaustive 65,536-entry DwaToLinear Bit-Exact LUT Verification
; ============================================================================

define internal void @t_dwa_lut() nounwind {
entry:
  call void @ie_begin(ptr @n_ie4)
  %buf = call ptr @lml_alloc_zero(i64 131072)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %loop ]
  %h = trunc i64 %i to i16
  %v = call i16 @pbrt_exr_dwa_to_linear(i16 %h)
  %p = getelementptr i16, ptr %buf, i64 %i
  store i16 %v, ptr %p, align 2
  %i1 = add i64 %i, 1
  %m = icmp ult i64 %i1, 65536
  br i1 %m, label %loop, label %chk
chk:
  %crc = call i32 @lml_crc32(ptr %buf, i64 131072, i32 0)
  ; Exact CRC32 of OpenEXR DwaToLinear.bin = 0xFEF3FF96 = -17563754
  %ok = icmp eq i32 %crc, -17563754
  call void @ie_check(i1 %ok)
  call void @lml_free(ptr %buf)
  call void @ie_end()
  ret void
}

; ============================================================================
; 5. EXR Huffman (>14-bit long codes + RLE), PIZ (w14+w16), PXR24 & Error Paths
; ============================================================================

define internal void @t_exr_piz_pxr24() nounwind {
entry:
  %huf_out = alloca [22 x i16], align 4
  %w16_buf = alloca [35 x i16], align 4
  %piz_out = alloca [210 x i8], align 4
  %pxr_out = alloca [150 x i8], align 4
  %piz_types = alloca [2 x i32], align 4
  %pxr_types = alloca [3 x i32], align 4
  %piz_ch = alloca [2 x %struct.PbrtExrChannelDesc], align 8
  %pxr_ch = alloca [3 x %struct.PbrtExrChannelDesc], align 8
  call void @ie_begin(ptr @n_ie5)

  ; A. LinesPerBlock checks
  %l0 = call i32 @pbrt_exr_lines_per_block(i32 0)
  %l3 = call i32 @pbrt_exr_lines_per_block(i32 3)
  %l4 = call i32 @pbrt_exr_lines_per_block(i32 4)
  %l5 = call i32 @pbrt_exr_lines_per_block(i32 5)
  %l8 = call i32 @pbrt_exr_lines_per_block(i32 8)
  %l9 = call i32 @pbrt_exr_lines_per_block(i32 9)
  %kl0 = icmp eq i32 %l0, 1
  %kl3 = icmp eq i32 %l3, 16
  %kl4 = icmp eq i32 %l4, 32
  %kl5 = icmp eq i32 %l5, 16
  %kl8 = icmp eq i32 %l8, 32
  %kl9 = icmp eq i32 %l9, 256
  call void @ie_check(i1 %kl0)
  call void @ie_check(i1 %kl3)
  call void @ie_check(i1 %kl4)
  call void @ie_check(i1 %kl5)
  call void @ie_check(i1 %kl8)
  call void @ie_check(i1 %kl9)

  ; B. Huffman >14-bit long codes (len 15,16,17) + RLE
  %ho0 = getelementptr [22 x i16], ptr %huf_out, i64 0, i64 0
  %hok = call i32 @pbrt_exr_huffman_decompress_u16(ptr @c_huf_long, i64 59, ptr %ho0, i64 22)
  %hb = icmp ne i32 %hok, 0
  call void @ie_check(i1 %hb)
  %hcrc = call i32 @lml_crc32(ptr %ho0, i64 44, i32 0)
  %khc = icmp eq i32 %hcrc, -6326581
  call void @ie_check(i1 %khc)

  ; C. 2D Wavelet w16 (mx=65535 >= 16384, odd 7x5)
  %wb0 = getelementptr [35 x i16], ptr %w16_buf, i64 0, i64 0
  call void @llvm.memcpy.p0.p0.i64(ptr %wb0, ptr @c_w16_enc, i64 70, i1 false)
  call void @pbrt_exr_wav2d_decode_inplace(ptr %wb0, i64 0, i32 7, i32 1, i32 5, i32 7, i16 -1)
  %wcrc = call i32 @lml_crc32(ptr %wb0, i64 70, i32 0)
  %kwc = icmp eq i32 %wcrc, -420694961
  call void @ie_check(i1 %kwc)

  ; D. Full PIZ block (7x5, HALF + FLOAT, bitmap+LUT+w14+Huffman+RLE)
  %pt0 = getelementptr [2 x i32], ptr %piz_types, i64 0, i64 0
  %pt1 = getelementptr [2 x i32], ptr %piz_types, i64 0, i64 1
  store i32 1, ptr %pt0, align 4 ; HALF
  store i32 2, ptr %pt1, align 4 ; FLOAT
  %po0 = getelementptr [210 x i8], ptr %piz_out, i64 0, i64 0
  %pok = call i32 @pbrt_exr_piz_decompress(ptr @c_piz_chunk, i64 655, ptr %po0, i64 210, ptr %pt0, i32 2, i32 7, i32 5)
  %pb = icmp ne i32 %pok, 0
  call void @ie_check(i1 %pb)
  %pcrc = call i32 @lml_crc32(ptr %po0, i64 210, i32 0)
  %kpc = icmp eq i32 %pcrc, -1185732735
  call void @ie_check(i1 %kpc)

  ; Also test via unified @pbrt_exr_decompress_block(comp=4)
  %pc0_0 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 0, i32 0
  %pc0_1 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 0, i32 1
  %pc0_2 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 0, i32 2
  %pc1_0 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 1, i32 0
  %pc1_1 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 1, i32 1
  %pc1_2 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 1, i32 2
  store ptr @s_ch_h, ptr %pc0_0, align 8
  store i32 1, ptr %pc0_1, align 4
  store i32 0, ptr %pc0_2, align 4
  store ptr @s_ch_f, ptr %pc1_0, align 8
  store i32 2, ptr %pc1_1, align 4
  store i32 0, ptr %pc1_2, align 4
  %pch0 = getelementptr [2 x %struct.PbrtExrChannelDesc], ptr %piz_ch, i64 0, i64 0
  %pok2 = call i32 @pbrt_exr_decompress_block(i32 4, ptr @c_piz_chunk, i64 655, ptr %po0, i64 210, ptr %pch0, i32 2, i32 7, i32 5)
  %pcrc2 = call i32 @lml_crc32(ptr %po0, i64 210, i32 0)
  %kpb2 = icmp ne i32 %pok2, 0
  %kpc2 = icmp eq i32 %pcrc2, -1185732735
  call void @ie_check(i1 %kpb2)
  call void @ie_check(i1 %kpc2)

  ; E. Full PXR24 block (5x3, UINT + HALF + FLOAT)
  %xt0 = getelementptr [3 x i32], ptr %pxr_types, i64 0, i64 0
  %xt1 = getelementptr [3 x i32], ptr %pxr_types, i64 0, i64 1
  %xt2 = getelementptr [3 x i32], ptr %pxr_types, i64 0, i64 2
  store i32 0, ptr %xt0, align 4 ; UINT
  store i32 1, ptr %xt1, align 4 ; HALF
  store i32 2, ptr %xt2, align 4 ; FLOAT
  %xo0 = getelementptr [150 x i8], ptr %pxr_out, i64 0, i64 0
  %xok = call i32 @pbrt_exr_pxr24_decompress(ptr @c_pxr24_chunk, i64 82, ptr %xo0, i64 150, ptr %xt0, i32 3, i32 5, i32 3)
  %xb = icmp ne i32 %xok, 0
  call void @ie_check(i1 %xb)
  %xcrc = call i32 @lml_crc32(ptr %xo0, i64 150, i32 0)
  %kxc = icmp eq i32 %xcrc, 1896588593
  call void @ie_check(i1 %kxc)

  ; Also test PXR24 via unified @pbrt_exr_decompress_block(comp=5)
  %xc0_0 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 0, i32 0
  %xc0_1 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 0, i32 1
  %xc0_2 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 0, i32 2
  %xc1_0 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 1, i32 0
  %xc1_1 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 1, i32 1
  %xc1_2 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 1, i32 2
  %xc2_0 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 2, i32 0
  %xc2_1 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 2, i32 1
  %xc2_2 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 2, i32 2
  store ptr @s_ch_u, ptr %xc0_0, align 8
  store i32 0, ptr %xc0_1, align 4
  store i32 0, ptr %xc0_2, align 4
  store ptr @s_ch_h, ptr %xc1_0, align 8
  store i32 1, ptr %xc1_1, align 4
  store i32 0, ptr %xc1_2, align 4
  store ptr @s_ch_f, ptr %xc2_0, align 8
  store i32 2, ptr %xc2_1, align 4
  store i32 0, ptr %xc2_2, align 4
  %xch0 = getelementptr [3 x %struct.PbrtExrChannelDesc], ptr %pxr_ch, i64 0, i64 0
  %xok2 = call i32 @pbrt_exr_decompress_block(i32 5, ptr @c_pxr24_chunk, i64 82, ptr %xo0, i64 150, ptr %xch0, i32 3, i32 5, i32 3)
  %xcrc2 = call i32 @lml_crc32(ptr %xo0, i64 150, i32 0)
  %kxb2 = icmp ne i32 %xok2, 0
  %kxc2 = icmp eq i32 %xcrc2, 1896588593
  call void @ie_check(i1 %kxb2)
  call void @ie_check(i1 %kxc2)

  ; F. Corrupt / truncated inputs rejected cleanly
  %e_h1 = call i32 @pbrt_exr_huffman_decompress_u16(ptr @c_huf_long, i64 10, ptr %ho0, i64 22)
  %e_h2 = call i32 @pbrt_exr_huffman_decompress_u16(ptr @c_huf_long, i64 59, ptr %ho0, i64 21) ; wrong dst_count
  %e_p1 = call i32 @pbrt_exr_piz_decompress(ptr @c_piz_chunk, i64 20, ptr %po0, i64 210, ptr %pt0, i32 2, i32 7, i32 5)
  %e_x1 = call i32 @pbrt_exr_pxr24_decompress(ptr @c_pxr24_chunk, i64 10, ptr %xo0, i64 150, ptr %xt0, i32 3, i32 5, i32 3)
  %e_d1 = call i32 @pbrt_exr_decompress_block(i32 8, ptr @c_pxr24_chunk, i64 40, ptr %xo0, i64 150, ptr %xch0, i32 3, i32 5, i32 3)
  %ke_h1 = icmp eq i32 %e_h1, 0
  %ke_h2 = icmp eq i32 %e_h2, 0
  %ke_p1 = icmp eq i32 %e_p1, 0
  %ke_x1 = icmp eq i32 %e_x1, 0
  %ke_d1 = icmp eq i32 %e_d1, 0
  call void @ie_check(i1 %ke_h1)
  call void @ie_check(i1 %ke_h2)
  call void @ie_check(i1 %ke_p1)
  call void @ie_check(i1 %ke_x1)
  call void @ie_check(i1 %ke_d1)

  call void @ie_end()
  ret void
}

; ============================================================================
; 6. Real OpenEXR DWAA File (dwaa-rgba.exr: CSC709 + RLE + zlib UNKNOWN)
; ============================================================================

define internal void @t_exr_dwaa_rgba() nounwind {
entry:
  %flen = alloca i64, align 8
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  call void @ie_begin(ptr @n_ie6)

  %buf = call ptr @pbrt_read_entire_file(ptr @p_dwaa_rgba, ptr %flen)
  %nz = icmp ne ptr %buf, null
  call void @ie_check(i1 %nz)
  br i1 %nz, label %dec, label %done

dec:
  %len = load i64, ptr %flen, align 8
  %ok = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %buf, i64 %len, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  call void @lml_free(ptr %buf)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %verify, label %done

verify:
  %wv = load i32, ptr %w, align 4
  %hv = load i32, ptr %h, align 4
  %cv = load i32, ptr %nch, align 4
  %fv = load i32, ptr %fmt, align 4
  %p = load ptr, ptr %pix, align 8
  %kw = icmp eq i32 %wv, 37
  %kh = icmp eq i32 %hv, 29
  %kc = icmp eq i32 %cv, 5
  %kf = icmp eq i32 %fv, 1 ; Half
  call void @ie_check(i1 %kw)
  call void @ie_check(i1 %kh)
  call void @ie_check(i1 %kc)
  call void @ie_check(i1 %kf)

  ; Bit-exact pixel (0,0) [A, B, G, N.X, R]: 0.25, 0.68115234, 0.70410156, 1.7929688, 0.4987793
  %q0 = getelementptr float, ptr %p, i64 0
  %q1 = getelementptr float, ptr %p, i64 1
  %q2 = getelementptr float, ptr %p, i64 2
  %q3 = getelementptr float, ptr %p, i64 3
  %q4 = getelementptr float, ptr %p, i64 4
  %v0 = load float, ptr %q0, align 4
  %v1 = load float, ptr %q1, align 4
  %v2 = load float, ptr %q2, align 4
  %v3 = load float, ptr %q3, align 4
  %v4 = load float, ptr %q4, align 4
  %k0 = call i1 @ie_f32_bits_eq(float %v0, i32 1048576000)
  %k1 = call i1 @ie_f32_bits_eq(float %v1, i32 1060003840)
  %k2 = call i1 @ie_f32_bits_eq(float %v2, i32 1060388864)
  %k3 = call i1 @ie_f32_bits_eq(float %v3, i32 1072005120)
  %k4 = call i1 @ie_f32_bits_eq(float %v4, i32 1056923648)
  call void @ie_check(i1 %k0)
  call void @ie_check(i1 %k1)
  call void @ie_check(i1 %k2)
  call void @ie_check(i1 %k3)
  call void @ie_check(i1 %k4)

  ; Bit-exact pixel (25,2) -> idx = (2*37 + 25)*5 = 495
  ; Expected: 0.25, 1.2236328, 0.48876953, 0.7348633, 0.123168945
  %r0 = getelementptr float, ptr %p, i64 495
  %r1 = getelementptr float, ptr %p, i64 496
  %r2 = getelementptr float, ptr %p, i64 497
  %r3 = getelementptr float, ptr %p, i64 498
  %r4 = getelementptr float, ptr %p, i64 499
  %u0 = load float, ptr %r0, align 4
  %u1 = load float, ptr %r1, align 4
  %u2 = load float, ptr %r2, align 4
  %u3 = load float, ptr %r3, align 4
  %u4 = load float, ptr %r4, align 4
  %m0 = call i1 @ie_f32_bits_eq(float %u0, i32 1048576000)
  %m1 = call i1 @ie_f32_bits_eq(float %u1, i32 1067229184)
  %m2 = call i1 @ie_f32_bits_eq(float %u2, i32 1056587776)
  %m3 = call i1 @ie_f32_bits_eq(float %u3, i32 1060904960)
  %m4 = call i1 @ie_f32_bits_eq(float %u4, i32 1039941632)
  call void @ie_check(i1 %m0)
  call void @ie_check(i1 %m1)
  call void @ie_check(i1 %m2)
  call void @ie_check(i1 %m3)
  call void @ie_check(i1 %m4)

  ; Full-image CRC32 parity against OpenEXR 3.3.1 (37*29*5*4 = 21460 bytes)
  %crc_da = call i32 @lml_crc32(ptr %p, i64 21460, i32 0)
  %kcrc_da = icmp eq i32 %crc_da, 460560142
  call void @ie_check(i1 %kcrc_da)

  call void @lml_free(ptr %p)
  br label %done

done:
  call void @ie_end()
  ret void
}

; ============================================================================
; 7. Real OpenEXR DWAB Float Y File (dwab-y.exr: HDR + Constant + Zero Blocks)
; ============================================================================

define internal void @t_exr_dwab_y() nounwind {
entry:
  %flen = alloca i64, align 8
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  call void @ie_begin(ptr @n_ie7)

  %buf = call ptr @pbrt_read_entire_file(ptr @p_dwab_y, ptr %flen)
  %nz = icmp ne ptr %buf, null
  call void @ie_check(i1 %nz)
  br i1 %nz, label %dec, label %done

dec:
  %len = load i64, ptr %flen, align 8
  %ok = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %buf, i64 %len, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  call void @lml_free(ptr %buf)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %verify, label %done

verify:
  %wv = load i32, ptr %w, align 4
  %hv = load i32, ptr %h, align 4
  %cv = load i32, ptr %nch, align 4
  %fv = load i32, ptr %fmt, align 4
  %p = load ptr, ptr %pix, align 8
  %kw = icmp eq i32 %wv, 70
  %kh = icmp eq i32 %hv, 40
  %kc = icmp eq i32 %cv, 1
  %kf = icmp eq i32 %fv, 2 ; Float
  call void @ie_check(i1 %kw)
  call void @ie_check(i1 %kh)
  call void @ie_check(i1 %kc)
  call void @ie_check(i1 %kf)

  ; Pixel (0,0) == 0.75 (0x3F400000 = 1061158912)
  %p00 = getelementptr float, ptr %p, i64 0
  %v00 = load float, ptr %p00, align 4
  %k0 = call i1 @ie_f32_bits_eq(float %v00, i32 1061158912)
  call void @ie_check(i1 %k0)

  ; Pixel (29,1) -> idx = 70 + 29 = 99 == 44.25 (0x42310000 = 1110507520)
  %p29 = getelementptr float, ptr %p, i64 99
  %v29 = load float, ptr %p29, align 4
  %k1 = call i1 @ie_f32_bits_eq(float %v29, i32 1110507520)
  call void @ie_check(i1 %k1)

  ; Zero block (40,16) -> idx = 16*70 + 40 = 1160 == 0.0
  %pz = getelementptr float, ptr %p, i64 1160
  %vz = load float, ptr %pz, align 4
  %k2 = fcmp oeq float %vz, 0.0
  call void @ie_check(i1 %k2)

  ; Full-image CRC32 parity against OpenEXR 3.3.1 (70*40*1*4 = 11200 bytes)
  %crc_db = call i32 @lml_crc32(ptr %p, i64 11200, i32 0)
  %kcrc_db = icmp eq i32 %crc_db, 1498764503
  call void @ie_check(i1 %kcrc_db)

  call void @lml_free(ptr %p)
  br label %done

done:
  call void @ie_end()
  ret void
}

; ============================================================================
; 8. Real OpenEXR Tiled 2-Layer DWAA & Multipart DWAB
; ============================================================================

define internal void @t_exr_tiled_multipart() nounwind {
entry:
  %flen = alloca i64, align 8
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  call void @ie_begin(ptr @n_ie8)

  ; A. dwaa-tiled-layers.exr: 45x33, 6 Float channels (diffuse.BGR, specular.BGR), Tiled 16x24
  %b1 = call ptr @pbrt_read_entire_file(ptr @p_dwaa_tiled, ptr %flen)
  %nz1 = icmp ne ptr %b1, null
  call void @ie_check(i1 %nz1)
  br i1 %nz1, label %dec1, label %do_mp

dec1:
  %l1 = load i64, ptr %flen, align 8
  %ok1 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %b1, i64 %l1, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  call void @lml_free(ptr %b1)
  %ob1 = icmp ne i32 %ok1, 0
  call void @ie_check(i1 %ob1)
  br i1 %ob1, label %chk1, label %do_mp

chk1:
  %w1 = load i32, ptr %w, align 4
  %h1 = load i32, ptr %h, align 4
  %c1 = load i32, ptr %nch, align 4
  %p1 = load ptr, ptr %pix, align 8
  %kw1 = icmp eq i32 %w1, 45
  %kh1 = icmp eq i32 %h1, 33
  %kc1 = icmp eq i32 %c1, 6
  call void @ie_check(i1 %kw1)
  call void @ie_check(i1 %kh1)
  call void @ie_check(i1 %kc1)

  ; Pixel (0,0): 0.3322754, 0.7006836, 0.50341797, 1.9013672, 3.6054688, 2.1953125
  %t0 = getelementptr float, ptr %p1, i64 0
  %t1 = getelementptr float, ptr %p1, i64 1
  %t2 = getelementptr float, ptr %p1, i64 2
  %t3 = getelementptr float, ptr %p1, i64 3
  %t4 = getelementptr float, ptr %p1, i64 4
  %t5 = getelementptr float, ptr %p1, i64 5
  %tv0 = load float, ptr %t0, align 4
  %tv1 = load float, ptr %t1, align 4
  %tv2 = load float, ptr %t2, align 4
  %tv3 = load float, ptr %t3, align 4
  %tv4 = load float, ptr %t4, align 4
  %tv5 = load float, ptr %t5, align 4
  %kt0 = call i1 @ie_f32_bits_eq(float %tv0, i32 1051336704)
  %kt1 = call i1 @ie_f32_bits_eq(float %tv1, i32 1060331520)
  %kt2 = call i1 @ie_f32_bits_eq(float %tv2, i32 1057021952)
  %kt3 = call i1 @ie_f32_bits_eq(float %tv3, i32 1072914432)
  %kt4 = call i1 @ie_f32_bits_eq(float %tv4, i32 1080475648)
  %kt5 = call i1 @ie_f32_bits_eq(float %tv5, i32 1074561024)
  call void @ie_check(i1 %kt0)
  call void @ie_check(i1 %kt1)
  call void @ie_check(i1 %kt2)
  call void @ie_check(i1 %kt3)
  call void @ie_check(i1 %kt4)
  call void @ie_check(i1 %kt5)

  ; Pixel (9,2) -> idx = (2*45 + 9)*6 = 594
  ; Expected: 0.5488281, 0.5883789, 0.9086914, 2.5234375, 3.2246094, 4.5390625
  %s0 = getelementptr float, ptr %p1, i64 594
  %s1 = getelementptr float, ptr %p1, i64 595
  %s2 = getelementptr float, ptr %p1, i64 596
  %s3 = getelementptr float, ptr %p1, i64 597
  %s4 = getelementptr float, ptr %p1, i64 598
  %s5 = getelementptr float, ptr %p1, i64 599
  %sv0 = load float, ptr %s0, align 4
  %sv1 = load float, ptr %s1, align 4
  %sv2 = load float, ptr %s2, align 4
  %sv3 = load float, ptr %s3, align 4
  %sv4 = load float, ptr %s4, align 4
  %sv5 = load float, ptr %s5, align 4
  %ks0 = call i1 @ie_f32_bits_eq(float %sv0, i32 1057783808)
  %ks1 = call i1 @ie_f32_bits_eq(float %sv1, i32 1058447360)
  %ks2 = call i1 @ie_f32_bits_eq(float %sv2, i32 1063821312)
  %ks3 = call i1 @ie_f32_bits_eq(float %sv3, i32 1075937280)
  %ks4 = call i1 @ie_f32_bits_eq(float %sv4, i32 1078878208)
  %ks5 = call i1 @ie_f32_bits_eq(float %sv5, i32 1083260928)
  call void @ie_check(i1 %ks0)
  call void @ie_check(i1 %ks1)
  call void @ie_check(i1 %ks2)
  call void @ie_check(i1 %ks3)
  call void @ie_check(i1 %ks4)
  call void @ie_check(i1 %ks5)

  ; Full-image CRC32 parity against OpenEXR 3.3.1 (45*33*6*4 = 35640 bytes)
  %crc_tl = call i32 @lml_crc32(ptr %p1, i64 35640, i32 0)
  %kcrc_tl = icmp eq i32 %crc_tl, 93991408
  call void @ie_check(i1 %kcrc_tl)

  call void @lml_free(ptr %p1)
  br label %do_mp

do_mp:
  ; B. multipart.exr: 300x20, 3 Half channels (B,G,R), Multipart DWAB part 0
  %b2 = call ptr @pbrt_read_entire_file(ptr @p_multipart, ptr %flen)
  %nz2 = icmp ne ptr %b2, null
  call void @ie_check(i1 %nz2)
  br i1 %nz2, label %dec2, label %done

dec2:
  %l2 = load i64, ptr %flen, align 8
  %ok2 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %b2, i64 %l2, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  call void @lml_free(ptr %b2)
  %ob2 = icmp ne i32 %ok2, 0
  call void @ie_check(i1 %ob2)
  br i1 %ob2, label %chk2, label %done

chk2:
  %w2 = load i32, ptr %w, align 4
  %h2 = load i32, ptr %h, align 4
  %c2 = load i32, ptr %nch, align 4
  %p2 = load ptr, ptr %pix, align 8
  %kw2 = icmp eq i32 %w2, 300
  %kh2 = icmp eq i32 %h2, 20
  %kc2 = icmp eq i32 %c2, 3
  call void @ie_check(i1 %kw2)
  call void @ie_check(i1 %kh2)
  call void @ie_check(i1 %kc2)

  ; Pixel (0,0): 0.7182617, 0.3798828, 0.3803711
  %m00 = getelementptr float, ptr %p2, i64 0
  %m01 = getelementptr float, ptr %p2, i64 1
  %m02 = getelementptr float, ptr %p2, i64 2
  %mv0 = load float, ptr %m00, align 4
  %mv1 = load float, ptr %m01, align 4
  %mv2 = load float, ptr %m02, align 4
  %km0 = call i1 @ie_f32_bits_eq(float %mv0, i32 1060626432)
  %km1 = call i1 @ie_f32_bits_eq(float %mv1, i32 1052934144)
  %km2 = call i1 @ie_f32_bits_eq(float %mv2, i32 1052950528)
  call void @ie_check(i1 %km0)
  call void @ie_check(i1 %km1)
  call void @ie_check(i1 %km2)

  ; Pixel (99,0) -> idx = 99*3 = 297: 0.65966797, 0.93066406, 0.5776367
  %m90 = getelementptr float, ptr %p2, i64 297
  %m91 = getelementptr float, ptr %p2, i64 298
  %m92 = getelementptr float, ptr %p2, i64 299
  %nv0 = load float, ptr %m90, align 4
  %nv1 = load float, ptr %m91, align 4
  %nv2 = load float, ptr %m92, align 4
  %kn0 = call i1 @ie_f32_bits_eq(float %nv0, i32 1059643392)
  %kn1 = call i1 @ie_f32_bits_eq(float %nv1, i32 1064189952)
  %kn2 = call i1 @ie_f32_bits_eq(float %nv2, i32 1058267136)
  call void @ie_check(i1 %kn0)
  call void @ie_check(i1 %kn1)
  call void @ie_check(i1 %kn2)

  ; Full-image CRC32 parity against OpenEXR 3.3.1 (300*20*3*4 = 72000 bytes)
  %crc_mp = call i32 @lml_crc32(ptr %p2, i64 72000, i32 0)
  %kcrc_mp = icmp eq i32 %crc_mp, -928452419
  call void @ie_check(i1 %kcrc_mp)

  call void @lml_free(ptr %p2)
  br label %done

done:
  call void @ie_end()
  ret void
}

; ============================================================================
; 9. Official OpenEXRTest PIZ, DWAA v1/v2 & Malformed Fuzz Rejection
; ============================================================================

define internal void @t_exr_check_bad_file(ptr %path) nounwind {
entry:
  %flen = alloca i64, align 8
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %nz = icmp ne ptr %buf, null
  call void @ie_check(i1 %nz)
  br i1 %nz, label %do_dec, label %done
do_dec:
  %len = load i64, ptr %flen, align 8
  %ok = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %buf, i64 %len, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  call void @lml_free(ptr %buf)
  %k0 = icmp eq i32 %ok, 0
  call void @ie_check(i1 %k0)
  br label %done
done:
  ret void
}

define internal void @t_exr_check_good_crc(ptr %path, i32 %exp_w, i32 %exp_h, i32 %exp_c, i32 %exp_crc) nounwind {
entry:
  %flen = alloca i64, align 8
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %nz = icmp ne ptr %buf, null
  call void @ie_check(i1 %nz)
  br i1 %nz, label %do_dec, label %done
do_dec:
  %len = load i64, ptr %flen, align 8
  %ok = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr %buf, i64 %len, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  call void @lml_free(ptr %buf)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %verify, label %done
verify:
  %wv = load i32, ptr %w, align 4
  %hv = load i32, ptr %h, align 4
  %cv = load i32, ptr %nch, align 4
  %p = load ptr, ptr %pix, align 8
  %kw = icmp eq i32 %wv, %exp_w
  %kh = icmp eq i32 %hv, %exp_h
  %kc = icmp eq i32 %cv, %exp_c
  call void @ie_check(i1 %kw)
  call void @ie_check(i1 %kh)
  call void @ie_check(i1 %kc)
  %w64 = sext i32 %wv to i64
  %h64 = sext i32 %hv to i64
  %c64 = sext i32 %cv to i64
  %wh = mul i64 %w64, %h64
  %whc = mul i64 %wh, %c64
  %bytes = shl i64 %whc, 2
  %crc = call i32 @lml_crc32(ptr %p, i64 %bytes, i32 0)
  %kcrc = icmp eq i32 %crc, %exp_crc
  call void @ie_check(i1 %kcrc)
  call void @lml_free(ptr %p)
  br label %done
done:
  ret void
}

define internal void @t_exr_official_piz_dwa_fuzz() nounwind {
entry:
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  call void @ie_begin(ptr @n_ie9)

  ; Real official OpenEXRTest PIZ (1.2 MB, 587x675x4, exact CRC match with comp_none.exr)
  call void @t_exr_check_good_crc(ptr @p_off_piz, i32 587, i32 675, i32 4, i32 -1673981924)
  ; Real official OpenEXRTest DWAA v1 (legacy 25 rules) & v2 (embedded rules) — identical bit-exact output
  call void @t_exr_check_good_crc(ptr @p_off_da1, i32 587, i32 675, i32 4, i32 -1301543937)
  call void @t_exr_check_good_crc(ptr @p_off_da2, i32 587, i32 675, i32 4, i32 -1301543937)

  ; Official malformed/fuzz security test files must all cleanly fail without crashing
  call void @t_exr_check_bad_file(ptr @p_bad_piz1)
  call void @t_exr_check_bad_file(ptr @p_bad_piz2)
  call void @t_exr_check_bad_file(ptr @p_bad_pxr)
  call void @t_exr_check_bad_file(ptr @p_bad_inv)

  ; Null buffer & PXR24 unknown pixel type rejected cleanly
  %enul = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr null, i64 64, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %knul = icmp eq i32 %enul, 0
  call void @ie_check(i1 %knul)

  call void @ie_end()
  ret void
}

; ============================================================================
; 10. Security, Overflow & Edge-Case Hardening Regression Suite
; ============================================================================

define internal void @t_io_ext_security_hardening() nounwind {
entry:
  %grid = alloca %struct.PbrtNanoVDBGrid, align 8
  %flen = alloca i64, align 8
  %emin = alloca float, align 4
  %emax = alloca float, align 4
  %pt = alloca %struct.PbrtPtex, align 8
  %ru = alloca i32, align 4
  %rv = alloca i32, align 4
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  %dwa_bad = alloca [128 x i8], align 8
  %dwa_dst = alloca [128 x i8], align 8
  %dwa_ch = alloca [1 x %struct.PbrtExrChannelDesc], align 8
  %piz_ct = alloca [1 x i32], align 4
  %piz_dst = alloca [32 x i8], align 4
  call void @ie_begin(ptr @n_ie10)

  ; 1. NanoVDB child = INT64_MAX - 736 signed wraparound must return background (0.25), no crash
  %g1 = call ptr @nvdb_make_test_grid(i32 2, i32 1)
  %g2 = call ptr @nvdb_make_test_grid(i32 2, i32 1)
  %ch0_p = getelementptr i8, ptr %g1, i64 808
  store i64 9223372036854775071, ptr %ch0_p, align 1 ; INT64_MAX - 736
  %fb1 = call ptr @nvdb_make_test_file(i16 0, ptr %g1, ptr %g2, ptr %flen)
  %fl1 = load i64, ptr %flen, align 8
  %ok_n1 = call i32 @pbrt_nanovdb_read_mem(ptr %fb1, i64 %fl1, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %fb1)
  %kn1 = icmp ne i32 %ok_n1, 0
  call void @ie_check(i1 %kn1)
  br i1 %kn1, label %chk_nv1, label %nv_zsz

chk_nv1:
  %v_wrap = call float @pbrt_nanovdb_get_value(ptr %grid, i32 0, i32 0, i32 0)
  %kv_wrap = fcmp oeq float %v_wrap, 0.25
  call void @ie_check(i1 %kv_wrap)
  call void @pbrt_nanovdb_free(ptr %grid)
  br label %nv_zsz

nv_zsz:
  ; 2. NanoVDB ZIP zsz = INT64_MAX wraparound cleanly rejected
  %fb2 = call ptr @nvdb_make_test_file(i16 1, ptr %g1, ptr %g2, ptr %flen)
  %fl2 = load i64, ptr %flen, align 8
  %zsz_p = getelementptr i8, ptr %fb2, i64 388
  store i64 9223372036854775807, ptr %zsz_p, align 1 ; INT64_MAX
  %ok_n2 = call i32 @pbrt_nanovdb_read_mem(ptr %fb2, i64 %fl2, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %fb2)
  %kn2 = icmp eq i32 %ok_n2, 0
  call void @ie_check(i1 %kn2)

  ; 3. NanoVDB non-Float grid extrema returns (0.0, 0.0) without reading Float root layout
  %gd = call ptr @nvdb_make_test_grid(i32 2, i32 2) ; Double
  %fb3 = call ptr @nvdb_make_test_file(i16 0, ptr %gd, ptr %g2, ptr %flen)
  %fl3 = load i64, ptr %flen, align 8
  %ok_n3 = call i32 @pbrt_nanovdb_read_mem(ptr %fb3, i64 %fl3, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %fb3)
  call void @lml_free(ptr %gd)
  call void @lml_free(ptr %g1)
  call void @lml_free(ptr %g2)
  %kn3 = icmp ne i32 %ok_n3, 0
  call void @ie_check(i1 %kn3)
  br i1 %kn3, label %chk_nv3, label %ptex_sec

chk_nv3:
  store float 99.0, ptr %emin, align 4
  store float 99.0, ptr %emax, align 4
  call void @pbrt_nanovdb_extrema(ptr %grid, ptr %emin, ptr %emax)
  %e3_0 = load float, ptr %emin, align 4
  %e3_1 = load float, ptr %emax, align 4
  %ke3_0 = fcmp oeq float %e3_0, 0.0
  %ke3_1 = fcmp oeq float %e3_1, 0.0
  call void @ie_check(i1 %ke3_0)
  call void @ie_check(i1 %ke3_1)
  call void @pbrt_nanovdb_free(ptr %grid)
  br label %ptex_sec

ptex_sec:
  ; 4. Ptex negative lmdd/edp_hdr + invalid ulog2=255
  %ok_p1 = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_bad_ext, i64 158, ptr %pt)
  %kp1 = icmp ne i32 %ok_p1, 0
  call void @ie_check(i1 %kp1)
  br i1 %kp1, label %chk_p1, label %exr_sec

chk_p1:
  %rok_bad = call i32 @pbrt_ptex_face_resolution(ptr %pt, i32 0, ptr %ru, ptr %rv)
  %k_rbad = icmp eq i32 %rok_bad, 0
  call void @ie_check(i1 %k_rbad)
  call void @pbrt_ptex_free(ptr %pt)
  br label %exr_sec

exr_sec:
  ; 5. EXR unterminated attr, truncated chlist, INT64_MAX boff, 65536x65536 n_chunks overflow, xSampling=2
  %e1 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_no_nul, i64 32, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %e2 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_trunc_ch, i64 30, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %e3 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_boff_wrap, i64 93, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %e4 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_nchunks_ovf, i64 113, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %p4 = load ptr, ptr %pix, align 8
  %e5 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_xsamp2, i64 48, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %ke1 = icmp eq i32 %e1, 0
  %ke2 = icmp eq i32 %e2, 0
  %ke3 = icmp eq i32 %e3, 0
  %ke4 = icmp eq i32 %e4, 0
  %kp4 = icmp eq ptr %p4, null
  %ke5 = icmp eq i32 %e5, 0
  call void @ie_check(i1 %ke1)
  call void @ie_check(i1 %ke2)
  call void @ie_check(i1 %ke3)
  call void @ie_check(i1 %ke4)
  call void @ie_check(i1 %kp4)
  call void @ie_check(i1 %ke5)

  ; 6. DWA tot_ac & tot_dc shift-wraparound ((1<<62)+1) cleanly rejected
  %db0 = getelementptr [128 x i8], ptr %dwa_bad, i64 0, i64 0
  %dd0 = getelementptr [128 x i8], ptr %dwa_dst, i64 0, i64 0
  call void @llvm.memset.p0.i8.i64(ptr %db0, i8 0, i64 128, i1 false)
  %dh0 = getelementptr i64, ptr %db0, i64 0
  %dh3 = getelementptr i64, ptr %db0, i64 3
  %dh8 = getelementptr i64, ptr %db0, i64 8
  %dh9 = getelementptr i64, ptr %db0, i64 9
  store i64 1, ptr %dh0, align 8
  store i64 32, ptr %dh3, align 8
  store i64 4611686018427387905, ptr %dh8, align 8 ; (1<<62)+1
  %dc_p0 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %dwa_ch, i64 0, i64 0, i32 0
  %dc_p1 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %dwa_ch, i64 0, i64 0, i32 1
  %dc_p2 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %dwa_ch, i64 0, i64 0, i32 2
  store ptr @s_ch_r, ptr %dc_p0, align 8
  store i32 1, ptr %dc_p1, align 4
  store i32 0, ptr %dc_p2, align 4
  %dc0 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %dwa_ch, i64 0, i64 0
  %ed_ac = call i32 @pbrt_exr_dwa_decompress(ptr %db0, i64 120, ptr %dd0, i64 128, ptr %dc0, i32 1, i32 8, i32 8)
  %kd_ac = icmp eq i32 %ed_ac, 0
  call void @ie_check(i1 %kd_ac)

  store i64 0, ptr %dh3, align 8
  store i64 0, ptr %dh8, align 8
  %dh4 = getelementptr i64, ptr %db0, i64 4
  store i64 32, ptr %dh4, align 8
  store i64 4611686018427387905, ptr %dh9, align 8
  %ed_dc = call i32 @pbrt_exr_dwa_decompress(ptr %db0, i64 120, ptr %dd0, i64 128, ptr %dc0, i32 1, i32 8, i32 8)
  %kd_dc = icmp eq i32 %ed_dc, 0
  call void @ie_check(i1 %kd_dc)

  ; 7. DWA v2 >64 rules (66 rules, rule #65 maps "R" -> RLE decoding [0x3c00, 0x3c00])
  %ok_66 = call i32 @pbrt_exr_dwa_decompress(ptr @c_dwa_v2_66r, i64 496, ptr %dd0, i64 4, ptr %dc0, i32 1, i32 2, i32 1)
  %k66_ok = icmp eq i32 %ok_66, 1
  %px0_p = getelementptr i16, ptr %dd0, i64 0
  %px1_p = getelementptr i16, ptr %dd0, i64 1
  %px0 = load i16, ptr %px0_p, align 2
  %px1 = load i16, ptr %px1_p, align 2
  %k66_0 = icmp eq i16 %px0, 15360 ; 0x3C00
  %k66_1 = icmp eq i16 %px1, 15360
  call void @ie_check(i1 %k66_ok)
  call void @ie_check(i1 %k66_0)
  call void @ie_check(i1 %k66_1)

  ; 8. PIZ hufbytes=0 rejected cleanly; real all-zero PIZ block succeeds with all zeros
  %pct0 = getelementptr [1 x i32], ptr %piz_ct, i64 0, i64 0
  store i32 1, ptr %pct0, align 4
  %pd0 = getelementptr [32 x i8], ptr %piz_dst, i64 0, i64 0
  %epz0 = call i32 @pbrt_exr_piz_decompress(ptr @c_piz_zero_bad, i64 8, ptr %pd0, i64 32, ptr %pct0, i32 1, i32 4, i32 4)
  %kpz0 = icmp eq i32 %epz0, 0
  call void @ie_check(i1 %kpz0)
  call void @llvm.memset.p0.i8.i64(ptr %pd0, i8 -86, i64 32, i1 false)
  %epz1 = call i32 @pbrt_exr_piz_decompress(ptr @c_piz_zero_ok, i64 32, ptr %pd0, i64 32, ptr %pct0, i32 1, i32 4, i32 4)
  %kpz1 = icmp eq i32 %epz1, 1
  %pzcrc = call i32 @lml_crc32(ptr %pd0, i64 32, i32 0)
  ; CRC32 of 32 zero bytes == 0x190A55AD = 420107693
  %kpz2 = icmp eq i32 %pzcrc, 420107693
  call void @ie_check(i1 %kpz1)
  call void @ie_check(i1 %kpz2)

  call void @ie_end()
  ret void
}

; ============================================================================
; 11. Ptex Corner Valence & Periodic Border Clamping Parity vs Disney Ptex 2.4
; ============================================================================

define internal void @t_ptex_corner_valence() nounwind {
entry:
  %pt = alloca %struct.PbrtPtex, align 8
  %px = alloca [3 x float], align 4
  call void @ie_begin(ptr @n_ie11)

  %p0 = getelementptr [3 x float], ptr %px, i64 0, i64 0
  %p1 = getelementptr [3 x float], ptr %px, i64 0, i64 1
  %p2 = getelementptr [3 x float], ptr %px, i64 0, i64 2

  %ok = call i32 @pbrt_ptex_open(ptr @p_test_ptx, ptr %pt)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %chk_corners, label %chk_per

chk_corners:
  ; Face 0 corner (0.01, 0.01): exact Disney Ptex 2.4 = (0.227375, 0.412500, 0.528080)
  %e0 = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float f0x3C23D70A, float f0x3C23D70A, i32 0, i32 3, ptr %p0)
  %r0 = load float, ptr %p0, align 4
  %g0 = load float, ptr %p1, align 4
  %b0 = load float, ptr %p2, align 4
  %k00 = call i1 @ie_near(float %r0, float f0x3E68D4FE, float f0x38D1B717)
  %k01 = call i1 @ie_near(float %g0, float f0x3ED33333, float f0x38D1B717)
  %k02 = call i1 @ie_near(float %b0, float f0x3F073040, float f0x38D1B717)
  call void @ie_check(i1 %k00)
  call void @ie_check(i1 %k01)
  call void @ie_check(i1 %k02)

  ; Face 1 corner (0.01, 0.01): exact Disney Ptex 2.4 = (0.427375, 0.412500, 0.587413)
  %e1 = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 1, float f0x3C23D70A, float f0x3C23D70A, i32 0, i32 3, ptr %p0)
  %r1 = load float, ptr %p0, align 4
  %b1 = load float, ptr %p2, align 4
  %k10 = call i1 @ie_near(float %r1, float f0x3EDAD0E5, float f0x38D1B717)
  %k12 = call i1 @ie_near(float %b1, float f0x3F1660B3, float f0x38D1B717)
  call void @ie_check(i1 %k10)
  call void @ie_check(i1 %k12)

  ; Face 2 corner (0.01, 0.01): exact Disney Ptex 2.4 = (0.627375, 0.412500, 0.625345)
  %e2 = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 2, float f0x3C23D70A, float f0x3C23D70A, i32 0, i32 3, ptr %p0)
  %r2 = load float, ptr %p0, align 4
  %b2 = load float, ptr %p2, align 4
  %k20 = call i1 @ie_near(float %r2, float f0x3F209BA6, float f0x38D1B717)
  %k22 = call i1 @ie_near(float %b2, float f0x3F20169C, float f0x38D1B717)
  call void @ie_check(i1 %k20)
  call void @ie_check(i1 %k22)

  ; Face 3 corner (0.01, 0.01): exact Disney Ptex 2.4 = (0.555375, 0.412500, 0.851778)
  %e3 = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 3, float f0x3C23D70A, float f0x3C23D70A, i32 0, i32 3, ptr %p0)
  %r3 = load float, ptr %p0, align 4
  %b3 = load float, ptr %p2, align 4
  %k30 = call i1 @ie_near(float %r3, float f0x3F0E2D0E, float f0x38D1B717)
  %k32 = call i1 @ie_near(float %b3, float f0x3F5A0E1F, float f0x38D1B717)
  call void @ie_check(i1 %k30)
  call void @ie_check(i1 %k32)

  call void @pbrt_ptex_free(ptr %pt)
  br label %chk_per

chk_per:
  ; BorderMode::Periodic on u clamps boundary tap at u=0.01 (matching Disney Ptex mergeL)
  ; On c_ptex_synth face 1 (u_border=Periodic, v_border=Black, tile0=(20/255,40/255), tile1=(50/255..80/255)):
  ; at u=0.01, v=0.25 (inside tile 0 row 0..1), clamped left tap stays 20/255 (NOT wrapped to tile 1!)
  %ok2 = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_synth, i64 301, ptr %pt)
  %ob2 = icmp ne i32 %ok2, 0
  call void @ie_check(i1 %ob2)
  br i1 %ob2, label %do_per, label %done

do_per:
  %ep = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 1, float f0x3C23D70A, float 0.25, i32 0, i32 2, ptr %p0)
  %pv0 = load float, ptr %p0, align 4
  %e20 = fmul float 20.0, f0x3B808081
  %kp0 = call i1 @ie_near(float %pv0, float %e20, float f0x38D1B717)
  call void @ie_check(i1 %kp0)
  call void @pbrt_ptex_free(ptr %pt)
  br label %done

done:
  call void @ie_end()
  ret void
}

; ============================================================================
; 12. Zero-CRT Multithreaded Concurrency Test (Ptex Lazy Load + DWA LUT)
; ============================================================================

define internal void @ie_mt_worker(ptr %arg) nounwind {
entry:
  %px = alloca [3 x float], align 4
  %tid64 = ptrtoint ptr %arg to i64
  %tid = trunc i64 %tid64 to i32
  %p0 = getelementptr [3 x float], ptr %px, i64 0, i64 0
  br label %spin

spin:
  %go = load atomic i32, ptr @g_mt_go acquire, align 4
  %ready = icmp ne i32 %go, 0
  br i1 %ready, label %work_init, label %spin_y
spin_y:
  call void @lml_thread_yield()
  br label %spin

work_init:
  %lh = call i16 @pbrt_exr_dwa_to_linear(i16 15360) ; 0x3c00 -> 0x3c00
  %lh_ok = icmp eq i16 %lh, 15360
  br i1 %lh_ok, label %loop_init, label %rec_err0
rec_err0:
  %oe0 = atomicrmw add ptr @g_mt_errs, i32 1 seq_cst, align 4
  br label %loop_init

loop_init:
  br label %iter_loop

iter_loop:
  %it = phi i32 [ 0, %loop_init ], [ %it1, %iter_next ]
  %it_done = icmp sge i32 %it, 20
  br i1 %it_done, label %fin, label %face_loop

face_loop:
  %fi = phi i32 [ 0, %iter_loop ], [ %fi1, %face_next ]
  %f_done = icmp sge i32 %fi, 4
  br i1 %f_done, label %iter_next, label %face_eval

face_eval:
  %fid0 = add i32 %fi, %tid
  %fid = and i32 %fid0, 3
  %eok = call i32 @pbrt_ptex_eval_bilinear(ptr @g_mt_ptex, i32 %fid, float f0x3C23D70A, float f0x3C23D70A, i32 0, i32 3, ptr %p0)
  %g_v = load float, ptr %p0, align 4
  %is_f0 = icmp eq i32 %fid, 0
  %is_f1 = icmp eq i32 %fid, 1
  %is_f2 = icmp eq i32 %fid, 2
  %ex0 = select i1 %is_f2, float f0x3F209BA6, float f0x3F0E2D0E
  %ex1 = select i1 %is_f1, float f0x3EDAD0E5, float %ex0
  %exp_r = select i1 %is_f0, float f0x3E68D4FE, float %ex1
  %nr = call i1 @ie_near(float %g_v, float %exp_r, float f0x38D1B717)
  %ok_b = icmp ne i32 %eok, 0
  %good = and i1 %ok_b, %nr
  br i1 %good, label %face_next, label %rec_err1

rec_err1:
  %oe1 = atomicrmw add ptr @g_mt_errs, i32 1 seq_cst, align 4
  br label %face_next

face_next:
  %fi1 = add i32 %fi, 1
  br label %face_loop

iter_next:
  %it1 = add i32 %it, 1
  br label %iter_loop

fin:
  ret void
}

define internal void @t_io_ext_multithread() nounwind {
entry:
  %ths = alloca [4 x %struct.PbrtThread], align 8
  call void @ie_begin(ptr @n_ie12)

  store atomic i32 0, ptr @g_mt_errs seq_cst, align 4
  br label %round_loop

round_loop:
  %rd = phi i32 [ 0, %entry ], [ %rd1, %round_next ]
  %rd_done = icmp sge i32 %rd, 4
  br i1 %rd_done, label %chk_mt, label %round_open

round_open:
  %ok = call i32 @pbrt_ptex_open(ptr @p_test_ptx, ptr @g_mt_ptex)
  %ob = icmp ne i32 %ok, 0
  call void @ie_check(i1 %ob)
  br i1 %ob, label %spawn_init, label %round_next

spawn_init:
  store atomic i32 0, ptr @g_mt_go release, align 4
  br label %sp_loop

sp_loop:
  %si = phi i32 [ 0, %spawn_init ], [ %si1, %sp_loop ]
  %si64 = sext i32 %si to i64
  %tp = getelementptr [4 x %struct.PbrtThread], ptr %ths, i64 0, i64 %si64
  %arg = inttoptr i64 %si64 to ptr
  %sp_ok = call i32 @lml_thread_spawn(ptr %tp, ptr @ie_mt_worker, ptr %arg, i64 262144)
  %ks = icmp ne i32 %sp_ok, 0
  call void @ie_check(i1 %ks)
  %si1 = add i32 %si, 1
  %sm = icmp slt i32 %si1, 4
  br i1 %sm, label %sp_loop, label %release_go

release_go:
  store atomic i32 1, ptr @g_mt_go release, align 4
  br label %jn_loop

jn_loop:
  %ji = phi i32 [ 0, %release_go ], [ %ji1, %jn_loop ]
  %ji64 = sext i32 %ji to i64
  %jp = getelementptr [4 x %struct.PbrtThread], ptr %ths, i64 0, i64 %ji64
  call void @lml_thread_join(ptr %jp)
  %ji1 = add i32 %ji, 1
  %jm = icmp slt i32 %ji1, 4
  br i1 %jm, label %jn_loop, label %round_free

round_free:
  call void @pbrt_ptex_free(ptr @g_mt_ptex)
  br label %round_next

round_next:
  %rd1 = add i32 %rd, 1
  br label %round_loop

chk_mt:
  %errs = load atomic i32, ptr @g_mt_errs acquire, align 4
  %k_mt = icmp eq i32 %errs, 0
  call void @ie_check(i1 %k_mt)
  call void @ie_end()
  ret void
}

; ============================================================================
; 13. Domain 1 Regressions: pbrt_exr_decode (DWA pLinear/boff/xsamp2/deep/B44),
;     NanoVDB Pre-Check Bomb/child_off<672/NaN, Ptex Caps/Black+nbconst/NaN
; ============================================================================

define internal void @t_io_ext_d1_regressions() nounwind {
entry:
  %flen = alloca i64, align 8
  %im = alloca %struct.PbrtImage, align 8
  %w = alloca i32, align 4
  %h = alloca i32, align 4
  %nch = alloca i32, align 4
  %fmt = alloca i32, align 4
  %pix = alloca ptr, align 8
  %ch_d = alloca [1 x %struct.PbrtExrChannelDesc], align 8
  %blk_src = alloca [4 x i8], align 4
  %blk_dst = alloca [4 x i8], align 4
  %grid = alloca %struct.PbrtNanoVDBGrid, align 8
  %pt = alloca %struct.PbrtPtex, align 8
  %px = alloca [3 x float], align 4
  call void @ie_begin(ptr @n_ie13)

  ; 1. @pbrt_exr_decode on dwab-y.exr must preserve pLinear (pixel (29,1) == 44.25, NOT 2.72!) (D1-H1)
  %dbuf = call ptr @pbrt_read_entire_file(ptr @p_dwab_y, ptr %flen)
  %dnz = icmp ne ptr %dbuf, null
  call void @ie_check(i1 %dnz)
  br i1 %dnz, label %dec_dwab, label %exr_sec_direct

dec_dwab:
  %dlen = load i64, ptr %flen, align 8
  %dok = call i32 @pbrt_exr_decode(ptr %dbuf, i64 %dlen, ptr %im)
  call void @lml_free(ptr %dbuf)
  %dob = icmp ne i32 %dok, 0
  call void @ie_check(i1 %dob)
  br i1 %dob, label %chk_dwab, label %exr_sec_direct

chk_dwab:
  %iw_p = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 0
  %ih_p = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 1
  %ic_p = getelementptr %struct.PbrtImage, ptr %im, i64 0, i32 2
  %iw = load i32, ptr %iw_p, align 4
  %ih = load i32, ptr %ih_p, align 4
  %ic = load i32, ptr %ic_p, align 4
  %kiw = icmp eq i32 %iw, 70
  %kih = icmp eq i32 %ih, 40
  %kic = icmp eq i32 %ic, 1
  call void @ie_check(i1 %kiw)
  call void @ie_check(i1 %kih)
  call void @ie_check(i1 %kic)
  %p00 = call float @lml_img_get_channel(ptr %im, i32 0, i32 0, i32 0, i32 1)
  %p29 = call float @lml_img_get_channel(ptr %im, i32 29, i32 1, i32 0, i32 1)
  %k00 = call i1 @ie_f32_bits_eq(float %p00, i32 1061158912) ; 0.75
  %k29 = call i1 @ie_f32_bits_eq(float %p29, i32 1110507520) ; 44.25
  call void @ie_check(i1 %k00)
  call void @ie_check(i1 %k29)
  call void @lml_img_free(ptr %im)
  br label %exr_sec_direct

exr_sec_direct:
  ; 2. @pbrt_exr_decode directly on @c_exr_boff_wrap (D1-C1) & @c_exr_xsamp2 (D1-H1)
  %r_bw = call i32 @pbrt_exr_decode(ptr @c_exr_boff_wrap, i64 93, ptr %im)
  %r_xs = call i32 @pbrt_exr_decode(ptr @c_exr_xsamp2, i64 48, ptr %im)
  %k_bw = icmp eq i32 %r_bw, 0
  %k_xs = icmp eq i32 %r_xs, 0
  call void @ie_check(i1 %k_bw)
  call void @ie_check(i1 %k_xs)

  ; 3. Unsupported compression IDs (D1-H6) & deep EXR rejection (D1-H7)
  %lpb6 = call i32 @pbrt_exr_lines_per_block(i32 6)
  %lpb99 = call i32 @pbrt_exr_lines_per_block(i32 99)
  %lpb9 = call i32 @pbrt_exr_lines_per_block(i32 9)
  %kl6 = icmp eq i32 %lpb6, 0
  %kl99 = icmp eq i32 %lpb99, 0
  %kl9 = icmp eq i32 %lpb9, 256
  call void @ie_check(i1 %kl6)
  call void @ie_check(i1 %kl99)
  call void @ie_check(i1 %kl9)

  %cd0 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %ch_d, i64 0, i64 0, i32 0
  %cd1 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %ch_d, i64 0, i64 0, i32 1
  %cd2 = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %ch_d, i64 0, i64 0, i32 2
  store ptr @s_ch_r, ptr %cd0, align 8
  store i32 1, ptr %cd1, align 4
  store i32 0, ptr %cd2, align 4
  %bs0 = getelementptr [4 x i8], ptr %blk_src, i64 0, i64 0
  %bd0 = getelementptr [4 x i8], ptr %blk_dst, i64 0, i64 0
  store [4 x i8] zeroinitializer, ptr %blk_src, align 4
  %cdp = getelementptr [1 x %struct.PbrtExrChannelDesc], ptr %ch_d, i64 0, i64 0
  %r_b44 = call i32 @pbrt_exr_decompress_block(i32 6, ptr %bs0, i64 4, ptr %bd0, i64 4, ptr %cdp, i32 1, i32 2, i32 1)
  %k_b44 = icmp eq i32 %r_b44, 0
  call void @ie_check(i1 %k_b44)

  %r_dsp1 = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_deep_sp, i64 132, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %r_dsp2 = call i32 @pbrt_exr_decode(ptr @c_exr_deep_sp, i64 132, ptr %im)
  %r_dmp = call i32 @pbrt_exr_decode_interleaved_f32_alloc(ptr @c_exr_mp_deep, i64 165, ptr %w, ptr %h, ptr %nch, ptr %fmt, ptr %pix)
  %k_dsp1 = icmp eq i32 %r_dsp1, 0
  %k_dsp2 = icmp eq i32 %r_dsp2, 0
  %k_dmp = icmp eq i32 %r_dmp, 0
  call void @ie_check(i1 %k_dsp1)
  call void @ie_check(i1 %k_dsp2)
  call void @ie_check(i1 %k_dmp)

  ; 4. NanoVDB pre-check bomb (codec=0, f_gsz=1GiB, f_fsz=16) rejected before alloc (D1-H16)
  %g1 = call ptr @nvdb_make_test_grid(i32 2, i32 1)
  %g2 = call ptr @nvdb_make_test_grid(i32 2, i32 1)
  %fb_bomb = call ptr @nvdb_make_test_file(i16 0, ptr %g1, ptr %g2, ptr %flen)
  %b_gsz_p = getelementptr i8, ptr %fb_bomb, i64 16
  %b_fsz_p = getelementptr i8, ptr %fb_bomb, i64 24
  store i64 1073741824, ptr %b_gsz_p, align 1 ; 1 GiB
  store i64 16, ptr %b_fsz_p, align 1
  %r_bomb = call i32 @pbrt_nanovdb_read_mem(ptr %fb_bomb, i64 420, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %fb_bomb)
  %k_bomb = icmp eq i32 %r_bomb, 0
  call void @ie_check(i1 %k_bomb)

  ; 5. NanoVDB child_off < 672 (D1-L6) & NaN/huge trilinear sample (D1-M10)
  %ch0_low = getelementptr i8, ptr %g1, i64 808
  store i64 -600, ptr %ch0_low, align 1 ; 736 - 600 = 136 < 672
  %fb_low = call ptr @nvdb_make_test_file(i16 0, ptr %g1, ptr %g2, ptr %flen)
  %fl_low = load i64, ptr %flen, align 8
  %r_low = call i32 @pbrt_nanovdb_read_mem(ptr %fb_low, i64 %fl_low, ptr @s_temp, ptr %grid)
  call void @lml_free(ptr %fb_low)
  call void @lml_free(ptr %g1)
  call void @lml_free(ptr %g2)
  %k_low = icmp ne i32 %r_low, 0
  call void @ie_check(i1 %k_low)
  br i1 %k_low, label %chk_nv_low, label %ptex_d1

chk_nv_low:
  ; child_off < 672 safely falls back to background 0.25
  %v_low = call float @pbrt_nanovdb_get_value(ptr %grid, i32 0, i32 0, i32 0)
  %kv_low = fcmp oeq float %v_low, 0.25
  call void @ie_check(i1 %kv_low)
  ; NaN & huge (> 2^31) trilinear coordinates safely return background 0.25
  %qnan = bitcast i32 2143289344 to float
  %p_nan = call %struct.Vec3f @pbrt_vec3_make(float %qnan, float 0.0, float 0.0)
  %v_nan = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %p_nan)
  %kv_nan = fcmp oeq float %v_nan, 0.25
  call void @ie_check(i1 %kv_nan)
  %p_big = call %struct.Vec3f @pbrt_vec3_make(float f0x60AD78EC, float 0.0, float 0.0) ; 1e20
  %v_big = call float @pbrt_nanovdb_sample_trilinear_index(ptr %grid, %struct.Vec3f %p_big)
  %kv_big = fcmp oeq float %v_big, 0.25
  call void @ie_check(i1 %kv_big)
  call void @pbrt_nanovdb_free(ptr %grid)
  br label %ptex_d1

ptex_d1:
  ; 6. Ptex conservative caps (nchans=65, nfaces=20M rejected) (D1-H14)
  %rp_ch = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_cap_ch, i64 104, ptr %pt)
  %rp_nf = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_cap_nf, i64 104, ptr %pt)
  %kp_ch = icmp eq i32 %rp_ch, 0
  %kp_nf = icmp eq i32 %rp_nf, 0
  call void @ie_check(i1 %kp_ch)
  call void @ie_check(i1 %kp_nf)

  ; 7. Ptex BorderMode::Black + flag_nbconstant (D1-M9) & NaN UV zero-fill (D1-H15/M9)
  %rp_bn = call i32 @pbrt_ptex_open_mem(ptr @c_ptex_black_nbconst, i64 162, ptr %pt)
  %kp_bn = icmp ne i32 %rp_bn, 0
  call void @ie_check(i1 %kp_bn)
  br i1 %kp_bn, label %chk_pt_bn, label %done

chk_pt_bn:
  %px0 = getelementptr [3 x float], ptr %px, i64 0, i64 0
  ; Inside [0,1] -> constant value 0.5
  %e_in = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float 0.5, float 0.5, i32 0, i32 1, ptr %px0)
  %v_in = load float, ptr %px0, align 4
  %ke_in = icmp ne i32 %e_in, 0
  %kv_in = call i1 @ie_near(float %v_in, float 0.5, float f0x38D1B717)
  call void @ie_check(i1 %ke_in)
  call void @ie_check(i1 %kv_in)
  ; Outside v_border=Black at v=-0.5 and v=-1.5 -> MUST be 0.0 (NOT bypassed to 0.5 by flag_nbconstant!)
  store float 99.0, ptr %px0, align 4
  %e_out1 = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float 0.5, float -0.5, i32 0, i32 1, ptr %px0)
  %v_out1 = load float, ptr %px0, align 4
  %ke_o1 = icmp ne i32 %e_out1, 0
  %kv_o1 = fcmp oeq float %v_out1, 0.0
  call void @ie_check(i1 %ke_o1)
  call void @ie_check(i1 %kv_o1)
  store float 99.0, ptr %px0, align 4
  %e_out2 = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float 0.5, float -1.5, i32 0, i32 1, ptr %px0)
  %v_out2 = load float, ptr %px0, align 4
  %ke_o2 = icmp ne i32 %e_out2, 0
  %kv_o2 = fcmp oeq float %v_out2, 0.0
  call void @ie_check(i1 %ke_o2)
  call void @ie_check(i1 %kv_o2)

  ; NaN UV must return 0 AND zero-fill out_floats (D1-H15 / D1-M9)
  %qnan2 = bitcast i32 2143289344 to float
  store float 77.0, ptr %px0, align 4
  %e_nb = call i32 @pbrt_ptex_eval_bilinear(ptr %pt, i32 0, float %qnan2, float 0.5, i32 0, i32 1, ptr %px0)
  %v_nb = load float, ptr %px0, align 4
  %ke_nb = icmp eq i32 %e_nb, 0
  %kv_nb = fcmp oeq float %v_nb, 0.0
  call void @ie_check(i1 %ke_nb)
  call void @ie_check(i1 %kv_nb)
  store float 77.0, ptr %px0, align 4
  %e_np = call i32 @pbrt_ptex_eval_point(ptr %pt, i32 0, float %qnan2, float 0.5, i32 0, i32 1, ptr %px0)
  %v_np = load float, ptr %px0, align 4
  %ke_np = icmp eq i32 %e_np, 0
  %kv_np = fcmp oeq float %v_np, 0.0
  call void @ie_check(i1 %ke_np)
  call void @ie_check(i1 %kv_np)

  call void @pbrt_ptex_free(ptr %pt)
  br label %done

done:
  call void @ie_end()
  ret void
}

define dso_local void @test_io_ext_all() nounwind {
entry:
  call void @t_ptex_real()
  call void @t_ptex_synth()
  call void @t_nanovdb()
  call void @t_dwa_lut()
  call void @t_exr_piz_pxr24()
  call void @t_exr_dwaa_rgba()
  call void @t_exr_dwab_y()
  call void @t_exr_tiled_multipart()
  call void @t_exr_official_piz_dwa_fuzz()
  call void @t_io_ext_security_hardening()
  call void @t_ptex_corner_valence()
  call void @t_io_ext_multithread()
  call void @t_io_ext_d1_regressions()
  ret void
}
