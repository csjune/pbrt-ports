; lib/scene/scene.ll -- PbrtScene container, dynamic array growth, path resolution,
; scene finalization (BVH, light preprocessing, infinite light list, LightSampler),
; and full cleanup.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3, ptr, ptr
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
; Object instance (0:proto_bvh ptr, 1:worldFromObj Transform, 2:swaps_handedness, 3:owned motion)
%struct.PbrtInstance = type { ptr, %struct.Transform, i32, ptr }
; Object prototype (0:name, 1:meshes, 2:n_meshes, 3:cap_meshes, 4:shapes, 5:n_shapes, 6:cap_shapes,
;                   7:curves, 8:n_curves, 9:n_curve_parents, 10:bvh, 11:last_textures, 12:is_built,
;                   13:children, 14:n_children, 15:cap_children)
%struct.PbrtProto = type {
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32, ptr, i32, i32
}
; Must match lib/core/bvh.ll %struct.MBVH8Pack exactly (field 10 is textures ptr)
%struct.MBVH8Pack = type {
  ptr, ptr, i32, i32,
  ptr, ptr, ptr, ptr,
  ptr, i32, ptr,
  ptr, ptr, i32,
  ptr, ptr, ptr, ptr, i32,
  ptr, ptr, i32, i32
}
; Scene auxiliary container stored in PbrtScene.accel_aux (field 42):
; (0:instances, 1:n_instances, 2:cap_instances, 3:protos (PbrtProto**), 4:n_protos, 5:cap_protos,
;  6:proto_ht (i32* open-addressing table: 0=empty, >0=proto_idx+1), 7:proto_ht_cap (power of 2))
; Keep the full layout in parser.ll, volpath.ll and wavefront.ll, including the hash table.
%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr, [3 x ptr] }

; The private allocation appends accelerator settings and patch maps to the public prefix.
%struct.AccelSettings = type { i32, i32, i32, i32, float }
%struct.SceneOwnedAux = type { %struct.PbrtSceneAux, %struct.AccelSettings, ptr }
%struct.PiecewiseConstant2D = type { i32, i32, float, float, ptr, ptr, ptr, float, i32, ptr, ptr, ptr, ptr }
%struct.PatchDistribution = type { ptr, %struct.PiecewiseConstant2D }

; PbrtScene layout:
; 0:camera, 1:film, 2:sampler_kind, 3:spp, 4:integrator_kind, 5:max_depth,
; 6:light_sampler_kind, 7:out_filename, 8:base_dir,
; 9:meshes, 10:n_meshes, 11:cap_meshes,
; 12:textures, 13:n_textures, 14:cap_textures,
; 15:materials, 16:n_materials, 17:cap_materials,
; 18:lights, 19:n_lights, 20:cap_lights,
; 21:bvh, 22:light_sampler,
; 23:media, 24:n_media, 25:cap_media,
; 26:curves, 27:n_curves, 28:n_curve_parents,
; 29:shapes, 30:n_shapes, 31:cap_shapes,
; 32:sampler seed, 33:use_wavefront, 34:extra_int, 35:extra_float,
; 36:images, 37:n_images, 38:cap_images,
; 39:inf_light_ids, 40:n_inf_lights, 41:accel_kind, 42:accel_aux,
; 43:mlt_chains, sppm_digit_permutations_seed or function ID, 44:mlt_large_step_probability,
; 45:randomization, 46:grid width, 47:disable stratified jitter,
; 48:disabled jitter mask (pixel=1, wavelength=2), 49:BDPT/MLT regularize, 50:global seed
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

declare i32 @pbrt_curve_append(ptr, ptr, ptr, ptr, i32)
declare void @pbrt_curve_store_free(ptr)
declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare i32 @pbrt_pc2d_init(ptr, ptr, i32, i32) nounwind
declare void @pbrt_pc2d_free(ptr) nounwind
declare void @lml_free(ptr)
declare ptr @lml_strdup(ptr)
declare ptr @lml_path_dirname_alloc(ptr)
declare ptr @lml_path_join_alloc(ptr, ptr)
declare i32 @lml_str_eq(ptr captures(none), ptr captures(none)) nounwind memory(read)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)

declare void @pbrt_xform_identity(ptr)
declare void @pbrt_filter_init_default(ptr)
declare void @pbrt_set_disable_texture_filtering(i32)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_set_imaging_ratio(ptr, float)
declare void @pbrt_film_free(ptr)
declare i1 @pbrt_film_init_aux(ptr)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare i1 @pbrt_image_is_exr(ptr)
%struct.LmlExrMetadata = type { i32, i32, [4 x i32], [4 x i32], [8 x float], float, i32, float }
declare ptr @pbrt_image_write_error(ptr, ptr, ptr, ptr, ptr)
declare i1 @pbrt_camera_metadata(ptr, ptr, ptr)
declare float @pbrt_film_render_time() memory(read)
declare ptr @pbrt_colorspace_srgb() memory(none)
declare void @pbrt_mat3_mul(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare void @pbrt_warn(ptr)
declare void @pbrt_camera_init(ptr, i32, ptr, float, i32, i32, float, float, float, float, i32, i32, float, float, float, float)
declare i32 @pbrt_bvh_build_config(ptr, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr)
declare void @pbrt_bvh_free(ptr)
declare void @pbrt_medium_bake(ptr)
declare void @pbrt_medium_free(ptr)
declare void @pbrt_material_bake(ptr, ptr, i32)
declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)
declare void @pbrt_light_free(ptr)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare void @lml_img_free(ptr)
declare void @pbrt_mipmap_free(ptr)
declare void @pbrt_ptex_free(ptr)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)

@s_def_out = private unnamed_addr constant [9 x i8] c"pbrt.exr\00", align 1
@s_dot = private unnamed_addr constant [2 x i8] c".\00", align 1

; ============================================================================
; String & Path Utilities (Zero-CRT)
; ============================================================================

define dso_local ptr @pbrt_strdup(ptr %s) nounwind alwaysinline {
  %r = call ptr @lml_strdup(ptr %s)
  ret ptr %r
}

define dso_local ptr @pbrt_path_dirname_alloc(ptr %path) nounwind alwaysinline {
  %r = call ptr @lml_path_dirname_alloc(ptr %path)
  ret ptr %r
}

define dso_local ptr @pbrt_path_join_alloc(ptr %dir, ptr %rel) nounwind alwaysinline {
  %r = call ptr @lml_path_join_alloc(ptr %dir, ptr %rel)
  ret ptr %r
}

; ============================================================================
; Dynamic Array Grow Helper
; ============================================================================

define internal ptr @grow_array(ptr %arr_p, ptr %cnt_p, ptr %cap_p, i64 %elem_sz) nounwind {
entry:
  %arr = load ptr, ptr %arr_p, align 8
  %cnt = load i32, ptr %cnt_p, align 4
  %cap = load i32, ptr %cap_p, align 4
  %cnt_bad = icmp slt i32 %cnt, 0
  br i1 %cnt_bad, label %fail_grow, label %chk_need
chk_need:
  %need0 = icmp sge i32 %cnt, %cap
  %no_arr = icmp eq ptr %arr, null
  %need = or i1 %need0, %no_arr
  br i1 %need, label %do_grow, label %ret_slot
do_grow:
  %cap_ov = icmp sge i32 %cap, 1073741823
  br i1 %cap_ov, label %fail_grow, label %calc_grow
calc_grow:
  %is_z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %is_z, i32 16, i32 %dbl
  %ncap64 = zext i32 %ncap to i64
  %mul_r = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %ncap64, i64 %elem_sz)
  %nbytes = extractvalue { i64, i1 } %mul_r, 0
  %mul_ov = extractvalue { i64, i1 } %mul_r, 1
  br i1 %mul_ov, label %fail_grow, label %alloc_grow
alloc_grow:
  %narr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nbytes)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %fail_grow, label %chk_cp
chk_cp:
  %has_old = icmp ne ptr %arr, null
  %has_cnt = icmp sgt i32 %cnt, 0
  %do_cp = and i1 %has_old, %has_cnt
  br i1 %do_cp, label %cp_old, label %st_new
cp_old:
  %cnt64 = zext i32 %cnt to i64
  %obytes = mul i64 %cnt64, %elem_sz
  call void @llvm.memcpy.p0.p0.i64(ptr %narr, ptr %arr, i64 %obytes, i1 false)
  br label %st_new
st_new:
  call void @lml_free(ptr %arr)
  store ptr %narr, ptr %arr_p, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %ret_slot
fail_grow:
  ret ptr null
ret_slot:
  %cur_arr = phi ptr [ %arr, %chk_need ], [ %narr, %st_new ]
  %cur_null = icmp eq ptr %cur_arr, null
  br i1 %cur_null, label %fail_grow, label %slot_ok
slot_ok:
  %c64 = zext i32 %cnt to i64
  %off = mul i64 %c64, %elem_sz
  %slot = getelementptr i8, ptr %cur_arr, i64 %off
  %cnt1 = add i32 %cnt, 1
  store i32 %cnt1, ptr %cnt_p, align 4
  ret ptr %slot
}

; ============================================================================
; PbrtScene Init / Append / Finalize / Free
; ============================================================================

%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)

define dso_local i1 @pbrt_scene_jitter_disabled(ptr captures(none) %sc, i32 %mask) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  %flags = load i32, ptr %p, align 4
  %bit = and i32 %flags, %mask
  %disabled = icmp ne i32 %bit, 0
  ret i1 %disabled
}

; Return offset relative to the pixel center, filter weight, time and lens.
; v4 GetCameraSample consumes all dimensions even with pixel jitter disabled.
define dso_local %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %filter) nounwind {
entry:
  %weight = alloca float, align 4
  %u = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %offset = call %struct.Vec2f @pbrt_filter_sample(ptr %filter, %struct.Vec2f %u, ptr %weight)
  %w = load float, ptr %weight, align 4
  %time = call float @pbrt_sampler_get_1d(ptr %samp)
  %lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %fixed = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  br i1 %fixed, label %center, label %normal
center:
  ret %struct.CameraSample { %struct.Vec2f zeroinitializer, float 1.0, float 0.5, %struct.Vec2f { float 0.5, float 0.5 } }
normal:
  %a = insertvalue %struct.CameraSample poison, %struct.Vec2f %offset, 0
  %b = insertvalue %struct.CameraSample %a, float %w, 1
  %c = insertvalue %struct.CameraSample %b, float %time, 2
  %d = insertvalue %struct.CameraSample %c, %struct.Vec2f %lens, 3
  ret %struct.CameraSample %d
}

declare void @pbrt_sampler_init_config(ptr, i32, i32, i32, i32, i32, i32)

%struct.LmlByteBuf = type { ptr, i32, i32 }

declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare void @lml_fmt_i64(ptr, i64)
declare i32 @pbrt_effective_spp(i32, i32)

@zs_prefix = private unnamed_addr constant [63 x i8] c"ZSobolSampler requires a power-of-two sample count. Requested \00"
@zs_between = private unnamed_addr constant [27 x i8] c" samples per pixel, using \00"

; Report the effective count once per render, not once per sampler clone.
define internal void @warn_zsobol_count(i32 %requested, i32 %actual) nounwind {
entry:
  %buf = alloca %struct.LmlByteBuf, align 8
  call void @lml_buf_init(ptr %buf)
  %prefix = call i32 @lml_buf_push_cstr(ptr %buf, ptr @zs_prefix)
  %r64 = sext i32 %requested to i64
  call void @lml_fmt_i64(ptr %buf, i64 %r64)
  %separator = call i32 @lml_buf_push_cstr(ptr %buf, ptr @zs_between)
  %a64 = sext i32 %actual to i64
  call void @lml_fmt_i64(ptr %buf, i64 %a64)
  %dot = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %end = call i32 @lml_buf_push_u8(ptr %buf, i8 0)
  %a = and i32 %prefix, %separator
  %b = and i32 %dot, %end
  %both = and i32 %a, %b
  %ok = icmp ne i32 %both, 0
  br i1 %ok, label %report, label %done
report:
  %text = load ptr, ptr %buf, align 8
  call void @pbrt_warn(ptr %text)
  br label %done
done:
  call void @lml_buf_free(ptr %buf)
  ret void
}

