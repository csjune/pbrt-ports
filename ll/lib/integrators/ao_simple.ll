; lib/integrators/ao_simple.ll -- AmbientOcclusion, SimplePath, RandomWalk,
; and LightPath Integrators (exact port of pbrt-v4 CPU integrators).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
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
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float }
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SimpleRenderCtx = type { ptr, float, %struct.PbrtCamMinDiff }
%struct.LightPathCtx = type { ptr, ptr, float, float, %struct.PbrtCamMinDiff }

declare i1 @pbrt_force_diffuse_enabled(ptr) nounwind memory(argmem: read)
declare void @pbrt_prepare_diffuse(ptr, ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, ptr) nounwind

declare float @llvm.fabs.f32(float)
declare float @llvm.floor.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare i64 @lml_time_monotonic_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_default_render_time_sec(float)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f) memory(none)

declare %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f) memory(none)
declare float @pbrt_cosine_hemisphere_pdf(float) memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f) memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f) memory(none)

declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare i32 @pbrt_spec_is_black(<4 x float>) memory(none)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr readonly captures(none), <4 x float>) memory(read)
declare ptr @pbrt_colorspace_srgb() memory(read)
declare float @pbrt_colorspace_illuminant_photometric(ptr) nounwind memory(read)

declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)

declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare void @pbrt_apply_bump_map(ptr, i32, ptr, ptr)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare %struct.BSDFSample @pbrt_bsdf_sample_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_bdpt_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr, ptr)
declare i32 @pbrt_bsdf_refl_trans(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_bsdf_f_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)
declare i32 @pbrt_resolve_mix_material_diff(ptr, i32, i32, ptr, ptr, %struct.TextureDiffs)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare void @pbrt_swl_terminate_secondary_ptr(ptr captures(none))
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float) memory(read)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
declare float @pbrt_uniform_light_pmf(i32) nounwind memory(none)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare { i32, float } @pbrt_light_sampler_sample_remapped(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)

%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare %struct.CameraSample @pbrt_scene_camera_sample(ptr, ptr, ptr)
declare i1 @pbrt_scene_jitter_disabled(ptr captures(none), i32) memory(argmem: read)
declare void @pbrt_film_alloc_splats(ptr)
declare ptr @pbrt_film_sensor_lut(ptr)
declare <4 x double> @pbrt_film_accum_sample(<4 x double>, ptr captures(none), <4 x float>, %struct.SampledWavelengths, float, float, float) nounwind memory(read)
declare void @pbrt_film_add_splat_f(ptr, %struct.Vec2f, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare %struct.Ray @pbrt_camera_generate_ray_weighted(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_scene_init_sampler(ptr, ptr, i32, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)

; Shared helpers from lib/integrators/bdpt.ll
declare i32 @pbrt_bdpt_camera_sample_wi(ptr, ptr, %struct.Vec3f, %struct.Vec2f, ptr)
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_film_scale_splats(ptr, float)

define internal i32 @ao_safe_fptosi_clamped(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
entry:
  %ge = fcmp oge float %v, %lo
  %v1 = select i1 %ge, float %v, float %lo
  %le = fcmp ole float %v1, %hi
  %v2 = select i1 %le, float %v1, float %hi
  %iv = fptosi float %v2 to i32
  ret i32 %iv
}

define internal float @ao_correct_shading_normal(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.Vec3f %ng, %struct.Vec3f %ns) nounwind memory(none) alwaysinline {
entry:
  %won = call float @pbrt_abs_dot_normal(%struct.Vec3f %wo, %struct.Vec3f %ns)
  %wig = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %ng)
  %wog = call float @pbrt_abs_dot_normal(%struct.Vec3f %wo, %struct.Vec3f %ng)
  %win = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %ns)
  %num = fmul float %won, %wig
  %den = fmul float %wog, %win
  %ok = fcmp ogt float %den, 0.0
  %q = fdiv float %num, %den
  %r = select i1 %ok, float %q, float 0.0
  ret float %r
}

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

; ============================================================================
; 1. Ambient Occlusion Integrator (AOIntegrator)
;    extra_int == 0 -> cosine hemisphere sampling (default), 1 -> uniform
;    extra_float > 0 -> maxDist, else +Inf (default)
; ============================================================================

%struct.AOContext = type { ptr, ptr, float }

; Only a mix with a texture needs a footprint. Reconstruct the neighboring
; rays from the original camera sample without consuming the AO sample.
define internal %struct.TextureDiffs @ao_mix_diffs(ptr %sc, ptr %si, %struct.Ray %ray, %struct.Vec2f %pf, %struct.CameraSample %cs) nounwind {
entry:
  %diff = alloca %struct.PbrtRayDiff, align 8
  %md = alloca %struct.PbrtCamMinDiff, align 8
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %ds = call float @pbrt_camera_diff_scale(i32 %spp)
  %fixed = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %scale = select i1 %fixed, float 1.0, float %ds
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %u_time = extractvalue %struct.CameraSample %cs, 2
  %u_lens = extractvalue %struct.CameraSample %cs, 3
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, float %scale, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %diff)
  %proj = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %ok = extractvalue { %struct.TextureDiffs, i1 } %proj, 1
  br i1 %ok, label %projected, label %approximate
projected:
  %uv = extractvalue { %struct.TextureDiffs, i1 } %proj, 0
  ret %struct.TextureDiffs %uv
approximate:
  %time = extractvalue %struct.Ray %ray, 2
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %md)
  %approx = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float %scale, ptr %si, float %time)
  ret %struct.TextureDiffs %approx
}

define internal <4 x float> @ao_li(ptr %sc, %struct.Ray %ray0, ptr %swl_p, ptr %samp, ptr %il, float %scale, %struct.Vec2f %pf, %struct.CameraSample %cs) nounwind {
entry:
  %ray_time = extractvalue %struct.Ray %ray0, 2
  %si = alloca %struct.SurfaceInteraction, align 16
  %lams = load <4 x float>, ptr %swl_p, align 16
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret0, label %ao_init
ao_init:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %extra_i = load i32, ptr %ei_p, align 4
  %extra_f = load float, ptr %ef_p, align 4
  %has_md = fcmp ogt float %extra_f, 0.0
  %max_dist = select i1 %has_md, float %extra_f, float f0x7F800000
  %use_cos = icmp eq i32 %extra_i, 0
  br label %retry

retry:
  %ro = phi %struct.Vec3f [ %ro0, %ao_init ], [ %iro, %iface_pass ]
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd0, float f0x7F800000, ptr %si, float %ray_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %chk_mat, label %ret0

chk_mat:
  %mp_id = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %mat_id = load i32, ptr %mp_id, align 4
  %mok0 = icmp ne ptr %mats, null
  %mok1 = icmp sge i32 %mat_id, 0
  %mok2 = icmp slt i32 %mat_id, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %iface_pass
chk_mk:
  %m64 = sext i32 %mat_id to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64
  %mk = load i32, ptr %mp, align 4
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %iface_pass, label %check_mix
check_mix:
  ; AO skips GetBSDF for ordinary materials, even with --force-diffuse.
  %mix = icmp eq i32 %mk, 9
  br i1 %mix, label %mix_setup, label %sample_direction
mix_setup:
  %tex_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %tex_p, align 8
  %textured = icmp ne ptr %textures, null
  br i1 %textured, label %mix_footprint, label %resolve
mix_footprint:
  %uv = call %struct.TextureDiffs @ao_mix_diffs(ptr %sc, ptr %si, %struct.Ray %ray0, %struct.Vec2f %pf, %struct.CameraSample %cs)
  br label %resolve
resolve:
  %uvd = phi %struct.TextureDiffs [ zeroinitializer, %mix_setup ], [ %uv, %mix_footprint ]
  %resolved = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  %valid = icmp ult i32 %resolved, %n_mats
  br i1 %valid, label %resolved_mix, label %iface_pass
resolved_mix:
  %idx = zext i32 %resolved to i64
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %idx
  %kind = load i32, ptr %mat, align 4
  %empty = icmp eq i32 %kind, 6
  br i1 %empty, label %iface_pass, label %mix_bsdf
mix_bsdf:
  ; Only the wavelength and sampler changes from GetBSDF affect AO.
  %flags_p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %flags = load i32, ptr %flags_p, align 4
  %eta = and i32 %flags, 65280
  %dispersive = icmp ne i32 %eta, 0
  br i1 %dispersive, label %terminate, label %eval_ao
terminate:
  call void @pbrt_swl_terminate_secondary_ptr(ptr %swl_p)
  br label %eval_ao
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd0)
  %iro = extractvalue %struct.Ray %iray, 0
  br label %retry

