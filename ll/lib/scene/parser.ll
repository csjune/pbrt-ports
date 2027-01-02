; lib/scene/parser.ll -- Full Zero-CRT pbrt-v4 scene file parser.
; Supports graphics state stack, transforms, cameras, films, filters, samplers,
; integrators, accelerators, textures, materials, lights, area lights,
; trianglemesh, plymesh, Include, and extension hooks for media/curves/shapes.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtMIPMap = type { i32, i32, i32, float, ptr }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32, ptr
}
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.ImageMapping = type { %struct.SquareMatrix4, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x { i32, i32, float }], i32, ptr
}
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
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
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
%struct.PbrtLex = type { ptr, i64, i64, i32, i32, ptr, i32, i32 }
%struct.PbrtParam = type { i32, ptr, i32, ptr, ptr, ptr, ptr }
%struct.PbrtParamList = type { ptr, i32, i32 }

; Graphics state pushed/popped by AttributeBegin/AttributeEnd:
; 0:ctm, 1:mat_id, 2:has_area_light, 3:area_L, 4:area_scale, 5:area_twosided,
; 6:reverse_orient, 7:inside_med_id, 8:outside_med_id, 9:RGB space, 10:pending area-light source, 11:source kind,
; 12:area_xform_bits, 13:area_ctm_end, 14:area_power, 15:area_img (borrowed PbrtImage* owned by PbrtScene::images)
%struct.PbrtGfxState = type {
  %struct.Transform, i32, i32, %struct.Vec3f, float, i32, i32, i32, i32, ptr, ptr, i32,
  i32, %struct.Transform, float, ptr
}

; Open-addressing name table slot (16 bytes exact: 0:name, 1:id, 2:fnv1a_32 hash; slot 0 is header with id=cap)
%struct.PbrtNameEntry = type { ptr, i32, i32 }
%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  i32, i32, ptr
}
%struct.PbrtProcTexData = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.ImageMapping                             ; 12: textureFromRender, planar axes and mapping kind
}
; Must match lib/scene/scene.ll exactly
%struct.PbrtProto = type {
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32, ptr, i32, i32
}
%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr, [3 x ptr] }
; Must match lib/scene/lexer.ll exactly
%struct.PbrtPlArena = type { ptr, i64, i64, ptr, i32, i32 }
; Deferred unique MIPMap entry: (0:path, 1:wrap, 2:fmode, 3:max_aniso, 4:mm, 5:used, 6:decode_ok, 7:is_linear)
%struct.MipCacheEntry = type { ptr, i32, i32, float, ptr, i32, i32, i32, float }
; lml-ext/ply: arrays for vertices, triangle indices, bilinear indices and
; optional face IDs (triangle IDs followed by quad IDs).
%struct.LmlPlyTriQuadMesh = type { i32, i32, ptr, ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, ptr }
; Deferred non-emissive PLY mesh entry: (0:path, 1:ctm, 2:proto (null=scene), 3:mesh_idx, 4:flags, 5:pending mixed mesh)
; The queue owns both the resolved filename and the Shape directive location.
%struct.DeferredPly = type { { ptr, ptr }, %struct.Transform, ptr, i32, i32, %struct.LmlPlyTriQuadMesh }
; Deferred geometric displacement entry: (0:proto (null=scene), 1:mesh_idx, 2:disp_tid, 3:edge_length, 4:has_ctm, 5:ctm)
%struct.DeferredDisp = type { ptr, i32, i32, float, i32, %struct.Transform }
; Named coordinate system entry (CoordinateSystem / CoordSysTransform)
%struct.NamedCoordSys = type { ptr, %struct.Transform, %struct.Transform }
; Parallel worker contexts
%struct.PlyJobCtx = type { ptr, ptr }
%struct.TexJobCtx = type { ptr, ptr }
; 0:sc, 1:entries (DeferredDisp*), 2:order (i32*), 3:rcs (i32*)
%struct.DispJobCtx = type { ptr, ptr, ptr, ptr }
%struct.ProtoJobCtx = type { ptr, ptr }

; Parser context:
; 0:scene, 1:cur_dir, 2:stack[64], 3:sp, 4:xf_stack[64], 5:xf_sp,
; 6:ntex, 7:n_ntex, 8:cap_ntex,
; 9:nmat, 10:n_nmat, 11:cap_nmat,
; 12:nmed, 13:n_nmed, 14:cap_nmed,
; 15:in_world,
; 16:cam_kind, 17:cam_wfc, 18:cam_fov, 19:cam_lens_r, 20:cam_focal_d,
; 21:cam_s0, 22:cam_s1, 23:cam_med, 24:cam_has_sw,
; 25:cam_sw0, 26:cam_sw1, 27:cam_sw2, 28:cam_sw3,
; 29:film_w, 30:film_h, 31:film_has_crop, 32:crop_x0, 33:crop_x1, 34:crop_y0, 35:crop_y1,
; 36:film_has_pb, 37:pb_x0, 38:pb_x1, 39:pb_y0, 40:pb_y1,
; 41:film_max_comp, 42:film_flt, 43:film_kind + EXR precision, 44:mlt_mpp, 45:inc_paths[64], 46:in_object_def,
; 47:film_iso, 48:mip_cache, 49:n_mip_cache, 50:cap_mip_cache, 51:cur_proto,
; 52:ply_q, 53:n_ply_q, 54:cap_ply_q, 55:pl_arena, 56:film_wb,
; 57:disp_q, 58:n_disp_q, 59:cap_disp_q, 60:mip_ht (i32* open-addressing table), 61:mip_ht_cap,
; 62:film_sid, 63:cs_tbl (NamedCoordSys*), 64:n_cs, 65:cap_cs, 66:film_options, 67:default_seed, 68:current render origin
%struct.PbrtParseCtx = type {
  ptr, ptr, [64 x %struct.PbrtGfxState], i32, [64 x %struct.Transform], i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32,
  i32, %struct.Transform, float, float, float,
  float, float, i32, i32,
  float, float, float, float,
  i32, i32, i32, float, float, float, float,
  i32, i32, i32, i32, i32,
  float, %struct.PbrtFilter, i32, i32, [64 x ptr], i32,
  float, ptr, i32, i32, ptr,
  ptr, i32, i32, %struct.PbrtPlArena, float,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.FilmOptions, i32, %struct.Vec3f, float,
  i32, %struct.Transform, [64 x %struct.Transform], [64 x i32], float, float, float,
  ptr, ; 77: source location of the selected Integrator
  ptr, ptr, float, float, ; 78-81: selected lens path, aperture, diameter, focus
  ptr, ; 82: pending camera transform over shutter interval
  i1, i1, ; 83-84: explicit sampler and SPPM seeds, including zero
  i1, ptr, ; 85-86: failed camera transform and source of the selected Camera
  ptr ; 87: unrecognized name of the selected Integrator, if any
}

declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare ptr @pbrt_scene_patch_distribution(ptr, ptr captures(none), i32, i32) nounwind
declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare i32 @lml_str_eq(ptr captures(none), ptr captures(none)) nounwind memory(read)
declare i64 @lml_murmur_hash64a(ptr captures(none), i64, i64) nounwind memory(read)
declare i32 @lml_str_len(ptr captures(none)) nounwind memory(read)
declare void @pbrt_err(ptr)
declare void @pbrt_warn(ptr)
declare i32 @lml_fs_exists(ptr)
declare i32 @lml_fs_stat(ptr, i32, ptr, ptr)
declare i32 @lml_path_is_absolute(ptr)
@drive_path = private constant [4 x i8] c"C:/\00"
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @pbrt_ensure_io_hooks()
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64)
declare i1 @llvm.expect.i1(i1, i1)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @lml_floorf(float)
declare float @lml_ceilf(float)

declare ptr @pbrt_read_entire_file(ptr, ptr)
declare i32 @lml_gzip_decompress_capped_alloc(ptr, i64, i64, ptr, ptr)
declare float @pbrt_cpu_cosf(float)
declare float @pbrt_cpu_sinf(float)
declare float @pbrt_cpu_tanf(float)
declare float @pbrt_clampf(float, float, float)
declare float @pbrt_safe_acosf(float)
declare float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare i32 @pbrt_mat4_swaps_handedness(ptr)
declare void @pbrt_medium_build_majorant(ptr)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f) nounwind memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f, %struct.Bounds3f)
declare void @pbrt_xform_mul(ptr, ptr, ptr)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare void @pbrt_xform_scale(float, float, float, ptr)
declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare i1 @pbrt_try_xform_look_at(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare i32 @pbrt_mat4_invert(ptr, ptr)
declare void @pbrt_mat4_transpose(ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr, %struct.Vec3f)

declare void @pbrt_filter_init_default(ptr)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_set_imaging_ratio(ptr, float)
declare void @pbrt_film_set_whitebalance(ptr, float)
declare i32 @pbrt_film_lookup_sensor_id(ptr)
declare void @pbrt_film_set_sensor_id(ptr, i32)
declare void @pbrt_film_free(ptr)
declare i1 @pbrt_transforms_differ(ptr, ptr) nounwind memory(argmem: read)
declare ptr @pbrt_instance_motion_new(ptr, ptr, float, float)
declare i1 @pbrt_camera_frame(ptr, ptr, float, float, i32, ptr, ptr)
declare void @pbrt_camera_init(ptr, i32, ptr, float, i32, i32, float, float, float, float, i32, i32, float, float, float, float)

declare i32 @pbrt_image_init(ptr, i32, i32, i32, i32, i32)
declare void @pbrt_image_set_channel(ptr, i32, i32, i32, float)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @pbrt_texture_read(ptr, ptr, i32, ptr)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr) nounwind memory(read)
declare i64 @pbrt_number_bits(ptr, i64, i1, i1)
declare i32 @pbrt_image_read_rgb(ptr, ptr, i32)
declare float @pbrt_image_get_channel(ptr noalias captures(none), i32, i32, i32, i32) nounwind memory(read)
declare i32 @pbrt_image_has_nonfinite(ptr readonly captures(none)) nounwind memory(read)
declare float @pbrt_projection_jacobian(i32, i32, i32, i32, float, float) nounwind memory(none)
declare void @pbrt_goniometric_map(ptr)
declare void @pbrt_image_convert_to_srgb(ptr)
declare void @pbrt_colorspace_init_builtins()
declare ptr @pbrt_colorspace_srgb() nounwind memory(none)
declare ptr @pbrt_colorspace_for_image(i32) nounwind memory(none)
declare float @pbrt_colorspace_illuminant_photometric(ptr readonly captures(none)) nounwind memory(read)
declare %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f) nounwind memory(none)
declare float @pbrt_shape_area(ptr readonly captures(none)) nounwind memory(read)
declare float @pbrt_tri_area(ptr captures(none), i32) nounwind memory(read)
declare float @pbrt_spectrum_pairs_to_y(ptr readonly captures(none), i32) nounwind memory(read)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare i32 @lml_parse_f32(ptr, ptr, ptr)
declare void @lml_img_free(ptr)
declare i32 @pbrt_mipmap_init_ex(ptr, ptr, i32, i32, float, float, i1)
declare i32 @pbrt_normalmap_take(ptr, ptr)
declare i32 @pbrt_ply_read_with_flags(ptr, ptr, i32)
declare i1 @pbrt_tri_has_faces(ptr) nounwind
declare i32 @lml_ply_triquad_read_file_with_flags(ptr, ptr, i32)
declare i32 @lml_ply_triquad_triangulate_inplace(ptr)
declare void @lml_ply_triquad_free(ptr)

declare ptr @pbrt_strdup(ptr)
declare ptr @pbrt_path_dirname_alloc(ptr)
declare ptr @pbrt_path_join_alloc(ptr, ptr)
declare i32 @pbrt_scene_add_mesh(ptr, ptr)
declare i32 @pbrt_scene_add_texture(ptr, ptr)
declare i32 @pbrt_scene_add_material(ptr, ptr)
declare i32 @pbrt_scene_add_light(ptr, ptr)
declare i32 @pbrt_scene_add_image(ptr, ptr)
declare i32 @pbrt_scene_add_medium(ptr, ptr)
declare i32 @pbrt_scene_add_curve_parent(ptr, ptr, i32)
declare i32 @pbrt_scene_add_shape(ptr, ptr)
declare ptr @pbrt_scene_begin_proto(ptr, ptr)
declare i32 @pbrt_proto_add_mesh(ptr, ptr)
declare i32 @pbrt_proto_add_shape(ptr, ptr)
declare i32 @pbrt_proto_add_curve_parent(ptr, ptr, i32)
declare i32 @pbrt_proto_finalize(ptr, ptr)
declare ptr @pbrt_scene_find_proto(ptr, ptr)
declare i32 @pbrt_scene_add_instance_at(ptr, ptr, ptr, ptr, i32, ptr)

declare void @pbrt_lex_init(ptr, ptr, i64)
declare void @pbrt_lex_free(ptr)
declare i32 @pbrt_lex_peek(ptr)
declare ptr @pbrt_lex_str(ptr)
declare void @pbrt_lex_consume(ptr)
declare float @pbrt_lex_next_f32(ptr)
declare void @pbrt_pl_arena_init(ptr)
declare void @pbrt_pl_arena_reset(ptr)
declare void @pbrt_pl_arena_free(ptr)
declare ptr @pbrt_pl_arena_dup(ptr, ptr)
declare void @pbrt_pl_parse_arena(ptr, ptr, ptr)
declare ptr @pbrt_pl_find(ptr, ptr)
declare float @pbrt_pl_get_float(ptr, ptr, float)
declare i32 @pbrt_pl_get_int(ptr, ptr, i32)
declare ptr @pbrt_pl_get_str(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_str2(ptr, ptr)
declare ptr @pbrt_pl_get_tex_name(ptr, ptr)
declare %struct.Vec3f @pbrt_pl_get_vec3(ptr, ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr, ptr, %struct.Vec3f)
declare ptr @pbrt_pl_get_floats(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_ints(ptr, ptr, ptr)

declare i32 @pbrt_realistic_lens_load_mask(ptr, float, float, float, ptr)
declare i32 @pbrt_aperture_kind(ptr)
declare i32 @pbrt_measured_sss_preset(ptr, ptr, ptr)
declare i32 @pbrt_measured_bsdf_load(ptr)
declare void @pbrt_loopsubdiv_build(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr)
declare ptr @pbrt_compute_smooth_normals(ptr, i32, ptr, i32)
declare ptr @pbrt_loopsubdiv_normals(ptr, i32, ptr, i32, i32)
declare i32 @pbrt_displace_mesh(ptr, ptr, ptr, i32, i32, float)
declare double @pbrt_displace_estimate_tris(ptr, ptr, float)
declare i32 @pbrt_displace_mesh_refine(ptr, ptr, ptr, i32, i32, float)
declare void @pbrt_displace_mesh_eval(ptr, ptr, i32)
declare void @pbrt_displace_mesh_accum_normals(ptr)
declare void @pbrt_displace_mesh_norm_xform(ptr, ptr)
declare void @pbrt_displace_mesh_apply_ctm(ptr, ptr)
declare i32 @pbrt_ptex_open(ptr, ptr)
declare i32 @pbrt_nanovdb_read_file(ptr, ptr, ptr)
declare %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr)
declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr)
declare i32 @pbrt_find_named_spectrum_id(ptr)
declare void @pbrt_material_free_spectra(ptr)
declare %struct.Vec3f @pbrt_spectrum_pairs_to_rgb(ptr, i32, i32)

@k_cu_eta = private unnamed_addr constant [13 x i8] c"metal-Cu-eta\00", align 1
@k_cu_k = private unnamed_addr constant [11 x i8] c"metal-Cu-k\00", align 1
@s_err_rec_inc = private unnamed_addr constant [29 x i8] c": recursive Include of file\0A\00", align 1

; Only explicit RGB literals use the current ColorSpace. The lexer converts
; named/tabulated spectra and blackbodies to linear sRGB. This also applies to
; built-in copper eta/k and preset BSSRDF coefficients, not to sibling RGBs.
define internal ptr @literal_rgb_space(ptr %pl, ptr %name, ptr %active) nounwind {
entry:
  %param = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %missing = icmp eq ptr %param, null
  br i1 %missing, label %fallback, label %read
read:
  %kind = load i32, ptr %param, align 4
  %rgb = icmp eq i32 %kind, 4
  %cs = select i1 %rgb, ptr %active, ptr null
  ret ptr %cs
fallback:
  ret ptr null
}

define internal %struct.Vec3f @parser_named_spec_rgb(ptr %name, %struct.Vec3f %fb) nounwind {
entry:
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  store i32 0, ptr %nf, align 4
  store i32 0, ptr %norm, align 4
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %name, ptr %nf, ptr %norm)
  %nf_v = load i32, ptr %nf, align 4
  %ok0 = icmp ne ptr %pairs, null
  %ok1 = icmp sge i32 %nf_v, 2
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %eval, label %ret_fb
eval:
  %rgb = call %struct.Vec3f @pbrt_spectrum_pairs_to_rgb(ptr %pairs, i32 %nf_v, i32 0)
  ret %struct.Vec3f %rgb
ret_fb:
  ret %struct.Vec3f %fb
}

; Parser arena memory expires after the directive. Own an exact copy of
; the unpadded pairs (or an immutable named spectrum ID) for the whole scene.
; Nodes store next, channel, signed count and the trailing interleaved pairs.
%struct.PbrtSpectrumCurve = type { ptr, i32, i32, [0 x float] }
define internal ptr @new_spectrum_curve(ptr captures(none) %param, i32 %channel, ptr %next) nounwind {
entry:
  %missing = icmp eq ptr %param, null
  br i1 %missing, label %none, label %check
check:
  %kind = load i32, ptr %param, align 4
  %spectral = icmp eq i32 %kind, 8
  br i1 %spectral, label %spectrum, label %none
spectrum:
  %sp = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 5
  %name = load ptr, ptr %sp, align 8
  %named = icmp ne ptr %name, null
  br i1 %named, label %lookup, label %inline
lookup:
  %id = call i32 @pbrt_find_named_spectrum_id(ptr %name)
  %tag = sub i32 -1, %id
  %known = icmp sge i32 %id, 0
  br i1 %known, label %alloc, label %none
inline:
  %cp = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 2
  %fp = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 3
  %count = load i32, ptr %cp, align 4
  %pairs = load ptr, ptr %fp, align 8
  %nonempty = icmp sge i32 %count, 2
  %odd = and i32 %count, 1
  %even = icmp eq i32 %odd, 0
  %data = icmp ne ptr %pairs, null
  %sized = and i1 %nonempty, %even
  %ok = and i1 %sized, %data
  br i1 %ok, label %alloc, label %none
alloc:
  %n = phi i32 [ %tag, %lookup ], [ %count, %inline ]
  %nf = phi i32 [ 0, %lookup ], [ %count, %inline ]
  %src = phi ptr [ null, %lookup ], [ %pairs, %inline ]
  %nf64 = zext i32 %nf to i64
  %end = getelementptr %struct.PbrtSpectrumCurve, ptr null, i64 0, i32 3, i64 %nf64
  %size = ptrtoint ptr %end to i64
  %node = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %oom = icmp eq ptr %node, null
  br i1 %oom, label %none, label %init
init:
  %slotp = getelementptr %struct.PbrtSpectrumCurve, ptr %node, i64 0, i32 1
  %np = getelementptr %struct.PbrtSpectrumCurve, ptr %node, i64 0, i32 2
  store ptr %next, ptr %node, align 8
  store i32 %channel, ptr %slotp, align 4
  store i32 %n, ptr %np, align 4
  br i1 %named, label %done, label %copy
copy:
  %dst = getelementptr %struct.PbrtSpectrumCurve, ptr %node, i64 0, i32 3
  %data_end = getelementptr float, ptr null, i64 %nf64
  %bytes = ptrtoint ptr %data_end to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %bytes, i1 false)
  br label %done
done:
  ret ptr %node
none:
  ret ptr null
}

%struct.PbrtSpectrumRef = type { ptr, i32, i32, ptr }
; Each texture owns an immutable, separately allocated curve. A material
; keeps only a list node referring to that curve, even after array growth.
define internal i1 @attach_material_curve(ptr captures(none) %ctx, ptr %mat, ptr captures(none) %param, i32 %channel) nounwind {
entry:
  %head = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 26
  %next = load ptr, ptr %head, align 8
  %missing = icmp eq ptr %param, null
  br i1 %missing, label %none, label %check
check:
  %kind = load i32, ptr %param, align 4
  %texture = icmp eq i32 %kind, 7
  %texturable = icmp ne ptr %ctx, null
  %lookup = and i1 %texture, %texturable
  br i1 %lookup, label %find, label %direct
find:
  %namep = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 5
  %name = load ptr, ptr %namep, align 8
  %tablep = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %countp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %table = load ptr, ptr %tablep, align 8
  %count = load i32, ptr %countp, align 4
  %id = call i32 @name_table_find(ptr %table, i32 %count, ptr %name)
  %sc = load ptr, ptr %ctx, align 8
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %n = load i32, ptr %np, align 4
  %found = icmp ult i32 %id, %n
  br i1 %found, label %inspect, label %none
inspect:
  %texp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %texp, align 8
  %tex = getelementptr %struct.PbrtTexture, ptr %texs, i32 %id
  %tex_kind = load i32, ptr %tex, align 4
  %constant = icmp eq i32 %tex_kind, 13
  %extra = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 8
  %curve = load ptr, ptr %extra, align 8
  %has_curve = icmp ne ptr %curve, null
  %valid = and i1 %constant, %has_curve
  br i1 %valid, label %ref, label %none
ref:
  %end = getelementptr %struct.PbrtSpectrumRef, ptr null, i64 1
  %size = ptrtoint ptr %end to i64
  %node = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %allocated = icmp ne ptr %node, null
  br i1 %allocated, label %link, label %none
link:
  %slotp = getelementptr %struct.PbrtSpectrumRef, ptr %node, i64 0, i32 1
  %targetp = getelementptr %struct.PbrtSpectrumRef, ptr %node, i64 0, i32 3
  store ptr %next, ptr %node, align 8
  store i32 %channel, ptr %slotp, align 4
  ; Zero count identifies a borrowed constant texture.
  store ptr %curve, ptr %targetp, align 8
  br label %save
direct:
  %owned = call ptr @new_spectrum_curve(ptr %param, i32 %channel, ptr %next)
  %ok = icmp ne ptr %owned, null
  br i1 %ok, label %save, label %none
save:
  %selected = phi ptr [ %node, %link ], [ %owned, %direct ]
  store ptr %selected, ptr %head, align 8
  ret i1 true
none:
  ret i1 false
}

; Conductors use -2-id only for built-in eta/k tables. A user curve
; lives exclusively in its own material channel, outside the ID namespace.
; Negative tags cannot be mistaken for texture indices. Missing parameters
; use the corresponding copper curve independently; explicit RGB stays RGB.
define internal i32 @conductor_curve(ptr captures(none) %ctx, ptr captures(none) %param, ptr %fallback, ptr %mat, i32 %channel) nounwind {
entry:
  %missing = icmp eq ptr %param, null
  br i1 %missing, label %lookup, label %check
check:
  %kind = load i32, ptr %param, align 4
  %spectral = icmp eq i32 %kind, 8
  br i1 %spectral, label %spectrum, label %user
spectrum:
  %p = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 5
  %name = load ptr, ptr %p, align 8
  %named = icmp ne ptr %name, null
  br i1 %named, label %lookup, label %user
user:
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %param, i32 %channel)
  ret i32 -1
lookup:
  %key = phi ptr [ %fallback, %entry ], [ %name, %spectrum ]
  %id = call i32 @pbrt_find_named_spectrum_id(ptr %key)
  %tag = sub i32 -2, %id
  ret i32 %tag
}

; Bit 8 signals dispersion to the integrators. The curve owns its full
; signed table count or named ID, so these bits never truncate an ID.
define internal void @parser_pack_spectral_eta(ptr %pl, ptr %key, ptr %mat) nounwind {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %key)
  %added = call i1 @attach_material_curve(ptr null, ptr %mat, ptr %p, i32 2)
  br i1 %added, label %mark, label %done
mark:
  %flags = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %old = load i32, ptr %flags, align 4
  %remap = and i32 %old, 1
  %spectral = or i32 %remap, 256
  store i32 %spectral, ptr %flags, align 4
  br label %done
done:
  ret void
}

; Directive strings
@d_identity = private unnamed_addr constant [9 x i8] c"Identity\00", align 1
@d_translate = private unnamed_addr constant [10 x i8] c"Translate\00", align 1
@d_scale = private unnamed_addr constant [6 x i8] c"Scale\00", align 1
@d_rotate = private unnamed_addr constant [7 x i8] c"Rotate\00", align 1
@d_lookat = private unnamed_addr constant [7 x i8] c"LookAt\00", align 1
@d_transform = private unnamed_addr constant [10 x i8] c"Transform\00", align 1
@d_concat = private unnamed_addr constant [16 x i8] c"ConcatTransform\00", align 1
@d_rev = private unnamed_addr constant [19 x i8] c"ReverseOrientation\00", align 1
@d_ab = private unnamed_addr constant [15 x i8] c"AttributeBegin\00", align 1
@d_ae = private unnamed_addr constant [13 x i8] c"AttributeEnd\00", align 1
@d_tb = private unnamed_addr constant [15 x i8] c"TransformBegin\00", align 1
@d_te = private unnamed_addr constant [13 x i8] c"TransformEnd\00", align 1
@d_wb = private unnamed_addr constant [11 x i8] c"WorldBegin\00", align 1
@d_we = private unnamed_addr constant [9 x i8] c"WorldEnd\00", align 1
@d_camera = private unnamed_addr constant [7 x i8] c"Camera\00", align 1
@d_sampler = private unnamed_addr constant [8 x i8] c"Sampler\00", align 1
@d_integrator = private unnamed_addr constant [11 x i8] c"Integrator\00", align 1
@d_film = private unnamed_addr constant [5 x i8] c"Film\00", align 1
@d_pixelfilter = private unnamed_addr constant [12 x i8] c"PixelFilter\00", align 1
@d_accel = private unnamed_addr constant [12 x i8] c"Accelerator\00", align 1
@d_colorspace = private unnamed_addr constant [11 x i8] c"ColorSpace\00", align 1
@d_include = private unnamed_addr constant [8 x i8] c"Include\00", align 1
@d_import = private unnamed_addr constant [7 x i8] c"Import\00", align 1
@d_texture = private unnamed_addr constant [8 x i8] c"Texture\00", align 1
@d_material = private unnamed_addr constant [9 x i8] c"Material\00", align 1
@d_makenamedmat = private unnamed_addr constant [18 x i8] c"MakeNamedMaterial\00", align 1
@d_namedmat = private unnamed_addr constant [14 x i8] c"NamedMaterial\00", align 1
@d_arealight = private unnamed_addr constant [16 x i8] c"AreaLightSource\00", align 1
@d_light = private unnamed_addr constant [12 x i8] c"LightSource\00", align 1
@d_shape = private unnamed_addr constant [6 x i8] c"Shape\00", align 1
@d_makemed = private unnamed_addr constant [16 x i8] c"MakeNamedMedium\00", align 1
@d_mediface = private unnamed_addr constant [16 x i8] c"MediumInterface\00", align 1
@d_objbegin = private unnamed_addr constant [12 x i8] c"ObjectBegin\00", align 1
@d_objend = private unnamed_addr constant [10 x i8] c"ObjectEnd\00", align 1
@d_objinst = private unnamed_addr constant [15 x i8] c"ObjectInstance\00", align 1
@d_attr = private unnamed_addr constant [10 x i8] c"Attribute\00", align 1
@opt_pixel = private unnamed_addr constant [19 x i8] c"disablepixeljitter\00", align 1
@opt_wave = private unnamed_addr constant [24 x i8] c"disablewavelengthjitter\00", align 1
@opt_true = private unnamed_addr constant [5 x i8] c"true\00", align 1
@opt_false = private unnamed_addr constant [6 x i8] c"false\00", align 1
@opt_invalid = private unnamed_addr constant [41 x i8] c"Expected a true or false jitter option.\0A\00", align 1
@d_option = private unnamed_addr constant [7 x i8] c"Option\00", align 1
@d_coordsys = private unnamed_addr constant [17 x i8] c"CoordinateSystem\00", align 1
@d_coordsysxf = private unnamed_addr constant [18 x i8] c"CoordSysTransform\00", align 1
@d_activexf = private unnamed_addr constant [16 x i8] c"ActiveTransform\00", align 1
@d_xftimes = private unnamed_addr constant [15 x i8] c"TransformTimes\00", align 1
@k_all = private unnamed_addr constant [4 x i8] c"All\00", align 1
@k_starttime = private unnamed_addr constant [10 x i8] c"StartTime\00", align 1
@k_endtime = private unnamed_addr constant [8 x i8] c"EndTime\00", align 1
@k_illuminance = private unnamed_addr constant [12 x i8] c"illuminance\00", align 1
@k_preset = private unnamed_addr constant [7 x i8] c"preset\00", align 1
@k_degree = private unnamed_addr constant [7 x i8] c"degree\00", align 1
@k_basis = private unnamed_addr constant [6 x i8] c"basis\00", align 1
@k_bspline = private unnamed_addr constant [8 x i8] c"bspline\00", align 1
@k_bezier = private unnamed_addr constant [7 x i8] c"bezier\00", align 1
@opt_rcs = private unnamed_addr constant [15 x i8] c"rendercoordsys\00", align 1
@opt_dtf = private unnamed_addr constant [24 x i8] c"disabletexturefiltering\00", align 1
@opt_wf = private unnamed_addr constant [10 x i8] c"wavefront\00", align 1
@opt_fd = private unnamed_addr constant [13 x i8] c"forcediffuse\00", align 1
@opt_seed = private unnamed_addr constant [5 x i8] c"seed\00", align 1
@opt_des = private unnamed_addr constant [22 x i8] c"displacementedgescale\00", align 1
@k_cs_cameraworld = private unnamed_addr constant [12 x i8] c"cameraworld\00", align 1
@opt_rcs_err = private unnamed_addr constant [32 x i8] c"Unknown rendercoordsys option.\0A\00", align 1
@opt_num_err = private unnamed_addr constant [34 x i8] c"Expected a numeric option value.\0A\00", align 1
@ax_err = private unnamed_addr constant [35 x i8] c"Invalid ActiveTransform argument.\0A\00", align 1

; Value / parameter name strings
@k_perspective = private unnamed_addr constant [12 x i8] c"perspective\00", align 1
@k_orthographic = private unnamed_addr constant [13 x i8] c"orthographic\00", align 1
@k_spherical = private unnamed_addr constant [10 x i8] c"spherical\00", align 1
@k_cylindrical = private unnamed_addr constant [12 x i8] c"cylindrical\00", align 1
@k_planar = private unnamed_addr constant [7 x i8] c"planar\00", align 1
@k_v1 = private unnamed_addr constant [3 x i8] c"v1\00", align 1
@k_v2 = private unnamed_addr constant [3 x i8] c"v2\00", align 1
@k_mapping = private unnamed_addr constant [8 x i8] c"mapping\00", align 1
@k_equirectangular = private unnamed_addr constant [16 x i8] c"equirectangular\00", align 1
@k_tempcutoff = private unnamed_addr constant [18 x i8] c"temperaturecutoff\00", align 1
@k_realistic = private unnamed_addr constant [10 x i8] c"realistic\00", align 1
@k_fov = private unnamed_addr constant [4 x i8] c"fov\00", align 1
@k_lensradius = private unnamed_addr constant [11 x i8] c"lensradius\00", align 1
@k_focaldistance = private unnamed_addr constant [14 x i8] c"focaldistance\00", align 1
@k_shutteropen = private unnamed_addr constant [12 x i8] c"shutteropen\00", align 1
@k_shutterclose = private unnamed_addr constant [13 x i8] c"shutterclose\00", align 1
@k_screenwindow = private unnamed_addr constant [13 x i8] c"screenwindow\00", align 1

@k_zsobol = private unnamed_addr constant [7 x i8] c"zsobol\00", align 1
@sam_randomization = private unnamed_addr constant [14 x i8] c"randomization\00", align 1
@sam_xsamples = private unnamed_addr constant [9 x i8] c"xsamples\00", align 1
@sam_ysamples = private unnamed_addr constant [9 x i8] c"ysamples\00", align 1
@sam_jitter = private unnamed_addr constant [7 x i8] c"jitter\00", align 1
@sam_permutedigits = private unnamed_addr constant [14 x i8] c"permutedigits\00", align 1
@sam_fastowen = private unnamed_addr constant [9 x i8] c"fastowen\00", align 1
@sam_owen = private unnamed_addr constant [5 x i8] c"owen\00", align 1
@sam_none = private unnamed_addr constant [5 x i8] c"none\00", align 1
@sam_error = private unnamed_addr constant [51 x i8] c"Invalid sampler randomization or stratified grid.\0A\00", align 1
@k_independent = private unnamed_addr constant [12 x i8] c"independent\00", align 1
@k_random = private unnamed_addr constant [7 x i8] c"random\00", align 1
@k_halton = private unnamed_addr constant [7 x i8] c"halton\00", align 1
@k_sobol = private unnamed_addr constant [6 x i8] c"sobol\00", align 1
@k_paddedsobol = private unnamed_addr constant [12 x i8] c"paddedsobol\00", align 1
@k_pmj02bn = private unnamed_addr constant [8 x i8] c"pmj02bn\00", align 1
@k_stratified = private unnamed_addr constant [11 x i8] c"stratified\00", align 1
@k_pixelsamples = private unnamed_addr constant [13 x i8] c"pixelsamples\00", align 1
@k_seed = private unnamed_addr constant [5 x i8] c"seed\00", align 1

@k_path = private unnamed_addr constant [5 x i8] c"path\00", align 1
@k_volpath = private unnamed_addr constant [8 x i8] c"volpath\00", align 1
@k_simplepath = private unnamed_addr constant [11 x i8] c"simplepath\00", align 1
@k_simplevolpath = private unnamed_addr constant [14 x i8] c"simplevolpath\00", align 1
@k_ao = private unnamed_addr constant [17 x i8] c"ambientocclusion\00", align 1
@k_ao_short = private unnamed_addr constant [3 x i8] c"ao\00", align 1
@k_lightpath = private unnamed_addr constant [10 x i8] c"lightpath\00", align 1
@k_randomwalk = private unnamed_addr constant [11 x i8] c"randomwalk\00", align 1
@k_bdpt = private unnamed_addr constant [5 x i8] c"bdpt\00", align 1
@k_mlt = private unnamed_addr constant [4 x i8] c"mlt\00", align 1
@k_sppm = private unnamed_addr constant [5 x i8] c"sppm\00", align 1
@k_nsamples = private unnamed_addr constant [9 x i8] c"nsamples\00", align 1
@k_maxdepth = private unnamed_addr constant [9 x i8] c"maxdepth\00", align 1
@k_regularize = private unnamed_addr constant [11 x i8] c"regularize\00", align 1
@k_lightsampler = private unnamed_addr constant [13 x i8] c"lightsampler\00", align 1
@k_cossample = private unnamed_addr constant [10 x i8] c"cossample\00", align 1
@k_maxdistance = private unnamed_addr constant [12 x i8] c"maxdistance\00", align 1
@k_samplelights = private unnamed_addr constant [13 x i8] c"samplelights\00", align 1
@k_samplebsdf = private unnamed_addr constant [11 x i8] c"samplebsdf\00", align 1
@k_chains = private unnamed_addr constant [7 x i8] c"chains\00", align 1
@k_largestepprobability = private unnamed_addr constant [21 x i8] c"largestepprobability\00", align 1
@k_bootstrapsamples = private unnamed_addr constant [17 x i8] c"bootstrapsamples\00", align 1
@k_mutationsperpixel = private unnamed_addr constant [18 x i8] c"mutationsperpixel\00", align 1
@k_photonsperiteration = private unnamed_addr constant [20 x i8] c"photonsperiteration\00", align 1
@k_uniform = private unnamed_addr constant [8 x i8] c"uniform\00", align 1
@k_exhaustive = private unnamed_addr constant [11 x i8] c"exhaustive\00", align 1
@k_power = private unnamed_addr constant [6 x i8] c"power\00", align 1
@k_bvh = private unnamed_addr constant [4 x i8] c"bvh\00", align 1
@k_kdtree = private unnamed_addr constant [7 x i8] c"kdtree\00", align 1
@k_sah = private unnamed_addr constant [4 x i8] c"sah\00", align 1
@k_middle = private unnamed_addr constant [7 x i8] c"middle\00", align 1
@k_equal = private unnamed_addr constant [6 x i8] c"equal\00", align 1
@k_splitmethod = private unnamed_addr constant [12 x i8] c"splitmethod\00", align 1
@k_maxprims = private unnamed_addr constant [9 x i8] c"maxprims\00", align 1
@k_maxnodeprims = private unnamed_addr constant [13 x i8] c"maxnodeprims\00", align 1
@k_intersectcost = private unnamed_addr constant [14 x i8] c"intersectcost\00", align 1
@k_traversalcost = private unnamed_addr constant [14 x i8] c"traversalcost\00", align 1
@k_emptybonus = private unnamed_addr constant [11 x i8] c"emptybonus\00", align 1
@k_hlbvh = private unnamed_addr constant [6 x i8] c"hlbvh\00", align 1

@k_emissionfilename = private unnamed_addr constant [17 x i8] c"emissionfilename\00", align 1
@err_unknown_color_space = private unnamed_addr constant [23 x i8] c": color space unknown\0A\00", align 1
@err_ply = private unnamed_addr constant [22 x i8] c"Cannot read PLY file \00", align 1
@missing_ply_name = private unnamed_addr constant [19 x i8] c"<missing filename>\00", align 1
@err_patch_image = private unnamed_addr constant [43 x i8] c"Cannot read bilinearmesh emissionfilename \00", align 1
@err_patch_end = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@k_filename = private unnamed_addr constant [9 x i8] c"filename\00", align 1
@k_xresolution = private unnamed_addr constant [12 x i8] c"xresolution\00", align 1
@k_yresolution = private unnamed_addr constant [12 x i8] c"yresolution\00", align 1
@err_empty_bounds = private unnamed_addr constant [21 x i8] c"Empty pixel bounds.\0A\00"
@k_cropwindow = private unnamed_addr constant [11 x i8] c"cropwindow\00", align 1
@k_pixelbounds = private unnamed_addr constant [12 x i8] c"pixelbounds\00", align 1
@k_savefp16 = private unnamed_addr constant [9 x i8] c"savefp16\00", align 1
@k_maxcomponentvalue = private unnamed_addr constant [18 x i8] c"maxcomponentvalue\00", align 1
@k_iso = private unnamed_addr constant [4 x i8] c"iso\00", align 1

@k_box = private unnamed_addr constant [4 x i8] c"box\00", align 1
@k_triangle = private unnamed_addr constant [9 x i8] c"triangle\00", align 1
@k_gaussian = private unnamed_addr constant [9 x i8] c"gaussian\00", align 1
@k_mitchell = private unnamed_addr constant [9 x i8] c"mitchell\00", align 1
@k_sinc = private unnamed_addr constant [5 x i8] c"sinc\00", align 1
@k_xradius = private unnamed_addr constant [8 x i8] c"xradius\00", align 1
@k_yradius = private unnamed_addr constant [8 x i8] c"yradius\00", align 1
@k_radius = private unnamed_addr constant [7 x i8] c"radius\00", align 1
@k_sigma = private unnamed_addr constant [6 x i8] c"sigma\00", align 1
@k_B = private unnamed_addr constant [2 x i8] c"B\00", align 1
@k_C = private unnamed_addr constant [2 x i8] c"C\00", align 1
@k_tau = private unnamed_addr constant [4 x i8] c"tau\00", align 1

@k_constant = private unnamed_addr constant [9 x i8] c"constant\00", align 1
@k_invert = private unnamed_addr constant [7 x i8] c"invert\00", align 1
@k_imagemap = private unnamed_addr constant [9 x i8] c"imagemap\00", align 1
@k_value = private unnamed_addr constant [6 x i8] c"value\00", align 1
@k_uscale = private unnamed_addr constant [7 x i8] c"uscale\00", align 1
@k_vscale = private unnamed_addr constant [7 x i8] c"vscale\00", align 1
@k_udelta = private unnamed_addr constant [7 x i8] c"udelta\00", align 1
@k_vdelta = private unnamed_addr constant [7 x i8] c"vdelta\00", align 1
@k_filter = private unnamed_addr constant [7 x i8] c"filter\00", align 1
@k_wrap = private unnamed_addr constant [5 x i8] c"wrap\00", align 1
@k_maxanisotropy = private unnamed_addr constant [14 x i8] c"maxanisotropy\00", align 1
@k_bilinear = private unnamed_addr constant [9 x i8] c"bilinear\00", align 1
@k_trilinear = private unnamed_addr constant [10 x i8] c"trilinear\00", align 1
@k_ewa = private unnamed_addr constant [4 x i8] c"ewa\00", align 1
@k_point = private unnamed_addr constant [6 x i8] c"point\00", align 1
@k_black = private unnamed_addr constant [6 x i8] c"black\00", align 1
@k_clamp = private unnamed_addr constant [6 x i8] c"clamp\00", align 1
@k_float = private unnamed_addr constant [6 x i8] c"float\00", align 1
@k_encoding = private unnamed_addr constant [9 x i8] c"encoding\00", align 1
@k_linear = private unnamed_addr constant [7 x i8] c"linear\00", align 1
@k_coordinatesystem = private unnamed_addr constant [17 x i8] c"coordinatesystem\00"
@k_camera_cs = private unnamed_addr constant [7 x i8] c"camera\00", align 1
@k_world_cs = private unnamed_addr constant [6 x i8] c"world\00", align 1

@k_type = private unnamed_addr constant [5 x i8] c"type\00", align 1
@k_diffuse = private unnamed_addr constant [8 x i8] c"diffuse\00", align 1
@k_conductor = private unnamed_addr constant [10 x i8] c"conductor\00", align 1
@k_dielectric = private unnamed_addr constant [11 x i8] c"dielectric\00", align 1
@k_difftrans = private unnamed_addr constant [20 x i8] c"diffusetransmission\00", align 1
@k_coateddiff = private unnamed_addr constant [14 x i8] c"coateddiffuse\00", align 1
@k_coatedcond = private unnamed_addr constant [16 x i8] c"coatedconductor\00", align 1
@k_interface = private unnamed_addr constant [10 x i8] c"interface\00", align 1
@k_none = private unnamed_addr constant [5 x i8] c"none\00", align 1
@s_warn_al_if = private unnamed_addr constant [71 x i8] c"Ignoring area light specification for shape with \22interface\22 material.\00", align 1
@k_hair = private unnamed_addr constant [5 x i8] c"hair\00", align 1
@k_thindiel = private unnamed_addr constant [15 x i8] c"thindielectric\00", align 1
@k_mix = private unnamed_addr constant [4 x i8] c"mix\00", align 1
@k_subsurface = private unnamed_addr constant [11 x i8] c"subsurface\00", align 1
@k_reflectance = private unnamed_addr constant [12 x i8] c"reflectance\00", align 1
@k_transmittance = private unnamed_addr constant [14 x i8] c"transmittance\00", align 1
@k_albedo = private unnamed_addr constant [7 x i8] c"albedo\00", align 1
@k_eta = private unnamed_addr constant [4 x i8] c"eta\00", align 1
@k_k = private unnamed_addr constant [2 x i8] c"k\00", align 1
@k_roughness = private unnamed_addr constant [10 x i8] c"roughness\00", align 1
@k_uroughness = private unnamed_addr constant [11 x i8] c"uroughness\00", align 1
@k_vroughness = private unnamed_addr constant [11 x i8] c"vroughness\00", align 1
@k_if_rough = private unnamed_addr constant [20 x i8] c"interface.roughness\00", align 1
@k_if_urough = private unnamed_addr constant [21 x i8] c"interface.uroughness\00", align 1
@k_if_vrough = private unnamed_addr constant [21 x i8] c"interface.vroughness\00", align 1
@k_if_eta = private unnamed_addr constant [14 x i8] c"interface.eta\00", align 1
@k_cd_rough = private unnamed_addr constant [20 x i8] c"conductor.roughness\00", align 1
@k_cd_urough = private unnamed_addr constant [21 x i8] c"conductor.uroughness\00", align 1
@k_cd_vrough = private unnamed_addr constant [21 x i8] c"conductor.vroughness\00", align 1
@k_cd_eta = private unnamed_addr constant [14 x i8] c"conductor.eta\00", align 1
@k_cd_k = private unnamed_addr constant [12 x i8] c"conductor.k\00", align 1
@k_thickness = private unnamed_addr constant [10 x i8] c"thickness\00", align 1
@k_remaprough = private unnamed_addr constant [15 x i8] c"remaproughness\00", align 1
@k_eumelanin = private unnamed_addr constant [10 x i8] c"eumelanin\00", align 1
@k_pheomelanin = private unnamed_addr constant [12 x i8] c"pheomelanin\00", align 1
@k_beta_m = private unnamed_addr constant [7 x i8] c"beta_m\00", align 1
@k_beta_n = private unnamed_addr constant [7 x i8] c"beta_n\00", align 1
@k_alpha = private unnamed_addr constant [6 x i8] c"alpha\00", align 1
@k_displacement = private unnamed_addr constant [13 x i8] c"displacement\00", align 1
@k_edgelength = private unnamed_addr constant [11 x i8] c"edgelength\00", align 1
@k_color = private unnamed_addr constant [6 x i8] c"color\00", align 1

@k_spot = private unnamed_addr constant [5 x i8] c"spot\00", align 1
@k_distant = private unnamed_addr constant [8 x i8] c"distant\00", align 1
@k_infinite = private unnamed_addr constant [9 x i8] c"infinite\00", align 1
@k_from = private unnamed_addr constant [5 x i8] c"from\00", align 1
@k_to = private unnamed_addr constant [3 x i8] c"to\00", align 1
@k_I = private unnamed_addr constant [2 x i8] c"I\00", align 1
@k_L = private unnamed_addr constant [2 x i8] c"L\00", align 1
@k_scale = private unnamed_addr constant [6 x i8] c"scale\00", align 1
@k_twosided = private unnamed_addr constant [9 x i8] c"twosided\00", align 1
@k_coneangle = private unnamed_addr constant [10 x i8] c"coneangle\00", align 1
@k_conedelta = private unnamed_addr constant [15 x i8] c"conedeltaangle\00", align 1

@k_trianglemesh = private unnamed_addr constant [13 x i8] c"trianglemesh\00", align 1
@k_plymesh = private unnamed_addr constant [8 x i8] c"plymesh\00", align 1
@k_P = private unnamed_addr constant [2 x i8] c"P\00", align 1
@k_N = private unnamed_addr constant [2 x i8] c"N\00", align 1
@k_uv = private unnamed_addr constant [3 x i8] c"uv\00", align 1
@k_st = private unnamed_addr constant [3 x i8] c"st\00", align 1
@single_triangle = private unnamed_addr constant [3 x i32] [i32 0, i32 1, i32 2], align 4
@k_indices = private unnamed_addr constant [8 x i8] c"indices\00", align 1

@k_sphere = private unnamed_addr constant [7 x i8] c"sphere\00", align 1
@k_disk = private unnamed_addr constant [5 x i8] c"disk\00", align 1
@k_cylinder = private unnamed_addr constant [9 x i8] c"cylinder\00", align 1
@k_curve = private unnamed_addr constant [6 x i8] c"curve\00", align 1
@k_flat = private unnamed_addr constant [5 x i8] c"flat\00", align 1
@k_ribbon = private unnamed_addr constant [7 x i8] c"ribbon\00", align 1
@k_width = private unnamed_addr constant [6 x i8] c"width\00", align 1
@k_width0 = private unnamed_addr constant [7 x i8] c"width0\00", align 1
@k_width1 = private unnamed_addr constant [7 x i8] c"width1\00", align 1
@k_splitdepth = private unnamed_addr constant [11 x i8] c"splitdepth\00", align 1
@k_zmin = private unnamed_addr constant [5 x i8] c"zmin\00", align 1
@k_zmax = private unnamed_addr constant [5 x i8] c"zmax\00", align 1
@k_phimax = private unnamed_addr constant [7 x i8] c"phimax\00", align 1
@k_height = private unnamed_addr constant [7 x i8] c"height\00", align 1
@k_innerradius = private unnamed_addr constant [12 x i8] c"innerradius\00", align 1

@k_homogeneous = private unnamed_addr constant [12 x i8] c"homogeneous\00", align 1
@k_uniformgrid = private unnamed_addr constant [12 x i8] c"uniformgrid\00", align 1
@k_rgbgrid = private unnamed_addr constant [8 x i8] c"rgbgrid\00", align 1
@k_cloud = private unnamed_addr constant [6 x i8] c"cloud\00", align 1
@k_sigma_a = private unnamed_addr constant [8 x i8] c"sigma_a\00", align 1
@k_sigma_s = private unnamed_addr constant [8 x i8] c"sigma_s\00", align 1
@k_Le = private unnamed_addr constant [3 x i8] c"Le\00", align 1
@k_Lescale = private unnamed_addr constant [8 x i8] c"Lescale\00", align 1
@k_g = private unnamed_addr constant [2 x i8] c"g\00", align 1
@k_p0 = private unnamed_addr constant [3 x i8] c"p0\00", align 1
@k_p1 = private unnamed_addr constant [3 x i8] c"p1\00", align 1
@k_nx = private unnamed_addr constant [3 x i8] c"nx\00", align 1
@k_ny = private unnamed_addr constant [3 x i8] c"ny\00", align 1
@k_nz = private unnamed_addr constant [3 x i8] c"nz\00", align 1
@k_density = private unnamed_addr constant [8 x i8] c"density\00", align 1
@k_temperature = private unnamed_addr constant [12 x i8] c"temperature\00", align 1
@k_tempoff = private unnamed_addr constant [18 x i8] c"temperatureoffset\00", align 1
@k_tempscale = private unnamed_addr constant [17 x i8] c"temperaturescale\00", align 1
@k_wispiness = private unnamed_addr constant [10 x i8] c"wispiness\00", align 1
@k_frequency = private unnamed_addr constant [10 x i8] c"frequency\00", align 1

; Phase 6 keywords
@k_lensfile = private unnamed_addr constant [9 x i8] c"lensfile\00", align 1
@k_aperture = private unnamed_addr constant [9 x i8] c"aperture\00", align 1
@k_apdiam = private unnamed_addr constant [17 x i8] c"aperturediameter\00", align 1
@k_focusdist = private unnamed_addr constant [14 x i8] c"focusdistance\00", align 1
@k_diagonal = private unnamed_addr constant [9 x i8] c"diagonal\00", align 1
declare ptr @pbrt_colorspace_get_named(ptr captures(none)) nounwind memory(read)
@k_nbuckets = private unnamed_addr constant [9 x i8] c"nbuckets\00"
@k_lambdamin = private unnamed_addr constant [10 x i8] c"lambdamin\00"
@k_lambdamax = private unnamed_addr constant [10 x i8] c"lambdamax\00"
@k_gbuffer = private unnamed_addr constant [8 x i8] c"gbuffer\00", align 1
@k_spectral = private unnamed_addr constant [9 x i8] c"spectral\00", align 1
@k_measured = private unnamed_addr constant [9 x i8] c"measured\00", align 1
@k_materials = private unnamed_addr constant [10 x i8] c"materials\00", align 1
@k_nmat1 = private unnamed_addr constant [15 x i8] c"namedmaterial1\00", align 1
@k_nmat2 = private unnamed_addr constant [15 x i8] c"namedmaterial2\00", align 1
@k_amount = private unnamed_addr constant [7 x i8] c"amount\00", align 1
@k_name = private unnamed_addr constant [5 x i8] c"name\00", align 1
@k_bilerp = private unnamed_addr constant [7 x i8] c"bilerp\00", align 1
@k_checkerboard = private unnamed_addr constant [13 x i8] c"checkerboard\00", align 1
@k_fbm = private unnamed_addr constant [4 x i8] c"fbm\00", align 1
@k_wrinkled = private unnamed_addr constant [9 x i8] c"wrinkled\00", align 1
@k_windy = private unnamed_addr constant [6 x i8] c"windy\00", align 1
@k_marble = private unnamed_addr constant [7 x i8] c"marble\00", align 1
@k_dots = private unnamed_addr constant [5 x i8] c"dots\00", align 1
@k_directionmix = private unnamed_addr constant [13 x i8] c"directionmix\00", align 1
@k_ptex = private unnamed_addr constant [5 x i8] c"ptex\00", align 1
@k_v00 = private unnamed_addr constant [4 x i8] c"v00\00", align 1
@k_v01 = private unnamed_addr constant [4 x i8] c"v01\00", align 1
@k_v10 = private unnamed_addr constant [4 x i8] c"v10\00", align 1
@k_v11 = private unnamed_addr constant [4 x i8] c"v11\00", align 1
@k_tex = private unnamed_addr constant [4 x i8] c"tex\00", align 1
@k_tex1 = private unnamed_addr constant [5 x i8] c"tex1\00", align 1
@k_tex2 = private unnamed_addr constant [5 x i8] c"tex2\00", align 1
@k_dimension = private unnamed_addr constant [10 x i8] c"dimension\00", align 1
@k_octaves = private unnamed_addr constant [8 x i8] c"octaves\00", align 1
@k_variation = private unnamed_addr constant [10 x i8] c"variation\00", align 1
@k_inside = private unnamed_addr constant [7 x i8] c"inside\00", align 1
@k_outside = private unnamed_addr constant [8 x i8] c"outside\00", align 1
@k_dir = private unnamed_addr constant [4 x i8] c"dir\00", align 1
@k_bilinearmesh = private unnamed_addr constant [13 x i8] c"bilinearmesh\00", align 1
@k_faceIndices = private unnamed_addr constant [12 x i8] c"faceIndices\00", align 1
@k_loopsubdiv = private unnamed_addr constant [11 x i8] c"loopsubdiv\00", align 1
@k_levels = private unnamed_addr constant [7 x i8] c"levels\00", align 1
@k_nanovdb = private unnamed_addr constant [8 x i8] c"nanovdb\00", align 1
@k_gridname = private unnamed_addr constant [9 x i8] c"gridname\00", align 1
@k_tempname = private unnamed_addr constant [16 x i8] c"temperaturename\00", align 1
@k_projection = private unnamed_addr constant [11 x i8] c"projection\00", align 1
@k_goniometric = private unnamed_addr constant [12 x i8] c"goniometric\00", align 1
@k_portal = private unnamed_addr constant [7 x i8] c"portal\00", align 1
@k_mapname = private unnamed_addr constant [8 x i8] c"mapname\00", align 1
@k_mfp = private unnamed_addr constant [4 x i8] c"mfp\00", align 1
@k_normalmap = private unnamed_addr constant [10 x i8] c"normalmap\00", align 1
@k_whitebalance = private unnamed_addr constant [13 x i8] c"whitebalance\00", align 1
@k_sensor = private unnamed_addr constant [7 x i8] c"sensor\00", align 1
@k_cie1931 = private unnamed_addr constant [8 x i8] c"cie1931\00", align 1

; ============================================================================
; Name Table (O(1) Open-Addressing FNV-1a Hash Table) & Graphics State Helpers
; Layout of arr: entry[0] = header { ptr null, i32 cap (power of 2), i32 0 },
;                entry[1..cap] = open-addressing slots { ptr name, i32 id, i32 hash }.
; ============================================================================

define internal i32 @fnv1a_32(ptr captures(none) %s) nounwind memory(read) alwaysinline {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %step ]
  %h = phi i32 [ -2128831035, %entry ], [ %h2, %step ] ; 0x811c9dc5
  %p = getelementptr inbounds i8, ptr %s, i64 %i
  %c = load i8, ptr %p, align 1
  %done = icmp eq i8 %c, 0
  br i1 %done, label %fin, label %step
step:
  %c32 = zext i8 %c to i32
  %h1 = xor i32 %h, %c32
  %h2 = mul i32 %h1, 16777619 ; 0x01000193
  %i1 = add nuw nsw i64 %i, 1
  br label %loop
fin:
  ret i32 %h
}

define internal void @name_table_put(ptr captures(none) %arr_p, ptr captures(none) %cnt_p, ptr captures(none) %cap_p, ptr captures(none) %name, i32 %id) nounwind {
entry:
  %bad_nm = icmp eq ptr %name, null
  br i1 %bad_nm, label %ret_v, label %start
start:
  %arr = load ptr, ptr %arr_p, align 8
  %cnt = load i32, ptr %cnt_p, align 4
  %cap = load i32, ptr %cap_p, align 4
  %cnt_p1 = add nuw nsw i32 %cnt, 1
  %load2 = shl i32 %cnt_p1, 1
  %no_arr = icmp eq ptr %arr, null
  %too_full = icmp sgt i32 %load2, %cap
  %need_grow = or i1 %no_arr, %too_full
  br i1 %need_grow, label %grow, label %probe_init

grow:
  %cap_hi = icmp sge i32 %cap, 268435456
  br i1 %cap_hi, label %ret_v, label %grow_ok
grow_ok:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 32, i32 %dbl
  %nc64 = zext i32 %ncap to i64
  %nc_p1 = add nuw nsw i64 %nc64, 1
  %nb = shl nuw nsw i64 %nc_p1, 4 ; 16 bytes per entry (+1 header slot)
  %narr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nb)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %ret_v, label %hdr_init
hdr_init:
  %hdr_cap = getelementptr inbounds %struct.PbrtNameEntry, ptr %narr, i64 0, i32 1
  store i32 %ncap, ptr %hdr_cap, align 4
  %has_o = icmp ne ptr %arr, null
  %has_oc = icmp sgt i32 %cap, 0
  %do_rehash = and i1 %has_o, %has_oc
  br i1 %do_rehash, label %rehash_init, label %st_new

rehash_init:
  %nmask = sub i32 %ncap, 1
  br label %rehash_loop
rehash_loop:
  %ri = phi i32 [ 0, %rehash_init ], [ %ri1, %rehash_next ]
  %rdone = icmp sge i32 %ri, %cap
  br i1 %rdone, label %st_new, label %rehash_chk
rehash_chk:
  %ri_s = add nuw nsw i32 %ri, 1
  %ri64 = zext i32 %ri_s to i64
  %oe = getelementptr inbounds %struct.PbrtNameEntry, ptr %arr, i64 %ri64
  %oen_p = getelementptr inbounds %struct.PbrtNameEntry, ptr %oe, i64 0, i32 0
  %oen = load ptr, ptr %oen_p, align 8
  %oe_ok = icmp ne ptr %oen, null
  br i1 %oe_ok, label %rehash_ins_init, label %rehash_next
rehash_ins_init:
  %oei_p = getelementptr inbounds %struct.PbrtNameEntry, ptr %oe, i64 0, i32 1
  %oeh_p = getelementptr inbounds %struct.PbrtNameEntry, ptr %oe, i64 0, i32 2
  %oei = load i32, ptr %oei_p, align 4
  %oeh = load i32, ptr %oeh_p, align 4
  %pos0 = and i32 %oeh, %nmask
  br label %rehash_probe
rehash_probe:
  %pos = phi i32 [ %pos0, %rehash_ins_init ], [ %pos_n, %rehash_probe_step ]
  %pos_s = add nuw nsw i32 %pos, 1
  %pos64 = zext i32 %pos_s to i64
  %ne = getelementptr inbounds %struct.PbrtNameEntry, ptr %narr, i64 %pos64
  %nen_p = getelementptr inbounds %struct.PbrtNameEntry, ptr %ne, i64 0, i32 0
  %nen = load ptr, ptr %nen_p, align 8
  %empty_s = icmp eq ptr %nen, null
  br i1 %empty_s, label %rehash_put, label %rehash_probe_step
rehash_probe_step:
  %pos_p1 = add i32 %pos, 1
  %pos_n = and i32 %pos_p1, %nmask
  br label %rehash_probe
rehash_put:
  %nei_p = getelementptr inbounds %struct.PbrtNameEntry, ptr %ne, i64 0, i32 1
  %neh_p = getelementptr inbounds %struct.PbrtNameEntry, ptr %ne, i64 0, i32 2
  store ptr %oen, ptr %nen_p, align 8
  store i32 %oei, ptr %nei_p, align 4
  store i32 %oeh, ptr %neh_p, align 4
  br label %rehash_next
rehash_next:
  %ri1 = add nuw nsw i32 %ri, 1
  br label %rehash_loop

st_new:
  call void @lml_free(ptr %arr)
  store ptr %narr, ptr %arr_p, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %probe_init

probe_init:
  %cur = phi ptr [ %arr, %start ], [ %narr, %st_new ]
  %cur_cap = phi i32 [ %cap, %start ], [ %ncap, %st_new ]
  %mask = sub i32 %cur_cap, 1
  %h = call i32 @fnv1a_32(ptr %name)
  %idx0 = and i32 %h, %mask
  br label %probe_loop

probe_loop:
  %idx = phi i32 [ %idx0, %probe_init ], [ %idx_n, %probe_next ]
  %idx_s = add nuw nsw i32 %idx, 1
  %idx64 = zext i32 %idx_s to i64
  %ep = getelementptr inbounds %struct.PbrtNameEntry, ptr %cur, i64 %idx64
  %np = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 0
  %en = load ptr, ptr %np, align 8
  %is_empty = icmp eq ptr %en, null
  br i1 %is_empty, label %insert_new, label %chk_hash

chk_hash:
  %hp = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 2
  %eh = load i32, ptr %hp, align 4
  %heq = icmp eq i32 %eh, %h
  br i1 %heq, label %cmp_nm, label %probe_next

cmp_nm:
  %eq = call i32 @lml_str_eq(ptr %en, ptr %name)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %overwrite, label %probe_next

overwrite:
  %ip = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 1
  store i32 %id, ptr %ip, align 4
  ret void

probe_next:
  %idx_p1 = add i32 %idx, 1
  %idx_n = and i32 %idx_p1, %mask
  br label %probe_loop

insert_new:
  %dup = call ptr @pbrt_strdup(ptr %name)
  %dup_null = icmp eq ptr %dup, null
  br i1 %dup_null, label %ret_v, label %store_ent
store_ent:
  %di = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 1
  %dh = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 2
  store ptr %dup, ptr %np, align 8
  store i32 %id, ptr %di, align 4
  store i32 %h, ptr %dh, align 4
  store i32 %cnt_p1, ptr %cnt_p, align 4
  br label %ret_v
ret_v:
  ret void
}

define internal i32 @name_table_find(ptr captures(none) %arr, i32 %cnt, ptr captures(none) %name) nounwind memory(read) {
entry:
  %bad0 = icmp eq ptr %name, null
  %bad1 = icmp eq ptr %arr, null
  %bad2 = icmp sle i32 %cnt, 0
  %bad01 = or i1 %bad0, %bad1
  %bad = or i1 %bad01, %bad2
  br i1 %bad, label %nf, label %ld_cap
ld_cap:
  %hdr_cap = getelementptr inbounds %struct.PbrtNameEntry, ptr %arr, i64 0, i32 1
  %cap = load i32, ptr %hdr_cap, align 4
  %cap_bad = icmp sle i32 %cap, 0
  br i1 %cap_bad, label %nf, label %probe_init
probe_init:
  %mask = sub i32 %cap, 1
  %h = call i32 @fnv1a_32(ptr %name)
  %idx0 = and i32 %h, %mask
  br label %loop
loop:
  %idx = phi i32 [ %idx0, %probe_init ], [ %idx_n, %next ]
  %idx_s = add nuw nsw i32 %idx, 1
  %idx64 = zext i32 %idx_s to i64
  %ep = getelementptr inbounds %struct.PbrtNameEntry, ptr %arr, i64 %idx64
  %np = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 0
  %en = load ptr, ptr %np, align 8
  %is_empty = icmp eq ptr %en, null
  br i1 %is_empty, label %nf, label %chk_h
chk_h:
  %hp = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 2
  %eh = load i32, ptr %hp, align 4
  %heq = icmp eq i32 %eh, %h
  br i1 %heq, label %cmp_en, label %next
cmp_en:
  %eq = call i32 @lml_str_eq(ptr %en, ptr %name)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %found, label %next
found:
  %ip = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 1
  %id = load i32, ptr %ip, align 4
  ret i32 %id
next:
  %idx_p1 = add i32 %idx, 1
  %idx_n = and i32 %idx_p1, %mask
  br label %loop
nf:
  ret i32 -1
}

define internal void @name_table_free(ptr %arr, i32 %cnt) nounwind {
entry:
  %is_n = icmp eq ptr %arr, null
  br i1 %is_n, label %done, label %ld_cap
ld_cap:
  %hdr_cap = getelementptr inbounds %struct.PbrtNameEntry, ptr %arr, i64 0, i32 1
  %cap = load i32, ptr %hdr_cap, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %ld_cap ], [ %i1, %step ]
  %d = icmp sge i32 %i, %cap
  br i1 %d, label %free_a, label %step
step:
  %is = add nuw nsw i32 %i, 1
  %i64 = zext i32 %is to i64
  %ep = getelementptr inbounds %struct.PbrtNameEntry, ptr %arr, i64 %i64
  %np = getelementptr inbounds %struct.PbrtNameEntry, ptr %ep, i64 0, i32 0
  %en = load ptr, ptr %np, align 8
  call void @lml_free(ptr %en)
  %i1 = add nuw nsw i32 %i, 1
  br label %loop
free_a:
  call void @lml_free(ptr %arr)
  br label %done
done:
  ret void
}

; ============================================================================
; MIPMap Deduplication Cache (O(1) Open-Addressing FNV-1a Hash Index) & Helpers
; ============================================================================

; The encoding spelling is "gamma <value>". Parse as binary64 once, then
; narrow only in FP32, matching the other CPU renderers.
define dso_local float @pbrt_texture_gamma(ptr captures(address_is_null) %text) nounwind {
entry:
  %exists = icmp ne ptr %text, null
  br i1 %exists, label %length, label %none
length:
  %n = call i32 @lml_str_len(ptr %text)
  %long = icmp sgt i32 %n, 6
  br i1 %long, label %prefix, label %none
prefix:
  %p4 = getelementptr i8, ptr %text, i64 4
  %first = load i32, ptr %text, align 1
  %word = or i32 %first, 32
  %rest = load i16, ptr %p4, align 1
  %a = icmp eq i32 %word, 1835884903
  %b = icmp eq i16 %rest, 8289
  %tag = and i1 %a, %b
  br i1 %tag, label %parse, label %none
parse:
  %data = getelementptr i8, ptr %text, i64 6
  %count = sub i32 %n, 6
  %len = zext i32 %count to i64
  %bits = call i64 @pbrt_number_bits(ptr %data, i64 %len, i1 false, i1 true)
  %value = bitcast i64 %bits to double
  %gamma = fptrunc double %value to float
  %positive = fcmp ogt float %gamma, 0.0
  %finite = fcmp olt float %gamma, f0x7F800000
  %valid = and i1 %positive, %finite
  %result = select i1 %valid, float %gamma, float 0.0
  ret float %result
none:
  ret float 0.0
}

define internal i32 @mip_cache_hash(ptr captures(none) %path, i32 %wrap, i32 %fmode, float %max_an, i32 %is_lin, float %gamma) nounwind memory(read) alwaysinline {
entry:
  %h0 = call i32 @fnv1a_32(ptr %path)
  %az = fcmp oeq float %max_an, 0.0
  %ab0 = bitcast float %max_an to i32
  %ab = select i1 %az, i32 0, i32 %ab0
  %x1 = xor i32 %h0, %wrap
  %h1 = mul i32 %x1, 16777619
  %x2 = xor i32 %h1, %fmode
  %h2 = mul i32 %x2, 16777619
  %x3 = xor i32 %h2, %ab
  %h3 = mul i32 %x3, 16777619
  %x4 = xor i32 %h3, %is_lin
  %hash = mul i32 %x4, 16777619
  %gb = bitcast float %gamma to i32
  %x5 = xor i32 %hash, %gb
  %h4 = mul i32 %x5, 16777619
  %sh = lshr i32 %h4, 16
  %hf = xor i32 %h4, %sh
  ret i32 %hf
}

define internal void @mip_ht_insert_one(ptr captures(none) %ht, i32 %mask, i32 %h, i32 %idx_p1) nounwind alwaysinline {
entry:
  %p0 = and i32 %h, %mask
  br label %probe
probe:
  %pos = phi i32 [ %p0, %entry ], [ %pos_n, %step ]
  %pos64 = zext i32 %pos to i64
  %sp = getelementptr inbounds i32, ptr %ht, i64 %pos64
  %v = load i32, ptr %sp, align 4
  %emp = icmp eq i32 %v, 0
  br i1 %emp, label %put, label %step
step:
  %p1 = add i32 %pos, 1
  %pos_n = and i32 %p1, %mask
  br label %probe
put:
  store i32 %idx_p1, ptr %sp, align 4
  ret void
}

define internal ptr @mip_cache_find(ptr captures(none) %ctx, ptr captures(none) %path, i32 %wrap, i32 %fmode, float %max_an, i32 %is_lin, float %gamma) nounwind memory(read) {
entry:
  %bad_p = icmp eq ptr %path, null
  br i1 %bad_p, label %nf, label %ld
ld:
  %ap = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 48
  %np = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 49
  %htp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 60
  %hcp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 61
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %ht = load ptr, ptr %htp, align 8
  %hcap = load i32, ptr %hcp, align 4
  %no_a = icmp eq ptr %arr, null
  %no_c = icmp sle i32 %cnt, 0
  %skip = or i1 %no_a, %no_c
  br i1 %skip, label %nf, label %chk_ht

chk_ht:
  %has_ht = icmp ne ptr %ht, null
  %has_hc = icmp sgt i32 %hcap, 0
  %use_ht = and i1 %has_ht, %has_hc
  br i1 %use_ht, label %ht_init, label %lin_loop

ht_init:
  %mask = sub i32 %hcap, 1
  %h = call i32 @mip_cache_hash(ptr %path, i32 %wrap, i32 %fmode, float %max_an, i32 %is_lin, float %gamma)
  %pos0 = and i32 %h, %mask
  br label %ht_loop

ht_loop:
  %pos = phi i32 [ %pos0, %ht_init ], [ %pos_n, %ht_next ]
  %pos64 = zext i32 %pos to i64
  %slp = getelementptr inbounds i32, ptr %ht, i64 %pos64
  %slv = load i32, ptr %slp, align 4
  %is_emp = icmp eq i32 %slv, 0
  br i1 %is_emp, label %nf, label %ht_chk

ht_chk:
  %eidx = sub nuw nsw i32 %slv, 1
  %eidx64 = zext i32 %eidx to i64
  %ep = getelementptr inbounds %struct.MipCacheEntry, ptr %arr, i64 %eidx64
  %ewp = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 1
  %efp = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 2
  %eap = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 3
  %elp = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 7
  %ew = load i32, ptr %ewp, align 4
  %ef = load i32, ptr %efp, align 4
  %ea = load float, ptr %eap, align 4
  %el = load i32, ptr %elp, align 4
  %ok_w = icmp eq i32 %ew, %wrap
  %ok_f = icmp eq i32 %ef, %fmode
  %ok_a = fcmp oeq float %ea, %max_an
  %egp = getelementptr %struct.MipCacheEntry, ptr %ep, i64 0, i32 8
  %eg = load float, ptr %egp, align 4
  %ok_gamma = fcmp oeq float %eg, %gamma
  %ok_flag = icmp eq i32 %el, %is_lin
  %ok_l = and i1 %ok_gamma, %ok_flag
  %ok_wf = and i1 %ok_w, %ok_f
  %ok_al = and i1 %ok_a, %ok_l
  %ok_sc = and i1 %ok_wf, %ok_al
  br i1 %ok_sc, label %ht_path, label %ht_next

ht_path:
  %epp = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 0
  %epath = load ptr, ptr %epp, align 8
  %ep_ok = icmp ne ptr %epath, null
  br i1 %ep_ok, label %ht_cmp, label %ht_next
ht_cmp:
  %eq = call i32 @lml_str_eq(ptr %epath, ptr %path)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %ht_found, label %ht_next
ht_found:
  %mmp = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 4
  %mm = load ptr, ptr %mmp, align 8
  ret ptr %mm
ht_next:
  %pos_p1 = add i32 %pos, 1
  %pos_n = and i32 %pos_p1, %mask
  br label %ht_loop

lin_loop:
  %i = phi i32 [ 0, %chk_ht ], [ %i1, %lin_next ]
  %done = icmp sge i32 %i, %cnt
  br i1 %done, label %nf, label %lin_chk
lin_chk:
  %i64 = sext i32 %i to i64
  %lep = getelementptr inbounds %struct.MipCacheEntry, ptr %arr, i64 %i64
  %lewp = getelementptr inbounds %struct.MipCacheEntry, ptr %lep, i64 0, i32 1
  %lefp = getelementptr inbounds %struct.MipCacheEntry, ptr %lep, i64 0, i32 2
  %leap = getelementptr inbounds %struct.MipCacheEntry, ptr %lep, i64 0, i32 3
  %lelp = getelementptr inbounds %struct.MipCacheEntry, ptr %lep, i64 0, i32 7
  %lew = load i32, ptr %lewp, align 4
  %lef = load i32, ptr %lefp, align 4
  %lea = load float, ptr %leap, align 4
  %lel = load i32, ptr %lelp, align 4
  %lok_w = icmp eq i32 %lew, %wrap
  %lok_f = icmp eq i32 %lef, %fmode
  %lok_a = fcmp oeq float %lea, %max_an
  %legp = getelementptr %struct.MipCacheEntry, ptr %lep, i64 0, i32 8
  %leg = load float, ptr %legp, align 4
  %lok_gamma = fcmp oeq float %leg, %gamma
  %lok_flag = icmp eq i32 %lel, %is_lin
  %lok_l = and i1 %lok_gamma, %lok_flag
  %lok_wf = and i1 %lok_w, %lok_f
  %lok_al = and i1 %lok_a, %lok_l
  %lok_sc = and i1 %lok_wf, %lok_al
  br i1 %lok_sc, label %lin_path, label %lin_next
lin_path:
  %lepp = getelementptr inbounds %struct.MipCacheEntry, ptr %lep, i64 0, i32 0
  %lepath = load ptr, ptr %lepp, align 8
  %lep_ok = icmp ne ptr %lepath, null
  br i1 %lep_ok, label %lin_cmp, label %lin_next
lin_cmp:
  %leq = call i32 @lml_str_eq(ptr %lepath, ptr %path)
  %lhit = icmp ne i32 %leq, 0
  br i1 %lhit, label %lin_found, label %lin_next
lin_found:
  %lmmp = getelementptr inbounds %struct.MipCacheEntry, ptr %lep, i64 0, i32 4
  %lmm = load ptr, ptr %lmmp, align 8
  ret ptr %lmm
lin_next:
  %i1 = add nuw nsw i32 %i, 1
  br label %lin_loop
nf:
  ret ptr null
}

define internal i32 @mip_cache_put(ptr captures(none) %ctx, ptr captures(none) %path, i32 %wrap, i32 %fmode, float %max_an, ptr %mm, i32 %is_lin, float %gamma) nounwind {
entry:
  %b0 = icmp eq ptr %path, null
  %b1 = icmp eq ptr %mm, null
  %bad = or i1 %b0, %b1
  br i1 %bad, label %ret_fail, label %start
start:
  %ap = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 48
  %np = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 49
  %cp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 50
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %need0 = icmp sge i32 %cnt, %cap
  %no_a = icmp eq ptr %arr, null
  %need = or i1 %need0, %no_a
  br i1 %need, label %grow, label %append
grow:
  %cap_hi = icmp sge i32 %cap, 1073741823
  br i1 %cap_hi, label %ret_fail, label %grow_ok
grow_ok:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 16, i32 %dbl
  %nc64 = zext i32 %ncap to i64
  %eszp = getelementptr %struct.MipCacheEntry, ptr null, i64 1
  %esz = ptrtoint ptr %eszp to i64
  %nb = mul i64 %nc64, %esz
  %narr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nb)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %ret_fail, label %chk_cp
chk_cp:
  %has_o = icmp ne ptr %arr, null
  %has_c = icmp sgt i32 %cnt, 0
  %do_cp = and i1 %has_o, %has_c
  br i1 %do_cp, label %cp_o, label %st_n
cp_o:
  %c64 = zext i32 %cnt to i64
  %ob = mul i64 %c64, %esz
  call void @llvm.memcpy.p0.p0.i64(ptr %narr, ptr %arr, i64 %ob, i1 false)
  br label %st_n
st_n:
  call void @lml_free(ptr %arr)
  store ptr %narr, ptr %ap, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %append
append:
  %cur = phi ptr [ %arr, %start ], [ %narr, %st_n ]
  %dup = call ptr @pbrt_strdup(ptr %path)
  %dup_n = icmp eq ptr %dup, null
  br i1 %dup_n, label %ret_fail, label %st_ent
st_ent:
  %idx = sext i32 %cnt to i64
  %dst = getelementptr inbounds %struct.MipCacheEntry, ptr %cur, i64 %idx
  %d0 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 0
  %d1 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 1
  %d2 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 2
  %d3 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 3
  %d4 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 4
  %d5 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 5
  %d6 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 6
  %d7 = getelementptr inbounds %struct.MipCacheEntry, ptr %dst, i64 0, i32 7
  store ptr %dup, ptr %d0, align 8
  store i32 %wrap, ptr %d1, align 4
  store i32 %fmode, ptr %d2, align 4
  store float %max_an, ptr %d3, align 4
  store ptr %mm, ptr %d4, align 8
  store i32 0, ptr %d5, align 4
  store i32 0, ptr %d6, align 4
  store i32 %is_lin, ptr %d7, align 4
  %d8 = getelementptr %struct.MipCacheEntry, ptr %dst, i64 0, i32 8
  store float %gamma, ptr %d8, align 4
  %cnt1 = add nuw nsw i32 %cnt, 1
  store i32 %cnt1, ptr %np, align 4

  ; Maintain open-addressing hash index (load factor <= 50%)
  %htp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 60
  %hcp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 61
  %ht = load ptr, ptr %htp, align 8
  %hcap = load i32, ptr %hcp, align 4
  %load2 = shl i32 %cnt1, 1
  %ht_n = icmp eq ptr %ht, null
  %ht_full = icmp sgt i32 %load2, %hcap
  %ht_need = or i1 %ht_n, %ht_full
  br i1 %ht_need, label %ht_grow, label %ht_ins

ht_grow:
  %hc_hi = icmp sge i32 %hcap, 268435456
  br i1 %hc_hi, label %ret_ok, label %ht_grow_ok
ht_grow_ok:
  %hc_z = icmp sle i32 %hcap, 0
  %hc_dbl = shl i32 %hcap, 1
  %nhc0 = select i1 %hc_z, i32 32, i32 %hc_dbl
  %nhc_lt = icmp slt i32 %nhc0, %load2
  br label %ht_cap_chk
ht_cap_chk:
  %nhc = phi i32 [ %nhc0, %ht_grow_ok ], [ %nhc_n, %ht_cap_step ]
  %nhc_ok = icmp sge i32 %nhc, %load2
  br i1 %nhc_ok, label %ht_alloc, label %ht_cap_step
ht_cap_step:
  %nhc_n = shl i32 %nhc, 1
  br label %ht_cap_chk
ht_alloc:
  %nhc64 = zext i32 %nhc to i64
  %nhb = shl nuw nsw i64 %nhc64, 2
  %nht = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nhb)
  %nht_n = icmp eq ptr %nht, null
  br i1 %nht_n, label %ret_ok, label %ht_rehash_init
ht_rehash_init:
  %nmask = sub i32 %nhc, 1
  br label %ht_rehash
ht_rehash:
  %ri = phi i32 [ 0, %ht_rehash_init ], [ %ri1, %ht_rehash_next ]
  %rd = icmp sge i32 %ri, %cnt1
  br i1 %rd, label %ht_commit, label %ht_rehash_step
ht_rehash_step:
  %ri64 = zext i32 %ri to i64
  %re = getelementptr inbounds %struct.MipCacheEntry, ptr %cur, i64 %ri64
  %r0p = getelementptr inbounds %struct.MipCacheEntry, ptr %re, i64 0, i32 0
  %r1p = getelementptr inbounds %struct.MipCacheEntry, ptr %re, i64 0, i32 1
  %r2p = getelementptr inbounds %struct.MipCacheEntry, ptr %re, i64 0, i32 2
  %r3p = getelementptr inbounds %struct.MipCacheEntry, ptr %re, i64 0, i32 3
  %r7p = getelementptr inbounds %struct.MipCacheEntry, ptr %re, i64 0, i32 7
  %r_path = load ptr, ptr %r0p, align 8
  %r_w = load i32, ptr %r1p, align 4
  %r_f = load i32, ptr %r2p, align 4
  %r_a = load float, ptr %r3p, align 4
  %r_l = load i32, ptr %r7p, align 4
  %r8p = getelementptr %struct.MipCacheEntry, ptr %re, i64 0, i32 8
  %r_g = load float, ptr %r8p, align 4
  %rh = call i32 @mip_cache_hash(ptr %r_path, i32 %r_w, i32 %r_f, float %r_a, i32 %r_l, float %r_g)
  %ri_p1 = add nuw nsw i32 %ri, 1
  call void @mip_ht_insert_one(ptr %nht, i32 %nmask, i32 %rh, i32 %ri_p1)
  br label %ht_rehash_next
ht_rehash_next:
  %ri1 = add nuw nsw i32 %ri, 1
  br label %ht_rehash
ht_commit:
  call void @lml_free(ptr %ht)
  store ptr %nht, ptr %htp, align 8
  store i32 %nhc, ptr %hcp, align 4
  br label %ret_ok

ht_ins:
  %hmask = sub i32 %hcap, 1
  %hh = call i32 @mip_cache_hash(ptr %dup, i32 %wrap, i32 %fmode, float %max_an, i32 %is_lin, float %gamma)
  call void @mip_ht_insert_one(ptr %ht, i32 %hmask, i32 %hh, i32 %cnt1)
  br label %ret_ok

ret_ok:
  ret i32 1
ret_fail:
  ret i32 0
}

define internal void @mip_cache_free(ptr captures(none) %ctx) nounwind {
entry:
  %ap = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 48
  %np = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 49
  %cp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 50
  %htp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 60
  %hcp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 61
  %ht = load ptr, ptr %htp, align 8
  call void @lml_free(ptr %ht)
  store ptr null, ptr %htp, align 8
  store i32 0, ptr %hcp, align 4
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %is_n = icmp eq ptr %arr, null
  br i1 %is_n, label %done, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %step ]
  %d = icmp sge i32 %i, %cnt
  br i1 %d, label %free_a, label %step
step:
  %i64 = sext i32 %i to i64
  %ep = getelementptr inbounds %struct.MipCacheEntry, ptr %arr, i64 %i64
  %epp = getelementptr inbounds %struct.MipCacheEntry, ptr %ep, i64 0, i32 0
  %epath = load ptr, ptr %epp, align 8
  call void @lml_free(ptr %epath)
  %i1 = add nuw nsw i32 %i, 1
  br label %loop
free_a:
  call void @lml_free(ptr %arr)
  store ptr null, ptr %ap, align 8
  store i32 0, ptr %np, align 4
  store i32 0, ptr %cp, align 4
  br label %done
done:
  ret void
}

; ============================================================================
; Deferred Parallel PLY Loading, Texture Decoding & Prototype Finalization
; ============================================================================

define internal i32 @ply_queue_push(ptr %ctx, ptr %path_owned, ptr %ctm, ptr %proto, i32 %mesh_idx, i32 %skip_xform) nounwind {
entry:
  %bad_p = icmp eq ptr %path_owned, null
  br i1 %bad_p, label %ret_fail, label %start
start:
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 52
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 53
  %cp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 54
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %need0 = icmp sge i32 %cnt, %cap
  %no_a = icmp eq ptr %arr, null
  %need = or i1 %need0, %no_a
  br i1 %need, label %grow, label %append
grow:
  %cap_hi = icmp sge i32 %cap, 1073741823
  br i1 %cap_hi, label %ret_fail, label %grow_ok
grow_ok:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 32, i32 %dbl
  %nc64 = zext i32 %ncap to i64
  %eszp = getelementptr %struct.DeferredPly, ptr null, i64 1
  %esz = ptrtoint ptr %eszp to i64
  %nb = mul i64 %nc64, %esz
  %narr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nb)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %ret_fail, label %chk_cp
chk_cp:
  %has_o = icmp ne ptr %arr, null
  %has_c = icmp sgt i32 %cnt, 0
  %do_cp = and i1 %has_o, %has_c
  br i1 %do_cp, label %cp_o, label %st_n
cp_o:
  %c64 = zext i32 %cnt to i64
  %ob = mul i64 %c64, %esz
  call void @llvm.memcpy.p0.p0.i64(ptr %narr, ptr %arr, i64 %ob, i1 false)
  br label %st_n
st_n:
  call void @lml_free(ptr %arr)
  store ptr %narr, ptr %ap, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %append
append:
  %cur = phi ptr [ %arr, %start ], [ %narr, %st_n ]
  %idx = sext i32 %cnt to i64
  %dst = getelementptr %struct.DeferredPly, ptr %cur, i64 %idx
  %d0 = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 0, i32 0
  %d1 = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 1
  %d2 = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 2
  %d3 = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 3
  %d4 = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 4
  %d5 = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 5
  store %struct.LmlPlyTriQuadMesh zeroinitializer, ptr %d5, align 8
  %location = getelementptr %struct.DeferredPly, ptr %dst, i64 0, i32 0, i32 1
  store ptr null, ptr %location, align 8
  store ptr %path_owned, ptr %d0, align 8
  call void @llvm.memcpy.p0.p0.i64(ptr %d1, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  store ptr %proto, ptr %d2, align 8
  store i32 %mesh_idx, ptr %d3, align 4
  store i32 %skip_xform, ptr %d4, align 4
  %cnt1 = add i32 %cnt, 1
  store i32 %cnt1, ptr %np, align 4
  ret i32 1
ret_fail:
  ret i32 0
}

define internal void @ply_queue_free(ptr %ctx) nounwind {
entry:
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 52
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 53
  %cp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 54
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %is_n = icmp eq ptr %arr, null
  br i1 %is_n, label %done, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %step ]
  %d = icmp sge i32 %i, %cnt
  br i1 %d, label %free_a, label %step
step:
  %i64 = sext i32 %i to i64
  %ep = getelementptr %struct.DeferredPly, ptr %arr, i64 %i64
  %epp = getelementptr %struct.DeferredPly, ptr %ep, i64 0, i32 0, i32 0
  %epath = load ptr, ptr %epp, align 8
  call void @lml_free(ptr %epath)
  %slot = getelementptr %struct.DeferredPly, ptr %ep, i64 0, i32 0, i32 1
  %location = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %location)
  %i1 = add i32 %i, 1
  br label %loop
free_a:
  call void @lml_free(ptr %arr)
  store ptr null, ptr %ap, align 8
  store i32 0, ptr %np, align 4
  store i32 0, ptr %cp, align 4
  br label %done
done:
  ret void
}

define internal void @load_ply_worker(i64 %start, i64 %end, i32 %tid, ptr %job) nounwind {
entry:
  %tmp_mesh = alloca %struct.PbrtTriMesh, align 8
  %sc_p = getelementptr %struct.PlyJobCtx, ptr %job, i64 0, i32 0
  %ent_p = getelementptr %struct.PlyJobCtx, ptr %job, i64 0, i32 1
  %sc = load ptr, ptr %sc_p, align 8
  %entries = load ptr, ptr %ent_p, align 8
  %mszp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %e = getelementptr %struct.DeferredPly, ptr %entries, i64 %i
  %ep_p = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 0, i32 0
  %ctm = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 1
  %ctm_m = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0
  %pr_p = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 2
  %mi_p = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 3
  %sx_p = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 4
  %path = load ptr, ptr %ep_p, align 8
  call void @llvm.memset.p0.i64(ptr %tmp_mesh, i8 0, i64 %msz, i1 false)
  %sx = load i32, ptr %sx_p, align 4
  %displace = trunc i32 %sx to i1
  br i1 %displace, label %triangulate, label %mixed
triangulate:
  ; Like upstream, geometric displacement operates on triangles in object space.
  %ply_ok = call i1 @read_displaced_ply(ptr %path, ptr %tmp_mesh)
  br i1 %ply_ok, label %xform, label %read_failed
mixed:
  %tq = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 5
  %valid = call i1 @read_ply_faces(ptr %path, ptr %tq, i1 false)
  br i1 %valid, label %check_quads, label %read_failed
check_quads:
  %nqp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 8
  %nq = load i32, ptr %nqp, align 4
  %pending = icmp ne i32 %nq, 0
  br i1 %pending, label %next, label %triangles
triangles:
  %taken = call i1 @take_triangles(ptr %tmp_mesh, ptr %tq)
  call void @lml_ply_triquad_free(ptr %tq)
  br i1 %taken, label %xform, label %read_failed
xform:
  %pnvp = getelementptr %struct.PbrtTriMesh, ptr %tmp_mesh, i64 0, i32 0
  %pntp = getelementptr %struct.PbrtTriMesh, ptr %tmp_mesh, i64 0, i32 1
  %pPp = getelementptr %struct.PbrtTriMesh, ptr %tmp_mesh, i64 0, i32 2
  %pNp = getelementptr %struct.PbrtTriMesh, ptr %tmp_mesh, i64 0, i32 3
  %pUVp = getelementptr %struct.PbrtTriMesh, ptr %tmp_mesh, i64 0, i32 4
  %pIp = getelementptr %struct.PbrtTriMesh, ptr %tmp_mesh, i64 0, i32 5
  %pnv = load i32, ptr %pnvp, align 4
  %pnt = load i32, ptr %pntp, align 4
  %pP_buf = load ptr, ptr %pPp, align 8
  %pN_buf = load ptr, ptr %pNp, align 8
  %pUV_buf = load ptr, ptr %pUVp, align 8
  %pI_buf = load ptr, ptr %pIp, align 8
  %sx_raw = load i32, ptr %sx_p, align 4
  %skip_xf = and i32 %sx_raw, 1
  %ply_neg_b = and i32 %sx_raw, 2
  %ply_do_neg = icmp ne i32 %ply_neg_b, 0
  %want_xf = icmp eq i32 %skip_xf, 0
  %has_pv0 = icmp sgt i32 %pnv, 0
  %has_pPb = icmp ne ptr %pP_buf, null
  %has_pv1 = and i1 %has_pv0, %has_pPb
  %has_pv = and i1 %has_pv1, %want_xf
  br i1 %has_pv, label %xf_hoist, label %commit_chk_neg

xf_hoist:
  ; Hoist 4x4 %ctm rows into <4 x float> registers ONCE per PLY mesh + fast identity / affine paths
  %ctm_mi = getelementptr inbounds %struct.Transform, ptr %ctm, i64 0, i32 1
  %has_pN = icmp ne ptr %pN_buf, null
  %pnv64 = sext i32 %pnv to i64
  %mr0p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 0
  %mr1p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 1
  %mr2p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 2
  %mr3p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_m, i64 0, i32 0, i64 3
  %mr0 = load <4 x float>, ptr %mr0p, align 4
  %mr1 = load <4 x float>, ptr %mr1p, align 4
  %mr2 = load <4 x float>, ptr %mr2p, align 4
  %mr3 = load <4 x float>, ptr %mr3p, align 4
  %ne0 = fcmp une <4 x float> %mr0, <float 1.0, float 0.0, float 0.0, float 0.0>
  %ne1 = fcmp une <4 x float> %mr1, <float 0.0, float 1.0, float 0.0, float 0.0>
  %ne2 = fcmp une <4 x float> %mr2, <float 0.0, float 0.0, float 1.0, float 0.0>
  %ne3 = fcmp une <4 x float> %mr3, <float 0.0, float 0.0, float 0.0, float 1.0>
  %o01 = or <4 x i1> %ne0, %ne1
  %o23 = or <4 x i1> %ne2, %ne3
  %oid = or <4 x i1> %o01, %o23
  %mid_b = bitcast <4 x i1> %oid to i4
  %is_id = icmp eq i4 %mid_b, 0
  ; Identity transforms preserve positions and the original normal weights.
  br i1 %is_id, label %commit_chk_neg, label %xf_chk_aff

xf_chk_aff:
  %m3_b = bitcast <4 x i1> %ne3 to i4
  %is_aff0 = icmp eq i4 %m3_b, 0
  %is_aff = call i1 @llvm.expect.i1(i1 %is_aff0, i1 true)
  br i1 %is_aff, label %xf_prep_aff, label %v_loop

xf_prep_aff:
  ; Transpose rows r0..r2 into column vectors c0..c3 ONCE
  %t01_lo = shufflevector <4 x float> %mr0, <4 x float> %mr1, <4 x i32> <i32 0, i32 4, i32 1, i32 5>
  %t01_hi = shufflevector <4 x float> %mr0, <4 x float> %mr1, <4 x i32> <i32 2, i32 6, i32 3, i32 7>
  %t23_lo = shufflevector <4 x float> %mr2, <4 x float> zeroinitializer, <4 x i32> <i32 0, i32 4, i32 1, i32 5>
  %t23_hi = shufflevector <4 x float> %mr2, <4 x float> zeroinitializer, <4 x i32> <i32 2, i32 6, i32 3, i32 7>
  %mc0 = shufflevector <4 x float> %t01_lo, <4 x float> %t23_lo, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %mc1 = shufflevector <4 x float> %t01_lo, <4 x float> %t23_lo, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  %mc2 = shufflevector <4 x float> %t01_hi, <4 x float> %t23_hi, <4 x i32> <i32 0, i32 1, i32 4, i32 5>
  %mc3 = shufflevector <4 x float> %t01_hi, <4 x float> %t23_hi, <4 x i32> <i32 2, i32 3, i32 6, i32 7>
  br i1 %has_pN, label %xf_prep_pn, label %xf_loop_p

xf_loop_p:
  %api = phi i64 [ 0, %xf_prep_aff ], [ %api1, %xf_loop_p ]
  %app = getelementptr inbounds %struct.Vec3f, ptr %pP_buf, i64 %api
  %ap0 = load %struct.Vec3f, ptr %app, align 4
  %apx = extractvalue %struct.Vec3f %ap0, 0
  %apy = extractvalue %struct.Vec3f %ap0, 1
  %apz = extractvalue %struct.Vec3f %ap0, 2
  %apvx0 = insertelement <4 x float> undef, float %apx, i32 0
  %apvx = shufflevector <4 x float> %apvx0, <4 x float> undef, <4 x i32> zeroinitializer
  %apvy0 = insertelement <4 x float> undef, float %apy, i32 0
  %apvy = shufflevector <4 x float> %apvy0, <4 x float> undef, <4 x i32> zeroinitializer
  %apvz0 = insertelement <4 x float> undef, float %apz, i32 0
  %apvz = shufflevector <4 x float> %apvz0, <4 x float> undef, <4 x i32> zeroinitializer
  %apw0.mul = fmul <4 x float> %mc0, %apvx
  %apw1.mul = fmul <4 x float> %mc1, %apvy
  %apw1 = fadd <4 x float> %apw0.mul, %apw1.mul
  %apw2.mul = fmul <4 x float> %mc2, %apvz
  %apw.xyz = fadd <4 x float> %apw1, %apw2.mul
  %apw2 = fadd <4 x float> %apw.xyz, %mc3
  %aprx = extractelement <4 x float> %apw2, i32 0
  %apry = extractelement <4 x float> %apw2, i32 1
  %aprz = extractelement <4 x float> %apw2, i32 2
  %apr0 = insertvalue %struct.Vec3f undef, float %aprx, 0
  %apr1 = insertvalue %struct.Vec3f %apr0, float %apry, 1
  %apr2 = insertvalue %struct.Vec3f %apr1, float %aprz, 2
  store %struct.Vec3f %apr2, ptr %app, align 4
  %api1 = add nuw nsw i64 %api, 1
  %apmore = icmp slt i64 %api1, %pnv64
  br i1 %apmore, label %xf_loop_p, label %commit

xf_prep_pn:
  ; Rows 0..2 of mInv ARE the columns of mInv^T for normal transform
  %ir0p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_mi, i64 0, i32 0, i64 0
  %ir1p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_mi, i64 0, i32 0, i64 1
  %ir2p = getelementptr inbounds %struct.SquareMatrix4, ptr %ctm_mi, i64 0, i32 0, i64 2
  %ir0 = load <4 x float>, ptr %ir0p, align 4
  %ir1 = load <4 x float>, ptr %ir1p, align 4
  %ir2 = load <4 x float>, ptr %ir2p, align 4
  br label %xf_loop_pn

xf_loop_pn:
  %pni = phi i64 [ 0, %xf_prep_pn ], [ %pni1, %xf_loop_pn ]
  %pnpp = getelementptr inbounds %struct.Vec3f, ptr %pP_buf, i64 %pni
  %pnp0 = load %struct.Vec3f, ptr %pnpp, align 4
  %pnpx = extractvalue %struct.Vec3f %pnp0, 0
  %pnpy = extractvalue %struct.Vec3f %pnp0, 1
  %pnpz = extractvalue %struct.Vec3f %pnp0, 2
  %pnvx0 = insertelement <4 x float> undef, float %pnpx, i32 0
  %pnvx = shufflevector <4 x float> %pnvx0, <4 x float> undef, <4 x i32> zeroinitializer
  %pnvy0 = insertelement <4 x float> undef, float %pnpy, i32 0
  %pnvy = shufflevector <4 x float> %pnvy0, <4 x float> undef, <4 x i32> zeroinitializer
  %pnvz0 = insertelement <4 x float> undef, float %pnpz, i32 0
  %pnvz = shufflevector <4 x float> %pnvz0, <4 x float> undef, <4 x i32> zeroinitializer
  %pnw0.mul = fmul <4 x float> %mc0, %pnvx
  %pnw1.mul = fmul <4 x float> %mc1, %pnvy
  %pnw1 = fadd <4 x float> %pnw0.mul, %pnw1.mul
  %pnw2.mul = fmul <4 x float> %mc2, %pnvz
  %pnw.xyz = fadd <4 x float> %pnw1, %pnw2.mul
  %pnw2 = fadd <4 x float> %pnw.xyz, %mc3
  %pnrx = extractelement <4 x float> %pnw2, i32 0
  %pnry = extractelement <4 x float> %pnw2, i32 1
  %pnrz = extractelement <4 x float> %pnw2, i32 2
  %pnr0 = insertvalue %struct.Vec3f undef, float %pnrx, 0
  %pnr1 = insertvalue %struct.Vec3f %pnr0, float %pnry, 1
  %pnr2 = insertvalue %struct.Vec3f %pnr1, float %pnrz, 2
  store %struct.Vec3f %pnr2, ptr %pnpp, align 4

  %pnnp = getelementptr inbounds %struct.Vec3f, ptr %pN_buf, i64 %pni
  %pnn0 = load %struct.Vec3f, ptr %pnnp, align 4
  %pnnx = extractvalue %struct.Vec3f %pnn0, 0
  %pnny = extractvalue %struct.Vec3f %pnn0, 1
  %pnnz = extractvalue %struct.Vec3f %pnn0, 2
  %nnvx0 = insertelement <4 x float> undef, float %pnnx, i32 0
  %nnvx = shufflevector <4 x float> %nnvx0, <4 x float> undef, <4 x i32> zeroinitializer
  %nnvy0 = insertelement <4 x float> undef, float %pnny, i32 0
  %nnvy = shufflevector <4 x float> %nnvy0, <4 x float> undef, <4 x i32> zeroinitializer
  %nnvz0 = insertelement <4 x float> undef, float %pnnz, i32 0
  %nnvz = shufflevector <4 x float> %nnvz0, <4 x float> undef, <4 x i32> zeroinitializer
  %nnw0 = fmul <4 x float> %ir0, %nnvx
  %nnw1.mul = fmul <4 x float> %ir1, %nnvy
  %nnw1 = fadd <4 x float> %nnw0, %nnw1.mul
  %nnw2.mul = fmul <4 x float> %ir2, %nnvz
  %nnw2 = fadd <4 x float> %nnw1, %nnw2.mul
  %nnx0 = extractelement <4 x float> %nnw2, i32 0
  %nny0 = extractelement <4 x float> %nnw2, i32 1
  %nnz0 = extractelement <4 x float> %nnw2, i32 2
  ; v4 preserves inverse-transpose normal lengths as interpolation weights.
  ; Normalize the interpolated normal at the hit, not individual vertices.
  %nnr0 = insertvalue %struct.Vec3f poison, float %nnx0, 0
  %nnr1 = insertvalue %struct.Vec3f %nnr0, float %nny0, 1
  %nnr2 = insertvalue %struct.Vec3f %nnr1, float %nnz0, 2
  store %struct.Vec3f %nnr2, ptr %pnnp, align 4
  %pni1 = add nuw nsw i64 %pni, 1
  %pnmore = icmp slt i64 %pni1, %pnv64
  br i1 %pnmore, label %xf_loop_pn, label %commit_chk_neg

v_loop:
  %vi = phi i32 [ 0, %xf_chk_aff ], [ %vi1, %v_next ]
  %vi64 = sext i32 %vi to i64
  %pv_p = getelementptr inbounds %struct.Vec3f, ptr %pP_buf, i64 %vi64
  %pv0 = load %struct.Vec3f, ptr %pv_p, align 4
  %pvw = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %pv0)
  store %struct.Vec3f %pvw, ptr %pv_p, align 4
  br i1 %has_pN, label %v_norm, label %v_next
v_norm:
  %pn_p = getelementptr inbounds %struct.Vec3f, ptr %pN_buf, i64 %vi64
  %pn0 = load %struct.Vec3f, ptr %pn_p, align 4
  %pnw = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %pn0)
  store %struct.Vec3f %pnw, ptr %pn_p, align 4
  br label %v_next
v_next:
  %vi1 = add nuw nsw i32 %vi, 1
  %vmore = icmp slt i32 %vi1, %pnv
  br i1 %vmore, label %v_loop, label %commit_chk_neg
commit_chk_neg:
  %cn_has_n0 = icmp ne ptr %pN_buf, null
  %cn_has_n1 = icmp sgt i32 %pnv, 0
  %cn_has_n = and i1 %cn_has_n0, %cn_has_n1
  %cn_go = and i1 %ply_do_neg, %cn_has_n
  br i1 %cn_go, label %neg_n_loop, label %commit
neg_n_loop:
  %nni = phi i32 [ 0, %commit_chk_neg ], [ %nni1, %neg_n_loop ]
  %nni64 = sext i32 %nni to i64
  %nnp = getelementptr inbounds %struct.Vec3f, ptr %pN_buf, i64 %nni64
  %nnv = load %struct.Vec3f, ptr %nnp, align 4
  %nnv_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %nnv)
  store %struct.Vec3f %nnv_neg, ptr %nnp, align 4
  %nni1 = add nuw nsw i32 %nni, 1
  %nnmore = icmp slt i32 %nni1, %pnv
  br i1 %nnmore, label %neg_n_loop, label %commit
commit:
  %pr = load ptr, ptr %pr_p, align 8
  %mi = load i32, ptr %mi_p, align 4
  %is_pr = icmp ne ptr %pr, null
  br i1 %is_pr, label %ld_pr, label %ld_sc
ld_pr:
  %pm_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 1
  %pm_arr = load ptr, ptr %pm_p, align 8
  br label %st_dst
ld_sc:
  %sm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %sm_arr = load ptr, ptr %sm_p, align 8
  br label %st_dst
st_dst:
  %marr = phi ptr [ %pm_arr, %ld_pr ], [ %sm_arr, %ld_sc ]
  %ok_m = icmp ne ptr %marr, null
  br i1 %ok_m, label %do_st, label %free_fail
do_st:
  %mi64 = sext i32 %mi to i64
  %dst = getelementptr %struct.PbrtTriMesh, ptr %marr, i64 %mi64
  %df0 = getelementptr %struct.PbrtTriMesh, ptr %dst, i64 0, i32 0
  %df1 = getelementptr %struct.PbrtTriMesh, ptr %dst, i64 0, i32 1
  %df2 = getelementptr %struct.PbrtTriMesh, ptr %dst, i64 0, i32 2
  %df3 = getelementptr %struct.PbrtTriMesh, ptr %dst, i64 0, i32 3
  %df4 = getelementptr %struct.PbrtTriMesh, ptr %dst, i64 0, i32 4
  %df5 = getelementptr %struct.PbrtTriMesh, ptr %dst, i64 0, i32 5
  store i32 %pnv, ptr %df0, align 4
  store i32 %pnt, ptr %df1, align 4
  store ptr %pP_buf, ptr %df2, align 8
  store ptr %pN_buf, ptr %df3, align 8
  store ptr %pUV_buf, ptr %df4, align 8
  store ptr %pI_buf, ptr %df5, align 8
  %mapped = call i1 @pbrt_tri_has_faces(ptr %tmp_mesh)
  call void @set_face_map_flag(ptr %dst, i1 %mapped)
  br label %next
free_fail:
  call void @lml_free(ptr %pP_buf)
  call void @lml_free(ptr %pN_buf)
  call void @lml_free(ptr %pUV_buf)
  call void @lml_free(ptr %pI_buf)
  br label %read_failed
read_failed:
  ; A negative flag reports failure to the serial merge, never from a worker.
  store i32 -1, ptr %sx_p, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

define internal i1 @finalize_deferred_plys(ptr %ctx) nounwind {
entry:
  %job = alloca %struct.PlyJobCtx, align 8
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 52
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 53
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %no_a = icmp eq ptr %arr, null
  %no_c = icmp sle i32 %cnt, 0
  %skip = or i1 %no_a, %no_c
  br i1 %skip, label %done, label %run
run:
  %sc = load ptr, ptr %ctx, align 8
  %j0 = getelementptr %struct.PlyJobCtx, ptr %job, i64 0, i32 0
  %j1 = getelementptr %struct.PlyJobCtx, ptr %job, i64 0, i32 1
  store ptr %sc, ptr %j0, align 8
  store ptr %arr, ptr %j1, align 8
  %is_one = icmp eq i32 %cnt, 1
  br i1 %is_one, label %run_one, label %run_par
run_one:
  call void @load_ply_worker(i64 0, i64 1, i32 0, ptr %job)
  br label %merge
run_par:
  %c64 = sext i32 %cnt to i64
  call void @lml_parallel_for(i64 0, i64 %c64, i64 1, ptr @load_ply_worker, ptr %job)
  br label %merge
merge:
  ; Never grow scene/prototype shape arrays on the worker threads.
  %idx = phi i32 [ 0, %run_one ], [ 0, %run_par ], [ %inc, %next ]
  %ok = phi i1 [ true, %run_one ], [ true, %run_par ], [ %next_ok, %next ]
  %i = zext i32 %idx to i64
  %e = getelementptr %struct.DeferredPly, ptr %arr, i64 %i
  %fp = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 4
  %flags = load i32, ptr %fp, align 4
  %failed = icmp slt i32 %flags, 0
  br i1 %failed, label %report, label %check_quads
report:
  ; Report in input order. Finish the merge to consume pending quad buffers.
  %slot = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 0, i32 1
  %namep = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 0, i32 0
  %name = load ptr, ptr %namep, align 8
  %error = call i32 @directive_error(ptr %slot, ptr @err_ply)
  call void @pbrt_err(ptr %name)
  call void @pbrt_err(ptr @err_patch_end)
  br label %next
check_quads:
  %tq = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 5
  %nqp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 8
  %nq = load i32, ptr %nqp, align 4
  %pending = icmp ne i32 %nq, 0
  br i1 %pending, label %install, label %next
install:
  %ctm = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 1
  %prp = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 2
  %mip = getelementptr %struct.DeferredPly, ptr %e, i64 0, i32 3
  %pr = load ptr, ptr %prp, align 8
  %mid = load i32, ptr %mip, align 4
  %mid64 = zext i32 %mid to i64
  %is_proto = icmp ne ptr %pr, null
  %pmp = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 1
  %smp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %mp = select i1 %is_proto, ptr %pmp, ptr %smp
  %meshes = load ptr, ptr %mp, align 8
  %mesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mid64
  %has_tri = call i1 @install_ply(ptr %ctx, ptr %pr, ptr %ctm, ptr %mesh, ptr %tq, i1 false)
  br label %next
next:
  %next_ok = phi i1 [ false, %report ], [ %ok, %check_quads ], [ %ok, %install ]
  %inc = add i32 %idx, 1
  %more = icmp ult i32 %inc, %cnt
  br i1 %more, label %merge, label %done
done:
  %result = phi i1 [ true, %entry ], [ %next_ok, %next ]
  ret i1 %result
}

define internal void @mark_tex_id(ptr %used, i32 %n_tex, i32 %tid) nounwind alwaysinline {
entry:
  %ge0 = icmp sge i32 %tid, 0
  %lt = icmp slt i32 %tid, %n_tex
  %ok = and i1 %ge0, %lt
  br i1 %ok, label %do_mark, label %done
do_mark:
  %t64 = sext i32 %tid to i64
  %p = getelementptr i8, ptr %used, i64 %t64
  store i8 1, ptr %p, align 1
  br label %done
done:
  ret void
}

define internal void @decode_tex_worker(i64 %start, i64 %end, i32 %tid, ptr %job) nounwind {
entry:
  %options = alloca [16 x i8], align 8
  %img = alloca %struct.PbrtImage, align 8
  %ent_p = getelementptr %struct.TexJobCtx, ptr %job, i64 0, i32 0
  %ids_p = getelementptr %struct.TexJobCtx, ptr %job, i64 0, i32 1
  %entries = load ptr, ptr %ent_p, align 8
  %live_ids = load ptr, ptr %ids_p, align 8
  %iszp = getelementptr %struct.PbrtImage, ptr null, i64 1
  %isz = ptrtoint ptr %iszp to i64
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %idp = getelementptr i32, ptr %live_ids, i64 %i
  %idx = load i32, ptr %idp, align 4
  %idx64 = sext i32 %idx to i64
  %e = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %idx64
  %ep_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 0
  %ew_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 1
  %ef_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 2
  %ea_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 3
  %em_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 4
  %eo_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 6
  %el_p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 7
  %path = load ptr, ptr %ep_p, align 8
  %wrap = load i32, ptr %ew_p, align 4
  %fmode = load i32, ptr %ef_p, align 4
  %max_an = load float, ptr %ea_p, align 4
  %mm = load ptr, ptr %em_p, align 8
  %flags = load i32, ptr %el_p, align 4
  %is_lin = and i32 %flags, 1
  call void @llvm.memset.p0.i64(ptr %img, i8 0, i64 %isz, i1 false)
  %gamma.p = getelementptr %struct.MipCacheEntry, ptr %e, i64 0, i32 8
  %requested = load float, ptr %gamma.p, align 4
  %alpha.p = getelementptr i8, ptr %options, i64 8
  store float %requested, ptr %options, align 4
  store i32 0, ptr %alpha.p, align 4
  %iok = call i32 @pbrt_texture_read(ptr %path, ptr %img, i32 %is_lin, ptr %options)
  %ok_i = icmp ne i32 %iok, 0
  br i1 %ok_i, label %build_mm, label %next
build_mm:
  %is_normal = icmp eq i32 %flags, 3
  br i1 %is_normal, label %take_normal, label %color
take_normal:
  %enc_p = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 4
  store i32 0, ptr %enc_p, align 4
  %taken = call i32 @pbrt_normalmap_take(ptr %mm, ptr %img)
  br label %release
color:
  %lin_b = icmp ne i32 %is_lin, 0
  br i1 %lin_b, label %do_mm, label %conv_cs
conv_cs:
  call void @pbrt_image_convert_to_srgb(ptr %img)
  br label %do_mm
do_mm:
  %gamma = load float, ptr %options, align 4
  %keep = load i32, ptr %alpha.p, align 4
  %keep_alpha = icmp ne i32 %keep, 0
  %mok = call i32 @pbrt_mipmap_init_ex(ptr %mm, ptr %img, i32 %wrap, i32 %fmode, float %max_an, float %gamma, i1 %keep_alpha)
  br label %release
release:
  %built = phi i32 [ %mok, %do_mm ], [ %taken, %take_normal ]
  call void @lml_img_free(ptr %img)
  %ok_m = icmp ne i32 %built, 0
  br i1 %ok_m, label %mark_ok, label %next
mark_ok:
  store i32 1, ptr %eo_p, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

define internal void @finalize_deferred_textures(ptr %ctx) nounwind {
entry:
  %job = alloca %struct.TexJobCtx, align 8
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 48
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 49
  %entries = load ptr, ptr %ap, align 8
  %n_cache = load i32, ptr %np, align 4
  %no_e = icmp eq ptr %entries, null
  %no_c = icmp sle i32 %n_cache, 0
  %skip = or i1 %no_e, %no_c
  br i1 %skip, label %done, label %setup

setup:
  %sc = load ptr, ptr %ctx, align 8
  %tp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %ntp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %texs = load ptr, ptr %tp_p, align 8
  %n_tex = load i32, ptr %ntp_p, align 4
  ; Keep all textures decoded on tiny standalone/unit scenes (<= 4 unique imagemaps)
  %small_sc = icmp sle i32 %n_cache, 4
  %no_texs = icmp eq ptr %texs, null
  %no_nt = icmp sle i32 %n_tex, 0
  %bad_t = or i1 %no_texs, %no_nt
  %mark_all = or i1 %small_sc, %bad_t
  br i1 %mark_all, label %mark_all_loop, label %alloc_used

mark_all_loop:
  %ma_i = phi i32 [ 0, %setup ], [ %ma_i1, %mark_all_step ]
  %ma_d = icmp sge i32 %ma_i, %n_cache
  br i1 %ma_d, label %collect_live, label %mark_all_step
mark_all_step:
  %ma64 = sext i32 %ma_i to i64
  %ma_up = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %ma64, i32 5
  store i32 1, ptr %ma_up, align 4
  %ma_i1 = add i32 %ma_i, 1
  br label %mark_all_loop

alloc_used:
  %nt64 = sext i32 %n_tex to i64
  %used = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nt64)
  %u_oom = icmp eq ptr %used, null
  br i1 %u_oom, label %mark_all_fb, label %scan_mats
mark_all_fb:
  br label %fb_loop
fb_loop:
  %fb_i = phi i32 [ 0, %mark_all_fb ], [ %fb_i1, %fb_step ]
  %fb_d = icmp sge i32 %fb_i, %n_cache
  br i1 %fb_d, label %collect_live, label %fb_step
fb_step:
  %fb64 = sext i32 %fb_i to i64
  %fb_up = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %fb64, i32 5
  store i32 1, ptr %fb_up, align 4
  %fb_i1 = add i32 %fb_i, 1
  br label %fb_loop

; 1. Mark textures referenced by all materials (reflectance, transmittance, mix amount, displacement)
scan_mats:
  %mp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mp_p, align 8
  %n_mats = load i32, ptr %nmp_p, align 4
  %has_mats = icmp ne ptr %mats, null
  br i1 %has_mats, label %mat_loop, label %scan_meshes
mat_loop:
  %mi = phi i32 [ 0, %scan_mats ], [ %mi1, %mat_next ]
  %md = icmp sge i32 %mi, %n_mats
  br i1 %md, label %scan_meshes, label %mat_step
mat_step:
  %mi64 = sext i32 %mi to i64
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %mi64
  %mkp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 0
  %m1p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %m2p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 2
  %m3p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 3
  %m17p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  %mk = load i32, ptr %mkp, align 4
  %m17 = load i32, ptr %m17p, align 4
  %disp_sh = lshr i32 %m17, 4
  %disp_b = and i32 %disp_sh, 16383
  %has_disp = icmp ugt i32 %disp_b, 0
  br i1 %has_disp, label %mat_disp, label %mat_chk_nmap
mat_disp:
  %disp_tid = sub i32 %disp_b, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %disp_tid)
  br label %mat_chk_nmap
mat_chk_nmap:
  %nmap_sh = lshr i32 %m17, 18
  %nmap_b = and i32 %nmap_sh, 16383
  %has_nmap = icmp ugt i32 %nmap_b, 0
  br i1 %has_nmap, label %mat_nmap, label %mat_chk_k
mat_nmap:
  %nmap_tid = sub i32 %nmap_b, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %nmap_tid)
  br label %mat_chk_k
mat_chk_k:
  %is_mix = icmp eq i32 %mk, 9
  br i1 %is_mix, label %mat_mix, label %mat_chk_dt
mat_mix:
  %amt_tid = load i32, ptr %m3p, align 4
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %amt_tid)
  br label %mat_next
mat_chk_dt:
  %is_dt = icmp eq i32 %mk, 3
  br i1 %is_dt, label %mat_dt, label %mat_chk_cd
mat_dt:
  %dt_r = load i32, ptr %m1p, align 4
  %dt_t = load i32, ptr %m2p, align 4
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %dt_r)
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %dt_t)
  br label %mat_next
mat_chk_cd:
  %is_cd = icmp eq i32 %mk, 4
  %is_cc = icmp eq i32 %mk, 5
  %is_layer = or i1 %is_cd, %is_cc
  br i1 %is_layer, label %mat_layer, label %mat_chk_cond
mat_chk_cond:
  %is_c = icmp eq i32 %mk, 1
  br i1 %is_c, label %mat_cond, label %mat_chk_ref
mat_layer:
  %thickness_p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 22
  %g_p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 23
  %thickness = load i32, ptr %thickness_p, align 4
  %g = load i32, ptr %g_p, align 4
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %thickness)
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %g)
  br i1 %is_cd, label %mat_cd, label %mat_cc
mat_cc:
  %cc_bp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 24, i32 1
  %cc_bottom = load { i32, i32, float }, ptr %cc_bp, align 4
  %cc_bu = extractvalue { i32, i32, float } %cc_bottom, 0
  %cc_bv = extractvalue { i32, i32, float } %cc_bottom, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cc_bu)
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cc_bv)
  br label %mat_cond
mat_cond:
  ; Fields 2 and 3 on conductors are spectral curves, not textures.
  %cc_tp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 24, i32 0
  %cc_top = load { i32, i32, float }, ptr %cc_tp, align 4
  %cc_tu = extractvalue { i32, i32, float } %cc_top, 0
  %cc_tv = extractvalue { i32, i32, float } %cc_top, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cc_tu)
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cc_tv)
  br label %mat_ref
mat_cd:
  %cd_r = load i32, ptr %m1p, align 4
  %cd_ru = load i32, ptr %m2p, align 4
  %cd_rv = load i32, ptr %m3p, align 4
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cd_r)
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cd_ru)
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %cd_rv)
  br label %mat_next
mat_chk_ref:
  %is_hair = icmp eq i32 %mk, 7
  %is_meas = icmp eq i32 %mk, 11
  %skip_f1 = or i1 %is_hair, %is_meas
  br i1 %skip_f1, label %mat_next, label %mat_ref
mat_ref:
  %ref_tid = load i32, ptr %m1p, align 4
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %ref_tid)
  br label %mat_next
mat_next:
  %mi1 = add i32 %mi, 1
  br label %mat_loop

; 2. Mark alpha cutout textures on world meshes & bilinear patch shapes
scan_meshes:
  %msp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %nmsp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %meshes = load ptr, ptr %msp_p, align 8
  %n_meshes = load i32, ptr %nmsp_p, align 4
  %has_ms = icmp ne ptr %meshes, null
  br i1 %has_ms, label %ms_loop, label %scan_wshapes
ms_loop:
  %si = phi i32 [ 0, %scan_meshes ], [ %si1, %ms_next ]
  %sd = icmp sge i32 %si, %n_meshes
  br i1 %sd, label %scan_wshapes, label %ms_step
ms_step:
  %si64 = sext i32 %si to i64
  %mf8p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %si64, i32 8
  %mf8 = load i32, ptr %mf8p, align 4
  %ab = lshr i32 %mf8, 1
  %has_ab = icmp ugt i32 %ab, 0
  br i1 %has_ab, label %ms_mark, label %ms_next
ms_mark:
  %atid = sub i32 %ab, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %atid)
  br label %ms_next
ms_next:
  %si1 = add i32 %si, 1
  br label %ms_loop

scan_wshapes:
  %wsp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %nwsp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %wshapes = load ptr, ptr %wsp_p, align 8
  %n_wshapes = load i32, ptr %nwsp_p, align 4
  %has_ws = icmp ne ptr %wshapes, null
  br i1 %has_ws, label %ws_loop, label %scan_protos
ws_loop:
  %wsi = phi i32 [ 0, %scan_wshapes ], [ %wsi1, %ws_next ]
  %wsd = icmp sge i32 %wsi, %n_wshapes
  br i1 %wsd, label %scan_protos, label %ws_step
ws_step:
  %wsi64 = sext i32 %wsi to i64
  %wskp = getelementptr %struct.PbrtShape, ptr %wshapes, i64 %wsi64, i32 0
  %wsk = load i32, ptr %wskp, align 4
  %ws_is_blp = icmp eq i32 %wsk, 3
  br i1 %ws_is_blp, label %ws_chk_a, label %ws_next
ws_chk_a:
  %ws11p = getelementptr %struct.PbrtShape, ptr %wshapes, i64 %wsi64, i32 11
  %ws11 = load i32, ptr %ws11p, align 4
  %wsab = lshr i32 %ws11, 1
  %ws_has_a = icmp ugt i32 %wsab, 0
  br i1 %ws_has_a, label %ws_mark, label %ws_next
ws_mark:
  %ws_atid = sub i32 %wsab, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %ws_atid)
  br label %ws_next
ws_next:
  %wsi1 = add i32 %wsi, 1
  br label %ws_loop

; 3. Mark alpha cutout textures on prototype meshes & bilinear patch shapes
scan_protos:
  %aux_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux = load ptr, ptr %aux_p, align 8
  %has_aux = icmp ne ptr %aux, null
  br i1 %has_aux, label %pr_init, label %scan_disp
pr_init:
  %prs_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 3
  %nprs_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 4
  %prs = load ptr, ptr %prs_p, align 8
  %n_prs = load i32, ptr %nprs_p, align 4
  %has_prs = icmp ne ptr %prs, null
  br i1 %has_prs, label %pr_loop, label %scan_disp
pr_loop:
  %pi = phi i32 [ 0, %pr_init ], [ %pi1, %pr_next ]
  %pd = icmp sge i32 %pi, %n_prs
  br i1 %pd, label %scan_disp, label %pr_step
pr_step:
  %pi64 = sext i32 %pi to i64
  %pr_sl = getelementptr ptr, ptr %prs, i64 %pi64
  %pr = load ptr, ptr %pr_sl, align 8
  %pr_ok = icmp ne ptr %pr, null
  br i1 %pr_ok, label %pr_ms_init, label %pr_next
pr_ms_init:
  %pm_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 1
  %npm_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 2
  %pms = load ptr, ptr %pm_p, align 8
  %npms = load i32, ptr %npm_p, align 4
  %has_pms = icmp ne ptr %pms, null
  br i1 %has_pms, label %pms_loop, label %pr_sh_init
pms_loop:
  %pmi = phi i32 [ 0, %pr_ms_init ], [ %pmi1, %pms_next ]
  %pmd = icmp sge i32 %pmi, %npms
  br i1 %pmd, label %pr_sh_init, label %pms_step
pms_step:
  %pmi64 = sext i32 %pmi to i64
  %pmf8p = getelementptr %struct.PbrtTriMesh, ptr %pms, i64 %pmi64, i32 8
  %pmf8 = load i32, ptr %pmf8p, align 4
  %pab = lshr i32 %pmf8, 1
  %has_pab = icmp ugt i32 %pab, 0
  br i1 %has_pab, label %pms_mark, label %pms_next
pms_mark:
  %patid = sub i32 %pab, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %patid)
  br label %pms_next
pms_next:
  %pmi1 = add i32 %pmi, 1
  br label %pms_loop
pr_sh_init:
  %psh_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 4
  %npsh_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 5
  %pshs = load ptr, ptr %psh_p, align 8
  %npshs = load i32, ptr %npsh_p, align 4
  %has_pshs = icmp ne ptr %pshs, null
  br i1 %has_pshs, label %psh_loop, label %pr_next
psh_loop:
  %psi = phi i32 [ 0, %pr_sh_init ], [ %psi1, %psh_next ]
  %psd = icmp sge i32 %psi, %npshs
  br i1 %psd, label %pr_next, label %psh_step
psh_step:
  %psi64 = sext i32 %psi to i64
  %pskp = getelementptr %struct.PbrtShape, ptr %pshs, i64 %psi64, i32 0
  %psk = load i32, ptr %pskp, align 4
  %ps_is_blp = icmp eq i32 %psk, 3
  br i1 %ps_is_blp, label %psh_chk_a, label %psh_next
psh_chk_a:
  %ps11p = getelementptr %struct.PbrtShape, ptr %pshs, i64 %psi64, i32 11
  %ps11 = load i32, ptr %ps11p, align 4
  %psab = lshr i32 %ps11, 1
  %ps_has_a = icmp ugt i32 %psab, 0
  br i1 %ps_has_a, label %psh_mark, label %psh_next
psh_mark:
  %ps_atid = sub i32 %psab, 1
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %ps_atid)
  br label %psh_next
psh_next:
  %psi1 = add i32 %psi, 1
  br label %psh_loop
pr_next:
  %pi1 = add i32 %pi, 1
  br label %pr_loop

; 3b. Mark geometric displacement textures queued on shapes (plymesh / trianglemesh)
scan_disp:
  %dq_ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 57
  %dq_np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 58
  %dq_arr = load ptr, ptr %dq_ap, align 8
  %dq_cnt = load i32, ptr %dq_np, align 4
  %has_dq0 = icmp ne ptr %dq_arr, null
  %has_dq1 = icmp sgt i32 %dq_cnt, 0
  %has_dq = and i1 %has_dq0, %has_dq1
  br i1 %has_dq, label %dq_loop, label %closure_outer
dq_loop:
  %dqi = phi i32 [ 0, %scan_disp ], [ %dqi1, %dq_loop ]
  %dqi64 = sext i32 %dqi to i64
  %dq_tp = getelementptr %struct.DeferredDisp, ptr %dq_arr, i64 %dqi64, i32 2
  %dq_tid = load i32, ptr %dq_tp, align 4
  call void @mark_tex_id(ptr %used, i32 %n_tex, i32 %dq_tid)
  %dqi1 = add i32 %dqi, 1
  %dq_more = icmp slt i32 %dqi1, %dq_cnt
  br i1 %dq_more, label %dq_loop, label %closure_outer

; 4. Fixed-point transitive closure through procedural textures (scale/mix/checkerboard/dots/directionmix)
closure_outer:
  br label %cl_loop
cl_loop:
  %ti = phi i32 [ 0, %closure_outer ], [ 0, %cl_repeat ], [ %ti1, %cl_next ]
  %chg = phi i32 [ 0, %closure_outer ], [ 0, %cl_repeat ], [ %chg_n, %cl_next ]
  %td = icmp sge i32 %ti, %n_tex
  br i1 %td, label %cl_end, label %cl_chk
cl_chk:
  %ti64 = sext i32 %ti to i64
  %up = getelementptr i8, ptr %used, i64 %ti64
  %uv = load i8, ptr %up, align 1
  %is_u = icmp ne i8 %uv, 0
  br i1 %is_u, label %cl_tex, label %cl_next
cl_tex:
  %tx = getelementptr %struct.PbrtTexture, ptr %texs, i64 %ti64
  %tkp = getelementptr %struct.PbrtTexture, ptr %tx, i64 0, i32 0
  %tk = load i32, ptr %tkp, align 4
  %ge2 = icmp sge i32 %tk, 2
  %le11 = icmp sle i32 %tk, 11
  %is_proc = and i1 %ge2, %le11
  br i1 %is_proc, label %cl_proc, label %cl_next
cl_proc:
  %exp = getelementptr %struct.PbrtTexture, ptr %tx, i64 0, i32 8
  %pd_ptr = load ptr, ptr %exp, align 8
  %has_pd = icmp ne ptr %pd_ptr, null
  br i1 %has_pd, label %cl_children, label %cl_next
cl_children:
  %c0p = getelementptr %struct.PbrtProcTexData, ptr %pd_ptr, i64 0, i32 0
  %c1p = getelementptr %struct.PbrtProcTexData, ptr %pd_ptr, i64 0, i32 1
  %c2p = getelementptr %struct.PbrtProcTexData, ptr %pd_ptr, i64 0, i32 2
  %c0 = load i32, ptr %c0p, align 4
  %c1 = load i32, ptr %c1p, align 4
  %c2 = load i32, ptr %c2p, align 4
  ; Check c0
  %ok0_a = icmp sge i32 %c0, 0
  %ok0_b = icmp slt i32 %c0, %n_tex
  %ok0 = and i1 %ok0_a, %ok0_b
  br i1 %ok0, label %cl_m0, label %cl_chk1
cl_m0:
  %c0_64 = sext i32 %c0 to i64
  %u0p = getelementptr i8, ptr %used, i64 %c0_64
  %u0v = load i8, ptr %u0p, align 1
  %new0 = icmp eq i8 %u0v, 0
  store i8 1, ptr %u0p, align 1
  %chg0 = select i1 %new0, i32 1, i32 %chg
  br label %cl_chk1
cl_chk1:
  %chg_a = phi i32 [ %chg, %cl_children ], [ %chg0, %cl_m0 ]
  %ok1_a = icmp sge i32 %c1, 0
  %ok1_b = icmp slt i32 %c1, %n_tex
  %ok1 = and i1 %ok1_a, %ok1_b
  br i1 %ok1, label %cl_m1, label %cl_chk2
cl_m1:
  %c1_64 = sext i32 %c1 to i64
  %u1p = getelementptr i8, ptr %used, i64 %c1_64
  %u1v = load i8, ptr %u1p, align 1
  %new1 = icmp eq i8 %u1v, 0
  store i8 1, ptr %u1p, align 1
  %chg1 = select i1 %new1, i32 1, i32 %chg_a
  br label %cl_chk2
cl_chk2:
  %chg_b = phi i32 [ %chg_a, %cl_chk1 ], [ %chg1, %cl_m1 ]
  %ok2_a = icmp sge i32 %c2, 0
  %ok2_b = icmp slt i32 %c2, %n_tex
  %ok2 = and i1 %ok2_a, %ok2_b
  br i1 %ok2, label %cl_m2, label %cl_next
cl_m2:
  %c2_64 = sext i32 %c2 to i64
  %u2p = getelementptr i8, ptr %used, i64 %c2_64
  %u2v = load i8, ptr %u2p, align 1
  %new2 = icmp eq i8 %u2v, 0
  store i8 1, ptr %u2p, align 1
  %chg2 = select i1 %new2, i32 1, i32 %chg_b
  br label %cl_next
cl_next:
  %chg_n = phi i32 [ %chg, %cl_chk ], [ %chg, %cl_tex ], [ %chg, %cl_proc ], [ %chg_b, %cl_chk2 ], [ %chg2, %cl_m2 ]
  %ti1 = add i32 %ti, 1
  br label %cl_loop
cl_end:
  %again = icmp ne i32 %chg, 0
  br i1 %again, label %cl_repeat, label %prop_entries
cl_repeat:
  br label %cl_loop

; 5. Map live ImageMap textures to MipCacheEntry.used = 1
prop_entries:
  br label %pe_loop
pe_loop:
  %pt_i = phi i32 [ 0, %prop_entries ], [ %pt_i1, %pe_next ]
  %pt_d = icmp sge i32 %pt_i, %n_tex
  br i1 %pt_d, label %free_used, label %pe_chk
pe_chk:
  %pt64 = sext i32 %pt_i to i64
  %pup = getelementptr i8, ptr %used, i64 %pt64
  %puv = load i8, ptr %pup, align 1
  %pu_live = icmp ne i8 %puv, 0
  br i1 %pu_live, label %pe_tex, label %pe_next
pe_tex:
  %ptx = getelementptr %struct.PbrtTexture, ptr %texs, i64 %pt64
  %ptkp = getelementptr %struct.PbrtTexture, ptr %ptx, i64 0, i32 0
  %ptmmp = getelementptr %struct.PbrtTexture, ptr %ptx, i64 0, i32 7
  %ptk = load i32, ptr %ptkp, align 4
  %ptmm = load ptr, ptr %ptmmp, align 8
  %is_im = icmp eq i32 %ptk, 1
  %has_mm = icmp ne ptr %ptmm, null
  %do_map = and i1 %is_im, %has_mm
  br i1 %do_map, label %pe_find, label %pe_next
pe_find:
  %ci = phi i32 [ 0, %pe_tex ], [ %ci1, %pe_find_next ]
  %cd = icmp sge i32 %ci, %n_cache
  br i1 %cd, label %pe_next, label %pe_find_chk
pe_find_chk:
  %ci64 = sext i32 %ci to i64
  %em_p = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %ci64, i32 4
  %emm = load ptr, ptr %em_p, align 8
  %hit = icmp eq ptr %emm, %ptmm
  br i1 %hit, label %pe_mark_c, label %pe_find_next
pe_mark_c:
  %eu_p = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %ci64, i32 5
  store i32 1, ptr %eu_p, align 4
  br label %pe_next
pe_find_next:
  %ci1 = add i32 %ci, 1
  br label %pe_find
pe_next:
  %pt_i1 = add i32 %pt_i, 1
  br label %pe_loop

free_used:
  call void @lml_free(ptr %used)
  br label %collect_live

; 6. Gather live cache entry indices and decode + build MIPMaps in parallel
collect_live:
  %nc64 = sext i32 %n_cache to i64
  %id_bytes = shl i64 %nc64, 2
  %live_ids = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %id_bytes)
  %li_oom = icmp eq ptr %live_ids, null
  br i1 %li_oom, label %cleanup_texs, label %clive_loop
clive_loop:
  %li_i = phi i32 [ 0, %collect_live ], [ %li_i1, %clive_next ]
  %n_live = phi i32 [ 0, %collect_live ], [ %n_live_n, %clive_next ]
  %li_d = icmp sge i32 %li_i, %n_cache
  br i1 %li_d, label %run_decode, label %clive_chk
clive_chk:
  %li64 = sext i32 %li_i to i64
  %lu_p = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %li64, i32 5
  %lu = load i32, ptr %lu_p, align 4
  %is_lu = icmp ne i32 %lu, 0
  br i1 %is_lu, label %clive_add, label %clive_next
clive_add:
  %nl64 = sext i32 %n_live to i64
  %dst_id = getelementptr i32, ptr %live_ids, i64 %nl64
  store i32 %li_i, ptr %dst_id, align 4
  %nl1 = add i32 %n_live, 1
  br label %clive_next
clive_next:
  %n_live_n = phi i32 [ %n_live, %clive_chk ], [ %nl1, %clive_add ]
  %li_i1 = add i32 %li_i, 1
  br label %clive_loop

run_decode:
  %has_live = icmp sgt i32 %n_live, 0
  br i1 %has_live, label %do_decode, label %free_live
do_decode:
  call void @pbrt_ensure_io_hooks()
  %tj0 = getelementptr %struct.TexJobCtx, ptr %job, i64 0, i32 0
  %tj1 = getelementptr %struct.TexJobCtx, ptr %job, i64 0, i32 1
  store ptr %entries, ptr %tj0, align 8
  store ptr %live_ids, ptr %tj1, align 8
  %one_live = icmp eq i32 %n_live, 1
  br i1 %one_live, label %dec_one, label %dec_par
dec_one:
  call void @decode_tex_worker(i64 0, i64 1, i32 0, ptr %job)
  br label %free_live
dec_par:
  %nl_cnt64 = sext i32 %n_live to i64
  call void @lml_parallel_for(i64 0, i64 %nl_cnt64, i64 1, ptr @decode_tex_worker, ptr %job)
  br label %free_live
free_live:
  call void @lml_free(ptr %live_ids)
  br label %cleanup_texs

; 7. Convert skipped/failed ImageMap textures to Constant fallback and free their unused PbrtMIPMap structs
cleanup_texs:
  %has_tx = icmp ne ptr %texs, null
  br i1 %has_tx, label %ct_loop, label %free_unused_mm
ct_loop:
  %cti = phi i32 [ 0, %cleanup_texs ], [ %cti1, %ct_next ]
  %ctd = icmp sge i32 %cti, %n_tex
  br i1 %ctd, label %free_unused_mm, label %ct_chk
ct_chk:
  %cti64 = sext i32 %cti to i64
  %ctx_t = getelementptr %struct.PbrtTexture, ptr %texs, i64 %cti64
  %ctkp = getelementptr %struct.PbrtTexture, ptr %ctx_t, i64 0, i32 0
  %ctsp = getelementptr %struct.PbrtTexture, ptr %ctx_t, i64 0, i32 1
  %ctmp = getelementptr %struct.PbrtTexture, ptr %ctx_t, i64 0, i32 7
  %ctk = load i32, ptr %ctkp, align 4
  %ctm = load ptr, ptr %ctmp, align 8
  %ct_im = icmp eq i32 %ctk, 1
  %ct_mm = icmp ne ptr %ctm, null
  %ct_go = and i1 %ct_im, %ct_mm
  br i1 %ct_go, label %ct_find, label %ct_next
ct_find:
  %cfi = phi i32 [ 0, %ct_chk ], [ %cfi1, %ct_find_next ]
  %cfd = icmp sge i32 %cfi, %n_cache
  br i1 %cfd, label %ct_next, label %ct_find_chk
ct_find_chk:
  %cfi64 = sext i32 %cfi to i64
  %cf_mp = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %cfi64, i32 4
  %cf_m = load ptr, ptr %cf_mp, align 8
  %cf_hit = icmp eq ptr %cf_m, %ctm
  br i1 %cf_hit, label %ct_chk_ok, label %ct_find_next
ct_chk_ok:
  %cf_okp = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %cfi64, i32 6
  %cf_ok = load i32, ptr %cf_okp, align 4
  %cf_bad = icmp eq i32 %cf_ok, 0
  br i1 %cf_bad, label %ct_revert, label %ct_next
ct_revert:
  store i32 0, ptr %ctkp, align 4
  store i32 0, ptr %ctsp, align 4
  store ptr null, ptr %ctmp, align 8
  br label %ct_next
ct_find_next:
  %cfi1 = add i32 %cfi, 1
  br label %ct_find
ct_next:
  %cti1 = add i32 %cti, 1
  br label %ct_loop

free_unused_mm:
  br label %fum_loop
fum_loop:
  %fi = phi i32 [ 0, %free_unused_mm ], [ %fi1, %fum_next ]
  %fd = icmp sge i32 %fi, %n_cache
  br i1 %fd, label %done, label %fum_chk
fum_chk:
  %fi64 = sext i32 %fi to i64
  %f_okp = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %fi64, i32 6
  %f_ok = load i32, ptr %f_okp, align 4
  %f_free = icmp eq i32 %f_ok, 0
  br i1 %f_free, label %fum_do, label %fum_next
fum_do:
  %f_mp = getelementptr %struct.MipCacheEntry, ptr %entries, i64 %fi64, i32 4
  %f_m = load ptr, ptr %f_mp, align 8
  call void @lml_free(ptr %f_m)
  store ptr null, ptr %f_mp, align 8
  br label %fum_next
fum_next:
  %fi1 = add i32 %fi, 1
  br label %fum_loop

done:
  ret void
}

; ============================================================================
; Deferred Geometric Displacement Queue & Parallel Finalization
; ============================================================================

define internal i32 @lookup_shape_disp(ptr %ctx, ptr %pl, ptr %out_el) nounwind {
entry:
  %tname = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_displacement)
  %no_tn = icmp eq ptr %tname, null
  br i1 %no_tn, label %none, label %find
find:
  %nt_ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %nt_np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %nt_a = load ptr, ptr %nt_ap, align 8
  %nt_n = load i32, ptr %nt_np, align 4
  %tid = call i32 @name_table_find(ptr %nt_a, i32 %nt_n, ptr %tname)
  %found = icmp sge i32 %tid, 0
  br i1 %found, label %chk_el, label %none
chk_el:
  ; disp_queue_push applies the selected scale exactly once.
  %el = call float @pbrt_pl_get_float(ptr %pl, ptr @k_edgelength, float 1.0)
  %el_ok = fcmp ogt float %el, 0.0
  br i1 %el_ok, label %ok, label %none
ok:
  store float %el, ptr %out_el, align 4
  ret i32 %tid
none:
  ret i32 -1
}

@g_quick_render = internal global i32 0, align 4
@g_disp_edge_scale = internal global float 1.0, align 4

define dso_local void @pbrt_set_quick_render(i32 %v) nounwind {
  store i32 %v, ptr @g_quick_render, align 4
  ret void
}

define dso_local void @pbrt_set_displacement_edge_scale(float %v) nounwind {
  store float %v, ptr @g_disp_edge_scale, align 4
  ret void
}

define internal i32 @disp_queue_push(ptr %ctx, ptr %proto, i32 %mesh_idx, i32 %disp_tid, float %edge_length, i32 %has_ctm, ptr %ctm) nounwind {
entry:
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 57
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 58
  %cp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 59
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %cap = load i32, ptr %cp, align 4
  %need0 = icmp sge i32 %cnt, %cap
  %no_a = icmp eq ptr %arr, null
  %need = or i1 %need0, %no_a
  br i1 %need, label %grow, label %append
grow:
  %cap_hi = icmp sge i32 %cap, 1073741823
  br i1 %cap_hi, label %ret_fail, label %grow_ok
grow_ok:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 16, i32 %dbl
  %nc64 = zext i32 %ncap to i64
  %eszp = getelementptr %struct.DeferredDisp, ptr null, i64 1
  %esz = ptrtoint ptr %eszp to i64
  %nb = mul i64 %nc64, %esz
  %narr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nb)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %ret_fail, label %chk_cp
chk_cp:
  %has_o = icmp ne ptr %arr, null
  %has_c = icmp sgt i32 %cnt, 0
  %do_cp = and i1 %has_o, %has_c
  br i1 %do_cp, label %cp_o, label %st_n
cp_o:
  %c64 = zext i32 %cnt to i64
  %ob = mul i64 %c64, %esz
  call void @llvm.memcpy.p0.p0.i64(ptr %narr, ptr %arr, i64 %ob, i1 false)
  br label %st_n
st_n:
  call void @lml_free(ptr %arr)
  store ptr %narr, ptr %ap, align 8
  store i32 %ncap, ptr %cp, align 4
  br label %append
append:
  %cur = phi ptr [ %arr, %entry ], [ %narr, %st_n ]
  %idx = sext i32 %cnt to i64
  %dst = getelementptr %struct.DeferredDisp, ptr %cur, i64 %idx
  %d0 = getelementptr %struct.DeferredDisp, ptr %dst, i64 0, i32 0
  %d1 = getelementptr %struct.DeferredDisp, ptr %dst, i64 0, i32 1
  %d2 = getelementptr %struct.DeferredDisp, ptr %dst, i64 0, i32 2
  %d3 = getelementptr %struct.DeferredDisp, ptr %dst, i64 0, i32 3
  %d4 = getelementptr %struct.DeferredDisp, ptr %dst, i64 0, i32 4
  %d5 = getelementptr %struct.DeferredDisp, ptr %dst, i64 0, i32 5
  store ptr %proto, ptr %d0, align 8
  store i32 %mesh_idx, ptr %d1, align 4
  store i32 %disp_tid, ptr %d2, align 4
  %des_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 76
  %des_raw = load float, ptr %des_p, align 4
  %des_ok = fcmp ogt float %des_raw, 0.0
  %des = select i1 %des_ok, float %des_raw, float 1.0
  %el_scaled = fmul float %edge_length, %des
  store float %el_scaled, ptr %d3, align 4
  %use_c0 = icmp ne i32 %has_ctm, 0
  %use_c1 = icmp ne ptr %ctm, null
  %do_c = and i1 %use_c0, %use_c1
  %hc_fin = select i1 %do_c, i32 1, i32 0
  store i32 %hc_fin, ptr %d4, align 4
  br i1 %do_c, label %cp_ctm, label %inc
cp_ctm:
  call void @llvm.memcpy.p0.p0.i64(ptr %d5, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  br label %inc
inc:
  %cnt1 = add i32 %cnt, 1
  store i32 %cnt1, ptr %np, align 4
  ret i32 1
ret_fail:
  ret i32 0
}

define internal void @disp_queue_free(ptr %ctx) nounwind {
entry:
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 57
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 58
  %cp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 59
  %arr = load ptr, ptr %ap, align 8
  call void @lml_free(ptr %arr)
  store ptr null, ptr %ap, align 8
  store i32 0, ptr %np, align 4
  store i32 0, ptr %cp, align 4
  ret void
}

define internal ptr @disp_entry_get_mesh(ptr %sc, ptr %e) nounwind memory(read) alwaysinline {
entry:
  %pr_p = getelementptr %struct.DeferredDisp, ptr %e, i64 0, i32 0
  %mi_p = getelementptr %struct.DeferredDisp, ptr %e, i64 0, i32 1
  %pr = load ptr, ptr %pr_p, align 8
  %mi = load i32, ptr %mi_p, align 4
  %mesh = tail call ptr @mesh_at(ptr %sc, ptr %pr, i32 %mi)
  ret ptr %mesh
}

define internal ptr @mesh_at(ptr %sc, ptr %pr, i32 %mi) nounwind memory(read) alwaysinline {
entry:
  %is_pr = icmp ne ptr %pr, null
  br i1 %is_pr, label %ld_pr, label %ld_sc
ld_pr:
  %pm_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 1
  %pm_a = load ptr, ptr %pm_p, align 8
  br label %chk
ld_sc:
  %sm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %sm_a = load ptr, ptr %sm_p, align 8
  br label %chk
chk:
  %marr = phi ptr [ %pm_a, %ld_pr ], [ %sm_a, %ld_sc ]
  %ok = icmp ne ptr %marr, null
  br i1 %ok, label %ok_b, label %ret_n
ok_b:
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %marr, i64 %mi64
  ret ptr %mp
ret_n:
  ret ptr null
}

; Descending Shell sort of order[0..cnt-1] by double keys[order[k]] (largest-first scheduling)
define internal void @disp_sort_desc(ptr %order, ptr %keys, i32 %cnt) nounwind {
entry:
  %gap0 = ashr i32 %cnt, 1
  br label %gap_loop
gap_loop:
  %gap = phi i32 [ %gap0, %entry ], [ %gap_n, %gap_next ]
  %g_done = icmp sle i32 %gap, 0
  br i1 %g_done, label %ret_v, label %i_loop
i_loop:
  %i = phi i32 [ %gap, %gap_loop ], [ %i1, %i_next ]
  %i_done = icmp sge i32 %i, %cnt
  br i1 %i_done, label %gap_next, label %i_body
i_body:
  %i64 = sext i32 %i to i64
  %op_i = getelementptr i32, ptr %order, i64 %i64
  %oidx = load i32, ptr %op_i, align 4
  %oi64 = sext i32 %oidx to i64
  %kp_o = getelementptr double, ptr %keys, i64 %oi64
  %okey = load double, ptr %kp_o, align 8
  br label %j_loop
j_loop:
  %j = phi i32 [ %i, %i_body ], [ %jg, %j_shift ]
  %can_j = icmp sge i32 %j, %gap
  br i1 %can_j, label %j_cmp, label %j_place
j_cmp:
  %jg = sub i32 %j, %gap
  %jg64 = sext i32 %jg to i64
  %op_jg = getelementptr i32, ptr %order, i64 %jg64
  %prev = load i32, ptr %op_jg, align 4
  %p64 = sext i32 %prev to i64
  %kp_p = getelementptr double, ptr %keys, i64 %p64
  %pkey = load double, ptr %kp_p, align 8
  %need_sh = fcmp olt double %pkey, %okey
  br i1 %need_sh, label %j_shift, label %j_place
j_shift:
  %j64_s = sext i32 %j to i64
  %op_js = getelementptr i32, ptr %order, i64 %j64_s
  store i32 %prev, ptr %op_js, align 4
  br label %j_loop
j_place:
  %j64_p = sext i32 %j to i64
  %op_jp = getelementptr i32, ptr %order, i64 %j64_p
  store i32 %oidx, ptr %op_jp, align 4
  br label %i_next
i_next:
  %i1 = add i32 %i, 1
  br label %i_loop
gap_next:
  %gap_n = ashr i32 %gap, 1
  br label %gap_loop
ret_v:
  ret void
}

; Stage 1 parallel worker: longest-edge bisection refine (largest-first via order[])
define internal void @disp_refine_worker(i64 %start, i64 %end, i32 %tid, ptr %job) nounwind {
entry:
  %sc_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 0
  %ent_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 1
  %ord_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 2
  %rc_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 3
  %sc = load ptr, ptr %sc_p, align 8
  %entries = load ptr, ptr %ent_p, align 8
  %order = load ptr, ptr %ord_p, align 8
  %rcs = load ptr, ptr %rc_p, align 8
  %tp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %ntp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %texs = load ptr, ptr %tp_p, align 8
  %n_tex = load i32, ptr %ntp_p, align 4
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %op = getelementptr i32, ptr %order, i64 %i
  %eidx32 = load i32, ptr %op, align 4
  %eidx = sext i32 %eidx32 to i64
  %e = getelementptr %struct.DeferredDisp, ptr %entries, i64 %eidx
  %mp = call ptr @disp_entry_get_mesh(ptr %sc, ptr %e)
  %rc_slot = getelementptr i32, ptr %rcs, i64 %eidx
  %m_ok = icmp ne ptr %mp, null
  br i1 %m_ok, label %do_ref, label %no_mesh
no_mesh:
  store i32 2, ptr %rc_slot, align 4
  br label %next
do_ref:
  %dt_p = getelementptr %struct.DeferredDisp, ptr %e, i64 0, i32 2
  %el_p = getelementptr %struct.DeferredDisp, ptr %e, i64 0, i32 3
  %hc_p = getelementptr %struct.DeferredDisp, ptr %e, i64 0, i32 4
  %ctm_p = getelementptr %struct.DeferredDisp, ptr %e, i64 0, i32 5
  %dtid = load i32, ptr %dt_p, align 4
  %el = load float, ptr %el_p, align 4
  %hc = load i32, ptr %hc_p, align 4
  %use_ctm = icmp ne i32 %hc, 0
  %ctm_arg = select i1 %use_ctm, ptr %ctm_p, ptr null
  %rc = call i32 @pbrt_displace_mesh_refine(ptr %mp, ptr %ctm_arg, ptr %texs, i32 %n_tex, i32 %dtid, float %el)
  store i32 %rc, ptr %rc_slot, align 4
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

; Stage 3 parallel worker: per-mesh triangle face-normal accumulation (largest-first via order[])
define internal void @disp_accum_norm_worker(i64 %start, i64 %end, i32 %tid, ptr %job) nounwind {
entry:
  %sc_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 0
  %ent_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 1
  %ord_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 2
  %rc_p = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 3
  %sc = load ptr, ptr %sc_p, align 8
  %entries = load ptr, ptr %ent_p, align 8
  %order = load ptr, ptr %ord_p, align 8
  %rcs = load ptr, ptr %rc_p, align 8
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, %end
  br i1 %done, label %ret_v, label %step
step:
  %op = getelementptr i32, ptr %order, i64 %i
  %eidx32 = load i32, ptr %op, align 4
  %eidx = sext i32 %eidx32 to i64
  %rc_slot = getelementptr i32, ptr %rcs, i64 %eidx
  %rc = load i32, ptr %rc_slot, align 4
  %is_ref = icmp eq i32 %rc, 1
  br i1 %is_ref, label %do_acc, label %next
do_acc:
  %e = getelementptr %struct.DeferredDisp, ptr %entries, i64 %eidx
  %mp = call ptr @disp_entry_get_mesh(ptr %sc, ptr %e)
  %m_ok = icmp ne ptr %mp, null
  br i1 %m_ok, label %call_acc, label %next
call_acc:
  call void @pbrt_displace_mesh_accum_normals(ptr %mp)
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
ret_v:
  ret void
}

; 4-stage parallel displacement finalization:
;   Stage 1 (parallel across meshes, largest-first): refine + free HT
;   Stage 2 (main thread -> 16-core internal parallel): texture displacement eval
;   Stage 3 (parallel across meshes, largest-first by post-refine nt): triangle normal accum
;   Stage 4 (main thread -> 16-core internal parallel): fused normalize(N) + CTM transform(P, N)
define internal void @finalize_deferred_displacements(ptr %ctx) nounwind {
entry:
  %job = alloca %struct.DispJobCtx, align 8
  %stk_ord = alloca [256 x i32], align 4
  %stk_rc = alloca [256 x i32], align 4
  %stk_est = alloca [256 x double], align 8
  %ap = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 57
  %np = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 58
  %arr = load ptr, ptr %ap, align 8
  %cnt = load i32, ptr %np, align 4
  %no_a = icmp eq ptr %arr, null
  %no_c = icmp sle i32 %cnt, 0
  %skip = or i1 %no_a, %no_c
  br i1 %skip, label %done, label %run

run:
  %sc = load ptr, ptr %ctx, align 8
  %tp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %ntp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %texs = load ptr, ptr %tp_p, align 8
  %n_tex = load i32, ptr %ntp_p, align 4
  %c64 = sext i32 %cnt to i64
  %use_stk = icmp sle i32 %cnt, 256
  br i1 %use_stk, label %prep_arrays, label %alloc_heap

alloc_heap:
  %b_i32 = shl i64 %c64, 2
  %b_f64 = shl i64 %c64, 3
  %h_ord = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %b_i32)
  %h_rc = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %b_i32)
  %h_est = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %b_f64)
  %o0 = icmp eq ptr %h_ord, null
  %o1 = icmp eq ptr %h_rc, null
  %o2 = icmp eq ptr %h_est, null
  %o01 = or i1 %o0, %o1
  %h_oom = or i1 %o01, %o2
  br i1 %h_oom, label %heap_oom, label %prep_arrays

heap_oom:
  call void @lml_free(ptr %h_ord)
  call void @lml_free(ptr %h_rc)
  call void @lml_free(ptr %h_est)
  br label %seq_fallback

seq_fallback:
  %fi = phi i64 [ 0, %heap_oom ], [ %fi1, %seq_fb_next ]
  %f_done = icmp sge i64 %fi, %c64
  br i1 %f_done, label %done, label %seq_fb_step
seq_fb_step:
  %fe = getelementptr %struct.DeferredDisp, ptr %arr, i64 %fi
  %fmp = call ptr @disp_entry_get_mesh(ptr %sc, ptr %fe)
  %fm_ok = icmp ne ptr %fmp, null
  br i1 %fm_ok, label %seq_fb_call, label %seq_fb_next
seq_fb_call:
  %fdt_p = getelementptr %struct.DeferredDisp, ptr %fe, i64 0, i32 2
  %fel_p = getelementptr %struct.DeferredDisp, ptr %fe, i64 0, i32 3
  %fhc_p = getelementptr %struct.DeferredDisp, ptr %fe, i64 0, i32 4
  %fctm_p = getelementptr %struct.DeferredDisp, ptr %fe, i64 0, i32 5
  %fdt = load i32, ptr %fdt_p, align 4
  %fel = load float, ptr %fel_p, align 4
  %fhc = load i32, ptr %fhc_p, align 4
  %fuc = icmp ne i32 %fhc, 0
  %fctm_a = select i1 %fuc, ptr %fctm_p, ptr null
  %frc = call i32 @pbrt_displace_mesh(ptr %fmp, ptr %fctm_a, ptr %texs, i32 %n_tex, i32 %fdt, float %fel)
  br label %seq_fb_next
seq_fb_next:
  %fi1 = add i64 %fi, 1
  br label %seq_fallback

prep_arrays:
  %ord_arr = phi ptr [ %stk_ord, %run ], [ %h_ord, %alloc_heap ]
  %rc_arr = phi ptr [ %stk_rc, %run ], [ %h_rc, %alloc_heap ]
  %est_arr = phi ptr [ %stk_est, %run ], [ %h_est, %alloc_heap ]
  %need_free = phi i1 [ false, %run ], [ true, %alloc_heap ]
  %multi = icmp sgt i32 %cnt, 1
  br label %init_loop

init_loop:
  %k = phi i32 [ 0, %prep_arrays ], [ %k1, %init_next ]
  %k_done = icmp sge i32 %k, %cnt
  br i1 %k_done, label %init_done, label %init_step
init_step:
  %k64 = sext i32 %k to i64
  %op_k = getelementptr i32, ptr %ord_arr, i64 %k64
  %rp_k = getelementptr i32, ptr %rc_arr, i64 %k64
  store i32 %k, ptr %op_k, align 4
  store i32 2, ptr %rp_k, align 4
  br i1 %multi, label %init_est, label %init_next
init_est:
  %ek = getelementptr %struct.DeferredDisp, ptr %arr, i64 %k64
  %mp_k = call ptr @disp_entry_get_mesh(ptr %sc, ptr %ek)
  %el_kp = getelementptr %struct.DeferredDisp, ptr %ek, i64 0, i32 3
  %hc_kp = getelementptr %struct.DeferredDisp, ptr %ek, i64 0, i32 4
  %ctm_kp = getelementptr %struct.DeferredDisp, ptr %ek, i64 0, i32 5
  %el_k = load float, ptr %el_kp, align 4
  %hc_k = load i32, ptr %hc_kp, align 4
  %uc_k = icmp ne i32 %hc_k, 0
  %ctm_ka = select i1 %uc_k, ptr %ctm_kp, ptr null
  %est_k = call double @pbrt_displace_estimate_tris(ptr %mp_k, ptr %ctm_ka, float %el_k)
  %ep_k = getelementptr double, ptr %est_arr, i64 %k64
  store double %est_k, ptr %ep_k, align 8
  br label %init_next
init_next:
  %k1 = add i32 %k, 1
  br label %init_loop

init_done:
  %j0 = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 0
  %j1 = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 1
  %j2 = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 2
  %j3 = getelementptr %struct.DispJobCtx, ptr %job, i64 0, i32 3
  store ptr %sc, ptr %j0, align 8
  store ptr %arr, ptr %j1, align 8
  store ptr %ord_arr, ptr %j2, align 8
  store ptr %rc_arr, ptr %j3, align 8
  br i1 %multi, label %stage1_par, label %stage1_seq

stage1_par:
  call void @disp_sort_desc(ptr %ord_arr, ptr %est_arr, i32 %cnt)
  ; Partition descending-sorted queue: large meshes (est >= 16384) run sequentially on main thread
  ; so each gets all CPU cores via internal parallel BFS (and only 1 giant edge HT is live at once!),
  ; while small meshes (< 16384) run in parallel across meshes!
  br label %s1_scan
s1_scan:
  %s1_k = phi i64 [ 0, %stage1_par ], [ %s1_k1, %s1_scan_step ]
  %s1_done = icmp sge i64 %s1_k, %c64
  br i1 %s1_done, label %s1_run, label %s1_scan_chk
s1_scan_chk:
  %s1_op = getelementptr i32, ptr %ord_arr, i64 %s1_k
  %s1_ei32 = load i32, ptr %s1_op, align 4
  %s1_ei = sext i32 %s1_ei32 to i64
  %s1_ep = getelementptr double, ptr %est_arr, i64 %s1_ei
  %s1_est = load double, ptr %s1_ep, align 8
  %s1_big = fcmp oge double %s1_est, 16384.0
  br i1 %s1_big, label %s1_scan_step, label %s1_run
s1_scan_step:
  %s1_k1 = add nsw i64 %s1_k, 1
  br label %s1_scan
s1_run:
  %s1_nbig = phi i64 [ %s1_k, %s1_scan ], [ %s1_k, %s1_scan_chk ]
  %s1_has_big = icmp sgt i64 %s1_nbig, 0
  br i1 %s1_has_big, label %s1_do_big, label %s1_chk_sm
s1_do_big:
  call void @disp_refine_worker(i64 0, i64 %s1_nbig, i32 0, ptr %job)
  br label %s1_chk_sm
s1_chk_sm:
  %s1_rem = sub i64 %c64, %s1_nbig
  %s1_par_sm = icmp sgt i64 %s1_rem, 1
  br i1 %s1_par_sm, label %s1_do_sm_par, label %s1_chk_sm1
s1_do_sm_par:
  call void @lml_parallel_for(i64 %s1_nbig, i64 %c64, i64 1, ptr @disp_refine_worker, ptr %job)
  br label %stage2_init
s1_chk_sm1:
  %s1_has_1 = icmp eq i64 %s1_rem, 1
  br i1 %s1_has_1, label %s1_do_sm1, label %stage2_init
s1_do_sm1:
  call void @disp_refine_worker(i64 %s1_nbig, i64 %c64, i32 0, ptr %job)
  br label %stage2_init

stage1_seq:
  call void @disp_refine_worker(i64 0, i64 1, i32 0, ptr %job)
  br label %stage2_init

stage2_init:
  br label %s2_loop

s2_loop:
  %k2 = phi i64 [ 0, %stage2_init ], [ %k2_n, %s2_next ]
  %s2_done = icmp sge i64 %k2, %c64
  br i1 %s2_done, label %stage3_start, label %s2_step
s2_step:
  %op2 = getelementptr i32, ptr %ord_arr, i64 %k2
  %ei2_32 = load i32, ptr %op2, align 4
  %ei2 = sext i32 %ei2_32 to i64
  %rp2 = getelementptr i32, ptr %rc_arr, i64 %ei2
  %rc2 = load i32, ptr %rp2, align 4
  %ep2 = getelementptr double, ptr %est_arr, i64 %ei2
  %is_r2 = icmp eq i32 %rc2, 1
  br i1 %is_r2, label %s2_eval, label %s2_zero_est
s2_zero_est:
  store double 0.0, ptr %ep2, align 8
  br label %s2_next
s2_eval:
  %e2 = getelementptr %struct.DeferredDisp, ptr %arr, i64 %ei2
  %mp2 = call ptr @disp_entry_get_mesh(ptr %sc, ptr %e2)
  %m2_ok = icmp ne ptr %mp2, null
  br i1 %m2_ok, label %s2_call, label %s2_zero_est
s2_call:
  %dt2_p = getelementptr %struct.DeferredDisp, ptr %e2, i64 0, i32 2
  %dt2 = load i32, ptr %dt2_p, align 4
  call void @pbrt_displace_mesh_eval(ptr %mp2, ptr %texs, i32 %dt2)
  ; Record exact post-refine triangle count for largest-first Stage 3 scheduling
  %nt2_p = getelementptr %struct.PbrtTriMesh, ptr %mp2, i64 0, i32 1
  %nt2 = load i32, ptr %nt2_p, align 4
  %nt2_d = sitofp i32 %nt2 to double
  store double %nt2_d, ptr %ep2, align 8
  br label %s2_next
s2_next:
  %k2_n = add i64 %k2, 1
  br label %s2_loop

stage3_start:
  br i1 %multi, label %stage3_par, label %stage3_seq

stage3_par:
  call void @disp_sort_desc(ptr %ord_arr, ptr %est_arr, i32 %cnt)
  ; Partition descending-sorted queue: giant meshes (nt >= 32768) run sequentially on main thread
  ; so each gets all CPU cores via internal parallel normal accumulation; small meshes run in parallel.
  br label %s3_scan
s3_scan:
  %s3_k = phi i64 [ 0, %stage3_par ], [ %s3_k1, %s3_scan_step ]
  %s3_done = icmp sge i64 %s3_k, %c64
  br i1 %s3_done, label %s3_run, label %s3_scan_chk
s3_scan_chk:
  %s3_op = getelementptr i32, ptr %ord_arr, i64 %s3_k
  %s3_ei32 = load i32, ptr %s3_op, align 4
  %s3_ei = sext i32 %s3_ei32 to i64
  %s3_ep = getelementptr double, ptr %est_arr, i64 %s3_ei
  %s3_nt = load double, ptr %s3_ep, align 8
  %s3_big = fcmp oge double %s3_nt, 32768.0
  br i1 %s3_big, label %s3_scan_step, label %s3_run
s3_scan_step:
  %s3_k1 = add nsw i64 %s3_k, 1
  br label %s3_scan
s3_run:
  %s3_nbig = phi i64 [ %s3_k, %s3_scan ], [ %s3_k, %s3_scan_chk ]
  %s3_has_big = icmp sgt i64 %s3_nbig, 0
  br i1 %s3_has_big, label %s3_do_big, label %s3_chk_sm
s3_do_big:
  call void @disp_accum_norm_worker(i64 0, i64 %s3_nbig, i32 0, ptr %job)
  br label %s3_chk_sm
s3_chk_sm:
  %s3_rem = sub i64 %c64, %s3_nbig
  %s3_par_sm = icmp sgt i64 %s3_rem, 1
  br i1 %s3_par_sm, label %s3_do_sm_par, label %s3_chk_sm1
s3_do_sm_par:
  call void @lml_parallel_for(i64 %s3_nbig, i64 %c64, i64 1, ptr @disp_accum_norm_worker, ptr %job)
  br label %stage4_init
s3_chk_sm1:
  %s3_has_1 = icmp eq i64 %s3_rem, 1
  br i1 %s3_has_1, label %s3_do_sm1, label %stage4_init
s3_do_sm1:
  call void @disp_accum_norm_worker(i64 %s3_nbig, i64 %c64, i32 0, ptr %job)
  br label %stage4_init

stage3_seq:
  call void @disp_accum_norm_worker(i64 0, i64 1, i32 0, ptr %job)
  br label %stage4_init

stage4_init:
  br label %s4_loop

s4_loop:
  %k4 = phi i64 [ 0, %stage4_init ], [ %k4_n, %s4_next ]
  %s4_done = icmp sge i64 %k4, %c64
  br i1 %s4_done, label %cleanup_arrays, label %s4_step
s4_step:
  %op4 = getelementptr i32, ptr %ord_arr, i64 %k4
  %ei4_32 = load i32, ptr %op4, align 4
  %ei4 = sext i32 %ei4_32 to i64
  %e4 = getelementptr %struct.DeferredDisp, ptr %arr, i64 %ei4
  %mp4 = call ptr @disp_entry_get_mesh(ptr %sc, ptr %e4)
  %m4_ok = icmp ne ptr %mp4, null
  br i1 %m4_ok, label %s4_go, label %s4_next
s4_go:
  %rp4 = getelementptr i32, ptr %rc_arr, i64 %ei4
  %rc4 = load i32, ptr %rp4, align 4
  %hc4_p = getelementptr %struct.DeferredDisp, ptr %e4, i64 0, i32 4
  %ctm4_p = getelementptr %struct.DeferredDisp, ptr %e4, i64 0, i32 5
  %hc4 = load i32, ptr %hc4_p, align 4
  %uc4 = icmp ne i32 %hc4, 0
  %ctm4_a = select i1 %uc4, ptr %ctm4_p, ptr null
  %is_r4 = icmp eq i32 %rc4, 1
  br i1 %is_r4, label %s4_nx, label %s4_ctm
s4_nx:
  call void @pbrt_displace_mesh_norm_xform(ptr %mp4, ptr %ctm4_a)
  br label %s4_next
s4_ctm:
  call void @pbrt_displace_mesh_apply_ctm(ptr %mp4, ptr %ctm4_a)
  br label %s4_next
s4_next:
  %k4_n = add i64 %k4, 1
  br label %s4_loop

cleanup_arrays:
  br i1 %need_free, label %do_free, label %done
do_free:
  call void @lml_free(ptr %ord_arr)
  call void @lml_free(ptr %rc_arr)
  call void @lml_free(ptr %est_arr)
  br label %done

done:
  ret void
}

; Count total primitives in a PbrtProto: sum(meshes[j].n_tris) + n_shapes + n_curves
define internal i64 @proto_count_prims(ptr %pr) nounwind memory(read) {
entry:
  %is_n = icmp eq ptr %pr, null
  br i1 %is_n, label %ret0, label %ld
ret0:
  ret i64 0
ld:
  %mp_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 1
  %nmp_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 2
  %nsh_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 5
  %ncv_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 8
  %meshes = load ptr, ptr %mp_p, align 8
  %n_meshes = load i32, ptr %nmp_p, align 4
  %n_shapes = load i32, ptr %nsh_p, align 4
  %n_curves = load i32, ptr %ncv_p, align 4
  %sh_pos = icmp sgt i32 %n_shapes, 0
  %cv_pos = icmp sgt i32 %n_curves, 0
  %sh_c = select i1 %sh_pos, i32 %n_shapes, i32 0
  %cv_c = select i1 %cv_pos, i32 %n_curves, i32 0
  %sh64 = zext i32 %sh_c to i64
  %cv64 = zext i32 %cv_c to i64
  %base = add i64 %sh64, %cv64
  %has_m0 = icmp ne ptr %meshes, null
  %has_m1 = icmp sgt i32 %n_meshes, 0
  %has_m = and i1 %has_m0, %has_m1
  br i1 %has_m, label %loop, label %ret_base
ret_base:
  ret i64 %base
loop:
  %j = phi i32 [ 0, %ld ], [ %j1, %step ]
  %acc = phi i64 [ %base, %ld ], [ %acc1, %step ]
  %done = icmp sge i32 %j, %n_meshes
  br i1 %done, label %ret_acc, label %step
step:
  %j64 = sext i32 %j to i64
  %m = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %j64
  %nt_p = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 1
  %nt = load i32, ptr %nt_p, align 4
  %nt_pos = icmp sgt i32 %nt, 0
  %nt_c = select i1 %nt_pos, i32 %nt, i32 0
  %nt64 = zext i32 %nt_c to i64
  %acc1 = add i64 %acc, %nt64
  %j1 = add i32 %j, 1
  br label %loop
ret_acc:
  ret i64 %acc
}

; Parent definitions require the child BLASes built in this parallel pass.
; Scene finalization will build the remaining parents after the join.
define internal i32 @finalize_leaf_proto(ptr %proto, ptr %textures) nounwind {
entry:
  %np = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 14
  %n = load i32, ptr %np, align 4
  %parent = icmp sgt i32 %n, 0
  br i1 %parent, label %defer, label %build
defer:
  ret i32 1
build:
  %result = call i32 @pbrt_proto_finalize(ptr %proto, ptr %textures)
  ret i32 %result
}

define internal void @finalize_proto_worker(i64 %start, i64 %end, i32 %tid, ptr %job) nounwind {
entry:
  %p_p = getelementptr %struct.ProtoJobCtx, ptr %job, i64 0, i32 0
  %t_p = getelementptr %struct.ProtoJobCtx, ptr %job, i64 0, i32 1
  %protos = load ptr, ptr %p_p, align 8
  %texs = load ptr, ptr %t_p, align 8
  br label %loop
loop:
  %i = phi i64 [ %start, %entry ], [ %i1, %next ]
  %d = icmp sge i64 %i, %end
  br i1 %d, label %done, label %step
step:
  %sl = getelementptr ptr, ptr %protos, i64 %i
  %pr = load ptr, ptr %sl, align 8
  %ok = icmp ne ptr %pr, null
  br i1 %ok, label %fin, label %next
fin:
  %rc = call i32 @finalize_leaf_proto(ptr %pr, ptr %texs)
  br label %next
next:
  %i1 = add i64 %i, 1
  br label %loop
done:
  ret void
}

; Partition prototypes by primitive count (threshold = 32768 matching pbrt_bvh_build_ex):
;   - Large prototypes (>= 32768 prims): finalize sequentially on main thread so each prototype's
;     internal parallel SAH BVH build & MBVH8 upgrade uses all CPU cores!
;   - Small prototypes (< 32768 prims): finalize in parallel across prototypes when >= 4, else sequentially.
define internal void @finalize_deferred_protos(ptr %ctx) nounwind {
entry:
  %job = alloca %struct.ProtoJobCtx, align 8
  %stk_small = alloca [256 x ptr], align 8
  %sc = load ptr, ptr %ctx, align 8
  %aux_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux = load ptr, ptr %aux_p, align 8
  %no_aux = icmp eq ptr %aux, null
  br i1 %no_aux, label %done, label %ld
ld:
  %prs_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 3
  %nprs_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 4
  %protos = load ptr, ptr %prs_p, align 8
  %n_protos = load i32, ptr %nprs_p, align 4
  %no_p = icmp eq ptr %protos, null
  %no_n = icmp sle i32 %n_protos, 0
  %skip = or i1 %no_p, %no_n
  br i1 %skip, label %done, label %go
go:
  %tp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %tp_p, align 8
  %use_stk = icmp sle i32 %n_protos, 256
  br i1 %use_stk, label %part_init, label %alloc_small
alloc_small:
  %np64_a = sext i32 %n_protos to i64
  %sb = shl i64 %np64_a, 3
  %heap_sm = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sb)
  %sm_oom = icmp eq ptr %heap_sm, null
  br i1 %sm_oom, label %seq_all, label %part_init
part_init:
  %small_arr = phi ptr [ %stk_small, %go ], [ %heap_sm, %alloc_small ]
  %free_sm = phi i1 [ false, %go ], [ true, %alloc_small ]
  br label %part_loop
part_loop:
  %i = phi i32 [ 0, %part_init ], [ %i1, %part_next ]
  %n_sm = phi i32 [ 0, %part_init ], [ %n_sm_n, %part_next ]
  %pd = icmp sge i32 %i, %n_protos
  br i1 %pd, label %part_done, label %part_step
part_step:
  %i64 = sext i32 %i to i64
  %sl = getelementptr ptr, ptr %protos, i64 %i64
  %pr = load ptr, ptr %sl, align 8
  %ok = icmp ne ptr %pr, null
  br i1 %ok, label %part_chk, label %part_next
part_chk:
  %nprim = call i64 @proto_count_prims(ptr %pr)
  %is_large = icmp sge i64 %nprim, 32768
  br i1 %is_large, label %fin_large, label %add_small
fin_large:
  %rc_l = call i32 @finalize_leaf_proto(ptr %pr, ptr %texs)
  br label %part_next
add_small:
  %ns64_w = sext i32 %n_sm to i64
  %sm_slot = getelementptr ptr, ptr %small_arr, i64 %ns64_w
  store ptr %pr, ptr %sm_slot, align 8
  %n_sm1 = add i32 %n_sm, 1
  br label %part_next
part_next:
  %n_sm_n = phi i32 [ %n_sm, %part_step ], [ %n_sm, %fin_large ], [ %n_sm1, %add_small ]
  %i1 = add i32 %i, 1
  br label %part_loop
part_done:
  %par_sm = icmp sge i32 %n_sm, 4
  br i1 %par_sm, label %run_sm_par, label %run_sm_seq
run_sm_par:
  %j0 = getelementptr %struct.ProtoJobCtx, ptr %job, i64 0, i32 0
  %j1 = getelementptr %struct.ProtoJobCtx, ptr %job, i64 0, i32 1
  store ptr %small_arr, ptr %j0, align 8
  store ptr %texs, ptr %j1, align 8
  %ns64_p = sext i32 %n_sm to i64
  call void @lml_parallel_for(i64 0, i64 %ns64_p, i64 1, ptr @finalize_proto_worker, ptr %job)
  br label %cleanup_sm
run_sm_seq:
  %ks = phi i32 [ 0, %part_done ], [ %ks1, %run_sm_step ]
  %ks_done = icmp sge i32 %ks, %n_sm
  br i1 %ks_done, label %cleanup_sm, label %run_sm_step
run_sm_step:
  %ks64 = sext i32 %ks to i64
  %ssl = getelementptr ptr, ptr %small_arr, i64 %ks64
  %spr = load ptr, ptr %ssl, align 8
  %rc_s = call i32 @finalize_leaf_proto(ptr %spr, ptr %texs)
  %ks1 = add i32 %ks, 1
  br label %run_sm_seq
cleanup_sm:
  br i1 %free_sm, label %do_free_sm, label %done
do_free_sm:
  call void @lml_free(ptr %small_arr)
  br label %done
seq_all:
  %ai = phi i32 [ 0, %alloc_small ], [ %ai1, %seq_all_next ]
  %ad = icmp sge i32 %ai, %n_protos
  br i1 %ad, label %done, label %seq_all_step
seq_all_step:
  %ai64 = sext i32 %ai to i64
  %asl = getelementptr ptr, ptr %protos, i64 %ai64
  %apr = load ptr, ptr %asl, align 8
  %aok = icmp ne ptr %apr, null
  br i1 %aok, label %seq_all_fin, label %seq_all_next
seq_all_fin:
  %arc = call i32 @finalize_leaf_proto(ptr %apr, ptr %texs)
  br label %seq_all_next
seq_all_next:
  %ai1 = add i32 %ai, 1
  br label %seq_all
done:
  ret void
}

define internal i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %rev) nounwind {
entry:
  %ctex = alloca %struct.PbrtTexture, align 8
  %rev1 = and i32 %rev, 1
  %nt_arr_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %nt_cnt_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %nt_arr = load ptr, ptr %nt_arr_p, align 8
  %nt_cnt = load i32, ptr %nt_cnt_p, align 4
  %tn_a = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_alpha)
  %tid_a = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tn_a)
  %has_a = icmp sge i32 %tid_a, 0
  br i1 %has_a, label %pack_tid, label %chk_const_a
chk_const_a:
  %p_a = call ptr @pbrt_pl_find(ptr %pl, ptr @k_alpha)
  %has_pa = icmp ne ptr %p_a, null
  br i1 %has_pa, label %rd_const_a, label %ret_rev
rd_const_a:
  %av = call float @pbrt_pl_get_float(ptr %pl, ptr @k_alpha, float 1.0)
  %lt1 = fcmp olt float %av, 1.0
  br i1 %lt1, label %mk_const_a, label %ret_rev
mk_const_a:
  ; Keep the original value. Only an exact zero is an invisible emitter.
  %tszp = getelementptr %struct.PbrtTexture, ptr null, i64 1
  %tsz = ptrtoint ptr %tszp to i64
  call void @llvm.memset.p0.i64(ptr %ctex, i8 0, i64 %tsz, i1 false)
  %cf2 = getelementptr %struct.PbrtTexture, ptr %ctex, i64 0, i32 2
  %cf3 = getelementptr %struct.PbrtTexture, ptr %ctex, i64 0, i32 3
  %cf4 = getelementptr %struct.PbrtTexture, ptr %ctex, i64 0, i32 4
  %av3 = call %struct.Vec3f @pbrt_vec3_make(float %av, float %av, float %av)
  store %struct.Vec3f %av3, ptr %cf2, align 4
  store float 1.0, ptr %cf3, align 4
  store float 1.0, ptr %cf4, align 4
  %sc_a = load ptr, ptr %ctx, align 8
  %tid_c = call i32 @pbrt_scene_add_texture(ptr %sc_a, ptr %ctex)
  %ok_c = icmp sge i32 %tid_c, 0
  br i1 %ok_c, label %pack_tid, label %ret_rev
pack_tid:
  %tid_fin = phi i32 [ %tid_a, %entry ], [ %tid_c, %mk_const_a ]
  %ap1 = add i32 %tid_fin, 1
  %ash = shl i32 %ap1, 1
  %res = or i32 %ash, %rev1
  ret i32 %res
ret_rev:
  ret i32 %rev1
}

define internal i32 @add_mesh_target(ptr %ctx, ptr %mesh) nounwind {
entry:
  %cp_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %cp = load ptr, ptr %cp_p, align 8
  %has_p = icmp ne ptr %cp, null
  br i1 %has_p, label %to_proto, label %to_scene
to_proto:
  %pid = call i32 @pbrt_proto_add_mesh(ptr %cp, ptr %mesh)
  ret i32 %pid
to_scene:
  %sc = load ptr, ptr %ctx, align 8
  %sid = call i32 @pbrt_scene_add_mesh(ptr %sc, ptr %mesh)
  ret i32 %sid
}

define internal i32 @add_shape_target(ptr %ctx, ptr %shape) nounwind {
entry:
  %cp_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %cp = load ptr, ptr %cp_p, align 8
  %has_p = icmp ne ptr %cp, null
  br i1 %has_p, label %to_proto, label %to_scene
to_proto:
  %pid = call i32 @pbrt_proto_add_shape(ptr %cp, ptr %shape)
  ret i32 %pid
to_scene:
  %sc = load ptr, ptr %ctx, align 8
  %sid = call i32 @pbrt_scene_add_shape(ptr %sc, ptr %shape)
  ret i32 %sid
}

define internal i32 @add_curve_target(ptr %ctx, ptr %curve, i32 %depth) nounwind {
entry:
  %cp_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %cp = load ptr, ptr %cp_p, align 8
  %has_p = icmp ne ptr %cp, null
  br i1 %has_p, label %to_proto, label %to_scene
to_proto:
  %pid = call i32 @pbrt_proto_add_curve_parent(ptr %cp, ptr %curve, i32 %depth)
  ret i32 %pid
to_scene:
  %sc = load ptr, ptr %ctx, align 8
  %sid = call i32 @pbrt_scene_add_curve_parent(ptr %sc, ptr %curve, i32 %depth)
  ret i32 %sid
}

define internal ptr @cur_state(ptr %ctx) nounwind memory(read) alwaysinline {
entry:
  %spp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %sp = load i32, ptr %spp, align 4
  %sp64 = sext i32 %sp to i64
  %st = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 %sp64
  ret ptr %st
}

declare void @pbrt_scene_compose(ptr, ptr, ptr)

define internal void @ctm_concat(ptr %ctx, ptr %t) nounwind {
entry:
  %tmp = alloca %struct.Transform, align 16
  %st = call ptr @cur_state(ptr %ctx)
  %bits_p = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 12
  %bits = load i32, ptr %bits_p, align 4
  %do_s0 = and i32 %bits, 1
  %do_s = icmp ne i32 %do_s0, 0
  br i1 %do_s, label %upd_s, label %chk_e
upd_s:
  %ctm = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 0
  call void @pbrt_scene_compose(ptr %ctm, ptr %t, ptr %tmp)
  call void @llvm.memcpy.p0.p0.i64(ptr %ctm, ptr %tmp, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  br label %chk_e
chk_e:
  %do_e0 = and i32 %bits, 2
  %do_e = icmp ne i32 %do_e0, 0
  br i1 %do_e, label %upd_e, label %done
upd_e:
  %ctm_e = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 13
  call void @pbrt_scene_compose(ptr %ctm_e, ptr %t, ptr %tmp)
  call void @llvm.memcpy.p0.p0.i64(ptr %ctm_e, ptr %tmp, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  br label %done
done:
  ret void
}

; Expect a quoted string token, return newly strdup'd string (or null)
; Same ASCII folding and separator removal as v4 normalizeArg. The
; argument is a private arena copy, not the lexer's input buffer.
define internal void @normalize_option(ptr captures(none) %name) nounwind memory(argmem: readwrite) {
entry:
  br label %loop
loop:
  %src = phi ptr [ %name, %entry ], [ %src1, %step ]
  %dst = phi ptr [ %name, %entry ], [ %dst1, %step ]
  %c = load i8, ptr %src, align 1
  %end = icmp eq i8 %c, 0
  br i1 %end, label %done, label %step
step:
  %dash = icmp eq i8 %c, 45
  %us = icmp eq i8 %c, 95
  %skip = or i1 %dash, %us
  %index = sub i8 %c, 65
  %upper = icmp ult i8 %index, 26
  %lower = or i8 %c, 32
  %value = select i1 %upper, i8 %lower, i8 %c
  store i8 %value, ptr %dst, align 1
  %src1 = getelementptr i8, ptr %src, i64 1
  %next = getelementptr i8, ptr %dst, i64 1
  %dst1 = select i1 %skip, ptr %dst, ptr %next
  br label %loop
done:
  store i8 0, ptr %dst, align 1
  ret void
}

define internal ptr @consume_string(ptr %lex) nounwind {
entry:
  %k = call i32 @pbrt_lex_peek(ptr %lex)
  %ok = icmp eq i32 %k, 2
  br i1 %ok, label %take, label %ret_null
take:
  %s = call ptr @pbrt_lex_str(ptr %lex)
  %dup = call ptr @pbrt_strdup(ptr %s)
  call void @pbrt_lex_consume(ptr %lex)
  ret ptr %dup
ret_null:
  ret ptr null
}

; Expect a quoted string token, return arena-allocated string (or null)
define internal ptr @consume_string_arena(ptr %lex, ptr %arena) nounwind {
entry:
  %k = call i32 @pbrt_lex_peek(ptr %lex)
  %ok = icmp eq i32 %k, 2
  br i1 %ok, label %take, label %ret_null
take:
  %s = call ptr @pbrt_lex_str(ptr %lex)
  %dup = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr %s)
  call void @pbrt_lex_consume(ptr %lex)
  ret ptr %dup
ret_null:
  ret ptr null
}

; A failed constructor must survive concatenation, even if rounding makes
; the final matrix invertible. Preserve the missing inverse like v4 until
; Identity or Transform replaces the affected endpoint. Geometry retains
; its original fallback after WorldBegin.
define internal void @invalid_inverse(ptr %ctx, ptr %xf) nounwind {
entry:
  %world_flag = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 15
  %world = load i32, ptr %world_flag, align 4
  %options = icmp eq i32 %world, 0
  br i1 %options, label %mark, label %done
mark:
  %inv = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  call void @llvm.memset.p0.i64(ptr %inv, i8 -1, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  br label %done
done:
  ret void
}

; Parse 16 floats inside [ ... ] into column-major -> row-major Transform
define internal void @parse_matrix16(ptr %ctx, ptr %lex, ptr %out_xf) nounwind {
entry:
  %a = alloca [16 x float], align 32
  %inverse = alloca [16 x float], align 32
  %k0 = call i32 @pbrt_lex_peek(ptr %lex)
  %is_lb = icmp eq i32 %k0, 3
  br i1 %is_lb, label %eat_lb, label %rd_loop
eat_lb:
  call void @pbrt_lex_consume(ptr %lex)
  br label %rd_loop
rd_loop:
  %i = phi i32 [ 0, %entry ], [ 0, %eat_lb ], [ %i1, %rd_step ]
  %done = icmp sge i32 %i, 16
  br i1 %done, label %eat_rb, label %rd_step
rd_step:
  %v = call float @pbrt_lex_next_f32(ptr %lex)
  %i64 = sext i32 %i to i64
  %ap = getelementptr [16 x float], ptr %a, i64 0, i64 %i64
  store float %v, ptr %ap, align 4
  %i1 = add i32 %i, 1
  br label %rd_loop
eat_rb:
  %kr = call i32 @pbrt_lex_peek(ptr %lex)
  %is_rb = icmp eq i32 %kr, 4
  br i1 %is_rb, label %do_rb, label %fill_mat
do_rb:
  call void @pbrt_lex_consume(ptr %lex)
  br label %fill_mat
fill_mat:
  ; Transpose(Transform(input)) in v4 inverts the original array. Reversing
  ; that order changes rounding in the world-from-camera transform.
  %ok = call i32 @pbrt_mat4_invert(ptr %a, ptr %inverse)
  %inv_bad = icmp eq i32 %ok, 0
  br i1 %inv_bad, label %inv_fb, label %transpose
transpose:
  %mp = getelementptr %struct.Transform, ptr %out_xf, i64 0, i32 0
  %mip = getelementptr %struct.Transform, ptr %out_xf, i64 0, i32 1
  call void @pbrt_mat4_transpose(ptr %a, ptr %mp)
  call void @pbrt_mat4_transpose(ptr %inverse, ptr %mip)
  br label %inv_done
inv_fb:
  call void @pbrt_xform_identity(ptr %out_xf)
  call void @invalid_inverse(ptr %ctx, ptr %out_xf)
  br label %inv_done
inv_done:
  ret void
}

; ============================================================================
; Material Builder (shared by Material & MakeNamedMaterial)
; ============================================================================

; Convert reflectance to k only after sampling its albedo spectrum. A literal
; RGB reflectance must take the same path as a named constant texture.
define internal i32 @conductor_reflectance_texture(ptr %sc, ptr %pl, ptr %space, i32 %existing, %struct.Vec3f %grey) nounwind {
entry:
  %tex = alloca %struct.PbrtTexture, align 8
  %found = icmp sge i32 %existing, 0
  br i1 %found, label %reuse, label %add
reuse:
  ret i32 %existing
add:
  store %struct.PbrtTexture zeroinitializer, ptr %tex, align 8
  %rgb = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_reflectance, %struct.Vec3f %grey)
  %cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_reflectance, ptr %space)
  %value = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 2
  %input_space = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 9
  store %struct.Vec3f %rgb, ptr %value, align 4
  store ptr %cs, ptr %input_space, align 8
  %id = call i32 @pbrt_scene_add_texture(ptr %sc, ptr %tex)
  ret i32 %id
}

; A per-axis literal overrides a shared texture too. Resolve its key before
; looking up either the texture or its constant fallback.
define internal i1 @parse_roughness(ptr %pl, ptr %table, i32 %count, ptr %iso, ptr %u, ptr %v, float %fallback, ptr %scalar, ptr %axes, i1 %layered) nounwind {
entry:
  %up = call ptr @pbrt_pl_find(ptr %pl, ptr %u)
  %vp = call ptr @pbrt_pl_find(ptr %pl, ptr %v)
  %du = icmp eq ptr %up, null
  %dv = icmp eq ptr %vp, null
  %ku = select i1 %du, ptr %iso, ptr %u
  %kv = select i1 %dv, ptr %iso, ptr %v
  %un = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr %ku)
  %vn = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr %kv)
  %tu = call i32 @name_table_find(ptr %table, i32 %count, ptr %un)
  %tv = call i32 @name_table_find(ptr %table, i32 %count, ptr %vn)
  %ru = call float @pbrt_pl_get_float(ptr %pl, ptr %ku, float %fallback)
  %rv = call float @pbrt_pl_get_float(ptr %pl, ptr %kv, float %fallback)
  store float %ru, ptr %scalar, align 4
  %a = insertvalue { i32, i32, float } poison, i32 %tu, 0
  %b = insertvalue { i32, i32, float } %a, i32 %tv, 1
  %c = insertvalue { i32, i32, float } %b, float %rv, 2
  store { i32, i32, float } %c, ptr %axes, align 4
  %has_u = icmp sge i32 %tu, 0
  %has_v = icmp sge i32 %tv, 0
  %textured = or i1 %has_u, %has_v
  %aniso = fcmp une float %ru, %rv
  ; Bare conductors already have independent U and V scalar fields.
  %split = and i1 %layered, %aniso
  %use_axes = or i1 %textured, %split
  ret i1 %use_axes
}

; Bare conductors and dielectrics use the same two roughness axes. Keep
; the IDs alongside the scalar defaults so that a UV hit can resolve them.
define internal void @parse_surface_roughness(ptr %pl, ptr %nt_arr, i32 %nt_cnt, ptr captures(none) %mat) nounwind {
entry:
  %f7 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %c_axes = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 24, i32 0
  %c_flags = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 25
  %c_diff = call i1 @parse_roughness(ptr %pl, ptr %nt_arr, i32 %nt_cnt, ptr @k_roughness, ptr @k_uroughness, ptr @k_vroughness, float 0.0, ptr %f7, ptr %c_axes, i1 false)
  %c_rv_p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 24, i32 0, i32 2
  %c_rv = load float, ptr %c_rv_p, align 4
  store float %c_rv, ptr %f8, align 4
  %c_axes_flag = zext i1 %c_diff to i32
  store i32 %c_axes_flag, ptr %c_flags, align 4
  ret void
}

; Direct spectra and named constant textures use one evaluation path.
; A synthetic texture also lets composite texture children retain their curves.
define internal i32 @spectrum_texture(ptr %sc, ptr %pl, ptr %name, i32 %fallback) nounwind {
entry:
  %tex = alloca %struct.PbrtTexture, align 8
  %param = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %curve = call ptr @new_spectrum_curve(ptr %param, i32 0, ptr null)
  %missing = icmp eq ptr %curve, null
  br i1 %missing, label %use_default, label %add
add:
  store %struct.PbrtTexture zeroinitializer, ptr %tex, align 8
  %vp = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 2
  %extra = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 8
  %rgb = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr %name, %struct.Vec3f zeroinitializer)
  store i32 13, ptr %tex, align 4
  store %struct.Vec3f %rgb, ptr %vp, align 4
  store ptr %curve, ptr %extra, align 8
  %id = call i32 @pbrt_scene_add_texture(ptr %sc, ptr %tex)
  %ok = icmp sge i32 %id, 0
  br i1 %ok, label %done, label %release
release:
  call void @lml_free(ptr %curve)
  br label %use_default
use_default:
  ret i32 %fallback
done:
  ret i32 %id
}

define internal i32 @build_material(ptr %ctx, ptr %type_str, ptr %pl) nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 8
  %nm_tex = alloca %struct.PbrtTexture, align 8
  %sss_sa = alloca %struct.Vec3f, align 4
  %sss_ss = alloca %struct.Vec3f, align 4
  %sc = load ptr, ptr %ctx, align 8
  %mszp = getelementptr %struct.PbrtMaterial, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mat, i8 0, i64 %msz, i1 false)
  %rgb_state = call ptr @cur_state(ptr %ctx)
  %rgb_csp = getelementptr %struct.PbrtGfxState, ptr %rgb_state, i64 0, i32 9
  %rgb_cs = load ptr, ptr %rgb_csp, align 8
  %rgb0_slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 18, i32 0
  %rgb1_slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 18, i32 1
  %rgb2_slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 18, i32 2

  %f0 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12

  store i32 -1, ptr %f1, align 4
  store i32 -1, ptr %f2, align 4
  store i32 -1, ptr %f3, align 4
  %grey = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %blk = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  store %struct.Vec3f %grey, ptr %f4, align 4
  store %struct.Vec3f %blk, ptr %f5, align 4
  store %struct.Vec3f %blk, ptr %f6, align 4
  store float 1.5, ptr %f9, align 4
  %remap = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_remaprough, i32 1)
  store i32 %remap, ptr %f12, align 4

  ; Lookup optional texture reflectance
  %nt_arr_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %nt_cnt_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %nt_arr = load ptr, ptr %nt_arr_p, align 8
  %nt_cnt = load i32, ptr %nt_cnt_p, align 4
  %tname_r = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_reflectance)
  %named_tid_r = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tname_r)
  %tid_r = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr @k_reflectance, i32 %named_tid_r)
  store i32 %tid_r, ptr %f1, align 4

  ; Lookup optional texture displacement (bump map) -> pack ((disp_tid + 1) & 16383) << 4 in mat.f17
  ; Lookup optional string normalmap -> pack ((nmap_tid + 1) & 16383) << 18 in mat.f17 (LINEAR decoding)
  %f17 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  %tname_d = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_displacement)
  %tid_d = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tname_d)
  %has_disp = icmp sge i32 %tid_d, 0
  %disp_p1 = add i32 %tid_d, 1
  %disp_cl = and i32 %disp_p1, 16383
  %disp_sh = shl i32 %disp_cl, 4
  %disp_bits = select i1 %has_disp, i32 %disp_sh, i32 0

  %nm_fn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_normalmap, ptr null)
  %nm_nn = icmp ne ptr %nm_fn, null
  br i1 %nm_nn, label %chk_nm_ne, label %st_f17
chk_nm_ne:
  %nm_c0 = load i8, ptr %nm_fn, align 1
  %nm_has = icmp ne i8 %nm_c0, 0
  br i1 %nm_has, label %load_nm, label %st_f17
load_nm:
  %nm_cdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %nm_cd = load ptr, ptr %nm_cdp, align 8
  %nm_full = call ptr @resolve_input(ptr %nm_cd, ptr %nm_fn)
  %nm_f_ok = icmp ne ptr %nm_full, null
  br i1 %nm_f_ok, label %nm_lookup, label %st_f17
nm_lookup:
  ; Cache flags: linear decode (1) plus native normal-map grid (2).
  ; The same file may also be used as a filtered linear imagemap.
  %nm_cached = call ptr @mip_cache_find(ptr %ctx, ptr %nm_full, i32 2, i32 1, float 8.0, i32 3, float 0.0)
  %nm_hit = icmp ne ptr %nm_cached, null
  br i1 %nm_hit, label %nm_use_cache, label %nm_new_mm
nm_use_cache:
  call void @lml_free(ptr %nm_full)
  br label %nm_mk_tex
nm_new_mm:
  %nm_mm_new = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.PbrtMIPMap, ptr null, i64 1) to i64))
  %nm_mm_null = icmp eq ptr %nm_mm_new, null
  br i1 %nm_mm_null, label %nm_oom, label %nm_put
nm_oom:
  call void @lml_free(ptr %nm_full)
  br label %st_f17
nm_put:
  %nm_put_ok = call i32 @mip_cache_put(ptr %ctx, ptr %nm_full, i32 2, i32 1, float 8.0, ptr %nm_mm_new, i32 3, float 0.0)
  call void @lml_free(ptr %nm_full)
  %nm_put_g = icmp ne i32 %nm_put_ok, 0
  br i1 %nm_put_g, label %nm_mk_tex, label %nm_put_fail
nm_put_fail:
  call void @lml_free(ptr %nm_mm_new)
  br label %st_f17
nm_mk_tex:
  %nm_mm_fin = phi ptr [ %nm_cached, %nm_use_cache ], [ %nm_mm_new, %nm_put ]
  %nm_is_sh = phi i32 [ 1, %nm_use_cache ], [ 0, %nm_put ]
  %nm_tszp = getelementptr %struct.PbrtTexture, ptr null, i64 1
  %nm_tsz = ptrtoint ptr %nm_tszp to i64
  call void @llvm.memset.p0.i64(ptr %nm_tex, i8 0, i64 %nm_tsz, i1 false)
  %nt0 = getelementptr %struct.PbrtTexture, ptr %nm_tex, i64 0, i32 0
  %nt1 = getelementptr %struct.PbrtTexture, ptr %nm_tex, i64 0, i32 1
  %nt2 = getelementptr %struct.PbrtTexture, ptr %nm_tex, i64 0, i32 2
  %nt3 = getelementptr %struct.PbrtTexture, ptr %nm_tex, i64 0, i32 3
  %nt4 = getelementptr %struct.PbrtTexture, ptr %nm_tex, i64 0, i32 4
  %nt7 = getelementptr %struct.PbrtTexture, ptr %nm_tex, i64 0, i32 7
  store i32 1, ptr %nt0, align 4 ; ImageMap
  store i32 %nm_is_sh, ptr %nt1, align 4
  %nm_def = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 1.0)
  store %struct.Vec3f %nm_def, ptr %nt2, align 4
  store float 1.0, ptr %nt3, align 4
  store float 1.0, ptr %nt4, align 4
  store ptr %nm_mm_fin, ptr %nt7, align 8
  %tid_nm = call i32 @pbrt_scene_add_texture(ptr %sc, ptr %nm_tex)
  %has_nm = icmp sge i32 %tid_nm, 0
  %nm_p1 = add i32 %tid_nm, 1
  %nm_cl = and i32 %nm_p1, 16383
  %nm_sh = shl i32 %nm_cl, 18
  %nm_bits_ok = select i1 %has_nm, i32 %nm_sh, i32 0
  br label %st_f17
st_f17:
  %nm_bits = phi i32 [ 0, %entry ], [ 0, %chk_nm_ne ], [ 0, %load_nm ], [ 0, %nm_oom ], [ 0, %nm_put_fail ], [ %nm_bits_ok, %nm_mk_tex ]
  %m17_pack = or i32 %disp_bits, %nm_bits
  store i32 %m17_pack, ptr %f17, align 4

  %is_diff = call i32 @lml_str_eq(ptr %type_str, ptr @k_diffuse)
  %bd = icmp ne i32 %is_diff, 0
  br i1 %bd, label %m_diff, label %chk_cond

m_diff:
  store i32 0, ptr %f0, align 4
  %r_d = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_reflectance, %struct.Vec3f %grey)
  %r_d_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_reflectance, ptr %rgb_cs)
  store ptr %r_d_cs, ptr %rgb0_slot, align 8
  store %struct.Vec3f %r_d, ptr %f4, align 4
  br label %finish

chk_cond:
  %is_c = call i32 @lml_str_eq(ptr %type_str, ptr @k_conductor)
  %bc = icmp ne i32 %is_c, 0
  br i1 %bc, label %m_cond, label %chk_diel

m_cond:
  store i32 1, ptr %f0, align 4
  %fb_ce = call %struct.Vec3f @pbrt_vec3_make(float f0x3E4CCCCD, float f0x3F666666, float 1.5)
  %fb_ck = call %struct.Vec3f @pbrt_vec3_make(float f0x40466666, float f0x4019999A, float f0x3FF33333)
  %def_ce = call %struct.Vec3f @parser_named_spec_rgb(ptr @k_cu_eta, %struct.Vec3f %fb_ce)
  %def_ck = call %struct.Vec3f @parser_named_spec_rgb(ptr @k_cu_k, %struct.Vec3f %fb_ck)
  %c_p_eta = call ptr @pbrt_pl_find(ptr %pl, ptr @k_eta)
  %c_p_k = call ptr @pbrt_pl_find(ptr %pl, ptr @k_k)
  %c_p_ref = call ptr @pbrt_pl_find(ptr %pl, ptr @k_reflectance)
  %c_no_ek0 = icmp eq ptr %c_p_eta, null
  %c_no_ek1 = icmp eq ptr %c_p_k, null
  %c_no_ek = and i1 %c_no_ek0, %c_no_ek1
  %c_has_ref = icmp ne ptr %c_p_ref, null
  %c_use_ref = and i1 %c_no_ek, %c_has_ref
  br i1 %c_use_ref, label %m_cond_ref, label %m_cond_ek
m_cond_ref:
  %cond_refl = call i32 @conductor_reflectance_texture(ptr %sc, ptr %pl, ptr %rgb_cs, i32 %tid_r, %struct.Vec3f %grey)
  store i32 %cond_refl, ptr %f1, align 4
  br label %m_cond_st
m_cond_ek:
  %curve_eta = call i32 @conductor_curve(ptr %ctx, ptr %c_p_eta, ptr @k_cu_eta, ptr %mat, i32 0)
  %curve_k = call i32 @conductor_curve(ptr %ctx, ptr %c_p_k, ptr @k_cu_k, ptr %mat, i32 1)
  store i32 %curve_eta, ptr %f2, align 4
  store i32 %curve_k, ptr %f3, align 4
  store i32 -1, ptr %f1, align 4
  %ce_ek = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_eta, %struct.Vec3f %def_ce)
  %ce_ek_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_eta, ptr %rgb_cs)
  store ptr %ce_ek_cs, ptr %rgb0_slot, align 8
  %ck_ek = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_k, %struct.Vec3f %def_ck)
  %ck_ek_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_k, ptr %rgb_cs)
  store ptr %ck_ek_cs, ptr %rgb1_slot, align 8
  br label %m_cond_st
m_cond_st:
  %ce = phi %struct.Vec3f [ { float 1.0, float 1.0, float 1.0 }, %m_cond_ref ], [ %ce_ek, %m_cond_ek ]
  %ck = phi %struct.Vec3f [ zeroinitializer, %m_cond_ref ], [ %ck_ek, %m_cond_ek ]
  store %struct.Vec3f %ce, ptr %f4, align 4
  store %struct.Vec3f %ck, ptr %f5, align 4
  call void @parse_surface_roughness(ptr %pl, ptr %nt_arr, i32 %nt_cnt, ptr %mat)
  br label %finish

chk_diel:
  %is_e = call i32 @lml_str_eq(ptr %type_str, ptr @k_dielectric)
  %be = icmp ne i32 %is_e, 0
  br i1 %be, label %m_diel, label %chk_dt

m_diel:
  store i32 2, ptr %f0, align 4
  %eta_e = call float @pbrt_pl_get_float(ptr %pl, ptr @k_eta, float 1.5)
  call void @parse_surface_roughness(ptr %pl, ptr %nt_arr, i32 %nt_cnt, ptr %mat)
  store float %eta_e, ptr %f9, align 4
  call void @parser_pack_spectral_eta(ptr %pl, ptr @k_eta, ptr %mat)
  br label %finish

chk_dt:
  %is_dt = call i32 @lml_str_eq(ptr %type_str, ptr @k_difftrans)
  %bdt = icmp ne i32 %is_dt, 0
  br i1 %bdt, label %m_dt, label %chk_cd

m_dt:
  store i32 3, ptr %f0, align 4
  %tname_dt = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_transmittance)
  %named_tid_dt = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tname_dt)
  %tid_dt = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr @k_transmittance, i32 %named_tid_dt)
  store i32 %tid_dt, ptr %f2, align 4
  %qgrey = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 0.25)
  %dt_r = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_reflectance, %struct.Vec3f %qgrey)
  %dt_r_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_reflectance, ptr %rgb_cs)
  store ptr %dt_r_cs, ptr %rgb0_slot, align 8
  %dt_t = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_transmittance, %struct.Vec3f %qgrey)
  %dt_t_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_transmittance, ptr %rgb_cs)
  store ptr %dt_t_cs, ptr %rgb1_slot, align 8
  %dt_sc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)
  store i32 1, ptr %f3, align 4
  store %struct.Vec3f %dt_r, ptr %f4, align 4
  store %struct.Vec3f %dt_t, ptr %f5, align 4
  store float %dt_sc, ptr %f10, align 4
  br label %finish

chk_cd:
  %is_cd = call i32 @lml_str_eq(ptr %type_str, ptr @k_coateddiff)
  %bcd = icmp ne i32 %is_cd, 0
  br i1 %bcd, label %m_cd, label %chk_cc

m_cd:
  store i32 4, ptr %f0, align 4
  %cd_r = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_reflectance, %struct.Vec3f %grey)
  %cd_r_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_reflectance, ptr %rgb_cs)
  store ptr %cd_r_cs, ptr %rgb0_slot, align 8
  %cd_a_curve = call ptr @pbrt_pl_find(ptr %pl, ptr @k_albedo)
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %cd_a_curve, i32 3)
  %cd_a = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_albedo, %struct.Vec3f %blk)
  %cd_a_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_albedo, ptr %rgb_cs)
  store ptr %cd_a_cs, ptr %rgb2_slot, align 8
  store %struct.Vec3f %cd_r, ptr %f4, align 4
  store %struct.Vec3f %cd_a, ptr %f6, align 4
  %tn_cdr0 = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_roughness)
  %tid_cdr0 = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tn_cdr0)
  %tn_cdr1 = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_if_rough)
  %tid_cdr1 = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tn_cdr1)
  %has_cdr1 = icmp sge i32 %tid_cdr1, 0
  %tid_cdr = select i1 %has_cdr1, i32 %tid_cdr1, i32 %tid_cdr0
  %tn_cdru = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_uroughness)
  %tid_cdru0 = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tn_cdru)
  %has_cdru = icmp sge i32 %tid_cdru0, 0
  %tid_cdru = select i1 %has_cdru, i32 %tid_cdru0, i32 %tid_cdr
  %tn_cdrv = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_vroughness)
  %tid_cdrv0 = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tn_cdrv)
  %has_cdrv = icmp sge i32 %tid_cdrv0, 0
  %tid_cdrv = select i1 %has_cdrv, i32 %tid_cdrv0, i32 %tid_cdr
  store i32 %tid_cdru, ptr %f2, align 4
  store i32 %tid_cdrv, ptr %f3, align 4
  %rcd0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_roughness, float 0.0)
  %rcd1 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_if_rough, float %rcd0)
  %rcdu = call float @pbrt_pl_get_float(ptr %pl, ptr @k_uroughness, float %rcd1)
  %rcdv = call float @pbrt_pl_get_float(ptr %pl, ptr @k_vroughness, float %rcd1)
  %ecd0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_eta, float 1.5)
  %ecd1 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_if_eta, float %ecd0)
  %th_cd = call float @pbrt_pl_get_float(ptr %pl, ptr @k_thickness, float f0x3C23D70A) ; 0.01
  store float %rcdu, ptr %f7, align 4
  store float %rcdv, ptr %f8, align 4
  store float %ecd1, ptr %f9, align 4
  store float %th_cd, ptr %f10, align 4
  call void @parser_pack_spectral_eta(ptr %pl, ptr @k_eta, ptr %mat)
  call void @parser_pack_spectral_eta(ptr %pl, ptr @k_if_eta, ptr %mat)
  br label %coating

chk_cc:
  %is_cc = call i32 @lml_str_eq(ptr %type_str, ptr @k_coatedcond)
  %bcc = icmp ne i32 %is_cc, 0
  br i1 %bcc, label %m_cc, label %chk_if

m_cc:
  store i32 5, ptr %f0, align 4
  %fb_cce = call %struct.Vec3f @pbrt_vec3_make(float f0x3E4CCCCD, float f0x3F666666, float 1.5)
  %fb_cck = call %struct.Vec3f @pbrt_vec3_make(float f0x40466666, float f0x4019999A, float f0x3FF33333)
  %def_cce = call %struct.Vec3f @parser_named_spec_rgb(ptr @k_cu_eta, %struct.Vec3f %fb_cce)
  %def_cck = call %struct.Vec3f @parser_named_spec_rgb(ptr @k_cu_k, %struct.Vec3f %fb_cck)
  %cc_pe0 = call ptr @pbrt_pl_find(ptr %pl, ptr @k_eta)
  %cc_pe1 = call ptr @pbrt_pl_find(ptr %pl, ptr @k_cd_eta)
  %cc_pk0 = call ptr @pbrt_pl_find(ptr %pl, ptr @k_k)
  %cc_pk1 = call ptr @pbrt_pl_find(ptr %pl, ptr @k_cd_k)
  %cc_pr = call ptr @pbrt_pl_find(ptr %pl, ptr @k_reflectance)
  %cc_ne0 = icmp eq ptr %cc_pe0, null
  %cc_ne1 = icmp eq ptr %cc_pe1, null
  %cc_nk0 = icmp eq ptr %cc_pk0, null
  %cc_nk1 = icmp eq ptr %cc_pk1, null
  %cc_ne = and i1 %cc_ne0, %cc_ne1
  %cc_nk = and i1 %cc_nk0, %cc_nk1
  %cc_no_ek = and i1 %cc_ne, %cc_nk
  %cc_has_r = icmp ne ptr %cc_pr, null
  %cc_use_ref = and i1 %cc_no_ek, %cc_has_r
  br i1 %cc_use_ref, label %m_cc_ref, label %m_cc_ek
m_cc_ref:
  %cc_refl = call i32 @conductor_reflectance_texture(ptr %sc, ptr %pl, ptr %rgb_cs, i32 %tid_r, %struct.Vec3f %grey)
  store i32 %cc_refl, ptr %f1, align 4
  br label %m_cc_st
m_cc_ek:
  %cc_pe = select i1 %cc_ne1, ptr %cc_pe0, ptr %cc_pe1
  %cc_pk = select i1 %cc_nk1, ptr %cc_pk0, ptr %cc_pk1
  %cc_curve_eta = call i32 @conductor_curve(ptr %ctx, ptr %cc_pe, ptr @k_cu_eta, ptr %mat, i32 0)
  %cc_curve_k = call i32 @conductor_curve(ptr %ctx, ptr %cc_pk, ptr @k_cu_k, ptr %mat, i32 1)
  store i32 %cc_curve_eta, ptr %f2, align 4
  store i32 %cc_curve_k, ptr %f3, align 4
  store i32 -1, ptr %f1, align 4
  %cce0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_eta, %struct.Vec3f %def_cce)
  %cce_e = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_cd_eta, %struct.Vec3f %cce0)
  %cce_e_key = select i1 %cc_ne1, ptr @k_eta, ptr @k_cd_eta
  %cce_e_cs = call ptr @literal_rgb_space(ptr %pl, ptr %cce_e_key, ptr %rgb_cs)
  store ptr %cce_e_cs, ptr %rgb0_slot, align 8
  %cck0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_k, %struct.Vec3f %def_cck)
  %cck_e = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_cd_k, %struct.Vec3f %cck0)
  %cck_e_key = select i1 %cc_nk1, ptr @k_k, ptr @k_cd_k
  %cck_e_cs = call ptr @literal_rgb_space(ptr %pl, ptr %cck_e_key, ptr %rgb_cs)
  store ptr %cck_e_cs, ptr %rgb1_slot, align 8
  br label %m_cc_st
m_cc_st:
  %cce = phi %struct.Vec3f [ { float 1.0, float 1.0, float 1.0 }, %m_cc_ref ], [ %cce_e, %m_cc_ek ]
  %cck = phi %struct.Vec3f [ zeroinitializer, %m_cc_ref ], [ %cck_e, %m_cc_ek ]
  %cca_curve = call ptr @pbrt_pl_find(ptr %pl, ptr @k_albedo)
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %cca_curve, i32 3)
  %cca = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_albedo, %struct.Vec3f %blk)
  %cca_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_albedo, ptr %rgb_cs)
  store ptr %cca_cs, ptr %rgb2_slot, align 8
  store %struct.Vec3f %cce, ptr %f4, align 4
  store %struct.Vec3f %cck, ptr %f5, align 4
  store %struct.Vec3f %cca, ptr %f6, align 4
  %r_top0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_roughness, float 0.0)
  %cc_if_axes = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 24, i32 0
  %cc_cd_axes = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 24, i32 1
  %if_axes = call i1 @parse_roughness(ptr %pl, ptr %nt_arr, i32 %nt_cnt, ptr @k_if_rough, ptr @k_if_urough, ptr @k_if_vrough, float %r_top0, ptr %f7, ptr %cc_if_axes, i1 true)
  %cd_axes = call i1 @parse_roughness(ptr %pl, ptr %nt_arr, i32 %nt_cnt, ptr @k_cd_rough, ptr @k_cd_urough, ptr @k_cd_vrough, float 0.0, ptr %f8, ptr %cc_cd_axes, i1 true)
  %any_axes = or i1 %if_axes, %cd_axes
  %axes_flag = zext i1 %any_axes to i32
  %ecc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_if_eta, float 1.5)
  %th_cc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_thickness, float f0x3C23D70A)
  store float %ecc, ptr %f9, align 4
  store float %th_cc, ptr %f10, align 4
  call void @parser_pack_spectral_eta(ptr %pl, ptr @k_if_eta, ptr %mat)
  br label %coating

coating:
  %layer_axes = phi i32 [ 0, %m_cd ], [ %axes_flag, %m_cc_st ]
  ; The layer is independent of Sampler "seed". The other options are
  ; shared by coateddiffuse and coatedconductor, including texture IDs.
  %layer_seed_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 67
  %layer_seed = load i32, ptr %layer_seed_p, align 4
  %layer_n = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_nsamples, i32 1)
  %layer_depth = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_maxdepth, i32 10)
  %layer_g = call float @pbrt_pl_get_float(ptr %pl, ptr @k_g, float 0.0)
  %layer_gt = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_g)
  %layer_tt = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_thickness)
  %layer_g_id = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %layer_gt)
  %layer_t_id = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %layer_tt)
  %layer_s = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 19
  %layer_count = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 20
  %layer_d = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 21
  %layer_ti = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 22
  %layer_gi = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 23
  store float %layer_g, ptr %f11, align 4
  store i32 %layer_seed, ptr %layer_s, align 4
  store i32 %layer_n, ptr %layer_count, align 4
  store i32 %layer_depth, ptr %layer_d, align 4
  store i32 %layer_t_id, ptr %layer_ti, align 4
  store i32 %layer_g_id, ptr %layer_gi, align 4
  %has_gt = icmp sge i32 %layer_g_id, 0
  %has_tt = icmp sge i32 %layer_t_id, 0
  %has_layer_tex = or i1 %has_gt, %has_tt
  %layer_bit = select i1 %has_layer_tex, i32 2, i32 0
  %layer_flags = or i32 %layer_axes, %layer_bit
  %layer_fp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 25
  store i32 %layer_flags, ptr %layer_fp, align 4
  br label %finish

chk_if:
  %is_if_n = icmp eq ptr %type_str, null
  br i1 %is_if_n, label %m_if, label %chk_if_empty
chk_if_empty:
  %if_c0 = load i8, ptr %type_str, align 1
  %is_if_empty = icmp eq i8 %if_c0, 0
  br i1 %is_if_empty, label %m_if, label %chk_if_name
chk_if_name:
  %is_if = call i32 @lml_str_eq(ptr %type_str, ptr @k_interface)
  %is_none = call i32 @lml_str_eq(ptr %type_str, ptr @k_none)
  %bif0 = icmp ne i32 %is_if, 0
  %bif1 = icmp ne i32 %is_none, 0
  %bif = or i1 %bif0, %bif1
  br i1 %bif, label %m_if, label %chk_hair

m_if:
  store i32 6, ptr %f0, align 4
  br label %finish

chk_hair:
  %is_h = call i32 @lml_str_eq(ptr %type_str, ptr @k_hair)
  %bh = icmp ne i32 %is_h, 0
  br i1 %bh, label %m_hair, label %chk_td

m_hair:
  store i32 7, ptr %f0, align 4
  %bm = call float @pbrt_pl_get_float(ptr %pl, ptr @k_beta_m, float f0x3E99999A) ; 0.3
  %bn = call float @pbrt_pl_get_float(ptr %pl, ptr @k_beta_n, float f0x3E99999A) ; 0.3
  %alp = call float @pbrt_pl_get_float(ptr %pl, ptr @k_alpha, float 2.0)
  %eh = call float @pbrt_pl_get_float(ptr %pl, ptr @k_eta, float f0x3FC66666) ; 1.55
  store float %bm, ptr %f7, align 4
  store float %bn, ptr %f8, align 4
  store float %eh, ptr %f9, align 4

  %h_p_sa = call ptr @pbrt_pl_find(ptr %pl, ptr @k_sigma_a)
  %h_has_sa = icmp ne ptr %h_p_sa, null
  br i1 %h_has_sa, label %m_hair_sa, label %m_hair_chk_col

m_hair_sa:
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %h_p_sa, i32 1)
  %h_sa = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_a, %struct.Vec3f %blk)
  %h_sa_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_sigma_a, ptr %rgb_cs)
  store ptr %h_sa_cs, ptr %rgb1_slot, align 8
  store %struct.Vec3f %h_sa, ptr %f5, align 4
  store i32 1, ptr %f1, align 4
  %hp_sa = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %alp)
  store %struct.Vec3f %hp_sa, ptr %f4, align 4
  br label %finish

m_hair_chk_col:
  %h_p_ref = call ptr @pbrt_pl_find(ptr %pl, ptr @k_reflectance)
  %h_p_col = call ptr @pbrt_pl_find(ptr %pl, ptr @k_color)
  %h_has_ref = icmp ne ptr %h_p_ref, null
  %h_has_col = icmp ne ptr %h_p_col, null
  %h_any_col = or i1 %h_has_ref, %h_has_col
  br i1 %h_any_col, label %m_hair_col, label %m_hair_conc

m_hair_col:
  %h_col_k = select i1 %h_has_ref, ptr @k_reflectance, ptr @k_color
  %h_col_curve = call ptr @pbrt_pl_find(ptr %pl, ptr %h_col_k)
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %h_col_curve, i32 1)
  %h_col = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr %h_col_k, %struct.Vec3f %grey)
  %h_col_cs = call ptr @literal_rgb_space(ptr %pl, ptr %h_col_k, ptr %rgb_cs)
  store ptr %h_col_cs, ptr %rgb1_slot, align 8
  store %struct.Vec3f %h_col, ptr %f5, align 4
  store i32 2, ptr %f1, align 4
  %hp_col = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %alp)
  store %struct.Vec3f %hp_col, ptr %f4, align 4
  br label %finish

m_hair_conc:
  %h_p_eum = call ptr @pbrt_pl_find(ptr %pl, ptr @k_eumelanin)
  %h_p_phe = call ptr @pbrt_pl_find(ptr %pl, ptr @k_pheomelanin)
  %h_no_eum = icmp eq ptr %h_p_eum, null
  %h_has_phe = icmp ne ptr %h_p_phe, null
  %h_phe_only = and i1 %h_no_eum, %h_has_phe
  %h_eum_def = select i1 %h_phe_only, float 0.0, float f0x3FA66666 ; 1.3
  %eum = call float @pbrt_pl_get_float(ptr %pl, ptr @k_eumelanin, float %h_eum_def)
  %phe = call float @pbrt_pl_get_float(ptr %pl, ptr @k_pheomelanin, float 0.0)
  %hp = call %struct.Vec3f @pbrt_vec3_make(float %eum, float %phe, float %alp)
  store %struct.Vec3f %hp, ptr %f4, align 4
  store i32 0, ptr %f1, align 4
  br label %finish

chk_td:
  %is_td = call i32 @lml_str_eq(ptr %type_str, ptr @k_thindiel)
  %btd = icmp ne i32 %is_td, 0
  br i1 %btd, label %m_td, label %chk_mix

m_td:
  store i32 8, ptr %f0, align 4
  %etd = call float @pbrt_pl_get_float(ptr %pl, ptr @k_eta, float 1.5)
  store float %etd, ptr %f9, align 4
  call void @parser_pack_spectral_eta(ptr %pl, ptr @k_eta, ptr %mat)
  br label %finish

chk_mix:
  %is_mx = call i32 @lml_str_eq(ptr %type_str, ptr @k_mix)
  %bmx = icmp ne i32 %is_mx, 0
  br i1 %bmx, label %m_mix, label %chk_sss

m_mix:
  store i32 9, ptr %f0, align 4
  %m1_a = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_materials, ptr null)
  %m2_a = call ptr @pbrt_pl_get_str2(ptr %pl, ptr @k_materials)
  %m1_null = icmp eq ptr %m1_a, null
  br i1 %m1_null, label %mx_fb1, label %mx_chk2
mx_fb1:
  %m1_b = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_nmat1, ptr null)
  br label %mx_chk2
mx_chk2:
  %m1_s = phi ptr [ %m1_a, %m_mix ], [ %m1_b, %mx_fb1 ]
  %m2_null = icmp eq ptr %m2_a, null
  br i1 %m2_null, label %mx_fb2, label %mx_res
mx_fb2:
  %m2_b = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_nmat2, ptr null)
  br label %mx_res
mx_res:
  %m2_s = phi ptr [ %m2_a, %mx_chk2 ], [ %m2_b, %mx_fb2 ]
  %nm_arr_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 9
  %nm_cnt_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 10
  %nm_arr = load ptr, ptr %nm_arr_p, align 8
  %nm_cnt = load i32, ptr %nm_cnt_p, align 4
  ; The hash is based on the ordered names, independent of declaration order.
  %mx1_valid = icmp ne ptr %m1_s, null
  %mx2_valid = icmp ne ptr %m2_s, null
  %both_named = and i1 %mx1_valid, %mx2_valid
  br i1 %both_named, label %mix_names, label %mix_ids
mix_names:
  %len1 = call i32 @lml_str_len(ptr %m1_s)
  %len2 = call i32 @lml_str_len(ptr %m2_s)
  %len1_64 = zext i32 %len1 to i64
  %len2_64 = zext i32 %len2 to i64
  %key1 = call i64 @lml_murmur_hash64a(ptr %m1_s, i64 %len1_64, i64 0)
  %key2 = call i64 @lml_murmur_hash64a(ptr %m2_s, i64 %len2_64, i64 0)
  %key_slot1 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 13
  %key_slot2 = getelementptr i8, ptr %key_slot1, i64 8
  %named_slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 14
  store i64 %key1, ptr %key_slot1, align 4
  store i64 %key2, ptr %key_slot2, align 4
  store i32 1, ptr %named_slot, align 4
  br label %mix_ids
mix_ids:
  %mid1 = call i32 @name_table_find(ptr %nm_arr, i32 %nm_cnt, ptr %m1_s)
  %mid2 = call i32 @name_table_find(ptr %nm_arr, i32 %nm_cnt, ptr %m2_s)
  store i32 %mid1, ptr %f1, align 4
  store i32 %mid2, ptr %f2, align 4
  %tn_amt = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_amount)
  %tid_amt = call i32 @name_table_find(ptr %nt_arr, i32 %nt_cnt, ptr %tn_amt)
  store i32 %tid_amt, ptr %f3, align 4
  %amt_f = call float @pbrt_pl_get_float(ptr %pl, ptr @k_amount, float 0.5)
  store float %amt_f, ptr %f7, align 4
  br label %finish

chk_sss:
  %is_ss = call i32 @lml_str_eq(ptr %type_str, ptr @k_subsurface)
  %bss = icmp ne i32 %is_ss, 0
  br i1 %bss, label %m_sss, label %chk_meas

m_sss:
  store i32 10, ptr %f0, align 4
  %sss_sc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)
  %g_s0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_g, float 0.0)
  %sss_def_sa = call %struct.Vec3f @pbrt_vec3_make(float f0x3A902DE0, float f0x3B1D4952, float f0x3C656042) ; (0.0011, 0.0024, 0.014)
  %sss_def_ss = call %struct.Vec3f @pbrt_vec3_make(float f0x40233333, float f0x404D70A4, float f0x407147AE) ; (2.55, 3.21, 3.77)
  ; Case 1: named preset
  %sss_nm = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_name, ptr null)
  %sss_ok = call i32 @pbrt_measured_sss_preset(ptr %sss_nm, ptr %sss_sa, ptr %sss_ss)
  %has_pre = icmp ne i32 %sss_ok, 0
  br i1 %has_pre, label %sss_ld_pre, label %sss_chk_sig
sss_ld_pre:
  %sa_pre0 = load %struct.Vec3f, ptr %sss_sa, align 4
  %ss_pre0 = load %struct.Vec3f, ptr %sss_ss, align 4
  br label %sss_apply
sss_chk_sig:
  ; Case 2: sigma_a / sigma_s directly specified
  %p_sa = call ptr @pbrt_pl_find(ptr %pl, ptr @k_sigma_a)
  %p_ss = call ptr @pbrt_pl_find(ptr %pl, ptr @k_sigma_s)
  %has_sa = icmp ne ptr %p_sa, null
  %has_ss = icmp ne ptr %p_ss, null
  %has_sig = or i1 %has_sa, %has_ss
  br i1 %has_sig, label %sss_rd_sig, label %sss_chk_ref
sss_rd_sig:
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %p_sa, i32 0)
  %sa_pl0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_a, %struct.Vec3f %sss_def_sa)
  %sa_pl0_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_sigma_a, ptr %rgb_cs)
  store ptr %sa_pl0_cs, ptr %rgb0_slot, align 8
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %p_ss, i32 1)
  %ss_pl0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_s, %struct.Vec3f %sss_def_ss)
  %ss_pl0_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_sigma_s, ptr %rgb_cs)
  store ptr %ss_pl0_cs, ptr %rgb1_slot, align 8
  br label %sss_apply
sss_chk_ref:
  ; Case 3: reflectance (+ optional mfp) mode -> f3 = 1
  %has_rt = icmp sge i32 %tid_r, 0
  %p_rf = call ptr @pbrt_pl_find(ptr %pl, ptr @k_reflectance)
  %has_rf = icmp ne ptr %p_rf, null
  %use_ref = or i1 %has_rt, %has_rf
  br i1 %use_ref, label %sss_rd_ref, label %sss_use_def
sss_rd_ref:
  %rf_pl = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_reflectance, %struct.Vec3f %grey)
  %rf_pl_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_reflectance, ptr %rgb_cs)
  store ptr %rf_pl_cs, ptr %rgb0_slot, align 8
  %sss_one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %mfp_pl0_curve = call ptr @pbrt_pl_find(ptr %pl, ptr @k_mfp)
  call i1 @attach_material_curve(ptr %ctx, ptr %mat, ptr %mfp_pl0_curve, i32 1)
  %mfp_pl0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_mfp, %struct.Vec3f %sss_one)
  %mfp_pl0_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_mfp, ptr %rgb_cs)
  store ptr %mfp_pl0_cs, ptr %rgb1_slot, align 8
  br label %sss_apply
sss_use_def:
  ; Case 4: use the default coefficients from v4.
  br label %sss_apply
sss_apply:
  %sss_mode = phi i32 [ 0, %sss_ld_pre ], [ 0, %sss_rd_sig ], [ 1, %sss_rd_ref ], [ 0, %sss_use_def ]
  %f4_sss = phi %struct.Vec3f [ %sa_pre0, %sss_ld_pre ], [ %sa_pl0, %sss_rd_sig ], [ %rf_pl, %sss_rd_ref ], [ %sss_def_sa, %sss_use_def ]
  %f5_sss = phi %struct.Vec3f [ %ss_pre0, %sss_ld_pre ], [ %ss_pl0, %sss_rd_sig ], [ %mfp_pl0, %sss_rd_ref ], [ %sss_def_ss, %sss_use_def ]
  %g_s = phi float [ 0.0, %sss_ld_pre ], [ %g_s0, %sss_rd_sig ], [ %g_s0, %sss_rd_ref ], [ %g_s0, %sss_use_def ]
  ; Keep the RGB inputs intact until the spectra are evaluated at the sampled wavelengths.
  store float %sss_sc, ptr %f10, align 4
  store i32 %sss_mode, ptr %f3, align 4
  store %struct.Vec3f %f4_sss, ptr %f4, align 4
  store %struct.Vec3f %f5_sss, ptr %f5, align 4
  %rs0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_roughness, float 0.0)
  %rsu = call float @pbrt_pl_get_float(ptr %pl, ptr @k_uroughness, float %rs0)
  %rsv = call float @pbrt_pl_get_float(ptr %pl, ptr @k_vroughness, float %rs0)
  %eta_s = call float @pbrt_pl_get_float(ptr %pl, ptr @k_eta, float f0x3FAA3D71) ; 1.33
  store float %rsu, ptr %f7, align 4
  store float %rsv, ptr %f8, align 4
  store float %eta_s, ptr %f9, align 4
  store float %g_s, ptr %f11, align 4
  call void @parser_pack_spectral_eta(ptr %pl, ptr @k_eta, ptr %mat)
  br label %finish

chk_meas:
  %is_ms = call i32 @lml_str_eq(ptr %type_str, ptr @k_measured)
  %bms = icmp ne i32 %is_ms, 0
  br i1 %bms, label %m_meas, label %m_diff

m_meas:
  store i32 11, ptr %f0, align 4
  %ms_fn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %ms_has = icmp ne ptr %ms_fn, null
  br i1 %ms_has, label %ms_join, label %ms_null
ms_join:
  %ms_cd_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %ms_cd = load ptr, ptr %ms_cd_p, align 8
  %ms_full = call ptr @resolve_input(ptr %ms_cd, ptr %ms_fn)
  %ms_id0 = call i32 @pbrt_measured_bsdf_load(ptr %ms_full)
  call void @lml_free(ptr %ms_full)
  br label %ms_store
ms_null:
  %ms_id1 = call i32 @pbrt_measured_bsdf_load(ptr null)
  br label %ms_store
ms_store:
  %ms_id = phi i32 [ %ms_id0, %ms_join ], [ %ms_id1, %ms_null ]
  store i32 %ms_id, ptr %f1, align 4
  br label %finish

finish:
  %mid = call i32 @pbrt_scene_add_material(ptr %sc, ptr %mat)
  %failed = icmp slt i32 %mid, 0
  br i1 %failed, label %release_curves, label %finish_add
release_curves:
  call void @pbrt_material_free_spectra(ptr %mat)
  br label %finish_add
finish_add:
  ret i32 %mid
}

define internal i1 @camera_finite3(%struct.Vec3f %v) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %fx = fcmp olt float %ax, f0x7F800000
  %fy = fcmp olt float %ay, f0x7F800000
  %fz = fcmp olt float %az, f0x7F800000
  %xy = and i1 %fx, %fy
  %ok = and i1 %xy, %fz
  ret i1 %ok
}

define internal i1 @camera_matrix_finite(ptr captures(none) %m) nounwind memory(argmem: read) {
entry:
  br label %test
test:
  %i = phi i64 [ 0, %entry ], [ %next, %advance ]
  %p = getelementptr float, ptr %m, i64 %i
  %x = load float, ptr %p, align 4
  %ax = call float @llvm.fabs.f32(float %x)
  %finite = fcmp olt float %ax, f0x7F800000
  br i1 %finite, label %advance, label %fail
advance:
  %next = add nuw i64 %i, 1
  %done = icmp eq i64 %next, 16
  br i1 %done, label %success, label %test
success:
  ret i1 true
fail:
  ret i1 false
}

; Validate both stored directions. Re-invert only the original CTM and
; keep the actual inverse for the camera, including its rounding.
define internal i1 @camera_endpoint(ptr %ctm) nounwind {
entry:
  %scratch = alloca %struct.SquareMatrix4, align 32
  %world = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 1
  %forward = call i1 @camera_matrix_finite(ptr %ctm)
  %backward = call i1 @camera_matrix_finite(ptr %world)
  %stored = and i1 %forward, %backward
  br i1 %stored, label %invert, label %fail
invert:
  %ok = call i32 @pbrt_mat4_invert(ptr %ctm, ptr %scratch)
  %valid = icmp ne i32 %ok, 0
  br i1 %valid, label %check, label %fail
check:
  ; Non-affine transforms are valid if the camera origin stays finite.
  %finite = call i1 @camera_matrix_finite(ptr %scratch)
  %wp = getelementptr float, ptr %world, i64 15
  %w = load float, ptr %wp, align 4
  %nonzero = fcmp one float %w, 0.0
  %project = and i1 %finite, %nonzero
  br i1 %project, label %origin, label %fail
origin:
  %p = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %world, %struct.Vec3f zeroinitializer)
  %result = call i1 @camera_finite3(%struct.Vec3f %p)
  ret i1 %result
fail:
  ret i1 false
}

; Freeze the named camera, transform times, and render-space frame at Camera.
; The scene takes ownership only when the final camera is committed.
define internal void @snapshot_render_space(ptr %ctx, ptr %state, ptr %start) nounwind {
entry:
  %finish = alloca %struct.Transform, align 32
  %end = getelementptr %struct.PbrtGfxState, ptr %state, i64 0, i32 13
  %ctm = load %struct.Transform, ptr %end, align 16
  %matrix = extractvalue %struct.Transform %ctm, 0
  %inverse = extractvalue %struct.Transform %ctm, 1
  %a = insertvalue %struct.Transform poison, %struct.SquareMatrix4 %inverse, 0
  %b = insertvalue %struct.Transform %a, %struct.SquareMatrix4 %matrix, 1
  store %struct.Transform %b, ptr %finish, align 16
  call void @coordsys_set(ptr %ctx, ptr @k_camera_cs, ptr %start, ptr %finish)
  %t0p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 74
  %t1p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 75
  %mp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 70
  %frame = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 71
  %slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 82
  %t0 = load float, ptr %t0p, align 4
  %t1 = load float, ptr %t1p, align 4
  %mode = load i32, ptr %mp, align 4
  %v0 = call i1 @camera_endpoint(ptr %state)
  %v1 = call i1 @camera_endpoint(ptr %end)
  %both = and i1 %v0, %v1
  br i1 %both, label %build, label %record
build:
  %ok = call i1 @pbrt_camera_frame(ptr %start, ptr %finish, float %t0, float %t1, i32 %mode, ptr %frame, ptr %slot)
  br label %record
record:
  ; A later Camera replaces both the saved location and transform status.
  %valid = phi i1 [ false, %entry ], [ %ok, %build ]
  %status = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 85
  %failed = xor i1 %valid, true
  store i1 %failed, ptr %status, align 1
  br i1 %valid, label %store, label %fallback
store:
  %target = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 68
  %origin = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f zeroinitializer)
  store %struct.Vec3f %origin, ptr %target, align 4
  ret void
fallback:
  %old = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %old)
  store ptr null, ptr %slot, align 8
  call void @pbrt_xform_identity(ptr %frame)
  %reset = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 68
  store %struct.Vec3f zeroinitializer, ptr %reset, align 4
  ret void
}

define internal %struct.Vec3f @render_origin(ptr captures(none) %ctx) nounwind memory(argmem: read) {
entry:
  %slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 68
  %origin = load %struct.Vec3f, ptr %slot, align 4
  ret %struct.Vec3f %origin
}

define internal void @render_transform(ptr %ctx, ptr %world_from_local, ptr %out) nounwind {
entry:
  %rfw = alloca %struct.Transform, align 16
  %wfr_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 71
  %wfr_m = getelementptr %struct.Transform, ptr %wfr_p, i64 0, i32 0
  %wfr_i = getelementptr %struct.Transform, ptr %wfr_p, i64 0, i32 1
  %rfw_m = getelementptr %struct.Transform, ptr %rfw, i64 0, i32 0
  %rfw_i = getelementptr %struct.Transform, ptr %rfw, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %rfw_m, ptr %wfr_i, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %rfw_i, ptr %wfr_m, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  call void @pbrt_scene_compose(ptr %rfw, ptr %world_from_local, ptr %out)
  ret void
}

; Match pbrt-v4 BasicSceneBuilder::RenderFromObject: compute m = renderFromWorld * ctm
; and derive mInv by inverting m (falling back to product mInv if singular).
define internal void @render_object_transform(ptr %ctx, ptr %world_from_local, ptr %out) nounwind {
entry:
  %inv = alloca %struct.SquareMatrix4, align 16
  call void @render_transform(ptr %ctx, ptr %world_from_local, ptr %out)
  %mp = getelementptr %struct.Transform, ptr %out, i64 0, i32 0
  %ok = call i32 @pbrt_mat4_invert(ptr %mp, ptr %inv)
  %ok_b = icmp ne i32 %ok, 0
  br i1 %ok_b, label %store_inv, label %done
store_inv:
  %mip = getelementptr %struct.Transform, ptr %out, i64 0, i32 1
  %iv = load %struct.SquareMatrix4, ptr %inv, align 16
  store %struct.SquareMatrix4 %iv, ptr %mip, align 16
  br label %done
done:
  ret void
}

; Geometry in a prototype is already in render space. Conjugate the
; instance CTM: renderFromWorld * worldFromInstance * worldFromRender.
define internal void @instance_transform(ptr %ctx, ptr %world_from_instance, ptr %out) nounwind {
entry:
  %base = alloca %struct.Transform, align 16
  call void @render_object_transform(ptr %ctx, ptr %world_from_instance, ptr %base)
  %wfr_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 71
  call void @pbrt_scene_compose(ptr %base, ptr %wfr_p, ptr %out)
  ret void
}

; ============================================================================
; WorldBegin: Commit Film & Camera to PbrtScene
; ============================================================================

; Camera parameters may be replaced or come from an included file. Save
; resolved paths while its directory and parameter storage are still live.
define internal void @clear_lens_paths(ptr %ctx) nounwind {
entry:
  %lp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 78
  %mp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 79
  %lens = load ptr, ptr %lp, align 8
  %mask = load ptr, ptr %mp, align 8
  call void @lml_free(ptr %lens)
  call void @lml_free(ptr %mask)
  store ptr null, ptr %lp, align 8
  store ptr null, ptr %mp, align 8
  ret void
}

define internal void @read_lens_parameters(ptr %ctx, ptr %pl) nounwind {
entry:
  %cdp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %lp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 78
  %mp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 79
  %ap = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 80
  %fp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 81
  %dir = load ptr, ptr %cdp, align 8
  %diameter = call float @pbrt_pl_get_float(ptr %pl, ptr @k_apdiam, float 1.0)
  %focus = call float @pbrt_pl_get_float(ptr %pl, ptr @k_focusdist, float 10.0)
  store float %diameter, ptr %ap, align 4
  store float %focus, ptr %fp, align 4
  %lens = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_lensfile, ptr null)
  %have_lens = icmp ne ptr %lens, null
  br i1 %have_lens, label %check_lens, label %aperture
check_lens:
  %first = load i8, ptr %lens, align 1
  %text = icmp ne i8 %first, 0
  br i1 %text, label %join, label %aperture
join:
  %file = call ptr @resolve_input(ptr %dir, ptr %lens)
  store ptr %file, ptr %lp, align 8
  br label %aperture
aperture:
  %mask = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_aperture, ptr null)
  %have_mask = icmp ne ptr %mask, null
  br i1 %have_mask, label %check_mask, label %done
check_mask:
  %ch = load i8, ptr %mask, align 1
  %named = icmp ne i8 %ch, 0
  br i1 %named, label %kind, label %done
kind:
  %k = call i32 @pbrt_aperture_kind(ptr %mask)
  %builtin = icmp ne i32 %k, 0
  br i1 %builtin, label %shape, label %image
shape:
  %copy = call ptr @pbrt_strdup(ptr %mask)
  store ptr %copy, ptr %mp, align 8
  br label %done
image:
  %path = call ptr @resolve_input(ptr %dir, ptr %mask)
  store ptr %path, ptr %mp, align 8
  br label %done
done:
  ret void
}

define internal i32 @resolve_camera_kind(ptr %ctx, i32 %kind) nounwind {
entry:
  %real = icmp eq i32 %kind, 3
  br i1 %real, label %load, label %simple
simple:
  ret i32 %kind
load:
  %dp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 69
  %lp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 78
  %mp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 79
  %ap = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 80
  %fp = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 81
  %diagonal = load float, ptr %dp, align 4
  %lens = load ptr, ptr %lp, align 8
  %mask = load ptr, ptr %mp, align 8
  %diameter = load float, ptr %ap, align 4
  %focus = load float, ptr %fp, align 4
  %specified = icmp ne ptr %lens, null
  br i1 %specified, label %read_lens, label %missing
missing:
  ret i32 -1
read_lens:
  %id = call i32 @pbrt_realistic_lens_load_mask(ptr %lens, float %diameter, float %focus, float %diagonal, ptr %mask)
  %valid = icmp sge i32 %id, 0
  %value = add i32 %id, 3
  %resolved = select i1 %valid, i32 %value, i32 -2
  ret i32 %resolved
}

@err_cam_shutter = private unnamed_addr constant [46 x i8] c"Camera shutterclose must exceed shutteropen.\0A\00", align 1
@err_cam_motion = private unnamed_addr constant [54 x i8] c"Camera transform is invalid or cannot be decomposed.\0A\00", align 1
@err_cam_lens = private unnamed_addr constant [39 x i8] c"Realistic camera requires a lensfile.\0A\00", align 1
@err_cam_invalid = private unnamed_addr constant [43 x i8] c"Could not read realistic camera lensfile.\0A\00", align 1

define internal i32 @commit_camera_film(ptr %ctx) nounwind {
entry:
  %render_from_camera = alloca %struct.Transform, align 16
  %cs0p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 21
  %cs1p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 22
  %cs0 = load float, ptr %cs0p, align 4
  %cs1 = load float, ptr %cs1p, align 4
  %exp_t = fsub float %cs1, %cs0
  %opens = fcmp ogt float %exp_t, 0.0
  %where = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 86
  br i1 %opens, label %check_motion, label %bad_shutter
bad_shutter:
  %closed = call i32 @directive_error(ptr %where, ptr @err_cam_shutter)
  ret i32 %closed
check_motion:
  %status = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 85
  %failed = load i1, ptr %status, align 1
  br i1 %failed, label %bad_motion, label %film
bad_motion:
  %singular = call i32 @directive_error(ptr %where, ptr @err_cam_motion)
  ret i32 %singular
film:
  %sc = load ptr, ptr %ctx, align 8
  %f_w = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 29
  %f_h = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 30
  %f_hc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 31
  %f_cx0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 32
  %f_cx1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 33
  %f_cy0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 34
  %f_cy1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 35
  %f_hpb = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 36
  %f_px0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 37
  %f_px1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 38
  %f_py0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 39
  %f_py1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 40
  %f_mc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 41
  %f_flt = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 42

  %w_raw = load i32, ptr %f_w, align 4
  %h_raw = load i32, ptr %f_h, align 4
  %qr_f = load i32, ptr @g_quick_render, align 4
  %is_qr_f = icmp ne i32 %qr_f, 0
  %wq0 = sdiv i32 %w_raw, 4
  %wq_lt1 = icmp slt i32 %wq0, 1
  %wq = select i1 %wq_lt1, i32 1, i32 %wq0
  %hq0 = sdiv i32 %h_raw, 4
  %hq_lt1 = icmp slt i32 %hq0, 1
  %hq = select i1 %hq_lt1, i32 1, i32 %hq0
  %w = select i1 %is_qr_f, i32 %wq, i32 %w_raw
  %h = select i1 %is_qr_f, i32 %hq, i32 %h_raw
  %w_ok = icmp sgt i32 %w, 0
  %h_ok = icmp sgt i32 %h, 0
  %wh_ok = and i1 %w_ok, %h_ok
  br i1 %wh_ok, label %chk_px_cap, label %ret_fail

chk_px_cap:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %npix_ov = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %w64, i64 %h64)
  %npix = extractvalue { i64, i1 } %npix_ov, 0
  %ov_px = extractvalue { i64, i1 } %npix_ov, 1
  %too_big = icmp sgt i64 %npix, 268435456 ; 256M pixels safety cap
  %bad_px = or i1 %ov_px, %too_big
  br i1 %bad_px, label %ret_fail, label %load_opts

load_opts:
  %hc = load i32, ptr %f_hc, align 4
  %hpb = load i32, ptr %f_hpb, align 4
  %mc = load float, ptr %f_mc, align 4

  %use_pb = icmp ne i32 %hpb, 0
  br i1 %use_pb, label %pb_bounds, label %chk_crop

pb_bounds:
  %px0 = load i32, ptr %f_px0, align 4
  %px1 = load i32, ptr %f_px1, align 4
  %py0 = load i32, ptr %f_py0, align 4
  %py1 = load i32, ptr %f_py1, align 4
  br label %init_film

chk_crop:
  %use_c = icmp ne i32 %hc, 0
  br i1 %use_c, label %crop_bounds, label %full_bounds

crop_bounds:
  %cx0_r = load float, ptr %f_cx0, align 4
  %cx1_r = load float, ptr %f_cx1, align 4
  %cy0_r = load float, ptr %f_cy0, align 4
  %cy1_r = load float, ptr %f_cy1, align 4
  %acx0 = call float @llvm.fabs.f32(float %cx0_r)
  %acx1 = call float @llvm.fabs.f32(float %cx1_r)
  %acy0 = call float @llvm.fabs.f32(float %cy0_r)
  %acy1 = call float @llvm.fabs.f32(float %cy1_r)
  %fc0 = fcmp olt float %acx0, f0x7F800000
  %fc1 = fcmp olt float %acx1, f0x7F800000
  %fc2 = fcmp olt float %acy0, f0x7F800000
  %fc3 = fcmp olt float %acy1, f0x7F800000
  %fc01 = and i1 %fc0, %fc1
  %fc23 = and i1 %fc2, %fc3
  %fc_ok = and i1 %fc01, %fc23
  br i1 %fc_ok, label %crop_calc, label %ret_fail

crop_calc:
  %cx0 = call float @pbrt_clampf(float %cx0_r, float 0.0, float 1.0)
  %cx1 = call float @pbrt_clampf(float %cx1_r, float 0.0, float 1.0)
  %cy0 = call float @pbrt_clampf(float %cy0_r, float 0.0, float 1.0)
  %cy1 = call float @pbrt_clampf(float %cy1_r, float 0.0, float 1.0)
  %wf = sitofp i32 %w to float
  %hf = sitofp i32 %h to float
  %fx0 = fmul float %cx0, %wf
  %fx1 = fmul float %cx1, %wf
  %fy0 = fmul float %cy0, %hf
  %fy1 = fmul float %cy1, %hf
  %fx0c = call float @lml_ceilf(float %fx0)
  %fx1c = call float @lml_ceilf(float %fx1)
  %fy0c = call float @lml_ceilf(float %fy0)
  %fy1c = call float @lml_ceilf(float %fy1)
  %ix0 = fptosi float %fx0c to i32
  %ix1 = fptosi float %fx1c to i32
  %iy0 = fptosi float %fy0c to i32
  %iy1 = fptosi float %fy1c to i32
  br label %init_film

full_bounds:
  br label %init_film

init_film:
  %x0_r = phi i32 [ %px0, %pb_bounds ], [ %ix0, %crop_calc ], [ 0, %full_bounds ]
  %y0_r = phi i32 [ %py0, %pb_bounds ], [ %iy0, %crop_calc ], [ 0, %full_bounds ]
  %x1_r = phi i32 [ %px1, %pb_bounds ], [ %ix1, %crop_calc ], [ %w, %full_bounds ]
  %y1_r = phi i32 [ %py1, %pb_bounds ], [ %iy1, %crop_calc ], [ %h, %full_bounds ]

  ; Clamp bounds to [0, w] x [0, h] and reject empty bounds
  %x0_lo = icmp slt i32 %x0_r, 0
  %x0_a = select i1 %x0_lo, i32 0, i32 %x0_r
  %x0_hi = icmp sgt i32 %x0_a, %w
  %x0 = select i1 %x0_hi, i32 %w, i32 %x0_a

  %x1_lo = icmp slt i32 %x1_r, 0
  %x1_a = select i1 %x1_lo, i32 0, i32 %x1_r
  %x1_hi = icmp sgt i32 %x1_a, %w
  %x1 = select i1 %x1_hi, i32 %w, i32 %x1_a

  %y0_lo = icmp slt i32 %y0_r, 0
  %y0_a = select i1 %y0_lo, i32 0, i32 %y0_r
  %y0_hi = icmp sgt i32 %y0_a, %h
  %y0 = select i1 %y0_hi, i32 %h, i32 %y0_a

  %y1_lo = icmp slt i32 %y1_r, 0
  %y1_a = select i1 %y1_lo, i32 0, i32 %y1_r
  %y1_hi = icmp sgt i32 %y1_a, %h
  %y1 = select i1 %y1_hi, i32 %h, i32 %y1_a

  %emp_x = icmp sge i32 %x0, %x1
  %emp_y = icmp sge i32 %y0, %y1
  %emp = or i1 %emp_x, %emp_y
  br i1 %emp, label %empty_bounds, label %do_film_init

empty_bounds:
  call void @pbrt_err(ptr @err_empty_bounds)
  br label %ret_fail

do_film_init:
  %sc_film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_film_free(ptr %sc_film)
  %fok = call i32 @pbrt_film_init(ptr %sc_film, i32 %w, i32 %h, i32 %x0, i32 %y0, i32 %x1, i32 %y1, float %mc, ptr %f_flt)
  %f_bad = icmp eq i32 %fok, 0
  br i1 %f_bad, label %ret_fail, label %film_ok

film_ok:
  %fkp_ctx = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 43
  %fk_v = load i32, ptr %fkp_ctx, align 4
  %sc_fk = getelementptr %struct.PbrtFilm, ptr %sc_film, i64 0, i32 8
  store i32 %fk_v, ptr %sc_fk, align 4
  %fo_src = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 66
  %fo = load %struct.FilmOptions, ptr %fo_src, align 8
  %fo_dst = getelementptr %struct.PbrtFilm, ptr %sc_film, i64 0, i32 12
  store %struct.FilmOptions %fo, ptr %fo_dst, align 8

  ; Initialize Camera with final resolution
  %sc_cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %ckp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 16
  %cwfc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 17
  %cfovp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 18
  %clrp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 19
  %cfdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 20
  %cmp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 23
  %chswp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 24
  %csw0p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 25
  %csw1p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 26
  %csw2p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 27
  %csw3p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 28

  %requested = load i32, ptr %ckp, align 4
  %ck = call i32 @resolve_camera_kind(ptr %ctx, i32 %requested)
  %valid_kind = icmp sge i32 %ck, 0
  br i1 %valid_kind, label %camera, label %bad_lens
bad_lens:
  %absent = icmp eq i32 %ck, -1
  %why = select i1 %absent, ptr @err_cam_lens, ptr @err_cam_invalid
  %no_lens = call i32 @directive_error(ptr %where, ptr %why)
  ret i32 %no_lens
camera:
  %cfov = load float, ptr %cfovp, align 4
  %clr = load float, ptr %clrp, align 4
  %cfd = load float, ptr %cfdp, align 4
  %cm = load i32, ptr %cmp, align 4
  %chsw = load i32, ptr %chswp, align 4
  %csw0 = load float, ptr %csw0p, align 4
  %csw1 = load float, ptr %csw1p, align 4
  %csw2 = load float, ptr %csw2p, align 4
  %csw3 = load float, ptr %csw3p, align 4
  %f_iso_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 47
  %f_iso_v = load float, ptr %f_iso_p, align 4
  %ir0 = fmul float %exp_t, %f_iso_v
  %ir = fdiv float %ir0, 100.0
  call void @pbrt_film_set_imaging_ratio(ptr %sc_film, float %ir)
  %f_wb_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 56
  %f_wb_v = load float, ptr %f_wb_p, align 4
  call void @pbrt_film_set_whitebalance(ptr %sc_film, float %f_wb_v)
  %f_sid_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 62
  %f_sid_v = load i32, ptr %f_sid_p, align 4
  call void @pbrt_film_set_sensor_id(ptr %sc_film, i32 %f_sid_v)
  %cam_motion_slot = getelementptr %struct.PbrtCamera, ptr %sc_cam, i64 0, i32 0, i32 2
  %old_motion = load ptr, ptr %cam_motion_slot, align 8
  call void @lml_free(ptr %old_motion)
  call void @render_transform(ptr %ctx, ptr %cwfc, ptr %render_from_camera)
  call void @pbrt_camera_init(ptr %sc_cam, i32 %ck, ptr %render_from_camera, float %cfov, i32 %w, i32 %h, float %clr, float %cfd, float %cs0, float %cs1, i32 %cm, i32 %chsw, float %csw0, float %csw1, float %csw2, float %csw3)
  %motion_slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 82
  %motion = load ptr, ptr %motion_slot, align 8
  store ptr %motion, ptr %cam_motion_slot, align 8
  store ptr null, ptr %motion_slot, align 8
  %world_origin = call %struct.Vec3f @render_origin(ptr %ctx)
  %cam_origin = getelementptr %struct.PbrtCamera, ptr %sc_cam, i64 0, i32 15
  store %struct.Vec3f %world_origin, ptr %cam_origin, align 4
  ; Apply deferred MLT mutationsperpixel (matching pbrt-v4: independent of Sampler pixelsamples)
  %sc_ik_c = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %ik_c = load i32, ptr %sc_ik_c, align 4
  %is_mlt_c = icmp eq i32 %ik_c, 8
  %f_mpp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 44
  %mpp_v = load i32, ptr %f_mpp, align 4
  %has_mpp_c = icmp sgt i32 %mpp_v, 0
  %mlt_wf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  %mlt_wf = load i32, ptr %mlt_wf_p, align 4
  %cpu = icmp eq i32 %mlt_wf, 0
  %cpu_mlt = and i1 %is_mlt_c, %cpu
  %apply_mpp = and i1 %cpu_mlt, %has_mpp_c
  br i1 %apply_mpp, label %set_mlt_spp, label %cam_fin
set_mlt_spp:
  %sc_spp_c = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  store i32 %mpp_v, ptr %sc_spp_c, align 4
  br label %cam_fin
cam_fin:
  ret i32 1
ret_fail:
  ret i32 0
}

; ============================================================================
; Attach AreaLight to newly added mesh if current GfxState has AreaLightSource
; ============================================================================

define internal void @maybe_attach_area_light(ptr %ctx, i32 %id) nounwind {
entry:
  call void @attach_emitter(ptr %ctx, i32 %id, i1 false)
  ret void
}

; Exact v4 DiffuseAreaLight::Create average image luminance (y, x, c=0..2 scan order).
define internal float @area_image_avg_luminance(ptr readonly captures(none) %img) nounwind memory(read) {
entry:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %w_bad = icmp sle i32 %w, 0
  %h_bad = icmp sle i32 %h, 0
  %wh_bad = or i1 %w_bad, %h_bad
  br i1 %wh_bad, label %ret0, label %init
ret0:
  ret float 0.0
init:
  %csid_p = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 5
  %csid = load i32, ptr %csid_p, align 4
  %cs = call ptr @pbrt_colorspace_for_image(i32 %csid)
  %ly0p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 4, i32 0, i64 3
  %ly1p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 4, i32 0, i64 4
  %ly2p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 4, i32 0, i64 5
  %ly0 = load float, ptr %ly0p, align 4
  %ly1 = load float, ptr %ly1p, align 4
  %ly2 = load float, ptr %ly2p, align 4
  br label %y_loop
y_loop:
  %y = phi i32 [ 0, %init ], [ %y1, %y_next ]
  %sum_y = phi float [ 0.0, %init ], [ %sum_x, %y_next ]
  %y_done = icmp sge i32 %y, %h
  br i1 %y_done, label %done, label %x_loop
x_loop:
  %x = phi i32 [ 0, %y_loop ], [ %x1, %x_loop ]
  %sum_x0 = phi float [ %sum_y, %y_loop ], [ %sum_x, %x_loop ]
  %c0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 1)
  %p0 = fmul float %c0, %ly0
  %s0 = fadd float %sum_x0, %p0
  %c1 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 1)
  %p1 = fmul float %c1, %ly1
  %s1 = fadd float %s0, %p1
  %c2 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 1)
  %p2 = fmul float %c2, %ly2
  %sum_x = fadd float %s1, %p2
  %x1 = add i32 %x, 1
  %x_more = icmp slt i32 %x1, %w
  br i1 %x_more, label %x_loop, label %y_next
y_next:
  %y1 = add i32 %y, 1
  br label %y_loop
done:
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %npix_f = uitofp i64 %npix to float
  %avg = fdiv float %sum_y, %npix_f
  ret float %avg
}

; v4 BasicScene::CreateLights emits one light per final shape, followed by
; the non-area lights. Displacement can split an emissive triangle after
; parsing, so expand only once, after subdivision. Keep mesh storage shared.
define internal i32 @expand_area_lights(ptr %sc) nounwind {
entry:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 20
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %old = load ptr, ptr %lp, align 8
  %count = load i32, ptr %np, align 4
  %meshes = load ptr, ptr %mp, align 8
  %shapes = load ptr, ptr %sp, align 8
  br label %scan
scan:
  %i = phi i32 [ 0, %entry ], [ %inc, %step ]
  %areas = phi i64 [ 0, %entry ], [ %sum, %step ]
  %others = phi i32 [ 0, %entry ], [ %next_other, %step ]
  %more = icmp slt i32 %i, %count
  br i1 %more, label %read, label %sized
read:
  %src = getelementptr %struct.PbrtLight, ptr %old, i32 %i
  %kind = load i32, ptr %src, align 4
  %is_area = icmp eq i32 %kind, 3
  br i1 %is_area, label %area, label %step
area:
  %idxp = getelementptr %struct.PbrtLight, ptr %src, i64 0, i32 8
  %idx = load i32, ptr %idxp, align 4
  %mesh = icmp sge i32 %idx, 0
  br i1 %mesh, label %faces, label %step
faces:
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %idx, i32 1
  %nt = load i32, ptr %ntp, align 4
  %nt64 = zext i32 %nt to i64
  br label %step
step:
  %n = phi i64 [ 0, %read ], [ 1, %area ], [ %nt64, %faces ]
  %sum = add i64 %areas, %n
  %not_area = icmp ne i32 %kind, 3
  %other_inc = zext i1 %not_area to i32
  %next_other = add i32 %others, %other_inc
  %inc = add i32 %i, 1
  br label %scan
sized:
  %unchanged = icmp eq i32 %others, %count
  br i1 %unchanged, label %done, label %check_size
check_size:
  %others64 = zext i32 %others to i64
  %total = add i64 %areas, %others64
  %fits = icmp ule i64 %total, 2147483647
  br i1 %fits, label %alloc, label %fail
alloc:
  %end = getelementptr %struct.PbrtLight, ptr null, i64 %total
  %bytes = ptrtoint ptr %end to i64
  %lights = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes)
  %oom = icmp eq ptr %lights, null
  %nonempty = icmp ne i64 %total, 0
  %bad = and i1 %oom, %nonempty
  br i1 %bad, label %fail, label %start
start:
  %stride = getelementptr %struct.PbrtLight, ptr null, i64 1
  %size = ptrtoint ptr %stride to i64
  %first_other = trunc i64 %areas to i32
  br label %copy
copy:
  %j = phi i32 [ 0, %start ], [ %j1, %next ]
  %base = phi i32 [ 0, %start ], [ %base1, %next ]
  %tail = phi i32 [ %first_other, %start ], [ %tail1, %next ]
  %left = icmp slt i32 %j, %count
  br i1 %left, label %item, label %install
item:
  %source = getelementptr %struct.PbrtLight, ptr %old, i32 %j
  %k = load i32, ptr %source, align 4
  %diffuse = icmp eq i32 %k, 3
  br i1 %diffuse, label %emitter, label %regular
regular:
  %dst = getelementptr %struct.PbrtLight, ptr %lights, i32 %tail
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %source, i64 %size, i1 false)
  %tail_inc = add i32 %tail, 1
  br label %next
emitter:
  %owner = getelementptr %struct.PbrtLight, ptr %source, i64 0, i32 8
  %id = load i32, ptr %owner, align 4
  %triangles = icmp sge i32 %id, 0
  br i1 %triangles, label %tri, label %shape
tri:
  %num_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %id, i32 1
  %num = load i32, ptr %num_p, align 4
  %lid_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %id, i32 7
  %empty = icmp eq i32 %num, 0
  %first = select i1 %empty, i32 -1, i32 %base
  store i32 %first, ptr %lid_p, align 4
  br label %begin
shape:
  %sid = xor i32 %id, -1
  %shape_p = getelementptr %struct.PbrtShape, ptr %shapes, i32 %sid, i32 10
  store i32 %base, ptr %shape_p, align 4
  br label %begin
begin:
  %len = phi i32 [ %num, %tri ], [ 1, %shape ]
  %limit = add i32 %base, %len
  %src_pwr_p = getelementptr %struct.PbrtLight, ptr %source, i64 0, i32 15
  %src_pwr = load float, ptr %src_pwr_p, align 4
  %src_img_p = getelementptr %struct.PbrtLight, ptr %source, i64 0, i32 11
  %src_img = load ptr, ptr %src_img_p, align 8
  %has_len = icmp sgt i32 %len, 0
  %src_hp = fcmp ogt float %src_pwr, 0.0
  %src_hi = icmp ne ptr %src_img, null
  %need_ke0 = and i1 %has_len, %src_hp
  %need_ke = and i1 %need_ke0, %src_hi
  br i1 %need_ke, label %calc_ke_img, label %loop_start
calc_ke_img:
  %ke_img_c = call float @area_image_avg_luminance(ptr %src_img)
  br label %loop_start
loop_start:
  %ke_img = phi float [ 1.0, %begin ], [ %ke_img_c, %calc_ke_img ]
  br label %loop
loop:
  %at = phi i32 [ %base, %loop_start ], [ %at1, %clr_pwr ]
  %has = icmp slt i32 %at, %limit
  br i1 %has, label %write, label %next
write:
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %at
  call void @llvm.memcpy.p0.p0.i64(ptr %light, ptr %source, i64 %size, i1 false)
  %face = sub i32 %at, %base
  %face_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  store i32 %face, ptr %face_p, align 4
  %pwr_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 15
  %pwr_v = load float, ptr %pwr_p, align 4
  %has_pwr = fcmp ogt float %pwr_v, 0.0
  br i1 %has_pwr, label %apply_pwr, label %clr_pwr
apply_pwr:
  br i1 %triangles, label %pwr_tri, label %pwr_shape
pwr_tri:
  %mp_pw = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %id
  %area_t = call float @pbrt_tri_area(ptr %mp_pw, i32 %face)
  br label %pwr_calc
pwr_shape:
  %sid_pw = xor i32 %id, -1
  %sh_pw = getelementptr %struct.PbrtShape, ptr %shapes, i32 %sid_pw
  %area_s = call float @pbrt_shape_area(ptr %sh_pw)
  br label %pwr_calc
pwr_calc:
  %area_pw = phi float [ %area_t, %pwr_tri ], [ %area_s, %pwr_shape ]
  %l9_pw = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %fl_pw = load i32, ptr %l9_pw, align 4
  %ts_b = and i32 %fl_pw, 1
  %is_ts = icmp ne i32 %ts_b, 0
  %ts_m = select i1 %is_ts, float 2.0, float 1.0
  %area_sides = fmul float %ts_m, %area_pw
  %flux_pw = fmul float %area_sides, f0x40490FDB ; Pi
  %ke = fmul float %ke_img, %flux_pw
  %ke_ok = fcmp ogt float %ke, 0.0
  br i1 %ke_ok, label %pwr_scale, label %clr_pwr
pwr_scale:
  %l3_pw = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %sc_old = load float, ptr %l3_pw, align 4
  %ratio_pw = fdiv float %pwr_v, %ke
  %sc_new = fmul float %sc_old, %ratio_pw
  store float %sc_new, ptr %l3_pw, align 4
  br label %clr_pwr
clr_pwr:
  store float 0.0, ptr %pwr_p, align 4
  %at1 = add i32 %at, 1
  br label %loop
next:
  %base1 = phi i32 [ %limit, %loop ], [ %base, %regular ]
  %tail1 = phi i32 [ %tail, %loop ], [ %tail_inc, %regular ]
  %j1 = add i32 %j, 1
  br label %copy
install:
  ; Non-area records transfer ownership; no auxiliary buffers are duplicated.
  %total32 = trunc i64 %total to i32
  store ptr %lights, ptr %lp, align 8
  store i32 %total32, ptr %np, align 4
  store i32 %total32, ptr %cp, align 4
  call void @lml_free(ptr %old)
  br label %done
fail:
  ret i32 0
done:
  ret i32 1
}

define internal i1 @cur_state_is_interface_mat(ptr %ctx) nounwind memory(read) {
entry:
  %sc = load ptr, ptr %ctx, align 8
  %st = call ptr @cur_state(ptr %ctx)
  %matp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 1
  %mat_id = load i32, ptr %matp, align 4
  %neg = icmp slt i32 %mat_id, 0
  br i1 %neg, label %ret_true, label %chk_bounds
ret_true:
  ret i1 true
chk_bounds:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %nmats = load i32, ptr %nmats_p, align 4
  %bad_ptr = icmp eq ptr %mats, null
  %oob = icmp sge i32 %mat_id, %nmats
  %bad = or i1 %bad_ptr, %oob
  br i1 %bad, label %ret_false, label %load_kind
load_kind:
  %mid64 = sext i32 %mat_id to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %mid64, i32 0
  %mk = load i32, ptr %mp, align 4
  %is_if = icmp eq i32 %mk, 6
  ret i1 %is_if
ret_false:
  ret i1 false
}

; v4 folds an identity FloatScaledTexture to its other operand. Track
; constant zero (bit 2) or one (bit 3) in Scale options for emitters.
; Preserve the original texture graph for hit masks and material baking.
define internal i32 @alpha_constant_class(ptr %sc, i32 %tid, float %literal) nounwind memory(read) {
entry:
  %inline = icmp slt i32 %tid, 0
  br i1 %inline, label %classify, label %lookup
lookup:
  %table_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %table = load ptr, ptr %table_p, align 8
  %count = load i32, ptr %count_p, align 4
  %present = icmp ne ptr %table, null
  %in_range = icmp slt i32 %tid, %count
  %valid = and i1 %present, %in_range
  br i1 %valid, label %lookup_kind, label %other
lookup_kind:
  %tex = getelementptr %struct.PbrtTexture, ptr %table, i32 %tid
  %kind = load i32, ptr %tex, align 4
  switch i32 %kind, label %other [
    i32 0, label %constant
    i32 4, label %scale
  ]
constant:
  %rgb = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 2
  %x = load float, ptr %rgb, align 4
  br label %classify
classify:
  %value = phi float [ %literal, %entry ], [ %x, %constant ]
  %zero = fcmp oeq float %value, 0.0
  %one = fcmp oeq float %value, 1.0
  %nonzero = select i1 %one, i32 8, i32 0
  %class = select i1 %zero, i32 4, i32 %nonzero
  ret i32 %class
scale:
  %data_p = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 8
  %data = load ptr, ptr %data_p, align 8
  %have = icmp ne ptr %data, null
  br i1 %have, label %options, label %other
options:
  %flags_p = getelementptr %struct.PbrtProcTexData, ptr %data, i64 0, i32 3
  %flags = load i32, ptr %flags_p, align 4
  %alias = and i32 %flags, 12
  ret i32 %alias
other:
  ret i32 0
}

; Keep indices while the scene arrays can move. Shapes use ~id and meshes use id.
define internal void @attach_emitter(ptr %ctx, i32 %id, i1 %is_shape) nounwind {
entry:
  %ctm = alloca %struct.Transform, align 16
  %lt = alloca %struct.PbrtLight, align 16
  %cp_al_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %cp_al = load ptr, ptr %cp_al_p, align 8
  %in_pr_al = icmp ne ptr %cp_al, null
  %sid = xor i32 %id, -1
  %mesh_id = select i1 %is_shape, i32 %sid, i32 %id
  %bad_mid0 = icmp slt i32 %id, 0
  %bad_mid = or i1 %bad_mid0, %in_pr_al
  br i1 %bad_mid, label %done, label %chk_al
chk_al:
  %st = call ptr @cur_state(ptr %ctx)
  %hp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 2
  %has = load i32, ptr %hp, align 4
  %do_al = icmp ne i32 %has, 0
  br i1 %do_al, label %chk_mat, label %done
chk_mat:
  %is_if_al = call i1 @cur_state_is_interface_mat(ptr %ctx)
  br i1 %is_if_al, label %done, label %make_al
make_al:
  %sc = load ptr, ptr %ctx, align 8
  %lszp = getelementptr %struct.PbrtLight, ptr null, i64 1
  %lsz = ptrtoint ptr %lszp to i64
  call void @llvm.memset.p0.i64(ptr %lt, i8 0, i64 %lsz, i1 false)
  %rgb_state = call ptr @cur_state(ptr %ctx)
  %rgb_csp = getelementptr %struct.PbrtGfxState, ptr %rgb_state, i64 0, i32 10
  %rgb_cs = load ptr, ptr %rgb_csp, align 8
  %input_space = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 18
  store ptr %rgb_cs, ptr %input_space, align 4
  %l0 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 0
  %l1 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 1
  %l2 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 2
  %l3 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %l8 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 8
  %l9 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 9
  %l10 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 10

  %current = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 0
  call void @render_object_transform(ptr %ctx, ptr %current, ptr %ctm)
  %aLp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 3
  %aSp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 4
  %aTp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 5
  %oMp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 8

  %aL = load %struct.Vec3f, ptr %aLp, align 4
  %aS = load float, ptr %aSp, align 4
  %aT = load i32, ptr %aTp, align 4
  %oM = load i32, ptr %oMp, align 4
  %source_tag = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 11
  %tag = load i32, ptr %source_tag, align 4
  %input_tag = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 17
  store i32 %tag, ptr %input_tag, align 4

  ; Detect constant zero-alpha invisible area light (matching v4 lights.cpp:691-707 -> is_delta=1 in l9 bit 1)
  %idx = zext i32 %id to i64
  br i1 %is_shape, label %al_shape, label %al_mesh
al_shape:
  %shp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %shapes = load ptr, ptr %shp, align 8
  %sh_flags = getelementptr %struct.PbrtShape, ptr %shapes, i64 %idx, i32 11
  %sh_lid = getelementptr %struct.PbrtShape, ptr %shapes, i64 %idx, i32 10
  br label %al_chk_inv
al_mesh:
  %al_mp_arr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %al_meshes = load ptr, ptr %al_mp_arr, align 8
  %m_flags = getelementptr %struct.PbrtTriMesh, ptr %al_meshes, i64 %idx, i32 8
  %m_lid = getelementptr %struct.PbrtTriMesh, ptr %al_meshes, i64 %idx, i32 7
  br label %al_chk_inv
al_chk_inv:
  %al_mf8p = phi ptr [ %sh_flags, %al_shape ], [ %m_flags, %al_mesh ]
  %alp = phi ptr [ %sh_lid, %al_shape ], [ %m_lid, %al_mesh ]
  %al_mf8 = load i32, ptr %al_mf8p, align 4
  %al_ab = lshr i32 %al_mf8, 1
  %al_atid = sub i32 %al_ab, 1
  %al_class = call i32 @alpha_constant_class(ptr %sc, i32 %al_atid, float 1.0)
  %al_is_z = icmp eq i32 %al_class, 4
  %al_inv = select i1 %al_is_z, i32 2, i32 0
  %aT_b0 = and i32 %aT, 1
  %aT_pk = or i32 %aT_b0, %al_inv

  store i32 3, ptr %l0, align 4 ; DiffuseArea
  call void @llvm.memcpy.p0.p0.i64(ptr %l1, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  store %struct.Vec3f %aL, ptr %l2, align 4
  store float %aS, ptr %l3, align 4
  store i32 %mesh_id, ptr %l8, align 4
  store i32 %aT_pk, ptr %l9, align 4
  store i32 %oM, ptr %l10, align 4
  %apw_p = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 14
  %apw_v = load float, ptr %apw_p, align 4
  %l15 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 15
  store float %apw_v, ptr %l15, align 4
  %aimg_p = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 15
  %aimg = load ptr, ptr %aimg_p, align 8
  %l11 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 11
  store ptr %aimg, ptr %l11, align 8

  %lid = call i32 @pbrt_scene_add_light(ptr %sc, ptr %lt)
  %lid_bad = icmp slt i32 %lid, 0
  br i1 %lid_bad, label %done, label %patch_mesh
patch_mesh:
  store i32 %lid, ptr %alp, align 4
  br label %done
done:
  ret void
}

define internal i1 @parse_area_light_source(ptr %ctx, ptr %pl) nounwind {
entry:
  %sc = load ptr, ptr %ctx, align 8
  %st = call ptr @cur_state(ptr %ctx)
  %al_sc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)
  %al_ts = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_twosided, i32 0)
  %al_pwr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_power, float -1.0)
  %al_fn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %fn_nn = icmp ne ptr %al_fn, null
  br i1 %fn_nn, label %chk_nonempty, label %no_file
chk_nonempty:
  %c0 = load i8, ptr %al_fn, align 1
  %has_fn = icmp ne i8 %c0, 0
  br i1 %has_fn, label %has_file, label %no_file
no_file:
  %al_csp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 9
  %al_cs = load ptr, ptr %al_csp, align 8
  %al_saved = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 10
  %ahp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 2
  %aLp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 3
  %aSp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 4
  %aTp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 5
  %aPp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 14
  %aIp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 15
  store i32 1, ptr %ahp, align 4
  store i32 %al_ts, ptr %aTp, align 4
  store float %al_pwr, ptr %aPp, align 4
  store ptr null, ptr %aIp, align 8
  %al_tag = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 11
  %al_ok = call i1 @parse_emission(ptr %sc, ptr %pl, ptr @k_L, ptr %al_cs, float %al_sc, ptr %aLp, ptr %aSp, ptr %al_saved, ptr %al_tag)
  ret i1 %al_ok
has_file:
  %has_L = call ptr @pbrt_pl_find(ptr %pl, ptr @k_L)
  %both = icmp ne ptr %has_L, null
  br i1 %both, label %ret_fail, label %join_path
join_path:
  %cdir_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %cdir = load ptr, ptr %cdir_p, align 8
  %full = call ptr @resolve_input(ptr %cdir, ptr %al_fn)
  %no_full = icmp eq ptr %full, null
  br i1 %no_full, label %ret_fail, label %alloc_img
alloc_img:
  %img = call ptr @lml_alloc_zero(i64 40)
  %oom = icmp eq ptr %img, null
  br i1 %oom, label %free_path_fail, label %read_img
free_path_fail:
  call void @lml_free(ptr %full)
  ret i1 false
read_img:
  %iok = call i32 @pbrt_image_read_rgb(ptr %full, ptr %img, i32 1)
  call void @lml_free(ptr %full)
  %ok_r = icmp ne i32 %iok, 0
  br i1 %ok_r, label %validate_img, label %fail_img
validate_img:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %pp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %ch = load i32, ptr %cp, align 4
  %pix = load ptr, ptr %pp, align 8
  %bw = icmp sle i32 %w, 0
  %bh = icmp sle i32 %h, 0
  %bc = icmp slt i32 %ch, 3
  %bp = icmp eq ptr %pix, null
  %b0 = or i1 %bw, %bh
  %b1 = or i1 %bc, %bp
  %b_meta = or i1 %b0, %b1
  br i1 %b_meta, label %fail_img, label %check_finite
check_finite:
  %nf = call i32 @pbrt_image_has_nonfinite(ptr %img)
  %has_nf = icmp ne i32 %nf, 0
  br i1 %has_nf, label %fail_img, label %register_img
register_img:
  %iid = call i32 @pbrt_scene_add_image(ptr %sc, ptr %img)
  %add_bad = icmp slt i32 %iid, 0
  br i1 %add_bad, label %fail_img, label %commit_img
commit_img:
  ; ISS-37: normalize by imageColorSpace->illuminant (not scene colorSpace->illuminant).
  %csid_p = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 5
  %csid = load i32, ptr %csid_p, align 4
  %img_cs = call ptr @pbrt_colorspace_for_image(i32 %csid)
  %phot = call float @pbrt_colorspace_illuminant_photometric(ptr %img_cs)
  %phot_ok = fcmp ogt float %phot, 0.0
  %sc_div = fdiv float %al_sc, %phot
  %sc_norm = select i1 %phot_ok, float %sc_div, float %al_sc
  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %ihp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 2
  %iLp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 3
  %iSp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 4
  %iTp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 5
  %iCs = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 10
  %iTag = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 11
  %iPp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 14
  %iIp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 15
  store i32 1, ptr %ihp, align 4
  store %struct.Vec3f %one, ptr %iLp, align 4
  store float %sc_norm, ptr %iSp, align 4
  store i32 %al_ts, ptr %iTp, align 4
  store ptr %img_cs, ptr %iCs, align 8
  store i32 0, ptr %iTag, align 4
  store float %al_pwr, ptr %iPp, align 4
  store ptr %img, ptr %iIp, align 8
  ret i1 true
fail_img:
  call void @lml_img_free(ptr %img)
  call void @lml_free(ptr %img)
  ret i1 false
ret_fail:
  ret i1 false
}

; ============================================================================
; Curve emitters
; ============================================================================

define internal void @tessellate_curve_area_light(ptr %ctx, ptr %curve, i32 %nseg) nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %sc = load ptr, ptr %ctx, align 8
  %ok_n = icmp sgt i32 %nseg, 0
  br i1 %ok_n, label %alloc, label %ret_v
alloc:
  %mszp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mesh, i8 0, i64 %msz, i1 false)

  %cf0 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 0
  %cf1 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 1
  %cf2 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 2
  %cf3 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 3
  %cf4 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 4
  %cf5 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 5
  %cf13 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 13
  %cf15 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 15
  %cf16 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 16
  %cf17 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 17

  %p0 = load %struct.Vec3f, ptr %cf0, align 4
  %p1 = load %struct.Vec3f, ptr %cf1, align 4
  %p2 = load %struct.Vec3f, ptr %cf2, align 4
  %p3 = load %struct.Vec3f, ptr %cf3, align 4
  %w0 = load float, ptr %cf4, align 4
  %w1 = load float, ptr %cf5, align 4
  %mat_id = load i32, ptr %cf13, align 4
  %rev = load i32, ptr %cf15, align 4
  %imed = load i32, ptr %cf16, align 4
  %omed = load i32, ptr %cf17, align 4

  %np1 = add i32 %nseg, 1
  %nv = shl i32 %np1, 1
  %nt = shl i32 %nseg, 1
  %nv64 = sext i32 %nv to i64
  %nt64 = sext i32 %nt to i64
  %pbytes = mul i64 %nv64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %ibytes = mul i64 %nt64, 12
  %dstP = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pbytes)
  %dstI = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %ibytes)
  %bad_p = icmp eq ptr %dstP, null
  %bad_i = icmp eq ptr %dstI, null
  %bad_a = or i1 %bad_p, %bad_i
  br i1 %bad_a, label %fail_a, label %v_loop

v_loop:
  %k = phi i32 [ 0, %alloc ], [ %k1, %v_step ]
  %k_done = icmp sgt i32 %k, %nseg
  br i1 %k_done, label %i_loop, label %v_step
v_step:
  %kf = sitofp i32 %k to float
  %nf = sitofp i32 %nseg to float
  %t = fdiv float %kf, %nf
  %om = fsub float 1.0, %t
  %om2 = fmul float %om, %om
  %om3 = fmul float %om2, %om
  %t2 = fmul float %t, %t
  %t3 = fmul float %t2, %t
  %b1 = fmul float 3.0, %om2
  %b1t = fmul float %b1, %t
  %b2 = fmul float 3.0, %om
  %b2t = fmul float %b2, %t2
  %c0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p0, float %om3)
  %c1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p1, float %b1t)
  %c2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p2, float %b2t)
  %c3 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %p3, float %t3)
  %s01 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %c0, %struct.Vec3f %c1)
  %s23 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %c2, %struct.Vec3f %c3)
  %pt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %s01, %struct.Vec3f %s23)

  ; Tangent T(t)
  %d01 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p1, %struct.Vec3f %p0)
  %d12 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p2, %struct.Vec3f %p1)
  %d23 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p3, %struct.Vec3f %p2)
  %k0 = fmul float 3.0, %om2
  %k1c = fmul float 6.0, %om
  %k1t = fmul float %k1c, %t
  %k2 = fmul float 3.0, %t2
  %td0 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d01, float %k0)
  %td1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d12, float %k1t)
  %td2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d23, float %k2)
  %ta = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %td0, %struct.Vec3f %td1)
  %tan = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ta, %struct.Vec3f %td2)
  %tan_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %tan)
  %ty = extractvalue %struct.Vec3f %tan_n, 1
  %aty = call float @llvm.fabs.f32(float %ty)
  %use_x = fcmp ogt float %aty, f0x3F666666 ; 0.9
  %up_y = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %up_x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %up = select i1 %use_x, %struct.Vec3f %up_x, %struct.Vec3f %up_y
  %side0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %tan_n, %struct.Vec3f %up)
  %side = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %side0)

  %dw = fsub float %w1, %w0
  %wt0 = fmul float %t, %dw
  %wt = fadd float %w0, %wt0
  %hw = fmul float %wt, 0.5
  %off = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %side, float %hw)
  %vL = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pt, %struct.Vec3f %off)
  %vR = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pt, %struct.Vec3f %off)
  %kv0 = shl i32 %k, 1
  %kv1 = add i32 %kv0, 1
  %kv0_64 = sext i32 %kv0 to i64
  %kv1_64 = sext i32 %kv1 to i64
  %vp0 = getelementptr %struct.Vec3f, ptr %dstP, i64 %kv0_64
  %vp1 = getelementptr %struct.Vec3f, ptr %dstP, i64 %kv1_64
  store %struct.Vec3f %vL, ptr %vp0, align 4
  store %struct.Vec3f %vR, ptr %vp1, align 4
  %k1 = add i32 %k, 1
  br label %v_loop

i_loop:
  %j = phi i32 [ 0, %v_loop ], [ %j1, %i_step ]
  %j_done = icmp sge i32 %j, %nseg
  br i1 %j_done, label %emit, label %i_step
i_step:
  %jv0 = shl i32 %j, 1
  %jv1 = add i32 %jv0, 1
  %jv2 = add i32 %jv0, 2
  %jv3 = add i32 %jv0, 3
  %jb = mul i32 %j, 6
  %jb64 = sext i32 %jb to i64
  %ip0 = getelementptr i32, ptr %dstI, i64 %jb64
  %ip1 = getelementptr i32, ptr %ip0, i64 1
  %ip2 = getelementptr i32, ptr %ip0, i64 2
  %ip3 = getelementptr i32, ptr %ip0, i64 3
  %ip4 = getelementptr i32, ptr %ip0, i64 4
  %ip5 = getelementptr i32, ptr %ip0, i64 5
  store i32 %jv0, ptr %ip0, align 4
  store i32 %jv1, ptr %ip1, align 4
  store i32 %jv3, ptr %ip2, align 4
  store i32 %jv0, ptr %ip3, align 4
  store i32 %jv3, ptr %ip4, align 4
  store i32 %jv2, ptr %ip5, align 4
  %j1 = add i32 %j, 1
  br label %i_loop

emit:
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %mf4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %mf6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %mf7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %mf8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %mf9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %mf10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 %nv, ptr %mf0, align 4
  store i32 %nt, ptr %mf1, align 4
  store ptr %dstP, ptr %mf2, align 8
  store ptr null, ptr %mf3, align 8
  store ptr null, ptr %mf4, align 8
  store ptr %dstI, ptr %mf5, align 8
  store i32 %mat_id, ptr %mf6, align 4
  store i32 -1, ptr %mf7, align 4
  store i32 %rev, ptr %mf8, align 4
  store i32 %imed, ptr %mf9, align 4
  store i32 %omed, ptr %mf10, align 4
  %mid = call i32 @pbrt_scene_add_mesh(ptr %sc, ptr %mesh)
  %mid_ok = icmp sge i32 %mid, 0
  br i1 %mid_ok, label %attach, label %fail_a
attach:
  call void @maybe_attach_area_light(ptr %ctx, i32 %mid)
  ret void
fail_a:
  call void @lml_free(ptr %dstP)
  call void @lml_free(ptr %dstI)
  br label %ret_v
ret_v:
  ret void
}

; ============================================================================
; Shape Handlers (trianglemesh, plymesh)
; ============================================================================

; Split displaced quads while the PLY library still owns Float32 positions.
; Its splitter duplicates each face ID before further mesh refinement.
define internal i1 @read_ply_faces(ptr %path, ptr %tq, i1 %displace) nounwind {
entry:
  ; Scene shapes retain only triangles and quads, along with their own face IDs.
  %read = call i32 @lml_ply_triquad_read_file_with_flags(ptr %path, ptr %tq, i32 1)
  %valid = icmp ne i32 %read, 0
  br i1 %valid, label %check, label %fail
check:
  %nqp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 8
  %nq = load i32, ptr %nqp, align 4
  %quads = icmp ne i32 %nq, 0
  %must_split = and i1 %displace, %quads
  br i1 %must_split, label %check_order, label %ply_ready
check_order:
  ; An untagged mixed mesh must retain the old interleaved primitive order.
  %ntp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 5
  %fp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 13
  %nt = load i32, ptr %ntp, align 4
  %ids = load ptr, ptr %fp, align 8
  %mixed = icmp ne i32 %nt, 0
  %untagged = icmp eq ptr %ids, null
  %legacy = and i1 %mixed, %untagged
  br i1 %legacy, label %discard, label %split
split:
  %rc = call i32 @lml_ply_triquad_triangulate_inplace(ptr %tq)
  %ok = icmp ne i32 %rc, 0
  br i1 %ok, label %ply_ready, label %discard
ply_ready:
  ret i1 true
discard:
  call void @lml_ply_triquad_free(ptr %tq)
  br label %fail
fail:
  ret i1 false
}

define internal i1 @read_displaced_ply(ptr %path, ptr %mesh) nounwind {
entry:
  %tq = alloca %struct.LmlPlyTriQuadMesh, align 8
  %ok = call i1 @read_ply_faces(ptr %path, ptr %tq, i1 true)
  br i1 %ok, label %take, label %fallback
take:
  %taken = call i1 @take_triangles(ptr %mesh, ptr %tq)
  call void @lml_ply_triquad_free(ptr %tq)
  ret i1 %taken
fallback:
  ; Retain the same face filter when preserving interleaved primitive order.
  %rc = call i32 @pbrt_ply_read_with_flags(ptr %path, ptr %mesh, i32 1)
  %valid = icmp ne i32 %rc, 0
  ret i1 %valid
}

; The low bits of order belong to the scene or prototype, even when a
; deferred worker supplies a temporary mesh with its own face map flag.
define internal void @set_face_map_flag(ptr captures(none) %mesh, i1 %mapped) nounwind alwaysinline memory(argmem: readwrite) {
entry:
  %order_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 11
  %order = load i32, ptr %order_p, align 4
  %flag = select i1 %mapped, i32 -2147483648, i32 0
  %tagged = or i32 %order, %flag
  store i32 %tagged, ptr %order_p, align 4
  ret void
}

; PLY stores triangle face IDs before the quad IDs. Append just the triangle
; IDs to our index buffer, as for inline meshes. On failure tq still owns
; all buffers, including the original indices.
define internal i1 @take_triangles(ptr %mesh, ptr %tq) nounwind {
entry:
  %ntp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 5
  %ip = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 7
  %fp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 13
  %nt = load i32, ptr %ntp, align 4
  %count = udiv i32 %nt, 3
  %old = load ptr, ptr %ip, align 8
  %ids = load ptr, ptr %fp, align 8
  %mapped = icmp ne ptr %ids, null
  br i1 %mapped, label %grow, label %transfer
grow:
  %n64 = zext i32 %count to i64
  %bytes = shl i64 %n64, 4
  %grown = call ptr @lml_realloc(ptr %old, i64 %bytes)
  %oom = icmp eq ptr %grown, null
  br i1 %oom, label %fail, label %copy
copy:
  %nt64 = zext i32 %nt to i64
  %dst = getelementptr i32, ptr %grown, i64 %nt64
  %face_bytes = shl i64 %n64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %ids, i64 %face_bytes, i1 false)
  br label %transfer
transfer:
  %idx = phi ptr [ %old, %entry ], [ %grown, %copy ]
  call void @llvm.memcpy.p0.p0.i64(ptr %mesh, ptr %tq, i64 32, i1 false)
  %n = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %i = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  store i32 %count, ptr %n, align 4
  store ptr %idx, ptr %i, align 8
  call void @set_face_map_flag(ptr %mesh, i1 %mapped)
  %vp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 2
  call void @llvm.memset.p0.i64(ptr %vp, i8 0, i64 24, i1 false)
  store ptr null, ptr %ip, align 8
  ret i1 true
fail:
  ret i1 false
}

; The shape image changes the proposal only. Average all channels and
; read rows bottom to top, independently of the area's radiance image.
define internal ptr @read_patch_distribution(ptr %ctx, ptr %filename) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  store %struct.PbrtImage zeroinitializer, ptr %img, align 8
  %dirp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %dir = load ptr, ptr %dirp, align 8
  %full = call ptr @resolve_input(ptr %dir, ptr %filename)
  %missing = icmp eq ptr %full, null
  br i1 %missing, label %fail, label %read
read:
  %decoded = call i32 @pbrt_image_read(ptr %full, ptr %img)
  call void @lml_free(ptr %full)
  %ok = icmp ne i32 %decoded, 0
  br i1 %ok, label %check, label %fail
check:
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %cp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 2
  %w = load i32, ptr %img, align 4
  %h = load i32, ptr %hp, align 4
  %nc = load i32, ptr %cp, align 4
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %count = mul i64 %w64, %h64
  %valid_w = icmp sgt i32 %w, 0
  %valid_h = icmp sgt i32 %h, 0
  %valid_c = icmp sgt i32 %nc, 0
  %within = icmp ule i64 %count, 268435456
  %dims = and i1 %valid_w, %valid_h
  %supported = and i1 %valid_c, %within
  %valid = and i1 %dims, %supported
  br i1 %valid, label %alloc, label %release
alloc:
  %end = getelementptr float, ptr null, i64 %count
  %bytes = ptrtoint ptr %end to i64
  %weights = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes)
  %oom = icmp eq ptr %weights, null
  %ncf = sitofp i32 %nc to float
  %bottom = sub i32 %h, 1
  br i1 %oom, label %release, label %row
row:
  %y = phi i32 [ 0, %alloc ], [ %y1, %next_row ]
  %flipped = sub i32 %bottom, %y
  %offset = mul i32 %y, %w
  br label %pixel
pixel:
  %x = phi i32 [ 0, %row ], [ %x1, %store ]
  br label %channel
channel:
  %c = phi i32 [ 0, %pixel ], [ %c1, %channel ]
  %sum = phi float [ 0.0, %pixel ], [ %sum1, %channel ]
  %value = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %flipped, i32 %c, i32 1)
  %sum1 = fadd float %sum, %value
  %c1 = add i32 %c, 1
  %more = icmp slt i32 %c1, %nc
  br i1 %more, label %channel, label %store
store:
  %mean = fdiv float %sum1, %ncf
  %index = add i32 %offset, %x
  %slot = getelementptr float, ptr %weights, i32 %index
  store float %mean, ptr %slot, align 4
  %x1 = add i32 %x, 1
  %more_x = icmp slt i32 %x1, %w
  br i1 %more_x, label %pixel, label %next_row
next_row:
  %y1 = add i32 %y, 1
  %more_y = icmp slt i32 %y1, %h
  br i1 %more_y, label %row, label %build
build:
  call void @lml_img_free(ptr %img)
  %sc = load ptr, ptr %ctx, align 8
  %dist = call ptr @pbrt_scene_patch_distribution(ptr %sc, ptr %weights, i32 %w, i32 %h)
  call void @lml_free(ptr %weights)
  ret ptr %dist
release:
  call void @lml_img_free(ptr %img)
  br label %fail
fail:
  ret ptr null
}

; The inline bilinearmesh and PLY loaders both supply p00,p10,p01,p11 indices.
define internal void @append_patches(ptr %ctx, ptr %proto, ptr %ctm, i32 %bl_swh, i32 %mat_id, i32 %bl_f11, i32 %imed, i32 %omed, i1 %emissive,
                                     i32 %bl_nv, ptr %bpPf, ptr %bpNf, ptr %bpUf, i32 %bl_nq, ptr %bpIi, ptr %bpFi, ptr %distribution) nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %sc = load ptr, ptr %ctx, align 8
  %in_proto = icmp ne ptr %proto, null
  %ctm_m = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0
  %bpdsz_p = getelementptr %struct.BilinearPatchData, ptr null, i64 1
  %bpdsz = ptrtoint ptr %bpdsz_p to i64
  %bshsz_p = getelementptr %struct.PbrtShape, ptr null, i64 1
  %bshsz = ptrtoint ptr %bshsz_p to i64
  br label %bl_loop
bl_loop:
  %qi = phi i32 [ 0, %entry ], [ %qi1, %bl_next ]
  %qdone = icmp sge i32 %qi, %bl_nq
  br i1 %qdone, label %done, label %bl_idx
bl_idx:
  %use_idx = icmp ne ptr %bpIi, null
  br i1 %use_idx, label %bl_ld_q, label %bl_def_q
bl_ld_q:
  %qi64 = zext i32 %qi to i64
  %q4_64 = shl i64 %qi64, 2
  %ip0 = getelementptr i32, ptr %bpIi, i64 %q4_64
  %ip1 = getelementptr i32, ptr %ip0, i64 1
  %ip2 = getelementptr i32, ptr %ip0, i64 2
  %ip3 = getelementptr i32, ptr %ip0, i64 3
  %v0_l = load i32, ptr %ip0, align 4
  %v1_l = load i32, ptr %ip1, align 4
  %v2_l = load i32, ptr %ip2, align 4
  %v3_l = load i32, ptr %ip3, align 4
  br label %bl_chk_v
bl_def_q:
  br label %bl_chk_v
bl_chk_v:
  %iv0 = phi i32 [ %v0_l, %bl_ld_q ], [ 0, %bl_def_q ]
  %iv1 = phi i32 [ %v1_l, %bl_ld_q ], [ 1, %bl_def_q ]
  %iv2 = phi i32 [ %v2_l, %bl_ld_q ], [ 2, %bl_def_q ]
  %iv3 = phi i32 [ %v3_l, %bl_ld_q ], [ 3, %bl_def_q ]
  %ok0 = icmp ult i32 %iv0, %bl_nv
  %ok1 = icmp ult i32 %iv1, %bl_nv
  %ok2 = icmp ult i32 %iv2, %bl_nv
  %ok3 = icmp ult i32 %iv3, %bl_nv
  %ok01 = and i1 %ok0, %ok1
  %ok23 = and i1 %ok2, %ok3
  %ok_all = and i1 %ok01, %ok23
  br i1 %ok_all, label %bl_load_pts, label %bl_next
bl_load_pts:
  ; pbrt-v4 order: v[0]=p00, v[1]=p10, v[2]=p01, v[3]=p11
  ; BilinearPatchData fields: 0=p00, 1=p01, 2=p10, 3=p11
  %i0_64 = sext i32 %iv0 to i64
  %i1_64 = sext i32 %iv1 to i64
  %i2_64 = sext i32 %iv2 to i64
  %i3_64 = sext i32 %iv3 to i64
  %o0 = mul i64 %i0_64, 3
  %o1 = mul i64 %i1_64, 3
  %o2 = mul i64 %i2_64, 3
  %o3 = mul i64 %i3_64, 3
  %p00_p = getelementptr float, ptr %bpPf, i64 %o0
  %p10_p = getelementptr float, ptr %bpPf, i64 %o1
  %p01_p = getelementptr float, ptr %bpPf, i64 %o2
  %p11_p = getelementptr float, ptr %bpPf, i64 %o3
  %p00_l = load %struct.Vec3f, ptr %p00_p, align 4
  %p10_l = load %struct.Vec3f, ptr %p10_p, align 4
  %p01_l = load %struct.Vec3f, ptr %p01_p, align 4
  %p11_l = load %struct.Vec3f, ptr %p11_p, align 4
  %p00_w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %p00_l)
  %p01_w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %p01_l)
  %p10_w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %p10_l)
  %p11_w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %p11_l)
  %bpd = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bpdsz)
  %bpd_null = icmp eq ptr %bpd, null
  br i1 %bpd_null, label %bl_next, label %bl_store_pts
bl_store_pts:
  %bd0 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 0
  %bd1 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 1
  %bd2 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 2
  %bd3 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 3
  store %struct.Vec3f %p00_w, ptr %bd0, align 4
  store %struct.Vec3f %p01_w, ptr %bd1, align 4
  store %struct.Vec3f %p10_w, ptr %bd2, align 4
  store %struct.Vec3f %p11_w, ptr %bd3, align 4

  %do_bn = icmp ne ptr %bpNf, null
  br i1 %do_bn, label %bl_set_n, label %bl_chk_set_uv
bl_set_n:
  %n00_p = getelementptr float, ptr %bpNf, i64 %o0
  %n10_p = getelementptr float, ptr %bpNf, i64 %o1
  %n01_p = getelementptr float, ptr %bpNf, i64 %o2
  %n11_p = getelementptr float, ptr %bpNf, i64 %o3
  %n00_l = load %struct.Vec3f, ptr %n00_p, align 4
  %n10_l = load %struct.Vec3f, ptr %n10_p, align 4
  %n01_l = load %struct.Vec3f, ptr %n01_p, align 4
  %n11_l = load %struct.Vec3f, ptr %n11_p, align 4
  %n00_w = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %n00_l)
  %n01_w = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %n01_l)
  %n10_w = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %n10_l)
  %n11_w = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %n11_l)
  %bd4 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 4
  %bd5 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 5
  %bd6 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 6
  %bd7 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 7
  %bd12 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 12
  store %struct.Vec3f %n00_w, ptr %bd4, align 4
  store %struct.Vec3f %n01_w, ptr %bd5, align 4
  store %struct.Vec3f %n10_w, ptr %bd6, align 4
  store %struct.Vec3f %n11_w, ptr %bd7, align 4
  store i32 1, ptr %bd12, align 4
  br label %bl_chk_set_uv
bl_chk_set_uv:
  %do_buv = icmp ne ptr %bpUf, null
  br i1 %do_buv, label %bl_set_uv, label %bl_add
bl_set_uv:
  %u0_o = shl i64 %i0_64, 1
  %u1_o = shl i64 %i1_64, 1
  %u2_o = shl i64 %i2_64, 1
  %u3_o = shl i64 %i3_64, 1
  %uv00_p = getelementptr float, ptr %bpUf, i64 %u0_o
  %uv10_p = getelementptr float, ptr %bpUf, i64 %u1_o
  %uv01_p = getelementptr float, ptr %bpUf, i64 %u2_o
  %uv11_p = getelementptr float, ptr %bpUf, i64 %u3_o
  %uv00_v = load %struct.Vec2f, ptr %uv00_p, align 4
  %uv10_v = load %struct.Vec2f, ptr %uv10_p, align 4
  %uv01_v = load %struct.Vec2f, ptr %uv01_p, align 4
  %uv11_v = load %struct.Vec2f, ptr %uv11_p, align 4
  %bd8 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 8
  %bd9 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 9
  %bd10 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 10
  %bd11 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 11
  %bd13 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 13
  store %struct.Vec2f %uv00_v, ptr %bd8, align 4
  store %struct.Vec2f %uv01_v, ptr %bd9, align 4
  store %struct.Vec2f %uv10_v, ptr %bd10, align 4
  store %struct.Vec2f %uv11_v, ptr %bd11, align 4
  store i32 1, ptr %bd13, align 4
  br label %bl_add
bl_add:
  %bd14 = getelementptr %struct.BilinearPatchData, ptr %bpd, i64 0, i32 14
  store ptr %distribution, ptr %bd14, align 8
  call void @llvm.memset.p0.i64(ptr %shape, i8 0, i64 %bshsz, i1 false)
  %bl_has_fi = icmp ne ptr %bpFi, null
  br i1 %bl_has_fi, label %bl_ld_fi, label %bl_def_fi
bl_ld_fi:
  %qi64_fi = sext i32 %qi to i64
  %fip = getelementptr i32, ptr %bpFi, i64 %qi64_fi
  %fi_val = load i32, ptr %fip, align 4
  br label %bl_fill_sh
bl_def_fi:
  br label %bl_fill_sh
bl_fill_sh:
  %bl_face = phi i32 [ %fi_val, %bl_ld_fi ], [ 0, %bl_def_fi ]
  %bl_face_f = bitcast i32 %bl_face to float
  %bs0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 0
  %bs1 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %bs2 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %bs8 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  %bs9 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 9
  %bs10 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 10
  %bs11 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %bs12 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %bs13 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 13
  %bs14 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 14
  store i32 3, ptr %bs0, align 4
  call void @llvm.memcpy.p0.p0.i64(ptr %bs1, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  store float %bl_face_f, ptr %bs2, align 4
  store ptr %bpd, ptr %bs8, align 8
  store i32 %mat_id, ptr %bs9, align 4
  store i32 -1, ptr %bs10, align 4
  store i32 %bl_f11, ptr %bs11, align 4
  store i32 %bl_swh, ptr %bs12, align 4
  store i32 %imed, ptr %bs13, align 4
  store i32 %omed, ptr %bs14, align 4
  br i1 %in_proto, label %bl_proto, label %bl_scene
bl_proto:
  %pid = call i32 @pbrt_proto_add_shape(ptr %proto, ptr %shape)
  br label %bl_added
bl_scene:
  %sid = call i32 @pbrt_scene_add_shape(ptr %sc, ptr %shape)
  br i1 %emissive, label %bl_light, label %bl_added
bl_light:
  call void @attach_emitter(ptr %ctx, i32 %sid, i1 true)
  br label %bl_added
bl_added:
  %sid_bl = phi i32 [ %pid, %bl_proto ], [ %sid, %bl_scene ], [ %sid, %bl_light ]
  %sid_bl_bad = icmp slt i32 %sid_bl, 0
  br i1 %sid_bl_bad, label %bl_free_bpd, label %bl_next
bl_free_bpd:
  call void @lml_free(ptr %bpd)
  br label %bl_next
bl_next:
  %qi1 = add i32 %qi, 1
  br label %bl_loop

done:
  ret void
}

; Called only on the parser thread. Copy patches before transferring and
; transforming any shared vertex buffers. A quad-only mesh keeps no vertex copy.
define internal i1 @install_ply(ptr %ctx, ptr %proto, ptr %ctm, ptr %mesh, ptr %tq, i1 %emissive) nounwind {
entry:
  %ntp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 5
  %nqp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 8
  %nt3 = load i32, ptr %ntp, align 4
  %nq4 = load i32, ptr %nqp, align 4
  %nt = udiv i32 %nt3, 3
  %nq = udiv i32 %nq4, 4
  %flags_p = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %flags = load i32, ptr %flags_p, align 4
  %swap = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm)
  %bl_flags = xor i32 %flags, %swap
  %rev = and i32 %bl_flags, 1
  %hasq = icmp ne i32 %nq, 0
  br i1 %hasq, label %quads, label %tri
quads:
  %matp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %inp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %outp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  %mat = load i32, ptr %matp, align 4
  %in = load i32, ptr %inp, align 4
  %out = load i32, ptr %outp, align 4
  %pp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 2
  %np = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 3
  %up = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 4
  %ip = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 10
  %fp = getelementptr %struct.LmlPlyTriQuadMesh, ptr %tq, i64 0, i32 13
  %nv = load i32, ptr %tq, align 4
  %p = load ptr, ptr %pp, align 8
  %n = load ptr, ptr %np, align 8
  %uv = load ptr, ptr %up, align 8
  %ii = load ptr, ptr %ip, align 8
  %fi = load ptr, ptr %fp, align 8
  %has_fi = icmp ne ptr %fi, null
  %nt64 = zext i32 %nt to i64
  %qfi = getelementptr i32, ptr %fi, i64 %nt64
  %ids = select i1 %has_fi, ptr %qfi, ptr null
  call void @append_patches(ptr %ctx, ptr %proto, ptr %ctm, i32 %swap, i32 %mat, i32 %bl_flags, i32 %in, i32 %out, i1 %emissive,
                            i32 %nv, ptr %p, ptr %n, ptr %uv, i32 %nq, ptr %ii, ptr %ids, ptr null)
  br label %tri
tri:
  %has_t = icmp ne i32 %nt, 0
  br i1 %has_t, label %move, label %free
move:
  %taken = call i1 @take_triangles(ptr %mesh, ptr %tq)
  br i1 %taken, label %transform, label %free
transform:
  call void @transform_ply_triangles(ptr %mesh, ptr %ctm, i32 %rev)
  br label %free
free:
  %installed = phi i1 [ false, %tri ], [ false, %move ], [ true, %transform ]
  call void @lml_ply_triquad_free(ptr %tq)
  ret i1 %installed
}

define internal void @transform_ply_triangles(ptr %mesh, ptr %ctm_m, i32 %rev) nounwind {
entry:
  %pnvp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %pPp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %pNp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %pnv = load i32, ptr %pnvp, align 4
  %pP_buf = load ptr, ptr %pPp, align 8
  %pN_buf = load ptr, ptr %pNp, align 8
  %has_pv0 = icmp sgt i32 %pnv, 0
  %has_pPb = icmp ne ptr %pP_buf, null
  %has_pv = and i1 %has_pv0, %has_pPb
  br i1 %has_pv, label %ply_v_loop, label %done

ply_v_loop:
  %pi = phi i32 [ 0, %entry ], [ %pi1, %ply_v_next ]
  %pi64 = sext i32 %pi to i64
  %pv_p = getelementptr %struct.Vec3f, ptr %pP_buf, i64 %pi64
  %pv0 = load %struct.Vec3f, ptr %pv_p, align 4
  %pvw = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %pv0)
  store %struct.Vec3f %pvw, ptr %pv_p, align 4
  %has_pN = icmp ne ptr %pN_buf, null
  br i1 %has_pN, label %ply_vn, label %ply_v_next
ply_vn:
  %pn_p = getelementptr %struct.Vec3f, ptr %pN_buf, i64 %pi64
  %pn0 = load %struct.Vec3f, ptr %pn_p, align 4
  %pnw1 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm_m, %struct.Vec3f %pn0)
  %pnw_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %pnw1)
  %ply_neg_n = icmp ne i32 %rev, 0
  %pnw = select i1 %ply_neg_n, %struct.Vec3f %pnw_neg, %struct.Vec3f %pnw1
  store %struct.Vec3f %pnw, ptr %pn_p, align 4
  br label %ply_v_next
ply_v_next:
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, %pnv
  br i1 %pmore, label %ply_v_loop, label %done

done:
  ret void
}

define internal %struct.Vec3f @curve_lerp3(float %t, %struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) alwaysinline {
entry:
  %omt = fsub float 1.0, %t
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %x0 = fmul float %omt, %ax
  %y0 = fmul float %omt, %ay
  %z0 = fmul float %omt, %az
  %x.mul = fmul float %t, %bx
  %x = fadd float %x0, %x.mul
  %y.mul = fmul float %t, %by
  %y = fadd float %y0, %y.mul
  %z.mul = fmul float %t, %bz
  %z = fadd float %z0, %z.mul
  %r0 = insertvalue %struct.Vec3f undef, float %x, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %y, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %z, 2
  ret %struct.Vec3f %r2
}

define internal %struct.Vec3f @curve_load_pt(ptr captures(none) %arr, i32 %idx) nounwind memory(argmem: read) alwaysinline {
entry:
  %i64 = sext i32 %idx to i64
  %off = mul i64 %i64, 3
  %px = getelementptr float, ptr %arr, i64 %off
  %py = getelementptr float, ptr %px, i64 1
  %pz = getelementptr float, ptr %px, i64 2
  %x = load float, ptr %px, align 4
  %y = load float, ptr %py, align 4
  %z = load float, ptr %pz, align 4
  %v = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %v
}

; Transverse width scale factor under object->render transform M (matches v4 non-uniform scaling).
define internal float @curve_width_scale(ptr %ctm_m, %struct.Vec3f %tan_obj, i1 %is_rib, %struct.Vec3f %n_obj) nounwind {
entry:
  br i1 %is_rib, label %try_rib, label %try_tan
try_rib:
  %wd0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %tan_obj, %struct.Vec3f %n_obj)
  %wdl = call float @pbrt_vec3_len(%struct.Vec3f %wd0)
  %wd_ok = fcmp ogt float %wdl, f0x33D6BF95 ; 1e-7
  br i1 %wd_ok, label %rib_sc, label %try_tan
rib_sc:
  %inv_wdl = fdiv float 1.0, %wdl
  %wdir = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wd0, float %inv_wdl)
  %mw = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_m, %struct.Vec3f %wdir)
  %mwl = call float @pbrt_vec3_len(%struct.Vec3f %mw)
  ret float %mwl
try_tan:
  %tl = call float @pbrt_vec3_len(%struct.Vec3f %tan_obj)
  %t_ok = fcmp ogt float %tl, f0x33D6BF95
  br i1 %t_ok, label %use_frame, label %fallback
use_frame:
  %inv_tl = fdiv float 1.0, %tl
  %th = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %tan_obj, float %inv_tl)
  %fr = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %th)
  %u = extractvalue %struct.Frame %fr, 0
  %v = extractvalue %struct.Frame %fr, 1
  %mu = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_m, %struct.Vec3f %u)
  %mv = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_m, %struct.Vec3f %v)
  %cr = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %mu, %struct.Vec3f %mv)
  %area = call float @pbrt_vec3_len(%struct.Vec3f %cr)
  %sc = call float @llvm.sqrt.f32(float %area)
  ret float %sc
fallback:
  %ex = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %ey = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %ez = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %cx = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_m, %struct.Vec3f %ex)
  %cy = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_m, %struct.Vec3f %ey)
  %cz = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_m, %struct.Vec3f %ez)
  %lx = call float @pbrt_vec3_len(%struct.Vec3f %cx)
  %ly = call float @pbrt_vec3_len(%struct.Vec3f %cy)
  %lz = call float @pbrt_vec3_len(%struct.Vec3f %cz)
  %sx0 = fmul float %lx, %lx
  %sx1.mul = fmul float %ly, %ly
  %sx1 = fadd float %sx0, %sx1.mul
  %sx2.mul = fmul float %lz, %lz
  %sx2 = fadd float %sx1, %sx2.mul
  %savg = fmul float %sx2, f0x3EAAAAAB ; / 3.0
  %sfb = call float @llvm.sqrt.f32(float %savg)
  ret float %sfb
}

; Shape geometry is local. A named instance, in contrast, references
; geometry that was already placed in render space by its definition.
define internal i1 @register_instance(ptr %ctx, ptr %parent, ptr %proto, i1 %shape) nounwind {
entry:
  %start = alloca %struct.Transform, align 32
  %finish = alloca %struct.Transform, align 32
  %sc = load ptr, ptr %ctx, align 8
  %st = call ptr @cur_state(ptr %ctx)
  %end = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 13
  br i1 %shape, label %local, label %named
local:
  call void @render_object_transform(ptr %ctx, ptr %st, ptr %start)
  call void @render_object_transform(ptr %ctx, ptr %end, ptr %finish)
  br label %animate
named:
  call void @instance_transform(ptr %ctx, ptr %st, ptr %start)
  %moving = call i1 @pbrt_transforms_differ(ptr %st, ptr %end)
  br i1 %moving, label %named_end, label %add
named_end:
  call void @instance_transform(ptr %ctx, ptr %end, ptr %finish)
  br label %animate
animate:
  %t0p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 74
  %t1p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 75
  %t0 = load float, ptr %t0p, align 4
  %t1 = load float, ptr %t1p, align 4
  %animation = call ptr @pbrt_instance_motion_new(ptr %start, ptr %finish, float %t0, float %t1)
  br label %add
add:
  %motion = phi ptr [ null, %named ], [ %animation, %animate ]
  %swaps = call i32 @pbrt_mat4_swaps_handedness(ptr %start)
  %id = call i32 @pbrt_scene_add_instance_at(ptr %sc, ptr %parent, ptr %proto, ptr %start, i32 %swaps, ptr %motion)
  %success = icmp sge i32 %id, 0
  br i1 %success, label %done, label %fail
fail:
  call void @lml_free(ptr %motion)
  ret i1 false
done:
  ret i1 true
}

@err_mesh_index = private unnamed_addr constant [16 x i8] c": vertex index \00", align 1
@err_mesh_range = private unnamed_addr constant [19 x i8] c" out of range for \00", align 1
@err_mesh_vertices = private unnamed_addr constant [11 x i8] c" vertices\0A\00", align 1
@err_mesh_bad = private unnamed_addr constant [29 x i8] c": vertex index out of range\0A\00", align 1

; Check complete faces before adding any geometry, including animated instances.
; As in v4, a trailing incomplete face is discarded.
define internal i1 @validate_mesh_indices(ptr %kind, ptr %pl, ptr %path, ptr %lex, i64 %length) nounwind {
entry:
  %count = alloca i32, align 4
  %location = alloca ptr, align 8
  %buf = alloca %struct.LmlByteBuf, align 8
  %first = load i8, ptr %kind, align 1
  switch i8 %first, label %valid [ i8 116, label %triangle
                                  i8 98, label %patch ]
triangle:
  %tm = call i32 @lml_str_eq(ptr %kind, ptr @k_trianglemesh)
  %triangles = icmp ne i32 %tm, 0
  br i1 %triangles, label %indices, label %valid
patch:
  %bm = call i32 @lml_str_eq(ptr %kind, ptr @k_bilinearmesh)
  %bl = call i32 @lml_str_eq(ptr %kind, ptr @k_bilinear)
  %either = or i32 %bm, %bl
  %patches = icmp ne i32 %either, 0
  br i1 %patches, label %indices, label %valid
indices:
  %arity = phi i32 [ 3, %triangle ], [ 4, %patch ]
  %values = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_indices, ptr %count)
  %n = load i32, ptr %count, align 4
  %tail = urem i32 %n, %arity
  %end = sub nuw i32 %n, %tail
  %complete = icmp ne i32 %end, 0
  br i1 %complete, label %vertices, label %valid
vertices:
  %points = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_P, ptr %count)
  %size = load i32, ptr %count, align 4
  %nv = udiv i32 %size, 3
  %has_points = icmp ne ptr %points, null
  br i1 %has_points, label %check, label %valid
check:
  %i = phi i32 [ 0, %vertices ], [ %next, %advance ]
  %ip = getelementptr i32, ptr %values, i32 %i
  %index = load i32, ptr %ip, align 4
  %in_range = icmp ult i32 %index, %nv
  br i1 %in_range, label %advance, label %error
advance:
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, %end
  br i1 %more, label %check, label %valid
error:
  store ptr null, ptr %location, align 8
  %saved = call i1 @keep_directive_location(ptr %location, ptr %path, ptr %lex, i64 %length)
  %prefix = call i32 @directive_error(ptr %location, ptr %kind)
  %owned = load ptr, ptr %location, align 8
  call void @lml_free(ptr %owned)
  call void @lml_buf_init(ptr %buf)
  %pushed = call i32 @lml_buf_push_cstr(ptr %buf, ptr @err_mesh_index)
  %number = sext i32 %index to i64
  call void @lml_fmt_i64(ptr %buf, i64 %number)
  %middle = call i32 @lml_buf_push_cstr(ptr %buf, ptr @err_mesh_range)
  %total = zext i32 %nv to i64
  call void @lml_fmt_i64(ptr %buf, i64 %total)
  %suffix = call i32 @lml_buf_push_cstr(ptr %buf, ptr @err_mesh_vertices)
  %nul = call i32 @lml_buf_push_u8(ptr %buf, i8 0)
  %a = and i32 %pushed, %middle
  %b = and i32 %suffix, %nul
  %both = and i32 %a, %b
  %ok = icmp ne i32 %both, 0
  %text = load ptr, ptr %buf, align 8
  %message = select i1 %ok, ptr %text, ptr @err_mesh_bad
  call void @pbrt_err(ptr %message)
  call void @lml_buf_free(ptr %buf)
  ret i1 false
valid:
  ret i1 true
}

define internal void @handle_shape(ptr %ctx, ptr %shape_type, ptr %pl, ptr %bad_resource) nounwind {
entry:
  %ctm = alloca %struct.Transform, align 32
  %st = call ptr @cur_state(ptr %ctx)
  %end = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 13
  %moving = call i1 @pbrt_transforms_differ(ptr %st, ptr %end)
  br i1 %moving, label %animated, label %static
static:
  call void @render_object_transform(ptr %ctx, ptr %st, ptr %ctm)
  call void @handle_shape_at(ptr %ctx, ptr %shape_type, ptr %pl, ptr %ctm, ptr %bad_resource)
  ret void
animated:
  ; Anonymous leaf prototypes and their parent's motion are independent.
  %sc = load ptr, ptr %ctx, align 8
  %slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %parent = load ptr, ptr %slot, align 8
  %proto = call ptr @pbrt_scene_begin_proto(ptr %sc, ptr null)
  %created = icmp ne ptr %proto, null
  br i1 %created, label %register, label %done
register:
  %ready = call i1 @register_instance(ptr %ctx, ptr %parent, ptr %proto, i1 true)
  br i1 %ready, label %local, label %done
local:
  store ptr %proto, ptr %slot, align 8
  call void @pbrt_xform_identity(ptr %ctm)
  call void @handle_shape_at(ptr %ctx, ptr %shape_type, ptr %pl, ptr %ctm, ptr %bad_resource)
  store ptr %parent, ptr %slot, align 8
  br label %done
done:
  ret void
}

define internal void @handle_shape_at(ptr %ctx, ptr %shape_type, ptr %pl, ptr %ctm, ptr %bad_resource) nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %shape = alloca %struct.PbrtShape, align 16
  %tq = alloca %struct.LmlPlyTriQuadMesh, align 8
  %curve = alloca %struct.PbrtCurve, align 4
  %ls_ov = alloca ptr, align 8
  %ls_onv = alloca i32, align 4
  %ls_oi = alloca ptr, align 8
  %ls_oni = alloca i32, align 4
  %arr_cnt = alloca i32, align 4
  %disp_el = alloca float, align 4
  %sc = load ptr, ptr %ctx, align 8
  %st = call ptr @cur_state(ptr %ctx)
  %ctm_m = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0
  %matp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 1
  %alp_st = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 2
  %revp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 6
  %imp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 7
  %omp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 8
  %mat_id = load i32, ptr %matp, align 4
  %has_al_st = load i32, ptr %alp_st, align 4
  %cp_sh_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %cp_sh = load ptr, ptr %cp_sh_p, align 8
  %not_proto_sh = icmp eq ptr %cp_sh, null
  %is_al_raw = icmp ne i32 %has_al_st, 0
  %want_al = and i1 %is_al_raw, %not_proto_sh
  br i1 %want_al, label %chk_al_if, label %sh_dispatch
chk_al_if:
  %is_if_sh = call i1 @cur_state_is_interface_mat(ptr %ctx)
  br i1 %is_if_sh, label %warn_al_if, label %sh_dispatch
warn_al_if:
  call void @pbrt_warn(ptr @s_warn_al_if)
  br label %sh_dispatch
sh_dispatch:
  %is_al_st = phi i1 [ false, %entry ], [ true, %chk_al_if ], [ false, %warn_al_if ]
  %rev = load i32, ptr %revp, align 4
  %imed = load i32, ptr %imp, align 4
  %omed = load i32, ptr %omp, align 4

  %mszp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64

  ; Fast O(1) first-char dispatch on shape type
  %sc0 = load i8, ptr %shape_type, align 1
  switch i8 %sc0, label %done [
    i8 99, label %sh_sw_c  ; 'c': curve, cylinder
    i8 112, label %sh_sw_p ; 'p': plymesh
    i8 116, label %sh_sw_t ; 't': trianglemesh
    i8 115, label %sh_sw_s ; 's': sphere
    i8 100, label %sh_sw_d ; 'd': disk
    i8 98, label %sh_sw_b  ; 'b': bilinearmesh, bilinear
    i8 108, label %sh_sw_l ; 'l': loopsubdiv
  ]

sh_sw_c:
  %is_cv = call i32 @lml_str_eq(ptr %shape_type, ptr @k_curve)
  %bcv = icmp ne i32 %is_cv, 0
  br i1 %bcv, label %do_curve, label %sh_sw_cyl
sh_sw_cyl:
  %is_cyl = call i32 @lml_str_eq(ptr %shape_type, ptr @k_cylinder)
  %bcyl = icmp ne i32 %is_cyl, 0
  br i1 %bcyl, label %do_quad, label %done

sh_sw_p:
  %is_ply = call i32 @lml_str_eq(ptr %shape_type, ptr @k_plymesh)
  %bply = icmp ne i32 %is_ply, 0
  br i1 %bply, label %do_ply, label %done

sh_sw_t:
  %is_tm = call i32 @lml_str_eq(ptr %shape_type, ptr @k_trianglemesh)
  %btm = icmp ne i32 %is_tm, 0
  br i1 %btm, label %do_tm, label %done

sh_sw_s:
  %is_sph = call i32 @lml_str_eq(ptr %shape_type, ptr @k_sphere)
  %bsph_m = icmp ne i32 %is_sph, 0
  br i1 %bsph_m, label %do_quad, label %done

sh_sw_d:
  %is_dsk = call i32 @lml_str_eq(ptr %shape_type, ptr @k_disk)
  %bdsk_m = icmp ne i32 %is_dsk, 0
  br i1 %bdsk_m, label %do_quad, label %done

sh_sw_b:
  %is_blm = call i32 @lml_str_eq(ptr %shape_type, ptr @k_bilinearmesh)
  %is_bl0 = call i32 @lml_str_eq(ptr %shape_type, ptr @k_bilinear)
  %o_bl = or i32 %is_blm, %is_bl0
  %bbl = icmp ne i32 %o_bl, 0
  br i1 %bbl, label %do_bilin, label %done

sh_sw_l:
  %is_ls = call i32 @lml_str_eq(ptr %shape_type, ptr @k_loopsubdiv)
  %bls = icmp ne i32 %is_ls, 0
  br i1 %bls, label %do_lsub, label %done

do_tm:
  call void @llvm.memset.p0.i64(ptr %mesh, i8 0, i64 %msz, i1 false)
  %Pf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_P, ptr %arr_cnt)
  %Pcnt = load i32, ptr %arr_cnt, align 4
  %provided = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_indices, ptr %arr_cnt)
  %count = load i32, ptr %arr_cnt, align 4
  ; Triangle::Create supplies indices only for a single triangle.
  %single = icmp eq i32 %Pcnt, 9
  %empty = icmp eq i32 %count, 0
  %implicit = and i1 %single, %empty
  %Ii = select i1 %implicit, ptr @single_triangle, ptr %provided
  %Icnt = select i1 %implicit, i32 3, i32 %count
  %no_P = icmp eq ptr %Pf, null
  %no_I = icmp eq ptr %Ii, null
  %bad_tm = or i1 %no_P, %no_I
  br i1 %bad_tm, label %done, label %build_tm

build_tm:
  %n_verts = sdiv i32 %Pcnt, 3
  %n_tris = sdiv i32 %Icnt, 3
  %ok_v = icmp sgt i32 %n_verts, 0
  %ok_t = icmp sgt i32 %n_tris, 0
  %ok_tm = and i1 %ok_v, %ok_t
  br i1 %ok_tm, label %alloc_tm, label %done

alloc_tm:
  %nv64 = sext i32 %n_verts to i64
  %p_bytes = mul i64 %nv64, ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i32 1) to i64)
  %dstP = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %p_bytes)
  %oom_P = icmp eq ptr %dstP, null
  br i1 %oom_P, label %done, label %vp_loop
vp_loop:
  %vi = phi i32 [ 0, %alloc_tm ], [ %vi1, %vp_loop ]
  %vi64 = sext i32 %vi to i64
  %v3 = mul i64 %vi64, 3
  %v3_1 = add i64 %v3, 1
  %v3_2 = add i64 %v3, 2
  %xp = getelementptr float, ptr %Pf, i64 %v3
  %yp = getelementptr float, ptr %Pf, i64 %v3_1
  %zp = getelementptr float, ptr %Pf, i64 %v3_2
  %vx = load float, ptr %xp, align 4
  %vy = load float, ptr %yp, align 4
  %vz = load float, ptr %zp, align 4
  %ploc = call %struct.Vec3f @pbrt_vec3_make(float %vx, float %vy, float %vz)
  %pw = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %ploc)
  %dp = getelementptr %struct.Vec3f, ptr %dstP, i64 %vi64
  store %struct.Vec3f %pw, ptr %dp, align 4
  %vi1 = add i32 %vi, 1
  %vmore = icmp slt i32 %vi1, %n_verts
  br i1 %vmore, label %vp_loop, label %chk_N

chk_N:
  %Nf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_N, ptr %arr_cnt)
  %Ncnt = load i32, ptr %arr_cnt, align 4
  %has_N = icmp ne ptr %Nf, null
  %nv3 = mul i32 %n_verts, 3
  %cnt_N = icmp sge i32 %Ncnt, %nv3
  %ok_N = and i1 %has_N, %cnt_N
  br i1 %ok_N, label %alloc_N, label %no_N
alloc_N:
  %dstN0 = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %p_bytes)
  %oom_N = icmp eq ptr %dstN0, null
  br i1 %oom_N, label %tm_fail_p, label %vn_loop
vn_loop:
  %ni = phi i32 [ 0, %alloc_N ], [ %ni1, %vn_loop ]
  %ni64 = sext i32 %ni to i64
  %n3 = mul i64 %ni64, 3
  %n3_1 = add i64 %n3, 1
  %n3_2 = add i64 %n3, 2
  %nxp = getelementptr float, ptr %Nf, i64 %n3
  %nyp = getelementptr float, ptr %Nf, i64 %n3_1
  %nzp = getelementptr float, ptr %Nf, i64 %n3_2
  %nx = load float, ptr %nxp, align 4
  %ny = load float, ptr %nyp, align 4
  %nz = load float, ptr %nzp, align 4
  %nloc = call %struct.Vec3f @pbrt_vec3_make(float %nx, float %ny, float %nz)
  %nw1 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %nloc)
  %nw_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %nw1)
  %tm_neg_n = icmp ne i32 %rev, 0
  %nw = select i1 %tm_neg_n, %struct.Vec3f %nw_neg, %struct.Vec3f %nw1
  %dn = getelementptr %struct.Vec3f, ptr %dstN0, i64 %ni64
  store %struct.Vec3f %nw, ptr %dn, align 4
  %ni1 = add i32 %ni, 1
  %nmore = icmp slt i32 %ni1, %n_verts
  br i1 %nmore, label %vn_loop, label %chk_UV
no_N:
  br label %chk_UV

chk_UV:
  %dstN = phi ptr [ %dstN0, %vn_loop ], [ null, %no_N ]
  %UVf0 = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_uv, ptr %arr_cnt)
  %UVcnt0 = load i32, ptr %arr_cnt, align 4
  %has_uv0 = icmp ne ptr %UVf0, null
  br i1 %has_uv0, label %got_uv, label %try_st
try_st:
  %STf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_st, ptr %arr_cnt)
  %STcnt = load i32, ptr %arr_cnt, align 4
  br label %got_uv
got_uv:
  %UVf = phi ptr [ %UVf0, %chk_UV ], [ %STf, %try_st ]
  %UVcnt = phi i32 [ %UVcnt0, %chk_UV ], [ %STcnt, %try_st ]
  %has_UV = icmp ne ptr %UVf, null
  %nv2 = shl i32 %n_verts, 1
  %cnt_UV = icmp sge i32 %UVcnt, %nv2
  %ok_UV = and i1 %has_UV, %cnt_UV
  br i1 %ok_UV, label %alloc_UV, label %no_UV
alloc_UV:
  %uv_bytes = mul i64 %nv64, ptrtoint (ptr getelementptr (%struct.Vec2f, ptr null, i32 1) to i64)
  %dstUV0 = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %uv_bytes)
  %oom_UV = icmp eq ptr %dstUV0, null
  br i1 %oom_UV, label %tm_fail_pn, label %cp_UV
cp_UV:
  call void @llvm.memcpy.p0.p0.i64(ptr %dstUV0, ptr %UVf, i64 %uv_bytes, i1 false)
  br label %copy_idx
no_UV:
  br label %copy_idx

copy_idx:
  %dstUV = phi ptr [ %dstUV0, %cp_UV ], [ null, %no_UV ]
  %nt3 = mul i32 %n_tris, 3
  %nt3_64 = sext i32 %nt3 to i64
  ; Keep malformed optional lists on the ordinary (unmapped) mesh path.
  %face_ids = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_faceIndices, ptr %arr_cnt)
  %face_count = load i32, ptr %arr_cnt, align 4
  %faces_found = icmp ne ptr %face_ids, null
  %faces_match = icmp eq i32 %face_count, %n_tris
  %mapped = and i1 %faces_found, %faces_match
  %extra = select i1 %mapped, i32 %n_tris, i32 0
  %extra64 = zext i32 %extra to i64
  %n_entries = add i64 %nt3_64, %extra64
  %ibytes = shl i64 %n_entries, 2
  %dstI = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %ibytes)
  %oom_I = icmp eq ptr %dstI, null
  br i1 %oom_I, label %tm_fail_pnu, label %tm_commit

tm_commit:
  ; validate_mesh_indices checked the complete faces before allocation.
  %index_bytes = shl i64 %nt3_64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %dstI, ptr %Ii, i64 %index_bytes, i1 false)
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %mf4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %mf6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %mf7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %mf8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %mf9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %mf10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10

  store i32 %n_verts, ptr %mf0, align 4
  store i32 %n_tris, ptr %mf1, align 4
  store ptr %dstP, ptr %mf2, align 8
  store ptr %dstN, ptr %mf3, align 8
  store ptr %dstUV, ptr %mf4, align 8
  store ptr %dstI, ptr %mf5, align 8
  store i32 %mat_id, ptr %mf6, align 4
  store i32 -1, ptr %mf7, align 4
  %tm_swh = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  %tm_rev = xor i32 %rev, %tm_swh
  %tm_f8 = call i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %tm_rev)
  store i32 %tm_f8, ptr %mf8, align 4
  store i32 %imed, ptr %mf9, align 4
  store i32 %omed, ptr %mf10, align 4

  %mid_tm = call i32 @add_mesh_target(ptr %ctx, ptr %mesh)
  %mid_tm_ok = icmp sge i32 %mid_tm, 0
  br i1 %mid_tm_ok, label %tm_set_faces, label %tm_fail_all
tm_set_faces:
  br i1 %mapped, label %tm_copy_faces, label %tm_attach
tm_copy_faces:
  %face_dst = getelementptr i32, ptr %dstI, i64 %nt3_64
  %face_bytes = shl i64 %extra64, 2
  call void @llvm.memcpy.p0.p0.i64(ptr %face_dst, ptr %face_ids, i64 %face_bytes, i1 false)
  %stored = call ptr @mesh_at(ptr %sc, ptr %cp_sh, i32 %mid_tm)
  call void @set_face_map_flag(ptr %stored, i1 true)
  br label %tm_attach
tm_attach:
  call void @maybe_attach_area_light(ptr %ctx, i32 %mid_tm)
  %tm_has_uv = icmp ne ptr %dstUV, null
  br i1 %tm_has_uv, label %tm_chk_disp, label %tm_ret
tm_chk_disp:
  %tm_dtid = call i32 @lookup_shape_disp(ptr %ctx, ptr %pl, ptr %disp_el)
  %tm_do_d = icmp sge i32 %tm_dtid, 0
  br i1 %tm_do_d, label %tm_push_disp, label %tm_ret
tm_push_disp:
  %tm_el = load float, ptr %disp_el, align 4
  %tm_dq = call i32 @disp_queue_push(ptr %ctx, ptr %cp_sh, i32 %mid_tm, i32 %tm_dtid, float %tm_el, i32 0, ptr null)
  br label %tm_ret
tm_ret:
  ret void

tm_fail_p:
  call void @lml_free(ptr %dstP)
  ret void
tm_fail_pn:
  call void @lml_free(ptr %dstP)
  call void @lml_free(ptr %dstN)
  ret void
tm_fail_pnu:
  call void @lml_free(ptr %dstP)
  call void @lml_free(ptr %dstN)
  call void @lml_free(ptr %dstUV)
  ret void
tm_fail_all:
  call void @lml_free(ptr %dstP)
  call void @lml_free(ptr %dstN)
  call void @lml_free(ptr %dstUV)
  call void @lml_free(ptr %dstI)
  ret void

do_ply:
  call void @llvm.memset.p0.i64(ptr %mesh, i8 0, i64 %msz, i1 false)
  %fn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %no_fn = icmp eq ptr %fn, null
  br i1 %no_fn, label %ply_unnamed, label %ply_name
ply_name:
  %first = load i8, ptr %fn, align 1
  %empty_name = icmp eq i8 %first, 0
  br i1 %empty_name, label %ply_unnamed, label %read_ply
ply_unnamed:
  store ptr @missing_ply_name, ptr %bad_resource, align 8
  br label %done
ply_failed:
  store ptr %fn, ptr %bad_resource, align 8
  br label %done
read_ply:
  %cdir_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %cdir = load ptr, ptr %cdir_p, align 8
  %full = call ptr @resolve_input(ptr %cdir, ptr %fn)
  %no_full = icmp eq ptr %full, null
  br i1 %no_full, label %ply_failed, label %ply_chk_defer

ply_chk_defer:
  ; Emissive PLYs load synchronously to attach triangle and patch emitters;
  ; all other PLYs reserve a mesh slot and load + transform in parallel post-parse!
  br i1 %is_al_st, label %read_ply_go, label %ply_defer

ply_defer:
  %dp6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %dp7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %dp8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %dp9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %dp10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 %mat_id, ptr %dp6, align 4
  store i32 -1, ptr %dp7, align 4
  %dp_swh = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  %dp_rev = xor i32 %rev, %dp_swh
  %dply_f8 = call i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %dp_rev)
  store i32 %dply_f8, ptr %dp8, align 4
  store i32 %imed, ptr %dp9, align 4
  store i32 %omed, ptr %dp10, align 4
  %mid_dply = call i32 @add_mesh_target(ptr %ctx, ptr %mesh)
  %dply_ok = icmp sge i32 %mid_dply, 0
  br i1 %dply_ok, label %ply_push_q, label %ply_defer_fail
ply_push_q:
  %dp_dtid = call i32 @lookup_shape_disp(ptr %ctx, ptr %pl, ptr %disp_el)
  %dp_has_d = icmp sge i32 %dp_dtid, 0
  %dp_skip_xf = select i1 %dp_has_d, i32 1, i32 0
  %dp_rev_b = shl i32 %rev, 1
  %dp_sx_flags = or i32 %dp_skip_xf, %dp_rev_b
  %pq_ok = call i32 @ply_queue_push(ptr %ctx, ptr %full, ptr %ctm, ptr %cp_sh, i32 %mid_dply, i32 %dp_sx_flags)
  %pq_bad = icmp eq i32 %pq_ok, 0
  br i1 %pq_bad, label %ply_defer_fail, label %ply_chk_dq
ply_chk_dq:
  br i1 %dp_has_d, label %ply_push_dq, label %done
ply_push_dq:
  %dp_el = load float, ptr %disp_el, align 4
  %dp_dq_ok = call i32 @disp_queue_push(ptr %ctx, ptr %cp_sh, i32 %mid_dply, i32 %dp_dtid, float %dp_el, i32 1, ptr %ctm)
  %dp_dq_bad = icmp eq i32 %dp_dq_ok, 0
  br i1 %dp_dq_bad, label %ply_clr_sxf, label %done
ply_clr_sxf:
  %pq_ap_r = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 52
  %pq_np_r = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 53
  %pq_arr_r = load ptr, ptr %pq_ap_r, align 8
  %pq_cnt_r = load i32, ptr %pq_np_r, align 4
  %pq_last = sub i32 %pq_cnt_r, 1
  %pq_l64 = sext i32 %pq_last to i64
  %pq_sxp = getelementptr %struct.DeferredPly, ptr %pq_arr_r, i64 %pq_l64, i32 4
  store i32 %dp_rev_b, ptr %pq_sxp, align 4
  br label %done
ply_defer_fail:
  call void @lml_free(ptr %full)
  br label %ply_failed

read_ply_go:
  %sp_dtid = call i32 @lookup_shape_disp(ptr %ctx, ptr %pl, ptr %disp_el)
  %sp_has_d = icmp sge i32 %sp_dtid, 0
  %pm6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %pm7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %pm8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %pm9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %pm10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 %mat_id, ptr %pm6, align 4
  store i32 -1, ptr %pm7, align 4
  %sp_swh = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  %sp_rev = xor i32 %rev, %sp_swh
  %ply_f8 = call i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %sp_rev)
  store i32 %ply_f8, ptr %pm8, align 4
  store i32 %imed, ptr %pm9, align 4
  store i32 %omed, ptr %pm10, align 4
  br i1 %sp_has_d, label %sp_triangulate, label %sp_mixed
sp_triangulate:
  %ply_ok = call i1 @read_displaced_ply(ptr %full, ptr %mesh)
  call void @lml_free(ptr %full)
  br i1 %ply_ok, label %ply_store, label %ply_failed
sp_mixed:
  %sp_valid = call i1 @read_ply_faces(ptr %full, ptr %tq, i1 false)
  call void @lml_free(ptr %full)
  br i1 %sp_valid, label %sp_install, label %ply_failed
sp_install:
  %sp_tri = call i1 @install_ply(ptr %ctx, ptr null, ptr %ctm, ptr %mesh, ptr %tq, i1 true)
  br i1 %sp_tri, label %ply_store, label %done
ply_store:
  %mid_ply = call i32 @add_mesh_target(ptr %ctx, ptr %mesh)
  %mid_ply_ok = icmp sge i32 %mid_ply, 0
  br i1 %mid_ply_ok, label %ply_attach, label %ply_fail_add
ply_attach:
  %sp_stored = call ptr @mesh_at(ptr %sc, ptr %cp_sh, i32 %mid_ply)
  %sp_mapped = call i1 @pbrt_tri_has_faces(ptr %mesh)
  call void @set_face_map_flag(ptr %sp_stored, i1 %sp_mapped)
  call void @maybe_attach_area_light(ptr %ctx, i32 %mid_ply)
  br i1 %sp_has_d, label %sp_push_dq, label %done
sp_push_dq:
  %sp_el = load float, ptr %disp_el, align 4
  %sp_dq_ok = call i32 @disp_queue_push(ptr %ctx, ptr %cp_sh, i32 %mid_ply, i32 %sp_dtid, float %sp_el, i32 1, ptr %ctm)
  %sp_dq_bad = icmp eq i32 %sp_dq_ok, 0
  br i1 %sp_dq_bad, label %sp_xf_fb, label %done
sp_xf_fb:
  ; Fallback if disp queue OOM: apply CTM directly to stored mesh slot
  %sp_marr_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %sp_marr = load ptr, ptr %sp_marr_p, align 8
  %sp_m64 = sext i32 %mid_ply to i64
  %sp_mp = getelementptr %struct.PbrtTriMesh, ptr %sp_marr, i64 %sp_m64
  %sp_rc = call i32 @pbrt_displace_mesh(ptr %sp_mp, ptr %ctm, ptr null, i32 0, i32 -1, float 0.0)
  br label %done
ply_fail_add:
  %pPp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %pNp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %pP_buf = load ptr, ptr %pPp, align 8
  %pN_buf = load ptr, ptr %pNp, align 8
  %pf4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %pf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %pUV_buf = load ptr, ptr %pf4, align 8
  %pI_buf = load ptr, ptr %pf5, align 8
  call void @lml_free(ptr %pP_buf)
  call void @lml_free(ptr %pN_buf)
  call void @lml_free(ptr %pUV_buf)
  call void @lml_free(ptr %pI_buf)
  br label %ply_failed

do_quad:
  %bsph = phi i1 [ true, %sh_sw_s ], [ false, %sh_sw_d ], [ false, %sh_sw_cyl ]
  %bdsk = phi i1 [ false, %sh_sw_s ], [ true, %sh_sw_d ], [ false, %sh_sw_cyl ]
  %shszp = getelementptr %struct.PbrtShape, ptr null, i64 1
  %shsz = ptrtoint ptr %shszp to i64
  call void @llvm.memset.p0.i64(ptr %shape, i8 0, i64 %shsz, i1 false)
  %sf0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 0
  %sf1 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %sf2 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %sf3 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %sf4 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %sf5 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %sf6 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  %sf7 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 7
  %sf9 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 9
  %sf10 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 10
  %sf11 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  %sf12 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  %sf13 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 13
  %sf14 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 14
  call void @llvm.memcpy.p0.p0.i64(ptr %sf1, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %sw_h = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  store i32 %mat_id, ptr %sf9, align 4
  store i32 -1, ptr %sf10, align 4
  store i32 %rev, ptr %sf11, align 4
  store i32 %sw_h, ptr %sf12, align 4
  store i32 %imed, ptr %sf13, align 4
  store i32 %omed, ptr %sf14, align 4
  %qrad = call float @pbrt_pl_get_float(ptr %pl, ptr @k_radius, float 1.0)
  %pm_deg = call float @pbrt_pl_get_float(ptr %pl, ptr @k_phimax, float 360.0)
  %pm_cl = call float @pbrt_clampf(float %pm_deg, float 0.0, float 360.0)
  %pm_rad = fmul float %pm_cl, f0x3C8EFA35
  store float %qrad, ptr %sf2, align 4
  store float %pm_rad, ptr %sf5, align 4
  br i1 %bsph, label %q_sph, label %q_chk_dsk
q_sph:
  store i32 0, ptr %sf0, align 4
  %nqrad = fneg float %qrad
  %sz0_r = call float @pbrt_pl_get_float(ptr %pl, ptr @k_zmin, float %nqrad)
  %sz1_r = call float @pbrt_pl_get_float(ptr %pl, ptr @k_zmax, float %qrad)
  %sz_sw = fcmp ogt float %sz0_r, %sz1_r
  %sz0_m = select i1 %sz_sw, float %sz1_r, float %sz0_r
  %sz1_m = select i1 %sz_sw, float %sz0_r, float %sz1_r
  %sz0 = call float @pbrt_clampf(float %sz0_m, float %nqrad, float %qrad)
  %sz1 = call float @pbrt_clampf(float %sz1_m, float %nqrad, float %qrad)
  %qrad_nz = fcmp one float %qrad, 0.0
  %ct0_0 = fdiv float %sz0, %qrad
  %ct1_0 = fdiv float %sz1, %qrad
  %ct0 = select i1 %qrad_nz, float %ct0_0, float -1.0
  %ct1 = select i1 %qrad_nz, float %ct1_0, float 1.0
  %tz0 = call float @pbrt_safe_acosf(float %ct0)
  %tz1 = call float @pbrt_safe_acosf(float %ct1)
  store float %sz0, ptr %sf3, align 4
  store float %sz1, ptr %sf4, align 4
  store float %tz0, ptr %sf6, align 4
  store float %tz1, ptr %sf7, align 4
  br label %q_add
q_chk_dsk:
  br i1 %bdsk, label %q_dsk, label %q_cyl
q_dsk:
  store i32 1, ptr %sf0, align 4
  %dht = call float @pbrt_pl_get_float(ptr %pl, ptr @k_height, float 0.0)
  %dir = call float @pbrt_pl_get_float(ptr %pl, ptr @k_innerradius, float 0.0)
  store float %dht, ptr %sf3, align 4
  store float %dir, ptr %sf4, align 4
  br label %q_add
q_cyl:
  store i32 2, ptr %sf0, align 4
  %cz0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_zmin, float -1.0)
  %cz1 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_zmax, float 1.0)
  store float %cz0, ptr %sf3, align 4
  store float %cz1, ptr %sf4, align 4
  br label %q_add
q_add:
  %q_mflags = call i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %rev)
  store i32 %q_mflags, ptr %sf11, align 4
  %sid_q = call i32 @add_shape_target(ptr %ctx, ptr %shape)
  call void @attach_emitter(ptr %ctx, i32 %sid_q, i1 true)
  br label %done

do_curve:
  %cp_f = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_P, ptr %arr_cnt)
  %cp_cnt = load i32, ptr %arr_cnt, align 4
  %has_cp = icmp ne ptr %cp_f, null
  %n_pts = sdiv i32 %cp_cnt, 3
  %deg = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_degree, i32 3)
  %deg_2 = icmp eq i32 %deg, 2
  %deg_3 = icmp eq i32 %deg, 3
  %deg_ok = or i1 %deg_2, %deg_3
  %cv_hdr_ok = and i1 %has_cp, %deg_ok
  br i1 %cv_hdr_ok, label %cv_chk_basis, label %done

cv_chk_basis:
  %bas_s = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_basis, ptr @k_bezier)
  %is_bsp_i = call i32 @lml_str_eq(ptr %bas_s, ptr @k_bspline)
  %is_bez_i = call i32 @lml_str_eq(ptr %bas_s, ptr @k_bezier)
  %is_bsp = icmp ne i32 %is_bsp_i, 0
  %is_bez = icmp ne i32 %is_bez_i, 0
  %deg_p1 = add i32 %deg, 1
  %enough_pts = icmp sge i32 %n_pts, %deg_p1
  br i1 %is_bsp, label %cv_bas_bsp, label %cv_bas_bez

cv_bas_bsp:
  %n_segs_bsp = sub i32 %n_pts, %deg
  br i1 %enough_pts, label %cv_chk_type, label %done

cv_bas_bez:
  %pm1 = sub i32 %n_pts, 1
  %rem_bez = srem i32 %pm1, %deg
  %mod_ok = icmp eq i32 %rem_bez, 0
  %bez_ok0 = and i1 %is_bez, %enough_pts
  %bez_ok = and i1 %bez_ok0, %mod_ok
  %n_segs_bez = sdiv i32 %pm1, %deg
  br i1 %bez_ok, label %cv_chk_type, label %done

cv_chk_type:
  %n_segs = phi i32 [ %n_segs_bsp, %cv_bas_bsp ], [ %n_segs_bez, %cv_bas_bez ]
  %cp_step = phi i32 [ 1, %cv_bas_bsp ], [ %deg, %cv_bas_bez ]
  %segs_pos = icmp sgt i32 %n_segs, 0
  br i1 %segs_pos, label %cv_type_go, label %done

cv_type_go:
  %ct_s = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_type, ptr @k_flat)
  %ct_cyl = call i32 @lml_str_eq(ptr %ct_s, ptr @k_cylinder)
  %ct_rib = call i32 @lml_str_eq(ptr %ct_s, ptr @k_ribbon)
  %bc_cyl = icmp ne i32 %ct_cyl, 0
  %bc_rib = icmp ne i32 %ct_rib, 0
  %ct_sel0 = select i1 %bc_cyl, i32 1, i32 0
  %ctype = select i1 %bc_rib, i32 2, i32 %ct_sel0
  %cnf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_N, ptr %arr_cnt)
  %cnc = load i32, ptr %arr_cnt, align 4
  %need_n_pts = add i32 %n_segs, 1
  %need_n_f = mul i32 %need_n_pts, 3
  %has_cn = icmp ne ptr %cnf, null
  %cnt_cn = icmp sge i32 %cnc, %need_n_f
  %ok_cn = and i1 %has_cn, %cnt_cn
  %rib_bad = and i1 %bc_rib, true
  %miss_rib_n = xor i1 %ok_cn, true
  %abort_rib = and i1 %rib_bad, %miss_rib_n
  br i1 %abort_rib, label %done, label %cv_prep_loop

cv_prep_loop:
  %w_def = call float @pbrt_pl_get_float(ptr %pl, ptr @k_width, float 1.0)
  %w0_raw = call float @pbrt_pl_get_float(ptr %pl, ptr @k_width0, float %w_def)
  %w1_raw = call float @pbrt_pl_get_float(ptr %pl, ptr @k_width1, float %w_def)
  %sd0 = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_splitdepth, i32 3)
  %sd_lo = icmp slt i32 %sd0, 0
  %sd1 = select i1 %sd_lo, i32 0, i32 %sd0
  %sd_hi = icmp sgt i32 %sd1, 7
  %sd = select i1 %sd_hi, i32 7, i32 %sd1
  %nseg_sp = shl i32 1, %sd
  %n_segs_f = sitofp i32 %n_segs to float
  %cvszp = getelementptr %struct.PbrtCurve, ptr null, i64 1
  %cvsz = ptrtoint ptr %cvszp to i64
  br label %cv_seg_loop

cv_seg_loop:
  %seg = phi i32 [ 0, %cv_prep_loop ], [ %seg1, %cv_seg_next ]
  %seg_done = icmp sge i32 %seg, %n_segs
  br i1 %seg_done, label %done, label %cv_seg_body

cv_seg_body:
  call void @llvm.memset.p0.i64(ptr %curve, i8 0, i64 %cvsz, i1 false)
  %off = mul i32 %seg, %cp_step
  %off1 = add i32 %off, 1
  %off2 = add i32 %off, 2
  %off3 = add i32 %off, 3
  %ip0 = call %struct.Vec3f @curve_load_pt(ptr %cp_f, i32 %off)
  %ip1 = call %struct.Vec3f @curve_load_pt(ptr %cp_f, i32 %off1)
  %ip2 = call %struct.Vec3f @curve_load_pt(ptr %cp_f, i32 %off2)
  br i1 %is_bsp, label %cv_conv_bsp, label %cv_conv_bez

cv_conv_bez:
  br i1 %deg_2, label %cv_bez2, label %cv_bez3
cv_bez2:
  %eb_q1 = call %struct.Vec3f @curve_lerp3(float f0x3F2AAAAB, %struct.Vec3f %ip0, %struct.Vec3f %ip1)
  %eb_q2 = call %struct.Vec3f @curve_lerp3(float f0x3EAAAAAB, %struct.Vec3f %ip1, %struct.Vec3f %ip2)
  br label %cv_got_q
cv_bez3:
  %ip3_b = call %struct.Vec3f @curve_load_pt(ptr %cp_f, i32 %off3)
  br label %cv_got_q

cv_conv_bsp:
  br i1 %deg_2, label %cv_bsp2, label %cv_bsp3
cv_bsp2:
  %bs_p11 = call %struct.Vec3f @curve_lerp3(float 0.5, %struct.Vec3f %ip0, %struct.Vec3f %ip1)
  %bs_p22 = call %struct.Vec3f @curve_lerp3(float 0.5, %struct.Vec3f %ip1, %struct.Vec3f %ip2)
  %bs2_q1 = call %struct.Vec3f @curve_lerp3(float f0x3F2AAAAB, %struct.Vec3f %bs_p11, %struct.Vec3f %ip1)
  %bs2_q2 = call %struct.Vec3f @curve_lerp3(float f0x3EAAAAAB, %struct.Vec3f %ip1, %struct.Vec3f %bs_p22)
  br label %cv_got_q
cv_bsp3:
  %ip3_s = call %struct.Vec3f @curve_load_pt(ptr %cp_f, i32 %off3)
  %p122 = call %struct.Vec3f @curve_lerp3(float f0x3F2AAAAB, %struct.Vec3f %ip0, %struct.Vec3f %ip1)
  %p223 = call %struct.Vec3f @curve_lerp3(float f0x3EAAAAAB, %struct.Vec3f %ip1, %struct.Vec3f %ip2)
  %p233 = call %struct.Vec3f @curve_lerp3(float f0x3F2AAAAB, %struct.Vec3f %ip1, %struct.Vec3f %ip2)
  %p334 = call %struct.Vec3f @curve_lerp3(float f0x3EAAAAAB, %struct.Vec3f %ip2, %struct.Vec3f %ip3_s)
  %p222 = call %struct.Vec3f @curve_lerp3(float 0.5, %struct.Vec3f %p122, %struct.Vec3f %p223)
  %p333 = call %struct.Vec3f @curve_lerp3(float 0.5, %struct.Vec3f %p233, %struct.Vec3f %p334)
  br label %cv_got_q

cv_got_q:
  %q0 = phi %struct.Vec3f [ %ip0, %cv_bez2 ], [ %ip0, %cv_bez3 ], [ %bs_p11, %cv_bsp2 ], [ %p222, %cv_bsp3 ]
  %q1 = phi %struct.Vec3f [ %eb_q1, %cv_bez2 ], [ %ip1, %cv_bez3 ], [ %bs2_q1, %cv_bsp2 ], [ %p223, %cv_bsp3 ]
  %q2 = phi %struct.Vec3f [ %eb_q2, %cv_bez2 ], [ %ip2, %cv_bez3 ], [ %bs2_q2, %cv_bsp2 ], [ %p233, %cv_bsp3 ]
  %q3 = phi %struct.Vec3f [ %ip2, %cv_bez2 ], [ %ip3_b, %cv_bez3 ], [ %bs_p22, %cv_bsp2 ], [ %p333, %cv_bsp3 ]
  %p0w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %q0)
  %p1w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %q1)
  %p2w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %q2)
  %p3w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %q3)

  %cf0 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 0
  %cf1 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 1
  %cf2 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 2
  %cf3 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 3
  %cf4 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 4
  %cf5 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 5
  %cf6 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 6
  %cf7 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 7
  %cf12 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 12
  %cf13 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 13
  %cf14 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 14
  %cf15 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 15
  %cf16 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 16
  %cf17 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 17

  store %struct.Vec3f %p0w, ptr %cf0, align 4
  store %struct.Vec3f %p1w, ptr %cf1, align 4
  store %struct.Vec3f %p2w, ptr %cf2, align 4
  store %struct.Vec3f %p3w, ptr %cf3, align 4
  store i32 %ctype, ptr %cf12, align 4
  store i32 %mat_id, ptr %cf13, align 4
  store i32 -1, ptr %cf14, align 4
  store i32 %rev, ptr %cf15, align 4
  store i32 %imed, ptr %cf16, align 4
  store i32 %omed, ptr %cf17, align 4

  br i1 %bc_rib, label %cv_load_rn, label %cv_no_rn
cv_load_rn:
  %seg1_rn = add i32 %seg, 1
  %nv0l = call %struct.Vec3f @curve_load_pt(ptr %cnf, i32 %seg)
  %nv1l = call %struct.Vec3f @curve_load_pt(ptr %cnf, i32 %seg1_rn)
  %nv0w0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %nv0l)
  %nv1w0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %nv1l)
  %nv0w = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nv0w0)
  %nv1w = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %nv1w0)
  %nang = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %nv0w, %struct.Vec3f %nv1w)
  %snang = call float @pbrt_cpu_sinf(float %nang)
  %snz = fcmp oeq float %snang, 0.0
  %inv_sn0 = fdiv float 1.0, %snang
  %inv_sn = select i1 %snz, float 0.0, float %inv_sn0
  %cf8 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 8
  %cf9 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 9
  %cf10 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 10
  %cf11 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 11
  store %struct.Vec3f %nv0w, ptr %cf8, align 4
  store %struct.Vec3f %nv1w, ptr %cf9, align 4
  store float %nang, ptr %cf10, align 4
  store float %inv_sn, ptr %cf11, align 4
  br label %cv_widths
cv_no_rn:
  br label %cv_widths

cv_widths:
  %rn0 = phi %struct.Vec3f [ %nv0l, %cv_load_rn ], [ zeroinitializer, %cv_no_rn ]
  %rn1 = phi %struct.Vec3f [ %nv1l, %cv_load_rn ], [ zeroinitializer, %cv_no_rn ]
  %seg_f = sitofp i32 %seg to float
  %seg1 = add i32 %seg, 1
  %seg1_f = sitofp i32 %seg1 to float
  %u0 = fdiv float %seg_f, %n_segs_f
  %u1 = fdiv float %seg1_f, %n_segs_f
  %omu0 = fsub float 1.0, %u0
  %omu1 = fsub float 1.0, %u1
  %sw0_a = fmul float %omu0, %w0_raw
  %sw0_obj.mul = fmul float %u0, %w1_raw
  %sw0_obj = fadd float %sw0_a, %sw0_obj.mul
  %sw1_a = fmul float %omu1, %w0_raw
  %sw1_obj.mul = fmul float %u1, %w1_raw
  %sw1_obj = fadd float %sw1_a, %sw1_obj.mul
  %t_chord = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q3, %struct.Vec3f %q0)
  %t0_raw = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q1, %struct.Vec3f %q0)
  %t0_l = call float @pbrt_vec3_len(%struct.Vec3f %t0_raw)
  %t0_ok = fcmp ogt float %t0_l, f0x33D6BF95
  %tan0 = select i1 %t0_ok, %struct.Vec3f %t0_raw, %struct.Vec3f %t_chord
  %t1_raw = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q3, %struct.Vec3f %q2)
  %t1_l = call float @pbrt_vec3_len(%struct.Vec3f %t1_raw)
  %t1_ok = fcmp ogt float %t1_l, f0x33D6BF95
  %tan1 = select i1 %t1_ok, %struct.Vec3f %t1_raw, %struct.Vec3f %t_chord
  %ws0 = call float @curve_width_scale(ptr %ctm_m, %struct.Vec3f %tan0, i1 %bc_rib, %struct.Vec3f %rn0)
  %ws1 = call float @curve_width_scale(ptr %ctm_m, %struct.Vec3f %tan1, i1 %bc_rib, %struct.Vec3f %rn1)
  %w0_w = fmul float %sw0_obj, %ws0
  %w1_w = fmul float %sw1_obj, %ws1
  store float %w0_w, ptr %cf4, align 4
  store float %w1_w, ptr %cf5, align 4

  br i1 %is_al_st, label %cv_add_al, label %cv_seg_prep
cv_add_al:
  call void @tessellate_curve_area_light(ptr %ctx, ptr %curve, i32 %nseg_sp)
  br label %cv_seg_next
cv_seg_prep:
  ; Intersection retains the parent and its widths in object space. The store
  ; copies the transform before the parser reuses its stack frame.
  %cxf = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 18
  store ptr %ctm, ptr %cxf, align 4
  store %struct.Vec3f %q0, ptr %cf0, align 4
  store %struct.Vec3f %q1, ptr %cf1, align 4
  store %struct.Vec3f %q2, ptr %cf2, align 4
  store %struct.Vec3f %q3, ptr %cf3, align 4
  store float %sw0_obj, ptr %cf4, align 4
  store float %sw1_obj, ptr %cf5, align 4
  %swap_cv = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  %flip_cv = xor i32 %rev, %swap_cv
  store i32 %flip_cv, ptr %cf15, align 4
  br i1 %bc_rib, label %object_normals, label %cv_publish
object_normals:
  %obj_n0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rn0)
  %obj_n1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rn1)
  %obj_angle = call float @pbrt_angle_between_unit_vectors_rad(%struct.Vec3f %obj_n0, %struct.Vec3f %obj_n1)
  %obj_sin = call float @pbrt_cpu_sinf(float %obj_angle)
  %obj_zero = fcmp oeq float %obj_sin, 0.0
  %obj_inv = fdiv float 1.0, %obj_sin
  %obj_is = select i1 %obj_zero, float 0.0, float %obj_inv
  %obj_norm = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 8
  %obj_norm1 = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 9
  %obj_ang = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 10
  %obj_isp = getelementptr %struct.PbrtCurve, ptr %curve, i64 0, i32 11
  store %struct.Vec3f %obj_n0, ptr %obj_norm, align 4
  store %struct.Vec3f %obj_n1, ptr %obj_norm1, align 4
  store float %obj_angle, ptr %obj_ang, align 4
  store float %obj_is, ptr %obj_isp, align 4
  br label %cv_publish
cv_publish:
  store float 0.0, ptr %cf6, align 4
  store float 1.0, ptr %cf7, align 4
  %first_cv = call i32 @add_curve_target(ptr %ctx, ptr %curve, i32 %sd)
  br label %cv_seg_next
cv_seg_next:
  br label %cv_seg_loop

do_bilin:
  %bpPf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_P, ptr %arr_cnt)
  %bpPc = load i32, ptr %arr_cnt, align 4
  %no_bpP = icmp eq ptr %bpPf, null
  br i1 %no_bpP, label %done, label %bl_chk_p
bl_chk_p:
  %bl_nv = sdiv i32 %bpPc, 3
  %ok_blv = icmp sge i32 %bl_nv, 4
  br i1 %ok_blv, label %bl_chk_i, label %done
bl_chk_i:
  %bpIi0 = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_indices, ptr %arr_cnt)
  %bpIc = load i32, ptr %arr_cnt, align 4
  %has_bpI = icmp ne ptr %bpIi0, null
  br i1 %has_bpI, label %bl_ld_i, label %bl_def_i
bl_ld_i:
  %nq0 = sdiv i32 %bpIc, 4
  %ok_bi = icmp sgt i32 %nq0, 0
  br i1 %ok_bi, label %bl_chk_nuv, label %done
bl_def_i:
  %is4v = icmp eq i32 %bl_nv, 4
  br i1 %is4v, label %bl_chk_nuv, label %done
bl_chk_nuv:
  %bl_nq = phi i32 [ %nq0, %bl_ld_i ], [ 1, %bl_def_i ]
  %bpIi = phi ptr [ %bpIi0, %bl_ld_i ], [ null, %bl_def_i ]
  %bpNf0 = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_N, ptr %arr_cnt)
  %bpNc = load i32, ptr %arr_cnt, align 4
  %has_bpN0 = icmp ne ptr %bpNf0, null
  %bl_nv3 = mul i32 %bl_nv, 3
  %cnt_bn = icmp sge i32 %bpNc, %bl_nv3
  %ok_bn = and i1 %has_bpN0, %cnt_bn
  %bpNf = select i1 %ok_bn, ptr %bpNf0, ptr null

  %bpUf0 = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_uv, ptr %arr_cnt)
  %bpUc0 = load i32, ptr %arr_cnt, align 4
  %has_buv0 = icmp ne ptr %bpUf0, null
  br i1 %has_buv0, label %bl_got_uv, label %bl_try_st
bl_try_st:
  %bpSTf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_st, ptr %arr_cnt)
  %bpSTc = load i32, ptr %arr_cnt, align 4
  br label %bl_got_uv
bl_got_uv:
  %bpUf_raw = phi ptr [ %bpUf0, %bl_chk_nuv ], [ %bpSTf, %bl_try_st ]
  %bpUc = phi i32 [ %bpUc0, %bl_chk_nuv ], [ %bpSTc, %bl_try_st ]
  %has_buv = icmp ne ptr %bpUf_raw, null
  %bl_nv2 = shl i32 %bl_nv, 1
  %cnt_buv = icmp sge i32 %bpUc, %bl_nv2
  %ok_buv = and i1 %has_buv, %cnt_buv
  %bpUf = select i1 %ok_buv, ptr %bpUf_raw, ptr null

  %bl_swh = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  %bpFi0 = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_faceIndices, ptr %arr_cnt)
  %bpFc = load i32, ptr %arr_cnt, align 4
  %has_bfi = icmp ne ptr %bpFi0, null
  %cnt_bfi = icmp eq i32 %bpFc, %bl_nq
  %ok_bfi = and i1 %has_bfi, %cnt_bfi
  %bpFi = select i1 %ok_bfi, ptr %bpFi0, ptr null
  %bl_f11 = call i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %rev)
  br i1 %ok_buv, label %bl_append, label %bl_name
bl_name:
  %map_name = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_emissionfilename, ptr null)
  %no_name = icmp eq ptr %map_name, null
  br i1 %no_name, label %bl_append, label %bl_check
bl_check:
  %map_first = load i8, ptr %map_name, align 1
  %map_empty = icmp eq i8 %map_first, 0
  br i1 %map_empty, label %bl_append, label %bl_read
bl_read:
  %map_dist = call ptr @read_patch_distribution(ptr %ctx, ptr %map_name)
  %map_failed = icmp eq ptr %map_dist, null
  br i1 %map_failed, label %bl_error, label %bl_append
bl_error:
  store ptr %map_name, ptr %bad_resource, align 8
  br label %done
bl_append:
  %distribution = phi ptr [ null, %bl_got_uv ], [ null, %bl_name ], [ null, %bl_check ], [ %map_dist, %bl_read ]
  call void @append_patches(ptr %ctx, ptr %cp_sh, ptr %ctm, i32 %bl_swh, i32 %mat_id, i32 %bl_f11, i32 %imed, i32 %omed, i1 %is_al_st,
                            i32 %bl_nv, ptr %bpPf, ptr %bpNf, ptr %bpUf, i32 %bl_nq, ptr %bpIi, ptr %bpFi, ptr %distribution)
  br label %done

do_lsub:
  %lsPf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_P, ptr %arr_cnt)
  %lsPc = load i32, ptr %arr_cnt, align 4
  %lsIi = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_indices, ptr %arr_cnt)
  %lsIc = load i32, ptr %arr_cnt, align 4
  %no_lsP = icmp eq ptr %lsPf, null
  %no_lsI = icmp eq ptr %lsIi, null
  %bad_ls = or i1 %no_lsP, %no_lsI
  br i1 %bad_ls, label %done, label %ls_run
ls_run:
  %ls_nv = sdiv i32 %lsPc, 3
  %ok_lsv = icmp sgt i32 %ls_nv, 0
  %ok_lsi = icmp sge i32 %lsIc, 3
  %ok_ls = and i1 %ok_lsv, %ok_lsi
  br i1 %ok_ls, label %ls_val_idx, label %done
ls_val_idx:
  %lki = phi i32 [ 0, %ls_run ], [ %lki1, %ls_val_next ]
  %lki_done = icmp sge i32 %lki, %lsIc
  br i1 %lki_done, label %ls_build, label %ls_val_chk
ls_val_chk:
  %lki64 = sext i32 %lki to i64
  %lk_p = getelementptr i32, ptr %lsIi, i64 %lki64
  %lk_v = load i32, ptr %lk_p, align 4
  %lk_ok = icmp ult i32 %lk_v, %ls_nv
  br i1 %lk_ok, label %ls_val_next, label %done
ls_val_next:
  %lki1 = add i32 %lki, 1
  br label %ls_val_idx
ls_build:
  %ls_lv = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_levels, i32 3)
  store ptr null, ptr %ls_ov, align 8
  store i32 0, ptr %ls_onv, align 4
  store ptr null, ptr %ls_oi, align 8
  store i32 0, ptr %ls_oni, align 4
  call void @pbrt_loopsubdiv_build(ptr %lsPf, i32 %ls_nv, ptr %lsIi, i32 %lsIc, i32 %ls_lv, ptr %ls_ov, ptr %ls_onv, ptr %ls_oi, ptr %ls_oni)
  %ov_p = load ptr, ptr %ls_ov, align 8
  %onv = load i32, ptr %ls_onv, align 4
  %oi_p = load ptr, ptr %ls_oi, align 8
  %oni = load i32, ptr %ls_oni, align 4
  %ont = sdiv i32 %oni, 3
  %ok_ov0 = icmp sgt i32 %onv, 0
  %ok_ot0 = icmp sgt i32 %ont, 0
  %ok_ovp = icmp ne ptr %ov_p, null
  %ok_oip = icmp ne ptr %oi_p, null
  %ok_out0 = and i1 %ok_ov0, %ok_ot0
  %ok_out1 = and i1 %ok_ovp, %ok_oip
  %ok_out = and i1 %ok_out0, %ok_out1
  br i1 %ok_out, label %ls_xf_prep, label %ls_fail
ls_xf_prep:
  %on_p = call ptr @pbrt_loopsubdiv_normals(ptr %ov_p, i32 %onv, ptr %oi_p, i32 %oni, i32 %ls_nv)
  %ls_swh = call i32 @pbrt_mat4_swaps_handedness(ptr %ctm_m)
  %ls_rev = xor i32 %rev, %ls_swh
  %ls_neg_n = icmp ne i32 %rev, 0
  %ls_has_n = icmp ne ptr %on_p, null
  br label %ls_xf_loop
ls_xf_loop:
  %lvi = phi i32 [ 0, %ls_xf_prep ], [ %lvi1, %ls_xf_next ]
  %lvi64 = sext i32 %lvi to i64
  %lvp = getelementptr %struct.Vec3f, ptr %ov_p, i64 %lvi64
  %lv0 = load %struct.Vec3f, ptr %lvp, align 4
  %lvw = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %lv0)
  store %struct.Vec3f %lvw, ptr %lvp, align 4
  br i1 %ls_has_n, label %ls_xf_n, label %ls_xf_next
ls_xf_n:
  %lnp = getelementptr %struct.Vec3f, ptr %on_p, i64 %lvi64
  %ln0 = load %struct.Vec3f, ptr %lnp, align 4
  %lnw0 = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %ctm, %struct.Vec3f %ln0)
  %lnw_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %lnw0)
  %lnw = select i1 %ls_neg_n, %struct.Vec3f %lnw_neg, %struct.Vec3f %lnw0
  store %struct.Vec3f %lnw, ptr %lnp, align 4
  br label %ls_xf_next
ls_xf_next:
  %lvi1 = add i32 %lvi, 1
  %lvmore = icmp slt i32 %lvi1, %onv
  br i1 %lvmore, label %ls_xf_loop, label %ls_emit
ls_emit:
  %lm0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %lm1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %lm2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %lm3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %lm4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %lm5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %lm6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %lm7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %lm8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %lm9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %lm10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 %onv, ptr %lm0, align 4
  store i32 %ont, ptr %lm1, align 4
  store ptr %ov_p, ptr %lm2, align 8
  store ptr %on_p, ptr %lm3, align 8
  store ptr null, ptr %lm4, align 8
  store ptr %oi_p, ptr %lm5, align 8
  store i32 %mat_id, ptr %lm6, align 4
  store i32 -1, ptr %lm7, align 4
  %ls_f8 = call i32 @pack_mesh_flags(ptr %ctx, ptr %pl, i32 %ls_rev)
  store i32 %ls_f8, ptr %lm8, align 4
  store i32 %imed, ptr %lm9, align 4
  store i32 %omed, ptr %lm10, align 4
  %mid_ls = call i32 @add_mesh_target(ptr %ctx, ptr %mesh)
  %mid_ls_ok = icmp sge i32 %mid_ls, 0
  br i1 %mid_ls_ok, label %ls_attach, label %ls_fail_n
ls_attach:
  call void @maybe_attach_area_light(ptr %ctx, i32 %mid_ls)
  br label %done
ls_fail_n:
  call void @lml_free(ptr %on_p)
  br label %ls_fail
ls_fail:
  call void @lml_free(ptr %ov_p)
  call void @lml_free(ptr %oi_p)
  br label %done

done:
  ret void
}

@cloud_quote = private unnamed_addr constant [2 x i8] c"\22\00", align 1
@cloud_unused = private unnamed_addr constant [22 x i8] c"\22: unused parameter.\0A\00", align 1

; CloudMedium takes no preset, extinction scale, or emission.
define internal i1 @cloud_key(ptr %pl, ptr %name, i32 %kind, ptr %decl) nounwind {
entry:
  switch i32 %kind, label %unused [
    i32 0, label %scalar
    i32 3, label %string
    i32 4, label %spectrum
    i32 5, label %point
    i32 8, label %spectrum
    i32 9, label %spectrum
  ]
scalar:
  %d = call i32 @lml_str_eq(ptr %name, ptr @k_density)
  %g = call i32 @lml_str_eq(ptr %name, ptr @k_g)
  %w = call i32 @lml_str_eq(ptr %name, ptr @k_wispiness)
  %f = call i32 @lml_str_eq(ptr %name, ptr @k_frequency)
  %dg = or i32 %d, %g
  %wf = or i32 %w, %f
  %combined = or i32 %dg, %wf
  %scalar_ok = icmp ne i32 %combined, 0
  ret i1 %scalar_ok
string:
  %type = call i32 @lml_str_eq(ptr %name, ptr @k_type)
  %string_ok = icmp ne i32 %type, 0
  ret i1 %string_ok
spectrum:
  %sa = call i32 @lml_str_eq(ptr %name, ptr @k_sigma_a)
  %ss = call i32 @lml_str_eq(ptr %name, ptr @k_sigma_s)
  %sigma = or i32 %sa, %ss
  %coefficient = icmp ne i32 %sigma, 0
  br i1 %coefficient, label %lookup, label %unused
lookup:
  ; The last spectrum only shadows earlier declarations of its own type.
  %last = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %found = icmp ne ptr %last, null
  br i1 %found, label %match, label %unused
match:
  %last_type = load i32, ptr %last, align 4
  %same_type = icmp eq i32 %last_type, %kind
  ret i1 %same_type
point:
  ; Points, vectors and normals share kind 5.
  %token = phi ptr [ %decl, %entry ], [ %next, %point ]
  %ch = load i8, ptr %token, align 1
  %next = getelementptr i8, ptr %token, i64 1
  %less = sub i8 %ch, 1
  %space = icmp ult i8 %less, 32
  br i1 %space, label %point, label %check_point
check_point:
  %is_p = icmp eq i8 %ch, 112
  %p0 = call i32 @lml_str_eq(ptr %name, ptr @k_p0)
  %p1 = call i32 @lml_str_eq(ptr %name, ptr @k_p1)
  %corner = or i32 %p0, %p1
  %point_key = icmp ne i32 %corner, 0
  %point_ok = and i1 %is_p, %point_key
  ret i1 %point_ok
unused:
  ret i1 false
}

; The packed parameter list does not retain token locations. Scan only a
; cloud's declarations with a separate cursor so lookahead remains intact.
; Report the last unused key first, as in ParameterDictionary::ReportUnused.
define internal i1 @validate_cloud_params(ptr %pl, ptr %path, ptr %source, i64 %start) nounwind {
entry:
  %lex = alloca %struct.PbrtLex, align 8
  %slot = alloca ptr, align 8
  %type = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_type, ptr @k_homogeneous)
  %cloud = call i32 @lml_str_eq(ptr %type, ptr @k_cloud)
  %is_cloud = icmp ne i32 %cloud, 0
  br i1 %is_cloud, label %init, label %ok
init:
  %endp = getelementptr %struct.PbrtLex, ptr %source, i64 0, i32 2
  %end = load i64, ptr %endp, align 8
  %buf = load ptr, ptr %source, align 8
  call void @pbrt_lex_init(ptr %lex, ptr %buf, i64 %end)
  %pp = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %lp = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 7
  store i64 %start, ptr %pp, align 8
  %np = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 1
  %n = load i32, ptr %np, align 4
  %params = load ptr, ptr %pl, align 8
  br label %loop
loop:
  %i = phi i32 [ 0, %init ], [ %inc, %next ]
  %bad = phi ptr [ null, %init ], [ %new_bad, %next ]
  %where = phi i64 [ 0, %init ], [ %new_where, %next ]
  %more = icmp slt i32 %i, %n
  br i1 %more, label %peek, label %done
peek:
  %key = call i32 @pbrt_lex_peek(ptr %lex)
  %quoted = icmp eq i32 %key, 2
  br i1 %quoted, label %check, label %done
check:
  %param = getelementptr %struct.PbrtParam, ptr %params, i32 %i
  %namep = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 1
  %name = load ptr, ptr %namep, align 8
  %tag = load i32, ptr %param, align 4
  %decl = call ptr @pbrt_lex_str(ptr %lex)
  %used = call i1 @cloud_key(ptr %pl, ptr %name, i32 %tag, ptr %decl)
  %pos = load i64, ptr %pp, align 8
  %len = load i32, ptr %lp, align 4
  %length = zext i32 %len to i64
  %text = sub i64 %pos, %length
  %column = sub i64 %text, 2
  %new_bad = select i1 %used, ptr %bad, ptr %name
  %new_where = select i1 %used, i64 %where, i64 %column
  call void @pbrt_lex_consume(ptr %lex)
  %value = call i32 @pbrt_lex_peek(ptr %lex)
  call void @pbrt_lex_consume(ptr %lex)
  %is_array = icmp eq i32 %value, 3
  br i1 %is_array, label %elements, label %next
elements:
  %element = call i32 @pbrt_lex_peek(ptr %lex)
  call void @pbrt_lex_consume(ptr %lex)
  %eof = icmp eq i32 %element, 0
  %close = icmp eq i32 %element, 4
  %stop = or i1 %eof, %close
  br i1 %stop, label %next, label %elements
next:
  %inc = add nuw nsw i32 %i, 1
  br label %loop
done:
  call void @pbrt_lex_free(ptr %lex)
  %valid = icmp eq ptr %bad, null
  br i1 %valid, label %ok, label %error
error:
  store ptr null, ptr %slot, align 8
  %back = sub i64 %end, %where
  %saved = call i1 @keep_directive_location(ptr %slot, ptr %path, ptr %source, i64 %back)
  %ignored = call i32 @directive_error(ptr %slot, ptr @cloud_quote)
  %owned = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %owned)
  call void @pbrt_err(ptr %bad)
  call void @pbrt_err(ptr @cloud_unused)
  ret i1 false
ok:
  ret i1 true
}

; ============================================================================
; MakeNamedMedium Handler (homogeneous, uniformgrid, rgbgrid, cloud)
; ============================================================================

define internal void @handle_make_medium(ptr %ctx, ptr %mname, ptr %pl) nounwind {
entry:
  %ctm = alloca %struct.Transform, align 16
  %med = alloca %struct.PbrtMedium, align 16
  %arr_cnt = alloca i32, align 4
  %pre_sa = alloca %struct.Vec3f, align 4
  %pre_ss = alloca %struct.Vec3f, align 4
  %sc = load ptr, ptr %ctx, align 8
  %st = call ptr @cur_state(ptr %ctx)
  %current = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 0
  call void @render_object_transform(ptr %ctx, ptr %current, ptr %ctm)

  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)
  %rgb_state = call ptr @cur_state(ptr %ctx)
  %rgb_csp = getelementptr %struct.PbrtGfxState, ptr %rgb_state, i64 0, i32 9
  %rgb_cs = load ptr, ptr %rgb_csp, align 8
  %rgb0_slot = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 0
  %rgb0_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_sigma_a, ptr %rgb_cs)
  store ptr %rgb0_cs, ptr %rgb0_slot, align 8
  %rgb1_slot = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 1
  %rgb1_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_sigma_s, ptr %rgb_cs)
  store ptr %rgb1_cs, ptr %rgb1_slot, align 8
  %rgb2_slot = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 25, i32 2
  %rgb2_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_Le, ptr %rgb_cs)
  store ptr %rgb2_cs, ptr %rgb2_slot, align 8

  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %f15 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %f16 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 16
  %f17 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 17
  %f18 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 18
  %f19 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 19
  %f21 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %f22 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 22
  %f23 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 23
  %f24 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 24

  call void @llvm.memcpy.p0.p0.i64(ptr %f1, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %zero = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)

  %sc_v = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)
  %lsc_v = call float @pbrt_pl_get_float(ptr %pl, ptr @k_Lescale, float 1.0)
  %g_v = call float @pbrt_pl_get_float(ptr %pl, ptr @k_g, float 0.0)
  %p0_v = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_p0, %struct.Vec3f %zero)
  %p1_v = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_p1, %struct.Vec3f %one)
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %p0_v, 0
  %bnd = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %p1_v, 1
  store %struct.Bounds3f %bnd, ptr %f2, align 4
  store float %sc_v, ptr %f6, align 4
  store float %lsc_v, ptr %f7, align 4
  store float %g_v, ptr %f8, align 4

  %mtype = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_type, ptr @k_homogeneous)
  %is_ug = call i32 @lml_str_eq(ptr %mtype, ptr @k_uniformgrid)
  %is_rg = call i32 @lml_str_eq(ptr %mtype, ptr @k_rgbgrid)
  %is_cl = call i32 @lml_str_eq(ptr %mtype, ptr @k_cloud)
  %bug = icmp ne i32 %is_ug, 0
  %brg = icmp ne i32 %is_rg, 0
  %bcl = icmp ne i32 %is_cl, 0
  br i1 %bug, label %do_ug, label %chk_rg

chk_rg:
  br i1 %brg, label %do_rg, label %chk_cl
chk_cl:
  br i1 %bcl, label %do_cl, label %chk_nvdb

chk_nvdb:
  %is_nv = call i32 @lml_str_eq(ptr %mtype, ptr @k_nanovdb)
  %bnv = icmp ne i32 %is_nv, 0
  br i1 %bnv, label %do_nvdb, label %do_homo

do_homo:
  store i32 0, ptr %f0, align 4
  %pre_nm = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_preset, ptr null)
  %has_pre = icmp ne ptr %pre_nm, null
  br i1 %has_pre, label %homo_try_pre, label %homo_no_pre
homo_try_pre:
  %pre_ok = call i32 @pbrt_measured_sss_preset(ptr %pre_nm, ptr %pre_sa, ptr %pre_ss)
  %pre_hit = icmp ne i32 %pre_ok, 0
  br i1 %pre_hit, label %homo_use_pre, label %homo_no_pre
homo_use_pre:
  %psa_v = load %struct.Vec3f, ptr %pre_sa, align 4
  %pss_v = load %struct.Vec3f, ptr %pre_ss, align 4
  store ptr null, ptr %rgb0_slot, align 8
  store ptr null, ptr %rgb1_slot, align 8
  br label %homo_got_sig
homo_no_pre:
  call void @parse_medium_coefficients(ptr %sc, ptr %pl, ptr %med)
  %sa_h0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_a, %struct.Vec3f %one)
  %ss_h0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_s, %struct.Vec3f %one)
  br label %homo_got_sig
homo_got_sig:
  %sa_h = phi %struct.Vec3f [ %psa_v, %homo_use_pre ], [ %sa_h0, %homo_no_pre ]
  %ss_h = phi %struct.Vec3f [ %pss_v, %homo_use_pre ], [ %ss_h0, %homo_no_pre ]
  store %struct.Vec3f %sa_h, ptr %f3, align 4
  store %struct.Vec3f %ss_h, ptr %f4, align 4
  call void @parse_medium_emission(ptr %sc, ptr %pl, ptr %rgb_cs, ptr %med, float %lsc_v)
  br label %reg_med

do_ug:
  store i32 1, ptr %f0, align 4
  call void @parse_medium_coefficients(ptr %sc, ptr %pl, ptr %med)
  %sa_u = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_a, %struct.Vec3f %one)
  %ss_u = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_s, %struct.Vec3f %one)
  store %struct.Vec3f %sa_u, ptr %f3, align 4
  store %struct.Vec3f %ss_u, ptr %f4, align 4
  %nx_u = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_nx, i32 1)
  %ny_u = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_ny, i32 1)
  %nz_u = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_nz, i32 1)
  %ux_pos = icmp sgt i32 %nx_u, 0
  %uy_pos = icmp sgt i32 %ny_u, 0
  %uz_pos = icmp sgt i32 %nz_u, 0
  %uxy_pos = and i1 %ux_pos, %uy_pos
  %u_pos = and i1 %uxy_pos, %uz_pos
  br i1 %u_pos, label %ug_dims_ok, label %med_reject
ug_dims_ok:
  %nx_u64 = sext i32 %nx_u to i64
  %ny_u64 = sext i32 %ny_u to i64
  %nz_u64 = sext i32 %nz_u to i64
  %um0 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %nx_u64, i64 %ny_u64)
  %unv0 = extractvalue { i64, i1 } %um0, 0
  %uov0 = extractvalue { i64, i1 } %um0, 1
  %um1 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %unv0, i64 %nz_u64)
  %nvox_u64 = extractvalue { i64, i1 } %um1, 0
  %uov1 = extractvalue { i64, i1 } %um1, 1
  %um2 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %nvox_u64, i64 ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64))
  %dbytes_u = extractvalue { i64, i1 } %um2, 0
  %uov2 = extractvalue { i64, i1 } %um2, 1
  %uov01 = or i1 %uov0, %uov1
  %uov = or i1 %uov01, %uov2
  %ubig = icmp sgt i64 %dbytes_u, 536870912 ; 512 MiB cap
  %ubad = or i1 %uov, %ubig
  br i1 %ubad, label %med_reject, label %ug_fill
ug_fill:
  store i32 %nx_u, ptr %f11, align 4
  store i32 %ny_u, ptr %f12, align 4
  store i32 %nz_u, ptr %f13, align 4
  %tcut_u = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tempcutoff, float 0.0)
  %toff_u = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tempoff, float %tcut_u)
  %tsc_u = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tempscale, float 1.0)
  store float %toff_u, ptr %f9, align 4
  store float %tsc_u, ptr %f10, align 4
  %df_u = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_density, ptr %arr_cnt)
  %dc_u = load i32, ptr %arr_cnt, align 4
  %has_du = icmp ne ptr %df_u, null
  %dc_u64 = sext i32 %dc_u to i64
  %cnt_du = icmp sge i64 %dc_u64, %nvox_u64
  %ok_du = and i1 %has_du, %cnt_du
  br i1 %ok_du, label %ug_alloc_d, label %ug_chk_t
ug_alloc_d:
  %dst_du = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %dbytes_u)
  %du_ok = icmp ne ptr %dst_du, null
  br i1 %du_ok, label %ug_cp_d_ok, label %ug_chk_t
ug_cp_d_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_du, ptr %df_u, i64 %dbytes_u, i1 false)
  store ptr %dst_du, ptr %f14, align 8
  br label %ug_chk_t
ug_chk_t:
  %tf_u = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_temperature, ptr %arr_cnt)
  %tc_u = load i32, ptr %arr_cnt, align 4
  %has_tu = icmp ne ptr %tf_u, null
  %tc_u64 = sext i32 %tc_u to i64
  %cnt_tu = icmp sge i64 %tc_u64, %nvox_u64
  %ok_tu = and i1 %has_tu, %cnt_tu
  br i1 %ok_tu, label %ug_alloc_t, label %ug_chk_le
ug_alloc_t:
  %dst_tu = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %dbytes_u)
  %tu_ok = icmp ne ptr %dst_tu, null
  br i1 %tu_ok, label %ug_cp_t_ok, label %ug_chk_le
ug_cp_t_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_tu, ptr %tf_u, i64 %dbytes_u, i1 false)
  store ptr %dst_tu, ptr %f15, align 8
  store i32 1, ptr %f21, align 4
  br label %ug_chk_le
ug_chk_le:
  ; In the absence of Le, temperature emission has unit normalization.
  store float 1.0, ptr %f7, align 4
  call void @parse_medium_emission(ptr %sc, ptr %pl, ptr %rgb_cs, ptr %med, float 1.0)
  %le_norm = load float, ptr %f7, align 4
  %lef_u = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_Lescale, ptr %arr_cnt)
  %lec_u = load i32, ptr %arr_cnt, align 4
  %lec_u64 = sext i32 %lec_u to i64
  %has_le_grid = icmp ne ptr %lef_u, null
  %full_le_grid = icmp eq i64 %lec_u64, %nvox_u64
  %multiple = icmp sgt i32 %lec_u, 1
  %valid_le = and i1 %has_le_grid, %full_le_grid
  %le_grid = and i1 %valid_le, %multiple
  br i1 %le_grid, label %ug_alloc_le, label %ug_le_single
ug_le_single:
  %scalar = icmp eq i32 %lec_u, 1
  %single_scale = select i1 %scalar, float %lsc_v, float 1.0
  %normalized = fmul float %single_scale, %le_norm
  store float %normalized, ptr %f7, align 4
  br label %ug_build
ug_alloc_le:
  %dst_le = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %dbytes_u)
  %le_grid_ok = icmp ne ptr %dst_le, null
  br i1 %le_grid_ok, label %ug_copy_le, label %ug_build
ug_copy_le:
  %le_i = phi i64 [ 0, %ug_alloc_le ], [ %le_next, %ug_copy_le ]
  %src = getelementptr float, ptr %lef_u, i64 %le_i
  %dst = getelementptr float, ptr %dst_le, i64 %le_i
  %value = load float, ptr %src, align 4
  %scaled = fmul float %value, %le_norm
  store float %scaled, ptr %dst, align 4
  %le_next = add nuw nsw i64 %le_i, 1
  %more = icmp ult i64 %le_next, %nvox_u64
  br i1 %more, label %ug_copy_le, label %ug_store_le
ug_store_le:
  store ptr %dst_le, ptr %f16, align 8
  br label %ug_build
ug_build:
  call void @pbrt_medium_build_majorant(ptr %med)
  br label %reg_med

do_rg:
  store i32 2, ptr %f0, align 4
  %nx_r = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_nx, i32 1)
  %ny_r = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_ny, i32 1)
  %nz_r = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_nz, i32 1)
  %rx_pos = icmp sgt i32 %nx_r, 0
  %ry_pos = icmp sgt i32 %ny_r, 0
  %rz_pos = icmp sgt i32 %nz_r, 0
  %rxy_pos = and i1 %rx_pos, %ry_pos
  %r_pos = and i1 %rxy_pos, %rz_pos
  br i1 %r_pos, label %rg_dims_ok, label %med_reject
rg_dims_ok:
  %nx_r64 = sext i32 %nx_r to i64
  %ny_r64 = sext i32 %ny_r to i64
  %nz_r64 = sext i32 %nz_r to i64
  %rm0 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %nx_r64, i64 %ny_r64)
  %rnv0 = extractvalue { i64, i1 } %rm0, 0
  %rov0 = extractvalue { i64, i1 } %rm0, 1
  %rm1 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %rnv0, i64 %nz_r64)
  %nvox_r64 = extractvalue { i64, i1 } %rm1, 0
  %rov1 = extractvalue { i64, i1 } %rm1, 1
  %rm2 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %nvox_r64, i64 3)
  %nflt_r64 = extractvalue { i64, i1 } %rm2, 0
  %rov2 = extractvalue { i64, i1 } %rm2, 1
  %rm3 = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %nflt_r64, i64 ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64))
  %rbytes = extractvalue { i64, i1 } %rm3, 0
  %rov3 = extractvalue { i64, i1 } %rm3, 1
  %rov01 = or i1 %rov0, %rov1
  %rov23 = or i1 %rov2, %rov3
  %rov = or i1 %rov01, %rov23
  %rbig = icmp sgt i64 %rbytes, 536870912 ; 512 MiB cap
  %rbad = or i1 %rov, %rbig
  br i1 %rbad, label %med_reject, label %rg_fill
rg_fill:
  store i32 %nx_r, ptr %f11, align 4
  store i32 %ny_r, ptr %f12, align 4
  store i32 %nz_r, ptr %f13, align 4

  %saf_r = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_sigma_a, ptr %arr_cnt)
  %sac_r = load i32, ptr %arr_cnt, align 4
  %has_sar = icmp ne ptr %saf_r, null
  %sac_r64 = sext i32 %sac_r to i64
  %cnt_sar = icmp sge i64 %sac_r64, %nflt_r64
  %ok_sar = and i1 %has_sar, %cnt_sar
  br i1 %ok_sar, label %rg_alloc_sa, label %rg_chk_ss
rg_alloc_sa:
  %dst_sar = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %rbytes)
  %sa_ok = icmp ne ptr %dst_sar, null
  br i1 %sa_ok, label %rg_cp_sa_ok, label %rg_chk_ss
rg_cp_sa_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_sar, ptr %saf_r, i64 %rbytes, i1 false)
  store ptr %dst_sar, ptr %f17, align 8
  br label %rg_chk_ss

rg_chk_ss:
  %ssf_r = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_sigma_s, ptr %arr_cnt)
  %ssc_r = load i32, ptr %arr_cnt, align 4
  %has_ssr = icmp ne ptr %ssf_r, null
  %ssc_r64 = sext i32 %ssc_r to i64
  %cnt_ssr = icmp sge i64 %ssc_r64, %nflt_r64
  %ok_ssr = and i1 %has_ssr, %cnt_ssr
  br i1 %ok_ssr, label %rg_alloc_ss, label %rg_chk_le
rg_alloc_ss:
  %dst_ssr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %rbytes)
  %ss_ok = icmp ne ptr %dst_ssr, null
  br i1 %ss_ok, label %rg_cp_ss_ok, label %rg_chk_le
rg_cp_ss_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_ssr, ptr %ssf_r, i64 %rbytes, i1 false)
  store ptr %dst_ssr, ptr %f18, align 8
  br label %rg_chk_le

rg_chk_le:
  %lef_r = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_Le, ptr %arr_cnt)
  %lec_r = load i32, ptr %arr_cnt, align 4
  %has_ler = icmp ne ptr %lef_r, null
  %lec_r64 = sext i32 %lec_r to i64
  %cnt_ler = icmp sge i64 %lec_r64, %nflt_r64
  %ok_ler = and i1 %has_ler, %cnt_ler
  br i1 %ok_ler, label %rg_alloc_le, label %rg_build
rg_alloc_le:
  %dst_ler = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %rbytes)
  %le_ok = icmp ne ptr %dst_ler, null
  br i1 %le_ok, label %rg_cp_le_ok, label %rg_build
rg_cp_le_ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_ler, ptr %lef_r, i64 %rbytes, i1 false)
  store ptr %dst_ler, ptr %f19, align 8
  store i32 1, ptr %f21, align 4
  br label %rg_build

rg_build:
  call void @pbrt_medium_build_majorant(ptr %med)
  br label %reg_med

do_cl:
  store i32 3, ptr %f0, align 4
  ; CloudMedium has no coefficient scale. Bounds3f sorts opposite corners.
  store float 1.0, ptr %f6, align 4
  %pair_c = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %p0_v, 1
  %bounds_c = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %pair_c, %struct.Vec3f %p1_v)
  store %struct.Bounds3f %bounds_c, ptr %f2, align 4
  call void @parse_medium_coefficients(ptr %sc, ptr %pl, ptr %med)
  %sa_c = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_a, %struct.Vec3f %one)
  %ss_c = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_s, %struct.Vec3f %one)
  store %struct.Vec3f %sa_c, ptr %f3, align 4
  store %struct.Vec3f %ss_c, ptr %f4, align 4
  %cd_c = call float @pbrt_pl_get_float(ptr %pl, ptr @k_density, float 1.0)
  %cw_c = call float @pbrt_pl_get_float(ptr %pl, ptr @k_wispiness, float 1.0)
  %cf_c = call float @pbrt_pl_get_float(ptr %pl, ptr @k_frequency, float 5.0)
  store float %cd_c, ptr %f22, align 4
  store float %cw_c, ptr %f23, align 4
  store float %cf_c, ptr %f24, align 4
  br label %reg_med

do_nvdb:
  store i32 4, ptr %f0, align 4
  call void @parse_medium_coefficients(ptr %sc, ptr %pl, ptr %med)
  %sa_nv = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_a, %struct.Vec3f %one)
  %ss_nv = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_sigma_s, %struct.Vec3f %one)
  %le_nv = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_Le, %struct.Vec3f %zero)
  store %struct.Vec3f %sa_nv, ptr %f3, align 4
  store %struct.Vec3f %ss_nv, ptr %f4, align 4
  store %struct.Vec3f %le_nv, ptr %f5, align 4
  %tcut_nv = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tempcutoff, float 0.0)
  %toff_nv = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tempoff, float %tcut_nv)
  %tsc_nv = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tempscale, float 1.0)
  store float %toff_nv, ptr %f9, align 4
  store float %tsc_nv, ptr %f10, align 4
  %fn_nv = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %has_fnnv = icmp ne ptr %fn_nv, null
  br i1 %has_fnnv, label %nv_load, label %nv_chk_le
nv_load:
  %nv_cdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %nv_cd = load ptr, ptr %nv_cdp, align 8
  %nv_full = call ptr @resolve_input(ptr %nv_cd, ptr %fn_nv)
  %nv_fn_null = icmp eq ptr %nv_full, null
  br i1 %nv_fn_null, label %nv_chk_le, label %nv_alloc_dg
nv_alloc_dg:
  %nv_gn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_gridname, ptr @k_density)
  %nv_tn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_tempname, ptr @k_temperature)
  %dg = call ptr @lml_alloc_zero(i64 112)
  %dg_null = icmp eq ptr %dg, null
  br i1 %dg_null, label %nv_free_path, label %nv_read_dg
nv_read_dg:
  %dg_ok = call i32 @pbrt_nanovdb_read_file(ptr %nv_full, ptr %nv_gn, ptr %dg)
  %bdg = icmp ne i32 %dg_ok, 0
  br i1 %bdg, label %nv_dg_ok, label %nv_dg_fail
nv_dg_ok:
  store ptr %dg, ptr %f14, align 8
  %nv_bnd = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %dg)
  store %struct.Bounds3f %nv_bnd, ptr %f2, align 4
  %tg = call ptr @lml_alloc_zero(i64 112)
  %tg_null = icmp eq ptr %tg, null
  br i1 %tg_null, label %nv_free_path, label %nv_read_tg
nv_read_tg:
  %tg_ok = call i32 @pbrt_nanovdb_read_file(ptr %nv_full, ptr %nv_tn, ptr %tg)
  %btg = icmp ne i32 %tg_ok, 0
  br i1 %btg, label %nv_tg_ok, label %nv_tg_fail
nv_tg_ok:
  store ptr %tg, ptr %f15, align 8
  %tg_bnd = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %tg)
  %nv_ubnd = call %struct.Bounds3f @pbrt_bounds3_union_box(%struct.Bounds3f %nv_bnd, %struct.Bounds3f %tg_bnd)
  store %struct.Bounds3f %nv_ubnd, ptr %f2, align 4
  store i32 1, ptr %f21, align 4
  br label %nv_free_path
nv_tg_fail:
  call void @lml_free(ptr %tg)
  br label %nv_free_path
nv_dg_fail:
  call void @lml_free(ptr %dg)
  br label %nv_free_path
nv_free_path:
  call void @lml_free(ptr %nv_full)
  br label %nv_chk_le
nv_chk_le:
  %pLe_nv = call ptr @pbrt_pl_find(ptr %pl, ptr @k_Le)
  %has_lenv = icmp ne ptr %pLe_nv, null
  br i1 %has_lenv, label %nv_set_le, label %nv_build
nv_set_le:
  store i32 1, ptr %f21, align 4
  %temp_grid = load ptr, ptr %f15, align 8
  %thermal = icmp ne ptr %temp_grid, null
  %le_rgb_norm = call float @light_illuminant_scale(ptr %rgb2_cs, float %lsc_v)
  %lsc_nv_n = select i1 %thermal, float %lsc_v, float %le_rgb_norm
  store float %lsc_nv_n, ptr %f7, align 4
  br label %nv_build
nv_build:
  call void @pbrt_medium_build_majorant(ptr %med)
  br label %reg_med

reg_med:
  %mid_new = call i32 @pbrt_scene_add_medium(ptr %sc, ptr %med)
  %mid_ok = icmp sge i32 %mid_new, 0
  br i1 %mid_ok, label %reg_med_put, label %med_reject
reg_med_put:
  %da_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 12
  %dc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 13
  %dk_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 14
  call void @name_table_put(ptr %da_p, ptr %dc_p, ptr %dk_p, ptr %mname, i32 %mid_new)
  ret void
med_reject:
  ret void
}

; ============================================================================
; LightSource Handler (point, spot, distant, infinite)
; ============================================================================

%struct.PbrtEmission = type { ptr, float, float, float, [471 x float] }
declare ptr @pbrt_scene_blackbody(ptr, float)
declare ptr @pbrt_scene_emission_pairs(ptr, ptr, i32, i32)
declare ptr @pbrt_spectrum_cie_xyz_lut() memory(none)
declare <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr, %struct.Vec3f) memory(read)
declare <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr, <4 x float>, <4 x float>) memory(read)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f) memory(read)

; The illuminant's integrated Y differs slightly from the CIE Y integral.
; Divide before applying the power/illuminance multiplier, as in v4.
define internal float @light_illuminant_scale(ptr %cs, float %scale) nounwind memory(read) {
entry:
  %phot = call float @pbrt_colorspace_illuminant_photometric(ptr %cs)
  %valid = fcmp ogt float %phot, 0.0
  %den = select i1 %valid, float %phot, float 1.0
  %result = fdiv float %scale, %den
  ret float %result
}

; ImageInfiniteLight and PortalImageInfiniteLight use the stored texels, even
; when the portal's spectrum was converted to a one-pixel sRGB image.
define internal float @infinite_image_scale(ptr %img, float %scale, float %ev) nounwind {
entry:
  %idp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 5
  %csid = load i32, ptr %idp, align 4
  %cs = call ptr @pbrt_colorspace_for_image(i32 %csid)
  %norm = call float @light_illuminant_scale(ptr %cs, float %scale)
  %target = fcmp ogt float %ev, 0.0
  br i1 %target, label %init, label %base
init:
  %width = load i32, ptr %img, align 4
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %height = load i32, ptr %hp, align 4
  %wf = sitofp i32 %width to float
  %hf = sitofp i32 %height to float
  %lum = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 4, i32 0, i64 3
  br label %rows
rows:
  %y = phi i32 [ 0, %init ], [ %yn, %next_row ]
  %sum = phi double [ 0.0, %init ], [ %row_sum, %next_row ]
  %more_y = icmp slt i32 %y, %height
  br i1 %more_y, label %row, label %finish
row:
  %iy = sitofp i32 %y to float
  %yc = fadd float %iy, 0.5
  %v = fdiv float %yc, %hf
  br label %pixels
pixels:
  %x = phi i32 [ 0, %row ], [ %xn, %next_pixel ]
  %row_sum = phi double [ %sum, %row ], [ %updated, %next_pixel ]
  %more_x = icmp slt i32 %x, %width
  br i1 %more_x, label %pixel, label %next_row
pixel:
  %ix = sitofp i32 %x to float
  %xc = fadd float %ix, 0.5
  %u = fdiv float %xc, %wf
  %uv0 = insertvalue %struct.Vec2f poison, float %u, 0
  %uv = insertvalue %struct.Vec2f %uv0, float %v, 1
  %dir = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv)
  %z = extractvalue %struct.Vec3f %dir, 2
  %up = fcmp ogt float %z, 0.0
  %cos = fpext float %z to double
  br i1 %up, label %channels, label %next_pixel
channels:
  ; v4 widens before the first product and accumulates each channel separately.
  %c = phi i32 [ 0, %pixel ], [ %cn, %channels ]
  %acc = phi double [ %row_sum, %pixel ], [ %added, %channels ]
  %value = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 %c, i32 1)
  %lp = getelementptr float, ptr %lum, i32 %c
  %weight = load float, ptr %lp, align 4
  %vd = fpext float %value to double
  %ld = fpext float %weight to double
  %l = fmul double %vd, %ld
  %contrib = fmul double %l, %cos
  %added = fadd double %acc, %contrib
  %cn = add nuw nsw i32 %c, 1
  %more_c = icmp ult i32 %cn, 3
  br i1 %more_c, label %channels, label %next_pixel
next_pixel:
  %updated = phi double [ %row_sum, %pixel ], [ %added, %channels ]
  %xn = add nuw nsw i32 %x, 1
  br label %pixels
next_row:
  %yn = add nuw nsw i32 %y, 1
  br label %rows
finish:
  %wd = sitofp i32 %width to double
  %hd = sitofp i32 %height to double
  %area = fmul double %wd, %hd
  %solid_angle = fdiv double f0x402921FB60000000, %area
  %illum = fmul double %sum, %solid_angle
  %ke = fptrunc double %illum to float
  %positive = fcmp ogt float %ke, 0.0
  br i1 %positive, label %rescale, label %base
rescale:
  %ratio = fdiv float %ev, %ke
  %scaled = fmul float %norm, %ratio
  ret float %scaled
base:
  ret float %norm
}

; DenselySampledSpectrum tabulates the original input at 360..830 nm.
; Only light and emission callers apply photometric normalization.
define internal ptr @parse_dense_spectrum(ptr %sc, ptr %p) nounwind {
entry:
  %sp_nf = alloca i32, align 4
  %sp_norm = alloca i32, align 4
  %present = icmp ne ptr %p, null
  br i1 %present, label %check, label %fail
check:
  %kind = load i32, ptr %p, align 4
  %bb = icmp eq i32 %kind, 9
  br i1 %bb, label %blackbody, label %check_spec
check_spec:
  %sp = icmp eq i32 %kind, 8
  br i1 %sp, label %spectrum, label %fail
blackbody:
  %np = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %n = load i32, ptr %np, align 4
  %values = load ptr, ptr %fp, align 8
  %enough = icmp sgt i32 %n, 0
  %have = icmp ne ptr %values, null
  %ok = and i1 %enough, %have
  br i1 %ok, label %temperature, label %fail
temperature:
  %t = load float, ptr %values, align 4
  %table_bb = call ptr @pbrt_scene_blackbody(ptr %sc, float %t)
  ret ptr %table_bb
spectrum:
  %ssp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %sval = load ptr, ptr %ssp, align 8
  %is_named = icmp ne ptr %sval, null
  br i1 %is_named, label %spectrum_named, label %spectrum_inline
spectrum_named:
  store i32 0, ptr %sp_nf, align 4
  store i32 0, ptr %sp_norm, align 4
  %npairs = call ptr @pbrt_find_named_spectrum(ptr %sval, ptr %sp_nf, ptr %sp_norm)
  %nf = load i32, ptr %sp_nf, align 4
  %nm_nn = icmp ne ptr %npairs, null
  %nm_ge2 = icmp sge i32 %nf, 2
  %nm_odd = and i32 %nf, 1
  %nm_even = icmp eq i32 %nm_odd, 0
  %nm_ok0 = and i1 %nm_nn, %nm_ge2
  %nm_ok = and i1 %nm_ok0, %nm_even
  br i1 %nm_ok, label %spectrum_named_tab, label %fail
spectrum_named_tab:
  %norm_flag = load i32, ptr %sp_norm, align 4
  %named_mode = add i32 %norm_flag, 1
  %table_nm = call ptr @pbrt_scene_emission_pairs(ptr %sc, ptr %npairs, i32 %nf, i32 %named_mode)
  ret ptr %table_nm
spectrum_inline:
  %snp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %sfp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %sn = load i32, ptr %snp, align 4
  %svals = load ptr, ptr %sfp, align 8
  %in_nn = icmp ne ptr %svals, null
  %in_ge2 = icmp sge i32 %sn, 2
  %in_odd = and i32 %sn, 1
  %in_even = icmp eq i32 %in_odd, 0
  %in_ok0 = and i1 %in_nn, %in_ge2
  %in_ok = and i1 %in_ok0, %in_even
  br i1 %in_ok, label %spectrum_check_l0, label %fail
spectrum_check_l0:
  %l0 = load float, ptr %svals, align 4
  %l0_ok = fcmp oeq float %l0, %l0
  br i1 %l0_ok, label %spectrum_check_inc, label %fail
spectrum_check_inc:
  %idx = phi i32 [ 2, %spectrum_check_l0 ], [ %idx_next, %spectrum_check_step ]
  %prev_l = phi float [ %l0, %spectrum_check_l0 ], [ %cur_l, %spectrum_check_step ]
  %done_chk = icmp sge i32 %idx, %sn
  br i1 %done_chk, label %spectrum_inline_tab, label %spectrum_check_step
spectrum_check_step:
  %idx64 = zext nneg i32 %idx to i64
  %lp = getelementptr float, ptr %svals, i64 %idx64
  %cur_l = load float, ptr %lp, align 4
  %inc_ok = fcmp ogt float %cur_l, %prev_l
  %idx_next = add nuw nsw i32 %idx, 2
  br i1 %inc_ok, label %spectrum_check_inc, label %fail
spectrum_inline_tab:
  %table_in = call ptr @pbrt_scene_emission_pairs(ptr %sc, ptr %svals, i32 %sn, i32 0)
  ret ptr %table_in
fail:
  ret ptr null
}

define internal ptr @medium_spectrum_values(ptr %sc, ptr %pl, ptr %name) nounwind {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %table = call ptr @parse_dense_spectrum(ptr %sc, ptr %p)
  %ok = icmp ne ptr %table, null
  %values = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 4
  %result = select i1 %ok, ptr %values, ptr null
  ret ptr %result
}

; Scene lifetime, as for Le. RGB grid voxels and measured presets are separate.
define internal void @parse_medium_coefficients(ptr %sc, ptr %pl, ptr %med) nounwind {
entry:
  %sa = call ptr @medium_spectrum_values(ptr %sc, ptr %pl, ptr @k_sigma_a)
  %ss = call ptr @medium_spectrum_values(ptr %sc, ptr %pl, ptr @k_sigma_s)
  %ap = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 26
  %sp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 27
  store ptr %sa, ptr %ap, align 8
  store ptr %ss, ptr %sp, align 8
  ret void
}

; A portal without a file stores SpectrumToXYZ(L) in a one-pixel sRGB
; image. Keep signed channels until the radiance lookup so the distribution
; uses the original RGB mean. RGB literals are illuminants in the source space.
define internal %struct.Vec3f @portal_input_rgb(ptr %sc, ptr %pl, ptr %active, %struct.Vec3f %default) nounwind {
entry:
  ; Four-wide evaluation needs one extra lane beyond 830 nm.
  %buffer = alloca [472 x float], align 32
  %srgb = call ptr @pbrt_colorspace_for_image(i32 0)
  %unspecified = icmp eq ptr %active, null
  %space = select i1 %unspecified, ptr %srgb, ptr %active
  %param = call ptr @pbrt_pl_find(ptr %pl, ptr @k_L)
  %missing = icmp eq ptr %param, null
  br i1 %missing, label %source_white, label %check
source_white:
  ; Without L, integrate the active color space's illuminant before
  ; converting to the portal image's sRGB color space.
  %ip = getelementptr %struct.RGBColorSpace, ptr %space, i64 0, i32 6
  %white = load ptr, ptr %ip, align 8
  %ready = icmp ne ptr %white, null
  br i1 %ready, label %integrate, label %fallback
check:
  %kind = load i32, ptr %param, align 4
  %literal = icmp eq i32 %kind, 4
  br i1 %literal, label %illuminant, label %spectral
spectral:
  %table = call ptr @parse_dense_spectrum(ptr %sc, ptr %param)
  %valid = icmp ne ptr %table, null
  %samples = getelementptr %struct.PbrtEmission, ptr %table, i32 0, i32 4
  br i1 %valid, label %integrate, label %fallback
fallback:
  %legacy = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %pl, ptr @k_L, %struct.Vec3f %default)
  ret %struct.Vec3f %legacy
illuminant:
  %rgb = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_L, %struct.Vec3f %default)
  %poly = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %space, %struct.Vec3f %rgb)
  br label %batch
batch:
  %offset = phi i64 [ 0, %illuminant ], [ %step, %batch ]
  %nm = uitofp i64 %offset to float
  %base = insertelement <4 x float> poison, float %nm, i32 0
  %splat = shufflevector <4 x float> %base, <4 x float> poison, <4 x i32> zeroinitializer
  %lambda = fadd <4 x float> %splat, <float 360.0, float 361.0, float 362.0, float 363.0>
  %intensities = call <4 x float> @pbrt_rgb_poly4_illum_eval_in_space(ptr %space, <4 x float> %poly, <4 x float> %lambda)
  %dst = getelementptr float, ptr %buffer, i64 %offset
  store <4 x float> %intensities, ptr %dst, align 16
  %step = add nuw nsw i64 %offset, 4
  %next = icmp ult i64 %step, 471
  br i1 %next, label %batch, label %integrate
integrate:
  %values = phi ptr [ %white, %source_white ], [ %samples, %spectral ], [ %buffer, %batch ]
  %cie = call ptr @pbrt_spectrum_cie_xyz_lut()
  br label %sum
sum:
  %i = phi i64 [ 0, %integrate ], [ %inc, %sum ]
  %xyz = phi <4 x float> [ zeroinitializer, %integrate ], [ %total, %sum ]
  %src = getelementptr float, ptr %values, i64 %i
  %v = load float, ptr %src, align 4
  %v0 = insertelement <4 x float> poison, float %v, i32 0
  %val = shufflevector <4 x float> %v0, <4 x float> poison, <4 x i32> zeroinitializer
  %weights = getelementptr <4 x float>, ptr %cie, i64 %i
  %w = load <4 x float>, ptr %weights, align 16
  %term = fmul <4 x float> %val, %w
  %total = fadd <4 x float> %xyz, %term
  %inc = add nuw nsw i64 %i, 1
  %more = icmp ult i64 %inc, 471
  br i1 %more, label %sum, label %convert
convert:
  %sx = extractelement <4 x float> %total, i32 0
  %sy = extractelement <4 x float> %total, i32 1
  %sz = extractelement <4 x float> %total, i32 2
  %x = fdiv float %sx, f0x42D5B6BB
  %y = fdiv float %sy, f0x42D5B6BB
  %z = fdiv float %sz, f0x42D5B6BB
  %color = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  %mat = getelementptr %struct.RGBColorSpace, ptr %srgb, i32 0, i32 5
  %out = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %mat, %struct.Vec3f %color)
  ret %struct.Vec3f %out
}

; Resolve fixed sources at declaration time. A portal with no image instead
; converts its spectrum to a single RGB texel, as in InfiniteLight::Create.
define internal i1 @parse_emission(ptr %sc, ptr %pl, ptr %name, ptr %cs, float %scale, ptr %rgbp, ptr %scalep, ptr %source, ptr %tag) nounwind {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %present = icmp ne ptr %p, null
  br i1 %present, label %check, label %rgb
check:
  %kind = load i32, ptr %p, align 4
  %bb = icmp eq i32 %kind, 9
  %sp = icmp eq i32 %kind, 8
  %dense = or i1 %bb, %sp
  br i1 %dense, label %sample, label %rgb
sample:
  %table = call ptr @parse_dense_spectrum(ptr %sc, ptr %p)
  %ok = icmp ne ptr %table, null
  br i1 %ok, label %normalize, label %fail
normalize:
  %yp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 2
  %y = load float, ptr %yp, align 4
  %nonzero = fcmp ogt float %y, 0.0
  %ratio = fdiv float %scale, %y
  %effective = select i1 %nonzero, float %ratio, float 0.0
  store float %effective, ptr %scalep, align 4
  store %struct.Vec3f zeroinitializer, ptr %rgbp, align 4
  store ptr %table, ptr %source, align 8
  store i32 2, ptr %tag, align 4
  ret i1 true
rgb:
  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %v = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr %name, %struct.Vec3f %one)
  %space = call ptr @literal_rgb_space(ptr %pl, ptr %name, ptr %cs)
  %norm = call float @light_illuminant_scale(ptr %space, float %scale)
  store float %norm, ptr %scalep, align 4
  store %struct.Vec3f %v, ptr %rgbp, align 4
  store ptr %space, ptr %source, align 8
  store i32 0, ptr %tag, align 4
  ret i1 true
fail:
  ret i1 false
}

; Homogeneous and scalar grids borrow dense spectra from the scene's
; emission cache. RGB sources continue to use the medium's baked polynomial.
define internal void @parse_medium_emission(ptr %sc, ptr %pl, ptr %cs, ptr %med, float %scale) nounwind {
entry:
  %source = alloca ptr, align 8
  %tag = alloca i32, align 4
  %pairs = alloca [4 x float], align 8
  %rgbp = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 5
  %scalep = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %lep = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 19
  %emit = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21
  %param = call ptr @pbrt_pl_find(ptr %pl, ptr @k_Le)
  %present = icmp ne ptr %param, null
  br i1 %present, label %check, label %done
check:
  %kind = load i32, ptr %param, align 4
  %constant = icmp eq i32 %kind, 0
  br i1 %constant, label %scalar, label %spectrum
scalar:
  ; Preserve float Le as a flat spectrum, independent of the RGB illuminant.
  %value = call float @pbrt_pl_get_float(ptr %pl, ptr @k_Le, float 0.0)
  %p1 = getelementptr float, ptr %pairs, i64 1
  %p2 = getelementptr float, ptr %pairs, i64 2
  %p3 = getelementptr float, ptr %pairs, i64 3
  store float 360.0, ptr %pairs, align 4
  store float %value, ptr %p1, align 4
  store float 830.0, ptr %p2, align 4
  store float %value, ptr %p3, align 4
  %flat = call ptr @pbrt_scene_emission_pairs(ptr %sc, ptr %pairs, i32 4, i32 0)
  %ok = icmp ne ptr %flat, null
  br i1 %ok, label %normalize, label %done
normalize:
  %yp = getelementptr %struct.PbrtEmission, ptr %flat, i64 0, i32 2
  %y = load float, ptr %yp, align 4
  %positive = fcmp ogt float %y, 0.0
  br i1 %positive, label %normalize_flat, label %done
normalize_flat:
  %norm = fdiv float %scale, %y
  store float %norm, ptr %scalep, align 4
  br label %table
spectrum:
  %parsed = call i1 @parse_emission(ptr %sc, ptr %pl, ptr @k_Le, ptr %cs, float %scale, ptr %rgbp, ptr %scalep, ptr %source, ptr %tag)
  br i1 %parsed, label %resolved, label %done
resolved:
  %type = load i32, ptr %tag, align 4
  %src = load ptr, ptr %source, align 8
  %dense = icmp eq i32 %type, 2
  br i1 %dense, label %table, label %rgb
table:
  %t = phi ptr [ %flat, %normalize_flat ], [ %src, %resolved ]
  %values = getelementptr %struct.PbrtEmission, ptr %t, i64 0, i32 4
  store ptr %values, ptr %lep, align 8
  %effective = load float, ptr %scalep, align 4
  %active = fcmp ogt float %effective, 0.0
  br i1 %active, label %enable, label %done
rgb:
  %v = load %struct.Vec3f, ptr %rgbp, align 4
  %r = extractvalue %struct.Vec3f %v, 0
  %g = extractvalue %struct.Vec3f %v, 1
  %b = extractvalue %struct.Vec3f %v, 2
  %rg = call float @llvm.maxnum.f32(float %r, float %g)
  %max = call float @llvm.maxnum.f32(float %rg, float %b)
  %any = fcmp ogt float %max, 0.0
  br i1 %any, label %enable, label %black
black:
  ; A black spectrum has no photometric normalization.
  store float %scale, ptr %scalep, align 4
  br label %done
enable:
  store i32 1, ptr %emit, align 4
  br label %done
done:
  ret void
}

; Build the frame before applying the scene transform. SpotLight::Create
; uses the inverse of its rounded frame, DistantLight::Create its columns.
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
define internal void @oriented_light_transform(ptr %ctm, %struct.Vec3f %from, %struct.Vec3f %to, ptr %out, i1 %distant) nounwind {
entry:
  %orient = alloca %struct.Transform, align 32
  %shift = alloca %struct.Transform, align 32
  %local = alloca %struct.Transform, align 32
  %a = select i1 %distant, %struct.Vec3f %from, %struct.Vec3f %to
  %b = select i1 %distant, %struct.Vec3f %to, %struct.Vec3f %from
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %b)
  %d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv)
  %len2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  %valid = fcmp ogt float %len2, 0.0
  %fallback = select i1 %distant, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }
  %dir = select i1 %valid, %struct.Vec3f %d, %struct.Vec3f %fallback
  %basis = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %dir)
  %x = extractvalue %struct.Frame %basis, 0
  %y = extractvalue %struct.Frame %basis, 1
  %z = extractvalue %struct.Frame %basis, 2
  call void @pbrt_xform_identity(ptr %orient)
  %inv = getelementptr %struct.Transform, ptr %orient, i64 0, i32 1
  %row1 = getelementptr <4 x float>, ptr %inv, i64 1
  %row2 = getelementptr <4 x float>, ptr %inv, i64 2
  store %struct.Vec3f %x, ptr %inv, align 4
  store %struct.Vec3f %y, ptr %row1, align 4
  store %struct.Vec3f %z, ptr %row2, align 4
  br i1 %distant, label %parallel, label %spot
parallel:
  call void @pbrt_mat4_transpose(ptr %inv, ptr %orient)
  %invertible = call i32 @pbrt_mat4_invert(ptr %orient, ptr %inv)
  call void @pbrt_scene_compose(ptr %ctm, ptr %orient, ptr %out)
  ret void
spot:
  %ok = call i32 @pbrt_mat4_invert(ptr %inv, ptr %orient)
  call void @pbrt_xform_translate(%struct.Vec3f %from, ptr %shift)
  call void @pbrt_scene_compose(ptr %shift, ptr %orient, ptr %local)
  call void @pbrt_scene_compose(ptr %ctm, ptr %local, ptr %out)
  ret void
}

define internal i1 @handle_light(ptr %ctx, ptr %ltype, ptr %pl) nounwind {
entry:
  %ctm = alloca %struct.Transform, align 16
  %mapped_light_xf = alloca %struct.Transform, align 16
  %lt = alloca %struct.PbrtLight, align 16
  %arr_cnt = alloca i32, align 4
  %sc = load ptr, ptr %ctx, align 8
  %st = call ptr @cur_state(ptr %ctx)
  %current = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 0
  call void @render_object_transform(ptr %ctx, ptr %current, ptr %ctm)
  %ctm_m = getelementptr %struct.Transform, ptr %ctm, i64 0, i32 0
  %omp = getelementptr %struct.PbrtGfxState, ptr %st, i64 0, i32 8
  %omed = load i32, ptr %omp, align 4

  %lszp = getelementptr %struct.PbrtLight, ptr null, i64 1
  %lsz = ptrtoint ptr %lszp to i64
  call void @llvm.memset.p0.i64(ptr %lt, i8 0, i64 %lsz, i1 false)
  %rgb_state = call ptr @cur_state(ptr %ctx)
  %rgb_csp = getelementptr %struct.PbrtGfxState, ptr %rgb_state, i64 0, i32 9
  %rgb_cs = load ptr, ptr %rgb_csp, align 8
  %input_space = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 18

  %f0 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 8
  %f10 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 11

  call void @llvm.memcpy.p0.p0.i64(ptr %f1, ptr %ctm, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  store i32 -1, ptr %f8, align 4
  store i32 %omed, ptr %f10, align 4

  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %zero = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %z1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %sc_in = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)

  %is_pt = call i32 @lml_str_eq(ptr %ltype, ptr @k_point)
  %bpt = icmp ne i32 %is_pt, 0
  br i1 %bpt, label %do_point, label %chk_spot

do_point:
  store i32 0, ptr %f0, align 4
  %fr_pt = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_from, %struct.Vec3f %zero)
  %pos_pt = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %fr_pt)
  store %struct.Vec3f %pos_pt, ptr %f4, align 4
  %pt_pwr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_power, float -1.0)
  %pt_hp = fcmp ogt float %pt_pwr, 0.0
  %pt_pf = fdiv float %pt_pwr, f0x41490FDB
  %pt_sc_f = select i1 %pt_hp, float %pt_pf, float 1.0
  br label %add_I

chk_spot:
  %is_sp = call i32 @lml_str_eq(ptr %ltype, ptr @k_spot)
  %bsp = icmp ne i32 %is_sp, 0
  br i1 %bsp, label %do_spot, label %chk_dist

do_spot:
  store i32 1, ptr %f0, align 4
  %fr_sp = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_from, %struct.Vec3f %zero)
  %to_sp = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_to, %struct.Vec3f %z1)
  call void @oriented_light_transform(ptr %ctm, %struct.Vec3f %fr_sp, %struct.Vec3f %to_sp, ptr %f1, i1 false)
  %pw_fr = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %f1, %struct.Vec3f %zero)
  %axis_sp = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %f1, %struct.Vec3f %z1)
  %dir_sp = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %axis_sp)
  %ca_deg = call float @pbrt_pl_get_float(ptr %pl, ptr @k_coneangle, float 30.0)
  %cd_deg = call float @pbrt_pl_get_float(ptr %pl, ptr @k_conedelta, float 5.0)
  %cf_start = fsub float %ca_deg, %cd_deg
  %cf_deg = call float @llvm.maxnum.f32(float 0.0, float %cf_start)
  %ca_rad = fmul float %ca_deg, f0x3C8EFA35
  %cf_rad = fmul float %cf_deg, f0x3C8EFA35
  %cos_tot = call float @pbrt_cpu_cosf(float %ca_rad)
  %cos_fal = call float @pbrt_cpu_cosf(float %cf_rad)
  store %struct.Vec3f %pw_fr, ptr %f4, align 4
  store %struct.Vec3f %dir_sp, ptr %f5, align 4
  store float %cos_tot, ptr %f6, align 4
  store float %cos_fal, ptr %f7, align 4
  %sp_pwr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_power, float -1.0)
  %sp_hp = fcmp ogt float %sp_pwr, 0.0
  %sp_t0 = fsub float 1.0, %cos_fal
  %sp_t1 = fsub float %cos_fal, %cos_tot
  %sp_t2.mul = fmul float 0.5, %sp_t1
  %sp_t2 = fadd float %sp_t0, %sp_t2.mul
  %sp_ke = fmul float f0x40C90FDB, %sp_t2 ; 2*Pi * (...)
  %sp_ke_ok = fcmp ogt float %sp_ke, 0.0
  %sp_do = and i1 %sp_hp, %sp_ke_ok
  %sp_rat = fdiv float %sp_pwr, %sp_ke
  %sp_sc_f = select i1 %sp_do, float %sp_rat, float 1.0
  br label %add_I

chk_dist:
  %is_di = call i32 @lml_str_eq(ptr %ltype, ptr @k_distant)
  %bdi = icmp ne i32 %is_di, 0
  br i1 %bdi, label %do_dist, label %chk_proj

do_dist:
  store i32 2, ptr %f0, align 4
  %fr_di = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_from, %struct.Vec3f %zero)
  %to_di = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_to, %struct.Vec3f %z1)
  call void @oriented_light_transform(ptr %ctm, %struct.Vec3f %fr_di, %struct.Vec3f %to_di, ptr %f1, i1 true)
  %wi_d0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %f1, %struct.Vec3f %z1)
  %wi_d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi_d0)
  store %struct.Vec3f %wi_d, ptr %f4, align 4
  %di_ev = call float @pbrt_pl_get_float(ptr %pl, ptr @k_illuminance, float -1.0)
  %di_he = fcmp ogt float %di_ev, 0.0
  %di_sc_f = select i1 %di_he, float %di_ev, float 1.0
  br label %add_L

chk_proj:
  %is_pr = call i32 @lml_str_eq(ptr %ltype, ptr @k_projection)
  %bpr = icmp ne i32 %is_pr, 0
  br i1 %bpr, label %do_proj, label %chk_gonio

do_proj:
  %fn_pr0 = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %pr_null0 = icmp eq ptr %fn_pr0, null
  br i1 %pr_null0, label %pr_try_map, label %pr_got_fn
pr_try_map:
  %fn_pr1 = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_mapname, ptr null)
  br label %pr_got_fn
pr_got_fn:
  %fn_pr = phi ptr [ %fn_pr0, %do_proj ], [ %fn_pr1, %pr_try_map ]
  %has_fnpr = icmp ne ptr %fn_pr, null
  br i1 %has_fnpr, label %pr_load, label %done
pr_load:
  %pr_cdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %pr_cd = load ptr, ptr %pr_cdp, align 8
  %pr_full = call ptr @resolve_input(ptr %pr_cd, ptr %fn_pr)
  %pr_fn_n = icmp eq ptr %pr_full, null
  br i1 %pr_fn_n, label %done, label %pr_alloc
pr_alloc:
  %img_pr = call ptr @lml_alloc_zero(i64 40)
  %pr_oom = icmp eq ptr %img_pr, null
  br i1 %pr_oom, label %pr_free_fn, label %pr_read
pr_free_fn:
  call void @lml_free(ptr %pr_full)
  ret i1 true
pr_read:
  %prok = call i32 @pbrt_image_read(ptr %pr_full, ptr %img_pr)
  call void @lml_free(ptr %pr_full)
  %ok_pr = icmp ne i32 %prok, 0
  br i1 %ok_pr, label %pr_store, label %pr_fail
pr_store:
  %pr_csid_p = getelementptr %struct.PbrtImage, ptr %img_pr, i64 0, i32 5
  %pr_csid = load i32, ptr %pr_csid_p, align 4
  %pr_cs = call ptr @pbrt_colorspace_for_image(i32 %pr_csid)
  %pr_norm = call float @light_illuminant_scale(ptr %pr_cs, float %sc_in)
  %iid_pr = call i32 @pbrt_scene_add_image(ptr %sc, ptr %img_pr)
  %fov_pr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_fov, float 90.0)
  %hfov_r = fmul float %fov_pr, f0x3C0EFA35 ; * pi / 360
  %thf_pr = call float @pbrt_cpu_tanf(float %hfov_r)
  %pr_wp = getelementptr %struct.PbrtImage, ptr %img_pr, i64 0, i32 0
  %pr_hp = getelementptr %struct.PbrtImage, ptr %img_pr, i64 0, i32 1
  %pr_w = load i32, ptr %pr_wp, align 4
  %pr_h = load i32, ptr %pr_hp, align 4
  %pr_wf = sitofp i32 %pr_w to float
  %pr_hf = sitofp i32 %pr_h to float
  %pr_hpos = icmp sgt i32 %pr_h, 0
  %pr_asp0 = fdiv float %pr_wf, %pr_hf
  %pr_asp = select i1 %pr_hpos, float %pr_asp0, float 1.0
  %pr_pwr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_power, float -1.0)
  %pr_hpw = fcmp ogt float %pr_pwr, 0.0
  %pr_wh_ok = and i1 %pr_hpos, %pr_hpw
  %pr_wpos = icmp sgt i32 %pr_w, 0
  %pr_do_pw = and i1 %pr_wh_ok, %pr_wpos
  br i1 %pr_do_pw, label %pr_pwr_init, label %pr_fin
pr_pwr_init:
  %pr_ly0p = getelementptr %struct.RGBColorSpace, ptr %pr_cs, i64 0, i32 4, i32 0, i64 3
  %pr_ly1p = getelementptr %struct.RGBColorSpace, ptr %pr_cs, i64 0, i32 4, i32 0, i64 4
  %pr_ly2p = getelementptr %struct.RGBColorSpace, ptr %pr_cs, i64 0, i32 4, i32 0, i64 5
  %pr_ly0 = load float, ptr %pr_ly0p, align 4
  %pr_ly1 = load float, ptr %pr_ly1p, align 4
  %pr_ly2 = load float, ptr %pr_ly2p, align 4
  %pr_gt1 = fcmp ogt float %pr_asp, 1.0
  %pr_inva = fdiv float 1.0, %pr_asp
  %pr_am = select i1 %pr_gt1, float %pr_asp, float %pr_inva
  %pr_th2 = fmul float %thf_pr, %thf_pr
  %pr_A0 = fmul float 4.0, %pr_th2
  %pr_A = fmul float %pr_A0, %pr_am
  br label %pr_py
pr_py:
  %pry = phi i32 [ 0, %pr_pwr_init ], [ %pry1, %pr_py_n ]
  %pr_sy = phi float [ 0.0, %pr_pwr_init ], [ %pr_sx, %pr_py_n ]
  %pry_d = icmp sge i32 %pry, %pr_h
  br i1 %pry_d, label %pr_pwr_done, label %pr_px_init
pr_px_init:
  br label %pr_px
pr_px:
  %prx = phi i32 [ 0, %pr_px_init ], [ %prx1, %pr_px_b ]
  %pr_sx = phi float [ %pr_sy, %pr_px_init ], [ %pr_sx1, %pr_px_b ]
  %prx_d = icmp sge i32 %prx, %pr_w
  br i1 %prx_d, label %pr_py_n, label %pr_px_b
pr_px_b:
  %pr_dw = call float @pbrt_projection_jacobian(i32 %prx, i32 %pry, i32 %pr_w, i32 %pr_h, float %thf_pr, float %pr_asp)
  %pr_c0 = call float @pbrt_image_get_channel(ptr %img_pr, i32 %prx, i32 %pry, i32 0, i32 1)
  %pr_c1 = call float @pbrt_image_get_channel(ptr %img_pr, i32 %prx, i32 %pry, i32 1, i32 1)
  %pr_c2 = call float @pbrt_image_get_channel(ptr %img_pr, i32 %prx, i32 %pry, i32 2, i32 1)
  %pr_l0 = fmul float %pr_c0, %pr_ly0
  %pr_r0 = fmul float %pr_l0, %pr_dw
  %pr_sr = fadd float %pr_sx, %pr_r0
  %pr_l1 = fmul float %pr_c1, %pr_ly1
  %pr_g0 = fmul float %pr_l1, %pr_dw
  %pr_sg = fadd float %pr_sr, %pr_g0
  %pr_l2 = fmul float %pr_c2, %pr_ly2
  %pr_b0 = fmul float %pr_l2, %pr_dw
  %pr_sx1 = fadd float %pr_sg, %pr_b0
  %prx1 = add i32 %prx, 1
  br label %pr_px
pr_py_n:
  %pry1 = add i32 %pry, 1
  br label %pr_py
pr_pwr_done:
  %pr_w64 = zext i32 %pr_w to i64
  %pr_h64 = zext i32 %pr_h to i64
  %pr_n = mul i64 %pr_w64, %pr_h64
  %pr_npix = uitofp i64 %pr_n to float
  %pr_weighted = fmul float %pr_A, %pr_sy
  %pr_ke = fdiv float %pr_weighted, %pr_npix
  %pr_ke_ok = fcmp ogt float %pr_ke, 0.0
  %pr_rat = fdiv float %pr_pwr, %pr_ke
  %pr_sc_p = fmul float %pr_norm, %pr_rat
  %pr_sc_d = select i1 %pr_ke_ok, float %pr_sc_p, float %pr_norm
  br label %pr_fin
pr_fin:
  %pr_sc_fin = phi float [ %pr_norm, %pr_store ], [ %pr_sc_d, %pr_pwr_done ]
  call void @pbrt_xform_scale(float 1.0, float -1.0, float 1.0, ptr %mapped_light_xf)
  call void @pbrt_xform_mul(ptr %ctm, ptr %mapped_light_xf, ptr %f1)
  %pos_pr = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %zero)
  store i32 6, ptr %f0, align 4
  store %struct.Vec3f %one, ptr %f2, align 4
  store float %pr_sc_fin, ptr %f3, align 4
  store %struct.Vec3f %pos_pr, ptr %f4, align 4
  store float %thf_pr, ptr %f6, align 4
  store float %pr_asp, ptr %f7, align 4
  store ptr %img_pr, ptr %f11, align 8
  %lid_pr = call i32 @pbrt_scene_add_light(ptr %sc, ptr %lt)
  ret i1 true
pr_fail:
  call void @lml_free(ptr %img_pr)
  ret i1 true

chk_gonio:
  %is_gn = call i32 @lml_str_eq(ptr %ltype, ptr @k_goniometric)
  %bgn = icmp ne i32 %is_gn, 0
  br i1 %bgn, label %do_gonio, label %chk_inf

do_gonio:
  ; Put the map's Y/Z swap in both transforms for SampleLi, SampleLe and PDF_Le.
  call void @pbrt_xform_identity(ptr %mapped_light_xf)
  %gn_0_1 = getelementptr %struct.Transform, ptr %mapped_light_xf, i64 0, i32 0, i32 0, i64 1
  store <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>, ptr %gn_0_1, align 16
  %gn_0_2 = getelementptr %struct.Transform, ptr %mapped_light_xf, i64 0, i32 0, i32 0, i64 2
  store <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>, ptr %gn_0_2, align 16
  %gn_1_1 = getelementptr %struct.Transform, ptr %mapped_light_xf, i64 0, i32 1, i32 0, i64 1
  store <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>, ptr %gn_1_1, align 16
  %gn_1_2 = getelementptr %struct.Transform, ptr %mapped_light_xf, i64 0, i32 1, i32 0, i64 2
  store <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>, ptr %gn_1_2, align 16
  call void @pbrt_xform_mul(ptr %ctm, ptr %mapped_light_xf, ptr %f1)
  store i32 7, ptr %f0, align 4
  %pos_gn = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ctm_m, %struct.Vec3f %zero)
  store %struct.Vec3f %pos_gn, ptr %f4, align 4
  %fn_gn0 = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %gn_null0 = icmp eq ptr %fn_gn0, null
  br i1 %gn_null0, label %gn_try_map, label %gn_got_fn
gn_try_map:
  %fn_gn1 = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_mapname, ptr null)
  br label %gn_got_fn
gn_got_fn:
  %fn_gn = phi ptr [ %fn_gn0, %do_gonio ], [ %fn_gn1, %gn_try_map ]
  %has_fngn = icmp ne ptr %fn_gn, null
  br i1 %has_fngn, label %gn_load, label %gn_add
gn_load:
  %gn_cdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %gn_cd = load ptr, ptr %gn_cdp, align 8
  %gn_full = call ptr @resolve_input(ptr %gn_cd, ptr %fn_gn)
  %gn_fn_n = icmp eq ptr %gn_full, null
  br i1 %gn_fn_n, label %gn_add, label %gn_alloc
gn_alloc:
  %img_gn = call ptr @lml_alloc_zero(i64 40)
  %gn_oom = icmp eq ptr %img_gn, null
  br i1 %gn_oom, label %gn_free_fn, label %gn_read
gn_free_fn:
  call void @lml_free(ptr %gn_full)
  br label %gn_add
gn_read:
  %gnok = call i32 @pbrt_image_read(ptr %gn_full, ptr %img_gn)
  call void @lml_free(ptr %gn_full)
  %ok_gn = icmp ne i32 %gnok, 0
  br i1 %ok_gn, label %gn_keep, label %gn_free_img
gn_keep:
  call void @pbrt_goniometric_map(ptr %img_gn)
  %iid_gn = call i32 @pbrt_scene_add_image(ptr %sc, ptr %img_gn)
  store ptr %img_gn, ptr %f11, align 8
  br label %gn_add
gn_free_img:
  call void @lml_free(ptr %img_gn)
  br label %gn_add
gn_add:
  %gn_pwr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_power, float -1.0)
  %gn_hpw = fcmp ogt float %gn_pwr, 0.0
  br i1 %gn_hpw, label %gn_calc_pw, label %gn_no_pw
gn_calc_pw:
  %gn_im = load ptr, ptr %f11, align 8
  %gn_him = icmp ne ptr %gn_im, null
  br i1 %gn_him, label %gn_pw_img, label %gn_pw_const
gn_pw_const:
  %gn_sc_c = fdiv float %gn_pwr, f0x41490FDB
  br label %gn_pw_fin
gn_pw_img:
  %gn_wp = getelementptr %struct.PbrtImage, ptr %gn_im, i64 0, i32 0
  %gn_hp = getelementptr %struct.PbrtImage, ptr %gn_im, i64 0, i32 1
  %gn_w = load i32, ptr %gn_wp, align 4
  %gn_h = load i32, ptr %gn_hp, align 4
  %gn_wf = sitofp i32 %gn_w to float
  %gn_hf = sitofp i32 %gn_h to float
  br label %gn_py
gn_py:
  %gny = phi i32 [ 0, %gn_pw_img ], [ %gny1, %gn_py_n ]
  %gn_sy = phi float [ 0.0, %gn_pw_img ], [ %gn_sx, %gn_py_n ]
  %gny_d = icmp sge i32 %gny, %gn_h
  br i1 %gny_d, label %gn_pw_done, label %gn_px
gn_px:
  %gnx = phi i32 [ 0, %gn_py ], [ %gnx1, %gn_px_n ]
  %gn_sx = phi float [ %gn_sy, %gn_py ], [ %gn_sx1, %gn_px_n ]
  %gnx_d = icmp sge i32 %gnx, %gn_w
  br i1 %gnx_d, label %gn_py_n, label %gn_px_b
gn_px_b:
  %gn_yv = call float @pbrt_image_get_channel(ptr %gn_im, i32 %gnx, i32 %gny, i32 0, i32 1)
  br label %gn_px_n
gn_px_n:
  %gn_sx1 = fadd float %gn_sx, %gn_yv
  %gnx1 = add i32 %gnx, 1
  br label %gn_px
gn_py_n:
  %gny1 = add i32 %gny, 1
  br label %gn_py
gn_pw_done:
  %gn_npix = fmul float %gn_wf, %gn_hf
  %gn_integral = fmul float f0x41490FDB, %gn_sy
  %gn_ke = fdiv float %gn_integral, %gn_npix
  %gn_ke_ok = fcmp ogt float %gn_ke, 0.0
  %gn_rat = fdiv float %gn_pwr, %gn_ke
  %gn_sc_id = select i1 %gn_ke_ok, float %gn_rat, float 1.0
  br label %gn_pw_fin
gn_pw_fin:
  %gn_sc_f = phi float [ %gn_sc_c, %gn_pw_const ], [ %gn_sc_id, %gn_pw_done ]
  br label %add_I
gn_no_pw:
  br label %add_I

chk_inf:
  %is_in = call i32 @lml_str_eq(ptr %ltype, ptr @k_infinite)
  %bin = icmp ne i32 %is_in, 0
  br i1 %bin, label %do_inf, label %done

do_inf:
  %fn_inf = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %has_fn = icmp ne ptr %fn_inf, null
  br i1 %has_fn, label %do_img_inf, label %do_unif_inf

do_img_inf:
  %cdir_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %cdir = load ptr, ptr %cdir_p, align 8
  %full = call ptr @resolve_input(ptr %cdir, ptr %fn_inf)
  %inf_fn_n = icmp eq ptr %full, null
  br i1 %inf_fn_n, label %done, label %inf_alloc
inf_alloc:
  %img_p = call ptr @lml_alloc_zero(i64 40)
  %inf_oom = icmp eq ptr %img_p, null
  br i1 %inf_oom, label %inf_free_fn, label %inf_read
inf_free_fn:
  call void @lml_free(ptr %full)
  ret i1 true
inf_read:
  %iok = call i32 @pbrt_image_read(ptr %full, ptr %img_p)
  call void @lml_free(ptr %full)
  %ok_i = icmp ne i32 %iok, 0
  br i1 %ok_i, label %store_img_inf, label %fail_img_inf
store_img_inf:
  ; Preserve source texels for the sampling distribution and RGBIlluminantSpectrum.
  %iid = call i32 @pbrt_scene_add_image(ptr %sc, ptr %img_p)
  store %struct.Vec3f %one, ptr %f2, align 4
  store ptr %img_p, ptr %f11, align 8
  %inf_ev = call float @pbrt_pl_get_float(ptr %pl, ptr @k_illuminance, float -1.0)
  %inf_scale = call float @infinite_image_scale(ptr %img_p, float %sc_in, float %inf_ev)
  store float %inf_scale, ptr %f3, align 4
  %ptl_f_im = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_portal, ptr %arr_cnt)
  %ptl_c = load i32, ptr %arr_cnt, align 4
  %has_ptl = icmp ne ptr %ptl_f_im, null
  %cnt_ptl = icmp sge i32 %ptl_c, 12
  %ok_ptl = and i1 %has_ptl, %cnt_ptl
  br i1 %ok_ptl, label %set_ptl, label %inf_std
set_ptl:
  %ptl_f = phi ptr [ %ptl_f_im, %store_img_inf ], [ %ptl_f_ui, %unif_ptl_ok ]
  %ptl_wfr = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 71
  %ptl_rfw_m = getelementptr %struct.Transform, ptr %ptl_wfr, i64 0, i32 1
  %ptl_buf = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([4 x %struct.Vec3f], ptr null, i32 1) to i64))
  %ptl_oom = icmp eq ptr %ptl_buf, null
  br i1 %ptl_oom, label %inf_std, label %ptl_loop
ptl_loop:
  %pk = phi i32 [ 0, %set_ptl ], [ %pk1, %ptl_loop ]
  %pk64 = sext i32 %pk to i64
  %po = mul i64 %pk64, 3
  %pp_in = getelementptr float, ptr %ptl_f, i64 %po
  ; Portal vertices in pbrt-v4 are world-space coordinates transformed by renderFromWorld
  %pv_w = load %struct.Vec3f, ptr %pp_in, align 4
  %pp_out = getelementptr %struct.Vec3f, ptr %ptl_buf, i64 %pk64
  %pv_r = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %ptl_rfw_m, %struct.Vec3f %pv_w)
  store %struct.Vec3f %pv_r, ptr %pp_out, align 4
  %pk1 = add i32 %pk, 1
  %pmore = icmp slt i32 %pk1, 4
  br i1 %pmore, label %ptl_loop, label %ptl_done
ptl_done:
  %f13_ptl = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 13
  store ptr %ptl_buf, ptr %f13_ptl, align 8
  store i32 8, ptr %f0, align 4 ; PortalImageInfinite
  %lid_ptl = call i32 @pbrt_scene_add_light(ptr %sc, ptr %lt)
  ret i1 true
inf_std:
  store i32 5, ptr %f0, align 4 ; ImageInfinite
  %lid_ii = call i32 @pbrt_scene_add_light(ptr %sc, ptr %lt)
  ret i1 true
fail_img_inf:
  call void @lml_free(ptr %img_p)
  ret i1 true

do_unif_inf:
  %ui_ev = call float @pbrt_pl_get_float(ptr %pl, ptr @k_illuminance, float -1.0)
  ; If "point3 portal" is specified without filename, build a 1x1 Float image matching pbrt-v4 lights.cpp:1571-1592
  %ptl_f_ui = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_portal, ptr %arr_cnt)
  %ptl_c_ui = load i32, ptr %arr_cnt, align 4
  %has_ptl_ui = icmp ne ptr %ptl_f_ui, null
  %cnt_ptl_ui = icmp sge i32 %ptl_c_ui, 12
  %ok_ptl_ui = and i1 %has_ptl_ui, %cnt_ptl_ui
  br i1 %ok_ptl_ui, label %unif_ptl_alloc, label %unif_std
unif_ptl_alloc:
  %img_up = call ptr @lml_alloc_zero(i64 40)
  %up_oom = icmp eq ptr %img_up, null
  br i1 %up_oom, label %unif_std, label %unif_ptl_init
unif_ptl_init:
  %up_ok = call i32 @pbrt_image_init(ptr %img_up, i32 1, i32 1, i32 3, i32 2, i32 0)
  %up_good = icmp ne i32 %up_ok, 0
  br i1 %up_good, label %unif_ptl_ok, label %unif_ptl_fail
unif_ptl_fail:
  call void @lml_free(ptr %img_up)
  br label %unif_std
unif_ptl_ok:
  %L_ptl = call %struct.Vec3f @portal_input_rgb(ptr %sc, ptr %pl, ptr %rgb_cs, %struct.Vec3f %one)
  store ptr null, ptr %input_space, align 8
  %ur = extractvalue %struct.Vec3f %L_ptl, 0
  %ug = extractvalue %struct.Vec3f %L_ptl, 1
  %ub = extractvalue %struct.Vec3f %L_ptl, 2
  call void @pbrt_image_set_channel(ptr %img_up, i32 0, i32 0, i32 0, float %ur)
  call void @pbrt_image_set_channel(ptr %img_up, i32 0, i32 0, i32 1, float %ug)
  call void @pbrt_image_set_channel(ptr %img_up, i32 0, i32 0, i32 2, float %ub)
  %iid_up = call i32 @pbrt_scene_add_image(ptr %sc, ptr %img_up)
  store %struct.Vec3f %L_ptl, ptr %f2, align 4
  %up_sc_e = call float @infinite_image_scale(ptr %img_up, float %sc_in, float %ui_ev)
  store float %up_sc_e, ptr %f3, align 4
  store ptr %img_up, ptr %f11, align 8
  br label %set_ptl
unif_std:
  %ui_he = fcmp ogt float %ui_ev, 0.0
  %ui_ev_sc = fdiv float %ui_ev, f0x40490FDB
  %ui_sc_f = select i1 %ui_he, float %ui_ev_sc, float 1.0
  store i32 4, ptr %f0, align 4 ; UniformInfinite
  br label %add_L

add_I:
  %sc_I = phi float [ %pt_sc_f, %do_point ], [ %sp_sc_f, %do_spot ], [ %gn_sc_f, %gn_pw_fin ], [ 1.0, %gn_no_pw ]
  br label %fixed
add_L:
  %sc_L = phi float [ %di_sc_f, %do_dist ], [ %ui_sc_f, %unif_std ]
  br label %fixed
fixed:
  %key = phi ptr [ @k_L, %add_L ], [ @k_I, %add_I ]
  %sc_fix = phi float [ %sc_L, %add_L ], [ %sc_I, %add_I ]
  %tag = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 17
  %ready = call i1 @parse_emission(ptr %sc, ptr %pl, ptr %key, ptr %rgb_cs, float %sc_in, ptr %f2, ptr %f3, ptr %input_space, ptr %tag)
  br i1 %ready, label %add, label %fail
add:
  %normalized = load float, ptr %f3, align 4
  %power_scale = fmul float %normalized, %sc_fix
  store float %power_scale, ptr %f3, align 4
  %lid = call i32 @pbrt_scene_add_light(ptr %sc, ptr %lt)
  %ok = icmp sge i32 %lid, 0
  ret i1 %ok
fail:
  ret i1 false
done:
  ret i1 true
}

; ============================================================================
; Texture Handler (constant, imagemap, procedural 2..11, ptex=12)
; ============================================================================

define internal void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr %name, %struct.Vec3f %def, ptr %out_tid, ptr %out_rgb) nounwind {
entry:
  %ta_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %tc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %ta = load ptr, ptr %ta_p, align 8
  %tc = load i32, ptr %tc_p, align 4
  %tn = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr %name)
  %named_tid = call i32 @name_table_find(ptr %ta, i32 %tc, ptr %tn)
  %sc = load ptr, ptr %ctx, align 8
  %tid = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr %name, i32 %named_tid)
  %rgb = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr %name, %struct.Vec3f %def)
  store i32 %tid, ptr %out_tid, align 4
  store %struct.Vec3f %rgb, ptr %out_rgb, align 4
  ret void
}

define internal void @parse_tex_or_rgb2(ptr %ctx, ptr %pl, ptr %n1, ptr %n2, %struct.Vec3f %def, ptr %out_tid, ptr %out_rgb) nounwind {
entry:
  %p1 = call ptr @pbrt_pl_find(ptr %pl, ptr %n1)
  %has1 = icmp ne ptr %p1, null
  %nm = select i1 %has1, ptr %n1, ptr %n2
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr %nm, %struct.Vec3f %def, ptr %out_tid, ptr %out_rgb)
  ret void
}

; Each image declaration owns its mapping. Only the decoded MIPMap is shared.
; UV mappings use the scale and offset in the texture itself, with no allocation.
define internal i32 @mapping_kind(ptr %pl) nounwind {
entry:
  %name = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_mapping, ptr null)
  %specified = icmp ne ptr %name, null
  br i1 %specified, label %identify, label %uv
identify:
  %sph = call i32 @lml_str_eq(ptr %name, ptr @k_spherical)
  %cyl = call i32 @lml_str_eq(ptr %name, ptr @k_cylindrical)
  %pln = call i32 @lml_str_eq(ptr %name, ptr @k_planar)
  %c = icmp ne i32 %cyl, 0
  %p = icmp ne i32 %pln, 0
  %type = select i1 %c, i32 2, i32 %sph
  %kind = select i1 %p, i32 3, i32 %type
  ret i32 %kind
uv:
  ret i32 0
}

define internal void @init_mapping(ptr %pl, ptr captures(none) %m, i32 %kind) nounwind {
entry:
  %p = icmp eq i32 %kind, 3
  %tag = getelementptr %struct.ImageMapping, ptr %m, i64 0, i32 3
  store i32 %kind, ptr %tag, align 4
  br i1 %p, label %planar, label %done
planar:
  %vs = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_v1, %struct.Vec3f { float 1.0, float 0.0, float 0.0 })
  %vt = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_v2, %struct.Vec3f { float 0.0, float 1.0, float 0.0 })
  %sp = getelementptr %struct.ImageMapping, ptr %m, i64 0, i32 1
  %tp = getelementptr %struct.ImageMapping, ptr %m, i64 0, i32 2
  store %struct.Vec3f %vs, ptr %sp, align 4
  store %struct.Vec3f %vt, ptr %tp, align 4
  br label %done
done:
  ret void
}

define internal ptr @parse_image_mapping(ptr %ctx, ptr %pl, ptr %state, ptr %render_from_texture) nounwind {
entry:
  %kind = call i32 @mapping_kind(ptr %pl)
  %mapped = icmp ne i32 %kind, 0
  br i1 %mapped, label %allocate, label %uv
allocate:
  %m = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.ImageMapping, ptr null, i32 1) to i64))
  %oom = icmp eq ptr %m, null
  br i1 %oom, label %uv, label %init
init:
  %world_from_texture = getelementptr %struct.PbrtGfxState, ptr %state, i64 0, i32 0
  call void @render_object_transform(ptr %ctx, ptr %world_from_texture, ptr %render_from_texture)
  %inverse = getelementptr %struct.Transform, ptr %render_from_texture, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %m, ptr %inverse, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  call void @init_mapping(ptr %pl, ptr %m, i32 %kind)
  ret ptr %m
uv:
  ret ptr null
}

define internal void @handle_texture(ptr %ctx, ptr %tname, ptr %ttype, ptr %tclass, ptr %pl) nounwind {
entry:
  %render_from_texture = alloca %struct.Transform, align 16
  %tex = alloca %struct.PbrtTexture, align 8
  %sc = load ptr, ptr %ctx, align 8
  %tszp = getelementptr %struct.PbrtTexture, ptr null, i64 1
  %tsz = ptrtoint ptr %tszp to i64
  call void @llvm.memset.p0.i64(ptr %tex, i8 0, i64 %tsz, i1 false)
  %rgb_state = call ptr @cur_state(ptr %ctx)
  %rgb_csp = getelementptr %struct.PbrtGfxState, ptr %rgb_state, i64 0, i32 9
  %rgb_cs = load ptr, ptr %rgb_csp, align 8
  %input_space = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 9
  store ptr %rgb_cs, ptr %input_space, align 4

  %f0 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 8

  %us = call float @pbrt_pl_get_float(ptr %pl, ptr @k_uscale, float 1.0)
  %vs = call float @pbrt_pl_get_float(ptr %pl, ptr @k_vscale, float 1.0)
  %ud = call float @pbrt_pl_get_float(ptr %pl, ptr @k_udelta, float 0.0)
  %vd = call float @pbrt_pl_get_float(ptr %pl, ptr @k_vdelta, float 0.0)
  store float %us, ptr %f3, align 4
  store float %vs, ptr %f4, align 4
  store float %ud, ptr %f5, align 4
  store float %vd, ptr %f6, align 4

  %one_t = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %zero_t = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)

  %is_im = call i32 @lml_str_eq(ptr %tclass, ptr @k_imagemap)
  %bim = icmp ne i32 %is_im, 0
  br i1 %bim, label %do_im, label %chk_ptex

chk_ptex:
  %is_ptx = call i32 @lml_str_eq(ptr %tclass, ptr @k_ptex)
  %bptx = icmp ne i32 %is_ptx, 0
  br i1 %bptx, label %do_ptex, label %chk_proc

do_ptex:
  %fn_ptx = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %no_fnptx = icmp eq ptr %fn_ptx, null
  br i1 %no_fnptx, label %do_const, label %load_ptex
load_ptex:
  %ptx_cdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %ptx_cd = load ptr, ptr %ptx_cdp, align 8
  %ptx_full = call ptr @resolve_input(ptr %ptx_cd, ptr %fn_ptx)
  %ptx_fn_n = icmp eq ptr %ptx_full, null
  br i1 %ptx_fn_n, label %do_const, label %ptex_alloc
ptex_alloc:
  %ptx_obj = call ptr @lml_alloc_zero(i64 112)
  %ptx_oom = icmp eq ptr %ptx_obj, null
  br i1 %ptx_oom, label %ptex_free_fn, label %ptex_open
ptex_free_fn:
  call void @lml_free(ptr %ptx_full)
  br label %do_const
ptex_open:
  %ptx_ok = call i32 @pbrt_ptex_open(ptr %ptx_full, ptr %ptx_obj)
  call void @lml_free(ptr %ptx_full)
  %ok_ptx = icmp ne i32 %ptx_ok, 0
  br i1 %ok_ptx, label %store_ptex, label %fail_ptex
store_ptex:
  store ptr null, ptr %input_space, align 8 ; Ptex RGB
  store i32 12, ptr %f0, align 4
  store ptr %ptx_obj, ptr %f8, align 8
  br label %reg_tex
fail_ptex:
  call void @lml_free(ptr %ptx_obj)
  br label %do_const

chk_proc:
  %e_bil = call i32 @lml_str_eq(ptr %tclass, ptr @k_bilerp)
  %e_chk = call i32 @lml_str_eq(ptr %tclass, ptr @k_checkerboard)
  %e_scl = call i32 @lml_str_eq(ptr %tclass, ptr @k_scale)
  %e_mix = call i32 @lml_str_eq(ptr %tclass, ptr @k_mix)
  %e_fbm = call i32 @lml_str_eq(ptr %tclass, ptr @k_fbm)
  %e_wrk = call i32 @lml_str_eq(ptr %tclass, ptr @k_wrinkled)
  %e_wnd = call i32 @lml_str_eq(ptr %tclass, ptr @k_windy)
  %e_mrb = call i32 @lml_str_eq(ptr %tclass, ptr @k_marble)
  %e_dot = call i32 @lml_str_eq(ptr %tclass, ptr @k_dots)
  %e_dmx = call i32 @lml_str_eq(ptr %tclass, ptr @k_directionmix)
  %bbil = icmp ne i32 %e_bil, 0
  %bchk = icmp ne i32 %e_chk, 0
  %bscl = icmp ne i32 %e_scl, 0
  %bmix = icmp ne i32 %e_mix, 0
  %bfbm = icmp ne i32 %e_fbm, 0
  %bwrk = icmp ne i32 %e_wrk, 0
  %bwnd = icmp ne i32 %e_wnd, 0
  %bmrb = icmp ne i32 %e_mrb, 0
  %bdot = icmp ne i32 %e_dot, 0
  %bdmx = icmp ne i32 %e_dmx, 0
  %pk2 = select i1 %bbil, i32 2, i32 0
  %pk3 = select i1 %bchk, i32 3, i32 %pk2
  %pk4 = select i1 %bscl, i32 4, i32 %pk3
  %pk5 = select i1 %bmix, i32 5, i32 %pk4
  %pk6 = select i1 %bfbm, i32 6, i32 %pk5
  %pk7 = select i1 %bwrk, i32 7, i32 %pk6
  %pk8 = select i1 %bwnd, i32 8, i32 %pk7
  %pk9 = select i1 %bmrb, i32 9, i32 %pk8
  %pk10 = select i1 %bdot, i32 10, i32 %pk9
  %pk = select i1 %bdmx, i32 11, i32 %pk10
  %is_proc = icmp sge i32 %pk, 2
  br i1 %is_proc, label %do_proc, label %do_const

do_proc:
  %pdsz_p = getelementptr %struct.PbrtProcTexData, ptr null, i64 1
  %pdsz = ptrtoint ptr %pdsz_p to i64
  %pd = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %pdsz)
  %pd_oom = icmp eq ptr %pd, null
  br i1 %pd_oom, label %do_const, label %proc_init
proc_init:
  ; Retain the transform at declaration, not the CTM at the shaded shape.
  %texture_from_render = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 12
  %world_from_texture = getelementptr %struct.PbrtGfxState, ptr %rgb_state, i64 0, i32 0
  call void @render_object_transform(ptr %ctx, ptr %world_from_texture, ptr %render_from_texture)
  %texture_inverse = getelementptr %struct.Transform, ptr %render_from_texture, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %texture_from_render, ptr %texture_inverse, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  %has_grid = or i1 %bbil, %bchk
  %has_2d = or i1 %has_grid, %bdot
  br i1 %has_2d, label %proc_mapping, label %proc_fields
proc_mapping:
  %map_kind = call i32 @mapping_kind(ptr %pl)
  call void @init_mapping(ptr %pl, ptr %texture_from_render, i32 %map_kind)
  br label %proc_fields
proc_fields:
  %pd0 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 0
  %pd1 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 1
  %pd2 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 2
  %pd3 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 3
  %pd4 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 4
  %pd5 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 5
  %pd6 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 6
  %pd7 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 7
  %pd8 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 8
  %pd9 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 9
  %pd10 = getelementptr %struct.PbrtProcTexData, ptr %pd, i64 0, i32 10
  store i32 -1, ptr %pd0, align 4
  store i32 -1, ptr %pd1, align 4
  store i32 -1, ptr %pd2, align 4
  store i32 %pk, ptr %f0, align 4
  store ptr %pd, ptr %f8, align 8
  switch i32 %pk, label %reg_tex [
    i32 2, label %pt_bilerp
    i32 3, label %pt_checker
    i32 4, label %pt_scale
    i32 5, label %pt_mix
    i32 6, label %pt_fbm
    i32 7, label %pt_fbm
    i32 8, label %reg_tex
    i32 9, label %pt_marble
    i32 10, label %pt_dots
    i32 11, label %pt_dirmix
  ]

pt_bilerp:
  ; Bilerp uses the four integer slots for spectra in v00, v01, v10, v11 order.
  %curve00 = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr @k_v00, i32 -1)
  store i32 %curve00, ptr %pd0, align 4
  %curve01 = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr @k_v01, i32 -1)
  store i32 %curve01, ptr %pd1, align 4
  %curve10 = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr @k_v10, i32 -1)
  store i32 %curve10, ptr %pd2, align 4
  %curve11 = call i32 @spectrum_texture(ptr %sc, ptr %pl, ptr @k_v11, i32 -1)
  store i32 %curve11, ptr %pd3, align 4
  %bv00 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_v00, %struct.Vec3f %zero_t)
  %bv01 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_v01, %struct.Vec3f %one_t)
  %bv10 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_v10, %struct.Vec3f %zero_t)
  %bv11 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_v11, %struct.Vec3f %one_t)
  store %struct.Vec3f %bv00, ptr %pd4, align 4
  store %struct.Vec3f %bv01, ptr %pd5, align 4
  store %struct.Vec3f %bv10, ptr %pd6, align 4
  store %struct.Vec3f %bv11, ptr %pd7, align 4
  br label %reg_tex

pt_checker:
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_tex1, %struct.Vec3f %one_t, ptr %pd0, ptr %pd4)
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_tex2, %struct.Vec3f %zero_t, ptr %pd1, ptr %pd5)
  %cdim = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_dimension, i32 2)
  store i32 %cdim, ptr %pd3, align 4
  br label %reg_tex

pt_scale:
  call void @parse_tex_or_rgb2(ptr %ctx, ptr %pl, ptr @k_tex, ptr @k_tex1, %struct.Vec3f %one_t, ptr %pd0, ptr %pd4)
  call void @parse_tex_or_rgb2(ptr %ctx, ptr %pl, ptr @k_scale, ptr @k_tex2, %struct.Vec3f %one_t, ptr %pd1, ptr %pd5)
  %scale_float = call i32 @lml_str_eq(ptr %ttype, ptr @k_float)
  %scalar = icmp ne i32 %scale_float, 0
  br i1 %scalar, label %scale_alpha, label %reg_tex
scale_alpha:
  ; Never turn a product that only evaluates to zero into a constant.
  %a_id = load i32, ptr %pd0, align 4
  %b_id = load i32, ptr %pd1, align 4
  %a_default = load float, ptr %pd4, align 4
  %b_default = load float, ptr %pd5, align 4
  %a_class = call i32 @alpha_constant_class(ptr %sc, i32 %a_id, float %a_default)
  %b_class = call i32 @alpha_constant_class(ptr %sc, i32 %b_id, float %b_default)
  %a_one = icmp eq i32 %a_class, 8
  %b_one = icmp eq i32 %b_class, 8
  %right_identity = select i1 %b_one, i32 %a_class, i32 0
  %alias = select i1 %a_one, i32 %b_class, i32 %right_identity
  store i32 %alias, ptr %pd3, align 4
  br label %reg_tex

pt_mix:
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_tex1, %struct.Vec3f %zero_t, ptr %pd0, ptr %pd4)
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_tex2, %struct.Vec3f %one_t, ptr %pd1, ptr %pd5)
  %mta_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %mtc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %mta = load ptr, ptr %mta_p, align 8
  %mtc = load i32, ptr %mtc_p, align 4
  %mtn = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_amount)
  %mtid = call i32 @name_table_find(ptr %mta, i32 %mtc, ptr %mtn)
  %mamt = call float @pbrt_pl_get_float(ptr %pl, ptr @k_amount, float 0.5)
  store i32 %mtid, ptr %pd2, align 4
  store float %mamt, ptr %pd8, align 4
  br label %reg_tex

pt_fbm:
  %foct = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_octaves, i32 8)
  %fom = call float @pbrt_pl_get_float(ptr %pl, ptr @k_roughness, float 0.5)
  store i32 %foct, ptr %pd3, align 4
  store float %fom, ptr %pd8, align 4
  br label %reg_tex

pt_marble:
  %moct = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_octaves, i32 8)
  %mom = call float @pbrt_pl_get_float(ptr %pl, ptr @k_roughness, float 0.5)
  %msc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)
  %mvar = call float @pbrt_pl_get_float(ptr %pl, ptr @k_variation, float f0x3E4CCCCD)
  store i32 %moct, ptr %pd3, align 4
  store float %mom, ptr %pd8, align 4
  store float %msc, ptr %pd9, align 4
  store float %mvar, ptr %pd10, align 4
  br label %reg_tex

pt_dots:
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_inside, %struct.Vec3f %one_t, ptr %pd0, ptr %pd4)
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_outside, %struct.Vec3f %zero_t, ptr %pd1, ptr %pd5)
  br label %reg_tex

pt_dirmix:
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_tex1, %struct.Vec3f %zero_t, ptr %pd0, ptr %pd4)
  call void @parse_tex_or_rgb(ptr %ctx, ptr %pl, ptr @k_tex2, %struct.Vec3f %one_t, ptr %pd1, ptr %pd5)
  %def_dir = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %dm_d0 = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_dir, %struct.Vec3f %def_dir)
  %ctm_dm_m = getelementptr %struct.Transform, ptr %render_from_texture, i64 0, i32 0
  %dm_d1 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %ctm_dm_m, %struct.Vec3f %dm_d0)
  %dm_d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dm_d1)
  store %struct.Vec3f %dm_d, ptr %pd6, align 4
  br label %reg_tex

do_const:
  %v_param = call ptr @pbrt_pl_find(ptr %pl, ptr @k_value)
  %v_curve = call ptr @new_spectrum_curve(ptr %v_param, i32 0, ptr null)
  %v_spectral = icmp ne ptr %v_curve, null
  %v_kind = select i1 %v_spectral, i32 13, i32 0
  store i32 %v_kind, ptr %f0, align 4
  store ptr %v_curve, ptr %f8, align 8
  %v_cs = call ptr @literal_rgb_space(ptr %pl, ptr @k_value, ptr %rgb_cs)
  store ptr %v_cs, ptr %input_space, align 8
  %v_c = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_value, %struct.Vec3f %one_t)
  store %struct.Vec3f %v_c, ptr %f2, align 4
  br label %reg_tex

do_im:
  %fn = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %no_fn = icmp eq ptr %fn, null
  br i1 %no_fn, label %do_const, label %load_im

load_im:
  %cdir_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %cdir = load ptr, ptr %cdir_p, align 8
  %full = call ptr @resolve_input(ptr %cdir, ptr %fn)
  %im_fn_n = icmp eq ptr %full, null
  br i1 %im_fn_n, label %do_const, label %im_parse_opts

im_parse_opts:
  ; Determine wrap mode matching lib/io/image.ll: 0=Black, 1=Clamp, 2=Repeat (default)
  %ws = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_wrap, ptr null)
  %has_ws = icmp ne ptr %ws, null
  br i1 %has_ws, label %chk_w_blk, label %wrap_done
chk_w_blk:
  %w_blk = call i32 @lml_str_eq(ptr %ws, ptr @k_black)
  %bw_b = icmp ne i32 %w_blk, 0
  br i1 %bw_b, label %wrap_done, label %chk_w_cl
chk_w_cl:
  %w_cl = call i32 @lml_str_eq(ptr %ws, ptr @k_clamp)
  %bw_c = icmp ne i32 %w_cl, 0
  %wm_c = select i1 %bw_c, i32 1, i32 2
  br label %wrap_done
wrap_done:
  %wrap = phi i32 [ 2, %im_parse_opts ], [ 0, %chk_w_blk ], [ %wm_c, %chk_w_cl ]

  ; Filter mode: 0=Point, 1=Bilinear, 2=Trilinear, 3=EWA (default 1=Bilinear)
  %fs = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filter, ptr null)
  %has_fs = icmp ne ptr %fs, null
  br i1 %has_fs, label %chk_f_ewa, label %flt_done
chk_f_ewa:
  %f_ewa = call i32 @lml_str_eq(ptr %fs, ptr @k_ewa)
  %bf_e = icmp ne i32 %f_ewa, 0
  br i1 %bf_e, label %flt_done, label %chk_f_tri
chk_f_tri:
  %f_tri = call i32 @lml_str_eq(ptr %fs, ptr @k_trilinear)
  %bf_t = icmp ne i32 %f_tri, 0
  br i1 %bf_t, label %flt_done, label %chk_f_pt
chk_f_pt:
  %f_pt = call i32 @lml_str_eq(ptr %fs, ptr @k_point)
  %bf_p = icmp ne i32 %f_pt, 0
  %fm_p = select i1 %bf_p, i32 0, i32 1
  br label %flt_done
flt_done:
  %fmode = phi i32 [ 1, %wrap_done ], [ 3, %chk_f_ewa ], [ 2, %chk_f_tri ], [ %fm_p, %chk_f_pt ]
  %max_an = call float @pbrt_pl_get_float(ptr %pl, ptr @k_maxanisotropy, float 8.0)

  ; Store fallback constant value in case deferred decode is skipped or fails
  %im_fb = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr @k_value, %struct.Vec3f %one_t)
  store %struct.Vec3f %im_fb, ptr %f2, align 4

  ; Keep custom gamma in the deferred image cache key.
  %enc_s = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_encoding, ptr null)
  %has_enc = icmp ne ptr %enc_s, null
  br i1 %has_enc, label %chk_enc_lin, label %enc_done
chk_enc_lin:
  %e_lin = call i32 @lml_str_eq_ascii_icase(ptr %enc_s, ptr @k_linear)
  %e_is_lin = icmp ne i32 %e_lin, 0
  %e_lin_i = zext i1 %e_is_lin to i32
  br label %enc_done
enc_done:
  %mip_flags = phi i32 [ 0, %flt_done ], [ %e_lin_i, %chk_enc_lin ]
  %mip_gamma = call float @pbrt_texture_gamma(ptr %enc_s)

  ; Check MIPMap deduplication cache before queueing deferred image decode
  %cached_mm = call ptr @mip_cache_find(ptr %ctx, ptr %full, i32 %wrap, i32 %fmode, float %max_an, i32 %mip_flags, float %mip_gamma)
  %cache_hit = icmp ne ptr %cached_mm, null
  br i1 %cache_hit, label %im_cache_hit, label %load_im_go

im_cache_hit:
  call void @lml_free(ptr %full)
  store ptr null, ptr %input_space, align 8 ; decoded linear sRGB
  store i32 1, ptr %f0, align 4 ; ImageMap
  store i32 1, ptr %f1, align 4 ; is_shared = 1
  store ptr %cached_mm, ptr %f7, align 8
  br label %im_chk_scale

load_im_go:
  ; Reserve 24-byte zeroed PbrtMIPMap slot; live images decode & build MIPMaps in parallel post-parse
  %mm = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.PbrtMIPMap, ptr null, i64 1) to i64))
  %mm_oom = icmp eq ptr %mm, null
  br i1 %mm_oom, label %im_oom, label %im_enqueue
im_oom:
  call void @lml_free(ptr %full)
  br label %do_const
im_enqueue:
  %put_ok = call i32 @mip_cache_put(ptr %ctx, ptr %full, i32 %wrap, i32 %fmode, float %max_an, ptr %mm, i32 %mip_flags, float %mip_gamma)
  call void @lml_free(ptr %full)
  %put_good = icmp ne i32 %put_ok, 0
  br i1 %put_good, label %mm_store, label %im_put_fail
im_put_fail:
  call void @lml_free(ptr %mm)
  br label %do_const
mm_store:
  store ptr null, ptr %input_space, align 8 ; decoded linear sRGB
  store i32 1, ptr %f0, align 4 ; ImageMap
  store i32 0, ptr %f1, align 4 ; is_shared = 0 (owner)
  store ptr %mm, ptr %f7, align 8
  br label %im_chk_scale

im_chk_scale:
  %image_map = call ptr @parse_image_mapping(ptr %ctx, ptr %pl, ptr %rgb_state, ptr %render_from_texture)
  store ptr %image_map, ptr %f8, align 8
  ; Keep both options local to this declaration of the shared mipmap.
  %im_sc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_scale, float 1.0)
  %im_has_sc = fcmp one float %im_sc, 1.0
  %im_inv = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_invert, i32 0)
  %im_inverted = icmp ne i32 %im_inv, 0
  %im_adjust = or i1 %im_has_sc, %im_inverted
  br i1 %im_adjust, label %im_wrap_scale, label %reg_tex

im_wrap_scale:
  %inner_tid = call i32 @pbrt_scene_add_texture(ptr %sc, ptr %tex)
  %in_ok = icmp sge i32 %inner_tid, 0
  br i1 %in_ok, label %im_alloc_pd, label %reg_tex

im_alloc_pd:
  %sc_pdszp = getelementptr %struct.PbrtProcTexData, ptr null, i64 1
  %sc_pdsz = ptrtoint ptr %sc_pdszp to i64
  %sc_pd = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sc_pdsz)
  %sc_oom = icmp eq ptr %sc_pd, null
  br i1 %sc_oom, label %im_bind_inner, label %im_fill_scale

im_bind_inner:
  %ta_pi = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %tc_pi = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %tk_pi = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 8
  call void @name_table_put(ptr %ta_pi, ptr %tc_pi, ptr %tk_pi, ptr %tname, i32 %inner_tid)
  ret void

im_fill_scale:
  %sp0 = getelementptr %struct.PbrtProcTexData, ptr %sc_pd, i64 0, i32 0
  %sp1 = getelementptr %struct.PbrtProcTexData, ptr %sc_pd, i64 0, i32 1
  %sp2 = getelementptr %struct.PbrtProcTexData, ptr %sc_pd, i64 0, i32 2
  %sp3 = getelementptr %struct.PbrtProcTexData, ptr %sc_pd, i64 0, i32 3
  %sp4 = getelementptr %struct.PbrtProcTexData, ptr %sc_pd, i64 0, i32 4
  %sp5 = getelementptr %struct.PbrtProcTexData, ptr %sc_pd, i64 0, i32 5
  store i32 %inner_tid, ptr %sp0, align 4
  store i32 -1, ptr %sp1, align 4
  store i32 -1, ptr %sp2, align 4
  ; Mark the image's own RGB operation (bit 1) and optional inversion (bit 0).
  ; An explicit scale texture leaves this field zero.
  %im_options = select i1 %im_inverted, i32 3, i32 2
  store i32 %im_options, ptr %sp3, align 4
  store %struct.Vec3f %one_t, ptr %sp4, align 4
  %sc_v3 = call %struct.Vec3f @pbrt_vec3_make(float %im_sc, float %im_sc, float %im_sc)
  store %struct.Vec3f %sc_v3, ptr %sp5, align 4
  store i32 4, ptr %f0, align 4 ; Scale procedural wrapper
  store i32 0, ptr %f1, align 4
  store %struct.Vec3f %sc_v3, ptr %f2, align 4
  store float 1.0, ptr %f3, align 4
  store float 1.0, ptr %f4, align 4
  store float 0.0, ptr %f5, align 4
  store float 0.0, ptr %f6, align 4
  store ptr null, ptr %f7, align 8
  store ptr %sc_pd, ptr %f8, align 8
  br label %reg_tex

reg_tex:
  %tid = call i32 @pbrt_scene_add_texture(ptr %sc, ptr %tex)
  %tx_failed = icmp slt i32 %tid, 0
  %tx_kind = load i32, ptr %f0, align 4
  %tx_spectral = icmp eq i32 %tx_kind, 13
  %tx_release = and i1 %tx_failed, %tx_spectral
  br i1 %tx_release, label %free_curve, label %register_name
free_curve:
  %orphan = load ptr, ptr %f8, align 8
  call void @lml_free(ptr %orphan)
  br label %register_name
register_name:
  %ta_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %tc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %tk_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 8
  call void @name_table_put(ptr %ta_p, ptr %tc_p, ptr %tk_p, ptr %tname, i32 %tid)
  ret void
}

; ============================================================================
; Recursive File Stream Parser
; ============================================================================

; Try the scene directory before cwd, without collapsing links or '..'.
; Drive-qualified paths use the existing Windows search rules.
define internal ptr @resolve_input(ptr %dir, ptr %raw) nounwind {
entry:
  %path = call ptr @pbrt_path_join_alloc(ptr %dir, ptr %raw)
  %valid = icmp ne ptr %path, null
  br i1 %valid, label %probe, label %done
probe:
  %exists = call i32 @lml_fs_exists(ptr %path)
  %native_drive = call i32 @lml_path_is_absolute(ptr @drive_path)
  %keep = or i32 %exists, %native_drive
  %found = icmp ne i32 %keep, 0
  br i1 %found, label %done, label %fallback
fallback:
  %cwd = call i32 @lml_fs_exists(ptr %raw)
  %second = icmp ne i32 %cwd, 0
  br i1 %second, label %use_raw, label %done
use_raw:
  call void @lml_free(ptr %path)
  %dup = call ptr @pbrt_strdup(ptr %raw)
  ret ptr %dup
done:
  ret ptr %path
}

declare void @pbrt_pl_read_spectrum(ptr, ptr, ptr, i64) nounwind

; Preserve built-in names. All other spectral strings are file references,
; including names without a suffix. Prefer the top-level scene directory.
define internal void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena) nounwind {
entry:
  %length = alloca i64, align 8
  call void @pbrt_pl_parse_arena(ptr %lex, ptr %pl, ptr %arena)
  %np = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 1
  %n = load i32, ptr %np, align 4
  %arr = load ptr, ptr %pl, align 8
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %step ]
  %more = icmp slt i32 %i, %n
  br i1 %more, label %check, label %done
check:
  %p = getelementptr %struct.PbrtParam, ptr %arr, i32 %i
  %type = load i32, ptr %p, align 4
  %spectrum = icmp eq i32 %type, 8
  br i1 %spectrum, label %string, label %step
string:
  %sp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %name = load ptr, ptr %sp, align 8
  %named = icmp ne ptr %name, null
  br i1 %named, label %lookup, label %step
lookup:
  %id = call i32 @pbrt_find_named_spectrum_id(ptr %name)
  %file = icmp slt i32 %id, 0
  br i1 %file, label %resolve, label %step
resolve:
  %sc = load ptr, ptr %ctx, align 8
  %rootp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 8
  %root = load ptr, ptr %rootp, align 8
  %primary = call ptr @resolve_input(ptr %root, ptr %name)
  %have = icmp ne ptr %primary, null
  br i1 %have, label %exists, label %step
exists:
  %found = call i32 @lml_fs_exists(ptr %primary)
  %ok = icmp ne i32 %found, 0
  br i1 %ok, label %read, label %included
included:
  call void @lml_free(ptr %primary)
  %localp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %local = load ptr, ptr %localp, align 8
  %fallback = call ptr @pbrt_path_join_alloc(ptr %local, ptr %name)
  %valid = icmp ne ptr %fallback, null
  br i1 %valid, label %read, label %step
read:
  %path = phi ptr [ %primary, %exists ], [ %fallback, %included ]
  %data = call ptr @pbrt_read_entire_file(ptr %path, ptr %length)
  call void @lml_free(ptr %path)
  %loaded = icmp ne ptr %data, null
  br i1 %loaded, label %convert, label %step
convert:
  %len = load i64, ptr %length, align 8
  call void @pbrt_pl_read_spectrum(ptr %p, ptr %arena, ptr %data, i64 %len)
  call void @lml_free(ptr %data)
  br label %step
step:
  %next = add nuw nsw i32 %i, 1
  br label %loop
done:
  ret void
}

; Normalize for recursive Include checks, preserving '..' after a symlink.
define internal ptr @normalize_path(ptr %p) nounwind {
entry:
  %info = alloca { i32, i32, i64, i64 }, align 8
  %len32 = call i32 @lml_str_len(ptr %p)
  %len = sext i32 %len32 to i64
  %alloc_sz = add i64 %len, 2
  %out = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %alloc_sz)
  %oom = icmp eq ptr %out, null
  br i1 %oom, label %ret_null, label %init
ret_null:
  ret ptr null
init:
  %c0 = load i8, ptr %p, align 1
  %is_abs = icmp eq i8 %c0, 47 ; '/'
  br i1 %is_abs, label %init_abs, label %seg_loop
init_abs:
  store i8 47, ptr %out, align 1
  br label %seg_loop

seg_loop:
  %i = phi i64 [ 0, %init ], [ 1, %init_abs ], [ %i_skip, %skip_sl ], [ %seg_e, %seg_done ]
  %olen = phi i64 [ 0, %init ], [ 1, %init_abs ], [ %olen, %skip_sl ], [ %olen_n, %seg_done ]
  %at_end = icmp sge i64 %i, %len
  br i1 %at_end, label %finish, label %chk_sl
chk_sl:
  %cp = getelementptr i8, ptr %p, i64 %i
  %ch = load i8, ptr %cp, align 1
  %is_sl = icmp eq i8 %ch, 47
  br i1 %is_sl, label %skip_sl, label %scan_seg
skip_sl:
  %i_skip = add i64 %i, 1
  br label %seg_loop

scan_seg:
  %j = phi i64 [ %i, %chk_sl ], [ %j1, %scan_step ]
  %j_end = icmp sge i64 %j, %len
  br i1 %j_end, label %got_seg, label %scan_chk
scan_chk:
  %jp = getelementptr i8, ptr %p, i64 %j
  %jc = load i8, ptr %jp, align 1
  %j_sl = icmp eq i8 %jc, 47
  br i1 %j_sl, label %got_seg, label %scan_step
scan_step:
  %j1 = add i64 %j, 1
  br label %scan_seg

got_seg:
  %seg_e = phi i64 [ %j, %scan_seg ], [ %j, %scan_chk ]
  %seg_len = sub i64 %seg_e, %i
  %is_len1 = icmp eq i64 %seg_len, 1
  br i1 %is_len1, label %chk_dot, label %chk_len2
chk_dot:
  %is_d1 = icmp eq i8 %ch, 46 ; '.'
  br i1 %is_d1, label %seg_skip, label %append_seg
chk_len2:
  %is_len2 = icmp eq i64 %seg_len, 2
  br i1 %is_len2, label %chk_dotdot, label %append_seg
chk_dotdot:
  %d0_eq = icmp eq i8 %ch, 46
  %p_i1 = add i64 %i, 1
  %p1p = getelementptr i8, ptr %p, i64 %p_i1
  %c1 = load i8, ptr %p1p, align 1
  %d1_eq = icmp eq i8 %c1, 46
  %is_dd = and i1 %d0_eq, %d1_eq
  br i1 %is_dd, label %handle_dd, label %append_seg

handle_dd:
  %min_len = select i1 %is_abs, i64 1, i64 0
  %has_prev = icmp sgt i64 %olen, %min_len
  br i1 %has_prev, label %find_prev, label %dd_empty
find_prev:
  %k = phi i64 [ %olen, %handle_dd ], [ %km1, %find_prev_step ]
  %k_gt = icmp sgt i64 %k, %min_len
  br i1 %k_gt, label %find_prev_chk, label %got_prev
find_prev_chk:
  %km1 = sub i64 %k, 1
  %kp = getelementptr i8, ptr %out, i64 %km1
  %kc = load i8, ptr %kp, align 1
  %k_sl = icmp eq i8 %kc, 47
  br i1 %k_sl, label %got_prev, label %find_prev_step
find_prev_step:
  br label %find_prev
got_prev:
  %prev_s = phi i64 [ %k, %find_prev ], [ %k, %find_prev_chk ]
  %prev_len = sub i64 %olen, %prev_s
  %prev_is2 = icmp eq i64 %prev_len, 2
  br i1 %prev_is2, label %chk_prev_dd, label %do_pop
chk_prev_dd:
  %ps0p = getelementptr i8, ptr %out, i64 %prev_s
  %ps1i = add i64 %prev_s, 1
  %ps1p = getelementptr i8, ptr %out, i64 %ps1i
  %ps0 = load i8, ptr %ps0p, align 1
  %ps1 = load i8, ptr %ps1p, align 1
  %pdd0 = icmp eq i8 %ps0, 46
  %pdd1 = icmp eq i8 %ps1, 46
  %prev_is_dd = and i1 %pdd0, %pdd1
  br i1 %prev_is_dd, label %append_seg, label %do_pop
do_pop:
  %win = call i32 @lml_path_is_absolute(ptr @drive_path)
  %native = icmp ne i32 %win, 0
  br i1 %native, label %pop, label %check_link
check_link:
  %tail = getelementptr i8, ptr %out, i64 %olen
  store i8 0, ptr %tail, align 1
  %rc = call i32 @lml_fs_stat(ptr %out, i32 0, ptr %info, ptr null)
  %known = icmp eq i32 %rc, 1
  br i1 %known, label %kind, label %append_seg
kind:
  %type = load i32, ptr %info, align 8
  %directory = icmp eq i32 %type, 2
  br i1 %directory, label %pop, label %append_seg
pop:
  %trim_sl = icmp sgt i64 %prev_s, %min_len
  %pop_m1 = sub i64 %prev_s, 1
  %olen_pop = select i1 %trim_sl, i64 %pop_m1, i64 %prev_s
  br label %seg_done
dd_empty:
  br i1 %is_abs, label %seg_skip, label %append_seg

append_seg:
  %need_sep0 = icmp sgt i64 %olen, 0
  br i1 %need_sep0, label %chk_last_sl, label %do_copy_seg
chk_last_sl:
  %ol_m1 = sub i64 %olen, 1
  %last_p = getelementptr i8, ptr %out, i64 %ol_m1
  %last_c = load i8, ptr %last_p, align 1
  %not_sl = icmp ne i8 %last_c, 47
  br i1 %not_sl, label %put_sep, label %do_copy_seg
put_sep:
  %sep_p = getelementptr i8, ptr %out, i64 %olen
  store i8 47, ptr %sep_p, align 1
  %olen_s = add i64 %olen, 1
  br label %do_copy_seg
do_copy_seg:
  %olen_c = phi i64 [ %olen, %append_seg ], [ %olen, %chk_last_sl ], [ %olen_s, %put_sep ]
  %dst_p = getelementptr i8, ptr %out, i64 %olen_c
  %src_p = getelementptr i8, ptr %p, i64 %i
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_p, ptr %src_p, i64 %seg_len, i1 false)
  %olen_app = add i64 %olen_c, %seg_len
  br label %seg_done

seg_skip:
  br label %seg_done

seg_done:
  %olen_n = phi i64 [ %olen, %seg_skip ], [ %olen_pop, %pop ], [ %olen_app, %do_copy_seg ]
  br label %seg_loop

finish:
  %is_emp = icmp eq i64 %olen, 0
  br i1 %is_emp, label %put_dot, label %put_nul
put_dot:
  store i8 46, ptr %out, align 1
  br label %put_nul
put_nul:
  %fin_len = phi i64 [ %olen, %finish ], [ 1, %put_dot ]
  %nul_p = getelementptr i8, ptr %out, i64 %fin_len
  store i8 0, ptr %nul_p, align 1
  ret ptr %out
}

%struct.LmlByteBuf = type { ptr, i32, i32 }
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare void @lml_fmt_i64(ptr, i64)
@k_visualizestrategies = private unnamed_addr constant [20 x i8] c"visualizestrategies\00"
@k_visualizeweights = private unnamed_addr constant [17 x i8] c"visualizeweights\00"
@err_int_depth = private unnamed_addr constant [35 x i8] c"MLT maxdepth must be nonnegative.\0A\00"
@err_int_bootstrap = private unnamed_addr constant [40 x i8] c"MLT bootstrapsamples must be positive.\0A\00"
@err_int_chains = private unnamed_addr constant [30 x i8] c"MLT chains must be positive.\0A\00"
@err_int_mutations = private unnamed_addr constant [41 x i8] c"MLT mutationsperpixel must be positive.\0A\00"
@err_int_large_step = private unnamed_addr constant [46 x i8] c"MLT largestepprobability must lie in [0, 1].\0A\00"
@err_int_radius = private unnamed_addr constant [42 x i8] c"SPPM radius must be finite and positive.\0A\00"

@k_step = private unnamed_addr constant [5 x i8] c"step\00"
@k_rotatedcheckerboard = private unnamed_addr constant [20 x i8] c"rotatedcheckerboard\00"
@k_function = private unnamed_addr constant [9 x i8] c"function\00"
@k_imagefilename = private unnamed_addr constant [14 x i8] c"imagefilename\00"
@k_skipbad = private unnamed_addr constant [8 x i8] c"skipbad\00"
@err_int_unknown = private unnamed_addr constant [28 x i8] c": integrator type unknown.\0A\00"
@err_int_function = private unnamed_addr constant [43 x i8] c": function for FunctionIntegrator unknown\0A\00"
@err_int_sobol = private unnamed_addr constant [86 x i8] c"\22sobol\22 sampler should be replaced with \22paddedsobol\22 for the \22function\22 integrator.\0A\00"
@function_names = private constant [6 x ptr] [ ptr @k_step, ptr @k_diagonal, ptr @k_disk, ptr @k_checkerboard, ptr @k_rotatedcheckerboard, ptr @k_gaussian ]

declare i1 @pbrt_scene_set_accelerator(ptr, i32, i32, i32, i32, i32, float)
declare ptr @pbrt_scene_function_strings(ptr)

; Replacing a directive must release its previous parameters. Missing optional
; paths are represented by null, distinct from an explicit empty filename.
define internal i1 @replace_integrator_text(ptr %slot, ptr %value) nounwind {
entry:
  %old = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %old)
  %empty = icmp eq ptr %value, null
  br i1 %empty, label %clear, label %copy
clear:
  store ptr null, ptr %slot, align 8
  ret i1 true
copy:
  %text = call ptr @pbrt_strdup(ptr %value)
  store ptr %text, ptr %slot, align 8
  %ok = icmp ne ptr %text, null
  ret i1 %ok
}

define internal i1 @keep_function_options(ptr %sc, ptr %pl) nounwind {
entry:
  %strings = call ptr @pbrt_scene_function_strings(ptr %sc)
  %oom = icmp eq ptr %strings, null
  br i1 %oom, label %fail, label %save
save:
  %name = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_function, ptr @k_step)
  %out = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %image = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_imagefilename, ptr null)
  %out_p = getelementptr ptr, ptr %strings, i64 1
  %image_p = getelementptr ptr, ptr %strings, i64 2
  %ok_n = call i1 @replace_integrator_text(ptr %strings, ptr %name)
  %ok_o = call i1 @replace_integrator_text(ptr %out_p, ptr %out)
  %ok_i = call i1 @replace_integrator_text(ptr %image_p, ptr %image)
  %both = and i1 %ok_n, %ok_o
  %all = and i1 %both, %ok_i
  ret i1 %all
fail:
  ret i1 false
}

; Length counts bytes from the directive start to the current lexer position.
; Keep a prefix owned by the parse context even after a nested Include returns.
define internal i1 @keep_directive_location(ptr %slot, ptr %path, ptr %lex, i64 %length) nounwind {
entry:
  %cursor = alloca [3 x i64], align 8
  store [3 x i64] [i64 0, i64 1, i64 1], ptr %cursor, align 8
  %saved = call i1 @keep_directive_location_from(ptr %slot, ptr %path, ptr %lex, i64 %length, ptr %cursor)
  ret i1 %saved
}

; A file-local cursor keeps the work linear even with thousands of queued PLYs.
define internal i1 @keep_directive_location_from(ptr %slot, ptr %path, ptr %lex, i64 %length, ptr %cursor) nounwind {
entry:
  %buf = alloca %struct.LmlByteBuf, align 8
  %source = load ptr, ptr %lex, align 8
  %posp = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %pos = load i64, ptr %posp, align 8
  %start = sub i64 %pos, %length
  %linep = getelementptr i64, ptr %cursor, i64 1
  %columnp = getelementptr i64, ptr %cursor, i64 2
  %prev = load i64, ptr %cursor, align 8
  %prev_line = load i64, ptr %linep, align 8
  %prev_column = load i64, ptr %columnp, align 8
  br label %scan
scan:
  %i = phi i64 [ %prev, %entry ], [ %next, %advance ]
  %line = phi i64 [ %prev_line, %entry ], [ %ln, %advance ]
  %column = phi i64 [ %prev_column, %entry ], [ %col, %advance ]
  %done = icmp sge i64 %i, %start
  br i1 %done, label %format, label %advance
advance:
  %cp = getelementptr i8, ptr %source, i64 %i
  %c = load i8, ptr %cp, align 1
  %nl = icmp eq i8 %c, 10
  %inc = zext i1 %nl to i64
  %ln = add i64 %line, %inc
  %col1 = add i64 %column, 1
  %col = select i1 %nl, i64 1, i64 %col1
  %next = add i64 %i, 1
  br label %scan
format:
  store i64 %i, ptr %cursor, align 8
  store i64 %line, ptr %linep, align 8
  store i64 %column, ptr %columnp, align 8
  call void @lml_buf_init(ptr %buf)
  %a = call i32 @lml_buf_push_cstr(ptr %buf, ptr %path)
  %b = call i32 @lml_buf_push_u8(ptr %buf, i8 58)
  call void @lml_fmt_i64(ptr %buf, i64 %line)
  %d = call i32 @lml_buf_push_u8(ptr %buf, i8 58)
  call void @lml_fmt_i64(ptr %buf, i64 %column)
  %e = call i32 @lml_buf_push_u8(ptr %buf, i8 58)
  %f = call i32 @lml_buf_push_u8(ptr %buf, i8 32)
  %g = call i32 @lml_buf_push_u8(ptr %buf, i8 0)
  %ab = and i32 %a, %b
  %de = and i32 %d, %e
  %fg = and i32 %f, %g
  %abcd = and i32 %ab, %de
  %all = and i32 %abcd, %fg
  %good = icmp ne i32 %all, 0
  br i1 %good, label %save, label %fail
save:
  %old = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %old)
  %text = load ptr, ptr %buf, align 8
  store ptr %text, ptr %slot, align 8
  ret i1 true
fail:
  call void @lml_buf_free(ptr %buf)
  ret i1 false
}

define internal i32 @integrator_error(ptr %ctx, ptr %message) nounwind {
entry:
  %slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 77
  %result = call i32 @directive_error(ptr %slot, ptr %message)
  ret i32 %result
}

define internal i32 @directive_error(ptr %slot, ptr %message) nounwind {
entry:
  %location = load ptr, ptr %slot, align 8
  %known = icmp ne ptr %location, null
  br i1 %known, label %prefix, label %diagnose
prefix:
  call void @pbrt_err(ptr %location)
  br label %diagnose
diagnose:
  call void @pbrt_err(ptr %message)
  ret i32 0
}

; Check the final Integrator before --quick and --spp can mask a bad budget.
define internal i32 @validate_integrator(ptr %ctx, ptr %sc) nounwind {
entry:
  ; Wavefront supplies its own integrator. Its final selection can come
  ; from a scene Option after the last Integrator or from the CLI.
  %unsupported_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 87
  %unsupported_name = load ptr, ptr %unsupported_p, align 8
  %unrecognized = icmp ne ptr %unsupported_name, null
  br i1 %unrecognized, label %check_backend, label %check_kind
check_backend:
  %wf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  %wf = load i32, ptr %wf_p, align 4
  %wavefront = icmp ne i32 %wf, 0
  br i1 %wavefront, label %ok, label %bad_integrator
bad_integrator:
  %error = call i32 @integrator_error(ptr %ctx, ptr %unsupported_name)
  call void @pbrt_err(ptr @err_int_unknown)
  ret i32 %error
check_kind:
  %kp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %kind = load i32, ptr %kp, align 4
  switch i32 %kind, label %ok [
    i32 8, label %mlt
    i32 9, label %sppm
    i32 10, label %function
  ]
function:
  %strings = call ptr @pbrt_scene_function_strings(ptr %sc)
  %name = load ptr, ptr %strings, align 8
  br label %match
match:
  %id = phi i32 [ 0, %function ], [ %next_id, %advance ]
  %slot = getelementptr [6 x ptr], ptr @function_names, i64 0, i32 %id
  %candidate = load ptr, ptr %slot, align 8
  %equal = call i32 @lml_str_eq(ptr %candidate, ptr %name)
  %matched = icmp ne i32 %equal, 0
  br i1 %matched, label %check_sampler, label %advance
advance:
  %next_id = add nuw nsw i32 %id, 1
  %end = icmp eq i32 %next_id, 6
  br i1 %end, label %unknown, label %match
unknown:
  %bad_function = call i32 @integrator_error(ptr %ctx, ptr %name)
  call void @pbrt_err(ptr @err_int_function)
  ret i32 %bad_function
check_sampler:
  %id_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  store i32 %id, ptr %id_p, align 4
  %sampler_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %sampler = load i32, ptr %sampler_p, align 4
  %sobol = icmp eq i32 %sampler, 3
  br i1 %sobol, label %unsupported, label %ok
unsupported:
  %bad_sampler = call i32 @integrator_error(ptr %ctx, ptr @err_int_sobol)
  ret i32 %bad_sampler
sppm:
  %rp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  %radius = load float, ptr %rp, align 4
  %positive = fcmp ogt float %radius, 0.0
  %finite = fcmp olt float %radius, f0x7F800000
  %valid = and i1 %positive, %finite
  br i1 %valid, label %ok, label %fail
mlt:
  %dp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %depth = load i32, ptr %dp, align 4
  %bad_depth = icmp slt i32 %depth, 0
  br i1 %bad_depth, label %fail, label %bootstrap
bootstrap:
  %bp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %bs = load i32, ptr %bp, align 4
  %bad_bs = icmp slt i32 %bs, 1
  br i1 %bad_bs, label %fail, label %chains
chains:
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %nc = load i32, ptr %cp, align 4
  %bad_nc = icmp slt i32 %nc, 1
  br i1 %bad_nc, label %fail, label %mutations
mutations:
  %mp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 44
  %mpp = load i32, ptr %mp, align 4
  %bad_mpp = icmp slt i32 %mpp, 1
  br i1 %bad_mpp, label %fail, label %large_step
large_step:
  %pp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 44
  %prob = load float, ptr %pp, align 4
  %lo = fcmp oge float %prob, 0.0
  %hi = fcmp ole float %prob, 1.0
  %range = and i1 %lo, %hi
  br i1 %range, label %ok, label %fail
fail:
  %msg = phi ptr [ @err_int_radius, %sppm ], [ @err_int_depth, %mlt ], [ @err_int_bootstrap, %bootstrap ], [ @err_int_chains, %chains ], [ @err_int_mutations, %mutations ], [ @err_int_large_step, %large_step ]
  %err = call i32 @integrator_error(ptr %ctx, ptr %msg)
  ret i32 %err
ok:
  ret i32 1
}

; The lexer also emits a string at EOF without a closing quote. Only
; recover unknown names in complete string tokens. Walk back to the
; opening quote so comments between the directive and the name are ignored.
define internal i1 @color_space_string_valid(ptr %src, i64 %start, i64 %end) nounwind memory(argmem: read) {
entry:
  %last = sub i64 %end, 1
  %lastp = getelementptr i8, ptr %src, i64 %last
  %ch = load i8, ptr %lastp, align 1
  %quoted = icmp eq i8 %ch, 34
  br i1 %quoted, label %scan, label %invalid
scan:
  %pos = phi i64 [ %last, %entry ], [ %prev, %next ]
  %p = getelementptr i8, ptr %src, i64 %pos
  %c = load i8, ptr %p, align 1
  %closing = icmp eq i64 %pos, %last
  br label %slashes
slashes:
  %begin = phi i64 [ %pos, %scan ], [ %prev, %slashes ]
  %prev = sub i64 %begin, 1
  %q = getelementptr i8, ptr %src, i64 %prev
  %before = load i8, ptr %q, align 1
  %slash = icmp eq i8 %before, 92
  br i1 %slash, label %slashes, label %classify
classify:
  %count = sub i64 %pos, %begin
  %escaped = trunc i64 %count to i1
  br i1 %escaped, label %escape, label %plain
escape:
  br i1 %closing, label %invalid, label %decode
decode:
  switch i8 %c, label %invalid [
    i8 34, label %next
    i8 39, label %next
    i8 98, label %next
    i8 102, label %next
    i8 110, label %next
    i8 114, label %next
    i8 116, label %next
  ]
plain:
  switch i8 %c, label %next [
    i8 0, label %invalid
    i8 10, label %invalid
    i8 34, label %quote
  ]
quote:
  br i1 %closing, label %next, label %valid
next:
  %more = icmp sge i64 %prev, %start
  br i1 %more, label %scan, label %invalid
valid:
  ret i1 true
invalid:
  ret i1 false
}

define internal i32 @parse_stream(ptr %ctx, ptr %path, i32 %depth) nounwind {
entry:
  %bad_resource = alloca ptr, align 8
  %shape_location = alloca ptr, align 8
  %cs_location = alloca ptr, align 8
  %ply_cursor = alloca [3 x i64], align 8
  %imp_saved_st = alloca %struct.PbrtGfxState, align 16
  %opt_iv = alloca i64, align 8
  %opt_fv = alloca float, align 4
  %flen = alloca i64, align 8
  %dec_buf = alloca ptr, align 8
  %dec_len = alloca i64, align 8
  %lex = alloca %struct.PbrtLex, align 8
  %pl = alloca %struct.PbrtParamList, align 8
  %xf = alloca %struct.Transform, align 16
  %arr_cnt = alloca i32, align 4
  store [3 x i64] [i64 0, i64 1, i64 1], ptr %ply_cursor, align 8

  %bad_p = icmp eq ptr %path, null
  %bad_d0 = icmp slt i32 %depth, 0
  %bad_d1 = icmp sge i32 %depth, 64
  %bad_d = or i1 %bad_d0, %bad_d1
  %bad_in = or i1 %bad_p, %bad_d
  br i1 %bad_in, label %ret_fail, label %norm_p

norm_p:
  %norm_path = call ptr @normalize_path(ptr %path)
  %has_np = icmp ne ptr %norm_path, null
  %cmp_path = select i1 %has_np, ptr %norm_path, ptr %path
  br label %cyc_loop

cyc_loop:
  %ci = phi i32 [ 0, %norm_p ], [ %ci1, %cyc_next ]
  %c_done = icmp sge i32 %ci, %depth
  br i1 %c_done, label %read_f, label %cyc_chk
cyc_chk:
  %ci64 = sext i32 %ci to i64
  %cp_slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 45, i64 %ci64
  %prev_p = load ptr, ptr %cp_slot, align 8
  %prev_ok = icmp ne ptr %prev_p, null
  br i1 %prev_ok, label %cyc_cmp, label %cyc_next
cyc_cmp:
  %same_p = call i32 @lml_str_eq(ptr %prev_p, ptr %cmp_path)
  %is_cyc = icmp ne i32 %same_p, 0
  br i1 %is_cyc, label %cyc_err, label %cyc_next
cyc_err:
  call void @pbrt_err(ptr %path)
  call void @pbrt_err(ptr @s_err_rec_inc)
  call void @lml_free(ptr %norm_path)
  ret i32 0
cyc_next:
  %ci1 = add i32 %ci, 1
  br label %cyc_loop

read_f:
  %raw_buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %bad_f = icmp eq ptr %raw_buf, null
  br i1 %bad_f, label %ret_fail_norm, label %chk_gz

chk_gz:
  %raw_len = load i64, ptr %flen, align 8
  %ge18 = icmp sge i64 %raw_len, 18
  br i1 %ge18, label %chk_gz_magic, label %init_lex

chk_gz_magic:
  %gz_b0 = load i8, ptr %raw_buf, align 1
  %gz_p1 = getelementptr i8, ptr %raw_buf, i64 1
  %gz_b1 = load i8, ptr %gz_p1, align 1
  %is_1f = icmp eq i8 %gz_b0, 31
  %is_8b = icmp eq i8 %gz_b1, -117
  %is_gz = and i1 %is_1f, %is_8b
  br i1 %is_gz, label %do_gunzip, label %init_lex

do_gunzip:
  store ptr null, ptr %dec_buf, align 8
  store i64 0, ptr %dec_len, align 8
  %gz_ok = call i32 @lml_gzip_decompress_capped_alloc(ptr %raw_buf, i64 %raw_len, i64 2147483648, ptr %dec_buf, ptr %dec_len)
  call void @lml_free(ptr %raw_buf)
  %gz_good = icmp ne i32 %gz_ok, 0
  br i1 %gz_good, label %gz_loaded, label %ret_fail_norm

gz_loaded:
  %dbuf = load ptr, ptr %dec_buf, align 8
  %dlen = load i64, ptr %dec_len, align 8
  %dbuf_bad = icmp eq ptr %dbuf, null
  br i1 %dbuf_bad, label %ret_fail_norm, label %init_lex

ret_fail_norm:
  call void @lml_free(ptr %norm_path)
  ret i32 0

init_lex:
  %buf = phi ptr [ %raw_buf, %chk_gz ], [ %raw_buf, %chk_gz_magic ], [ %dbuf, %gz_loaded ]
  %len = phi i64 [ %raw_len, %chk_gz ], [ %raw_len, %chk_gz_magic ], [ %dlen, %gz_loaded ]
  %d64 = sext i32 %depth to i64
  %inc_slot = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 45, i64 %d64
  store ptr %cmp_path, ptr %inc_slot, align 8
  call void @pbrt_lex_init(ptr %lex, ptr %buf, i64 %len)
  %cdir_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 1
  %old_dir = load ptr, ptr %cdir_p, align 8
  %cur_file_dir = call ptr @pbrt_path_dirname_alloc(ptr %path)
  ; Match pbrt-v4 SetSearchDirectory: keep top-level root dir (depth == 0) in ctx.cdir
  %is_top = icmp eq i32 %depth, 0
  %no_old = icmp eq ptr %old_dir, null
  %set_root = or i1 %is_top, %no_old
  br i1 %set_root, label %set_cdir, label %keep_cdir
set_cdir:
  store ptr %cur_file_dir, ptr %cdir_p, align 8
  br label %keep_cdir
keep_cdir:
  %sc = load ptr, ptr %ctx, align 8
  %arena = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 55
  br label %tok_loop

tok_loop:
  %k = call i32 @pbrt_lex_peek(ptr %lex)
  %eof = icmp eq i32 %k, 0
  br i1 %eof, label %cleanup_ok, label %chk_dir

chk_dir:
  %is_id = icmp eq i32 %k, 1
  br i1 %is_id, label %read_dir, label %skip_tok

skip_tok:
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_loop

read_dir:
  ; Direct zero-copy O(1) first-char directive dispatch on lex->tok_str (consume only clears has_peek)
  %dir = call ptr @pbrt_lex_str(ptr %lex)
  call void @pbrt_lex_consume(ptr %lex)
  %d0 = load i8, ptr %dir, align 1
  switch i8 %d0, label %tok_loop [
    i8 83, label %sw_S
    i8 65, label %sw_A
    i8 84, label %sw_T
    i8 77, label %sw_M
    i8 78, label %sw_N
    i8 79, label %sw_O
    i8 67, label %sw_C
    i8 73, label %sw_I
    i8 76, label %sw_L
    i8 82, label %sw_R
    i8 87, label %sw_W
    i8 70, label %sw_F
    i8 80, label %sw_P
  ]

sw_S:
  %e_sh = call i32 @lml_str_eq(ptr %dir, ptr @d_shape)
  %b_sh = icmp ne i32 %e_sh, 0
  br i1 %b_sh, label %do_sh, label %sw_S_sc
sw_S_sc:
  %e_sc = call i32 @lml_str_eq(ptr %dir, ptr @d_scale)
  %b_sc = icmp ne i32 %e_sc, 0
  br i1 %b_sc, label %do_scale, label %sw_S_sa
sw_S_sa:
  %e_sa = call i32 @lml_str_eq(ptr %dir, ptr @d_sampler)
  %b_sa = icmp ne i32 %e_sa, 0
  br i1 %b_sa, label %do_samp, label %tok_loop

sw_A:
  %e_ab = call i32 @lml_str_eq(ptr %dir, ptr @d_ab)
  %b_ab = icmp ne i32 %e_ab, 0
  br i1 %b_ab, label %do_ab, label %sw_A_ae
sw_A_ae:
  %e_ae = call i32 @lml_str_eq(ptr %dir, ptr @d_ae)
  %b_ae = icmp ne i32 %e_ae, 0
  br i1 %b_ae, label %do_ae, label %sw_A_al
sw_A_al:
  %e_al = call i32 @lml_str_eq(ptr %dir, ptr @d_arealight)
  %b_al = icmp ne i32 %e_al, 0
  br i1 %b_al, label %do_al, label %sw_A_ac
sw_A_ac:
  %e_ac = call i32 @lml_str_eq(ptr %dir, ptr @d_accel)
  %b_ac = icmp ne i32 %e_ac, 0
  br i1 %b_ac, label %do_acc, label %sw_A_sk
sw_A_sk:
  %e_ax = call i32 @lml_str_eq(ptr %dir, ptr @d_activexf)
  %b_ax = icmp ne i32 %e_ax, 0
  br i1 %b_ax, label %do_activexf, label %sw_A_at
sw_A_at:
  %e_at = call i32 @lml_str_eq(ptr %dir, ptr @d_attr)
  %b_at = icmp ne i32 %e_at, 0
  br i1 %b_at, label %skip_str_pl, label %tok_loop

do_activexf:
  %ax_k = call i32 @pbrt_lex_peek(ptr %lex)
  %ax_is_tok = icmp eq i32 %ax_k, 1
  br i1 %ax_is_tok, label %ax_read, label %ax_bad
ax_read:
  %ax_s = call ptr @pbrt_lex_str(ptr %lex)
  %ax_all = call i32 @lml_str_eq(ptr %ax_s, ptr @k_all)
  %ax_st = call i32 @lml_str_eq(ptr %ax_s, ptr @k_starttime)
  %ax_et = call i32 @lml_str_eq(ptr %ax_s, ptr @k_endtime)
  %ba_all = icmp ne i32 %ax_all, 0
  %ba_st = icmp ne i32 %ax_st, 0
  %ba_et = icmp ne i32 %ax_et, 0
  %ax_b0 = select i1 %ba_st, i32 1, i32 0
  %ax_b1 = select i1 %ba_et, i32 2, i32 %ax_b0
  %ax_bits = select i1 %ba_all, i32 3, i32 %ax_b1
  %ax_ok = icmp ne i32 %ax_bits, 0
  br i1 %ax_ok, label %ax_set, label %ax_bad
ax_set:
  %st_ax = call ptr @cur_state(ptr %ctx)
  %ax_bp = getelementptr %struct.PbrtGfxState, ptr %st_ax, i64 0, i32 12
  store i32 %ax_bits, ptr %ax_bp, align 4
  call void @pbrt_lex_consume(ptr %lex)
  br label %tok_loop
ax_bad:
  call void @pbrt_err(ptr @ax_err)
  br label %cleanup_fail

sw_T:
  %e_xf = call i32 @lml_str_eq(ptr %dir, ptr @d_transform)
  %b_xf = icmp ne i32 %e_xf, 0
  br i1 %b_xf, label %do_xform, label %sw_T_tr
sw_T_tr:
  %e_tr = call i32 @lml_str_eq(ptr %dir, ptr @d_translate)
  %b_tr = icmp ne i32 %e_tr, 0
  br i1 %b_tr, label %do_translate, label %sw_T_tb
sw_T_tb:
  %e_tb = call i32 @lml_str_eq(ptr %dir, ptr @d_tb)
  %b_tb = icmp ne i32 %e_tb, 0
  br i1 %b_tb, label %do_tb, label %sw_T_te
sw_T_te:
  %e_te = call i32 @lml_str_eq(ptr %dir, ptr @d_te)
  %b_te = icmp ne i32 %e_te, 0
  br i1 %b_te, label %do_te, label %sw_T_tx
sw_T_tx:
  %e_tx = call i32 @lml_str_eq(ptr %dir, ptr @d_texture)
  %b_tx = icmp ne i32 %e_tx, 0
  br i1 %b_tx, label %do_tex, label %sw_T_tt
sw_T_tt:
  %e_tt = call i32 @lml_str_eq(ptr %dir, ptr @d_xftimes)
  %b_tt = icmp ne i32 %e_tt, 0
  br i1 %b_tt, label %do_xftimes, label %tok_loop

do_xftimes:
  %xft0 = call float @pbrt_lex_next_f32(ptr %lex)
  %xft1 = call float @pbrt_lex_next_f32(ptr %lex)
  %xft0_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 74
  %xft1_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 75
  store float %xft0, ptr %xft0_p, align 4
  store float %xft1, ptr %xft1_p, align 4
  br label %tok_loop

sw_M:
  %e_mt = call i32 @lml_str_eq(ptr %dir, ptr @d_material)
  %b_mt = icmp ne i32 %e_mt, 0
  br i1 %b_mt, label %do_mat, label %sw_M_mnm
sw_M_mnm:
  %e_mnm = call i32 @lml_str_eq(ptr %dir, ptr @d_makenamedmat)
  %b_mnm = icmp ne i32 %e_mnm, 0
  br i1 %b_mnm, label %do_mnm, label %sw_M_mi
sw_M_mi:
  %e_mi = call i32 @lml_str_eq(ptr %dir, ptr @d_mediface)
  %b_mi = icmp ne i32 %e_mi, 0
  br i1 %b_mi, label %do_mi, label %sw_M_mm
sw_M_mm:
  %e_mm = call i32 @lml_str_eq(ptr %dir, ptr @d_makemed)
  %b_mm = icmp ne i32 %e_mm, 0
  br i1 %b_mm, label %do_makemed, label %tok_loop

sw_N:
  %e_nm = call i32 @lml_str_eq(ptr %dir, ptr @d_namedmat)
  %b_nm = icmp ne i32 %e_nm, 0
  br i1 %b_nm, label %do_nm, label %tok_loop

sw_O:
  %e_oi = call i32 @lml_str_eq(ptr %dir, ptr @d_objinst)
  %b_oi = icmp ne i32 %e_oi, 0
  br i1 %b_oi, label %do_objinst, label %sw_O_ob
sw_O_ob:
  %e_ob = call i32 @lml_str_eq(ptr %dir, ptr @d_objbegin)
  %b_ob = icmp ne i32 %e_ob, 0
  br i1 %b_ob, label %do_objbegin, label %sw_O_oe
sw_O_oe:
  %e_oe = call i32 @lml_str_eq(ptr %dir, ptr @d_objend)
  %b_oe = icmp ne i32 %e_oe, 0
  br i1 %b_oe, label %do_objend, label %sw_O_op
sw_O_op:
  %e_op = call i32 @lml_str_eq(ptr %dir, ptr @d_option)
  %b_op = icmp ne i32 %e_op, 0
  br i1 %b_op, label %do_option, label %tok_loop

do_option:
  %opt_name = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %opt_null = icmp eq ptr %opt_name, null
  br i1 %opt_null, label %cleanup_fail, label %option_name
option_name:
  call void @normalize_option(ptr %opt_name)
  %opt_p = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_pixel)
  %opt_w = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_wave)
  %opt_tf_i = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_dtf)
  %opt_fd_i = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_fd)
  %opt_px = icmp ne i32 %opt_p, 0
  %opt_wl = icmp ne i32 %opt_w, 0
  %opt_dtf_b = icmp ne i32 %opt_tf_i, 0
  %opt_fd_b = icmp ne i32 %opt_fd_i, 0
  %opt_k0 = or i1 %opt_px, %opt_wl
  %opt_k1 = or i1 %opt_dtf_b, %opt_fd_b
  %opt_bits = or i1 %opt_k0, %opt_k1
  %opt_wfi = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_wf)
  %opt_is_wf = icmp ne i32 %opt_wfi, 0
  %opt_known = or i1 %opt_bits, %opt_is_wf
  %opt_kind = call i32 @pbrt_lex_peek(ptr %lex)
  br i1 %opt_known, label %option_value, label %opt_chk_rcs
opt_chk_rcs:
  %opt_rcs_i = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_rcs)
  %opt_rcs_b = icmp ne i32 %opt_rcs_i, 0
  br i1 %opt_rcs_b, label %option_rcs, label %opt_chk_seed
option_rcs:
  %rcs_val = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %rcs_null = icmp eq ptr %rcs_val, null
  br i1 %rcs_null, label %rcs_bad, label %rcs_cmp
rcs_cmp:
  %rcs_mode = call i32 @pbrt_render_space_for_name(ptr %rcs_val)
  %rcs_ok = icmp sge i32 %rcs_mode, 0
  br i1 %rcs_ok, label %rcs_store, label %rcs_bad
rcs_store:
  %rcs_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 70
  store i32 %rcs_mode, ptr %rcs_p, align 4
  br label %reset_arena
rcs_bad:
  call void @pbrt_err(ptr @opt_rcs_err)
  br label %cleanup_fail
opt_chk_seed:
  %opt_sd_i = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_seed)
  %opt_sd_b = icmp ne i32 %opt_sd_i, 0
  br i1 %opt_sd_b, label %option_seed, label %opt_chk_des
option_seed:
  %sd_is_id = icmp eq i32 %opt_kind, 1
  br i1 %sd_is_id, label %sd_parse, label %opt_num_bad
sd_parse:
  %sd_s = call ptr @pbrt_lex_str(ptr %lex)
  store i64 0, ptr %opt_iv, align 8
  %sd_ok = call i32 @lml_parse_i64(ptr %sd_s, ptr null, ptr %opt_iv)
  %sd_good = icmp ne i32 %sd_ok, 0
  br i1 %sd_good, label %sd_set, label %opt_num_bad
sd_set:
  %sd_v64 = load i64, ptr %opt_iv, align 8
  %sd_v32 = trunc i64 %sd_v64 to i32
  %ctx_sdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 67
  store i32 %sd_v32, ptr %ctx_sdp, align 4
  call void @pbrt_lex_consume(ptr %lex)
  br label %reset_arena
opt_chk_des:
  %opt_des_i = call i32 @lml_str_eq(ptr %opt_name, ptr @opt_des)
  %opt_des_b = icmp ne i32 %opt_des_i, 0
  br i1 %opt_des_b, label %option_des, label %unknown_option
option_des:
  %des_is_id = icmp eq i32 %opt_kind, 1
  br i1 %des_is_id, label %des_parse, label %opt_num_bad
des_parse:
  %des_s = call ptr @pbrt_lex_str(ptr %lex)
  store float 1.0, ptr %opt_fv, align 4
  %des_ok = call i32 @lml_parse_f32(ptr %des_s, ptr null, ptr %opt_fv)
  %des_good = icmp ne i32 %des_ok, 0
  br i1 %des_good, label %des_set, label %opt_num_bad
des_set:
  %des_v = load float, ptr %opt_fv, align 4
  %des_pos = fcmp ogt float %des_v, 0.0
  %des_fin = fcmp olt float %des_v, f0x7F800000
  %des_valid = and i1 %des_pos, %des_fin
  br i1 %des_valid, label %des_store, label %des_skip
des_store:
  %ctx_desp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 76
  store float %des_v, ptr %ctx_desp, align 4
  br label %des_skip
des_skip:
  call void @pbrt_lex_consume(ptr %lex)
  br label %reset_arena
opt_num_bad:
  call void @pbrt_err(ptr @opt_num_err)
  br label %cleanup_fail
unknown_option:
  %opt_end = icmp eq i32 %opt_kind, 0
  br i1 %opt_end, label %cleanup_fail, label %skip_tok
option_value:
  %opt_bool = icmp eq i32 %opt_kind, 1
  br i1 %opt_bool, label %option_bool, label %bad_option
option_bool:
  %opt_value = call ptr @pbrt_lex_str(ptr %lex)
  %opt_t = call i32 @lml_str_eq(ptr %opt_value, ptr @opt_true)
  %opt_f = call i32 @lml_str_eq(ptr %opt_value, ptr @opt_false)
  %opt_tf = or i32 %opt_t, %opt_f
  %opt_ok = icmp ne i32 %opt_tf, 0
  br i1 %opt_ok, label %set_bool, label %bad_option
set_bool:
  br i1 %opt_is_wf, label %set_wavefront, label %set_jitter
set_wavefront:
  %wf_field = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  store i32 %opt_t, ptr %wf_field, align 4
  call void @pbrt_lex_consume(ptr %lex)
  br label %reset_arena
bad_option:
  call void @pbrt_err(ptr @opt_invalid)
  br label %cleanup_fail
set_jitter:
  %ob0 = select i1 %opt_px, i32 1, i32 0
  %ob1 = select i1 %opt_wl, i32 2, i32 %ob0
  %ob2 = select i1 %opt_dtf_b, i32 4, i32 %ob1
  %opt_bit = select i1 %opt_fd_b, i32 8, i32 %ob2
  %opt_set = icmp ne i32 %opt_t, 0
  %opt_ptr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  %opt_old = load i32, ptr %opt_ptr, align 4
  %opt_not = xor i32 %opt_bit, -1
  %opt_off = and i32 %opt_old, %opt_not
  %opt_on = or i32 %opt_old, %opt_bit
  %opt_new = select i1 %opt_set, i32 %opt_on, i32 %opt_off
  store i32 %opt_new, ptr %opt_ptr, align 4
  call void @pbrt_lex_consume(ptr %lex)
  br label %reset_arena

sw_C:
  %e_cxf = call i32 @lml_str_eq(ptr %dir, ptr @d_concat)
  %b_cxf = icmp ne i32 %e_cxf, 0
  br i1 %b_cxf, label %do_concat, label %sw_C_cam
sw_C_cam:
  %e_cam = call i32 @lml_str_eq(ptr %dir, ptr @d_camera)
  %b_cam = icmp ne i32 %e_cam, 0
  br i1 %b_cam, label %do_cam, label %sw_C_cs
sw_C_cs:
  %e_cs = call i32 @lml_str_eq(ptr %dir, ptr @d_colorspace)
  %b_cs = icmp ne i32 %e_cs, 0
  br i1 %b_cs, label %do_cs, label %sw_C_sk
sw_C_sk:
  %e_c1 = call i32 @lml_str_eq(ptr %dir, ptr @d_coordsys)
  %b_c1 = icmp ne i32 %e_c1, 0
  br i1 %b_c1, label %do_coordsys, label %sw_C_csxf
sw_C_csxf:
  %e_c2 = call i32 @lml_str_eq(ptr %dir, ptr @d_coordsysxf)
  %b_c2 = icmp ne i32 %e_c2, 0
  br i1 %b_c2, label %do_coordsysxf, label %tok_loop

sw_I:
  %e_id = call i32 @lml_str_eq(ptr %dir, ptr @d_identity)
  %b_id = icmp ne i32 %e_id, 0
  br i1 %b_id, label %do_identity, label %sw_I_inc
sw_I_inc:
  %e_inc = call i32 @lml_str_eq(ptr %dir, ptr @d_include)
  %b_inc_only = icmp ne i32 %e_inc, 0
  br i1 %b_inc_only, label %do_inc, label %sw_I_imp
sw_I_imp:
  %e_imp = call i32 @lml_str_eq(ptr %dir, ptr @d_import)
  %b_imp_only = icmp ne i32 %e_imp, 0
  br i1 %b_imp_only, label %do_inc, label %sw_I_int
sw_I_int:
  %e_in = call i32 @lml_str_eq(ptr %dir, ptr @d_integrator)
  %b_in = icmp ne i32 %e_in, 0
  br i1 %b_in, label %do_int, label %tok_loop

sw_L:
  %e_ls = call i32 @lml_str_eq(ptr %dir, ptr @d_light)
  %b_ls = icmp ne i32 %e_ls, 0
  br i1 %b_ls, label %do_ls, label %sw_L_la
sw_L_la:
  %e_la = call i32 @lml_str_eq(ptr %dir, ptr @d_lookat)
  %b_la = icmp ne i32 %e_la, 0
  br i1 %b_la, label %do_lookat, label %tok_loop

sw_R:
  %e_rot = call i32 @lml_str_eq(ptr %dir, ptr @d_rotate)
  %b_rot = icmp ne i32 %e_rot, 0
  br i1 %b_rot, label %do_rotate, label %sw_R_rev
sw_R_rev:
  %e_rev = call i32 @lml_str_eq(ptr %dir, ptr @d_rev)
  %b_rev = icmp ne i32 %e_rev, 0
  br i1 %b_rev, label %do_rev, label %tok_loop

sw_W:
  %e_wb = call i32 @lml_str_eq(ptr %dir, ptr @d_wb)
  %b_wb = icmp ne i32 %e_wb, 0
  br i1 %b_wb, label %do_wb, label %tok_loop

sw_F:
  %e_fm = call i32 @lml_str_eq(ptr %dir, ptr @d_film)
  %b_fm = icmp ne i32 %e_fm, 0
  br i1 %b_fm, label %do_film, label %tok_loop

sw_P:
  %e_pf = call i32 @lml_str_eq(ptr %dir, ptr @d_pixelfilter)
  %b_pf = icmp ne i32 %e_pf, 0
  br i1 %b_pf, label %do_pf, label %tok_loop

; --- Transforms ---
do_identity:
  %st_id = call ptr @cur_state(ptr %ctx)
  %id_bits_p = getelementptr %struct.PbrtGfxState, ptr %st_id, i64 0, i32 12
  %id_bits = load i32, ptr %id_bits_p, align 4
  %id_s0 = and i32 %id_bits, 1
  %id_s = icmp ne i32 %id_s0, 0
  br i1 %id_s, label %id_upd_s, label %id_chk_e
id_upd_s:
  %ctm_id = getelementptr %struct.PbrtGfxState, ptr %st_id, i64 0, i32 0
  call void @pbrt_xform_identity(ptr %ctm_id)
  br label %id_chk_e
id_chk_e:
  %id_e0 = and i32 %id_bits, 2
  %id_e = icmp ne i32 %id_e0, 0
  br i1 %id_e, label %id_upd_e, label %tok_loop
id_upd_e:
  %ctm_id_e = getelementptr %struct.PbrtGfxState, ptr %st_id, i64 0, i32 13
  call void @pbrt_xform_identity(ptr %ctm_id_e)
  br label %tok_loop

do_translate:
  %tx = call float @pbrt_lex_next_f32(ptr %lex)
  %ty = call float @pbrt_lex_next_f32(ptr %lex)
  %tz = call float @pbrt_lex_next_f32(ptr %lex)
  %tv = call %struct.Vec3f @pbrt_vec3_make(float %tx, float %ty, float %tz)
  call void @pbrt_xform_translate(%struct.Vec3f %tv, ptr %xf)
  call void @ctm_concat(ptr %ctx, ptr %xf)
  br label %tok_loop

do_scale:
  %sx = call float @pbrt_lex_next_f32(ptr %lex)
  %sy = call float @pbrt_lex_next_f32(ptr %lex)
  %sz = call float @pbrt_lex_next_f32(ptr %lex)
  call void @pbrt_xform_scale(float %sx, float %sy, float %sz, ptr %xf)
  ; The scale constructor substitutes identity for zero axes and for
  ; finite values whose reciprocals overflow.
  %scale_y = getelementptr float, ptr %xf, i64 5
  %scale_z = getelementptr float, ptr %xf, i64 10
  %stored_x = load float, ptr %xf, align 4
  %stored_y = load float, ptr %scale_y, align 4
  %stored_z = load float, ptr %scale_z, align 4
  %sx_ok = fcmp oeq float %stored_x, %sx
  %sy_ok = fcmp oeq float %stored_y, %sy
  %sz_ok = fcmp oeq float %stored_z, %sz
  %xy_ok = and i1 %sx_ok, %sy_ok
  %scale_ok = and i1 %xy_ok, %sz_ok
  br i1 %scale_ok, label %apply_scale, label %invalid_scale
invalid_scale:
  call void @invalid_inverse(ptr %ctx, ptr %xf)
  br label %apply_scale
apply_scale:
  call void @ctm_concat(ptr %ctx, ptr %xf)
  br label %tok_loop

do_rotate:
  %ang = call float @pbrt_lex_next_f32(ptr %lex)
  %ax = call float @pbrt_lex_next_f32(ptr %lex)
  %ay = call float @pbrt_lex_next_f32(ptr %lex)
  %az = call float @pbrt_lex_next_f32(ptr %lex)
  %av = call %struct.Vec3f @pbrt_vec3_make(float %ax, float %ay, float %az)
  call void @pbrt_xform_rotate_deg(float %ang, %struct.Vec3f %av, ptr %xf)
  %axis_sq = call float @pbrt_vec3_len_sq(%struct.Vec3f %av)
  %axis_nonzero = fcmp ogt float %axis_sq, 0.0
  %axis_finite = call i1 @camera_finite3(%struct.Vec3f %av)
  %axis_ok = and i1 %axis_nonzero, %axis_finite
  br i1 %axis_ok, label %apply_rotation, label %invalid_rotation
invalid_rotation:
  call void @invalid_inverse(ptr %ctx, ptr %xf)
  br label %apply_rotation
apply_rotation:
  call void @ctm_concat(ptr %ctx, ptr %xf)
  br label %tok_loop

do_lookat:
  %ex = call float @pbrt_lex_next_f32(ptr %lex)
  %ey = call float @pbrt_lex_next_f32(ptr %lex)
  %ez = call float @pbrt_lex_next_f32(ptr %lex)
  %lx = call float @pbrt_lex_next_f32(ptr %lex)
  %ly = call float @pbrt_lex_next_f32(ptr %lex)
  %lz = call float @pbrt_lex_next_f32(ptr %lex)
  %ux = call float @pbrt_lex_next_f32(ptr %lex)
  %uy = call float @pbrt_lex_next_f32(ptr %lex)
  %uz = call float @pbrt_lex_next_f32(ptr %lex)
  %ev = call %struct.Vec3f @pbrt_vec3_make(float %ex, float %ey, float %ez)
  %lv = call %struct.Vec3f @pbrt_vec3_make(float %lx, float %ly, float %lz)
  %uv = call %struct.Vec3f @pbrt_vec3_make(float %ux, float %uy, float %uz)
  %view_ok = call i1 @pbrt_try_xform_look_at(%struct.Vec3f %ev, %struct.Vec3f %lv, %struct.Vec3f %uv, ptr %xf)
  br i1 %view_ok, label %check_up, label %invalid_view
check_up:
  ; Separately normalizing proportional vectors can invent a nonzero
  ; cross product. Check the original inputs without losing tiny products.
  %view_delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %lv, %struct.Vec3f %ev)
  %view_axis = call %struct.Vec3f @pbrt_cross_for_direction(%struct.Vec3f %uv, %struct.Vec3f %view_delta)
  %view_length2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %view_axis)
  %independent = fcmp ogt float %view_length2, 0.0
  br i1 %independent, label %apply_lookat, label %invalid_view
invalid_view:
  call void @invalid_inverse(ptr %ctx, ptr %xf)
  br label %apply_lookat
apply_lookat:
  call void @ctm_concat(ptr %ctx, ptr %xf)
  br label %tok_loop

do_xform:
  call void @parse_matrix16(ptr %ctx, ptr %lex, ptr %xf)
  %st_xf = call ptr @cur_state(ptr %ctx)
  %xf_bits_p = getelementptr %struct.PbrtGfxState, ptr %st_xf, i64 0, i32 12
  %xf_bits = load i32, ptr %xf_bits_p, align 4
  %xf_s0 = and i32 %xf_bits, 1
  %xf_s = icmp ne i32 %xf_s0, 0
  br i1 %xf_s, label %xf_upd_s, label %xf_chk_e
xf_upd_s:
  %ctm_xf = getelementptr %struct.PbrtGfxState, ptr %st_xf, i64 0, i32 0
  call void @llvm.memcpy.p0.p0.i64(ptr %ctm_xf, ptr %xf, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  br label %xf_chk_e
xf_chk_e:
  %xf_e0 = and i32 %xf_bits, 2
  %xf_e = icmp ne i32 %xf_e0, 0
  br i1 %xf_e, label %xf_upd_e, label %tok_loop
xf_upd_e:
  %ctm_xf_e = getelementptr %struct.PbrtGfxState, ptr %st_xf, i64 0, i32 13
  call void @llvm.memcpy.p0.p0.i64(ptr %ctm_xf_e, ptr %xf, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  br label %tok_loop

do_concat:
  call void @parse_matrix16(ptr %ctx, ptr %lex, ptr %xf)
  call void @ctm_concat(ptr %ctx, ptr %xf)
  br label %tok_loop

do_coordsys:
  %cs_nm1 = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %st_cs1 = call ptr @cur_state(ptr %ctx)
  %ctm_cs1 = getelementptr %struct.PbrtGfxState, ptr %st_cs1, i64 0, i32 0
  %ctm_cs1_e = getelementptr %struct.PbrtGfxState, ptr %st_cs1, i64 0, i32 13
  call void @coordsys_set(ptr %ctx, ptr %cs_nm1, ptr %ctm_cs1, ptr %ctm_cs1_e)
  br label %reset_arena

do_coordsysxf:
  %cs_nm2 = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %st_cs2 = call ptr @cur_state(ptr %ctx)
  %ctm_cs2 = getelementptr %struct.PbrtGfxState, ptr %st_cs2, i64 0, i32 0
  %ctm_cs2_e = getelementptr %struct.PbrtGfxState, ptr %st_cs2, i64 0, i32 13
  call void @coordsys_apply(ptr %ctx, ptr %cs_nm2, ptr %ctm_cs2, ptr %ctm_cs2_e)
  br label %reset_arena

do_rev:
  %st_rv = call ptr @cur_state(ptr %ctx)
  %rvp = getelementptr %struct.PbrtGfxState, ptr %st_rv, i64 0, i32 6
  %rv0 = load i32, ptr %rvp, align 4
  %rv1 = xor i32 %rv0, 1
  store i32 %rv1, ptr %rvp, align 4
  br label %tok_loop

; --- Attribute / Transform Stacks ---
do_ab:
  %spp_ab = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %sp_ab = load i32, ptr %spp_ab, align 4
  %can_push = icmp slt i32 %sp_ab, 63
  br i1 %can_push, label %ab_push, label %cleanup_fail
ab_push:
  %sp_ab1 = add i32 %sp_ab, 1
  %s0_64 = sext i32 %sp_ab to i64
  %s1_64 = sext i32 %sp_ab1 to i64
  %src_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 %s0_64
  %dst_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 %s1_64
  %gszp = getelementptr %struct.PbrtGfxState, ptr null, i64 1
  %gsz = ptrtoint ptr %gszp to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_s, ptr %src_s, i64 %gsz, i1 false)
  store i32 %sp_ab1, ptr %spp_ab, align 4
  br label %tok_loop

do_ae:
  %spp_ae = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %sp_ae = load i32, ptr %spp_ae, align 4
  %can_pop = icmp sgt i32 %sp_ae, 0
  %sp_ae1 = sub i32 %sp_ae, 1
  %nsp_ae = select i1 %can_pop, i32 %sp_ae1, i32 0
  store i32 %nsp_ae, ptr %spp_ae, align 4
  br label %tok_loop

do_tb:
  %xsp_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 5
  %xsp = load i32, ptr %xsp_p, align 4
  %ok_xp = icmp slt i32 %xsp, 64
  br i1 %ok_xp, label %tb_push, label %cleanup_fail
tb_push:
  %st_tb = call ptr @cur_state(ptr %ctx)
  %ctm_tb = getelementptr %struct.PbrtGfxState, ptr %st_tb, i64 0, i32 0
  %ctm_tb_e = getelementptr %struct.PbrtGfxState, ptr %st_tb, i64 0, i32 13
  %bits_tb_p = getelementptr %struct.PbrtGfxState, ptr %st_tb, i64 0, i32 12
  %bits_tb = load i32, ptr %bits_tb_p, align 4
  %x64 = sext i32 %xsp to i64
  %xdst = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 4, i64 %x64
  %xedst = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 72, i64 %x64
  %xbdst = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 73, i64 %x64
  call void @llvm.memcpy.p0.p0.i64(ptr %xdst, ptr %ctm_tb, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %xedst, ptr %ctm_tb_e, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  store i32 %bits_tb, ptr %xbdst, align 4
  %xsp1 = add i32 %xsp, 1
  store i32 %xsp1, ptr %xsp_p, align 4
  br label %tok_loop

do_te:
  %xsp_e = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 5
  %xse = load i32, ptr %xsp_e, align 4
  %ok_xe = icmp sgt i32 %xse, 0
  br i1 %ok_xe, label %te_pop, label %tok_loop
te_pop:
  %xse1 = sub i32 %xse, 1
  store i32 %xse1, ptr %xsp_e, align 4
  %xe64 = sext i32 %xse1 to i64
  %xsrc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 4, i64 %xe64
  %xesrc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 72, i64 %xe64
  %xbsrc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 73, i64 %xe64
  %st_te = call ptr @cur_state(ptr %ctx)
  %ctm_te = getelementptr %struct.PbrtGfxState, ptr %st_te, i64 0, i32 0
  %ctm_te_e = getelementptr %struct.PbrtGfxState, ptr %st_te, i64 0, i32 13
  %bits_te_p = getelementptr %struct.PbrtGfxState, ptr %st_te, i64 0, i32 12
  %bits_te = load i32, ptr %xbsrc, align 4
  call void @llvm.memcpy.p0.p0.i64(ptr %ctm_te, ptr %xsrc, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %ctm_te_e, ptr %xesrc, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  store i32 %bits_te, ptr %bits_te_p, align 4
  br label %tok_loop

; --- WorldBegin ---
do_wb:
  %wb_ok = call i32 @commit_camera_film(ptr %ctx)
  %wb_bad = icmp eq i32 %wb_ok, 0
  br i1 %wb_bad, label %cleanup_fail, label %wb_cont
wb_cont:
  %iw_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 15
  store i32 1, ptr %iw_p, align 4
  ; Reset CTM (start & end) and active transform bits for world block
  %st_wb = call ptr @cur_state(ptr %ctx)
  %ctm_wb = getelementptr %struct.PbrtGfxState, ptr %st_wb, i64 0, i32 0
  %ctm_wb_e = getelementptr %struct.PbrtGfxState, ptr %st_wb, i64 0, i32 13
  %bits_wb_p = getelementptr %struct.PbrtGfxState, ptr %st_wb, i64 0, i32 12
  call void @pbrt_xform_identity(ptr %ctm_wb)
  call void @pbrt_xform_identity(ptr %ctm_wb_e)
  call void @coordsys_set(ptr %ctx, ptr @k_world_cs, ptr %ctm_wb, ptr %ctm_wb_e)
  store i32 3, ptr %bits_wb_p, align 4
  br label %tok_loop

; --- Camera ---
do_cam:
  %cam_location = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 86
  %cam_saved = call i1 @keep_directive_location(ptr %cam_location, ptr %path, ptr %lex, i64 6)
  br i1 %cam_saved, label %read_cam, label %cleanup_fail
read_cam:
  %cam_t = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %st_cam = call ptr @cur_state(ptr %ctx)
  ; Camera captures the current outside medium. Later interfaces can
  ; change the world without changing the medium of the primary ray.
  %outside_p = getelementptr %struct.PbrtGfxState, ptr %st_cam, i64 0, i32 8
  %camera_medium = load i32, ptr %outside_p, align 4
  %cmed_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 23
  store i32 %camera_medium, ptr %cmed_p, align 4
  %ctm_cam = getelementptr %struct.PbrtGfxState, ptr %st_cam, i64 0, i32 0
  ; worldFromCamera = Inverse(ctm): swap m and mInv!
  %cwfc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 17
  %cm_src = getelementptr %struct.Transform, ptr %ctm_cam, i64 0, i32 0
  %ci_src = getelementptr %struct.Transform, ptr %ctm_cam, i64 0, i32 1
  %wm_dst = getelementptr %struct.Transform, ptr %cwfc, i64 0, i32 0
  %wi_dst = getelementptr %struct.Transform, ptr %cwfc, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %wm_dst, ptr %ci_src, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %wi_dst, ptr %cm_src, i64 ptrtoint (ptr getelementptr (%struct.SquareMatrix4, ptr null, i32 1) to i64), i1 false)
  call void @snapshot_render_space(ptr %ctx, ptr %st_cam, ptr %cwfc)

  %is_ortho = call i32 @lml_str_eq(ptr %cam_t, ptr @k_orthographic)
  %is_sph = call i32 @lml_str_eq(ptr %cam_t, ptr @k_spherical)
  %is_real = call i32 @lml_str_eq(ptr %cam_t, ptr @k_realistic)
  call void @clear_lens_paths(ptr %ctx)
  %bo = icmp ne i32 %is_ortho, 0
  %bs = icmp ne i32 %is_sph, 0
  %br = icmp ne i32 %is_real, 0
  %ck1 = select i1 %bo, i32 1, i32 0
  %ck2 = select i1 %bs, i32 2, i32 %ck1
  %ckp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 16
  br i1 %br, label %cam_real, label %cam_std_k
cam_real:
  call void @read_lens_parameters(ptr %ctx, ptr %pl)
  store i32 3, ptr %ckp, align 4
  br label %cam_params
cam_std_k:
  store i32 %ck2, ptr %ckp, align 4
  br label %cam_params
cam_params:
  %fov_raw = call float @pbrt_pl_get_float(ptr %pl, ptr @k_fov, float 90.0)
  br i1 %bs, label %cam_sph_map, label %cam_fov_ok
cam_sph_map:
  %sm_s = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_mapping, ptr null)
  %has_sm = icmp ne ptr %sm_s, null
  br i1 %has_sm, label %cam_sph_eq, label %cam_fov_ok
cam_sph_eq:
  %is_eqr = call i32 @lml_str_eq(ptr %sm_s, ptr @k_equirectangular)
  %beqr = icmp ne i32 %is_eqr, 0
  %sph_f = select i1 %beqr, float -1.0, float 0.0
  br label %cam_fov_ok
cam_fov_ok:
  %fov = phi float [ %fov_raw, %cam_params ], [ 0.0, %cam_sph_map ], [ %sph_f, %cam_sph_eq ]
  %lr = call float @pbrt_pl_get_float(ptr %pl, ptr @k_lensradius, float 0.0)
  %fd = call float @pbrt_pl_get_float(ptr %pl, ptr @k_focaldistance, float f0x49742400)
  %s0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_shutteropen, float 0.0)
  %s1 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_shutterclose, float 1.0)
  %cfovp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 18
  %clrp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 19
  %cfdp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 20
  %cs0p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 21
  %cs1p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 22
  store float %fov, ptr %cfovp, align 4
  store float %lr, ptr %clrp, align 4
  store float %fd, ptr %cfdp, align 4
  store float %s0, ptr %cs0p, align 4
  store float %s1, ptr %cs1p, align 4

  ; Optional screenwindow [4] (clear prior declaration first)
  %hswp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 24
  store i32 0, ptr %hswp, align 4
  %swf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_screenwindow, ptr %arr_cnt)
  %swcnt = load i32, ptr %arr_cnt, align 4
  %has_sw = icmp ne ptr %swf, null
  %cnt_sw = icmp sge i32 %swcnt, 4
  %ok_sw = and i1 %has_sw, %cnt_sw
  br i1 %ok_sw, label %st_sw, label %cam_done
st_sw:
  %vsw0 = load float, ptr %swf, align 4
  %ps1 = getelementptr float, ptr %swf, i64 1
  %ps2 = getelementptr float, ptr %swf, i64 2
  %ps3 = getelementptr float, ptr %swf, i64 3
  %vsw1 = load float, ptr %ps1, align 4
  %vsw2 = load float, ptr %ps2, align 4
  %vsw3 = load float, ptr %ps3, align 4
  %sw0p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 25
  %sw1p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 26
  %sw2p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 27
  %sw3p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 28
  store i32 1, ptr %hswp, align 4
  store float %vsw0, ptr %sw0p, align 4
  store float %vsw1, ptr %sw1p, align 4
  store float %vsw2, ptr %sw2p, align 4
  store float %vsw3, ptr %sw3p, align 4
  br label %cam_done
cam_done:
  br label %reset_arena

; --- Sampler ---
do_samp:
  %st_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %e1 = call i32 @lml_str_eq(ptr %st_s, ptr @k_independent)
  %e1b = call i32 @lml_str_eq(ptr %st_s, ptr @k_random)
  %e2 = call i32 @lml_str_eq(ptr %st_s, ptr @k_halton)
  %e3 = call i32 @lml_str_eq(ptr %st_s, ptr @k_sobol)
  %e4 = call i32 @lml_str_eq(ptr %st_s, ptr @k_paddedsobol)
  %e5 = call i32 @lml_str_eq(ptr %st_s, ptr @k_pmj02bn)
  %e6 = call i32 @lml_str_eq(ptr %st_s, ptr @k_stratified)
  %o1 = or i32 %e1, %e1b
  %b1 = icmp ne i32 %o1, 0
  %b2 = icmp ne i32 %e2, 0
  %b3 = icmp ne i32 %e3, 0
  %b4 = icmp ne i32 %e4, 0
  %b5 = icmp ne i32 %e5, 0
  %b6 = icmp ne i32 %e6, 0
  %sk1 = select i1 %b1, i32 1, i32 0
  %sk2 = select i1 %b2, i32 2, i32 %sk1
  %sk3 = select i1 %b3, i32 3, i32 %sk2
  %sk4 = select i1 %b4, i32 4, i32 %sk3
  %sk5 = select i1 %b5, i32 5, i32 %sk4
  %sk6 = select i1 %b6, i32 6, i32 %sk5
  %sc_sk = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %sc_spp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %sc_seed = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  store i32 %sk6, ptr %sc_sk, align 4
  %sam_default_spp = select i1 %b1, i32 4, i32 16
  %sam_pixel_spp = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_pixelsamples, i32 %sam_default_spp)
  %sam_xs = call i32 @pbrt_pl_get_int(ptr %pl, ptr @sam_xsamples, i32 4)
  %sam_ys = call i32 @pbrt_pl_get_int(ptr %pl, ptr @sam_ysamples, i32 4)
  %sam_jitter = call i32 @pbrt_pl_get_int(ptr %pl, ptr @sam_jitter, i32 1)
  %sam_no_jitter = icmp eq i32 %sam_jitter, 0
  %sam_no_jitter_i = zext i1 %sam_no_jitter to i32
  %sam_x64 = zext i32 %sam_xs to i64
  %sam_y64 = zext i32 %sam_ys to i64
  %sam_cells64 = mul i64 %sam_x64, %sam_y64
  %sam_cells = trunc i64 %sam_cells64 to i32
  %sam_last_cell = sub i64 %sam_cells64, 1
  %sam_bad_grid = icmp uge i64 %sam_last_cell, 1073741824
  %sam_bad_strat = and i1 %b6, %sam_bad_grid
  %spp = select i1 %b6, i32 %sam_cells, i32 %sam_pixel_spp
  %sam_grid_x = select i1 %b6, i32 %sam_xs, i32 0
  %sam_default_rand = select i1 %b2, ptr @sam_permutedigits, ptr @sam_fastowen
  %sam_random = call ptr @pbrt_pl_get_str(ptr %pl, ptr @sam_randomization, ptr %sam_default_rand)
  %sam_is_raw = call i32 @lml_str_eq(ptr %sam_random, ptr @sam_none)
  %sam_is_perm = call i32 @lml_str_eq(ptr %sam_random, ptr @sam_permutedigits)
  %sam_is_fast = call i32 @lml_str_eq(ptr %sam_random, ptr @sam_fastowen)
  %sam_is_owen = call i32 @lml_str_eq(ptr %sam_random, ptr @sam_owen)
  %sam_raw_mode = icmp ne i32 %sam_is_raw, 0
  %sam_perm_mode = icmp ne i32 %sam_is_perm, 0
  %sam_fast_mode = icmp ne i32 %sam_is_fast, 0
  %sam_owen_mode = icmp ne i32 %sam_is_owen, 0
  %sam_r1 = select i1 %sam_owen_mode, i32 3, i32 -1
  %sam_r2 = select i1 %sam_fast_mode, i32 2, i32 %sam_r1
  %sam_r3 = select i1 %sam_perm_mode, i32 1, i32 %sam_r2
  %sam_rmode = select i1 %sam_raw_mode, i32 0, i32 %sam_r3
  %sam_unknown_mode = icmp slt i32 %sam_rmode, 0
  %sam_bad_halton = and i1 %b2, %sam_fast_mode
  %sam_bad_random = or i1 %sam_unknown_mode, %sam_bad_halton
  %sam_not_qmc0 = or i1 %b1, %b6
  %sam_not_qmc = or i1 %sam_not_qmc0, %b5
  %sam_bad_qmc = select i1 %sam_not_qmc, i1 false, i1 %sam_bad_random
  %sam_invalid_samp = or i1 %sam_bad_strat, %sam_bad_qmc
  br i1 %sam_invalid_samp, label %fail_sampler, label %store_sampler
fail_sampler:
  call void @pbrt_err(ptr @sam_error)
  br label %cleanup_fail
store_sampler:
  %sam_sc_rand = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 45
  %sam_sc_nx = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 46
  %sam_sc_nj = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 47
  ; Defer --quick until the final sampler, integrator and CLI --spp are known.
  store i32 %sam_rmode, ptr %sam_sc_rand, align 4
  store i32 %sam_grid_x, ptr %sam_sc_nx, align 4
  store i32 %sam_no_jitter_i, ptr %sam_sc_nj, align 4
  %samp_def_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 67
  %samp_def = load i32, ptr %samp_def_p, align 4
  %sd = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_seed, i32 %samp_def)
  store i32 %spp, ptr %sc_spp, align 4
  store i32 %sd, ptr %sc_seed, align 4
  %sam_sd_arg = call ptr @pbrt_pl_find(ptr %pl, ptr @k_seed)
  %sam_explicit = icmp ne ptr %sam_sd_arg, null
  %sam_seed_set = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 83
  store i1 %sam_explicit, ptr %sam_seed_set, align 1
  br label %reset_arena

; --- Integrator ---
do_int:
  %int_location = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 77
  %saved_loc = call i1 @keep_directive_location(ptr %int_location, ptr %path, ptr %lex, i64 10)
  br i1 %saved_loc, label %read_int, label %cleanup_fail
read_int:
  %it_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %i_vp = call i32 @lml_str_eq(ptr %it_s, ptr @k_volpath)
  %i_sp = call i32 @lml_str_eq(ptr %it_s, ptr @k_simplepath)
  %i_sv = call i32 @lml_str_eq(ptr %it_s, ptr @k_simplevolpath)
  %i_ao1 = call i32 @lml_str_eq(ptr %it_s, ptr @k_ao)
  %i_ao2 = call i32 @lml_str_eq(ptr %it_s, ptr @k_ao_short)
  %i_ao = or i32 %i_ao1, %i_ao2
  %i_lp = call i32 @lml_str_eq(ptr %it_s, ptr @k_lightpath)
  %i_rw = call i32 @lml_str_eq(ptr %it_s, ptr @k_randomwalk)
  %i_bd = call i32 @lml_str_eq(ptr %it_s, ptr @k_bdpt)
  %i_ml = call i32 @lml_str_eq(ptr %it_s, ptr @k_mlt)
  %i_pm = call i32 @lml_str_eq(ptr %it_s, ptr @k_sppm)
  %bv = icmp ne i32 %i_vp, 0
  %bsp2 = icmp ne i32 %i_sp, 0
  %bsv = icmp ne i32 %i_sv, 0
  %bao = icmp ne i32 %i_ao, 0
  %blp = icmp ne i32 %i_lp, 0
  %brw = icmp ne i32 %i_rw, 0
  %bbd = icmp ne i32 %i_bd, 0
  %bml = icmp ne i32 %i_ml, 0
  %bpm = icmp ne i32 %i_pm, 0
  %ik2 = select i1 %bv, i32 1, i32 0
  %ik3 = select i1 %bsp2, i32 2, i32 %ik2
  %ik4 = select i1 %bsv, i32 3, i32 %ik3
  %ik5 = select i1 %bao, i32 4, i32 %ik4
  %ik6 = select i1 %blp, i32 5, i32 %ik5
  %ik7 = select i1 %brw, i32 6, i32 %ik6
  %ik8 = select i1 %bbd, i32 7, i32 %ik7
  %ik9 = select i1 %bml, i32 8, i32 %ik8
  %ik_pm = select i1 %bpm, i32 9, i32 %ik9
  %is_fn = call i32 @lml_str_eq(ptr %it_s, ptr @k_function)
  %bfn = icmp ne i32 %is_fn, 0
  %ik10 = select i1 %bfn, i32 10, i32 %ik_pm
  ; Kind zero is also the existing Wavefront fallback. Keep a separate
  ; owned copy only if the spelling was not "path". A later valid
  ; Integrator clears that name before its parameter arena is released.
  %int_is_zero = icmp eq i32 %ik10, 0
  %int_path = call i32 @lml_str_eq(ptr %it_s, ptr @k_path)
  %int_not_path = icmp eq i32 %int_path, 0
  %int_unknown = and i1 %int_is_zero, %int_not_path
  %int_unknown_name = select i1 %int_unknown, ptr %it_s, ptr null
  %int_name_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 87
  %int_kept = call i1 @replace_integrator_text(ptr %int_name_p, ptr %int_unknown_name)
  br i1 %int_kept, label %int_store, label %cleanup_fail
int_store:
  %sc_ik = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %sc_md = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %sc_ls = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 6
  %sc_ei = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %sc_ef = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  store i32 %ik10, ptr %sc_ik, align 4
  %md = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_maxdepth, i32 5)
  store i32 %md, ptr %sc_md, align 4
  store i32 0, ptr %sc_ei, align 4
  store float 0.0, ptr %sc_ef, align 4
  ; MLT uses extra_int for bootstrap count; keep the walk flag independent.
  %walk_reg_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 49
  %reg_v = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_regularize, i32 0)
  %reg_b = icmp ne i32 %reg_v, 0
  %reg_i = zext i1 %reg_b to i32
  store i32 %reg_i, ptr %walk_reg_p, align 4
  switch i32 %ik10, label %int_chk_ls [
    i32 0, label %int_p_path
    i32 1, label %int_p_path
    i32 2, label %int_p_sp
    i32 4, label %int_p_ao
    i32 7, label %int_p_bdpt
    i32 8, label %int_p_mlt
    i32 9, label %int_p_sppm
    i32 10, label %int_p_function
  ]
int_p_function:
  %skipbad = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_skipbad, i32 1)
  store i32 %skipbad, ptr %sc_ei, align 4
  %fn_saved = call i1 @keep_function_options(ptr %sc, ptr %pl)
  br i1 %fn_saved, label %int_chk_ls, label %cleanup_fail
int_p_path:
  store i32 %reg_i, ptr %sc_ei, align 4
  br label %int_chk_ls
int_p_sp:
  %sl_v = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_samplelights, i32 1)
  %sb_v = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_samplebsdf, i32 1)
  %sl_off = icmp eq i32 %sl_v, 0
  %sb_off = icmp eq i32 %sb_v, 0
  %sl_bit = select i1 %sl_off, i32 1, i32 0
  %sb_bit = select i1 %sb_off, i32 2, i32 0
  %sp_flags = or i32 %sl_bit, %sb_bit
  store i32 %sp_flags, ptr %sc_ei, align 4
  br label %int_chk_ls
int_p_ao:
  %cs_v = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_cossample, i32 1)
  %cs_off = icmp eq i32 %cs_v, 0
  %ao_flag = select i1 %cs_off, i32 1, i32 0
  %ao_md = call float @pbrt_pl_get_float(ptr %pl, ptr @k_maxdistance, float 0.0)
  store i32 %ao_flag, ptr %sc_ei, align 4
  store float %ao_md, ptr %sc_ef, align 4
  br label %int_chk_ls
int_p_bdpt:
  %strat = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_visualizestrategies, i32 0)
  %weight = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_visualizeweights, i32 0)
  %strat_on = icmp ne i32 %strat, 0
  %weight_on = icmp ne i32 %weight, 0
  %strat_flag = zext i1 %strat_on to i32
  %weight_flag = select i1 %weight_on, i32 2, i32 0
  %diag_flags = or i32 %strat_flag, %weight_flag
  store i32 %diag_flags, ptr %sc_ei, align 4
  %diag_on = icmp ne i32 %diag_flags, 0
  %deep = icmp sgt i32 %md, 5
  %limit_depth = and i1 %diag_on, %deep
  %diag_depth = select i1 %limit_depth, i32 5, i32 %md
  store i32 %diag_depth, ptr %sc_md, align 4
  br label %int_chk_ls
int_p_mlt:
  %mlt_bs = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_bootstrapsamples, i32 100000)
  %mlt_sig = call float @pbrt_pl_get_float(ptr %pl, ptr @k_sigma, float f0x3C23D70A)
  %mlt_nc = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_chains, i32 1000)
  %mlt_lp = call float @pbrt_pl_get_float(ptr %pl, ptr @k_largestepprobability, float f0x3E99999A)
  %sc_nc = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %sc_lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 44
  store i32 %mlt_nc, ptr %sc_nc, align 4
  store float %mlt_lp, ptr %sc_lp, align 4
  store i32 %mlt_bs, ptr %sc_ei, align 4
  store float %mlt_sig, ptr %sc_ef, align 4
  %mlt_mpp = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_mutationsperpixel, i32 100)
  %ctx_mpp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 44
  store i32 %mlt_mpp, ptr %ctx_mpp, align 4
  br label %int_chk_ls
int_p_sppm:
  ; Field 43 is integrator-specific: MLT chain count or SPPM permutation seed.
  %sppm_def_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 67
  %sppm_def = load i32, ptr %sppm_def_p, align 4
  %sppm_seed = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_seed, i32 %sppm_def)
  %sppm_sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  store i32 %sppm_seed, ptr %sppm_sp, align 4
  %sppm_sd_arg = call ptr @pbrt_pl_find(ptr %pl, ptr @k_seed)
  %sppm_explicit = icmp ne ptr %sppm_sd_arg, null
  %sppm_seed_set = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 84
  store i1 %sppm_explicit, ptr %sppm_seed_set, align 1
  %sppm_ppi = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_photonsperiteration, i32 0)
  %sppm_rad = call float @pbrt_pl_get_float(ptr %pl, ptr @k_radius, float 1.0)
  store i32 %sppm_ppi, ptr %sc_ei, align 4
  store float %sppm_rad, ptr %sc_ef, align 4
  br label %int_chk_ls
int_chk_ls:
  %ls_s = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_lightsampler, ptr null)
  %has_ls = icmp ne ptr %ls_s, null
  br i1 %has_ls, label %set_ls, label %int_done
set_ls:
  %lsu = call i32 @lml_str_eq(ptr %ls_s, ptr @k_uniform)
  %lsp = call i32 @lml_str_eq(ptr %ls_s, ptr @k_power)
  %blsu = icmp ne i32 %lsu, 0
  %blsp = icmp ne i32 %lsp, 0
  %lse = call i32 @lml_str_eq(ptr %ls_s, ptr @k_exhaustive)
  %blse = icmp ne i32 %lse, 0
  %spatial = select i1 %blse, i32 3, i32 2
  %lsk0 = select i1 %blsu, i32 0, i32 %spatial
  %lsk = select i1 %blsp, i32 1, i32 %lsk0
  store i32 %lsk, ptr %sc_ls, align 4
  br label %int_done
int_done:
  br label %reset_arena

; --- Film ---
do_film:
  %ft_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %is_gb = call i32 @lml_str_eq(ptr %ft_s, ptr @k_gbuffer)
  %is_sp_f = call i32 @lml_str_eq(ptr %ft_s, ptr @k_spectral)
  %bgb = icmp ne i32 %is_gb, 0
  %bsp_f = icmp ne i32 %is_sp_f, 0
  %fk_0 = select i1 %bgb, i32 1, i32 0
  %fk_fin = select i1 %bsp_f, i32 2, i32 %fk_0
  %fkp_d = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 43
  ; Bit 3 opts out of HALF EXR output. A zero-initialized film defaults to HALF.
  %savefp16 = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_savefp16, i32 1)
  %float_exr = icmp eq i32 %savefp16, 0
  %exr_flag = select i1 %float_exr, i32 8, i32 0
  %coords = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_coordinatesystem, ptr @k_camera_cs)
  %camera_eq = call i32 @lml_str_eq(ptr %coords, ptr @k_camera_cs)
  %world_eq = call i32 @lml_str_eq(ptr %coords, ptr @k_world_cs)
  %world_out = icmp ne i32 %world_eq, 0
  %coordinate_ok = or i32 %camera_eq, %world_eq
  %bad_coord = icmp eq i32 %coordinate_ok, 0
  %reject_coord = and i1 %bgb, %bad_coord
  %world_bit = select i1 %world_out, i32 512, i32 0
  %coord_bits = select i1 %reject_coord, i32 1024, i32 %world_bit
  %storage = or i32 %fk_fin, %exr_flag
  %film_flags = or i32 %storage, %coord_bits
  store i32 %film_flags, ptr %fkp_d, align 4
  ; Capture the active color space at Film, not the last one in the world.
  %st_film = call ptr @cur_state(ptr %ctx)
  %f_cs_p = getelementptr %struct.PbrtGfxState, ptr %st_film, i64 0, i32 9
  %f_cs_val = load ptr, ptr %f_cs_p, align 8
  %buckets = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_nbuckets, i32 16)
  %lambda_min = call float @pbrt_pl_get_float(ptr %pl, ptr @k_lambdamin, float 360.0)
  %lambda_max = call float @pbrt_pl_get_float(ptr %pl, ptr @k_lambdamax, float 830.0)
  %fo1 = insertvalue %struct.FilmOptions zeroinitializer, ptr %f_cs_val, 1
  %fo2 = insertvalue %struct.FilmOptions %fo1, i32 %buckets, 2
  %fo3 = insertvalue %struct.FilmOptions %fo2, float %lambda_min, 3
  %fo4 = insertvalue %struct.FilmOptions %fo3, float %lambda_max, 4
  %fo_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 66
  store %struct.FilmOptions %fo4, ptr %fo_p, align 8
  %fn_f = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_filename, ptr null)
  %has_fnf = icmp ne ptr %fn_f, null
  br i1 %has_fnf, label %st_ofn, label %film_res
st_ofn:
  %sc_of = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %old_of = load ptr, ptr %sc_of, align 8
  call void @lml_free(ptr %old_of)
  %dup_of = call ptr @pbrt_strdup(ptr %fn_f)
  store ptr %dup_of, ptr %sc_of, align 8
  br label %film_res
film_res:
  %xr = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_xresolution, i32 1280)
  %yr = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_yresolution, i32 720)
  %mc = call float @pbrt_pl_get_float(ptr %pl, ptr @k_maxcomponentvalue, float f0x7F800000)
  %f_iso = call float @pbrt_pl_get_float(ptr %pl, ptr @k_iso, float 100.0)
  %f_diag = call float @pbrt_pl_get_float(ptr %pl, ptr @k_diagonal, float 35.0)
  %f_diag_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 69
  store float %f_diag, ptr %f_diag_p, align 4
  %f_wb0 = call float @pbrt_pl_get_float(ptr %pl, ptr @k_whitebalance, float 0.0)
  %f_sens = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_sensor, ptr @k_cie1931)
  %f_sid = call i32 @pbrt_film_lookup_sensor_id(ptr %f_sens)
  %is_cie = call i32 @lml_str_eq(ptr %f_sens, ptr @k_cie1931)
  %not_cie = icmp eq i32 %is_cie, 0
  %wb_is0 = fcmp oeq float %f_wb0, 0.0
  %def_wb = and i1 %not_cie, %wb_is0
  %f_wb = select i1 %def_wb, float 6500.0, float %f_wb0
  %fwp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 29
  %fhp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 30
  %fmcp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 41
  %fisop = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 47
  %fwbp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 56
  %fsidp = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 62
  store i32 %xr, ptr %fwp, align 4
  store i32 %yr, ptr %fhp, align 4
  store float %mc, ptr %fmcp, align 4
  store float %f_iso, ptr %fisop, align 4
  store float %f_wb, ptr %fwbp, align 4
  store i32 %f_sid, ptr %fsidp, align 4

  ; Clear prior Film cropwindow / pixelbounds on re-declaration
  %f_hc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 31
  %f_hpb = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 36
  store i32 0, ptr %f_hc, align 4
  store i32 0, ptr %f_hpb, align 4

  %cwf = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_cropwindow, ptr %arr_cnt)
  %cwc = load i32, ptr %arr_cnt, align 4
  %hcw = icmp ne ptr %cwf, null
  %ccw = icmp sge i32 %cwc, 4
  %ok_cw = and i1 %hcw, %ccw
  br i1 %ok_cw, label %st_cw, label %chk_pb
st_cw:
  %cw0 = load float, ptr %cwf, align 4
  %cp1 = getelementptr float, ptr %cwf, i64 1
  %cp2 = getelementptr float, ptr %cwf, i64 2
  %cp3 = getelementptr float, ptr %cwf, i64 3
  %cw1 = load float, ptr %cp1, align 4
  %cw2 = load float, ptr %cp2, align 4
  %cw3 = load float, ptr %cp3, align 4
  %f_cx0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 32
  %f_cx1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 33
  %f_cy0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 34
  %f_cy1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 35
  store i32 1, ptr %f_hc, align 4
  store float %cw0, ptr %f_cx0, align 4
  store float %cw1, ptr %f_cx1, align 4
  store float %cw2, ptr %f_cy0, align 4
  store float %cw3, ptr %f_cy1, align 4
  br label %chk_pb
chk_pb:
  %pbi = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_pixelbounds, ptr %arr_cnt)
  %pbc = load i32, ptr %arr_cnt, align 4
  %hpb = icmp ne ptr %pbi, null
  %cpb = icmp sge i32 %pbc, 4
  %ok_pb = and i1 %hpb, %cpb
  br i1 %ok_pb, label %st_pb, label %film_done
st_pb:
  %pb0 = load i32, ptr %pbi, align 4
  %pp1 = getelementptr i32, ptr %pbi, i64 1
  %pp2 = getelementptr i32, ptr %pbi, i64 2
  %pp3 = getelementptr i32, ptr %pbi, i64 3
  %pb1 = load i32, ptr %pp1, align 4
  %pb2 = load i32, ptr %pp2, align 4
  %pb3 = load i32, ptr %pp3, align 4
  %f_px0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 37
  %f_px1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 38
  %f_py0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 39
  %f_py1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 40
  store i32 1, ptr %f_hpb, align 4
  store i32 %pb0, ptr %f_px0, align 4
  store i32 %pb1, ptr %f_px1, align 4
  store i32 %pb2, ptr %f_py0, align 4
  store i32 %pb3, ptr %f_py1, align 4
  br label %film_done
film_done:
  br label %reset_arena

; --- PixelFilter ---
do_pf:
  %pf_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %flt = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 42
  %fl0 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %fl1 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %fl2 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %fl3 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %fl4 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  %fb = call i32 @lml_str_eq(ptr %pf_s, ptr @k_box)
  %ft = call i32 @lml_str_eq(ptr %pf_s, ptr @k_triangle)
  %fg = call i32 @lml_str_eq(ptr %pf_s, ptr @k_gaussian)
  %fm = call i32 @lml_str_eq(ptr %pf_s, ptr @k_mitchell)
  %fs2 = call i32 @lml_str_eq(ptr %pf_s, ptr @k_sinc)
  %bfb = icmp ne i32 %fb, 0
  %bft = icmp ne i32 %ft, 0
  %bfg = icmp ne i32 %fg, 0
  %bfm = icmp ne i32 %fm, 0
  %bfs = icmp ne i32 %fs2, 0
  %fk2 = select i1 %bfb, i32 0, i32 2
  %fk3 = select i1 %bft, i32 1, i32 %fk2
  %fk4 = select i1 %bfg, i32 2, i32 %fk3
  %fk5 = select i1 %bfm, i32 3, i32 %fk4
  %fk6 = select i1 %bfs, i32 4, i32 %fk5
  store i32 %fk6, ptr %fl0, align 4
  %dr = select i1 %bfb, float 0.5, float 1.5
  %dr2 = select i1 %bft, float 2.0, float %dr
  %dr3 = select i1 %bfm, float 2.0, float %dr2
  %dr4 = select i1 %bfs, float 4.0, float %dr3
  %rad_f = call float @pbrt_pl_get_float(ptr %pl, ptr @k_radius, float %dr4)
  %xrad = call float @pbrt_pl_get_float(ptr %pl, ptr @k_xradius, float %rad_f)
  %yrad = call float @pbrt_pl_get_float(ptr %pl, ptr @k_yradius, float %rad_f)
  store float %xrad, ptr %fl1, align 4
  store float %yrad, ptr %fl2, align 4
  %sig = call float @pbrt_pl_get_float(ptr %pl, ptr @k_sigma, float 0.5)
  %mB = call float @pbrt_pl_get_float(ptr %pl, ptr @k_B, float f0x3EAAAAAB)
  %mC = call float @pbrt_pl_get_float(ptr %pl, ptr @k_C, float f0x3EAAAAAB)
  %tau = call float @pbrt_pl_get_float(ptr %pl, ptr @k_tau, float 3.0)
  %p0_f0 = select i1 %bfm, float %mB, float %sig
  %p0_f = select i1 %bfs, float %tau, float %p0_f0
  store float %p0_f, ptr %fl3, align 4
  store float %mC, ptr %fl4, align 4
  br label %reset_arena

; --- Accelerator ---
do_acc:
  %ac_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %method = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_splitmethod, ptr @k_sah)
  %ak_k = call i32 @lml_str_eq(ptr %ac_s, ptr @k_kdtree)
  %ak_h = call i32 @lml_str_eq(ptr %ac_s, ptr @k_hlbvh)
  %ak_h2 = call i32 @lml_str_eq(ptr %method, ptr @k_hlbvh)
  %ak_e = call i32 @lml_str_eq(ptr %method, ptr @k_equal)
  %ak_m = call i32 @lml_str_eq(ptr %method, ptr @k_middle)
  %bak = icmp ne i32 %ak_k, 0
  %ak_hh = or i32 %ak_h, %ak_h2
  %bah = icmp ne i32 %ak_hh, 0
  %bae = icmp ne i32 %ak_e, 0
  %bam = icmp ne i32 %ak_m, 0
  %ak0 = select i1 %bam, i32 4, i32 0
  %ak1 = select i1 %bae, i32 3, i32 %ak0
  %ak2 = select i1 %bah, i32 2, i32 %ak1
  %ak = select i1 %bak, i32 1, i32 %ak2
  %max_key = select i1 %bak, ptr @k_maxprims, ptr @k_maxnodeprims
  %max_default = select i1 %bak, i32 1, i32 4
  %ac_limit = call i32 @pbrt_pl_get_int(ptr %pl, ptr %max_key, i32 %max_default)
  %ac_depth = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_maxdepth, i32 -1)
  %ac_isect = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_intersectcost, i32 5)
  %ac_trav = call i32 @pbrt_pl_get_int(ptr %pl, ptr @k_traversalcost, i32 1)
  %ac_bonus = call float @pbrt_pl_get_float(ptr %pl, ptr @k_emptybonus, float 0.5)
  %ac_ok = call i1 @pbrt_scene_set_accelerator(ptr %sc, i32 %ak, i32 %ac_limit, i32 %ac_depth, i32 %ac_isect, i32 %ac_trav, float %ac_bonus)
  br i1 %ac_ok, label %reset_arena, label %cleanup_fail

; --- ColorSpace ---
do_cs:
  %cs_posp = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %cs_pos = load i64, ptr %cs_posp, align 8
  %cs_start = sub i64 %cs_pos, 10
  %cs_k = call i32 @pbrt_lex_peek(ptr %lex)
  %cs_is_s = icmp eq i32 %cs_k, 2
  br i1 %cs_is_s, label %cs_eat, label %tok_loop
cs_eat:
  %cs_name = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %cs_read = icmp ne ptr %cs_name, null
  br i1 %cs_read, label %cs_lookup, label %cleanup_fail
cs_lookup:
  %cs_named = call ptr @pbrt_colorspace_get_named(ptr %cs_name)
  %cs_found = icmp ne ptr %cs_named, null
  br i1 %cs_found, label %cs_set, label %cs_unknown
cs_set:
  %st_cs = call ptr @cur_state(ptr %ctx)
  %cs_current = getelementptr %struct.PbrtGfxState, ptr %st_cs, i64 0, i32 9
  store ptr %cs_named, ptr %cs_current, align 8
  br label %reset_arena
cs_unknown:
  %cs_end = load i64, ptr %cs_posp, align 8
  %cs_src = load ptr, ptr %lex, align 8
  %cs_closed = call i1 @color_space_string_valid(ptr %cs_src, i64 %cs_pos, i64 %cs_end)
  br i1 %cs_closed, label %cs_report, label %cleanup_fail
cs_report:
  %cs_length = sub i64 %cs_end, %cs_start
  store ptr null, ptr %cs_location, align 8
  %cs_saved = call i1 @keep_directive_location_from(ptr %cs_location, ptr %path, ptr %lex, i64 %cs_length, ptr %ply_cursor)
  %cs_error = call i32 @directive_error(ptr %cs_location, ptr %cs_name)
  call void @pbrt_err(ptr @err_unknown_color_space)
  %cs_owned = load ptr, ptr %cs_location, align 8
  call void @lml_free(ptr %cs_owned)
  br label %reset_arena

; --- Include / Import ---
do_inc:
  %is_imp = phi i1 [ false, %sw_I_inc ], [ true, %sw_I_imp ]
  ; Keep heap-allocated path across recursive parse_stream so arena remains empty across calls
  %inc_fn = call ptr @consume_string(ptr %lex)
  %has_ifn = icmp ne ptr %inc_fn, null
  br i1 %has_ifn, label %run_inc, label %cleanup_fail
run_inc:
  ; Resolve relative to top-level scene root dir first (pbrt-v4 ResolveFilename), then fallback to cur_file_dir
  %root_dir = load ptr, ptr %cdir_p, align 8
  %inc_root = call ptr @resolve_input(ptr %root_dir, ptr %inc_fn)
  %inc_r_ok = icmp ne ptr %inc_root, null
  br i1 %inc_r_ok, label %chk_inc_root, label %inc_fail_fn
inc_fail_fn:
  call void @lml_free(ptr %inc_fn)
  br label %cleanup_fail
chk_inc_root:
  %root_ex = call i32 @lml_fs_exists(ptr %inc_root)
  %has_root_f = icmp ne i32 %root_ex, 0
  br i1 %has_root_f, label %run_inc_go, label %chk_inc_fb
chk_inc_fb:
  %inc_d_pos = icmp sgt i32 %depth, 0
  br i1 %inc_d_pos, label %chk_inc_diff, label %run_inc_go
chk_inc_diff:
  %same_dir = call i32 @lml_str_eq(ptr %cur_file_dir, ptr %root_dir)
  %diff_dir = icmp eq i32 %same_dir, 0
  br i1 %diff_dir, label %try_inc_cur, label %run_inc_go
try_inc_cur:
  %inc_cur = call ptr @pbrt_path_join_alloc(ptr %cur_file_dir, ptr %inc_fn)
  %inc_c_ok = icmp ne ptr %inc_cur, null
  br i1 %inc_c_ok, label %chk_inc_cur, label %run_inc_go
chk_inc_cur:
  %cur_ex = call i32 @lml_fs_exists(ptr %inc_cur)
  %has_cur_f = icmp ne i32 %cur_ex, 0
  br i1 %has_cur_f, label %use_inc_cur, label %drop_inc_cur
use_inc_cur:
  call void @lml_free(ptr %inc_root)
  br label %run_inc_go
drop_inc_cur:
  call void @lml_free(ptr %inc_cur)
  br label %run_inc_go
run_inc_go:
  %inc_full = phi ptr [ %inc_root, %chk_inc_root ], [ %inc_root, %chk_inc_fb ], [ %inc_root, %chk_inc_diff ], [ %inc_root, %try_inc_cur ], [ %inc_cur, %use_inc_cur ], [ %inc_root, %drop_inc_cur ]
  br i1 %is_imp, label %imp_save, label %inc_call
imp_save:
  %imp_spp_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %imp_xsp_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 5
  %imp_obp_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 46
  %imp_prp_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %imp_sp_s = load i32, ptr %imp_spp_s, align 4
  %imp_xf_s = load i32, ptr %imp_xsp_s, align 4
  %imp_ob_s = load i32, ptr %imp_obp_s, align 4
  %imp_pr_s = load ptr, ptr %imp_prp_s, align 8
  %imp_s64 = sext i32 %imp_sp_s to i64
  %imp_st_s = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 %imp_s64
  call void @llvm.memcpy.p0.p0.i64(ptr %imp_saved_st, ptr %imp_st_s, i64 ptrtoint (ptr getelementptr (%struct.PbrtGfxState, ptr null, i32 1) to i64), i1 false)
  br label %inc_call
inc_call:
  %imp_sp_v = phi i32 [ 0, %run_inc_go ], [ %imp_sp_s, %imp_save ]
  %imp_xf_v = phi i32 [ 0, %run_inc_go ], [ %imp_xf_s, %imp_save ]
  %imp_ob_v = phi i32 [ 0, %run_inc_go ], [ %imp_ob_s, %imp_save ]
  %imp_pr_v = phi ptr [ null, %run_inc_go ], [ %imp_pr_s, %imp_save ]
  %imp_st_ptr = phi ptr [ null, %run_inc_go ], [ %imp_st_s, %imp_save ]
  %depth1 = add i32 %depth, 1
  %inc_ok = call i32 @parse_stream(ptr %ctx, ptr %inc_full, i32 %depth1)
  call void @lml_free(ptr %inc_full)
  call void @lml_free(ptr %inc_fn)
  br i1 %is_imp, label %imp_restore, label %inc_done
imp_restore:
  %imp_spp_r = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %imp_xsp_r = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 5
  %imp_obp_r = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 46
  %imp_prp_r = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  store i32 %imp_sp_v, ptr %imp_spp_r, align 4
  store i32 %imp_xf_v, ptr %imp_xsp_r, align 4
  store i32 %imp_ob_v, ptr %imp_obp_r, align 4
  store ptr %imp_pr_v, ptr %imp_prp_r, align 8
  call void @llvm.memcpy.p0.p0.i64(ptr %imp_st_ptr, ptr %imp_saved_st, i64 ptrtoint (ptr getelementptr (%struct.PbrtGfxState, ptr null, i32 1) to i64), i1 false)
  br label %inc_done
inc_done:
  %inc_failed = icmp eq i32 %inc_ok, 0
  br i1 %inc_failed, label %cleanup_fail, label %tok_loop

; --- Texture ---
do_tex:
  %tname = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %ttype = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %tcls = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %ok_tx = icmp ne ptr %tname, null
  %ok_tc = icmp ne ptr %tcls, null
  %do_tx = and i1 %ok_tx, %ok_tc
  br i1 %do_tx, label %call_tx, label %reset_arena
call_tx:
  call void @handle_texture(ptr %ctx, ptr %tname, ptr %ttype, ptr %tcls, ptr %pl)
  br label %reset_arena

; --- Material ---
do_mat:
  %mt_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %ok_mt = icmp ne ptr %mt_s, null
  br i1 %ok_mt, label %call_mt, label %reset_arena
call_mt:
  %mid_m = call i32 @build_material(ptr %ctx, ptr %mt_s, ptr %pl)
  %st_m = call ptr @cur_state(ptr %ctx)
  %mp_m = getelementptr %struct.PbrtGfxState, ptr %st_m, i64 0, i32 1
  store i32 %mid_m, ptr %mp_m, align 4
  br label %reset_arena

; --- MakeNamedMaterial ---
do_mnm:
  %mname = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %mtype = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_type, ptr @k_diffuse)
  %ok_mn = icmp ne ptr %mname, null
  br i1 %ok_mn, label %call_mnm, label %reset_arena
call_mnm:
  %mid_n = call i32 @build_material(ptr %ctx, ptr %mtype, ptr %pl)
  %ma_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 9
  %mc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 10
  %mk_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 11
  call void @name_table_put(ptr %ma_p, ptr %mc_p, ptr %mk_p, ptr %mname, i32 %mid_n)
  br label %reset_arena

; --- NamedMaterial ---
do_nm:
  %nm_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %ma_arr_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 9
  %ma_cnt_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 10
  %ma_arr = load ptr, ptr %ma_arr_p, align 8
  %ma_cnt = load i32, ptr %ma_cnt_p, align 4
  %fmid = call i32 @name_table_find(ptr %ma_arr, i32 %ma_cnt, ptr %nm_s)
  %found_m = icmp sge i32 %fmid, 0
  br i1 %found_m, label %set_nm, label %reset_arena
set_nm:
  %st_nm = call ptr @cur_state(ptr %ctx)
  %mp_nm = getelementptr %struct.PbrtGfxState, ptr %st_nm, i64 0, i32 1
  store i32 %fmid, ptr %mp_nm, align 4
  br label %reset_arena

; --- AreaLightSource ---
do_al:
  %al_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %al_ok = call i1 @parse_area_light_source(ptr %ctx, ptr %pl)
  br i1 %al_ok, label %reset_arena, label %cleanup_fail

; --- LightSource ---
do_ls:
  %lt_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %obj_ls_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 46
  %obj_ls = load i32, ptr %obj_ls_p, align 4
  %not_obj_ls = icmp eq i32 %obj_ls, 0
  %ok_lt0 = icmp ne ptr %lt_s, null
  %ok_lt = and i1 %ok_lt0, %not_obj_ls
  br i1 %ok_lt, label %call_ls, label %reset_arena
call_ls:
  %light_ok = call i1 @handle_light(ptr %ctx, ptr %lt_s, ptr %pl)
  br i1 %light_ok, label %reset_arena, label %cleanup_fail

; --- Shape ---
do_sh:
  %sh_posp = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %sh_pos = load i64, ptr %sh_posp, align 8
  %shape_start = sub i64 %sh_pos, 5
  %sh_s = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %ok_sh = icmp ne ptr %sh_s, null
  br i1 %ok_sh, label %validate_sh, label %reset_arena
validate_sh:
  %sh_end = load i64, ptr %sh_posp, align 8
  %sh_length = sub i64 %sh_end, %shape_start
  %sh_valid = call i1 @validate_mesh_indices(ptr %sh_s, ptr %pl, ptr %path, ptr %lex, i64 %sh_length)
  br i1 %sh_valid, label %call_sh, label %cleanup_fail
call_sh:
  store ptr null, ptr %bad_resource, align 8
  %queued_count = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 53
  %before = load i32, ptr %queued_count, align 4
  call void @handle_shape(ptr %ctx, ptr %sh_s, ptr %pl, ptr %bad_resource)
  %failed_name = load ptr, ptr %bad_resource, align 8
  %failed_resource = icmp ne ptr %failed_name, null
  br i1 %failed_resource, label %report_resource, label %check_queued
check_queued:
  %after = load i32, ptr %queued_count, align 4
  %queued = icmp sgt i32 %after, %before
  br i1 %queued, label %keep_queued, label %reset_arena
keep_queued:
  ; Save the original location before returning from a nested Include or Import.
  %queue_ptr = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 52
  %queue = load ptr, ptr %queue_ptr, align 8
  %qindex = zext i32 %before to i64
  %qslot = getelementptr %struct.DeferredPly, ptr %queue, i64 %qindex, i32 0, i32 1
  %qsave = call i1 @keep_directive_location_from(ptr %qslot, ptr %path, ptr %lex, i64 %sh_length, ptr %ply_cursor)
  br i1 %qsave, label %reset_arena, label %cleanup_fail
report_resource:
  store ptr null, ptr %shape_location, align 8
  %sh_saved = call i1 @keep_directive_location(ptr %shape_location, ptr %path, ptr %lex, i64 %sh_length)
  %sh_ply = call i32 @lml_str_eq(ptr %sh_s, ptr @k_plymesh)
  %sh_is_ply = icmp ne i32 %sh_ply, 0
  %sh_message = select i1 %sh_is_ply, ptr @err_ply, ptr @err_patch_image
  %sh_error = call i32 @directive_error(ptr %shape_location, ptr %sh_message)
  %sh_owned = load ptr, ptr %shape_location, align 8
  call void @lml_free(ptr %sh_owned)
  call void @pbrt_err(ptr %failed_name)
  call void @pbrt_err(ptr @err_patch_end)
  br label %cleanup_fail

; --- MediumInterface / MakeNamedMedium ---
do_mi:
  %mi1 = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %mi2 = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %ma_med_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 12
  %mc_med_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 13
  %ma_med = load ptr, ptr %ma_med_p, align 8
  %mc_med = load i32, ptr %mc_med_p, align 4
  %id_in = call i32 @name_table_find(ptr %ma_med, i32 %mc_med, ptr %mi1)
  %id_out = call i32 @name_table_find(ptr %ma_med, i32 %mc_med, ptr %mi2)
  %st_mi = call ptr @cur_state(ptr %ctx)
  %imp_mi = getelementptr %struct.PbrtGfxState, ptr %st_mi, i64 0, i32 7
  %omp_mi = getelementptr %struct.PbrtGfxState, ptr %st_mi, i64 0, i32 8
  store i32 %id_in, ptr %imp_mi, align 4
  store i32 %id_out, ptr %omp_mi, align 4
  br label %reset_arena

do_makemed:
  %med_name = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  %med_pos = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %med_start = load i64, ptr %med_pos, align 8
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %ok_med = icmp ne ptr %med_name, null
  br i1 %ok_med, label %check_med, label %reset_arena
check_med:
  %med_valid = call i1 @validate_cloud_params(ptr %pl, ptr %path, ptr %lex, i64 %med_start)
  br i1 %med_valid, label %call_med, label %cleanup_fail
call_med:
  call void @handle_make_medium(ptr %ctx, ptr %med_name, ptr %pl)
  br label %reset_arena

; --- ObjectBegin / ObjectEnd / ObjectInstance ---
do_objbegin:
  %oname = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %spp_ob = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %sp_ob = load i32, ptr %spp_ob, align 4
  %can_push_ob = icmp slt i32 %sp_ob, 63
  br i1 %can_push_ob, label %ob_push, label %cleanup_fail
ob_push:
  %sp_ob1 = add i32 %sp_ob, 1
  %ob_s0_64 = sext i32 %sp_ob to i64
  %ob_s1_64 = sext i32 %sp_ob1 to i64
  %ob_src = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 %ob_s0_64
  %ob_dst = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 %ob_s1_64
  %ob_gszp = getelementptr %struct.PbrtGfxState, ptr null, i64 1
  %ob_gsz = ptrtoint ptr %ob_gszp to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %ob_dst, ptr %ob_src, i64 %ob_gsz, i1 false)
  store i32 %sp_ob1, ptr %spp_ob, align 4
  %ob_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 46
  %ob_v = load i32, ptr %ob_p, align 4
  %ob_v1 = add i32 %ob_v, 1
  store i32 %ob_v1, ptr %ob_p, align 4
  %ob_top = icmp eq i32 %ob_v, 0
  %ob_has_nm = icmp ne ptr %oname, null
  %ob_mk = and i1 %ob_top, %ob_has_nm
  br i1 %ob_mk, label %ob_begin_pr, label %reset_arena
ob_begin_pr:
  %new_pr = call ptr @pbrt_scene_begin_proto(ptr %sc, ptr %oname)
  %cp_ob_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  store ptr %new_pr, ptr %cp_ob_p, align 8
  br label %reset_arena

do_objend:
  %oe_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 46
  %oe_v = load i32, ptr %oe_p, align 4
  %oe_pos = icmp sgt i32 %oe_v, 0
  br i1 %oe_pos, label %oe_pop, label %tok_loop
oe_pop:
  %oe_v1 = sub i32 %oe_v, 1
  store i32 %oe_v1, ptr %oe_p, align 4
  %oe_top = icmp eq i32 %oe_v1, 0
  br i1 %oe_top, label %oe_clr_pr, label %oe_pop_st
oe_clr_pr:
  ; Prototype BVH build is deferred until end of top-level parse (after deferred PLYs & textures)
  %cp_oe_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  store ptr null, ptr %cp_oe_p, align 8
  br label %oe_pop_st
oe_pop_st:
  %spp_oe = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 3
  %sp_oe = load i32, ptr %spp_oe, align 4
  %can_pop_oe = icmp sgt i32 %sp_oe, 0
  %sp_oe1 = sub i32 %sp_oe, 1
  %nsp_oe = select i1 %can_pop_oe, i32 %sp_oe1, i32 0
  store i32 %nsp_oe, ptr %spp_oe, align 4
  br label %tok_loop

do_objinst:
  %iname = call ptr @consume_string_arena(ptr %lex, ptr %arena)
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  %cp_oi_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 51
  %cp_oi = load ptr, ptr %cp_oi_p, align 8
  %not_in_p = icmp eq ptr %cp_oi, null
  %has_inm = icmp ne ptr %iname, null
  %can_inst = and i1 %not_in_p, %has_inm
  br i1 %can_inst, label %oi_find, label %reset_arena
oi_find:
  %proto_f = call ptr @pbrt_scene_find_proto(ptr %sc, ptr %iname)
  %proto_ok = icmp ne ptr %proto_f, null
  br i1 %proto_ok, label %oi_add, label %reset_arena
oi_add:
  %registered = call i1 @register_instance(ptr %ctx, ptr null, ptr %proto_f, i1 false)
  br label %reset_arena

skip_str_pl:
  %sk_k = call i32 @pbrt_lex_peek(ptr %lex)
  %is_s = icmp eq i32 %sk_k, 2
  br i1 %is_s, label %eat_s, label %eat_pl
eat_s:
  call void @pbrt_lex_consume(ptr %lex)
  br label %eat_pl
eat_pl:
  call void @parse_params(ptr %ctx, ptr %lex, ptr %pl, ptr %arena)
  br label %reset_arena

reset_arena:
  call void @pbrt_pl_arena_reset(ptr %arena)
  br label %tok_loop

cleanup_ok:
  store ptr null, ptr %inc_slot, align 8
  call void @lml_free(ptr %norm_path)
  store ptr %old_dir, ptr %cdir_p, align 8
  call void @lml_free(ptr %cur_file_dir)
  call void @pbrt_lex_free(ptr %lex)
  call void @lml_free(ptr %buf)
  ret i32 1

cleanup_fail:
  store ptr null, ptr %inc_slot, align 8
  call void @lml_free(ptr %norm_path)
  store ptr %old_dir, ptr %cdir_p, align 8
  call void @lml_free(ptr %cur_file_dir)
  call void @pbrt_lex_free(ptr %lex)
  call void @lml_free(ptr %buf)
  ret i32 0

ret_fail:
  ret i32 0
}

; ============================================================================
; Public Entrypoint: @pbrt_parse_scene_file
; ============================================================================

define dso_local i32 @pbrt_render_space_for_name(ptr %name) nounwind {
entry:
  %cw = call i32 @lml_str_eq(ptr %name, ptr @k_cs_cameraworld)
  %w = call i32 @lml_str_eq(ptr %name, ptr @k_world_cs)
  %c = call i32 @lml_str_eq(ptr %name, ptr @k_camera_cs)
  %camera_world = icmp ne i32 %cw, 0
  %world = icmp ne i32 %w, 0
  %camera = icmp ne i32 %c, 0
  %zero = select i1 %camera_world, i32 0, i32 -1
  %one = select i1 %world, i32 1, i32 %zero
  %result = select i1 %camera, i32 2, i32 %one
  ret i32 %result
}

define dso_local i32 @pbrt_parse_scene_file(ptr %path, ptr %scene) nounwind {
entry:
  %result = call i32 @pbrt_parse_scene_in_space(ptr %path, ptr %scene, i32 0)
  ret i32 %result
}

; Options can appear after the sampler and integrator. Preserve any explicit
; seeds from their final directives and let all other streams inherit the option.
define internal void @resolve_seeds(ptr %ctx, ptr %sc) nounwind {
entry:
  %src = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 67
  %seed = load i32, ptr %src, align 4
  %global = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 50
  store i32 %seed, ptr %global, align 4
  %local = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 83
  %fixed = load i1, ptr %local, align 1
  br i1 %fixed, label %integrator, label %camera
camera:
  %sampler = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  store i32 %seed, ptr %sampler, align 4
  br label %integrator
integrator:
  %kind_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %kind = load i32, ptr %kind_p, align 4
  %sppm = icmp eq i32 %kind, 9
  %manual = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 84
  %explicit = load i1, ptr %manual, align 1
  %inherit = xor i1 %explicit, true
  %use_default = and i1 %sppm, %inherit
  br i1 %use_default, label %photon, label %done
photon:
  %permutation = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  store i32 %seed, ptr %permutation, align 4
  br label %done
done:
  ret void
}

define dso_local i32 @pbrt_parse_scene_in_space(ptr %path, ptr %scene, i32 %initial_space) nounwind {
entry:
  %ctx = alloca %struct.PbrtParseCtx, align 16
  %szp = getelementptr %struct.PbrtParseCtx, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  call void @llvm.memset.p0.i64(ptr %ctx, i8 0, i64 %sz, i1 false)
  %init_cs = call ptr @pbrt_colorspace_srgb()
  %init_ph = call float @pbrt_colorspace_illuminant_photometric(ptr %init_cs)
  %need_cs = fcmp ule float %init_ph, 0.0
  br i1 %need_cs, label %do_init_cs, label %after_init_cs
do_init_cs:
  call void @pbrt_colorspace_init_builtins()
  br label %after_init_cs
after_init_cs:

  store ptr %scene, ptr %ctx, align 8
  ; Freeze the CLI default before a Sampler directive changes field 32.
  %scene_sd = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 32
  %default_sd = load i32, ptr %scene_sd, align 4
  %ctx_sd = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 67
  store i32 %default_sd, ptr %ctx_sd, align 4
  %arena_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 55
  call void @pbrt_pl_arena_init(ptr %arena_p)
  ; Initialize graphics state[0]
  %st0 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 2, i64 0
  %ctm0 = getelementptr %struct.PbrtGfxState, ptr %st0, i64 0, i32 0
  %im0 = getelementptr %struct.PbrtGfxState, ptr %st0, i64 0, i32 7
  %om0 = getelementptr %struct.PbrtGfxState, ptr %st0, i64 0, i32 8
  call void @pbrt_xform_identity(ptr %ctm0)
  %ax0_p = getelementptr %struct.PbrtGfxState, ptr %st0, i64 0, i32 12
  %ce0_p = getelementptr %struct.PbrtGfxState, ptr %st0, i64 0, i32 13
  %ap0_p = getelementptr %struct.PbrtGfxState, ptr %st0, i64 0, i32 14
  store i32 3, ptr %ax0_p, align 4
  call void @pbrt_xform_identity(ptr %ce0_p)
  store float -1.0, ptr %ap0_p, align 4
  store i32 -1, ptr %im0, align 4
  store i32 -1, ptr %om0, align 4
  %space_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 70
  store i32 %initial_space, ptr %space_p, align 4
  %wfr0_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 71
  %xft0_i = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 74
  %xft1_i = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 75
  %des_i = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 76
  call void @pbrt_xform_identity(ptr %wfr0_p)
  store float 0.0, ptr %xft0_i, align 4
  store float 1.0, ptr %xft1_i, align 4
  ; Each parse starts with the CLI default. A later scene Option replaces it.
  %cli_scale = load float, ptr @g_disp_edge_scale, align 4
  store float %cli_scale, ptr %des_i, align 4

  ; Default Camera / Film specs inside ctx
  %cwfc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 17
  %cfov = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 18
  %cfd = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 20
  %cs1 = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 22
  %cmed = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 23
  %fw = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 29
  %fh = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 30
  %fmc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 41
  %fflt = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 42
  %fiso = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 47

  call void @pbrt_xform_identity(ptr %cwfc)
  store float 90.0, ptr %cfov, align 4
  store float f0x49742400, ptr %cfd, align 4
  store float 1.0, ptr %cs1, align 4
  store i32 -1, ptr %cmed, align 4
  store i32 1280, ptr %fw, align 4
  store i32 720, ptr %fh, align 4
  store float f0x7F800000, ptr %fmc, align 4
  store float 100.0, ptr %fiso, align 4
  %fdiag_i = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 69
  store float 35.0, ptr %fdiag_i, align 4
  call void @pbrt_filter_init_default(ptr %fflt)

  ; Store base_dir on scene
  %sc_bd = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 8
  %old_bd = load ptr, ptr %sc_bd, align 8
  call void @lml_free(ptr %old_bd)
  %new_bd = call ptr @pbrt_path_dirname_alloc(ptr %path)
  store ptr %new_bd, ptr %sc_bd, align 8

  %parsed_input = call i32 @parse_stream(ptr %ctx, ptr %path, i32 0)
  %validate = icmp ne i32 %parsed_input, 0
  br i1 %validate, label %check_integrator, label %parse_done
check_integrator:
  call void @resolve_seeds(ptr %ctx, ptr %scene)
  %valid = call i32 @validate_integrator(ptr %ctx, ptr %scene)
  br label %parse_done
parse_done:
  %ok = phi i32 [ 0, %after_init_cs ], [ %valid, %check_integrator ]
  %location_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 77
  %location = load ptr, ptr %location_p, align 8
  call void @lml_free(ptr %location)
  %unsupported_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 87
  %unsupported_name = load ptr, ptr %unsupported_p, align 8
  call void @lml_free(ptr %unsupported_name)

  ; If parse succeeded but file lacked WorldBegin, still commit film/camera
  %iw_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 15
  %iw = load i32, ptr %iw_p, align 4
  %ok_p = icmp ne i32 %ok, 0
  %no_wb = icmp eq i32 %iw, 0
  %need_lc = and i1 %ok_p, %no_wb
  br i1 %need_lc, label %late_commit, label %post_parse
late_commit:
  %lc_ok = call i32 @commit_camera_film(ptr %ctx)
  br label %post_parse

post_parse:
  %final_ok = phi i32 [ %ok, %parse_done ], [ %lc_ok, %late_commit ]
  %cam_location_p = getelementptr inbounds %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 86
  %cam_location = load ptr, ptr %cam_location_p, align 8
  call void @lml_free(ptr %cam_location)
  call void @clear_lens_paths(ptr %ctx)
  %pending = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 82
  %motion = load ptr, ptr %pending, align 8
  call void @lml_free(ptr %motion)
  %fin_good = icmp ne i32 %final_ok, 0
  br i1 %fin_good, label %run_deferred, label %free_tables

run_deferred:
  ; 1. Load & transform all deferred non-emissive PLY meshes in parallel
  ;    (displaced PLYs keep vertices in object space for exact pbrt-v4 displacement)
  %ply_ok = call i1 @finalize_deferred_plys(ptr %ctx)
  br i1 %ply_ok, label %run_textures, label %free_tables
run_textures:
  ; 2. Mark live textures (including shape displacement textures), decode & build MIPMaps in parallel
  call void @finalize_deferred_textures(ptr %ctx)
  ; 3. Run geometric displacement subdivision + CTM transform in parallel
  call void @finalize_deferred_displacements(ptr %ctx)
  ; 4. Finalize all ObjectBegin/ObjectEnd prototype BVHs once with final displaced meshes & textures
  call void @finalize_deferred_protos(ptr %ctx)
  %expanded = call i32 @expand_area_lights(ptr %scene)
  br label %free_tables

free_tables:
  %parsed = phi i32 [ 0, %post_parse ], [ 0, %run_deferred ], [ %expanded, %run_textures ]
  %ta_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 6
  %tc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 7
  %ma_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 9
  %mc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 10
  %da_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 12
  %dc_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 13
  %ta = load ptr, ptr %ta_p, align 8
  %tc = load i32, ptr %tc_p, align 4
  %ma = load ptr, ptr %ma_p, align 8
  %mc = load i32, ptr %mc_p, align 4
  %da = load ptr, ptr %da_p, align 8
  %dc = load i32, ptr %dc_p, align 4
  call void @name_table_free(ptr %ta, i32 %tc)
  call void @name_table_free(ptr %ma, i32 %mc)
  call void @name_table_free(ptr %da, i32 %dc)
  call void @ply_queue_free(ptr %ctx)
  call void @disp_queue_free(ptr %ctx)
  call void @mip_cache_free(ptr %ctx)
  call void @coordsys_free(ptr %ctx)
  call void @pbrt_pl_arena_free(ptr %arena_p)
  ret i32 %parsed
}

define internal void @coordsys_set(ptr %ctx, ptr %name, ptr %xf, ptr %end) nounwind {
entry:
  %is_null = icmp eq ptr %name, null
  br i1 %is_null, label %done, label %search_init
search_init:
  %tbl_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 63
  %n_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 64
  %cap_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 65
  %tbl = load ptr, ptr %tbl_p, align 8
  %n = load i32, ptr %n_p, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %search_init ], [ %i1, %next ]
  %lt = icmp slt i32 %i, %n
  br i1 %lt, label %chk, label %append
chk:
  %i64 = sext i32 %i to i64
  %ep = getelementptr %struct.NamedCoordSys, ptr %tbl, i64 %i64
  %en = load ptr, ptr %ep, align 8
  %eq = call i32 @lml_str_eq(ptr %en, ptr %name)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %overwrite, label %next
overwrite:
  %exf = getelementptr %struct.NamedCoordSys, ptr %ep, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %exf, ptr %xf, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %exf_e = getelementptr %struct.NamedCoordSys, ptr %ep, i64 0, i32 2
  call void @llvm.memcpy.p0.p0.i64(ptr %exf_e, ptr %end, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  ret void
next:
  %i1 = add i32 %i, 1
  br label %loop
append:
  %cap = load i32, ptr %cap_p, align 4
  %need_grow = icmp sge i32 %n, %cap
  br i1 %need_grow, label %grow, label %store_new
grow:
  %has_cap = icmp sgt i32 %cap, 0
  %cap2 = shl i32 %cap, 1
  %ncap = select i1 %has_cap, i32 %cap2, i32 8
  %nc64 = sext i32 %ncap to i64
  %eszp = getelementptr %struct.NamedCoordSys, ptr null, i64 1
  %esz = ptrtoint ptr %eszp to i64
  %nbytes = mul i64 %nc64, %esz
  %ntbl = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nbytes)
  %nok = icmp ne ptr %ntbl, null
  br i1 %nok, label %copy_old, label %done
copy_old:
  %has_old = icmp sgt i32 %n, 0
  br i1 %has_old, label %do_copy, label %swap_tbl
do_copy:
  %n64_o = sext i32 %n to i64
  %obytes = mul i64 %n64_o, %esz
  call void @llvm.memcpy.p0.p0.i64(ptr %ntbl, ptr %tbl, i64 %obytes, i1 false)
  br label %swap_tbl
swap_tbl:
  call void @lml_free(ptr %tbl)
  store ptr %ntbl, ptr %tbl_p, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %store_new
store_new:
  %cur_tbl = phi ptr [ %tbl, %append ], [ %ntbl, %swap_tbl ]
  %idx64 = sext i32 %n to i64
  %nep = getelementptr %struct.NamedCoordSys, ptr %cur_tbl, i64 %idx64
  %dup = call ptr @pbrt_strdup(ptr %name)
  store ptr %dup, ptr %nep, align 8
  %nxf = getelementptr %struct.NamedCoordSys, ptr %nep, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %nxf, ptr %xf, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %nxf_e = getelementptr %struct.NamedCoordSys, ptr %nep, i64 0, i32 2
  call void @llvm.memcpy.p0.p0.i64(ptr %nxf_e, ptr %end, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %n1 = add i32 %n, 1
  store i32 %n1, ptr %n_p, align 4
  br label %done
done:
  ret void
}

define internal void @coordsys_apply(ptr %ctx, ptr %name, ptr %dst_ctm, ptr %dst_end) nounwind {
entry:
  %is_null = icmp eq ptr %name, null
  br i1 %is_null, label %done, label %search_init
search_init:
  %tbl_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 63
  %n_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 64
  %tbl = load ptr, ptr %tbl_p, align 8
  %n = load i32, ptr %n_p, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %search_init ], [ %i1, %next ]
  %lt = icmp slt i32 %i, %n
  br i1 %lt, label %chk, label %chk_builtin
chk:
  %i64 = sext i32 %i to i64
  %ep = getelementptr %struct.NamedCoordSys, ptr %tbl, i64 %i64
  %en = load ptr, ptr %ep, align 8
  %eq = call i32 @lml_str_eq(ptr %en, ptr %name)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %copy_hit, label %next
copy_hit:
  %exf = getelementptr %struct.NamedCoordSys, ptr %ep, i64 0, i32 1
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_ctm, ptr %exf, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %exf_e = getelementptr %struct.NamedCoordSys, ptr %ep, i64 0, i32 2
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_end, ptr %exf_e, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  ret void
next:
  %i1 = add i32 %i, 1
  br label %loop
chk_builtin:
  %is_cam = call i32 @lml_str_eq(ptr %name, ptr @k_camera_cs)
  %bcam = icmp ne i32 %is_cam, 0
  br i1 %bcam, label %use_cam, label %chk_world
use_cam:
  %cwfc = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 17
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_ctm, ptr %cwfc, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %dst_end, ptr %cwfc, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  ret void
chk_world:
  %is_w = call i32 @lml_str_eq(ptr %name, ptr @k_world_cs)
  %bw = icmp ne i32 %is_w, 0
  br i1 %bw, label %use_world, label %done
use_world:
  call void @pbrt_xform_identity(ptr %dst_ctm)
  call void @pbrt_xform_identity(ptr %dst_end)
  br label %done
done:
  ret void
}

define internal void @coordsys_free(ptr %ctx) nounwind {
entry:
  %tbl_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 63
  %n_p = getelementptr %struct.PbrtParseCtx, ptr %ctx, i64 0, i32 64
  %tbl = load ptr, ptr %tbl_p, align 8
  %n = load i32, ptr %n_p, align 4
  %has = icmp ne ptr %tbl, null
  br i1 %has, label %loop, label %done
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %body ]
  %lt = icmp slt i32 %i, %n
  br i1 %lt, label %body, label %free_arr
body:
  %i64 = sext i32 %i to i64
  %ep = getelementptr %struct.NamedCoordSys, ptr %tbl, i64 %i64
  %en = load ptr, ptr %ep, align 8
  call void @lml_free(ptr %en)
  %i1 = add i32 %i, 1
  br label %loop
free_arr:
  call void @lml_free(ptr %tbl)
  br label %done
done:
  ret void
}