; Apply --spp before --quick. CPU MLT uses the scene's count slot for
; mutations, whereas Wavefront always uses the selected camera sampler.
define dso_local void @pbrt_apply_sampling_options(ptr %sc, i32 %requested, i1 %quick) nounwind {
entry:
  %sampler_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %slot = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %ik_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %wf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  %grid_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 46
  %sampler = load i32, ptr %sampler_p, align 4
  %initial = load i32, ptr %slot, align 4
  %ik = load i32, ptr %ik_p, align 4
  %wf = load i32, ptr %wf_p, align 4
  %override = icmp sgt i32 %requested, 0
  %count = select i1 %override, i32 %requested, i32 %initial
  %mlt = icmp eq i32 %ik, 8
  %cpu = icmp eq i32 %wf, 0
  %mutations = and i1 %mlt, %cpu
  br i1 %override, label %reset, label %select
reset:
  ; Replace both Stratified axes even if the product is unchanged.
  store i32 0, ptr %grid_p, align 4
  br label %select
select:
  br i1 %mutations, label %mlt_options, label %sampler_options
mlt_options:
  br i1 %quick, label %reduce, label %commit
reduce:
  %bootstrap_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %bootstrap = load i32, ptr %bootstrap_p, align 4
  %small_bs = icmp slt i32 %bootstrap, 16
  %bs16 = sdiv i32 %bootstrap, 16
  %reduced_bs = select i1 %small_bs, i32 1, i32 %bs16
  store i32 %reduced_bs, ptr %bootstrap_p, align 4
  %small = icmp slt i32 %count, 16
  %m16 = sdiv i32 %count, 16
  %reduced = select i1 %small, i32 1, i32 %m16
  br label %commit
sampler_options:
  %not_independent = icmp ne i32 %sampler, 1
  %one = and i1 %quick, %not_independent
  br i1 %one, label %quick_sampler, label %ordinary
quick_sampler:
  store i32 0, ptr %grid_p, align 4
  br label %commit
ordinary:
  %actual = call i32 @pbrt_effective_spp(i32 %sampler, i32 %count)
  %changed = icmp ne i32 %actual, %count
  br i1 %changed, label %warn, label %commit
warn:
  call void @warn_zsobol_count(i32 %count, i32 %actual)
  br label %commit
commit:
  %effective = phi i32 [ %count, %mlt_options ], [ %reduced, %reduce ], [ 1, %quick_sampler ], [ %actual, %ordinary ], [ %actual, %warn ]
  store i32 %effective, ptr %slot, align 4
  ret void
}

; Scene fields 45..47: randomization, requested grid width (0 = factor spp), no jitter.
define dso_local void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %kind, i32 %spp, i32 %seed) nounwind {
entry:
  %modep = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 45
  %nxp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 46
  %njp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 47
  %mode = load i32, ptr %modep, align 4
  %nx = load i32, ptr %nxp, align 4
  %nj = load i32, ptr %njp, align 4
  call void @pbrt_sampler_init_config(ptr %samp, i32 %kind, i32 %spp, i32 %seed, i32 %mode, i32 %nx, i32 %nj)
  ret void
}

define dso_local void @pbrt_scene_init(ptr %sc) nounwind {
entry:
  %def_mat = alloca %struct.PbrtMaterial, align 8
  %id_xf = alloca %struct.Transform, align 16
  %sz_p = getelementptr %struct.PbrtScene, ptr null, i64 1
  %sz = ptrtoint ptr %sz_p to i64
  call void @llvm.memset.p0.i64(ptr %sc, i8 0, i64 %sz, i1 false)

  %f0 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 8

  %chains = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %large = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 44
  store i32 1000, ptr %chains, align 4
  store float f0x3E99999A, ptr %large, align 4
  store i32 0, ptr %f2, align 4  ; ZSobol
  store i32 16, ptr %f3, align 4 ; 16 spp
  %randomization = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 45
  store i32 2, ptr %randomization, align 4 ; FastOwen
  store i32 1, ptr %f4, align 4  ; VolPathIntegrator (pbrt-v4 default)
  store i32 5, ptr %f5, align 4  ; maxdepth 5
  store i32 2, ptr %f6, align 4  ; BVHLightSampler (pbrt-v4 default)
  %out_s = call ptr @pbrt_strdup(ptr @s_def_out)
  %dir_s = call ptr @pbrt_strdup(ptr @s_dot)
  store ptr %out_s, ptr %f7, align 8
  store ptr %dir_s, ptr %f8, align 8

  ; Default Film defaults: 1280x720, max_component = inf, Gaussian filter
  %fw = getelementptr %struct.PbrtFilm, ptr %f1, i64 0, i32 0
  %fh = getelementptr %struct.PbrtFilm, ptr %f1, i64 0, i32 1
  %fx1 = getelementptr %struct.PbrtFilm, ptr %f1, i64 0, i32 4
  %fy1 = getelementptr %struct.PbrtFilm, ptr %f1, i64 0, i32 5
  %fmc = getelementptr %struct.PbrtFilm, ptr %f1, i64 0, i32 7
  %fflt = getelementptr %struct.PbrtFilm, ptr %f1, i64 0, i32 11
  store i32 1280, ptr %fw, align 4
  store i32 720, ptr %fh, align 4
  store i32 1280, ptr %fx1, align 4
  store i32 720, ptr %fy1, align 4
  store float f0x7F800000, ptr %fmc, align 4
  call void @pbrt_filter_init_default(ptr %fflt)

  ; Default Camera: Perspective, fov 90, identity transform
  call void @pbrt_xform_identity(ptr %id_xf)
  call void @pbrt_camera_init(ptr %f0, i32 0, ptr %id_xf, float 90.0, i32 1280, i32 720, float 0.0, float f0x49742400, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)

  ; Material 0: default diffuse (0.5, 0.5, 0.5)
  %msz_p = getelementptr %struct.PbrtMaterial, ptr null, i64 1
  %msz = ptrtoint ptr %msz_p to i64
  call void @llvm.memset.p0.i64(ptr %def_mat, i8 0, i64 %msz, i1 false)
  %m1 = getelementptr %struct.PbrtMaterial, ptr %def_mat, i64 0, i32 1
  %m2 = getelementptr %struct.PbrtMaterial, ptr %def_mat, i64 0, i32 2
  %m3 = getelementptr %struct.PbrtMaterial, ptr %def_mat, i64 0, i32 3
  %m4 = getelementptr %struct.PbrtMaterial, ptr %def_mat, i64 0, i32 4
  %m9 = getelementptr %struct.PbrtMaterial, ptr %def_mat, i64 0, i32 9
  %m12 = getelementptr %struct.PbrtMaterial, ptr %def_mat, i64 0, i32 12
  store i32 -1, ptr %m1, align 4
  store i32 -1, ptr %m2, align 4
  store i32 -1, ptr %m3, align 4
  %grey = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  store %struct.Vec3f %grey, ptr %m4, align 4
  store float 1.5, ptr %m9, align 4
  store i32 1, ptr %m12, align 4
  %m0_id = call i32 @pbrt_scene_add_material(ptr %sc, ptr %def_mat)
  ret void
}

@s_half_clamp = private unnamed_addr constant [44 x i8] c"Pixel values clamped to maximum fp16 value.\00", align 1

; Untagged RGB output uses sRGB primaries. Convert from the actual float
; film image even when the renderer evaluates the matrix in double precision.
define internal void @film_image_to_srgb(ptr %img, ptr %cs, ptr %srgb) nounwind {
entry:
  %m = alloca %struct.SquareMatrix3, align 16
  %to = getelementptr inbounds %struct.RGBColorSpace, ptr %srgb, i64 0, i32 5
  %from = getelementptr inbounds %struct.RGBColorSpace, ptr %cs, i64 0, i32 4
  call void @pbrt_mat3_mul(ptr %to, ptr %from, ptr %m)
  %data = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 6
  %size = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 7
  %pixels = load ptr, ptr %data, align 8
  %bytes = load i64, ptr %size, align 8
  br label %loop
loop:
  %off = phi i64 [ 0, %entry ], [ %next, %convert ]
  %more = icmp ult i64 %off, %bytes
  br i1 %more, label %convert, label %done
convert:
  %px = getelementptr inbounds i8, ptr %pixels, i64 %off
  %input = load %struct.Vec3f, ptr %px, align 4
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %m, %struct.Vec3f %input)
  store %struct.Vec3f %rgb, ptr %px, align 4
  %next = add nuw i64 %off, 12
  br label %loop
done:
  ret void
}

; Only the writer owns this temporary linear Float RGB image. Pack it forward
; in place: a HALF store never overlaps a future Float load. Leave the film,
; display and general-purpose image I/O at their original precision.
define internal void @pack_film_half(ptr captures(none) %img) nounwind {
entry:
  %fmt = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 3
  %data = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 6
  %size = getelementptr inbounds %struct.PbrtImage, ptr %img, i64 0, i32 7
  %pixels = load ptr, ptr %data, align 8
  %bytes = load i64, ptr %size, align 8
  %count = lshr i64 %bytes, 2
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %convert ]
  %clamped = phi i1 [ false, %entry ], [ %any, %convert ]
  %done = icmp eq i64 %i, %count
  br i1 %done, label %finish, label %convert
convert:
  %src = getelementptr inbounds float, ptr %pixels, i64 %i
  %x = load float, ptr %src, align 4
  ; RGBFilm::GetImage limits positive highlights after the sensor transform.
  %over = fcmp ogt float %x, 65504.0
  %bounded = select i1 %over, float 65504.0, float %x
  %h = fptrunc float %bounded to half
  %dst = getelementptr inbounds half, ptr %pixels, i64 %i
  store half %h, ptr %dst, align 2
  %any = or i1 %clamped, %over
  %next = add nuw nsw i64 %i, 1
  br label %loop
finish:
  %half_bytes = lshr i64 %bytes, 1
  store i32 1, ptr %fmt, align 4
  store i64 %half_bytes, ptr %size, align 8
  br i1 %clamped, label %warn, label %return
warn:
  call void @pbrt_warn(ptr @s_half_clamp)
  br label %return
return:
  ret void
}

declare ptr @pbrt_film_write_aux_error(ptr, ptr, ptr, float, i1, i32, ptr, ptr)

; Resolve --outfile before selecting EXR precision, for every integrator.
define dso_local i32 @pbrt_scene_write_film(ptr %sc, ptr %override, float %splat_scale) nounwind {
entry:
  %saved = call i32 @scene_write_image(ptr %sc, ptr %override, float %splat_scale, i1 false)
  ret i32 %saved
}

; SPPM reconstructs RGB directly instead of sampling a film. As in v4's
; SPPMIntegrator::Render, it writes a FLOAT RGB image, not empty aux planes.
define dso_local i32 @pbrt_scene_write_sppm(ptr %sc, ptr %override) nounwind {
entry:
  %saved = call i32 @scene_write_image(ptr %sc, ptr %override, float 1.0, i1 true)
  ret i32 %saved
}

@write_prefix = private unnamed_addr constant [37 x i8] c"pbrt: failed to write output image \22\00", align 1
@write_separator = private unnamed_addr constant [4 x i8] c"\22: \00", align 1
@write_newline = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@film_missing = private unnamed_addr constant [24 x i8] c"missing output filename\00", align 1
@film_convert = private unnamed_addr constant [23 x i8] c"film conversion failed\00", align 1
@film_exr_only = private unnamed_addr constant [47 x i8] c"G-buffer and spectral films require EXR output\00", align 1

declare void @pbrt_err(ptr)

define hidden void @pbrt_report_image_error(ptr %path, ptr %reason) nounwind {
entry:
  call void @pbrt_err(ptr @write_prefix)
  %known = icmp ne ptr %path, null
  br i1 %known, label %name, label %error
name:
  call void @pbrt_err(ptr %path)
  br label %error
error:
  call void @pbrt_err(ptr @write_separator)
  call void @pbrt_err(ptr %reason)
  call void @pbrt_err(ptr @write_newline)
  ret void
}

define internal i32 @scene_write_image(ptr %sc, ptr %override, float %splat_scale, i1 %sppm) nounwind {
entry:
  %filename = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %default = load ptr, ptr %filename, align 8
  %has_override = icmp ne ptr %override, null
  %path = select i1 %has_override, ptr %override, ptr %default
  %reason = call ptr @film_write_error(ptr %sc, ptr %path, float %splat_scale, i1 %sppm)
  %ok = icmp eq ptr %reason, null
  br i1 %ok, label %success, label %error
error:
  call void @pbrt_report_image_error(ptr %path, ptr %reason)
  ret i32 0
success:
  ret i32 1
}

define internal ptr @film_write_error(ptr %sc, ptr %path, float %splat_scale, i1 %sppm) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %md = alloca %struct.LmlExrMetadata, align 8
  %view = alloca [64 x i8], align 16
  %projection = alloca [64 x i8], align 16
  %missing = icmp eq ptr %path, null
  br i1 %missing, label %no_path, label %convert
no_path:
  ret ptr @film_missing