eval_ao:
  %force_diffuse = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  br i1 %force_diffuse, label %consume_rho, label %sample_direction
consume_rho:
  call float @pbrt_sampler_get_1d(ptr %samp)
  call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br label %sample_direction
sample_direction:
  %n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %ng = load %struct.Vec3f, ptr %n_p, align 4
  %d_ng = call float @pbrt_dot_normal(%struct.Vec3f %rd0, %struct.Vec3f %ng)
  %flip_ng = fcmp ogt float %d_ng, 0.0
  %ng_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %ng)
  %n = select i1 %flip_ng, %struct.Vec3f %ng_neg, %struct.Vec3f %ng
  %u = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br i1 %use_cos, label %samp_cos, label %samp_unif

samp_cos:
  %wi_c = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %wzc = extractvalue %struct.Vec3f %wi_c, 2
  %awzc = call float @llvm.fabs.f32(float %wzc)
  %pdf_c = call float @pbrt_cosine_hemisphere_pdf(float %awzc)
  br label %test_occ

samp_unif:
  %wi_u = call %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %u)
  br label %test_occ

test_occ:
  %wi_loc = phi %struct.Vec3f [ %wi_c, %samp_cos ], [ %wi_u, %samp_unif ]
  %pdf = phi float [ %pdf_c, %samp_cos ], [ f0x3E22F983, %samp_unif ] ; 1/(2*pi)
  %pdf_ok = fcmp ogt float %pdf, 0.0
  br i1 %pdf_ok, label %trace_ao, label %ret0

trace_ao:
  %fr = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %n)
  %wi = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %wi_loc)
  %ao_ray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %wi)
  %ao_o = extractvalue %struct.Ray %ao_ray, 0
  %ao_d = extractvalue %struct.Ray %ao_ray, 1
  %occ = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %ao_o, %struct.Vec3f %ao_d, float %max_dist, float %ray_time)
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %unocc, label %ret0

unocc:
  %cos_t = call float @pbrt_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %n)
  %vil = call <4 x float> @pbrt_densely_sampled_eval4(ptr %il, <4 x float> %lams)

  ; illumScale * illuminant(lambda) * dot(wi, n) / (pi * pdf)
  %pi_pdf = fmul float f0x40490FDB, %pdf
  %gain = call <4 x float> @splat4(float %scale)
  %cosine = call <4 x float> @splat4(float %cos_t)
  %divisor = call <4 x float> @splat4(float %pi_pdf)
  %scaled = fmul <4 x float> %gain, %vil
  %weighted = fmul <4 x float> %scaled, %cosine
  %res = fdiv <4 x float> %weighted, %divisor
  ret <4 x float> %res

ret0:
  ret <4 x float> zeroinitializer
}

define internal void @ao_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %ctx) nounwind {
entry:
  %ilp = getelementptr %struct.AOContext, ptr %ctx, i64 0, i32 1
  %scalep = getelementptr %struct.AOContext, ptr %ctx, i64 0, i32 2
  %sc = load ptr, ptr %ctx, align 8
  %il = load ptr, ptr %ilp, align 8
  %scale = load float, ptr %scalep, align 4
  %swl_p = alloca %struct.SampledWavelengths, align 32
  %samp = alloca %struct.PbrtSampler, align 8
  %w_cam_a = alloca float, align 4
  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %ir_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %mc_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fpix_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %fw_sr = load i32, ptr %fw_p, align 4
  %fh_sr = load i32, ptr %fh_p, align 4
  %ir_raw = load float, ptr %ir_p, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %mc = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8
  %sensor_lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %has_pix = icmp ne ptr %film_pix, null
  %fw64 = zext i32 %fw_sr to i64
  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %fw_sr, i32 %fh_sr)
  br label %y_loop
y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep
y_prep:
  %pyf = sitofp i32 %py to float
  %y_ge0 = icmp sge i32 %py, 0
  %y_lt = icmp slt i32 %py, %fh_sr
  %y_in = and i1 %y_ge0, %y_lt
  %y_ok = and i1 %y_in, %has_pix
  %py64 = zext i32 %py to i64
  %row_off = mul i64 %py64, %fw64
  br label %x_loop
x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_prep
x_prep:
  %pxf = sitofp i32 %px to float
  %x_ge0 = icmp sge i32 %px, 0
  %x_lt = icmp slt i32 %px, %fw_sr
  %x_in = and i1 %x_ge0, %x_lt
  %pix_ok = and i1 %y_ok, %x_in
  %pix_ok_e = call i1 @llvm.expect.i1(i1 %pix_ok, i1 true)
  br i1 %pix_ok_e, label %x_load_pix, label %s_loop
x_load_pix:
  %px64 = zext nneg i32 %px to i64
  %pidx = add nuw nsw i64 %row_off, %px64
  %pix_cell = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %pidx
  %acc_init = load <4 x double>, ptr %pix_cell, align 8
  br label %s_loop
s_loop:
  %s = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %s1, %s_join ]
  %acc = phi <4 x double> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_flush, label %s_step
s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  store %struct.SampledWavelengths %swl, ptr %swl_p, align 32
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  br i1 %w_cam_ok, label %s_trace, label %s_eval_done
s_trace:
  %L0 = call <4 x float> @ao_li(ptr %sc, %struct.Ray %ray, ptr %swl_p, ptr %samp, ptr %il, float %scale, %struct.Vec2f %pf, %struct.CameraSample %cs_sample)
  %vw_cam = call <4 x float> @splat4(float %w_cam)
  %L_scaled = fmul <4 x float> %L0, %vw_cam
  br label %s_eval_done
s_eval_done:
  %L = phi <4 x float> [ zeroinitializer, %s_step ], [ %L_scaled, %s_trace ]
  br i1 %pix_ok_e, label %s_acc, label %s_join
s_acc:
  %swl_out = load %struct.SampledWavelengths, ptr %swl_p, align 32
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw)
  %acc_new = call <4 x double> @pbrt_film_accum_sample(<4 x double> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw, float %ir, float %mc)
  br label %s_join
s_join:
  %acc_next = phi <4 x double> [ %acc, %s_eval_done ], [ %acc_new, %s_acc ]
  %s1 = add nuw nsw i32 %s, 1
  br label %s_loop
x_flush:
  br i1 %pix_ok_e, label %x_store, label %x_next
x_store:
  store <4 x double> %acc, ptr %cell_p, align 8
  br label %x_next
x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop
done:
  ret void
}

