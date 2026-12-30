use abi.records as rec
use common.arithmetic as dd
use common.errors as ep
use common.exponential as ex
use common.hyperbolic as hyp
use common.inverse as inv
use common.logarithm as lg
use common.power as pw
use common.trig as tr
use std.native as mem

// Package and compiler intrinsics. The caller owns memory passed by address.
pub extern fn ceil_f64(arg0: f64) -> f64 = "llvm.ceil.f64"

pub extern fn copysign_f64(arg0: f64, arg1: f64) -> f64 = "llvm.copysign.f64"

pub extern fn copysign_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.copysign.v4f64"

pub extern fn ctlz_i32(arg0: i32, arg1: bool) -> i32 = "llvm.ctlz.i32"

pub extern fn ctpop_i8(arg0: u8) -> u8 = "llvm.ctpop.i8"

pub extern fn cttz_i64(arg0: i64, arg1: bool) -> i64 = "llvm.cttz.i64"

pub extern fn cttz_i8(arg0: u8, arg1: bool) -> u8 = "llvm.cttz.i8"

pub extern fn fabs_f32(arg0: f32) -> f32 = "llvm.fabs.f32"

pub extern fn fabs_f64(arg0: f64) -> f64 = "llvm.fabs.f64"

pub extern fn fabs_v2f64(arg0: vector<rec.F64x2>) -> vector<rec.F64x2> = "llvm.fabs.v2f64"