convert:
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %rc = call i32 @pbrt_film_to_image(ptr %film, float %splat_scale, ptr %img)
  %ok = icmp ne i32 %rc, 0
  br i1 %ok, label %choose, label %fail
choose:
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %exr = call i1 @pbrt_image_is_exr(ptr %path)
  br i1 %exr, label %matrices, label %save
matrices:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %projective = call i1 @pbrt_camera_metadata(ptr %cam, ptr %view, ptr %projection)
  %ndc_matrix = select i1 %projective, ptr %projection, ptr null
  br label %save
save:
  %camera = phi ptr [ %view, %matrices ], [ null, %choose ]
  %ndc = phi ptr [ %ndc_matrix, %matrices ], [ null, %choose ]
  br i1 %sppm, label %write, label %format
format:
  %flags_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %flags = load i32, ptr %flags_p, align 4
  %fp32 = and i32 %flags, 8
  %savefp16 = icmp eq i32 %fp32, 0
  %kind = and i32 %flags, 7
  %rgb = icmp eq i32 %kind, 0
  br i1 %rgb, label %rgb_format, label %aux_format
aux_format:
  br i1 %exr, label %aux_write, label %invalid
invalid:
  call void @lml_img_free(ptr %img)
  ret ptr @film_exr_only
aux_write:
  %written = call ptr @pbrt_film_write_aux_error(ptr %path, ptr %film, ptr %img, float %splat_scale, i1 %savefp16, i32 %spp, ptr %camera, ptr %ndc)
  call void @lml_img_free(ptr %img)
  ret ptr %written
rgb_format:
  %half_exr = and i1 %savefp16, %exr
  br i1 %half_exr, label %pack, label %write
pack:
  call void @pack_film_half(ptr %img)
  br label %write
write:
  ; The LML encoder takes inclusive bounds. Keep ordinary image writes and
  ; imgtool independent of the camera's crop and color space.
  store %struct.LmlExrMetadata zeroinitializer, ptr %md, align 8
  %xy = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %origin = load <2 x i32>, ptr %xy, align 4
  %full = load <2 x i32>, ptr %film, align 4
  %extent = load <2 x i32>, ptr %img, align 4
  %end = add <2 x i32> %origin, %extent
  %ones = sub <2 x i32> %end, <i32 1, i32 1>
  %last = sub <2 x i32> %full, <i32 1, i32 1>
  %dw = getelementptr %struct.LmlExrMetadata, ptr %md, i64 0, i32 2
  %dw1 = getelementptr i32, ptr %dw, i64 2
  %vw1 = getelementptr %struct.LmlExrMetadata, ptr %md, i64 0, i32 3, i32 2
  store <2 x i32> %origin, ptr %dw, align 4
  store <2 x i32> %ones, ptr %dw1, align 4
  store <2 x i32> %last, ptr %vw1, align 4
  %tp = getelementptr %struct.LmlExrMetadata, ptr %md, i64 0, i32 5
  %time = call float @pbrt_film_render_time()
  store float %time, ptr %tp, align 4
  %sp = getelementptr %struct.LmlExrMetadata, ptr %md, i64 0, i32 6
  store i32 %spp, ptr %sp, align 4
  %cs_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 1
  %cs = load ptr, ptr %cs_p, align 8
  %srgb = call ptr @pbrt_colorspace_srgb()
  %known = icmp ne ptr %cs, null
  %wide = icmp ne ptr %cs, %srgb
  %chroma = and i1 %known, %wide
  br i1 %chroma, label %wide_rgb, label %encode
wide_rgb:
  br i1 %exr, label %primaries, label %to_srgb
to_srgb:
  call void @film_image_to_srgb(ptr %img, ptr %cs, ptr %srgb)
  br label %encode
primaries:
  ; The first four members of RGBColorSpace are R, G, B and white xy.
  %dst = getelementptr %struct.LmlExrMetadata, ptr %md, i64 0, i32 4
  %pairs = load [8 x float], ptr %cs, align 4
  store [8 x float] %pairs, ptr %dst, align 4
  br label %encode
encode:
  ; dataWindow | displayWindow | renderTimeSeconds | samplesPerPixel, plus
  ; chromaticities for non-sRGB films.
  %bits = phi i32 [ 27, %write ], [ 27, %to_srgb ], [ 31, %primaries ]
  store i32 %bits, ptr %md, align 4
  %result = call ptr @pbrt_image_write_error(ptr %path, ptr %img, ptr %md, ptr %camera, ptr %ndc)
  call void @lml_img_free(ptr %img)
  ret ptr %result
fail:
  ret ptr @film_convert
}

define dso_local i32 @pbrt_scene_add_mesh(ptr %sc, ptr %mesh) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 11
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %mesh, i64 %sz, i1 false)
  ; The high bit of field 11 is reserved for per-face texture IDs.
  %other_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %curve_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 27
  %others = load i32, ptr %other_p, align 4
  %segments = load i32, ptr %curve_p, align 4
  %prev = add i32 %others, %segments
  %pos = add i32 %prev, %idx
  %ordinal = add i32 %pos, 1
  %order_p = getelementptr %struct.PbrtTriMesh, ptr %slot, i64 0, i32 11
  store i32 %ordinal, ptr %order_p, align 4
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_scene_add_texture(ptr %sc, ptr %tex) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 14
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtTexture, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %tex, i64 %sz, i1 false)
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_scene_add_material(ptr %sc, ptr %mat) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 17
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtMaterial, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %mat, i64 %sz, i1 false)
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_scene_add_light(ptr %sc, ptr %light) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 20
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtLight, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %light, i64 %sz, i1 false)
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_scene_add_image(ptr %sc, ptr %img_ptr) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 36
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 37
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 38
  %idx = load i32, ptr %np, align 4
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 8)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  store ptr %img_ptr, ptr %slot, align 8
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_scene_add_medium(ptr %sc, ptr %med) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 25
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %med, i64 %sz, i1 false)
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_scene_add_curve(ptr %sc, ptr %curve) nounwind {
entry:
  %id = call i32 @pbrt_scene_add_curve_parent(ptr %sc, ptr %curve, i32 0)
  ret i32 %id
}

define dso_local i32 @pbrt_scene_add_curve_parent(ptr %sc, ptr %curve, i32 %depth) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 26
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 27
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 28
  %idx = call i32 @pbrt_curve_append(ptr %ap, ptr %np, ptr %cp, ptr %curve, i32 %depth)
  ret i32 %idx
}

define dso_local i32 @pbrt_scene_add_shape(ptr %sc, ptr %shape) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 31
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtShape, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %shape, i64 %sz, i1 false)
  ; Reserve the existing alignment gap for the one-based declaration order.
  %other_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %curve_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 27
  %others = load i32, ptr %other_p, align 4
  %segments = load i32, ptr %curve_p, align 4
  %prev = add i32 %others, %segments
  %pos = add i32 %prev, %idx
  %ordinal = add i32 %pos, 1
  %order_p = getelementptr i32, ptr %slot, i64 1
  store i32 %ordinal, ptr %order_p, align 4
  ret i32 %idx
fail:
  ret i32 -1
}

; ============================================================================
; Object Prototypes & Instances (stored via PbrtScene.accel_aux field 42)
; ============================================================================

define internal ptr @ensure_scene_aux(ptr %sc) nounwind {
entry:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %cur = load ptr, ptr %ap, align 8
  %has = icmp ne ptr %cur, null
  br i1 %has, label %ret_cur, label %alloc
ret_cur:
  ret ptr %cur
alloc:
  %szp = getelementptr %struct.SceneOwnedAux, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  %aux = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sz)
  %oom = icmp eq ptr %aux, null
  br i1 %oom, label %ret_null, label %ok
ok:
  store ptr %aux, ptr %ap, align 8
  ret ptr %aux
ret_null:
  ret ptr null
}

; All patches from one Shape borrow the same scene-owned distribution.
define dso_local ptr @pbrt_scene_patch_distribution(ptr %sc, ptr captures(none) %weights, i32 %w, i32 %h) nounwind {
entry:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %valid = icmp ne ptr %aux, null
  br i1 %valid, label %alloc, label %fail
alloc:
  %end = getelementptr %struct.PatchDistribution, ptr null, i64 1
  %size = ptrtoint ptr %end to i64
  %node = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %oom = icmp eq ptr %node, null
  br i1 %oom, label %fail, label %build
build:
  %dist = getelementptr %struct.PatchDistribution, ptr %node, i64 0, i32 1
  %ok = call i32 @pbrt_pc2d_init(ptr %dist, ptr %weights, i32 %w, i32 %h)
  %built = icmp ne i32 %ok, 0
  br i1 %built, label %link, label %release
link:
  %headp = getelementptr %struct.SceneOwnedAux, ptr %aux, i64 0, i32 2
  %head = load ptr, ptr %headp, align 8
  store ptr %head, ptr %node, align 8
  store ptr %node, ptr %headp, align 8
  ret ptr %dist
release:
  call void @lml_free(ptr %node)
  br label %fail
fail:
  ret ptr null
}

define dso_local i1 @pbrt_scene_set_accelerator(ptr %sc, i32 %kind, i32 %limit, i32 %depth, i32 %isect, i32 %traversal, float %bonus) nounwind {
entry:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %valid = icmp ne ptr %aux, null
  br i1 %valid, label %set, label %done
set:
  %kindp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 41
  store i32 %kind, ptr %kindp, align 4
  %settings = getelementptr %struct.SceneOwnedAux, ptr %aux, i64 0, i32 1
  %c0 = insertvalue %struct.AccelSettings poison, i32 %limit, 0
  %c1 = insertvalue %struct.AccelSettings %c0, i32 %depth, 1
  %c2 = insertvalue %struct.AccelSettings %c1, i32 %isect, 2
  %c3 = insertvalue %struct.AccelSettings %c2, i32 %traversal, 3
  %c4 = insertvalue %struct.AccelSettings %c3, float %bonus, 4
  store %struct.AccelSettings %c4, ptr %settings, align 8
  br label %done
done:
  ret i1 %valid
}

; Function options are scene-owned. The parse arena resets after each
; directive, and the diagnostic report has a different path from the film.
define dso_local ptr @pbrt_scene_function_strings(ptr %sc) nounwind {
entry:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %ok = icmp ne ptr %aux, null
  %slot = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 9
  %result = select i1 %ok, ptr %slot, ptr null
  ret ptr %result
}

; One scene owns the immutable emission tables. Area-light expansion and
; attribute copies borrow the same table instead of duplicating 471 samples.
%struct.PbrtEmission = type { ptr, float, float, float, [471 x float] }
@g_spec_CIE_Y = external constant [471 x float]
declare float @pbrt_blackbody_normalized(float, float) nounwind memory(none)
declare float @pbrt_piecewise_linear_eval(ptr readonly captures(none), i32, float) nounwind memory(read)
declare float @pbrt_scaled_interleaved_eval(ptr, i32, float, float) nounwind memory(read)
declare float @pbrt_interleaved_scale(ptr, i32, i32) nounwind memory(read)

define dso_local ptr @pbrt_scene_blackbody(ptr %sc, float %temperature) nounwind {
entry:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %has = icmp ne ptr %aux, null
  br i1 %has, label %lookup, label %fail
lookup:
  %headp = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 8
  %head = load ptr, ptr %headp, align 8
  br label %search
search:
  %node = phi ptr [ %head, %lookup ], [ %next, %advance ]
  %end = icmp eq ptr %node, null
  br i1 %end, label %create, label %check
check:
  %tp = getelementptr %struct.PbrtEmission, ptr %node, i64 0, i32 1
  %t = load float, ptr %tp, align 4
  %pos = fcmp oge float %t, 0.0
  %eq = fcmp oeq float %t, %temperature
  %match = and i1 %pos, %eq
  br i1 %match, label %reuse, label %advance
reuse:
  ret ptr %node
advance:
  %next = load ptr, ptr %node, align 8
  br label %search
create:
  %sizep = getelementptr %struct.PbrtEmission, ptr null, i64 1
  %size = ptrtoint ptr %sizep to i64
  %table = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %oom = icmp eq ptr %table, null
  br i1 %oom, label %fail, label %sample
sample:
  %i = phi i64 [ 0, %create ], [ %inc, %sample ]
  %sum = phi float [ 0.0, %create ], [ %y, %sample ]
  %max = phi float [ 0.0, %create ], [ %peak, %sample ]
  %nm = add i64 %i, 360
  %lambda = uitofp i64 %nm to float
  %v = call float @pbrt_blackbody_normalized(float %lambda, float %temperature)
  %out = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 4, i64 %i
  store float %v, ptr %out, align 4
  %cy = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i
  %w = load float, ptr %cy, align 4
  %contribution = fmul float %w, %v
  %y = fadd float %sum, %contribution
  %larger = fcmp ogt float %v, %max
  %peak = select i1 %larger, float %v, float %max
  %inc = add i64 %i, 1
  %more = icmp ult i64 %inc, 471
  br i1 %more, label %sample, label %publish
publish:
  %key = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 1
  %yp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 2
  %mp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 3
  store ptr %head, ptr %table, align 8
  store float %temperature, ptr %key, align 4
  store float %y, ptr %yp, align 4
  store float %peak, ptr %mp, align 4
  store ptr %table, ptr %headp, align 8
  ret ptr %table
fail:
  ret ptr null
}