define dso_local float @pbrt_render_ao_film(ptr %sc) nounwind {
entry:
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  ; Compute the normalization of the output color space once per render.
  %ctx = alloca %struct.AOContext, align 8
  %csp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 1
  %output_cs = load ptr, ptr %csp, align 8
  %default_cs = call ptr @pbrt_colorspace_srgb()
  %unset = icmp eq ptr %output_cs, null
  %cs = select i1 %unset, ptr %default_cs, ptr %output_cs
  %il_p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %il = load ptr, ptr %il_p, align 8
  %phot = call float @pbrt_colorspace_illuminant_photometric(ptr %cs)
  %scale = fdiv float 1.0, %phot
  %ilp = getelementptr %struct.AOContext, ptr %ctx, i64 0, i32 1
  %scalep = getelementptr %struct.AOContext, ptr %ctx, i64 0, i32 2
  store ptr %sc, ptr %ctx, align 8
  store ptr %il, ptr %ilp, align 8
  store float %scale, ptr %scalep, align 4
  %t0 = call i64 @lml_time_monotonic_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @ao_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_ao(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_ao_film(ptr %sc)
  %ok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %ok
}

; ============================================================================
; 2. SimplePath Integrator (SimplePathIntegrator)
;    extra_int bit 0: 0 -> sampleLights=true (default), 1 -> false
;    extra_int bit 1: 0 -> sampleBSDF=true (default), 1 -> uniform sphere
; ============================================================================

define internal <4 x float> @simplepath_li_ex(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp, ptr %ray_diff, ptr %cam_md, float %scale) nounwind {
entry:
  %diff_time = extractvalue %struct.Ray %ray0, 2
  %replacement = alloca %struct.PbrtMaterial, align 32
  %force_diffuse = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %si = alloca %struct.SurfaceInteraction, align 16
  %stmax_a = alloca float, align 4
  %light_n = alloca %struct.Vec3f, align 4
  %light_err = alloca %struct.Vec3f, align 4
  %projected = alloca %struct.PbrtRayDiff, align 4
  %cam_li = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %has_rd = icmp ne ptr %ray_diff, null
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret_zero, label %sp_init
ret_zero:
  ret <4 x float> zeroinitializer
sp_init:
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %ei = load i32, ptr %ei_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4

  %b0_i = and i32 %ei, 1
  %b1_i = and i32 %ei, 2
  %sample_lights = icmp eq i32 %b0_i, 0
  %sample_bsdf = icmp eq i32 %b1_i, 0
  %not_sl = xor i1 %sample_lights, true
  %one4 = call <4 x float> @splat4(float 1.0)
  br label %bounce_loop

bounce_loop:
  %depth = phi i32 [ 0, %sp_init ], [ %depth_next, %next_bounce ], [ %depth_next, %iface_pass ]
  %live = phi i1 [ %has_rd, %sp_init ], [ false, %next_bounce ], [ %live, %iface_pass ]
  %L = phi <4 x float> [ zeroinitializer, %sp_init ], [ %L_after_nee, %next_bounce ], [ %L_after_emit, %iface_pass ]
  %beta = phi <4 x float> [ %one4, %sp_init ], [ %beta_next, %next_bounce ], [ %beta, %iface_pass ]
  %spec_b = phi i32 [ 1, %sp_init ], [ %spec_b_next, %next_bounce ], [ 1, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %sp_init ], [ %nro, %next_bounce ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %sp_init ], [ %nrd, %next_bounce ], [ %rd, %iface_pass ]

  %b_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %is_bblk = icmp ne i32 %b_blk, 0
  br i1 %is_bblk, label %ret_cur, label %trace

ret_cur:
  ret <4 x float> %L

trace:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %diff_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %is_sp_m = icmp ne i32 %spec_b, 0
  %add_inf = or i1 %not_sl, %is_sp_m
  %has_inf0 = icmp sgt i32 %n_inf, 0
  %has_inf1 = icmp ne ptr %inf_ids, null
  %has_inf2 = icmp ne ptr %lights, null
  %has_inf01 = and i1 %has_inf0, %has_inf1
  %has_inf = and i1 %has_inf01, %has_inf2
  %do_inf = and i1 %add_inf, %has_inf
  br i1 %do_inf, label %inf_loop, label %ret_cur

inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ %L, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %ret_inf, label %inf_step
inf_step:
  %ii64 = sext i32 %ii to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ge0 = icmp sge i32 %ilid, 0
  %il_lt = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ge0, %il_lt
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %il64 = sext i32 %ilid to i64
  %ilt = getelementptr %struct.PbrtLight, ptr %lights, i64 %il64
  %Le_i = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %ci = fmul <4 x float> %beta, %Le_i
  %L_inf_a = fadd <4 x float> %L_inf, %ci
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf_a, %inf_eval ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop
ret_inf:
  ret <4 x float> %L_inf

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  ; v4 SimplePath uses -ray.d for emission and both BSDF strategies.
  ; Transforming the hit can round the direction a second time.
  %si_wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %al_id = load i32, ptr %si_al_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %has_al0 = icmp sge i32 %al_id, 0
  %has_al1 = icmp slt i32 %al_id, %n_lights
  %has_al2 = icmp ne ptr %lights, null
  %has_al01 = and i1 %has_al0, %has_al1
  %has_al = and i1 %has_al01, %has_al2
  %is_sp_h = icmp ne i32 %spec_b, 0
  %want_e = or i1 %not_sl, %is_sp_h
  %do_e = and i1 %has_al, %want_e
  br i1 %do_e, label %eval_al, label %after_emit
eval_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_a = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ca = fmul <4 x float> %beta, %Le_a
  %L_al = fadd <4 x float> %L, %ca
  br label %after_emit
after_emit:
  %L_after_emit = phi <4 x float> [ %L, %on_hit ], [ %L_al, %eval_al ]

  ; This integrator counts every hit, including null boundaries, before GetBSDF.
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %ret_emit, label %footprint
ret_emit:
  ret <4 x float> %L_after_emit
footprint:
  %depth_next = add nuw nsw i32 %depth, 1
  br i1 %live, label %project, label %fallback
project:
  ; Preserve the unprojected origins in case mix resolution selects an interface.
  %input_diff = load %struct.PbrtRayDiff, ptr %ray_diff, align 4
  store %struct.PbrtRayDiff %input_diff, ptr %projected, align 4
  %proj = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %projected)
  %uv_proj = extractvalue { %struct.TextureDiffs, i1 } %proj, 0
  %proj_ok = extractvalue { %struct.TextureDiffs, i1 } %proj, 1
  br i1 %proj_ok, label %surface, label %fallback
fallback:
  %has_approx = icmp ne ptr %cam_md, null
  %no_filter = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f %si_n, 3
  br i1 %has_approx, label %approximate, label %surface
approximate:
  %uv_approx = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam_li, ptr %cam_md, float %scale, ptr %si, float %diff_time)
  br label %surface
surface:
  %uvd = phi %struct.TextureDiffs [ %uv_proj, %project ], [ %uv_approx, %approximate ], [ %no_filter, %fallback ]
  ; Skip Interface material (or out-of-range mat_id)
  %mok0 = icmp ne ptr %mats, null
  %mok1 = icmp sge i32 %mat_id0, 0
  %mok2 = icmp slt i32 %mat_id0, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %iface_diffs
chk_mk:
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix = icmp eq i32 %mk0, 9
  br i1 %is_mix, label %resolve_mix, label %after_mix
resolve_mix:
  %mat_id_rm = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %iface_diffs
resolve_mix_ok:
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mat_id = phi i32 [ %mat_id0, %chk_mk ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp = phi ptr [ %mp0, %chk_mk ], [ %mp_rm, %resolve_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_mk ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %iface_diffs, label %do_nee_chk
iface_diffs:
  br i1 %live, label %skip, label %iface_pass
skip:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  br label %bounce_loop

do_nee_chk:
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %bm_bits = and i32 %f17, -16
  %has_bm = icmp ne i32 %bm_bits, 0
  %has_bm_e = call i1 @llvm.expect.i1(i1 %has_bm, i1 false)
  br i1 %has_bm_e, label %sp_do_bump, label %sp_after_bump
sp_do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  br label %sp_after_bump
sp_after_bump:
  br i1 %force_diffuse, label %replace_bsdf, label %use_bsdf
replace_bsdf:
  call void @pbrt_prepare_diffuse(ptr %replacement, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uvd, <4 x float> %lams, ptr %samp)
  br label %use_bsdf
use_bsdf:
  %active_mats = phi ptr [ %mats, %sp_after_bump ], [ %replacement, %replace_bsdf ]
  %active_mat_id = phi i32 [ %mat_id, %sp_after_bump ], [ 0, %replace_bsdf ]
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  br i1 %sample_lights, label %choose_light, label %after_nee
choose_light:
  ; SimplePath draws a light ID even at delta surfaces and with no lights.
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %nonempty = icmp sgt i32 %n_lights, 0
  %valid_list = icmp ne ptr %lights, null
  %has_lights = and i1 %nonempty, %valid_list
  br i1 %has_lights, label %nee_samp, label %after_nee
nee_samp:
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %nlf = sitofp i32 %n_lights to float
  %nlm1 = sub i32 %n_lights, 1
  %nlm1f = sitofp i32 %nlm1 to float
  %uf = fmul float %u_ls, %nlf
  %lid = call i32 @ao_safe_fptosi_clamped(float %uf, float 0.0, float %nlm1f)
  %p_l = call float @pbrt_uniform_light_pmf(i32 %n_lights)
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  ; SampleLi needs the full environment PDF and the incident (solid-angle)
  ; triangle proposal. The light index already specifies the triangle.
  %ls = call %struct.LightLiSample @pbrt_bdpt_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float 0.0, <4 x float> %lams, ptr %light_n, ptr %light_err)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_v = extractvalue %struct.LightLiSample %ls, 5
  %v_ok = icmp ne i32 %ls_v, 0
  %p_ok = fcmp ogt float %ls_pdf, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %nlblk = icmp eq i32 %lblk, 0
  %ls_g0 = and i1 %v_ok, %p_ok
  %ls_g = and i1 %ls_g0, %nlblk
  br i1 %ls_g, label %nee_f, label %after_nee

nee_f:
  %f_n = call <4 x float> @pbrt_bsdf_f_diff(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0)
  %cos_n = call float @pbrt_abs_dot_normal(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcos_n = call <4 x float> @splat4(float %cos_n)
  %fcos = fmul <4 x float> %f_n, %vcos_n
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %nfblk = icmp eq i32 %fblk, 0
  br i1 %nfblk, label %nee_vis, label %after_nee

nee_vis:
  %nl = load %struct.Vec3f, ptr %light_n, align 4
  %el = load %struct.Vec3f, ptr %light_err, align 4
  %sray = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f %ls_pl, %struct.Vec3f %el, %struct.Vec3f %nl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %occl = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, float %diff_time)
  %vis = icmp eq i32 %occl, 0
  br i1 %vis, label %nee_add, label %after_nee

nee_add:
  %denom = fmul float %p_l, %ls_pdf
  %vid = call <4 x float> @splat4(float %denom)
  %t0 = fmul <4 x float> %beta, %fcos
  %t1 = fmul <4 x float> %t0, %ls_L
  %t2 = fdiv <4 x float> %t1, %vid
  %L_nee = fadd <4 x float> %L_after_emit, %t2
  br label %after_nee

after_nee:
  %L_after_nee = phi <4 x float> [ %L_after_emit, %use_bsdf ], [ %L_after_emit, %choose_light ], [ %L_after_emit, %nee_samp ], [ %L_after_emit, %nee_f ], [ %L_after_emit, %nee_vis ], [ %L_nee, %nee_add ]
  br i1 %sample_bsdf, label %do_bsdf, label %do_unif_dir

do_bsdf:
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf_blk = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf_blk
  br i1 %bs_g, label %bsdf_ok, label %ret_done
bsdf_ok:
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %vcos_b = call <4 x float> @splat4(float %cos_b)
  %vpdf_b = call <4 x float> @splat4(float %bs_pdf)
  %bfcos = fmul <4 x float> %bs_f, %vcos_b
  %step_b = fdiv <4 x float> %bfcos, %vpdf_b
  %beta_b = fmul <4 x float> %beta, %step_b
  %sp_bit = and i32 %bs_fl, 4
  %is_sp_b = icmp ne i32 %sp_bit, 0
  %sp_next_b = zext i1 %is_sp_b to i32
  br label %next_bounce

do_unif_dir:
  %u_un = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %rt = call i32 @pbrt_bsdf_refl_trans(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, <4 x float> %lams)
  %both = icmp eq i32 %rt, 3
  br i1 %both, label %sphere, label %hemisphere
sphere:
  %ws = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u_un)
  br label %uniform_eval