pub extern fn fabs_v4f64(arg0: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.fabs.v4f64"

pub extern fn floor_f32(arg0: f32) -> f32 = "llvm.floor.f32"

pub extern fn floor_f64(arg0: f64) -> f64 = "llvm.floor.f64"

pub extern fn floor_v4f32(arg0: vector<rec.F32x4>) -> vector<rec.F32x4> = "llvm.floor.v4f32"

pub extern fn floor_v4f64(arg0: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.floor.v4f64"

pub extern fn fma_f32(arg0: f32, arg1: f32, arg2: f32) -> f32 = "llvm.fma.f32"

pub extern fn fma_f64(arg0: f64, arg1: f64, arg2: f64) -> f64 = "llvm.fma.f64"

pub extern fn fma_v4f32(arg0: vector<rec.F32x4>, arg1: vector<rec.F32x4>, arg2: vector<rec.F32x4>) -> vector<rec.F32x4> = "llvm.fma.v4f32"

pub extern fn fma_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>, arg2: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.fma.v4f64"

pub extern fn fma_v8f64(arg0: vector<rec.F64x8>, arg1: vector<rec.F64x8>, arg2: vector<rec.F64x8>) -> vector<rec.F64x8> = "llvm.fma.v8f64"

pub extern fn fmuladd_f64(arg0: f64, arg1: f64, arg2: f64) -> f64 = "llvm.fmuladd.f64"

pub extern fn fmuladd_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>, arg2: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.fmuladd.v4f64"

pub extern fn fmuladd_v8f64(arg0: vector<rec.F64x8>, arg1: vector<rec.F64x8>, arg2: vector<rec.F64x8>) -> vector<rec.F64x8> = "llvm.fmuladd.v8f64"

pub extern fn maximumnum_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.maximumnum.v4f64"

pub extern fn maxnum_f64(arg0: f64, arg1: f64) -> f64 = "llvm.maxnum.f64"

pub extern fn maxnum_v2f64(arg0: vector<rec.F64x2>, arg1: vector<rec.F64x2>) -> vector<rec.F64x2> = "llvm.maxnum.v2f64"

pub extern fn maxnum_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.maxnum.v4f64"

pub extern fn minimumnum_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.minimumnum.v4f64"

pub extern fn minnum_f64(arg0: f64, arg1: f64) -> f64 = "llvm.minnum.f64"

pub extern fn minnum_v2f64(arg0: vector<rec.F64x2>, arg1: vector<rec.F64x2>) -> vector<rec.F64x2> = "llvm.minnum.v2f64"

pub extern fn minnum_v4f64(arg0: vector<rec.F64x4>, arg1: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.minnum.v4f64"

pub extern fn roundeven_f64(arg0: f64) -> f64 = "llvm.roundeven.f64"

pub extern fn smax_i32(arg0: i32, arg1: i32) -> i32 = "llvm.smax.i32"

pub extern fn smin_i32(arg0: i32, arg1: i32) -> i32 = "llvm.smin.i32"

pub extern fn sqrt_f64(arg0: f64) -> f64 = "llvm.sqrt.f64"

pub extern fn sqrt_v2f64(arg0: vector<rec.F64x2>) -> vector<rec.F64x2> = "llvm.sqrt.v2f64"

pub extern fn sqrt_v4f64(arg0: vector<rec.F64x4>) -> vector<rec.F64x4> = "llvm.sqrt.v4f64"

pub extern fn trunc_f64(arg0: f64) -> f64 = "llvm.trunc.f64"

pub extern fn umin_i64(arg0: i64, arg1: i64) -> i64 = "llvm.umin.i64"

pub extern fn vector_reduce_fmax_v4f64(arg0: vector<rec.F64x4>) -> f64 = "llvm.vector.reduce.fmax.v4f64"

pub extern fn vector_reduce_fmin_v4f64(arg0: vector<rec.F64x4>) -> f64 = "llvm.vector.reduce.fmin.v4f64"

pub extern fn lml_aces_filmic_fit_f64(arg0: f64) -> f64

pub extern fn lml_add_then_next_down_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_add_then_next_up_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_adler32(arg0: ptr, arg1: i64) -> i32

pub extern fn lml_alloc(arg0: i64) -> ptr

pub extern fn lml_alloc_zero(arg0: i64) -> ptr

pub extern fn lml_alloc_zero_with_hugepage_hint(arg0: i64) -> ptr

pub extern fn lml_arena_alloc(arg0: ptr, arg1: i64, arg2: i64) -> ptr

pub extern fn lml_arena_alloc_zero(arg0: ptr, arg1: i64, arg2: i64) -> ptr

pub extern fn lml_arena_free(arg0: ptr)

pub extern fn lml_arena_init(arg0: ptr, arg1: i64)

pub extern fn lml_arena_reset(arg0: ptr)

pub extern fn lml_balance_heuristic_f64(arg0: i32, arg1: f64, arg2: i32, arg3: f64) -> f64

pub extern fn lml_bilinear_pdf_f64(arg0: rec.Vec2f, arg1: ptr) -> f64

pub extern fn lml_bluenoise_unorm_f64(arg0: ptr, arg1: i32, arg2: i32, arg3: i32) -> f64

pub extern fn lml_bounds3_empty_f64() -> rec.Bounds3f

pub extern fn lml_bounds3_intersects_ray_f64(arg0: ptr, arg1: rec.Vec3f, arg2: rec.Vec3f, arg3: f64, arg4: i32) -> i32

pub extern fn lml_bounds3_longest_axis_f64(arg0: rec.Bounds3f) -> i32

pub extern fn lml_bounds3_surface_area_f64(arg0: rec.Bounds3f) -> f64

pub extern fn lml_bounds3_union_box_f64(arg0: rec.Bounds3f, arg1: rec.Bounds3f) -> rec.Bounds3f

pub extern fn lml_bounds3_union_pt_f64(arg0: rec.Bounds3f, arg1: rec.Vec3f) -> rec.Bounds3f

pub extern fn lml_buf_free(arg0: ptr)

pub extern fn lml_buf_init(arg0: ptr)

pub extern fn lml_buf_push_bytes(arg0: ptr, arg1: ptr, arg2: i32) -> i32

pub extern fn lml_buf_push_cstr(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_buf_push_u8(arg0: ptr, arg1: u8) -> i32

pub extern fn lml_ceil(arg0: f64) -> f64

pub extern fn lml_color_identify(arg0: ptr) -> i32

pub extern fn lml_color_matrices_f64(arg0: rec.Vec3f, arg1: rec.Vec3f, arg2: rec.Vec3f, arg3: rec.Vec3f, arg4: ptr, arg5: ptr) -> i32

pub extern fn lml_cosine_hemisphere_pdf_f64(arg0: f64) -> f64

pub extern fn lml_crc32(arg0: ptr, arg1: i64, arg2: i32) -> i32

pub extern fn lml_dclamp(arg0: f64, arg1: f64, arg2: f64) -> f64

pub extern fn lml_div_then_next_down_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_div_then_next_up_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_encode_morton2(arg0: i32, arg1: i32) -> i64

pub extern fn lml_eval_cubic_bezier_f64(arg0: ptr, arg1: f64, arg2: ptr) -> rec.Vec3f

pub extern fn lml_exit(arg0: i32)

pub extern fn lml_exp4f_approx(arg0: vector<rec.F32x4>) -> vector<rec.F32x4>

pub extern fn lml_expf_approx(arg0: f32) -> f32

pub extern fn lml_exr_decode(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_exr_decode_interleaved_f32_alloc(arg0: ptr, arg1: i64, arg2: ptr, arg3: ptr, arg4: ptr, arg5: ptr, arg6: ptr) -> i32

pub extern fn lml_exr_decode_with_metadata(arg0: ptr, arg1: i64, arg2: ptr, arg3: ptr) -> i32

pub extern fn lml_exr_decompress_block(arg0: i32, arg1: ptr, arg2: i64, arg3: ptr, arg4: i64, arg5: ptr, arg6: i32, arg7: i32, arg8: i32) -> i32

pub extern fn lml_exr_dwa_decompress(arg0: ptr, arg1: i64, arg2: ptr, arg3: i64, arg4: ptr, arg5: i32, arg6: i32, arg7: i32) -> i32

pub extern fn lml_exr_dwa_idct8x8_inplace(arg0: ptr, arg1: i32)

pub extern fn lml_exr_dwa_to_linear(arg0: i16) -> i16

pub extern fn lml_exr_encode(arg0: ptr, arg1: ptr, arg2: ptr) -> i32

pub extern fn lml_exr_encode_with_metadata(arg0: ptr, arg1: i32, arg2: ptr, arg3: ptr, arg4: ptr) -> i32

pub extern fn lml_exr_encode_with_transforms(img: ptr, compression: i32, metadata: ptr, camera: ptr, ndc: ptr, out_buf: ptr, out_len: ptr) -> i32

pub extern fn lml_exr_huffman_decompress_u16(arg0: ptr, arg1: i64, arg2: ptr, arg3: i64) -> i32

pub extern fn lml_exr_lines_per_block(arg0: i32) -> i32

pub extern fn lml_exr_piz_decompress(arg0: ptr, arg1: i64, arg2: ptr, arg3: i64, arg4: ptr, arg5: i32, arg6: i32, arg7: i32) -> i32

pub extern fn lml_exr_pxr24_decompress(arg0: ptr, arg1: i64, arg2: ptr, arg3: i64, arg4: ptr, arg5: i32, arg6: i32, arg7: i32) -> i32

pub extern fn lml_exr_set_default_render_time_sec(arg0: f32)

pub extern fn lml_exr_set_global_parallel_hooks(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_exr_wav2d_decode_inplace(arg0: ptr, arg1: i64, arg2: i32, arg3: i32, arg4: i32, arg5: i32, arg6: i16)

pub extern fn lml_f32_to_half(arg0: f32) -> i16

pub extern fn lml_fast_owen_scramble(arg0: i32, arg1: i32) -> i32

pub extern fn lml_find_interval_f64(arg0: i32, arg1: ptr, arg2: f64) -> i32

pub extern fn lml_fmt_f64(arg0: ptr, arg1: f64, arg2: i32)

pub extern fn lml_fmt_i64(arg0: ptr, arg1: i64)

pub extern fn lml_frame_from_unit_z_f64(arg0: rec.Vec3f) -> rec.Frame

pub extern fn lml_frame_to_local_f64(arg0: rec.Frame, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_free(arg0: ptr)

pub extern fn lml_frexpf(arg0: f32, arg1: ptr) -> f32

pub extern fn lml_fs_close(arg0: i64) -> i32

pub extern fn lml_fs_exists(arg0: ptr) -> i32
pub extern fn lml_fs_stat(path: ptr, follow: i32, info: ptr, os_error: ptr) -> i32
pub extern fn lml_path_is_absolute(path: ptr) -> i32

pub extern fn lml_fs_mkdir_p(arg0: ptr, arg1: i32) -> i32

pub extern fn lml_fs_open(arg0: ptr, arg1: i32, arg2: i32) -> i64

pub extern fn lml_fs_read(arg0: i64, arg1: ptr, arg2: i64) -> i64

pub extern fn lml_fs_read_file_alloc(arg0: ptr, arg1: ptr) -> ptr

pub extern fn lml_fs_remove(arg0: ptr) -> i32

pub extern fn lml_fs_seek(arg0: i64, arg1: i64, arg2: i32) -> i64

pub extern fn lml_fs_write(arg0: i64, arg1: ptr, arg2: i64) -> i64

pub extern fn lml_fs_write_file_direct_status(arg0: ptr, arg1: ptr, arg2: i64) -> i32

pub extern fn lml_get_pmj02bn_sample_f64(arg0: ptr, arg1: i32, arg2: i32) -> rec.Vec2f

pub extern fn lml_gzip_decompress_capped_alloc(arg0: ptr, arg1: i64, arg2: i64, arg3: ptr, arg4: ptr) -> i32

pub extern fn lml_half_to_f32(arg0: i16) -> f32

pub extern fn lml_halton_lut_init()

pub extern fn lml_halton_scrambled_radical_inverse_f64(arg0: i32, arg1: i64, arg2: i32) -> f64

pub extern fn lml_halton_scrambled_radical_inverse_preinitialized_f64(arg0: i32, arg1: i64, arg2: i32) -> f64

pub extern fn lml_hash_f32(arg0: f32, arg1: i64) -> i64

pub extern fn lml_hash_f64(arg0: f64, arg1: i64) -> i64

pub extern fn lml_hash_u64(arg0: i64, arg1: i64) -> i64

pub extern fn lml_hdr_decode(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_hypot(arg0: f64, arg1: f64) -> f64

pub extern fn lml_img_bilerp_channel_f64(arg0: ptr, arg1: f64, arg2: f64, arg3: i32, arg4: i32) -> f64

pub extern fn lml_img_bilerp_rgb_f64(arg0: ptr, arg1: f64, arg2: f64, arg3: i32) -> rec.F64F64F64Result

pub extern fn lml_img_convert_format(arg0: ptr, arg1: i32, arg2: i32, arg3: ptr) -> i32

pub extern fn lml_img_decode_with_flags(arg0: ptr, arg1: i64, arg2: ptr, arg3: i32) -> i32

pub extern fn lml_img_encode(arg0: ptr, arg1: i32, arg2: ptr, arg3: ptr) -> i32

pub extern fn lml_img_free(arg0: ptr)

pub extern fn lml_img_get_channel(arg0: ptr, arg1: i32, arg2: i32, arg3: i32, arg4: i32) -> f32

pub extern fn lml_img_init(arg0: ptr, arg1: i32, arg2: i32, arg3: i32, arg4: i32, arg5: i32) -> i32

pub extern fn lml_img_remap_coords(arg0: i32, arg1: i32, arg2: i32, arg3: i32, arg4: i32, arg5: ptr, arg6: ptr) -> i32

pub extern fn lml_img_set_channel(arg0: ptr, arg1: i32, arg2: i32, arg3: i32, arg4: f32)

pub extern fn lml_img_validate(arg0: ptr) -> i32

pub extern fn lml_imgproc_set_global_parallel_hooks(arg0: ptr, arg1: ptr)

pub extern fn lml_interval_add_f64(arg0: rec.Interval, arg1: rec.Interval) -> rec.Interval

pub extern fn lml_interval_from_error_f64(arg0: f64, arg1: f64) -> rec.Interval

pub extern fn lml_interval_mul_f64(arg0: rec.Interval, arg1: rec.Interval) -> rec.Interval

pub extern fn lml_interval_sub_f64(arg0: rec.Interval, arg1: rec.Interval) -> rec.Interval

pub extern fn lml_invert_bilinear_sample_f64(arg0: rec.Vec2f, arg1: ptr) -> rec.Vec2f

pub extern fn lml_invert_linear_sample_f64(arg0: f64, arg1: f64, arg2: f64) -> f64

pub extern fn lml_ipv4_parse_endpoint(arg0: ptr, arg1: ptr, arg2: ptr) -> i32

pub extern fn lml_linear_pdf_f64(arg0: f64, arg1: f64, arg2: f64) -> f64

pub extern fn lml_linear_to_srgb(arg0: f32) -> f32

pub extern fn lml_mat3_identity_f64(arg0: ptr)

pub extern fn lml_mat3_invert_compensated_f64(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_mat3_mul_compensated_f64(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_mat3_mul_vec3_f64(arg0: ptr, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_mat4_apply_point_f64(arg0: ptr, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_mat4_identity_f64(arg0: ptr)

pub extern fn lml_mat4_invert_compensated_f64(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_mat4_mul_compensated_f64(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_mat4_swaps_handedness_f64(arg0: ptr) -> i32

pub extern fn lml_mat4_transpose_f64(arg0: ptr, arg1: ptr)

pub extern fn lml_mesh_loop_subdivide_f64(arg0: ptr, arg1: i32, arg2: ptr, arg3: i32, arg4: i32, arg5: ptr, arg6: ptr, arg7: ptr, arg8: ptr)

pub extern fn lml_mesh_smooth_normals_alloc_f64(arg0: ptr, arg1: i32, arg2: ptr, arg3: i32) -> ptr

pub extern fn lml_mipmap_free(arg0: ptr)

pub extern fn lml_mipmap_init(arg0: ptr, arg1: ptr, arg2: i32, arg3: i32, arg4: f32) -> i32

pub extern fn lml_mipmap_init_f32(arg0: ptr, arg1: ptr, arg2: i32, arg3: i32, arg4: f32) -> i32

pub extern fn lml_mipmap_lookup_ewa_f64(arg0: ptr, arg1: f64, arg2: f64, arg3: f64, arg4: f64, arg5: f64, arg6: f64) -> rec.F64F64F64Result

pub extern fn lml_mipmap_lookup_rgb_f64(arg0: ptr, arg1: f64, arg2: f64, arg3: f64, arg4: f64, arg5: f64, arg6: f64) -> rec.F64F64F64Result

pub extern fn lml_mipmap_lookup_scalar_f64(arg0: ptr, arg1: f64, arg2: f64, arg3: f64, arg4: f64, arg5: f64, arg6: f64) -> f64

pub extern fn lml_mix_bits(arg0: i64) -> i64

pub extern fn lml_mul_then_next_down_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_mul_then_next_up_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_murmur_hash64a(arg0: ptr, arg1: i64, arg2: i64) -> i64

pub extern fn lml_nanovdb_accessor_get(arg0: ptr, arg1: i32, arg2: i32, arg3: i32) -> f32

pub extern fn lml_nanovdb_accessor_init(arg0: ptr, arg1: ptr)

pub extern fn lml_nanovdb_active_voxel_count(arg0: ptr) -> i64

pub extern fn lml_nanovdb_extrema(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_nanovdb_free(arg0: ptr)

pub extern fn lml_nanovdb_get_value(arg0: ptr, arg1: i32, arg2: i32, arg3: i32) -> f32

pub extern fn lml_nanovdb_grid_class(arg0: ptr) -> i32

pub extern fn lml_nanovdb_grid_type(arg0: ptr) -> i32

pub extern fn lml_nanovdb_index_bounds(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_nanovdb_max_nonnegative_in_index_box(arg0: ptr, arg1: ptr, arg2: i32, arg3: i32, arg4: i32, arg5: i32, arg6: i32, arg7: i32) -> f32

pub extern fn lml_nanovdb_read_file(arg0: ptr, arg1: ptr, arg2: ptr) -> i32

pub extern fn lml_nanovdb_read_mem(arg0: ptr, arg1: i64, arg2: ptr, arg3: ptr) -> i32

pub extern fn lml_nanovdb_sample_trilinear_index_f64(arg0: ptr, arg1: rec.Vec3f) -> f64

pub extern fn lml_nanovdb_sample_trilinear_index_with_accessor_f64(arg0: ptr, arg1: rec.Vec3f) -> f64

pub extern fn lml_nanovdb_sample_trilinear_prevalidated_f64(arg0: ptr, arg1: ptr, arg2: ptr, arg3: i64, arg4: f64, arg5: f64, arg6: f64) -> f64

pub extern fn lml_nanovdb_sample_trilinear_prevalidated_f64x4(arg0: ptr, arg1: ptr, arg2: ptr, arg3: i64, arg4: vector<rec.F64x4>) -> f64

pub extern fn lml_nanovdb_sample_trilinear_world_f64(arg0: ptr, arg1: rec.Vec3f) -> f64

pub extern fn lml_nanovdb_string_hash(arg0: ptr) -> i64

pub extern fn lml_nanovdb_world_bounds_f64(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_nanovdb_world_to_index_point_f64(arg0: ptr, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_nanovdb_world_to_index_vector_f64(arg0: ptr, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_next_double_down(arg0: f64) -> f64

pub extern fn lml_next_double_up(arg0: f64) -> f64

pub extern fn lml_octahedral_decode_f64(arg0: i32) -> rec.Vec3f

pub extern fn lml_octahedral_encode_f64(arg0: rec.Vec3f) -> i32

pub extern fn lml_orthonormal_basis_from_unit_vector_f64(arg0: rec.Vec3f, arg1: ptr, arg2: ptr)

pub extern fn lml_os_argc() -> i32

pub extern fn lml_os_argv() -> ptr

pub extern fn lml_owen_scrambled_radical_inverse_indexed_f64(arg0: i32, arg1: i64, arg2: i32) -> f64

pub extern fn lml_parallel_cleanup()

pub extern fn lml_parallel_for(arg0: i64, arg1: i64, arg2: i64, arg3: ptr, arg4: ptr)

pub extern fn lml_parallel_for_2d(arg0: i32, arg1: i32, arg2: i32, arg3: i32, arg4: ptr, arg5: ptr)

pub extern fn lml_parallel_init(arg0: i32)

pub extern fn lml_parallel_num_threads() -> i32

pub extern fn lml_parse_f64(arg0: ptr, arg1: ptr, arg2: ptr) -> i32

pub extern fn lml_parse_f64_slice(arg0: ptr, arg1: i64, arg2: ptr, arg3: ptr) -> i32

pub extern fn lml_parse_i64(arg0: ptr, arg1: ptr, arg2: ptr) -> i32

pub extern fn lml_parse_i64_slice(arg0: ptr, arg1: i64, arg2: ptr, arg3: ptr) -> i32

pub extern fn lml_path_dirname_alloc(arg0: ptr) -> ptr

pub extern fn lml_path_join_alloc(arg0: ptr, arg1: ptr) -> ptr

pub extern fn lml_pc1d_free_f64(arg0: ptr)

pub extern fn lml_pc1d_init_sequential_f64(arg0: ptr, arg1: ptr, arg2: i32, arg3: f64, arg4: f64) -> i32

pub extern fn lml_pc1d_sample_f64(arg0: ptr, arg1: f64, arg2: ptr, arg3: ptr) -> f64

pub extern fn lml_permutation_element(arg0: i32, arg1: i32, arg2: i32) -> i32

pub extern fn lml_pfm_decode(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_ply_free(arg0: ptr)

pub extern fn lml_ply_read_buf(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_ply_read_file(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_ply_triquad_free(arg0: ptr)

pub extern fn lml_ply_triquad_read_file(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_ply_write_file(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_png_decode(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_ptex_data_type(arg0: ptr) -> i32

pub extern fn lml_ptex_eval_bilinear(arg0: ptr, arg1: i32, arg2: f32, arg3: f32, arg4: i32, arg5: i32, arg6: ptr) -> i32

pub extern fn lml_ptex_eval_filtered(arg0: ptr, arg1: i32, arg2: f32, arg3: f32, arg4: f32, arg5: f32, arg6: f32, arg7: f32, arg8: i32, arg9: i32, arg10: ptr) -> i32

pub extern fn lml_ptex_eval_point(arg0: ptr, arg1: i32, arg2: f32, arg3: f32, arg4: i32, arg5: i32, arg6: ptr) -> i32

pub extern fn lml_ptex_eval_rgb(arg0: ptr, arg1: i32, arg2: f32, arg3: f32, arg4: f32, arg5: f32, arg6: f32, arg7: f32) -> rec.F32F32F32Result

pub extern fn lml_ptex_eval_scalar(arg0: ptr, arg1: i32, arg2: f32, arg3: f32, arg4: f32, arg5: f32, arg6: f32, arg7: f32) -> f32

pub extern fn lml_ptex_face_is_constant(arg0: ptr, arg1: i32) -> i32

pub extern fn lml_ptex_face_resolution(arg0: ptr, arg1: i32, arg2: ptr, arg3: ptr) -> i32

pub extern fn lml_ptex_free(arg0: ptr)

pub extern fn lml_ptex_get_face_constant(arg0: ptr, arg1: i32, arg2: i32, arg3: i32, arg4: ptr) -> i32

pub extern fn lml_ptex_get_pixel(arg0: ptr, arg1: i32, arg2: i32, arg3: i32, arg4: i32, arg5: i32, arg6: ptr) -> i32

pub extern fn lml_ptex_mesh_type(arg0: ptr) -> i32

pub extern fn lml_ptex_num_channels(arg0: ptr) -> i32

pub extern fn lml_ptex_num_faces(arg0: ptr) -> i32

pub extern fn lml_ptex_open(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_ptex_open_mem(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_ptex_set_global_yield_hook(arg0: ptr)

pub extern fn lml_qoi_decode(arg0: ptr, arg1: i64, arg2: ptr) -> i32

pub extern fn lml_quadratic_f64(arg0: f64, arg1: f64, arg2: f64, arg3: ptr, arg4: ptr) -> i32

pub extern fn lml_radical_inverse_indexed_f64(arg0: i32, arg1: i64) -> f64

pub extern fn lml_realloc(arg0: ptr, arg1: i64) -> ptr

pub extern fn lml_rng_advance(arg0: ptr, arg1: i64)

pub extern fn lml_rng_init_default(arg0: ptr)

pub extern fn lml_rng_set_sequence(arg0: ptr, arg1: i64, arg2: i64)

pub extern fn lml_rng_uniform_f32(arg0: ptr) -> f32

pub extern fn lml_rng_uniform_u32(arg0: ptr) -> i32

pub extern fn lml_safe_sqrt_f64(arg0: f64) -> f64

pub extern fn lml_sample_bilinear_f64(arg0: rec.Vec2f, arg1: ptr) -> rec.Vec2f

pub extern fn lml_sample_linear_f64(arg0: f64, arg1: f64, arg2: f64) -> f64

pub extern fn lml_sample_uniform_triangle_barycentric_f64(arg0: rec.Vec2f) -> rec.Vec3f

pub extern fn lml_sobol_prepare8(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_sobol_sample_f64(arg0: ptr, arg1: i64, arg2: i32, arg3: i32, arg4: i32) -> f64

pub extern fn lml_sobol_sample_prepared_block8_f64(arg0: ptr, arg1: i64, arg2: i32, arg3: vector<rec.I32x8>, arg4: i32) -> vector<rec.F64x8>

pub extern fn lml_srgb_to_linear(arg0: f32) -> f32

pub extern fn lml_stderr_write(arg0: ptr, arg1: i32)

pub extern fn lml_stdout_write(arg0: ptr, arg1: i32)

pub extern fn lml_str_eq(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_str_eq_ascii_icase(arg0: ptr, arg1: ptr) -> i32

pub extern fn lml_str_len(arg0: ptr) -> i32

pub extern fn lml_strdup(arg0: ptr) -> ptr

pub extern fn lml_sub_then_next_down_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_sub_then_next_up_f64(arg0: f64, arg1: f64) -> f64

pub extern fn lml_tcp_close(arg0: i64) -> i64

pub extern fn lml_tcp_connect_ipv4(arg0: i32, arg1: i32, arg2: i32) -> i64

pub extern fn lml_tcp_send_all(arg0: i64, arg1: ptr, arg2: i64) -> i32

pub extern fn lml_test_finish() -> i32

pub extern fn lml_test_record(arg0: ptr, arg1: i32)

pub extern fn lml_test_reset()

pub extern fn lml_thread_affinity_cpu_count() -> i32

pub extern fn lml_thread_join(arg0: ptr)

pub extern fn lml_thread_spawn(arg0: ptr, arg1: ptr, arg2: ptr, arg3: i64) -> i32

pub extern fn lml_thread_yield()

pub extern fn lml_time_monotonic_ns() -> i64

pub extern fn lml_uniform_cone_pdf_f64(arg0: f64) -> f64

pub extern fn lml_vec3_add_f64(arg0: rec.Vec3f, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_vec3_make_f64(arg0: f64, arg1: f64, arg2: f64) -> rec.Vec3f

pub extern fn lml_vec3_neg_f64(arg0: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_vec3_scale_f64(arg0: rec.Vec3f, arg1: f64) -> rec.Vec3f

pub extern fn lml_vec3_sub_f64(arg0: rec.Vec3f, arg1: rec.Vec3f) -> rec.Vec3f

pub extern fn lml_xform_apply_bounds_f64(arg0: ptr, arg1: rec.Bounds3f) -> rec.Bounds3f

pub extern fn lml_xform_identity_f64(arg0: ptr)

pub extern fn lml_xform_mul_compensated_f64(arg0: ptr, arg1: ptr, arg2: ptr)

pub extern fn lml_xform_perspective_fov_deg_f64(arg0: f64, arg1: f64, arg2: f64, arg3: ptr)

pub extern fn lml_xform_rotate_deg_f64(arg0: f64, arg1: rec.Vec3f, arg2: ptr)

pub extern fn lml_xform_scale_f64(arg0: f64, arg1: f64, arg2: f64, arg3: ptr)

pub extern fn lml_xform_translate_f64(arg0: rec.Vec3f, arg1: ptr)

pub extern fn lml_zlib_compress(arg0: ptr, arg1: i64, arg2: ptr, arg3: i64, arg4: ptr) -> i32

pub extern fn lml_zlib_decompress(arg0: ptr, arg1: i64, arg2: ptr, arg3: i64, arg4: ptr) -> i32

pub extern fn sample_f64(arg0: ptr, arg1: ptr) -> f64 = indirect

pub extern fn sample_vec2f(arg0: ptr, arg1: ptr) -> rec.Vec2f = indirect

// CPU math uses the renderer precision and rounding rules. Keep these names
// at the ABI boundary so the same call sites work in both precision builds.
pub fn lml_acosf(x: f32) -> f32 {
    return inv.acosf(x)
}

pub fn lml_acos(x: f64) -> f64 {
    return inv.acos(x)
}

pub fn lml_asinf(x: f32) -> f32 {
    return inv.asinf(x)
}

pub fn lml_asin(x: f64) -> f64 {
    return inv.asin(x)
}

pub fn lml_atanf(x: f32) -> f32 {
    return inv.atanf(x)
}

pub fn lml_atan(x: f64) -> f64 {
    return inv.atan(x)
}

pub fn lml_atan2f(x: f32, y: f32) -> f32 {
    return inv.atan2f(x, y)
}

pub fn lml_atan2(x: f64, y: f64) -> f64 {
    return inv.atan2(x, y)
}

pub fn lml_atanhf(x: f32) -> f32 {
    return ep.atanhf(x)
}

pub fn lml_atanh(x: f64) -> f64 {
    return ep.atanh(x)
}

pub fn lml_cbrtf(x: f32) -> f32 {
    return dd.narrow(pw.cube_root(x as f64))
}

pub fn lml_cbrt(x: f64) -> f64 {
    return pw.cube_root(x).hi
}

pub fn lml_cosf(x: f32) -> f32 {
    return tr.binary32(x, 1)
}

pub fn lml_cos(x: f64) -> f64 {
    return tr.binary64(x, 1)
}

pub fn lml_coshf(x: f32) -> f32 {
    return hyp.binary32(x, 1)
}

pub fn lml_cosh(x: f64) -> f64 {
    return hyp.binary64(x, 1)
}

pub fn lml_erff(x: f32) -> f32 {
    return ep.erff(x)
}

pub fn lml_erf(x: f64) -> f64 {
    return ep.erf(x)
}

pub fn lml_erfcf(x: f32) -> f32 {
    return ep.erfcf(x)
}

pub fn lml_erfc(x: f64) -> f64 {
    return ep.erfc(x)
}

pub fn lml_erfinvf(x: f32) -> f32 {
    return ep.erfinvf(x)
}

pub fn lml_erfinv(x: f64) -> f64 {
    return ep.erfinv(x)
}

pub fn lml_expf(x: f32) -> f32 {
    return ex.binary32(x, false, false)
}

pub fn lml_exp(x: f64) -> f64 {
    return ex.binary64(x, false, false)
}

pub fn lml_exp2f(x: f32) -> f32 {
    return ex.binary32(x, true, false)
}

pub fn lml_exp2(x: f64) -> f64 {
    return ex.binary64(x, true, false)
}

pub fn lml_expm1f(x: f32) -> f32 {
    return ex.binary32(x, false, true)
}

pub fn lml_expm1(x: f64) -> f64 {
    return ex.binary64(x, false, true)
}

pub fn lml_fmodf(x: f32, y: f32) -> f32 {
    return dd.fmod(x as f64, y as f64) as f32
}

pub fn lml_fmod(x: f64, y: f64) -> f64 {
    return dd.fmod(x, y)
}

pub fn lml_ldexpf(x: f32, e: i32) -> f32 {
    return dd.ldexp(x as f64, e) as f32
}

pub fn lml_ldexp(x: f64, e: i32) -> f64 {
    return dd.ldexp(x, e)
}

pub fn lml_logf(x: f32) -> f32 {
    return lg.binary32(x, 0)
}

pub fn lml_log(x: f64) -> f64 {
    return lg.binary64(x, 0)
}

pub fn lml_log10f(x: f32) -> f32 {
    return lg.binary32(x, 10)
}

pub fn lml_log10(x: f64) -> f64 {
    return lg.binary64(x, 10)
}

pub fn lml_log1pf(x: f32) -> f32 {
    return lg.log1pf(x)
}

pub fn lml_log1p(x: f64) -> f64 {
    return lg.log1p(x)
}

pub fn lml_log2f(x: f32) -> f32 {
    return lg.binary32(x, 2)
}

pub fn lml_log2(x: f64) -> f64 {
    return lg.binary64(x, 2)
}

pub fn lml_powf(x: f32, y: f32) -> f32 {
    return pw.powf(x, y)
}

pub fn lml_pow(x: f64, y: f64) -> f64 {
    return pw.pow(x, y)
}

pub fn lml_sinf(x: f32) -> f32 {
    return tr.binary32(x, 0)
}

pub fn lml_sin(x: f64) -> f64 {
    return tr.binary64(x, 0)
}

pub fn lml_sinhf(x: f32) -> f32 {
    return hyp.binary32(x, 0)
}

pub fn lml_sinh(x: f64) -> f64 {
    return hyp.binary64(x, 0)
}

pub fn lml_tanf(x: f32) -> f32 {
    return tr.binary32(x, 2)
}

pub fn lml_tan(x: f64) -> f64 {
    return tr.binary64(x, 2)
}

pub fn lml_tanhf(x: f32) -> f32 {
    return hyp.binary32(x, 2)
}

pub fn lml_tanh(x: f64) -> f64 {
    return hyp.binary64(x, 2)
}

pub fn lml_exp4(v: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: lml_exp(v.x), y: lml_exp(v.y), z: lml_exp(v.z), w: lml_exp(v.w) }
}

pub fn lml_log4(v: rec.F64x4) -> rec.F64x4 {
    return rec.F64x4 { x: lml_log(v.x), y: lml_log(v.y), z: lml_log(v.z), w: lml_log(v.w) }
}

pub fn lml_sincosf(x: f32, sp: usize, cp: usize) {
    mem.store_f32(sp, lml_sinf(x))
    mem.store_f32(cp, lml_cosf(x))
}

pub fn lml_sincos(x: f64, sp: usize, cp: usize) {
    mem.store_f64(sp, lml_sin(x))
    mem.store_f64(cp, lml_cos(x))
}

pub fn lml_sampling_sincos_f64(x: f64) -> rec.F64F64Result {
    return rec.F64F64Result { a: lml_sin(x), b: lml_cos(x) }
}

pub fn lml_safe_asin_f64(x: f64) -> f64 {
    let v = if x < -1.0 { -1.0 } else { if x > 1.0 { 1.0 } else { x } }
    return lml_asin(v)
}

pub fn lml_safe_acos_f64(x: f64) -> f64 {
    let v = if x < -1.0 { -1.0 } else { if x > 1.0 { 1.0 } else { x } }
    return lml_acos(v)
}