; Tabulate interleaved (lambda, value) pairs at 360..830 nm into an immutable
; scene-owned PbrtEmission table (key = -1.0 so blackbody cache ignores it).
; mode 0 uses the supplied knots, 1 extends named spectra, 2 also normalizes named illuminants.
define dso_local ptr @pbrt_scene_emission_pairs(ptr %sc, ptr readonly captures(none) %pairs, i32 %nfloats, i32 %mode) nounwind {
entry:
  %bad_p = icmp eq ptr %pairs, null
  %bad_n = icmp slt i32 %nfloats, 2
  %odd_bit = and i32 %nfloats, 1
  %bad_odd = icmp ne i32 %odd_bit, 0
  %b0 = or i1 %bad_p, %bad_n
  %bad = or i1 %b0, %bad_odd
  br i1 %bad, label %fail, label %get_aux
get_aux:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %has = icmp ne ptr %aux, null
  br i1 %has, label %create, label %fail
create:
  %headp = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 8
  %head = load ptr, ptr %headp, align 8
  %sizep = getelementptr %struct.PbrtEmission, ptr null, i64 1
  %size = ptrtoint ptr %sizep to i64
  %table = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %oom = icmp eq ptr %table, null
  %use_clamped = icmp ne i32 %mode, 0
  %normalized = icmp eq i32 %mode, 2
  %do_norm = zext i1 %normalized to i32
  %scale = call float @pbrt_interleaved_scale(ptr %pairs, i32 %nfloats, i32 %do_norm)
  br i1 %oom, label %fail, label %sample
sample:
  %i = phi i64 [ 0, %create ], [ %inc, %eval_done ]
  %sum = phi float [ 0.0, %create ], [ %y, %eval_done ]
  %max = phi float [ 0.0, %create ], [ %peak, %eval_done ]
  %nm = add i64 %i, 360
  %lambda = uitofp i64 %nm to float
  br i1 %use_clamped, label %eval_clamped, label %eval_zero
eval_clamped:
  %vc = call float @pbrt_scaled_interleaved_eval(ptr %pairs, i32 %nfloats, float %lambda, float %scale)
  br label %eval_done
eval_zero:
  %vz = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %nfloats, float %lambda)
  br label %eval_done
eval_done:
  %v = phi float [ %vc, %eval_clamped ], [ %vz, %eval_zero ]
  %out = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 4, i64 %i
  store float %v, ptr %out, align 4
  %cy = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i
  %w = load float, ptr %cy, align 4
  %contribution = fmul float %w, %v
  %y = fadd float %sum, %contribution
  %larger = fcmp ogt float %v, %max
  %peak = select i1 %larger, float %v, float %max
  %inc = add i64 %i, 1
  %more = icmp ult i64 %inc, 471
  br i1 %more, label %sample, label %publish
publish:
  %key = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 1
  %yp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 2
  %mp = getelementptr %struct.PbrtEmission, ptr %table, i64 0, i32 3
  store ptr %head, ptr %table, align 8
  store float -1.0, ptr %key, align 4
  store float %y, ptr %yp, align 4
  store float %peak, ptr %mp, align 4
  store ptr %table, ptr %headp, align 8
  ret ptr %table
fail:
  ret ptr null
}

define internal i32 @scene_fnv1a_32(ptr captures(none) %s) nounwind memory(read) alwaysinline {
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

; Insert or overwrite (so latest duplicate ObjectBegin name wins) proto index+1 into open-addressing hash table
define internal void @proto_ht_upsert(ptr captures(none) %ht, i32 %mask, ptr captures(none) %prs, ptr captures(none) %name, i32 %idx_p1) nounwind {
entry:
  %h = call i32 @scene_fnv1a_32(ptr %name)
  %pos0 = and i32 %h, %mask
  br label %probe
probe:
  %pos = phi i32 [ %pos0, %entry ], [ %pos_n, %step ]
  %pos64 = zext i32 %pos to i64
  %slp = getelementptr inbounds i32, ptr %ht, i64 %pos64
  %slv = load i32, ptr %slp, align 4
  %emp = icmp eq i32 %slv, 0
  br i1 %emp, label %put, label %chk
chk:
  %ei = sub nuw nsw i32 %slv, 1
  %ei64 = zext i32 %ei to i64
  %pr_sp = getelementptr inbounds ptr, ptr %prs, i64 %ei64
  %pr = load ptr, ptr %pr_sp, align 8
  %pr_ok = icmp ne ptr %pr, null
  br i1 %pr_ok, label %chk_nm, label %step
chk_nm:
  %nmp = getelementptr inbounds %struct.PbrtProto, ptr %pr, i64 0, i32 0
  %pn = load ptr, ptr %nmp, align 8
  %pn_ok = icmp ne ptr %pn, null
  br i1 %pn_ok, label %cmp_nm, label %step
cmp_nm:
  %eq = call i32 @lml_str_eq(ptr %pn, ptr %name)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %put, label %step
step:
  %p1 = add i32 %pos, 1
  %pos_n = and i32 %p1, %mask
  br label %probe
put:
  store i32 %idx_p1, ptr %slp, align 4
  ret void
}

define dso_local ptr @pbrt_scene_begin_proto(ptr captures(none) %sc, ptr captures(none) %name) nounwind {
entry:
  %bad_sc = icmp eq ptr %sc, null
  br i1 %bad_sc, label %ret_null, label %get_aux
get_aux:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %no_aux = icmp eq ptr %aux, null
  br i1 %no_aux, label %ret_null, label %alloc_pr
alloc_pr:
  %szp = getelementptr %struct.PbrtProto, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  %pr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %sz)
  %oom_pr = icmp eq ptr %pr, null
  br i1 %oom_pr, label %ret_null, label %dup_nm
dup_nm:
  %has_nm = icmp ne ptr %name, null
  br i1 %has_nm, label %do_dup, label %grow_pr
do_dup:
  %dup = call ptr @pbrt_strdup(ptr %name)
  %oom_d = icmp eq ptr %dup, null
  br i1 %oom_d, label %fail_pr, label %st_nm
st_nm:
  %nm_p = getelementptr inbounds %struct.PbrtProto, ptr %pr, i64 0, i32 0
  store ptr %dup, ptr %nm_p, align 8
  br label %grow_pr
grow_pr:
  %nm_saved = phi ptr [ null, %dup_nm ], [ %dup, %st_nm ]
  %pap = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 3
  %pnp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 4
  %pcp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 5
  %slot = call ptr @grow_array(ptr %pap, ptr %pnp, ptr %pcp, i64 8)
  %oom_sl = icmp eq ptr %slot, null
  br i1 %oom_sl, label %fail_nm, label %ok
ok:
  store ptr %pr, ptr %slot, align 8
  %has_nms = icmp ne ptr %nm_saved, null
  br i1 %has_nms, label %ht_upd, label %ret_pr
ht_upd:
  %prs_cur = load ptr, ptr %pap, align 8
  %n_prs = load i32, ptr %pnp, align 4
  %htp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 6
  %hcp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 7
  %ht = load ptr, ptr %htp, align 8
  %hcap = load i32, ptr %hcp, align 4
  %load2 = shl i32 %n_prs, 1
  %ht_n = icmp eq ptr %ht, null
  %ht_full = icmp sgt i32 %load2, %hcap
  %ht_need = or i1 %ht_n, %ht_full
  br i1 %ht_need, label %ht_grow, label %ht_ins
ht_grow:
  %hc_hi = icmp sge i32 %hcap, 268435456
  br i1 %hc_hi, label %ret_pr, label %ht_grow_ok
ht_grow_ok:
  %hc_z = icmp sle i32 %hcap, 0
  %hc_dbl = shl i32 %hcap, 1
  %nhc0 = select i1 %hc_z, i32 32, i32 %hc_dbl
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
  br i1 %nht_n, label %ret_pr, label %ht_rehash_init
ht_rehash_init:
  %nmask = sub i32 %nhc, 1
  br label %ht_rehash
ht_rehash:
  %ri = phi i32 [ 0, %ht_rehash_init ], [ %ri1, %ht_rehash_next ]
  %rd = icmp sge i32 %ri, %n_prs
  br i1 %rd, label %ht_commit, label %ht_rehash_step
ht_rehash_step:
  %ri64 = zext i32 %ri to i64
  %rsl = getelementptr inbounds ptr, ptr %prs_cur, i64 %ri64
  %rpr = load ptr, ptr %rsl, align 8
  %rpr_ok = icmp ne ptr %rpr, null
  br i1 %rpr_ok, label %ht_rehash_nm, label %ht_rehash_next
ht_rehash_nm:
  %rnmp = getelementptr inbounds %struct.PbrtProto, ptr %rpr, i64 0, i32 0
  %rnm = load ptr, ptr %rnmp, align 8
  %rnm_ok = icmp ne ptr %rnm, null
  br i1 %rnm_ok, label %ht_rehash_ins, label %ht_rehash_next
ht_rehash_ins:
  %ri_p1 = add nuw nsw i32 %ri, 1
  call void @proto_ht_upsert(ptr %nht, i32 %nmask, ptr %prs_cur, ptr %rnm, i32 %ri_p1)
  br label %ht_rehash_next
ht_rehash_next:
  %ri1 = add nuw nsw i32 %ri, 1
  br label %ht_rehash
ht_commit:
  call void @lml_free(ptr %ht)
  store ptr %nht, ptr %htp, align 8
  store i32 %nhc, ptr %hcp, align 4
  br label %ret_pr
ht_ins:
  %hmask = sub i32 %hcap, 1
  call void @proto_ht_upsert(ptr %ht, i32 %hmask, ptr %prs_cur, ptr %nm_saved, i32 %n_prs)
  br label %ret_pr
ret_pr:
  ret ptr %pr
fail_nm:
  call void @lml_free(ptr %nm_saved)
  br label %fail_pr
fail_pr:
  call void @lml_free(ptr %pr)
  br label %ret_null
ret_null:
  ret ptr null
}

define dso_local i32 @pbrt_proto_add_mesh(ptr %proto, ptr %mesh) nounwind {
entry:
  %b0 = icmp eq ptr %proto, null
  %b1 = icmp eq ptr %mesh, null
  %bad = or i1 %b0, %b1
  br i1 %bad, label %fail, label %go
go:
  %ap = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 1
  %np = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 2
  %cp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 3
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %mesh, i64 %sz, i1 false)
  ; The high bit of field 11 is reserved for per-face texture IDs.
  %other_p = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 5
  %curve_p = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 8
  %others = load i32, ptr %other_p, align 4
  %segments = load i32, ptr %curve_p, align 4
  %prev = add i32 %others, %segments
  %pos = add i32 %prev, %idx
  %ordinal = add i32 %pos, 1
  %order_p = getelementptr %struct.PbrtTriMesh, ptr %slot, i64 0, i32 11
  store i32 %ordinal, ptr %order_p, align 4
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_proto_add_shape(ptr %proto, ptr %shape) nounwind {
entry:
  %b0 = icmp eq ptr %proto, null
  %b1 = icmp eq ptr %shape, null
  %bad = or i1 %b0, %b1
  br i1 %bad, label %fail, label %go
go:
  %ap = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 4
  %np = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 5
  %cp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 6
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtShape, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  call void @llvm.memcpy.p0.p0.i64(ptr %slot, ptr %shape, i64 %sz, i1 false)
  ; Reserve the existing alignment gap for the one-based declaration order.
  %other_p = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 2
  %curve_p = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 8
  %others = load i32, ptr %other_p, align 4
  %segments = load i32, ptr %curve_p, align 4
  %prev = add i32 %others, %segments
  %pos = add i32 %prev, %idx
  %ordinal = add i32 %pos, 1
  %order_p = getelementptr i32, ptr %slot, i64 1
  store i32 %ordinal, ptr %order_p, align 4
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_proto_add_curve(ptr %proto, ptr %curve) nounwind {
entry:
  %id = call i32 @pbrt_proto_add_curve_parent(ptr %proto, ptr %curve, i32 0)
  ret i32 %id
}

define dso_local i32 @pbrt_proto_add_curve_parent(ptr %proto, ptr %curve, i32 %depth) nounwind {
entry:
  %b0 = icmp eq ptr %proto, null
  %b1 = icmp eq ptr %curve, null
  %bad = or i1 %b0, %b1
  br i1 %bad, label %fail, label %go
go:
  %ap = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 7
  %np = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 8
  %cp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 9
  %idx = call i32 @pbrt_curve_append(ptr %ap, ptr %np, ptr %cp, ptr %curve, i32 %depth)
  ret i32 %idx
fail:
  ret i32 -1
}

define dso_local i32 @pbrt_proto_finalize(ptr %proto, ptr %textures) nounwind {
entry:
  %is_n = icmp eq ptr %proto, null
  br i1 %is_n, label %ret0, label %go
ret0:
  ret i32 0
go:
  %mp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 1
  %nmp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 2
  %shp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 4
  %nshp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 5
  %cvp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 7
  %ncvp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 8
  %bvh = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 10
  %ltp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 11
  %ibp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 12
  call void @pbrt_bvh_free(ptr %bvh)
  %meshes = load ptr, ptr %mp, align 8
  %n_meshes = load i32, ptr %nmp, align 4
  %shapes = load ptr, ptr %shp, align 8
  %n_shapes = load i32, ptr %nshp, align 4
  %curves = load ptr, ptr %cvp, align 8
  %n_curves = load i32, ptr %ncvp, align 4
  %children_p = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 13
  %count_p = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 14
  %children = load ptr, ptr %children_p, align 8
  %count = load i32, ptr %count_p, align 4
  ; BVHAggregate defaults to one primitive per SAH leaf inside prototypes.
  ; The world accelerator's separate leaf limit would change tie ordering.
  %ok = call i32 @pbrt_bvh_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr %children, i32 %count, ptr %textures, i32 1, ptr null)
  %is_ok = icmp ne i32 %ok, 0
  br i1 %is_ok, label %mark_ok, label %ret_fail
mark_ok:
  store ptr %textures, ptr %ltp, align 8
  store i32 1, ptr %ibp, align 4
  ret i32 %ok
ret_fail:
  store i32 0, ptr %ibp, align 4
  ret i32 0
}