hemisphere:
  ; Sample in world coordinates and fold according to the geometric normal.
  %wh = call %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %u_un)
  %wo_dot = call float @pbrt_vec3_dot(%struct.Vec3f %si_wo, %struct.Vec3f %si_n)
  %wi_dot = call float @pbrt_vec3_dot(%struct.Vec3f %wh, %struct.Vec3f %si_n)
  %side = fmul float %wo_dot, %wi_dot
  %reflect = icmp eq i32 %rt, 1
  %transmit = icmp eq i32 %rt, 2
  %opposite = fcmp olt float %side, 0.0
  %same = fcmp ogt float %side, 0.0
  %flip_r = and i1 %reflect, %opposite
  %flip_t = and i1 %transmit, %same
  %flip = or i1 %flip_r, %flip_t
  %neg_wh = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wh)
  %folded = select i1 %flip, %struct.Vec3f %neg_wh, %struct.Vec3f %wh
  br label %uniform_eval
uniform_eval:
  %wi_un = phi %struct.Vec3f [ %ws, %sphere ], [ %folded, %hemisphere ]
  %pdf_un = phi float [ f0x3DA2F983, %sphere ], [ f0x3E22F983, %hemisphere ]
  %f_un = call <4 x float> @pbrt_bsdf_f_diff(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %wi_un, <4 x float> %lams, i32 0)
  %cos_un = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi_un, %struct.Vec3f %si_ns)
  %vcos_un = call <4 x float> @splat4(float %cos_un)
  %vpdf_un = call <4 x float> @splat4(float %pdf_un)
  %ufcos = fmul <4 x float> %f_un, %vcos_un
  %step_un = fdiv <4 x float> %ufcos, %vpdf_un
  %beta_un = fmul <4 x float> %beta, %step_un
  br label %next_bounce

next_bounce:
  %beta_next = phi <4 x float> [ %beta_b, %bsdf_ok ], [ %beta_un, %uniform_eval ]
  %spec_b_next = phi i32 [ %sp_next_b, %bsdf_ok ], [ 0, %uniform_eval ]
  %wi_next = phi %struct.Vec3f [ %bs_wi, %bsdf_ok ], [ %wi_un, %uniform_eval ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %wi_next)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  br label %bounce_loop

ret_done:
  ret <4 x float> %L_after_nee
}

define dso_local <4 x float> @pbrt_simplepath_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %r = call <4 x float> @simplepath_li_ex(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp, ptr null, ptr null, float 0.0)
  ret <4 x float> %r
}

define internal void @simplepath_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %w_cam_a = alloca float, align 4
  %sc_p = getelementptr inbounds %struct.SimpleRenderCtx, ptr %vctx, i64 0, i32 0
  %ray_diff = alloca %struct.PbrtRayDiff, align 4
  %ds_p = getelementptr inbounds %struct.SimpleRenderCtx, ptr %vctx, i64 0, i32 1
  %min_diffs = getelementptr inbounds %struct.SimpleRenderCtx, ptr %vctx, i64 0, i32 2
  %sc = load ptr, ptr %sc_p, align 8
  %scale = load float, ptr %ds_p, align 4
  %texp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %texp, align 8
  %textured = icmp ne ptr %textures, null
  %cam_md = select i1 %textured, ptr %min_diffs, ptr null
  %diff = select i1 %textured, ptr %ray_diff, ptr null
  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %ir_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %mc_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fpix_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %fw_sr = load i32, ptr %fw_p, align 4
  %fh_sr = load i32, ptr %fh_p, align 4
  %ir_raw = load float, ptr %ir_p, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %mc = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8
  %sensor_lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %has_pix = icmp ne ptr %film_pix, null
  %fw64 = zext i32 %fw_sr to i64
  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %fw_sr, i32 %fh_sr)
  br label %y_loop
y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep
y_prep:
  %pyf = sitofp i32 %py to float
  %y_ge0 = icmp sge i32 %py, 0
  %y_lt = icmp slt i32 %py, %fh_sr
  %y_in = and i1 %y_ge0, %y_lt
  %y_ok = and i1 %y_in, %has_pix
  %py64 = zext i32 %py to i64
  %row_off = mul i64 %py64, %fw64
  br label %x_loop
x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_prep
x_prep:
  %pxf = sitofp i32 %px to float
  %x_ge0 = icmp sge i32 %px, 0
  %x_lt = icmp slt i32 %px, %fw_sr
  %x_in = and i1 %x_ge0, %x_lt
  %pix_ok = and i1 %y_ok, %x_in
  %pix_ok_e = call i1 @llvm.expect.i1(i1 %pix_ok, i1 true)
  br i1 %pix_ok_e, label %x_load_pix, label %s_loop
x_load_pix:
  %px64 = zext nneg i32 %px to i64
  %pidx = add nuw nsw i64 %row_off, %px64
  %pix_cell = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %pidx
  %acc_init = load <4 x double>, ptr %pix_cell, align 8
  br label %s_loop
s_loop:
  %s = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %s1, %s_join ]
  %acc = phi <4 x double> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_flush, label %s_step
s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  br i1 %w_cam_ok, label %s_cam_ok, label %s_eval_done
s_cam_ok:
  br i1 %textured, label %generate_diff, label %integrate
generate_diff:
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, float %scale, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %ray_diff)
  br label %integrate
integrate:
  %L0 = call <4 x float> @simplepath_li_ex(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %swl, ptr %samp, ptr %diff, ptr %cam_md, float %scale)
  %vw_cam = call <4 x float> @splat4(float %w_cam)
  %L_scaled = fmul <4 x float> %L0, %vw_cam
  br label %s_eval_done
s_eval_done:
  %L = phi <4 x float> [ zeroinitializer, %s_step ], [ %L_scaled, %integrate ]
  br i1 %pix_ok_e, label %s_acc, label %s_join