define dso_local ptr @pbrt_scene_find_proto(ptr captures(none) %sc, ptr captures(none) %name) nounwind memory(read) {
entry:
  %b0 = icmp eq ptr %sc, null
  %b1 = icmp eq ptr %name, null
  %bad = or i1 %b0, %b1
  br i1 %bad, label %nf, label %chk_aux
chk_aux:
  %ap = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux = load ptr, ptr %ap, align 8
  %no_aux = icmp eq ptr %aux, null
  br i1 %no_aux, label %nf, label %ld_arr
ld_arr:
  %pr_pp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 3
  %npr_p = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 4
  %htp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 6
  %hcp = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux, i64 0, i32 7
  %prs = load ptr, ptr %pr_pp, align 8
  %n_prs = load i32, ptr %npr_p, align 4
  %ht = load ptr, ptr %htp, align 8
  %hcap = load i32, ptr %hcp, align 4
  %no_prs = icmp eq ptr %prs, null
  %empty = icmp sle i32 %n_prs, 0
  %skip = or i1 %no_prs, %empty
  br i1 %skip, label %nf, label %chk_ht
chk_ht:
  %has_ht = icmp ne ptr %ht, null
  %has_hc = icmp sgt i32 %hcap, 0
  %use_ht = and i1 %has_ht, %has_hc
  br i1 %use_ht, label %ht_init, label %loop_init
ht_init:
  %mask = sub i32 %hcap, 1
  %h = call i32 @scene_fnv1a_32(ptr %name)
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
  %ei = sub nuw nsw i32 %slv, 1
  %ei64 = zext i32 %ei to i64
  %hslot = getelementptr inbounds ptr, ptr %prs, i64 %ei64
  %hpr = load ptr, ptr %hslot, align 8
  %hpr_ok = icmp ne ptr %hpr, null
  br i1 %hpr_ok, label %ht_nm, label %ht_next
ht_nm:
  %hnmp = getelementptr inbounds %struct.PbrtProto, ptr %hpr, i64 0, i32 0
  %hpn = load ptr, ptr %hnmp, align 8
  %hpn_ok = icmp ne ptr %hpn, null
  br i1 %hpn_ok, label %ht_cmp, label %ht_next
ht_cmp:
  %heq = call i32 @lml_str_eq(ptr %hpn, ptr %name)
  %hhit = icmp ne i32 %heq, 0
  br i1 %hhit, label %ht_found, label %ht_next
ht_found:
  ret ptr %hpr
ht_next:
  %pos_p1 = add i32 %pos, 1
  %pos_n = and i32 %pos_p1, %mask
  br label %ht_loop

loop_init:
  %start = sub i32 %n_prs, 1
  br label %loop
loop:
  %i = phi i32 [ %start, %loop_init ], [ %im1, %next ]
  %done = icmp slt i32 %i, 0
  br i1 %done, label %nf, label %chk
chk:
  %i64 = sext i32 %i to i64
  %slot = getelementptr inbounds ptr, ptr %prs, i64 %i64
  %pr = load ptr, ptr %slot, align 8
  %pr_ok = icmp ne ptr %pr, null
  br i1 %pr_ok, label %chk_nm, label %next
chk_nm:
  %nmp = getelementptr inbounds %struct.PbrtProto, ptr %pr, i64 0, i32 0
  %pn = load ptr, ptr %nmp, align 8
  %pn_ok = icmp ne ptr %pn, null
  br i1 %pn_ok, label %cmp_nm, label %next
cmp_nm:
  %eq = call i32 @lml_str_eq(ptr %pn, ptr %name)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %found, label %next
found:
  ret ptr %pr
next:
  %im1 = sub i32 %i, 1
  br label %loop
nf:
  ret ptr null
}

define dso_local i32 @pbrt_scene_add_instance(ptr %sc, ptr %proto, ptr %worldFromObj, i32 %swaps_handedness) nounwind {
entry:
  %idx = call i32 @pbrt_scene_add_instance_at(ptr %sc, ptr null, ptr %proto, ptr %worldFromObj, i32 %swaps_handedness, ptr null)
  ret i32 %idx
}

; A null parent selects the world. The caller transfers ownership of
; motion on success. The shared prototype remains owned by the scene.
define dso_local i32 @pbrt_scene_add_instance_at(ptr %sc, ptr %parent, ptr %proto, ptr %worldFromObj, i32 %swaps_handedness, ptr %motion) nounwind {
entry:
  %b0 = icmp eq ptr %sc, null
  %b1 = icmp eq ptr %proto, null
  %b2 = icmp eq ptr %worldFromObj, null
  %b01 = or i1 %b0, %b1
  %bad = or i1 %b01, %b2
  br i1 %bad, label %fail, label %choose
choose:
  %top = icmp eq ptr %parent, null
  br i1 %top, label %world, label %child
world:
  %aux = call ptr @ensure_scene_aux(ptr %sc)
  %no_aux = icmp eq ptr %aux, null
  br i1 %no_aux, label %fail, label %global
global:
  %array = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 0
  %count = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 1
  %cap = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 2
  br label %grow
child:
  %kids = getelementptr %struct.PbrtProto, ptr %parent, i64 0, i32 13
  %n_kids = getelementptr %struct.PbrtProto, ptr %parent, i64 0, i32 14
  %cap_kids = getelementptr %struct.PbrtProto, ptr %parent, i64 0, i32 15
  br label %grow
grow:
  %ap = phi ptr [ %array, %global ], [ %kids, %child ]
  %np = phi ptr [ %count, %global ], [ %n_kids, %child ]
  %cp = phi ptr [ %cap, %global ], [ %cap_kids, %child ]
  %idx = load i32, ptr %np, align 4
  %sp = getelementptr %struct.PbrtInstance, ptr null, i64 1
  %sz = ptrtoint ptr %sp to i64
  %slot = call ptr @grow_array(ptr %ap, ptr %np, ptr %cp, i64 %sz)
  %oom = icmp eq ptr %slot, null
  br i1 %oom, label %fail, label %ok
ok:
  %pbvh = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 10
  %if0 = getelementptr %struct.PbrtInstance, ptr %slot, i64 0, i32 0
  %if1 = getelementptr %struct.PbrtInstance, ptr %slot, i64 0, i32 1
  %if2 = getelementptr %struct.PbrtInstance, ptr %slot, i64 0, i32 2
  store ptr %pbvh, ptr %if0, align 8
  call void @llvm.memcpy.p0.p0.i64(ptr %if1, ptr %worldFromObj, i64 ptrtoint (ptr getelementptr (%struct.Transform, ptr null, i32 1) to i64), i1 false)
  %if3 = getelementptr %struct.PbrtInstance, ptr %slot, i64 0, i32 3
  store ptr %motion, ptr %if3, align 8
  store i32 %swaps_handedness, ptr %if2, align 4
  ret i32 %idx
fail:
  ret i32 -1
}

define internal void @free_instances(ptr %array, i32 %count) nounwind {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %body ]
  %end = icmp sge i32 %i, %count
  br i1 %end, label %done, label %body
body:
  %motion_p = getelementptr %struct.PbrtInstance, ptr %array, i32 %i, i32 3
  %motion = load ptr, ptr %motion_p, align 8
  call void @lml_free(ptr %motion)
  %next = add i32 %i, 1
  br label %loop
done:
  call void @lml_free(ptr %array)
  ret void
}

define internal i32 @clamp_i32(i32 %v, i32 %lo, i32 %hi) nounwind memory(none) alwaysinline {
entry:
  %lt = icmp slt i32 %v, %lo
  %v0 = select i1 %lt, i32 %lo, i32 %v
  %gt = icmp sgt i32 %v0, %hi
  %res = select i1 %gt, i32 %hi, i32 %v0
  ret i32 %res
}

define dso_local i32 @pbrt_scene_finalize(ptr %sc) nounwind {
entry:
  ; Set the final scene value before any integrator starts its workers.
  %disable_filter = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 4)
  %filter_bit = zext i1 %disable_filter to i32
  call void @pbrt_set_disable_texture_filtering(i32 %filter_bit)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fpix = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %pix = load ptr, ptr %fpix, align 8
  %need_film = icmp eq ptr %pix, null
  br i1 %need_film, label %init_film, label %build_bvh
init_film:
  %fw = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %fx0 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %fy0 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %fx1 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %fy1 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %fmc = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fflt = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %w = load i32, ptr %fw, align 4
  %h = load i32, ptr %fh, align 4
  %w_ok = icmp sgt i32 %w, 0
  %h_ok = icmp sgt i32 %h, 0
  %wh_pos = and i1 %w_ok, %h_ok
  br i1 %wh_pos, label %chk_wh_cap, label %ret_fail
chk_wh_cap:
  %w64 = zext i32 %w to i64
  %h64 = zext i32 %h to i64
  %npix_m = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %w64, i64 %h64)
  %npix_v = extractvalue { i64, i1 } %npix_m, 0
  %npix_ov = extractvalue { i64, i1 } %npix_m, 1
  %npix_hi = icmp ugt i64 %npix_v, 268435456 ; 256M pixels cap
  %wh_bad = or i1 %npix_ov, %npix_hi
  br i1 %wh_bad, label %ret_fail, label %clamp_film_b
clamp_film_b:
  %x0_r = load i32, ptr %fx0, align 4
  %y0_r = load i32, ptr %fy0, align 4
  %x1_r = load i32, ptr %fx1, align 4
  %y1_r = load i32, ptr %fy1, align 4
  %x0 = call i32 @clamp_i32(i32 %x0_r, i32 0, i32 %w)
  %y0 = call i32 @clamp_i32(i32 %y0_r, i32 0, i32 %h)
  %x1 = call i32 @clamp_i32(i32 %x1_r, i32 0, i32 %w)
  %y1 = call i32 @clamp_i32(i32 %y1_r, i32 0, i32 %h)
  %ex_bad = icmp sge i32 %x0, %x1
  %ey_bad = icmp sge i32 %y0, %y1
  %eb_bad = or i1 %ex_bad, %ey_bad
  br i1 %eb_bad, label %ret_fail, label %do_film_init
do_film_init:
  %fir = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %ff8 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %saved_ir = load float, ptr %fir, align 4
  %opt_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12
  %saved_opts = load %struct.FilmOptions, ptr %opt_p, align 8
  %saved_f8 = load i32, ptr %ff8, align 4
  %mc = load float, ptr %fmc, align 4
  %ok_f = call i32 @pbrt_film_init(ptr %film, i32 %w, i32 %h, i32 %x0, i32 %y0, i32 %x1, i32 %y1, float %mc, ptr %fflt)
  %ok_fb = icmp ne i32 %ok_f, 0
  br i1 %ok_fb, label %restore_ir, label %ret_fail
restore_ir:
  store %struct.FilmOptions %saved_opts, ptr %opt_p, align 8
  store i32 %saved_f8, ptr %ff8, align 4
  %has_ir = fcmp ogt float %saved_ir, 0.0
  br i1 %has_ir, label %do_restore_ir, label %sync_cam
do_restore_ir:
  call void @pbrt_film_set_imaging_ratio(ptr %film, float %saved_ir)
  br label %sync_cam
sync_cam:
  ; Sync camera resolution with finalized film dimensions while preserving
  ; any explicit screenwindow and world render origin.
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %ck_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0
  %cxf_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  %cfov_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 2
  %csw0_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %csw1_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %csw2_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %csw3_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %clr_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %cfd_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 9
  %cs0_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 10
  %cs1_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 11
  %crx_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %cry_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %cm_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 14
  %corig_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 15
  %ck = load i32, ptr %ck_p, align 4
  %cfov = load float, ptr %cfov_p, align 4
  %osw0 = load float, ptr %csw0_p, align 4
  %osw1 = load float, ptr %csw1_p, align 4
  %osw2 = load float, ptr %csw2_p, align 4
  %osw3 = load float, ptr %csw3_p, align 4
  %clr = load float, ptr %clr_p, align 4
  %cfd = load float, ptr %cfd_p, align 4
  %cs0 = load float, ptr %cs0_p, align 4
  %cs1 = load float, ptr %cs1_p, align 4
  %orx = load i32, ptr %crx_p, align 4
  %ory = load i32, ptr %cry_p, align 4
  %cm = load i32, ptr %cm_p, align 4
  %oorig = load %struct.Vec3f, ptr %corig_p, align 4
  %orx_p = icmp sgt i32 %orx, 0
  %ory_p = icmp sgt i32 %ory, 0
  %orxc = select i1 %orx_p, i32 %orx, i32 1
  %oryc = select i1 %ory_p, i32 %ory, i32 1
  %orx_f = sitofp i32 %orxc to float
  %ory_f = sitofp i32 %oryc to float
  %oasp = fdiv float %orx_f, %ory_f
  %ogt1 = fcmp ogt float %oasp, 1.0
  %onasp = fneg float %oasp
  %oinva = fdiv float 1.0, %oasp
  %oninva = fneg float %oinva
  %dx0 = select i1 %ogt1, float %onasp, float -1.0
  %dx1 = select i1 %ogt1, float %oasp, float 1.0
  %dy0 = select i1 %ogt1, float -1.0, float %oninva
  %dy1 = select i1 %ogt1, float 1.0, float %oinva
  %ed0 = fcmp oeq float %osw0, %dx0
  %ed1 = fcmp oeq float %osw1, %dx1
  %ed2 = fcmp oeq float %osw2, %dy0
  %ed3 = fcmp oeq float %osw3, %dy1
  %ed01 = and i1 %ed0, %ed1
  %ed23 = and i1 %ed2, %ed3
  %is_def_sw = and i1 %ed01, %ed23
  %z0 = fcmp oeq float %osw0, 0.0
  %z1 = fcmp oeq float %osw1, 0.0
  %z2 = fcmp oeq float %osw2, 0.0
  %z3 = fcmp oeq float %osw3, 0.0
  %z01 = and i1 %z0, %z1
  %z23 = and i1 %z2, %z3
  %is_zero_sw = and i1 %z01, %z23
  %use_def_sw = or i1 %is_def_sw, %is_zero_sw
  %has_sw = select i1 %use_def_sw, i32 0, i32 1
  ; A changed film size rebuilds only the raster projection.
  %motion_slot = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0, i32 2
  %saved_motion = load ptr, ptr %motion_slot, align 8
  call void @pbrt_camera_init(ptr %cam, i32 %ck, ptr %cxf_p, float %cfov, i32 %w, i32 %h, float %clr, float %cfd, float %cs0, float %cs1, i32 %cm, i32 %has_sw, float %osw0, float %osw1, float %osw2, float %osw3)
  store ptr %saved_motion, ptr %motion_slot, align 8
  store %struct.Vec3f %oorig, ptr %corig_p, align 4
  br label %build_bvh

build_bvh:
  %aux_ok = call i1 @pbrt_film_init_aux(ptr %film)
  br i1 %aux_ok, label %build_accel, label %ret_fail
build_accel:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %cvp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 26
  %ncvp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 27
  %shp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %nshp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  ; Free any prior BVH/LightSampler/inf_light_ids so re-calling finalize never leaks
  call void @pbrt_bvh_free(ptr %bvh)
  %ls_clr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  call void @pbrt_light_sampler_free(ptr %ls_clr)
  %f39_clr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %f40_clr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %old_inf = load ptr, ptr %f39_clr, align 8
  call void @lml_free(ptr %old_inf)
  store ptr null, ptr %f39_clr, align 8
  store i32 0, ptr %f40_clr, align 4

  %meshes = load ptr, ptr %mp, align 8
  %n_meshes = load i32, ptr %nmp, align 4
  %curves = load ptr, ptr %cvp, align 8
  %n_curves = load i32, ptr %ncvp, align 4
  %shapes = load ptr, ptr %shp, align 8
  %n_shapes = load i32, ptr %nshp, align 4
  %ak_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 41
  %ak = load i32, ptr %ak_p, align 4
  %opt_aux_ptr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %opt_aux = load ptr, ptr %opt_aux_ptr, align 8
  %opt_addr = getelementptr %struct.SceneOwnedAux, ptr %opt_aux, i64 0, i32 1
  %have_opts = icmp ne ptr %opt_aux, null
  %opts = select i1 %have_opts, ptr %opt_addr, ptr null
  %is_kd = icmp eq i32 %ak, 1
  %is_hl = icmp eq i32 %ak, 2
  br label %sync_prototypes
sync_prototypes:
  %tex_bvh_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %tex_bvh = load ptr, ptr %tex_bvh_p, align 8
  %aux_b_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux_b = load ptr, ptr %aux_b_p, align 8
  %has_aux_b = icmp ne ptr %aux_b, null
  br i1 %has_aux_b, label %chk_protos, label %call_bvh_ex
chk_protos:
  %pr_b_pp = getelementptr %struct.PbrtSceneAux, ptr %aux_b, i64 0, i32 3
  %npr_b_p = getelementptr %struct.PbrtSceneAux, ptr %aux_b, i64 0, i32 4
  %pr_b_arr = load ptr, ptr %pr_b_pp, align 8
  %npr_b = load i32, ptr %npr_b_p, align 4
  br label %pr_sync_loop
pr_sync_loop:
  %psi = phi i32 [ 0, %chk_protos ], [ %psi1, %pr_sync_next ]
  %psd = icmp sge i32 %psi, %npr_b
  br i1 %psd, label %ld_inst, label %pr_sync_step
pr_sync_step:
  %psi64 = sext i32 %psi to i64
  %pr_slot_b = getelementptr ptr, ptr %pr_b_arr, i64 %psi64
  %pr_b = load ptr, ptr %pr_slot_b, align 8
  %pr_b_ok = icmp ne ptr %pr_b, null
  br i1 %pr_b_ok, label %pr_sync_chk, label %pr_sync_next
pr_sync_chk:
  %pr_lt_p = getelementptr inbounds %struct.PbrtProto, ptr %pr_b, i64 0, i32 11
  %pr_ib_p = getelementptr inbounds %struct.PbrtProto, ptr %pr_b, i64 0, i32 12
  %pr_lt = load ptr, ptr %pr_lt_p, align 8
  %pr_ib = load i32, ptr %pr_ib_p, align 4
  %not_built = icmp eq i32 %pr_ib, 0
  br i1 %not_built, label %pr_sync_re, label %pr_chk_tex
pr_chk_tex:
  %tex_moved = icmp ne ptr %pr_lt, %tex_bvh
  br i1 %tex_moved, label %pr_try_patch, label %pr_sync_next
pr_try_patch:
  ; Patch MBVH8Pack.textures in O(1) when sc->textures reallocated (avoids destroying & rebuilding proto BVHs!)
  %pr_bvh_p = getelementptr inbounds %struct.PbrtProto, ptr %pr_b, i64 0, i32 10
  %pb_ndp = getelementptr inbounds %struct.PbrtBVH, ptr %pr_bvh_p, i64 0, i32 0
  %pb_nnp = getelementptr inbounds %struct.PbrtBVH, ptr %pr_bvh_p, i64 0, i32 1
  %pb_nd = load ptr, ptr %pb_ndp, align 8
  %pb_nn = load i32, ptr %pb_nnp, align 4
  %is_empty_bvh0 = icmp eq i32 %pb_nn, 0
  %is_empty_bvh1 = icmp eq ptr %pb_nd, null
  %is_empty_bvh = and i1 %is_empty_bvh0, %is_empty_bvh1
  br i1 %is_empty_bvh, label %pr_patch_lt, label %pr_chk_mbvh
pr_chk_mbvh:
  ; Only O(1)-patch if already built with non-null textures (alpha classification already matches!) and MBVH8Pack is present
  %is_mbvh0 = icmp slt i32 %pb_nn, 0
  %is_mbvh1 = icmp ne ptr %pb_nd, null
  %had_tex = icmp ne ptr %pr_lt, null
  %has_tex_now = icmp ne ptr %tex_bvh, null
  %pm0 = and i1 %is_mbvh0, %is_mbvh1
  %pm1 = and i1 %had_tex, %has_tex_now
  %can_patch = and i1 %pm0, %pm1
  br i1 %can_patch, label %pr_do_patch, label %pr_sync_re
pr_do_patch:
  %pk_tex_p = getelementptr inbounds %struct.MBVH8Pack, ptr %pb_nd, i64 0, i32 10
  store ptr %tex_bvh, ptr %pk_tex_p, align 8
  br label %pr_patch_lt
pr_patch_lt:
  store ptr %tex_bvh, ptr %pr_lt_p, align 8
  br label %pr_sync_next
pr_sync_re:
  %re_ok = call i32 @pbrt_proto_finalize(ptr %pr_b, ptr %tex_bvh)
  %re_bad = icmp eq i32 %re_ok, 0
  br i1 %re_bad, label %ret_fail, label %pr_sync_next
pr_sync_next:
  %psi1 = add i32 %psi, 1
  br label %pr_sync_loop
ld_inst:
  %inst_pp = getelementptr %struct.PbrtSceneAux, ptr %aux_b, i64 0, i32 0
  %ninst_p = getelementptr %struct.PbrtSceneAux, ptr %aux_b, i64 0, i32 1
  %inst_l = load ptr, ptr %inst_pp, align 8
  %ninst_l = load i32, ptr %ninst_p, align 4
  %raw_limit = load i32, ptr %opt_addr, align 4
  %positive = icmp sgt i32 %raw_limit, 0
  %opt_limit = select i1 %positive, i32 %raw_limit, i32 4
  br label %call_bvh_ex
call_bvh_ex:
  %insts = phi ptr [ null, %sync_prototypes ], [ %inst_l, %ld_inst ]
  %n_insts = phi i32 [ 0, %sync_prototypes ], [ %ninst_l, %ld_inst ]
  %limit = phi i32 [ 4, %sync_prototypes ], [ %opt_limit, %ld_inst ]
  %large = icmp sgt i32 %limit, 255
  %max_prims = select i1 %large, i32 255, i32 %limit
  %middle = icmp eq i32 %ak, 4
  %equal = icmp eq i32 %ak, 3
  %mode = select i1 %middle, i32 -2, i32 %max_prims
  %split = select i1 %equal, i32 -1, i32 %mode
  %binary = select i1 %is_hl, i32 -3, i32 %split
  %policy = select i1 %is_kd, i32 -4, i32 %binary
  %ok_b = call i32 @pbrt_bvh_build_config(ptr %bvh, ptr %meshes, i32 %n_meshes, ptr %shapes, i32 %n_shapes, ptr %curves, i32 %n_curves, ptr %insts, i32 %n_insts, ptr %tex_bvh, i32 %policy, ptr %opts)
  %ok_bb = icmp ne i32 %ok_b, 0
  br i1 %ok_bb, label %after_accel, label %ret_fail

after_accel:
  %wb_p = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 6
  %wb = load %struct.Bounds3f, ptr %wb_p, align 4

  ; Pre-bake all materials (constant albedo/conductor/hair spectra + TR alphas)
  %bm_tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %bm_ntp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %bm_mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %bm_nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %bm_texs = load ptr, ptr %bm_tp, align 8
  %bm_ntex = load i32, ptr %bm_ntp, align 4
  %bm_mats = load ptr, ptr %bm_mp, align 8
  %bm_nmat = load i32, ptr %bm_nmp, align 4
  %has_bm = icmp ne ptr %bm_mats, null
  br i1 %has_bm, label %bm_loop, label %bake_media