s_acc:
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw)
  %acc_new = call <4 x double> @pbrt_film_accum_sample(<4 x double> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
  br label %s_join
s_join:
  %acc_next = phi <4 x double> [ %acc, %s_eval_done ], [ %acc_new, %s_acc ]
  %s1 = add nuw nsw i32 %s, 1
  br label %s_loop
x_flush:
  br i1 %pix_ok_e, label %x_store, label %x_next
x_store:
  store <4 x double> %acc, ptr %cell_p, align 8
  br label %x_next
x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop
done:
  ret void
}

define dso_local float @pbrt_render_simplepath_film(ptr %sc) nounwind {
entry:
  %ctx = alloca %struct.SimpleRenderCtx, align 8
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %c0 = getelementptr %struct.SimpleRenderCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.SimpleRenderCtx, ptr %ctx, i64 0, i32 1
  store ptr %sc, ptr %c0, align 8
  %c2 = getelementptr %struct.SimpleRenderCtx, ptr %ctx, i64 0, i32 2
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %ds = call float @pbrt_camera_diff_scale(i32 %spp)
  %fixed = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %scale = select i1 %fixed, float 1.0, float %ds
  store float %scale, ptr %c1, align 4
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %c2)
  %t0 = call i64 @lml_time_monotonic_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @simplepath_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_simplepath(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_simplepath_film(ptr %sc)
  %ok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %ok
}

; ============================================================================
; 3. RandomWalk Integrator (RandomWalkIntegrator)
; ============================================================================

%struct.RandomWalkStep = type { <4 x float>, <4 x float> }
@rw_oom = private unnamed_addr constant [37 x i8] c"Random walk exceeds available memory\00"
declare void @pbrt_error_exit(ptr) noreturn
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)

; LiRandomWalk returns from the last bounce first. Divide the weighted
; incident radiance by the PDF before adding the local emission.
define dso_local <4 x float> @pbrt_random_walk_unwind(ptr %steps, i32 %depth, <4 x float> %tail) nounwind memory(argmem: read) {
entry:
  %pdf = call <4 x float> @splat4(float f0x3DA2F983)
  br label %loop
loop:
  %i = phi i32 [ %depth, %entry ], [ %prev, %body ]
  %L = phi <4 x float> [ %tail, %entry ], [ %result, %body ]
  %stop = icmp sle i32 %i, 0
  br i1 %stop, label %done, label %body
body:
  %prev = sub i32 %i, 1
  %index = zext i32 %prev to i64
  %step = getelementptr %struct.RandomWalkStep, ptr %steps, i64 %index
  %weight = getelementptr %struct.RandomWalkStep, ptr %step, i64 0, i32 1
  %emitted = load <4 x float>, ptr %step, align 8
  %fcos = load <4 x float>, ptr %weight, align 8
  %weighted = fmul <4 x float> %fcos, %L
  %scattered = fdiv <4 x float> %weighted, %pdf
  %result = fadd <4 x float> %emitted, %scattered
  br label %loop
done:
  ret <4 x float> %L
}

define dso_local <4 x float> @pbrt_randomwalk_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %ray_time = extractvalue %struct.Ray %ray0, 2
  %local = alloca [16 x %struct.RandomWalkStep], align 32
  %replacement = alloca %struct.PbrtMaterial, align 32
  %force_diffuse = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %si = alloca %struct.SurfaceInteraction, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret_zero, label %rw_init
ret_zero:
  ret <4 x float> zeroinitializer
rw_init:
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %max_depth = load i32, ptr %md_p, align 4
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4
  br label %walk_loop

walk_loop:
  %depth = phi i32 [ 0, %rw_init ], [ %depth_next, %step_dir ]
  %capacity = phi i64 [ 16, %rw_init ], [ %capacity_next, %step_dir ]
  %steps = phi ptr [ %local, %rw_init ], [ %steps_next, %step_dir ]
  %ro = phi %struct.Vec3f [ %ro0, %rw_init ], [ %nro, %step_dir ]
  %rd = phi %struct.Vec3f [ %rd0, %rw_init ], [ %nrd, %step_dir ]

  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %ray_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %has_inf0 = icmp sgt i32 %n_inf, 0
  %has_inf1 = icmp ne ptr %inf_ids, null
  %has_inf2 = icmp ne ptr %lights, null
  %has_inf01 = and i1 %has_inf0, %has_inf1
  %has_inf = and i1 %has_inf01, %has_inf2
  br i1 %has_inf, label %inf_loop, label %unwind
inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ zeroinitializer, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %unwind, label %inf_step
inf_step:
  %ii64 = sext i32 %ii to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ge0 = icmp sge i32 %ilid, 0
  %il_lt = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ge0, %il_lt
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %il64 = sext i32 %ilid to i64
  %ilt = getelementptr %struct.PbrtLight, ptr %lights, i64 %il64
  %Le_i = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %L_inf_a = fadd <4 x float> %L_inf, %Le_i
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf_a, %inf_eval ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  %si_wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %al_id = load i32, ptr %si_al_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %has_al0 = icmp sge i32 %al_id, 0
  %has_al1 = icmp slt i32 %al_id, %n_lights
  %has_al2 = icmp ne ptr %lights, null
  %has_al01 = and i1 %has_al0, %has_al1
  %has_al = and i1 %has_al01, %has_al2
  br i1 %has_al, label %eval_al, label %after_emit
eval_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_a = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, <4 x float> %lams)
  br label %after_emit
after_emit:
  %L_after_emit = phi <4 x float> [ zeroinitializer, %on_hit ], [ %Le_a, %eval_al ]
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %ret_emit, label %check_material

check_material:
  %mok0 = icmp ne ptr %mats, null
  %mok1 = icmp sge i32 %mat_id0, 0
  %mok2 = icmp slt i32 %mat_id0, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %ret_emit
chk_mk:
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix = icmp eq i32 %mk0, 9
  br i1 %is_mix, label %resolve_mix, label %after_mix
resolve_mix:
  %mat_id_rm = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si)
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %ret_emit
resolve_mix_ok:
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mat_id = phi i32 [ %mat_id0, %chk_mk ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp = phi ptr [ %mp0, %chk_mk ], [ %mp_rm, %resolve_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_mk ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %ret_emit, label %samp_sph

samp_sph:
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %bm_bits = and i32 %f17, -16
  %has_bm = icmp ne i32 %bm_bits, 0
  %has_bm_e = call i1 @llvm.expect.i1(i1 %has_bm, i1 false)
  br i1 %has_bm_e, label %rw_do_bump, label %rw_after_bump
rw_do_bump:
  call void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si)
  br label %rw_after_bump
rw_after_bump:
  %rw_tex = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f %si_n, 3
  br i1 %force_diffuse, label %replace_bsdf, label %use_bsdf
replace_bsdf:
  call void @pbrt_prepare_diffuse(ptr %replacement, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %rw_tex, <4 x float> %lams, ptr %samp)
  br label %use_bsdf
use_bsdf:
  %active_mats = phi ptr [ %mats, %rw_after_bump ], [ %replacement, %replace_bsdf ]
  %active_mat_id = phi i32 [ %mat_id, %rw_after_bump ], [ 0, %replace_bsdf ]
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %u = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %wp = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u)
  %f = call <4 x float> @pbrt_bsdf_f_diff(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %rw_tex, %struct.Vec3f %si_wo, %struct.Vec3f %wp, <4 x float> %lams, i32 0)
  %cos_w = call float @pbrt_abs_dot_normal(%struct.Vec3f %wp, %struct.Vec3f %si_ns)
  %vcos = call <4 x float> @splat4(float %cos_w)
  %fcos = fmul <4 x float> %f, %vcos
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %is_fblk = icmp ne i32 %fblk, 0
  br i1 %is_fblk, label %ret_emit, label %push

; Grow only for actual long walks. The depth is i32, so twice the
; capacity in bytes fits in i64 for both spectrum sizes.
push:
  %index = zext i32 %depth to i64
  %full = icmp eq i64 %index, %capacity
  br i1 %full, label %grow, label %step_dir
grow:
  %larger = shl i64 %capacity, 1
  %bytes = mul i64 %capacity, ptrtoint (ptr getelementptr (%struct.RandomWalkStep, ptr null, i64 1) to i64)
  %more = shl i64 %bytes, 1
  %next = call ptr @lml_alloc(i64 %more)
  %no_memory = icmp eq ptr %next, null
  br i1 %no_memory, label %error, label %copy
error:
  call void @pbrt_error_exit(ptr @rw_oom)
  unreachable