bm_loop:
  %bmi = phi i32 [ 0, %after_accel ], [ %bmi1, %bm_step ]
  %bmd = icmp sge i32 %bmi, %bm_nmat
  br i1 %bmd, label %bake_media, label %bm_step
bm_step:
  %bmi64 = sext i32 %bmi to i64
  %bmel = getelementptr %struct.PbrtMaterial, ptr %bm_mats, i64 %bmi64
  call void @pbrt_material_bake(ptr %bmel, ptr %bm_texs, i32 %bm_ntex)
  %bmi1 = add i32 %bmi, 1
  br label %bm_loop

bake_media:
  %bmd_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %bmd_np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %bmd_arr = load ptr, ptr %bmd_p, align 8
  %bmd_n = load i32, ptr %bmd_np, align 4
  %has_bmd = icmp ne ptr %bmd_arr, null
  br i1 %has_bmd, label %bmd_loop, label %prep_lights
bmd_loop:
  %bmdi = phi i32 [ 0, %bake_media ], [ %bmdi1, %bmd_step ]
  %bmdd = icmp sge i32 %bmdi, %bmd_n
  br i1 %bmdd, label %prep_lights, label %bmd_step
bmd_step:
  %bmdi64 = sext i32 %bmdi to i64
  %bmdel = getelementptr %struct.PbrtMedium, ptr %bmd_arr, i64 %bmdi64
  call void @pbrt_medium_bake(ptr %bmdel)
  %bmdi1 = add i32 %bmdi, 1
  br label %bmd_loop

prep_lights:
  ; Preprocess all lights & collect infinite lights list
  %lp_a = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lp_a, align 8
  %n_lights = load i32, ptr %nlp, align 4
  %has_l = icmp sgt i32 %n_lights, 0
  br i1 %has_l, label %prep_l_alloc, label %done

prep_l_alloc:
  %nl64 = sext i32 %n_lights to i64
  %ib = shl i64 %nl64, 2
  %inf_ids = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %ib)
  %inf_oom = icmp eq ptr %inf_ids, null
  br i1 %inf_oom, label %ret_fail, label %l_loop
l_loop:
  %li = phi i32 [ 0, %prep_l_alloc ], [ %li1, %l_next ]
  %ni = phi i32 [ 0, %prep_l_alloc ], [ %ni_n, %l_next ]
  %ldone = icmp sge i32 %li, %n_lights
  br i1 %ldone, label %l_done, label %l_step
l_step:
  %li64 = sext i32 %li to i64
  %lp = getelementptr %struct.PbrtLight, ptr %lights, i64 %li64
  %kp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  ; Rebuild the ImageInfinite distributions. Area lights own no auxiliary data.
  %is_area_r = icmp eq i32 %k, 3
  %is_im_r = icmp eq i32 %k, 5
  br i1 %is_im_r, label %l_free_pre, label %l_do_pre
l_free_pre:
  call void @pbrt_light_free(ptr %lp)
  br label %l_do_pre
l_do_pre:
  br i1 %is_area_r, label %l_bind_shape, label %l_preprocess
l_bind_shape:
  ; Resolve the borrowed pointer only after all reallocations; refresh on rebuild.
  %lp_f8 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 8
  %lp_f13 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 13
  %enc = load i32, ptr %lp_f8, align 4
  %sid = xor i32 %enc, -1
  %is_sid = icmp ult i32 %sid, %n_shapes
  %sid64 = zext i32 %sid to i64
  %lshape = getelementptr %struct.PbrtShape, ptr %shapes, i64 %sid64
  %borrow = select i1 %is_sid, ptr %lshape, ptr null
  store ptr %borrow, ptr %lp_f13, align 8
  br label %l_preprocess
l_preprocess:
  call void @pbrt_light_preprocess(ptr %lp, ptr %meshes, %struct.Bounds3f %wb)
  %portal = icmp eq i32 %k, 8
  br i1 %portal, label %check_portal, label %bind_light
check_portal:
  %map_p = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 12
  %map = load ptr, ptr %map_p, align 8
  %map_ok = icmp ne ptr %map, null
  br i1 %map_ok, label %bind_light, label %ret_fail
bind_light:
  ; Bind finalized textures array to DiffuseArea lights (field 12, unused by area lights) for AlphaMasked in SampleLi
  br i1 %is_area_r, label %l_bind_tex, label %l_chk_inf
l_bind_tex:
  %lp_f12 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 12
  store ptr %bm_texs, ptr %lp_f12, align 8
  br label %l_chk_inf
l_chk_inf:
  %is_u = icmp eq i32 %k, 4
  %is_im = icmp eq i32 %k, 5
  %is_p = icmp eq i32 %k, 8
  %iu0 = or i1 %is_u, %is_im
  %is_inf = or i1 %iu0, %is_p
  br i1 %is_inf, label %add_inf, label %l_next
add_inf:
  %ni64 = sext i32 %ni to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ni64
  store i32 %li, ptr %idp, align 4
  %ni1 = add i32 %ni, 1
  br label %l_next
l_next:
  %ni_n = phi i32 [ %ni, %l_chk_inf ], [ %ni1, %add_inf ]
  %li1 = add i32 %li, 1
  br label %l_loop
l_done:
  store ptr %inf_ids, ptr %f39_clr, align 8
  store i32 %ni, ptr %f40_clr, align 4

  %lsk_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 6
  %lsk = load i32, ptr %lsk_p, align 4
  call void @pbrt_light_sampler_init(ptr %ls_clr, i32 %lsk, ptr %lights, i32 %n_lights, ptr %meshes)
  br label %done

done:
  ret i32 1

ret_fail:
  ret i32 0
}

; Only finalized scene meshes own their point buffers. Do not compact a
; stand-alone BVH: its positions may be borrowed (or even stack-allocated).
define internal void @compact_owned_meshes(ptr captures(none) %bvh) nounwind {
entry:
  %nodes_p = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 0
  %nn_p = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %nodes = load ptr, ptr %nodes_p, align 8
  %nn = load i32, ptr %nn_p, align 4
  %mbvh = icmp slt i32 %nn, 0
  %valid = icmp ne ptr %nodes, null
  %packed = and i1 %mbvh, %valid
  br i1 %packed, label %check, label %done
check:
  %flags_p = getelementptr %struct.MBVH8Pack, ptr %nodes, i64 0, i32 22
  %flags = load i32, ptr %flags_p, align 4
  %mask = and i32 %flags, 8
  %complete = icmp ne i32 %mask, 0
  br i1 %complete, label %start, label %done
start:
  %meshes_p = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 4
  %nm_p = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 5
  %meshes = load ptr, ptr %meshes_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %start ], [ %next, %step ]
  %more = icmp slt i32 %i, %nm
  br i1 %more, label %mesh, label %done
mesh:
  %positions_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %i, i32 2
  %light_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 %i, i32 7
  %positions = load ptr, ptr %positions_p, align 8
  %light = load i32, ptr %light_p, align 4
  %present = icmp ne ptr %positions, null
  %nonemissive = icmp slt i32 %light, 0
  %drop = and i1 %present, %nonemissive
  br i1 %drop, label %release, label %step
release:
  store ptr null, ptr %positions_p, align 8
  call void @lml_free(ptr %positions)
  br label %step
step:
  %next = add i32 %i, 1
  br label %loop
done:
  ret void
}

; Render-only transition: after finalization, before launching workers. Visit
; prototype owners once, not each instance that borrows their BVH.
define dso_local void @pbrt_scene_compact_meshes(ptr captures(none) %sc) nounwind {
entry:
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  call void @compact_owned_meshes(ptr %bvh)
  %aux_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux = load ptr, ptr %aux_p, align 8
  %has_aux = icmp ne ptr %aux, null
  br i1 %has_aux, label %start, label %done
start:
  %protos_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 3
  %count_p = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 4
  %protos = load ptr, ptr %protos_p, align 8
  %count = load i32, ptr %count_p, align 4
  br label %loop
loop:
  %i = phi i32 [ 0, %start ], [ %next, %step ]
  %more = icmp slt i32 %i, %count
  br i1 %more, label %check, label %done
check:
  %slot = getelementptr ptr, ptr %protos, i32 %i
  %proto = load ptr, ptr %slot, align 8
  %valid = icmp ne ptr %proto, null
  br i1 %valid, label %compact, label %step
compact:
  %child = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 10
  call void @compact_owned_meshes(ptr %child)
  br label %step
step:
  %next = add i32 %i, 1
  br label %loop
done:
  ret void
}

declare void @pbrt_realistic_lens_release(i32)

define dso_local void @pbrt_material_free_spectra(ptr captures(none) %mp) nounwind {
entry:
  %head = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 26
  %first = load ptr, ptr %head, align 8
  store ptr null, ptr %head, align 8
  br label %loop
loop:
  %cur = phi ptr [ %first, %entry ], [ %next, %free ]
  %empty = icmp eq ptr %cur, null
  br i1 %empty, label %done, label %free
free:
  %next = load ptr, ptr %cur, align 8
  call void @lml_free(ptr %cur)
  br label %loop
done:
  ret void
}