copy:
  call void @llvm.memcpy.p0.p0.i64(ptr %next, ptr %steps, i64 %bytes, i1 false)
  %was_local = icmp eq ptr %steps, %local
  br i1 %was_local, label %grown, label %release
release:
  call void @lml_free(ptr %steps)
  br label %grown
grown:
  br label %step_dir
step_dir:
  %steps_next = phi ptr [ %steps, %push ], [ %next, %grown ]
  %capacity_next = phi i64 [ %capacity, %push ], [ %larger, %grown ]
  %step = getelementptr %struct.RandomWalkStep, ptr %steps_next, i64 %index
  %weight = getelementptr %struct.RandomWalkStep, ptr %step, i64 0, i32 1
  store <4 x float> %L_after_emit, ptr %step, align 8
  store <4 x float> %fcos, ptr %weight, align 8
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %wp)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  %depth_next = add i32 %depth, 1
  br label %walk_loop

ret_emit:
  br label %unwind
unwind:
  %tail = phi <4 x float> [ %L_after_emit, %ret_emit ], [ %L_inf, %inf_loop ], [ zeroinitializer, %on_miss ]
  %L = call <4 x float> @pbrt_random_walk_unwind(ptr %steps, i32 %depth, <4 x float> %tail)
  %on_stack = icmp eq ptr %steps, %local
  br i1 %on_stack, label %done, label %free_heap
free_heap:
  call void @lml_free(ptr %steps)
  br label %done
done:
  ret <4 x float> %L
}

define internal void @randomwalk_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %sc) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %w_cam_a = alloca float, align 4
  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %ir_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %mc_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %fpix_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %fw_sr = load i32, ptr %fw_p, align 4
  %fh_sr = load i32, ptr %fh_p, align 4
  %ir_raw = load float, ptr %ir_p, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %mc = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8
  %sensor_lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %has_pix = icmp ne ptr %film_pix, null
  %fw64 = zext i32 %fw_sr to i64
  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %fw_sr, i32 %fh_sr)
  br label %y_loop
y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep
y_prep:
  %pyf = sitofp i32 %py to float
  %y_ge0 = icmp sge i32 %py, 0
  %y_lt = icmp slt i32 %py, %fh_sr
  %y_in = and i1 %y_ge0, %y_lt
  %y_ok = and i1 %y_in, %has_pix
  %py64 = zext i32 %py to i64
  %row_off = mul i64 %py64, %fw64
  br label %x_loop
x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_prep
x_prep:
  %pxf = sitofp i32 %px to float
  %x_ge0 = icmp sge i32 %px, 0
  %x_lt = icmp slt i32 %px, %fw_sr
  %x_in = and i1 %x_ge0, %x_lt
  %pix_ok = and i1 %y_ok, %x_in
  %pix_ok_e = call i1 @llvm.expect.i1(i1 %pix_ok, i1 true)
  br i1 %pix_ok_e, label %x_load_pix, label %s_loop
x_load_pix:
  %px64 = zext nneg i32 %px to i64
  %pidx = add nuw nsw i64 %row_off, %px64
  %pix_cell = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %pidx
  %acc_init = load <4 x double>, ptr %pix_cell, align 8
  br label %s_loop
s_loop:
  %s = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %s1, %s_join ]
  %acc = phi <4 x double> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_flush, label %s_step
s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  br i1 %w_cam_ok, label %s_trace, label %s_eval_done
s_trace:
  %L0 = call <4 x float> @pbrt_randomwalk_li(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %swl, ptr %samp)
  %vw_cam = call <4 x float> @splat4(float %w_cam)
  %L_scaled = fmul <4 x float> %L0, %vw_cam
  br label %s_eval_done
s_eval_done:
  %L = phi <4 x float> [ zeroinitializer, %s_step ], [ %L_scaled, %s_trace ]
  br i1 %pix_ok_e, label %s_acc, label %s_join
s_acc:
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw)
  %acc_new = call <4 x double> @pbrt_film_accum_sample(<4 x double> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
  br label %s_join
s_join:
  %acc_next = phi <4 x double> [ %acc, %s_eval_done ], [ %acc_new, %s_acc ]
  %s1 = add nuw nsw i32 %s, 1
  br label %s_loop
x_flush:
  br i1 %pix_ok_e, label %x_store, label %x_next
x_store:
  store <4 x double> %acc, ptr %cell_p, align 8
  br label %x_next
x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop
done:
  ret void
}

define dso_local float @pbrt_render_randomwalk_film(ptr %sc) nounwind {
entry:
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %t0 = call i64 @lml_time_monotonic_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @randomwalk_tile_worker, ptr %sc)
  %t1 = call i64 @lml_time_monotonic_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_randomwalk(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_randomwalk_film(ptr %sc)
  %ok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %ok
}

; ============================================================================
; 4. LightPath Integrator (LightPathIntegrator — pure light-tracing splats)
; ============================================================================

declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare i32 @pbrt_light_is_delta(ptr)
declare float @pbrt_camera_sample_time(ptr, float)
declare i32 @pbrt_bdpt_camera_sample_wi_time(ptr, ptr, float, %struct.Vec3f, %struct.Vec2f, ptr)

; Record visible infinite lights as one filtered camera sample, including
; zero if a surface blocks the view or the primary ray misses the aperture.
define internal void @lightpath_environment(ptr %sc, i32 %px, i32 %py, ptr %samp, i32 %count) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %w_cam_a = alloca float, align 4
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %flt = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %pxf = sitofp i32 %px to float
  %pyf = sitofp i32 %py to float
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a)
  %w_cam = load float, ptr %w_cam_a, align 4
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %weight = call <4 x float> @splat4(float %w_cam)
  %ray_time = extractvalue %struct.Ray %ray, 2
  %origin = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %valid = fcmp ogt float %w_cam, 0.0
  br i1 %valid, label %trace, label %blocked
trace:
  %ro = phi %struct.Vec3f [ %origin, %entry ], [ %next, %skip ]
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %ray_time)
  %miss = icmp eq i32 %hit, 0
  br i1 %miss, label %sky, label %surface
surface:
  %mid_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %n_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mid = load i32, ptr %mid_p, align 4
  %n = load i32, ptr %n_p, align 4
  %ok = icmp ult i32 %mid, %n
  br i1 %ok, label %check, label %blocked
check:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mats_p, align 8
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %mid
  %kind = load i32, ptr %mat, align 4
  %null = icmp eq i32 %kind, 6
  br i1 %null, label %skip, label %blocked
skip:
  %pass = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %next = extractvalue %struct.Ray %pass, 0
  br label %trace
blocked:
  br label %finish
sky:
  %ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %ids = load ptr, ptr %ids_p, align 8
  %lights = load ptr, ptr %lights_p, align 8
  %nl = load i32, ptr %nl_p, align 4
  br label %infinite
infinite:
  %i = phi i32 [ 0, %sky ], [ %i1, %advance ]
  %L = phi <4 x float> [ zeroinitializer, %sky ], [ %L1, %advance ]
  %more = icmp slt i32 %i, %count
  br i1 %more, label %lookup, label %finish
lookup:
  %id_p = getelementptr i32, ptr %ids, i32 %i
  %id = load i32, ptr %id_p, align 4
  %known = icmp ult i32 %id, %nl
  br i1 %known, label %emit, label %advance
emit:
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %id
  %Le = call <4 x float> @pbrt_light_le_ray(ptr %light, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %weighted = fmul <4 x float> %weight, %Le
  %sum = fadd <4 x float> %L, %weighted
  br label %advance
advance:
  %L1 = phi <4 x float> [ %sum, %emit ], [ %L, %lookup ]
  %i1 = add i32 %i, 1
  br label %infinite
finish:
  %radiance = phi <4 x float> [ zeroinitializer, %blocked ], [ %L, %infinite ]
  call void @pbrt_film_add_sample(ptr %film, i32 %px, i32 %py, <4 x float> %radiance, %struct.SampledWavelengths %swl, float %fw)
  ret void
}

define internal void @lightpath_eval_sample(ptr %sc, ptr %power_ls, float %crop_scale, ptr %samp, ptr %cam_md, float %scale) nounwind {
entry:
  %replacement = alloca %struct.PbrtMaterial, align 32
  %p_l_a = alloca float, align 4
  %les = alloca %struct.LightLeSample, align 16
  %cs = alloca %struct.BDPTCameraWiSample, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %stmax_a = alloca float, align 4

  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21

  %n_lights = load i32, ptr %nlights_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %nol0 = icmp sle i32 %n_lights, 0
  %nol1 = icmp eq ptr %lights, null
  %nol = or i1 %nol0, %nol1
  br i1 %nol, label %done, label %start_lp

start_lp:
  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4

  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  ; v4 picks one light per face, without another sampler dimension.
  %pick = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick, 0
  %u_tri = extractvalue { i32, float } %pick, 1
  %p_l = load float, ptr %p_l_a, align 4
  %l_ok0 = icmp sge i32 %lid, 0
  %l_ok0b = icmp slt i32 %lid, %n_lights
  %l_ok1 = fcmp ogt float %p_l, 0.0
  %l_ok0a = and i1 %l_ok0, %l_ok0b
  %l_ok = and i1 %l_ok0a, %l_ok1
  br i1 %l_ok, label %sample_le, label %done

sample_le:
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %path_time = call float @pbrt_camera_sample_time(ptr %cam, float %u_time)
  %ul0 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ul1 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ok_le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f %ul0, %struct.Vec2f %ul1, float %u_tri, <4 x float> %lams, ptr %les)
  %le_b = icmp ne i32 %ok_le, 0
  br i1 %le_b, label %chk_le, label %done

chk_le:
  %le_L_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 0
  %le_p_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 1
  %le_d_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 2
  %le_n_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 3
  %le_pp_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  %le_pd_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 5
  %le_hn_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 6

  %le_L = load <4 x float>, ptr %le_L_p, align 16
  %le_p = load %struct.Vec3f, ptr %le_p_p, align 4
  %le_d = load %struct.Vec3f, ptr %le_d_p, align 4
  %le_n = load %struct.Vec3f, ptr %le_n_p, align 4
  %le_pp = load float, ptr %le_pp_p, align 4
  %le_pd = load float, ptr %le_pd_p, align 4
  %le_hn = load i32, ptr %le_hn_p, align 4

  %pp_pos = fcmp ogt float %le_pp, 0.0
  %pd_pos = fcmp ogt float %le_pd, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %le_L)
  %nlblk = icmp eq i32 %lblk, 0
  %lg0 = and i1 %pp_pos, %pd_pos
  %lg = and i1 %lg0, %nlblk
  br i1 %lg, label %direct_vis_chk, label %done

; --- Directly visible area light (s=1, t=1 equivalent in LightPath) ---
direct_vis_chk:
  %le_err_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 8
  %perr = load %struct.Vec3f, ptr %le_err_p, align 4
  %has_n = icmp ne i32 %le_hn, 0
  %lkind = load i32, ptr %lt, align 4
  %area = icmp eq i32 %lkind, 3
  %delta = call i32 @pbrt_light_is_delta(ptr %lt)
  %visible_area = icmp eq i32 %delta, 0
  %surface_light = and i1 %area, %has_n
  %direct_area = and i1 %surface_light, %visible_area
  br i1 %direct_area, label %direct_vis, label %start_trace

direct_vis:
  %u_c0 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ok_c0 = call i32 @pbrt_bdpt_camera_sample_wi_time(ptr %cam, ptr %film, float %path_time, %struct.Vec3f %le_p, %struct.Vec2f %u_c0, ptr %cs)
  %c0_b = icmp ne i32 %ok_c0, 0
  br i1 %c0_b, label %dv_eval, label %start_trace
dv_eval:
  %c0_wi = load float, ptr %cs, align 4
  %c0_dir_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 1
  %c0_pdf_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 2
  %c0_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 3
  %c0_pl_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 4
  %c0_dir = load %struct.Vec3f, ptr %c0_dir_p, align 4
  %c0_pdf = load float, ptr %c0_pdf_p, align 4
  %c0_pr = load %struct.Vec2f, ptr %c0_pr_p, align 4
  %c0_pl = load %struct.Vec3f, ptr %c0_pl_p, align 4
  %c0_pok = fcmp ogt float %c0_pdf, 0.0
  br i1 %c0_pok, label %dv_pdf, label %start_trace
dv_pdf:
  %dv_cos = call float @pbrt_abs_dot_normal(%struct.Vec3f %le_n, %struct.Vec3f %c0_dir)
  %dv_front = fcmp ogt float %dv_cos, 0.0
  br i1 %dv_front, label %dv_emit, label %start_trace
dv_emit:
  %le_uv_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 9
  %le_uv = load %struct.Vec2f, ptr %le_uv_p, align 4
  %Le_dv = call <4 x float> @pbrt_light_area_l(ptr %lt, %struct.Vec3f %le_n, %struct.Vec2f %le_uv, %struct.Vec3f %c0_dir, <4 x float> %lams)
  %dv_blk = call i32 @pbrt_spec_is_black(<4 x float> %Le_dv)
  %dv_nb = icmp eq i32 %dv_blk, 0
  br i1 %dv_nb, label %dv_vis, label %start_trace
dv_vis:
  %dv_o = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %perr, %struct.Vec3f %le_n, %struct.Vec3f %c0_dir)
  %dv_d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %c0_pl, %struct.Vec3f %dv_o)
  %dv_occ = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %dv_o, %struct.Vec3f %dv_d, float f0x3F7FF972, float %path_time)
  %dv_ok = icmp eq i32 %dv_occ, 0
  br i1 %dv_ok, label %dv_splat, label %start_trace
dv_splat:
  ; SampleLe selects a point by area, so retain its original density.
  %den_dv0 = fmul float %p_l, %le_pp
  %den_dv = fmul float %den_dv0, %c0_pdf
  %cos4_dv = call <4 x float> @splat4(float %dv_cos)
  %wi4_dv = call <4 x float> @splat4(float %c0_wi)
  %den4_dv = call <4 x float> @splat4(float %den_dv)
  %crop4_dv = call <4 x float> @splat4(float %crop_scale)
  %a_dv = fmul <4 x float> %Le_dv, %cos4_dv
  %b_dv = fmul <4 x float> %a_dv, %wi4_dv
  %c_dv = fdiv <4 x float> %b_dv, %den4_dv
  %L_dv = fmul <4 x float> %c_dv, %crop4_dv
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %c0_pr, <4 x float> %L_dv, %struct.SampledWavelengths %swl)
  br label %start_trace

; --- Follow light path bounces ---
start_trace:
  br i1 %has_n, label %area_ro, label %plain_ro
area_ro:
  %acos_a = call float @pbrt_abs_dot_normal(%struct.Vec3f %le_n, %struct.Vec3f %le_d)
  %ro_a = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %perr, %struct.Vec3f %le_n, %struct.Vec3f %le_d)
  br label %init_walk
plain_ro:
  br label %init_walk
init_walk:
  %acos = phi float [ %acos_a, %area_ro ], [ 1.0, %plain_ro ]
  %ro_init = phi %struct.Vec3f [ %ro_a, %area_ro ], [ %le_p, %plain_ro ]
  %den_i0 = fmul float %p_l, %le_pp
  %den_i = fmul float %den_i0, %le_pd
  %den_i_ok = fcmp ogt float %den_i, 0.0
  br i1 %den_i_ok, label %init_walk_ok, label %done
init_walk_ok:
  %acos4_i = call <4 x float> @splat4(float %acos)
  %den4_i = call <4 x float> @splat4(float %den_i)
  %projected_i = fmul <4 x float> %le_L, %acos4_i
  %beta0 = fdiv <4 x float> %projected_i, %den4_i
  br label %walk_loop

walk_loop:
  %depth = phi i32 [ 0, %init_walk_ok ], [ %depth_next, %next_b ], [ %depth, %iface_pass ]
  %beta = phi <4 x float> [ %beta0, %init_walk_ok ], [ %beta_next, %next_b ], [ %beta, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro_init, %init_walk_ok ], [ %nro, %next_b ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %le_d, %init_walk_ok ], [ %nrd, %next_b ], [ %rd, %iface_pass ]

  %b_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %is_bblk = icmp ne i32 %b_blk, 0
  br i1 %is_bblk, label %done, label %trace_lp

trace_lp:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %path_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %done

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %uvd = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %cam_md, float %scale, ptr %si, float %path_time)
  %mok0 = icmp ne ptr %mats, null
  %mok1 = icmp sge i32 %mat_id0, 0
  %mok2 = icmp slt i32 %mat_id0, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %iface_pass
chk_mk:
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix = icmp eq i32 %mk0, 9
  br i1 %is_mix, label %resolve_mix, label %after_mix
resolve_mix:
  %mat_id_rm = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %iface_pass