define dso_local void @pbrt_scene_free(ptr %sc) nounwind {
entry:
  %motion_p = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 0, i32 2
  %motion = load ptr, ptr %motion_p, align 8
  call void @lml_free(ptr %motion)
  store ptr null, ptr %motion_p, align 8
  %camera_kind = load i32, ptr %sc, align 4
  %lens_id = sub i32 %camera_kind, 3
  call void @pbrt_realistic_lens_release(i32 %lens_id)
  store i32 0, ptr %sc, align 4
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %ls = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_bvh_free(ptr %bvh)
  call void @pbrt_light_sampler_free(ptr %ls)
  call void @pbrt_film_free(ptr %film)

  ; Free lights
  %lp_a = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lp_a, align 8
  %n_lights = load i32, ptr %nlp, align 4
  br label %fl_loop
fl_loop:
  %li = phi i32 [ 0, %entry ], [ %li1, %fl_step ]
  %fld = icmp sge i32 %li, %n_lights
  br i1 %fld, label %fl_done, label %fl_step
fl_step:
  %li64 = sext i32 %li to i64
  %lp = getelementptr %struct.PbrtLight, ptr %lights, i64 %li64
  call void @pbrt_light_free(ptr %lp)
  %li1 = add i32 %li, 1
  br label %fl_loop
fl_done:
  call void @lml_free(ptr %lights)

  ; Free owned images
  %ip_a = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 36
  %nip = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 37
  %imgs = load ptr, ptr %ip_a, align 8
  %n_imgs = load i32, ptr %nip, align 4
  br label %fi_loop
fi_loop:
  %ii = phi i32 [ 0, %fl_done ], [ %ii1, %fi_next ]
  %fid = icmp sge i32 %ii, %n_imgs
  br i1 %fid, label %fi_done, label %fi_step
fi_step:
  %ii64 = sext i32 %ii to i64
  %ip = getelementptr ptr, ptr %imgs, i64 %ii64
  %img = load ptr, ptr %ip, align 8
  %nonn = icmp ne ptr %img, null
  br i1 %nonn, label %fi_free, label %fi_next
fi_free:
  call void @lml_img_free(ptr %img)
  call void @lml_free(ptr %img)
  br label %fi_next
fi_next:
  %ii1 = add i32 %ii, 1
  br label %fi_loop
fi_done:
  call void @lml_free(ptr %imgs)

  ; Free textures (MIPMaps)
  %tp_a = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %ntp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %texs = load ptr, ptr %tp_a, align 8
  %n_texs = load i32, ptr %ntp, align 4
  br label %ft_loop
ft_loop:
  %ti = phi i32 [ 0, %fi_done ], [ %ti1, %ft_next ]
  %ftd = icmp sge i32 %ti, %n_texs
  br i1 %ftd, label %ft_done, label %ft_step
ft_step:
  %ti64 = sext i32 %ti to i64
  %tp = getelementptr %struct.PbrtTexture, ptr %texs, i64 %ti64
  %tkp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %tsp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 1
  %mmp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 7
  %exp_t = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 8
  %tkind = load i32, ptr %tkp, align 4
  %is_sh = load i32, ptr %tsp, align 4
  %mm = load ptr, ptr %mmp, align 8
  %ex_t = load ptr, ptr %exp_t, align 8
  %is_ptex_f = icmp eq i32 %tkind, 12
  %has_ex_t = icmp ne ptr %ex_t, null
  %free_ptex = and i1 %is_ptex_f, %has_ex_t
  br i1 %free_ptex, label %ft_ptex, label %ft_free_ex
ft_ptex:
  call void @pbrt_ptex_free(ptr %ex_t)
  br label %ft_free_ex
ft_free_ex:
  call void @lml_free(ptr %ex_t)
  %hm = icmp ne ptr %mm, null
  %own_mm = icmp eq i32 %is_sh, 0
  %free_mm = and i1 %hm, %own_mm
  br i1 %free_mm, label %ft_free, label %ft_next
ft_free:
  call void @pbrt_mipmap_free(ptr %mm)
  call void @lml_free(ptr %mm)
  br label %ft_next
ft_next:
  %ti1 = add i32 %ti, 1
  br label %ft_loop
ft_done:
  call void @lml_free(ptr %texs)

  ; Free meshes
  %mp_a = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %meshes = load ptr, ptr %mp_a, align 8
  %n_meshes = load i32, ptr %nmp, align 4
  br label %fm_loop
fm_loop:
  %mi = phi i32 [ 0, %ft_done ], [ %mi1, %fm_step ]
  %fmd = icmp sge i32 %mi, %n_meshes
  br i1 %fmd, label %fm_done, label %fm_step
fm_step:
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 %mi64
  %pP = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 2
  %pN = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 3
  %pU = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 4
  %pI = getelementptr %struct.PbrtTriMesh, ptr %mp, i64 0, i32 5
  %vP = load ptr, ptr %pP, align 8
  %vN = load ptr, ptr %pN, align 8
  %vU = load ptr, ptr %pU, align 8
  %vI = load ptr, ptr %pI, align 8
  call void @lml_free(ptr %vP)
  call void @lml_free(ptr %vN)
  call void @lml_free(ptr %vU)
  call void @lml_free(ptr %vI)
  %mi1 = add i32 %mi, 1
  br label %fm_loop
fm_done:
  call void @lml_free(ptr %meshes)

  ; Free media
  %mdp_a = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nmdp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %media = load ptr, ptr %mdp_a, align 8
  %n_media = load i32, ptr %nmdp, align 4
  br label %fmd_loop
fmd_loop:
  %mdi = phi i32 [ 0, %fm_done ], [ %mdi1, %fmd_step ]
  %fmdd = icmp sge i32 %mdi, %n_media
  br i1 %fmdd, label %fmd_done, label %fmd_step
fmd_step:
  %mdi64 = sext i32 %mdi to i64
  %mdp = getelementptr %struct.PbrtMedium, ptr %media, i64 %mdi64
  call void @pbrt_medium_free(ptr %mdp)
  %mdi1 = add i32 %mdi, 1
  br label %fmd_loop
fmd_done:
  call void @lml_free(ptr %media)

  ; Free shapes (and extra_ptr for BilinearPatch) & curves
  %cvp_f = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 26
  %shp_f = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %nshp_f = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %cv_ptr = load ptr, ptr %cvp_f, align 8
  %sh_ptr = load ptr, ptr %shp_f, align 8
  %n_sh_f = load i32, ptr %nshp_f, align 4
  br label %fsh_loop
fsh_loop:
  %shi = phi i32 [ 0, %fmd_done ], [ %shi1, %fsh_step ]
  %fshd = icmp sge i32 %shi, %n_sh_f
  br i1 %fshd, label %fsh_done, label %fsh_step
fsh_step:
  %shi64 = sext i32 %shi to i64
  %sh_el = getelementptr %struct.PbrtShape, ptr %sh_ptr, i64 %shi64
  %shep = getelementptr %struct.PbrtShape, ptr %sh_el, i64 0, i32 8
  %shex = load ptr, ptr %shep, align 8
  call void @lml_free(ptr %shex)
  %shi1 = add i32 %shi, 1
  br label %fsh_loop
fsh_done:
  call void @pbrt_curve_store_free(ptr %cv_ptr)
  call void @lml_free(ptr %sh_ptr)

  ; Free accel_aux (object prototypes & instances)
  %aux_fp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux_f = load ptr, ptr %aux_fp, align 8
  %has_aux_f = icmp ne ptr %aux_f, null
  br i1 %has_aux_f, label %faux_begin, label %free_misc
faux_begin:
  %faux_pr_p = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 3
  %faux_npr_p = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 4
  %faux_pr = load ptr, ptr %faux_pr_p, align 8
  %faux_npr = load i32, ptr %faux_npr_p, align 4
  br label %fpr_loop
fpr_loop:
  %pri = phi i32 [ 0, %faux_begin ], [ %pri1, %fpr_next ]
  %fprd = icmp sge i32 %pri, %faux_npr
  br i1 %fprd, label %fpr_done, label %fpr_step
fpr_step:
  %pri64 = sext i32 %pri to i64
  %pr_slot = getelementptr ptr, ptr %faux_pr, i64 %pri64
  %pr = load ptr, ptr %pr_slot, align 8
  %pr_ok = icmp ne ptr %pr, null
  br i1 %pr_ok, label %fpr_free_one, label %fpr_next
fpr_free_one:
  %pr_nm_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 0
  %pr_nm = load ptr, ptr %pr_nm_p, align 8
  call void @lml_free(ptr %pr_nm)
  %pr_bvh = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 10
  %kids_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 13
  %n_kids_p = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 14
  %kids = load ptr, ptr %kids_p, align 8
  %n_kids = load i32, ptr %n_kids_p, align 4
  call void @free_instances(ptr %kids, i32 %n_kids)
  call void @pbrt_bvh_free(ptr %pr_bvh)
  %pr_mp = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 1
  %pr_nmp = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 2
  %pr_ms = load ptr, ptr %pr_mp, align 8
  %pr_nm_cnt = load i32, ptr %pr_nmp, align 4
  br label %fpr_m_loop
fpr_m_loop:
  %pmi = phi i32 [ 0, %fpr_free_one ], [ %pmi1, %fpr_m_step ]
  %fpmd = icmp sge i32 %pmi, %pr_nm_cnt
  br i1 %fpmd, label %fpr_m_done, label %fpr_m_step
fpr_m_step:
  %pmi64 = sext i32 %pmi to i64
  %pmp = getelementptr %struct.PbrtTriMesh, ptr %pr_ms, i64 %pmi64
  %pmP = getelementptr %struct.PbrtTriMesh, ptr %pmp, i64 0, i32 2
  %pmN = getelementptr %struct.PbrtTriMesh, ptr %pmp, i64 0, i32 3
  %pmU = getelementptr %struct.PbrtTriMesh, ptr %pmp, i64 0, i32 4
  %pmI = getelementptr %struct.PbrtTriMesh, ptr %pmp, i64 0, i32 5
  %pvP = load ptr, ptr %pmP, align 8
  %pvN = load ptr, ptr %pmN, align 8
  %pvU = load ptr, ptr %pmU, align 8
  %pvI = load ptr, ptr %pmI, align 8
  call void @lml_free(ptr %pvP)
  call void @lml_free(ptr %pvN)
  call void @lml_free(ptr %pvU)
  call void @lml_free(ptr %pvI)
  %pmi1 = add i32 %pmi, 1
  br label %fpr_m_loop
fpr_m_done:
  call void @lml_free(ptr %pr_ms)
  %pr_shp = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 4
  %pr_nshp = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 5
  %pr_shs = load ptr, ptr %pr_shp, align 8
  %pr_nsh_cnt = load i32, ptr %pr_nshp, align 4
  br label %fpr_sh_loop
fpr_sh_loop:
  %pshi = phi i32 [ 0, %fpr_m_done ], [ %pshi1, %fpr_sh_step ]
  %fpshd = icmp sge i32 %pshi, %pr_nsh_cnt
  br i1 %fpshd, label %fpr_sh_done, label %fpr_sh_step
fpr_sh_step:
  %pshi64 = sext i32 %pshi to i64
  %psh_el = getelementptr %struct.PbrtShape, ptr %pr_shs, i64 %pshi64
  %pshep = getelementptr %struct.PbrtShape, ptr %psh_el, i64 0, i32 8
  %pshex = load ptr, ptr %pshep, align 8
  call void @lml_free(ptr %pshex)
  %pshi1 = add i32 %pshi, 1
  br label %fpr_sh_loop
fpr_sh_done:
  call void @lml_free(ptr %pr_shs)
  %pr_cvp = getelementptr %struct.PbrtProto, ptr %pr, i64 0, i32 7
  %pr_cvs = load ptr, ptr %pr_cvp, align 8
  call void @pbrt_curve_store_free(ptr %pr_cvs)
  call void @lml_free(ptr %pr)
  br label %fpr_next
fpr_next:
  %pri1 = add i32 %pri, 1
  br label %fpr_loop
fpr_done:
  call void @lml_free(ptr %faux_pr)
  %faux_in_p = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 0
  %faux_in = load ptr, ptr %faux_in_p, align 8
  %faux_nin_p = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 1
  %faux_nin = load i32, ptr %faux_nin_p, align 4
  call void @free_instances(ptr %faux_in, i32 %faux_nin)
  %faux_ht_p = getelementptr inbounds %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 6
  %faux_ht = load ptr, ptr %faux_ht_p, align 8
  call void @lml_free(ptr %faux_ht)
  %emit_headp = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 8
  %emit_head = load ptr, ptr %emit_headp, align 8
  br label %emit_loop
emit_loop:
  %table = phi ptr [ %emit_head, %fpr_done ], [ %emit_next, %emit_free ]
  %emit_end = icmp eq ptr %table, null
  br i1 %emit_end, label %patch_begin, label %emit_free
emit_free:
  %emit_next = load ptr, ptr %table, align 8
  call void @lml_free(ptr %table)
  br label %emit_loop
patch_begin:
  %patch_headp = getelementptr %struct.SceneOwnedAux, ptr %aux_f, i64 0, i32 2
  %patch_head = load ptr, ptr %patch_headp, align 8
  br label %patch_loop
patch_loop:
  %patch_node = phi ptr [ %patch_head, %patch_begin ], [ %patch_next, %patch_free ]
  %patch_end = icmp eq ptr %patch_node, null
  br i1 %patch_end, label %free_aux, label %patch_free
patch_free:
  %patch_next = load ptr, ptr %patch_node, align 8
  %patch_dist = getelementptr %struct.PatchDistribution, ptr %patch_node, i64 0, i32 1
  call void @pbrt_pc2d_free(ptr %patch_dist)
  call void @lml_free(ptr %patch_node)
  br label %patch_loop
free_aux:
  %fn_name_p = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 9, i64 0
  %fn_out_p = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 9, i64 1
  %fn_image_p = getelementptr %struct.PbrtSceneAux, ptr %aux_f, i64 0, i32 9, i64 2
  %fn_name = load ptr, ptr %fn_name_p, align 8
  %fn_out = load ptr, ptr %fn_out_p, align 8
  %fn_image = load ptr, ptr %fn_image_p, align 8
  call void @lml_free(ptr %fn_name)
  call void @lml_free(ptr %fn_out)
  call void @lml_free(ptr %fn_image)
  call void @lml_free(ptr %aux_f)
  store ptr null, ptr %aux_fp, align 8
  br label %free_misc

free_misc:
  %mat_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %out_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %dir_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 8
  %inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %mats = load ptr, ptr %mat_p, align 8
  %outs = load ptr, ptr %out_p, align 8
  %dirs = load ptr, ptr %dir_p, align 8
  %infs = load ptr, ptr %inf_p, align 8
  %nm_ptr = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nmaterial = load i32, ptr %nm_ptr, align 4
  %have_materials = icmp ne ptr %mats, null
  br i1 %have_materials, label %curve_loop, label %free_arrays
curve_loop:
  %mi_free = phi i32 [ 0, %free_misc ], [ %mi_next, %curve_free ]
  %all_free = icmp sge i32 %mi_free, %nmaterial
  br i1 %all_free, label %free_arrays, label %curve_free
curve_free:
  %midx = zext i32 %mi_free to i64
  %mp_free = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %midx
  call void @pbrt_material_free_spectra(ptr %mp_free)
  %mi_next = add i32 %mi_free, 1
  br label %curve_loop
free_arrays:
  call void @lml_free(ptr %mats)
  call void @lml_free(ptr %outs)
  call void @lml_free(ptr %dirs)
  call void @lml_free(ptr %infs)
  ret void
}

; A forced diffuse surface is a sampled, hit-local BSDF, never a scene edit.
define dso_local i1 @pbrt_force_diffuse_enabled(ptr captures(none) %sc) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  %mask = load i32, ptr %p, align 4
  %bit = and i32 %mask, 8
  %enabled = icmp ne i32 %bit, 0
  ret i1 %enabled
}