resolve_mix_ok:
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mat_id = phi i32 [ %mat_id0, %chk_mk ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp = phi ptr [ %mp0, %chk_mk ], [ %mp_rm, %resolve_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_mk ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %iface_pass, label %chk_d
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  br label %walk_loop

chk_d:
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %done, label %connect_cam

connect_cam:
  %f17_lp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17_l = load i32, ptr %f17_lp, align 4
  %bm_l = and i32 %f17_l, -16
  %has_bm_l = icmp ne i32 %bm_l, 0
  %has_bm_le = call i1 @llvm.expect.i1(i1 %has_bm_l, i1 false)
  br i1 %has_bm_le, label %lp_do_bump, label %lp_after_bump
lp_do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  br label %lp_after_bump
lp_after_bump:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  br i1 %force, label %force_matte, label %use_material
force_matte:
  call void @pbrt_prepare_diffuse(ptr %replacement, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uvd, <4 x float> %lams, ptr %samp)
  br label %use_material
use_material:
  %active_mats = phi ptr [ %mats, %lp_after_bump ], [ %replacement, %force_matte ]
  %active_mat_id = phi i32 [ %mat_id, %lp_after_bump ], [ 0, %force_matte ]
  %u_c = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %depth_next = add nuw nsw i32 %depth, 1
  %is_d = call i32 @pbrt_mat_is_pure_delta_at(ptr %active_mats, i32 %n_mats, i32 %active_mat_id, i32 0, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, <4 x float> %lams)
  %not_d = icmp eq i32 %is_d, 0
  br i1 %not_d, label %try_cam, label %sample_next

try_cam:
  %ok_c = call i32 @pbrt_bdpt_camera_sample_wi_time(ptr %cam, ptr %film, float %path_time, %struct.Vec3f %si_p, %struct.Vec2f %u_c, ptr %cs)
  %cb = icmp ne i32 %ok_c, 0
  br i1 %cb, label %cam_eval, label %sample_next
cam_eval:
  %c_wi = load float, ptr %cs, align 4
  %c_dir_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 1
  %c_pdf_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 2
  %c_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 3
  %c_pl_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 4
  %c_dir = load %struct.Vec3f, ptr %c_dir_p, align 4
  %c_pdf = load float, ptr %c_pdf_p, align 4
  %c_pr = load %struct.Vec2f, ptr %c_pr_p, align 4
  %c_pl = load %struct.Vec3f, ptr %c_pl_p, align 4
  %cp_ok = fcmp ogt float %c_pdf, 0.0
  br i1 %cp_ok, label %cam_f, label %sample_next
cam_f:
  %f_c = call <4 x float> @pbrt_bsdf_f_diff(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %c_dir, <4 x float> %lams, i32 1)
  %csn_c = call float @ao_correct_shading_normal(%struct.Vec3f %si_wo, %struct.Vec3f %c_dir, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %cos_c = call float @pbrt_abs_dot_normal(%struct.Vec3f %c_dir, %struct.Vec3f %si_ns)
  %cos4_c = call <4 x float> @splat4(float %cos_c)
  %csn4_c = call <4 x float> @splat4(float %csn_c)
  %wi4_c = call <4 x float> @splat4(float %c_wi)
  %pdf4_c = call <4 x float> @splat4(float %c_pdf)
  %crop4_c = call <4 x float> @splat4(float %crop_scale)
  %L_c0 = fmul <4 x float> %beta, %f_c
  %L_c1 = fmul <4 x float> %L_c0, %cos4_c
  %L_c2 = fmul <4 x float> %L_c1, %csn4_c
  %L_c3 = fmul <4 x float> %L_c2, %wi4_c
  %L_c4 = fdiv <4 x float> %L_c3, %pdf4_c
  %L_c = fmul <4 x float> %L_c4, %crop4_c
  %c_blk = call i32 @pbrt_spec_is_black(<4 x float> %L_c)
  %c_nb = icmp eq i32 %c_blk, 0
  br i1 %c_nb, label %cam_vis, label %sample_next
cam_vis:
  %sray = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %c_pl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %occ = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, float %path_time)
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %cam_splat, label %sample_next
cam_splat:
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %c_pr, <4 x float> %L_c, %struct.SampledWavelengths %swl)
  br label %sample_next

sample_next:
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr %active_mats, i32 %active_mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 1)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf_blk = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf_blk
  br i1 %bs_g, label %next_b, label %done

next_b:
  %csn_b = call float @ao_correct_shading_normal(%struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %cos4_b = call <4 x float> @splat4(float %cos_b)
  %pdf4_b = call <4 x float> @splat4(float %bs_pdf)
  %fc_b = fmul <4 x float> %bs_f, %cos4_b
  %weight_b = fdiv <4 x float> %fc_b, %pdf4_b
  %correction = call <4 x float> @splat4(float %csn_b)
  %corrected_b = fmul <4 x float> %weight_b, %correction
  %beta_next = fmul <4 x float> %beta, %corrected_b
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  br label %walk_loop

done:
  ret void
}

define internal void @lightpath_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %sc_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 0
  %pls_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 1
  %csc_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 2
  %sc = load ptr, ptr %sc_p, align 8
  %power_ls = load ptr, ptr %pls_p, align 8
  %crop_sc = load float, ptr %csc_p, align 4

  %sk_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %scale_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 3
  %cam_md = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 4
  %scale = load float, ptr %scale_p, align 4
  %ninf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %ninf = load i32, ptr %ninf_p, align 4
  %has_sky = icmp sgt i32 %ninf, 0
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  %res_xp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 0
  %res_yp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 1
  %res_x = load i32, ptr %res_xp, align 4
  %res_y = load i32, ptr %res_yp, align 4
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %res_x, i32 %res_y)
  br label %y_loop
y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %x_loop
x_loop:
  %px = phi i32 [ %x0, %y_loop ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %s_loop
s_loop:
  %s = phi i32 [ 0, %x_loop ], [ %s1, %emission ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_next, label %s_step
s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  br i1 %has_sky, label %environment, label %emission
environment:
  call void @lightpath_environment(ptr %sc, i32 %px, i32 %py, ptr %samp, i32 %ninf)
  ; The direct camera path must not shift the light path dimensions.
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  br label %emission
emission:
  call void @lightpath_eval_sample(ptr %sc, ptr %power_ls, float %crop_sc, ptr %samp, ptr %cam_md, float %scale)
  %s1 = add i32 %s, 1
  br label %s_loop
x_next:
  %px1 = add i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add i32 %py, 1
  br label %y_loop
done:
  ret void
}

define dso_local float @pbrt_render_lightpath_film(ptr %sc) nounwind {
entry:
  %power_ls = alloca %struct.PbrtLightSampler, align 8
  %ctx = alloca %struct.LightPathCtx, align 8

  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_film_alloc_splats(ptr %film)

  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %power_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_light_sampler_init(ptr %power_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)

  %fw = load i32, ptr %film, align 4
  %fh_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %fh = load i32, ptr %fh_p, align 4
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %fwf = sitofp i32 %fw to float
  %fhf = sitofp i32 %fh to float
  %cwf = sitofp i32 %cw to float
  %chf = sitofp i32 %ch to float
  %fa = fmul float %fwf, %fhf
  %ca = fmul float %cwf, %chf
  %ca_ok = fcmp ogt float %ca, 0.0
  %crop_sc0 = fdiv float %fa, %ca
  %crop_sc = select i1 %ca_ok, float %crop_sc0, float 1.0

  %c0 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 2
  store ptr %sc, ptr %c0, align 8
  store ptr %power_ls, ptr %c1, align 8
  store float %crop_sc, ptr %c2, align 4

  %c3 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 4
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %count_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %count = load i32, ptr %count_p, align 4
  %ds = call float @pbrt_camera_diff_scale(i32 %count)
  %fixed = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %scale = select i1 %fixed, float 1.0, float %ds
  store float %scale, ptr %c3, align 4
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %c4)
  %t0 = call i64 @lml_time_monotonic_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @lightpath_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_monotonic_ns()

  call void @pbrt_light_sampler_free(ptr %power_ls)

  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %spp_ok = icmp sgt i32 %spp, 0
  %spp_eff = select i1 %spp_ok, i32 %spp, i32 1
  %sppf = sitofp i32 %spp_eff to float
  %inv_spp = fdiv float 1.0, %sppf
  call void @pbrt_film_scale_splats(ptr %film, float %inv_spp)

  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_lightpath(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_lightpath_film(ptr %sc)
  %ok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %ok
}
