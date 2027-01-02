; lib/integrators/bdpt.ll -- Bidirectional Path Tracing (BDPT) Integrator
; Matches pbrt-v4 BDPTIntegrator:
;   - Camera We / PDF_We / SampleWi for perspective, orthographic, spherical and realistic lenses
;   - Light SampleLe / PDF_Le for Point, Spot, Distant, DiffuseArea,
;     UniformInfinite, ImageInfinite, Projection, Goniometric, PortalImageInfinite
;   - TransportMode-aware BSDF evaluation & sampling (Importance ep^2 handling)
;   - Camera & Light subpath random walks, all (s, t) connection strategies,
;     exact Veach balance-heuristic MISWeight with delta handling & crop splatScale
;   - Thread-safe film splatting for t=1 strategies, generic sampler callbacks for MLT

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}
%struct.MediumProps = type { <4 x float>, <4 x float>, <4 x float>, float }
%struct.MajorantSeg = type { float, float, <4 x float>, i32 }
%struct.PbrtNanoVDBAccessor = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, i64, i64, i64 }
%struct.MajorantIter = type {
  i32, i32, float, float, <4 x float>, ptr,
  [3 x float], [3 x float], [3 x i32], [3 x i32], [3 x i32]
}
%struct.MedRayCache = type {
  i32, i32, float, float,
  <4 x float>, <4 x float>, <4 x float>, <4 x float>,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float
}
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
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

; Shared Phase 7 sample structs
; BDPTCameraWiSample: 0:Wi, 1:wi, 2:pdf, 3:p_raster, 4:p_lens, 5:n_lens, 6:pdf_dir
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float }

; LightLeSample: 0:L, 1:p, 2:d, 3:n, 4:pdf_pos, 5:pdf_dir, 6:has_normal, 7:valid, 8:p_err, 9:uv
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }

; BDPT subpath vertex: 0:type (0=Camera, 1=Light, 2=Surface, 3=Medium), 1:delta,
; 2:shutter time, 3:parallel orthographic screen area (zero for all other vertices),
; 4:beta, 5:pdf_fwd, 6:pdf_rev, 7:p, 8:p_err, 9:wo, 10:ng, 11:ns, 12:dpdu, 13:uv,
; 14:mat_id, 15:light_id (-2=escaped inf, -1=none, >=0=light idx),
; 16:is_on_surface, 17:is_inf_light, 18:regularize BSDF after a non-specular event,
; 19:triangle id, 20:UV and position differentials, or sampled rho in field 0
; when forcing a diffuse BSDF.
; 21,22:inside/outside medium ids (-1 for vacuum). Equal for non-transitions.
; 23:Henyey-Greenstein phase parameter for medium vertices.
%struct.VertexDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.BDPTVertex = type {
  i32, i32, float, float, <4 x float>, float, float,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec2f,
  i32, i32, i32, i32, i32, i32, %struct.VertexDiffs,
  i32, i32, float
}

%struct.TrowbridgeReitz = type { float, float }
%struct.PbrtPreparedBSDF = type {
  i32, i32, float, float,
  %struct.Frame, %struct.Vec3f,
  %struct.TrowbridgeReitz, %struct.TrowbridgeReitz,
  <4 x float>, <4 x float>, <4 x float>,
  ptr, float, %struct.Vec3f
}
declare i1 @pbrt_portal_accepts_first_scatter(ptr, %struct.Vec3f) nounwind memory(read)
declare i1 @pbrt_portal_contains_emission_line(ptr, %struct.Vec3f, %struct.Vec3f) nounwind memory(read)
declare %struct.Vec3f @pbrt_direct_light_origin(ptr captures(none), ptr captures(none), i32) nounwind memory(argmem: read)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i32, ptr)

%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.BDPTRenderCtx = type { ptr, ptr, i32, float, ptr, float, %struct.PbrtCamMinDiff }

declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.floor.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)

declare i64 @lml_time_monotonic_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_default_render_time_sec(float)
declare float @pbrt_cpu_acosf(float) memory(none)
declare float @pbrt_cpu_atan2f(float, float) memory(none)
declare float @pbrt_clampf(float, float, float) memory(none)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)

declare %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f)
declare %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f)
declare float @pbrt_cosine_hemisphere_pdf(float)
declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f)
declare %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f, float)
declare float @pbrt_uniform_cone_pdf(float)
declare float @pbrt_pc1d_sample(ptr, float, ptr, ptr)

declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_spectral_scale(ptr, i64, double)
declare i32 @pbrt_spec_is_black(<4 x float>)
declare <4 x float> @pbrt_fast_exp4(<4 x float>) nounwind memory(none)
declare float @pbrt_rng_uniform_f32(ptr captures(none)) nounwind memory(argmem: readwrite)
declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)
declare float @pbrt_sample_exponential(float, float) nounwind memory(none)
declare void @pbrt_medium_nvdb_accs_init(ptr, ptr, ptr)
declare void @pbrt_medium_iter_init_cached(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, i32)
declare %struct.MediumProps @pbrt_medium_sample_point_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)
declare { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f, float) nounwind memory(none)
declare i32 @pbrt_medium_event_mode(float, float, float, float) nounwind memory(none)
declare %struct.Vec3f @pbrt_ray_at(%struct.Vec3f, %struct.Vec3f, float) nounwind memory(none)
declare <4 x float> @pbrt_spec_clamp_zero(<4 x float>)
declare float @pbrt_spec_avg(<4 x float>)
declare void @pbrt_seed_medium_rng(ptr captures(none), float, float) nounwind memory(argmem: write)
declare %struct.Vec3f @pbrt_shadow_direction(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr) nounwind

declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare void @pbrt_si_inherit_medium(ptr, i32) nounwind
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare float @pbrt_tri_sample_area(ptr, i32, %struct.Vec2f, ptr, ptr)
declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)

declare <4 x float> @pbrt_image_infinite_le_uv(ptr captures(none), ptr captures(none), %struct.Vec2f, <4 x float>) nounwind memory(read)
declare <4 x float> @pbrt_image_illuminant(ptr captures(none), %struct.Vec3f, <4 x float>) nounwind memory(read)
declare float @pbrt_gonio_value(ptr, %struct.Vec3f) nounwind memory(read)
declare <4 x float> @pbrt_light_eval_illum4(ptr, %struct.Vec3f, <4 x float>) nounwind memory(read)
declare %struct.Vec3f @pbrt_eval_texture_rgb(ptr, i32, %struct.Vec3f, %struct.Vec2f)
declare float @pbrt_tr_roughness_to_alpha(float)
declare float @pbrt_image_get_channel(ptr, i32, i32, i32, i32)
declare i32 @pbrt_mat_is_pure_delta(ptr, i32, i32)
declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float) memory(read)
declare i1 @pbrt_path_prepare_surface(ptr, ptr, i1, i1)
declare i32 @pbrt_resolve_mix_material_diff(ptr, i32, i32, ptr, ptr, %struct.TextureDiffs)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(read, argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)
declare <4 x float> @pbrt_bsdf_f_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

declare %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f)
declare %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f)
declare %struct.Vec2f @pbrt_pc2d_sample(ptr, %struct.Vec2f, ptr)
declare float @pbrt_pc2d_pdf(ptr, %struct.Vec2f)

declare <4 x float> @pbrt_light_le(ptr, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_portal_sample(ptr, %struct.Vec3f, %struct.Vec2f, <4 x float>, i1) memory(read)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_hit(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_bdpt_sample_li_uv(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr, ptr, ptr)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f) memory(read)
declare float @pbrt_light_infinite_origin_pdf(ptr, %struct.Vec3f, %struct.Vec3f) memory(read)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare { i32, float } @pbrt_light_sampler_sample_remapped(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)

%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare %struct.CameraSample @pbrt_scene_camera_sample(ptr, ptr, ptr)
declare ptr @pbrt_camera_transform_at(ptr, float, ptr)
declare i1 @pbrt_force_diffuse_enabled(ptr) memory(argmem: read)
declare <4 x float> @pbrt_bsdf_rho_sample(ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, float, %struct.Vec2f)
declare void @pbrt_bsdf_diffuse_spectrum(ptr, <4 x float>)
declare i32 @pbrt_bsdf_refl_trans(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>)
declare i1 @pbrt_scene_jitter_disabled(ptr captures(none), i32) memory(argmem: read)
declare ptr @pbrt_film_sensor_lut(ptr)
declare <4 x double> @pbrt_film_accum_sample(<4 x double>, ptr captures(none), <4 x float>, %struct.SampledWavelengths, float, float, float) nounwind memory(read)
declare void @pbrt_film_alloc_splats(ptr)
declare void @pbrt_film_add_splat_f(ptr, %struct.Vec2f, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare %struct.Ray @pbrt_camera_generate_ray_pdf(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr, ptr)
declare void @pbrt_scene_init_sampler(ptr, ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)

; Field 10 already stores the geometric normal. Keep only the three
; derivative fields in each vertex, preserving the BDPT and MLT layout.
define internal %struct.TextureDiffs @vertex_texture_diffs(ptr captures(none) %v) nounwind memory(argmem: read) alwaysinline {
entry:
  %np = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 10
  %ng = load %struct.Vec3f, ptr %np, align 4
  %ptr = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 20
  %saved = load %struct.VertexDiffs, ptr %ptr, align 4
  %uv = extractvalue %struct.VertexDiffs %saved, 0
  %dx = extractvalue %struct.VertexDiffs %saved, 1
  %dy = extractvalue %struct.VertexDiffs %saved, 2
  %a = insertvalue %struct.TextureDiffs poison, <4 x float> %uv, 0
  %b = insertvalue %struct.TextureDiffs %a, %struct.Vec3f %dx, 1
  %c = insertvalue %struct.TextureDiffs %b, %struct.Vec3f %dy, 2
  %foot = insertvalue %struct.TextureDiffs %c, %struct.Vec3f %ng, 3
  ret %struct.TextureDiffs %foot
}

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal float @bdpt_compute_splat_scale(ptr captures(none) %sc, i1 %continuous) nounwind memory(read) alwaysinline {
entry:
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fw = load i32, ptr %film, align 4
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %x0_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %fh = load i32, ptr %fh_p, align 4
  %x0 = load i32, ptr %x0_p, align 4
  %y0 = load i32, ptr %y0_p, align 4
  %x1 = load i32, ptr %x1_p, align 4
  %y1 = load i32, ptr %y1_p, align 4
  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %fwf = sitofp i32 %fw to float
  %fhf = sitofp i32 %fh to float
  %fa = fmul float %fwf, %fhf
  br i1 %continuous, label %filter_area, label %pixel_area
filter_area:
  %bounds = call <4 x float> @pbrt_film_sample_bounds(ptr %film)
  %minx = extractelement <4 x float> %bounds, i32 0
  %miny = extractelement <4 x float> %bounds, i32 1
  %maxx = extractelement <4 x float> %bounds, i32 2
  %maxy = extractelement <4 x float> %bounds, i32 3
  %dx = fsub float %maxx, %minx
  %dy = fsub float %maxy, %miny
  %sample_area = fmul float %dx, %dy
  br label %scale
pixel_area:
  %w64 = sext i32 %cw to i64
  %h64 = sext i32 %ch to i64
  %n = mul i64 %w64, %h64
  %pixels = sitofp i64 %n to float
  br label %scale
scale:
  %ca = phi float [ %sample_area, %filter_area ], [ %pixels, %pixel_area ]
  %ca_ok = fcmp ogt float %ca, 0.0
  %ssc0 = fdiv float %fa, %ca
  %splat_sc = select i1 %ca_ok, float %ssc0, float 1.0
  ret float %splat_sc
}

; Veach shading-normal non-symmetry correction factor for TransportMode::Importance (D3-M1)
define internal float @bdpt_correct_shading_normal(%struct.Vec3f %ng, %struct.Vec3f %ns, %struct.Vec3f %wo, %struct.Vec3f %wi, i32 %mode) nounwind memory(none) {
entry:
  %is_imp = icmp ne i32 %mode, 0
  br i1 %is_imp, label %comp, label %ret1
ret1:
  ret float 1.0
comp:
  %wo_ns = call float @pbrt_abs_dot_normal(%struct.Vec3f %wo, %struct.Vec3f %ns)
  %wi_ng = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %ng)
  %wo_ng = call float @pbrt_abs_dot_normal(%struct.Vec3f %wo, %struct.Vec3f %ng)
  %wi_ns = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %ns)
  %den = fmul float %wo_ng, %wi_ns
  %bad = fcmp ule float %den, 0.0
  br i1 %bad, label %ret0, label %div_ok
div_ok:
  %num = fmul float %wo_ns, %wi_ng
  %q = fdiv float %num, %den
  %sq = fsub float %q, %q
  %fin = fcmp oeq float %sq, 0.0
  %r = select i1 %fin, float %q, float 0.0
  ret float %r
ret0:
  ret float 0.0
}

; ============================================================================
; 1. Shared Material & TransportMode Helpers (D3-H5, D3-M5)
; ============================================================================

define dso_local i32 @pbrt_mat_is_delta(ptr %mats, i32 %mat_id) nounwind memory(read) {
entry:
  %r = call i32 @pbrt_mat_is_pure_delta(ptr %mats, i32 2147483647, i32 %mat_id)
  ret i32 %r
}

; TransportMode-aware BSDF f(): mode=0 Radiance, mode=1 Importance (natively handled in bxdf.ll)
define dso_local <4 x float> @pbrt_bsdf_f_mode(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float %u, float %v, float 0.0)
  %r = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p0, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 %mode)
  ret <4 x float> %r
}

; TransportMode-aware BSDF Sample_f(): mode=0 Radiance, mode=1 Importance (natively handled in bxdf.ll)
define dso_local %struct.BSDFSample @pbrt_bsdf_sample_mode(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %uu = extractvalue %struct.Vec2f %uv, 0
  %vv = extractvalue %struct.Vec2f %uv, 1
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float %uu, float %vv, float 0.0)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p0, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode)
  ret %struct.BSDFSample %bs
}

; ============================================================================
; 2. Shared Camera Importance: We, PDF_We, SampleWi (Perspective, Ortho, Spherical, Realistic)
; ============================================================================

declare <4 x float> @pbrt_film_sample_bounds(ptr captures(none)) nounwind memory(argmem: read)

declare %struct.Vec3f @pbrt_perspective_raster_point(float, float, float, float, float, float, float, float, float, i32) nounwind memory(none)
declare %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr, %struct.Vec3f) nounwind memory(argmem: read)
declare float @pbrt_gamma(i32) nounwind memory(none)
declare float @llvm.ceil.f32(float)
declare float @llvm.copysign.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.minnum.f32(float, float)
declare i1 @llvm.is.fpclass.f32(float, i32 immarg)

; We, PDF_We and SampleWi share the same crop, lens and filter support.
%struct.CameraEvaluation = type { float, float, float, %struct.Vec2f }

define internal %struct.CameraEvaluation @camera_result(float %weight, float %pos, float %dir, float %x, float %y) nounwind memory(none) alwaysinline {
entry:
  %a = insertvalue %struct.CameraEvaluation poison, float %weight, 0
  %b = insertvalue %struct.CameraEvaluation %a, float %pos, 1
  %c = insertvalue %struct.CameraEvaluation %b, float %dir, 2
  %d = insertvalue %struct.CameraEvaluation %c, float %x, 3, 0
  %v = insertvalue %struct.CameraEvaluation %d, float %y, 3, 1
  ret %struct.CameraEvaluation %v
}

define internal i1 @camera_inside(<4 x float> %bounds, float %x, float %y) nounwind memory(none) alwaysinline {
entry:
  %lo = shufflevector <4 x float> %bounds, <4 x float> poison, <2 x i32> <i32 0, i32 1>
  %hi = shufflevector <4 x float> %bounds, <4 x float> poison, <2 x i32> <i32 2, i32 3>
  %p0 = insertelement <2 x float> poison, float %x, i32 0
  %p = insertelement <2 x float> %p0, float %y, i32 1
  %ge = fcmp oge <2 x float> %p, %lo
  %le = fcmp ole <2 x float> %p, %hi
  %both = and <2 x i1> %ge, %le
  %mask = bitcast <2 x i1> %both to i2
  %inside = icmp eq i2 %mask, -1
  ret i1 %inside
}

define internal float @camera_max_abs(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %xy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %m = call float @llvm.maxnum.f32(float %xy, float %az)
  ret float %m
}

define internal float @camera_origin_tolerance(%struct.Vec3f %o) nounwind memory(none) alwaysinline {
entry:
  %abs = call float @camera_max_abs(%struct.Vec3f %o)
  %s = call float @llvm.maxnum.f32(float %abs, float 1.0)
  %gamma = call float @pbrt_gamma(i32 32)
  %tol = fmul float %s, %gamma
  ret float %tol
}

define internal %struct.Vec3f @camera_divide(%struct.Vec3f %v, float %d) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %dx = fdiv float %x, %d
  %dy = fdiv float %y, %d
  %dz = fdiv float %z, %d
  %q = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dz)
  ret %struct.Vec3f %q
}

define internal %struct.Vec3f @camera_direction(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %len2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %v)
  %normal = call i1 @llvm.is.fpclass.f32(float %len2, i32 256)
  br i1 %normal, label %normalize, label %rescale
rescale:
  %m = call float @camera_max_abs(%struct.Vec3f %v)
  %nonzero = fcmp ogt float %m, 0.0
  br i1 %nonzero, label %divide, label %zero
divide:
  %q = call %struct.Vec3f @camera_divide(%struct.Vec3f %v, float %m)
  br label %normalize
normalize:
  %safe = phi %struct.Vec3f [ %v, %entry ], [ %q, %divide ]
  %d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %safe)
  ret %struct.Vec3f %d
zero:
  ret %struct.Vec3f zeroinitializer
}

define internal float @camera_lens_area(float %radius) nounwind memory(none) alwaysinline {
entry:
  %r2 = fmul float %radius, %radius
  %disk = fmul float %r2, f0x40490FDB
  %pinhole = fcmp oeq float %radius, 0.0
  %area = select i1 %pinhole, float 1.0, float %disk
  ret float %area
}

define internal %struct.CameraEvaluation @projective_eval(ptr %cam, ptr %frame, <4 x float> %bounds, %struct.Vec3f %ro, %struct.Vec3f %rd) nounwind {
entry:
  %inverse = getelementptr %struct.Transform, ptr %frame, i64 0, i32 1
  %kind = load i32, ptr %cam, align 4
  %perspective = icmp eq i32 %kind, 0
  %p_th = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 3
  %p_x0 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %p_x1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %p_y0 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %p_y1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %p_radius = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %p_focus = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 9
  %p_rx = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %p_ry = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %x0 = load float, ptr %p_x0, align 4
  %x1 = load float, ptr %p_x1, align 4
  %y0 = load float, ptr %p_y0, align 4
  %y1 = load float, ptr %p_y1, align 4
  %radius = load float, ptr %p_radius, align 4
  %focus = load float, ptr %p_focus, align 4
  %rx = load i32, ptr %p_rx, align 4
  %ry = load i32, ptr %p_ry, align 4
  %w = sitofp i32 %rx to float
  %h = sitofp i32 %ry to float
  %nh = fneg float %h
  %dx = fsub float %x1, %x0
  %dy = fsub float %y1, %y0
  %ix = fdiv float 1.0, %dx
  %iy = fdiv float 1.0, %dy
  %mx = fmul float %w, %ix
  %my = fmul float %nh, %iy
  %nx0 = fneg float %x0
  %ny1 = fneg float %y1
  %tx0 = fmul float %ix, %nx0
  %ty0 = fmul float %iy, %ny1
  %tx = fmul float %w, %tx0
  %ty = fmul float %nh, %ty0
  %dof = fcmp ogt float %radius, 0.0
  %aperture = call float @camera_lens_area(float %radius)
  %position = fdiv float 1.0, %aperture
  br i1 %perspective, label %pinhole, label %orthographic

pinhole:
  ; A cone through one raster corner can reject valid off-axis rays.
  %forward = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %frame, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %c = call float @pbrt_vec3_dot(%struct.Vec3f %rd, %struct.Vec3f %forward)
  %ahead = fcmp ogt float %c, 0.0
  %plane = select i1 %dof, float %focus, float 1.0
  %t = fdiv float %plane, %c
  %finite = call i1 @llvm.is.fpclass.f32(float %t, i32 504)
  %valid = and i1 %ahead, %finite
  br i1 %valid, label %project, label %fail
project:
  %step = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %t)
  %target = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step)
  %p = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr %inverse, %struct.Vec3f %target)
  %th = load float, ptr %p_th, align 4
  %lo = call %struct.Vec3f @pbrt_perspective_raster_point(float %th, float %x0, float %x1, float %y0, float %y1, float %w, float %h, float 0.0, float 0.0, i32 0)
  %hi = call %struct.Vec3f @pbrt_perspective_raster_point(float %th, float %x0, float %x1, float %y0, float %y1, float %w, float %h, float %w, float %h, i32 0)
  %loz = extractvalue %struct.Vec3f %lo, 2
  %hiz = extractvalue %struct.Vec3f %hi, 2
  %q0 = call %struct.Vec3f @camera_divide(%struct.Vec3f %lo, float %loz)
  %q1 = call %struct.Vec3f @camera_divide(%struct.Vec3f %hi, float %hiz)
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q1, %struct.Vec3f %q0)
  %width = extractvalue %struct.Vec3f %delta, 0
  %height = extractvalue %struct.Vec3f %delta, 1
  %signed = fmul float %width, %height
  %area = call float @llvm.fabs.f32(float %signed)
  %c2 = fmul float %c, %c
  %c3 = fmul float %c2, %c
  %c4 = fmul float %c2, %c2
  %jac = fmul float %area, %c3
  %pd = fdiv float 1.0, %jac
  %combined = fmul float %area, %aperture
  %den = fmul float %combined, %c4
  %we = fdiv float 1.0, %den
  %projection = fdiv float 1.0, %th
  %fx = fmul float %mx, %projection
  %fy = fmul float %my, %projection
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %x_f = fmul float %fx, %px
  %y_f = fmul float %fy, %py
  %x_t = fmul float %tx, %pz
  %y_t = fmul float %ty, %pz
  %x_sum = fadd float %x_f, %x_t
  %y_sum = fadd float %y_f, %y_t
  %prx = fdiv float %x_sum, %pz
  %pry = fdiv float %y_sum, %pz
  br label %check

orthographic:
  ; EvaluateRay applies the inverse matrix as a forward transform.
  %o = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %inverse, %struct.Vec3f %ro)
  %v = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inverse, %struct.Vec3f %rd)
  %d = call %struct.Vec3f @camera_direction(%struct.Vec3f %v)
  %dz = extractvalue %struct.Vec3f %d, 2
  %tol = call float @camera_origin_tolerance(%struct.Vec3f %ro)
  %oz = extractvalue %struct.Vec3f %o, 2
  %az = call float @llvm.fabs.f32(float %oz)
  %on_lens = fcmp ole float %az, %tol
  %signed_o = fmul float %dx, %dy
  %area_o = call float @llvm.fabs.f32(float %signed_o)
  %positive = fcmp ogt float %area_o, 0.0
  %valid_o = and i1 %on_lens, %positive
  br i1 %valid_o, label %choose, label %fail
choose:
  br i1 %dof, label %finite_lens, label %parallel
parallel:
  %direction = fcmp ogt float %dz, 0.0
  %vx = extractvalue %struct.Vec3f %d, 0
  %vy = extractvalue %struct.Vec3f %d, 1
  %ax = call float @llvm.fabs.f32(float %vx)
  %ay = call float @llvm.fabs.f32(float %vy)
  %off = call float @llvm.maxnum.f32(float %ax, float %ay)
  %eps = call float @pbrt_gamma(i32 32)
  %axial = fcmp ole float %off, %eps
  %aligned = and i1 %direction, %axial
  %parallel_pdf = fdiv float 1.0, %area_o
  br i1 %aligned, label %raster, label %fail
finite_lens:
  %side = fmul float %dz, %focus
  %correct = fcmp ogt float %side, 0.0
  %ox = extractvalue %struct.Vec3f %o, 0
  %oy = extractvalue %struct.Vec3f %o, 1
  %x2 = fmul float %ox, %ox
  %y2 = fmul float %oy, %oy
  %d2 = fadd float %x2, %y2
  %limit = fadd float %radius, %tol
  %limit2 = fmul float %limit, %limit
  %inside_disk = fcmp ole float %d2, %limit2
  %passes = and i1 %correct, %inside_disk
  %dist = fsub float %focus, %oz
  %to_focus = fdiv float %dist, %dz
  %usable = call i1 @llvm.is.fpclass.f32(float %to_focus, i32 504)
  %focus_ok = and i1 %passes, %usable
  br i1 %focus_ok, label %focus_plane, label %fail
focus_plane:
  %travel = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d, float %to_focus)
  %point = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %o, %struct.Vec3f %travel)
  %cosine = call float @llvm.fabs.f32(float %dz)
  %f = fdiv float %focus, %cosine
  %f_sq = fmul float %f, %f
  %jac_o = fmul float %area_o, %cosine
  %pd_o = fdiv float %f_sq, %jac_o
  %combined_o = fmul float %position, %pd_o
  %we_o = fdiv float %combined_o, %cosine
  br label %raster
raster:
  %q = phi %struct.Vec3f [ %o, %parallel ], [ %point, %focus_plane ]
  %po = phi float [ %parallel_pdf, %parallel ], [ %position, %focus_plane ]
  %do = phi float [ 1.0, %parallel ], [ %pd_o, %focus_plane ]
  %wo = phi float [ %parallel_pdf, %parallel ], [ %we_o, %focus_plane ]
  %qx = extractvalue %struct.Vec3f %q, 0
  %qy = extractvalue %struct.Vec3f %q, 1
  %sx = fmul float %mx, %qx
  %sy = fmul float %my, %qy
  %orx = fadd float %sx, %tx
  %ory = fadd float %sy, %ty
  br label %check
check:
  %x = phi float [ %prx, %project ], [ %orx, %raster ]
  %y = phi float [ %pry, %project ], [ %ory, %raster ]
  %pos = phi float [ %position, %project ], [ %po, %raster ]
  %dir = phi float [ %pd, %project ], [ %do, %raster ]
  %weight = phi float [ %we, %project ], [ %wo, %raster ]
  %inside = call i1 @camera_inside(<4 x float> %bounds, float %x, float %y)
  %w_ok = call i1 @llvm.is.fpclass.f32(float %weight, i32 384)
  %d_ok = call i1 @llvm.is.fpclass.f32(float %dir, i32 384)
  %pdf_ok = and i1 %w_ok, %d_ok
  %ok = and i1 %inside, %pdf_ok
  %weight_v = select i1 %ok, float %weight, float 0.0
  %pos_v = select i1 %ok, float %pos, float 0.0
  %dir_v = select i1 %ok, float %dir, float 0.0
  %result = call %struct.CameraEvaluation @camera_result(float %weight_v, float %pos_v, float %dir_v, float %x, float %y)
  ret %struct.CameraEvaluation %result
fail:
  ret %struct.CameraEvaluation zeroinitializer
}

; Enumerate up to four families of periodic raster preimages. The number of
; members per family is unbounded, so even a one-pixel wide filter is exact.
define internal %struct.CameraEvaluation @spherical_raster(float %x, float %y, float %w, float %h, <4 x float> %bounds, i1 %latlong, float %u, float %pdf) nounwind {
entry:
  %families = alloca [4 x <4 x float>], align 32
  %xmin = extractelement <4 x float> %bounds, i32 0
  %ymin = extractelement <4 x float> %bounds, i32 1
  %xmax = extractelement <4 x float> %bounds, i32 2
  %ymax = extractelement <4 x float> %bounds, i32 3
  %left = fneg float %xmin
  %top = fneg float %ymin
  %right = fsub float %xmax, %w
  %bottom = fsub float %ymax, %h
  %dx = call float @llvm.maxnum.f32(float %left, float %right)
  %dy = call float @llvm.maxnum.f32(float %top, float %bottom)
  %w_end = fsub float %w, %dx
  %h_end = fsub float %h, %dy
  %x0 = fcmp ogt float %x, %dx
  %x1 = fcmp olt float %x, %w_end
  %y0 = fcmp ogt float %y, %dy
  %y1 = fcmp olt float %y, %h_end
  %inner_x = and i1 %x0, %x1
  %inner_y = and i1 %y0, %y1
  %no_x = fcmp ole float %dx, 0.0
  %no_y = fcmp ole float %dy, 0.0
  %single_x = or i1 %no_x, %inner_x
  %single_y = or i1 %no_y, %inner_y
  %one = and i1 %single_x, %single_y
  %inside = call i1 @camera_inside(<4 x float> %bounds, float %x, float %y)
  %direct = and i1 %inside, %one
  br i1 %direct, label %single, label %periods
single:
  %unique = call %struct.CameraEvaluation @camera_result(float %pdf, float 1.0, float %pdf, float %x, float %y)
  ret %struct.CameraEvaluation %unique
periods:
  %half = fmul float %w, 0.5
  %double = fmul float %w, 2.0
  %xp = select i1 %latlong, float %w, float %double
  %yp = fmul float %h, 2.0
  %n = select i1 %latlong, i32 2, i32 4
  %nx = fneg float %x
  %ny = fneg float %y
  %flip_x = fsub float %w, %x
  %flip_y = fsub float %h, %y
  %phase = fadd float %x, %half
  %a1 = select i1 %latlong, float %phase, float %nx
  %b1 = select i1 %latlong, float %ny, float %flip_y
  %a3 = fadd float %x, %w
  %b3 = fadd float %y, %h
  br label %enumerate
enumerate:
  %i = phi i32 [ 0, %periods ], [ %i_next, %save ]
  %total = phi float [ 0.0, %periods ], [ %sum, %save ]
  %first = icmp eq i32 %i, 0
  %second = icmp eq i32 %i, 1
  %third = icmp eq i32 %i, 2
  %a23 = select i1 %third, float %flip_x, float %a3
  %b23 = select i1 %third, float %ny, float %b3
  %a123 = select i1 %second, float %a1, float %a23
  %b123 = select i1 %second, float %b1, float %b23
  %a = select i1 %first, float %x, float %a123
  %b = select i1 %first, float %y, float %b123
  %x_dist = fsub float %xmin, %a
  %y_dist = fsub float %ymin, %b
  %x_periods = fdiv float %x_dist, %xp
  %y_periods = fdiv float %y_dist, %yp
  %xtile = call float @llvm.ceil.f32(float %x_periods)
  %ytile = call float @llvm.ceil.f32(float %y_periods)
  %move_x = fmul float %xp, %xtile
  %move_y = fmul float %yp, %ytile
  %qx = fadd float %a, %move_x
  %qy = fadd float %b, %move_y
  %extent_x = fsub float %xmax, %qx
  %extent_y = fsub float %ymax, %qy
  %tiles_x = fdiv float %extent_x, %xp
  %tiles_y = fdiv float %extent_y, %yp
  %last_x = call float @llvm.floor.f32(float %tiles_x)
  %last_y = call float @llvm.floor.f32(float %tiles_y)
  %cols = fadd float %last_x, 1.0
  %rows = fadd float %last_y, 1.0
  %num = fmul float %cols, %rows
  br label %deduplicate
deduplicate:
  %j = phi i32 [ 0, %enumerate ], [ %j_next, %compare ]
  %done = icmp eq i32 %j, %i
  br i1 %done, label %save, label %compare
compare:
  %prior = getelementptr [4 x <4 x float>], ptr %families, i64 0, i32 %j
  %seen = load <4 x float>, ptr %prior, align 16
  %prev_x = extractelement <4 x float> %seen, i32 0
  %prev_y = extractelement <4 x float> %seen, i32 1
  %same_x = fcmp oeq float %prev_x, %qx
  %same_y = fcmp oeq float %prev_y, %qy
  %duplicate = and i1 %same_x, %same_y
  %j_next = add i32 %j, 1
  br i1 %duplicate, label %save, label %deduplicate
save:
  %count = phi float [ %num, %deduplicate ], [ 0.0, %compare ]
  %g0 = insertelement <4 x float> poison, float %qx, i32 0
  %g1 = insertelement <4 x float> %g0, float %qy, i32 1
  %g2 = insertelement <4 x float> %g1, float %cols, i32 2
  %g = insertelement <4 x float> %g2, float %count, i32 3
  %slot = getelementptr [4 x <4 x float>], ptr %families, i64 0, i32 %i
  store <4 x float> %g, ptr %slot, align 16
  %sum = fadd float %total, %count
  %i_next = add i32 %i, 1
  %more = icmp ult i32 %i_next, %n
  br i1 %more, label %enumerate, label %choose
choose:
  %density = fmul float %sum, %pdf
  %valid = call i1 @llvm.is.fpclass.f32(float %density, i32 384)
  %scaled = fmul float %u, %sum
  %idx = call float @llvm.floor.f32(float %scaled)
  %last = fsub float %sum, 1.0
  %index = call float @llvm.minnum.f32(float %idx, float %last)
  br i1 %valid, label %find, label %fail
find:
  %k = phi i32 [ 0, %choose ], [ %k_next, %advance ]
  %remaining = phi float [ %index, %choose ], [ %leftover, %advance ]
  %ptr = getelementptr [4 x <4 x float>], ptr %families, i64 0, i32 %k
  %family = load <4 x float>, ptr %ptr, align 16
  %size = extractelement <4 x float> %family, i32 3
  %found = fcmp olt float %remaining, %size
  br i1 %found, label %emit, label %advance
advance:
  %leftover = fsub float %remaining, %size
  %k_next = add i32 %k, 1
  %again = icmp ult i32 %k_next, %n
  br i1 %again, label %find, label %fail
emit:
  %ox = extractelement <4 x float> %family, i32 0
  %oy = extractelement <4 x float> %family, i32 1
  %width = extractelement <4 x float> %family, i32 2
  %r = fdiv float %remaining, %width
  %row = call float @llvm.floor.f32(float %r)
  %base = fmul float %row, %width
  %col = fsub float %remaining, %base
  %ox_add = fmul float %col, %xp
  %oy_add = fmul float %row, %yp
  %rx = fadd float %ox, %ox_add
  %ry = fadd float %oy, %oy_add
  %result = call %struct.CameraEvaluation @camera_result(float %density, float 1.0, float %density, float %rx, float %ry)
  ret %struct.CameraEvaluation %result
fail:
  ret %struct.CameraEvaluation zeroinitializer
}

define internal %struct.CameraEvaluation @spherical_eval(ptr %cam, ptr %frame, <4 x float> %bounds, %struct.Vec3f %ro, %struct.Vec3f %rd, float %u) nounwind {
entry:
  %inverse = getelementptr %struct.Transform, ptr %frame, i64 0, i32 1
  %o = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %inverse, %struct.Vec3f %ro)
  %tol = call float @camera_origin_tolerance(%struct.Vec3f %ro)
  %error = call float @camera_max_abs(%struct.Vec3f %o)
  %on_lens = fcmp ole float %error, %tol
  br i1 %on_lens, label %direction, label %fail
direction:
  %v = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inverse, %struct.Vec3f %rd)
  %d = call %struct.Vec3f @camera_direction(%struct.Vec3f %v)
  %len2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  %valid = fcmp ogt float %len2, 0.0
  br i1 %valid, label %mapping, label %fail
mapping:
  ; Undo the camera's y/z swap. Compute sin(theta) without cancellation.
  %vx = extractvalue %struct.Vec3f %d, 0
  %vy = extractvalue %struct.Vec3f %d, 2
  %vz = extractvalue %struct.Vec3f %d, 1
  %x = call float @llvm.fabs.f32(float %vx)
  %y = call float @llvm.fabs.f32(float %vy)
  %hi = call float @llvm.maxnum.f32(float %x, float %y)
  %lo = call float @llvm.minnum.f32(float %x, float %y)
  %pole = fcmp oeq float %hi, 0.0
  %safe = select i1 %pole, float 1.0, float %hi
  %ratio = fdiv float %lo, %safe
  %sq = fmul float %ratio, %ratio
  %plus = fadd float 1.0, %sq
  %root = call float @llvm.sqrt.f32(float %plus)
  %st = fmul float %hi, %root
  %fov_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 2
  %fov = load float, ptr %fov_p, align 4
  %latlong = fcmp olt float %fov, 0.0
  br i1 %latlong, label %rect_check, label %equal_area
rect_check:
  br i1 %pole, label %fail, label %rectangular
rectangular:
  %phi0 = call float @pbrt_cpu_atan2f(float %vy, float %vx)
  %negative = fcmp olt float %phi0, 0.0
  %shifted = fadd float %phi0, f0x40C90FDB
  %phi = select i1 %negative, float %shifted, float %phi0
  %theta = call float @pbrt_cpu_atan2f(float %st, float %vz)
  %rx = fdiv float %phi, f0x40C90FDB
  %ry = fdiv float %theta, f0x40490FDB
  %pi2 = fmul float f0x40490FDB, f0x40490FDB
  %twice = fmul float 2.0, %pi2
  %jac = fmul float %twice, %st
  %rpdf = fdiv float 1.0, %jac
  br label %raster
equal_area:
  %z = call float @llvm.fabs.f32(float %vz)
  %zp = fadd float 1.0, %z
  %den = call float @llvm.sqrt.f32(float %zp)
  %r0 = fdiv float %st, %den
  %r = call float @llvm.minnum.f32(float 1.0, float %r0)
  %angle = call float @pbrt_cpu_atan2f(float %y, float %x)
  %inv = fdiv float 2.0, f0x40490FDB
  %k = fmul float %r, %inv
  %v0 = fmul float %k, %angle
  %b0 = select i1 %pole, float 0.0, float %v0
  %a0 = fsub float %r, %b0
  %south = fcmp olt float %vz, 0.0
  %a1 = fsub float 1.0, %b0
  %b1 = fsub float 1.0, %a0
  %a = select i1 %south, float %a1, float %a0
  %b = select i1 %south, float %b1, float %b0
  %a_signed = call float @llvm.copysign.f32(float %a, float %vx)
  %b_signed = call float @llvm.copysign.f32(float %b, float %vy)
  %ax = fadd float 1.0, %a_signed
  %by = fadd float 1.0, %b_signed
  %ex = fmul float %ax, 0.5
  %ey = fmul float %by, 0.5
  br label %raster
raster:
  %ux = phi float [ %rx, %rectangular ], [ %ex, %equal_area ]
  %uy = phi float [ %ry, %rectangular ], [ %ey, %equal_area ]
  %pdf = phi float [ %rpdf, %rectangular ], [ f0x3DA2F983, %equal_area ]
  %wptr = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %hptr = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %iw = load i32, ptr %wptr, align 4
  %ih = load i32, ptr %hptr, align 4
  %w = sitofp i32 %iw to float
  %h = sitofp i32 %ih to float
  %px = fmul float %ux, %w
  %py = fmul float %uy, %h
  %pdf_ok = call i1 @llvm.is.fpclass.f32(float %pdf, i32 384)
  br i1 %pdf_ok, label %support, label %fail
support:
  %result = call %struct.CameraEvaluation @spherical_raster(float %px, float %py, float %w, float %h, <4 x float> %bounds, i1 %latlong, float %u, float %pdf)
  ret %struct.CameraEvaluation %result
fail:
  ret %struct.CameraEvaluation zeroinitializer
}

declare %struct.CameraEvaluation @pbrt_realistic_camera_eval(ptr, <4 x float>, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_realistic_camera_sample_wi(ptr, ptr, <4 x float>, %struct.Vec3f, %struct.Vec2f, ptr)

define internal %struct.CameraEvaluation @camera_eval(ptr %cam, ptr %film, ptr %frame, %struct.Vec3f %ro, %struct.Vec3f %rd, float %u) nounwind {
entry:
  %cam_ok = icmp ne ptr %cam, null
  %film_ok = icmp ne ptr %film, null
  %valid = and i1 %cam_ok, %film_ok
  br i1 %valid, label %choose, label %fail
choose:
  %bounds = call <4 x float> @pbrt_film_sample_bounds(ptr %film)
  %kind = load i32, ptr %cam, align 4
  switch i32 %kind, label %realistic [
    i32 0, label %projective
    i32 1, label %projective
    i32 2, label %spherical
  ]
realistic:
  %inverse = getelementptr inbounds %struct.Transform, ptr %frame, i64 0, i32 1
  %origin = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %inverse, %struct.Vec3f %ro)
  %local = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inverse, %struct.Vec3f %rd)
  %w = call %struct.Vec3f @camera_direction(%struct.Vec3f %local)
  %tol = call float @camera_origin_tolerance(%struct.Vec3f %ro)
  %v = call %struct.CameraEvaluation @pbrt_realistic_camera_eval(ptr %cam, <4 x float> %bounds, %struct.Vec3f %origin, %struct.Vec3f %w, float %tol)
  ret %struct.CameraEvaluation %v
projective:
  %p = call %struct.CameraEvaluation @projective_eval(ptr %cam, ptr %frame, <4 x float> %bounds, %struct.Vec3f %ro, %struct.Vec3f %rd)
  ret %struct.CameraEvaluation %p
spherical:
  %s = call %struct.CameraEvaluation @spherical_eval(ptr %cam, ptr %frame, <4 x float> %bounds, %struct.Vec3f %ro, %struct.Vec3f %rd, float %u)
  ret %struct.CameraEvaluation %s
fail:
  ret %struct.CameraEvaluation zeroinitializer
}

define dso_local float @pbrt_bdpt_camera_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_praster) nounwind {
entry:
  %result = call float @pbrt_bdpt_camera_we_time(ptr %cam, ptr %film, float 0.0, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_praster)
  ret float %result
}

define dso_local float @pbrt_bdpt_camera_we_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_praster) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %frame = call ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch)
  %v = call %struct.CameraEvaluation @camera_eval(ptr %cam, ptr %film, ptr %frame, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.0)
  %record = icmp ne ptr %out_praster, null
  br i1 %record, label %raster, label %done
raster:
  %p = extractvalue %struct.CameraEvaluation %v, 3
  store %struct.Vec2f %p, ptr %out_praster, align 4
  br label %done
done:
  %weight = extractvalue %struct.CameraEvaluation %v, 0
  ret float %weight
}

define dso_local void @pbrt_bdpt_camera_pdf_we(ptr %cam, ptr %film, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_pdf_pos, ptr %out_pdf_dir) nounwind {
entry:
  call void @pbrt_bdpt_camera_pdf_we_time(ptr %cam, ptr %film, float 0.0, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_pdf_pos, ptr %out_pdf_dir)
  ret void
}

define dso_local void @pbrt_bdpt_camera_pdf_we_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_pdf_pos, ptr %out_pdf_dir) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %frame = call ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch)
  %v = call %struct.CameraEvaluation @camera_eval(ptr %cam, ptr %film, ptr %frame, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.0)
  %pos = extractvalue %struct.CameraEvaluation %v, 1
  %dir = extractvalue %struct.CameraEvaluation %v, 2
  store float %pos, ptr %out_pdf_pos, align 4
  store float %dir, ptr %out_pdf_dir, align 4
  ret void
}

define dso_local i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, ptr %film, %struct.Vec3f %ref_p, %struct.Vec2f %u, ptr %out_sample) nounwind {
entry:
  %result = call i32 @pbrt_bdpt_camera_sample_wi_time(ptr %cam, ptr %film, float 0.0, %struct.Vec3f %ref_p, %struct.Vec2f %u, ptr %out_sample)
  ret i32 %result
}

define dso_local i32 @pbrt_bdpt_camera_sample_wi_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %ref_p, %struct.Vec2f %u, ptr %out_sample) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %cam_ok = icmp ne ptr %cam, null
  %film_ok = icmp ne ptr %film, null
  %valid = and i1 %cam_ok, %film_ok
  br i1 %valid, label %camera, label %fail
camera:
  %frame = call ptr @pbrt_camera_transform_at(ptr %cam, float %time, ptr %scratch)
  %inverse = getelementptr %struct.Transform, ptr %frame, i64 0, i32 1
  %radius_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %focus_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 9
  %radius = load float, ptr %radius_p, align 4
  %kind = load i32, ptr %cam, align 4
  %forward = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %frame, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %ortho = icmp eq i32 %kind, 1
  %pinhole = fcmp ole float %radius, 0.0
  %parallel = and i1 %ortho, %pinhole
  br i1 %parallel, label %axis, label %other
axis:
  %p = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr %inverse, %struct.Vec3f %ref_p)
  %z = extractvalue %struct.Vec3f %p, 2
  %ahead = fcmp ogt float %z, 0.0
  br i1 %ahead, label %project, label %fail
project:
  %q = insertvalue %struct.Vec3f %p, float 0.0, 2
  %axis_lens = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %q)
  %axis_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %forward)
  %axis_wi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %axis_n)
  br label %eval
other:
  switch i32 %kind, label %realistic [
    i32 0, label %disk
    i32 1, label %disk
    i32 2, label %distance
  ]
realistic:
  %bounds = call <4 x float> @pbrt_film_sample_bounds(ptr %film)
  %cap_result = call i32 @pbrt_realistic_camera_sample_wi(ptr %cam, ptr %frame, <4 x float> %bounds, %struct.Vec3f %ref_p, %struct.Vec2f %u, ptr %out_sample)
  ret i32 %cap_result
disk:
  %dsk = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u)
  %x = extractvalue %struct.Vec2f %dsk, 0
  %y = extractvalue %struct.Vec2f %dsk, 1
  %lx = fmul float %x, %radius
  %ly = fmul float %y, %radius
  %disk_point = call %struct.Vec3f @pbrt_vec3_make(float %lx, float %ly, float 0.0)
  %focus = load float, ptr %focus_p, align 4
  %backwards = fcmp olt float %focus, 0.0
  %reverse = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %forward)
  %facing = select i1 %backwards, %struct.Vec3f %reverse, %struct.Vec3f %forward
  %disk_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %facing)
  %plane_n = select i1 %ortho, %struct.Vec3f %disk_n, %struct.Vec3f %forward
  br label %distance
distance:
  %local = phi %struct.Vec3f [ %disk_point, %disk ], [ zeroinitializer, %other ]
  %normal = phi %struct.Vec3f [ %plane_n, %disk ], [ %forward, %other ]
  %lens = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %frame, %struct.Vec3f %local)
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %lens, %struct.Vec3f %ref_p)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %delta)
  %usable = call i1 @llvm.is.fpclass.f32(float %d2, i32 384)
  br i1 %usable, label %direction, label %fail
direction:
  %d = call float @llvm.sqrt.f32(float %d2)
  %wi = call %struct.Vec3f @camera_divide(%struct.Vec3f %delta, float %d)
  %rev = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi)
  switch i32 %kind, label %spherical [
    i32 0, label %perspective
    i32 1, label %orthographic
  ]
perspective:
  %abs_cos = call float @pbrt_abs_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %normal)
  %area = call float @camera_lens_area(float %radius)
  %den = fmul float %abs_cos, %area
  %dd = fmul float %d, %d
  %perspective_pdf = fdiv float %dd, %den
  br label %check
orthographic:
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %normal)
  %cos = fneg float %dot
  %factor = fmul float %cos, f0x40490FDB
  %r2 = fmul float %radius, %radius
  %disk_den = fmul float %factor, %r2
  %orthographic_pdf = fdiv float %d2, %disk_den
  br label %check
spherical:
  br label %check
check:
  %pdf = phi float [ %perspective_pdf, %perspective ], [ %orthographic_pdf, %orthographic ], [ %d2, %spherical ]
  %n = phi %struct.Vec3f [ %normal, %perspective ], [ %normal, %orthographic ], [ %rev, %spherical ]
  %positive = call i1 @llvm.is.fpclass.f32(float %pdf, i32 384)
  br i1 %positive, label %eval, label %fail
eval:
  %p_lens = phi %struct.Vec3f [ %axis_lens, %project ], [ %lens, %check ]
  %n_lens = phi %struct.Vec3f [ %axis_n, %project ], [ %n, %check ]
  %dir = phi %struct.Vec3f [ %axis_n, %project ], [ %rev, %check ]
  %sampled_wi = phi %struct.Vec3f [ %axis_wi, %project ], [ %wi, %check ]
  %sampled_pdf = phi float [ 1.0, %project ], [ %pdf, %check ]
  %sample = extractvalue %struct.Vec2f %u, 0
  %v = call %struct.CameraEvaluation @camera_eval(ptr %cam, ptr %film, ptr %frame, %struct.Vec3f %p_lens, %struct.Vec3f %dir, float %sample)
  %weight = extractvalue %struct.CameraEvaluation %v, 0
  %supported = fcmp ogt float %weight, 0.0
  br i1 %supported, label %emit, label %fail
emit:
  %pdf_dir = extractvalue %struct.CameraEvaluation %v, 2
  %raster = extractvalue %struct.CameraEvaluation %v, 3
  %a = insertvalue %struct.BDPTCameraWiSample poison, float %weight, 0
  %b = insertvalue %struct.BDPTCameraWiSample %a, %struct.Vec3f %sampled_wi, 1
  %c = insertvalue %struct.BDPTCameraWiSample %b, float %sampled_pdf, 2
  %e = insertvalue %struct.BDPTCameraWiSample %c, %struct.Vec2f %raster, 3
  %f = insertvalue %struct.BDPTCameraWiSample %e, %struct.Vec3f %p_lens, 4
  %g = insertvalue %struct.BDPTCameraWiSample %f, %struct.Vec3f %n_lens, 5
  %result = insertvalue %struct.BDPTCameraWiSample %g, float %pdf_dir, 6
  store %struct.BDPTCameraWiSample %result, ptr %out_sample, align 4
  ret i32 1
fail:
  ret i32 0
}

; ============================================================================
; 3. Shared Light Emission: SampleLe, PDF_Le, Classification
; ============================================================================

define dso_local i32 @pbrt_light_is_delta(ptr %light) nounwind memory(read) {
entry:
  %kp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  ; Constant zero-alpha area emitters remain usable for illumination, but
  ; v4 classifies them as delta-position lights for camera visibility and MIS.
  %area = icmp eq i32 %k, 3
  br i1 %area, label %alpha, label %ordinary
alpha:
  %flags_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %flags = load i32, ptr %flags_p, align 4
  %shift = lshr i32 %flags, 1
  %hidden = and i32 %shift, 1
  ret i32 %hidden
ordinary:
  %k0 = icmp eq i32 %k, 0 ; Point
  %k1 = icmp eq i32 %k, 1 ; Spot
  %k2 = icmp eq i32 %k, 2 ; Distant
  %k6 = icmp eq i32 %k, 6 ; Projection
  %k7 = icmp eq i32 %k, 7 ; Goniometric
  %a = or i1 %k0, %k1
  %b = or i1 %k2, %k6
  %c = or i1 %a, %b
  %d = or i1 %c, %k7
  %r = zext i1 %d to i32
  ret i32 %r
}

define dso_local i32 @pbrt_light_is_infinite(ptr %light) nounwind memory(read) {
entry:
  %kp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %k2 = icmp eq i32 %k, 2 ; Distant
  %k4 = icmp eq i32 %k, 4 ; UniformInfinite
  %k5 = icmp eq i32 %k, 5 ; ImageInfinite
  %k8 = icmp eq i32 %k, 8 ; PortalImageInfinite
  %a = or i1 %k2, %k4
  %b = or i1 %k5, %k8
  %c = or i1 %a, %b
  %r = zext i1 %c to i32
  ret i32 %r
}

declare <4 x float> @pbrt_image_le_uv(ptr, ptr, i1, float, %struct.Vec2f, <4 x float>) nounwind memory(read)
declare %struct.Vec2f @pbrt_projection_screen(%struct.Vec2f, float) nounwind memory(none)
declare %struct.Vec2f @pbrt_projection_offset(%struct.Vec2f, float) nounwind memory(none)
declare %struct.Vec2f @pbrt_projection_uv(%struct.Vec3f, float, float) nounwind memory(none)
declare %struct.Vec3f @pbrt_projection_ray(%struct.Vec2f, float) nounwind memory(none)
declare float @pbrt_projection_pdf(float, float, float, float) nounwind memory(none)

declare float @pbrt_area_pdf(ptr, %struct.Vec2f) nounwind memory(read)
declare float @pbrt_sample_area_pdf(ptr, ptr, %struct.Vec2f, float, ptr, ptr, ptr captures(none), ptr captures(none)) nounwind

declare float @pbrt_spot_falloff(float, float, float) nounwind memory(none)
declare %struct.Vec3f @pbrt_uniform_direction(float, float) nounwind memory(none)
declare float @lml_next_float_down(float) nounwind memory(none)
declare void @pbrt_mat4_apply_ray_tmax(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr)

define internal float @spot_smooth_pdf(float %x, float %a, float %b) nounwind memory(none) {
entry:
  %below = fcmp ult float %x, %a
  %above = fcmp ugt float %x, %b
  %outside = or i1 %below, %above
  %empty = fcmp uge float %a, %b
  %skip = or i1 %outside, %empty
  br i1 %skip, label %zero, label %eval
zero:
  ret float 0.0
eval:
  %span = fsub float %b, %a
  %scale = fdiv float 2.0, %span
  %fall = call float @pbrt_spot_falloff(float %x, float %a, float %b)
  %pdf = fmul float %scale, %fall
  ret float %pdf
}

; Invert the normalized smoothstep CDF in cosine space. As in the CPU's
; NewtonBisection, test the reduced bracket before taking the next step.
define internal float @spot_sample_smoothstep(float %u, float %a, float %b) nounwind memory(none) {
entry:
  %span = fsub float %b, %a
  %small = fcmp olt float %u, f0x358637BD
  %empty = fcmp ule float %span, 0.0
  %at_a = or i1 %small, %empty
  br i1 %at_a, label %start, label %chk_b
start:
  ret float %a
chk_b:
  %remainder = fsub float 1.0, %u
  %at_b = fcmp olt float %remainder, f0x358637BD
  br i1 %at_b, label %end, label %init
end:
  ret float %b
init:
  %offset = fmul float %span, %u
  %guess = fadd float %a, %offset
  br label %loop
loop:
  %i = phi i32 [ 0, %init ], [ %next, %step ]
  %lo = phi float [ %a, %init ], [ %new_lo, %step ]
  %hi = phi float [ %b, %init ], [ %new_hi, %step ]
  %candidate = phi float [ %guess, %init ], [ %newton, %step ]
  %above = fcmp ogt float %candidate, %lo
  %below = fcmp olt float %candidate, %hi
  %inside = and i1 %above, %below
  %sum = fadd float %lo, %hi
  %mid = fmul float 0.5, %sum
  %x = select i1 %inside, float %candidate, float %mid
  %d = fsub float %x, %a
  %t = fdiv float %d, %span
  %t2 = fmul float %t, %t
  %t3 = fmul float %t2, %t
  %t4 = fmul float %t2, %t2
  %dbl = fmul float 2.0, %t3
  %cdf = fsub float %dbl, %t4
  %f = fsub float %cdf, %u
  %negative = fcmp olt float %f, 0.0
  %new_lo = select i1 %negative, float %x, float %lo
  %new_hi = select i1 %negative, float %hi, float %x
  %width = fsub float %new_hi, %new_lo
  %narrow = fcmp olt float %width, f0x358637BD
  %err = call float @llvm.fabs.f32(float %f)
  %root = fcmp olt float %err, f0x358637BD
  %done = or i1 %narrow, %root
  %next = add nuw i32 %i, 1
  %limit = icmp eq i32 %next, 64
  %stop = or i1 %done, %limit
  br i1 %stop, label %found, label %step
step:
  %dydx = call float @spot_smooth_pdf(float %x, float %a, float %b)
  %dx = fdiv float %f, %dydx
  %newton = fsub float %x, %dx
  br label %loop
found:
  ret float %x
}

; SampleDiscrete({1 - b, (b - a) / 2}, u2.x) selects the bright cone or
; its falloff. Keep the optional second dimension independent of u1.
define internal %struct.Vec3f @spot_direction(%struct.Vec2f %u1, %struct.Vec2f %u2, float %a, float %b, ptr captures(none) %pdf) nounwind {
entry:
  %core = fsub float 1.0, %b
  %span = fsub float %b, %a
  %tail = fmul float 0.5, %span
  %total = fadd float %core, %tail
  %valid = fcmp ogt float %total, 0.0
  br i1 %valid, label %choose, label %empty
empty:
  store float 0.0, ptr %pdf, align 4
  ret %struct.Vec3f zeroinitializer
choose:
  %u = extractvalue %struct.Vec2f %u2, 0
  %pick = fmul float %u, %total
  %equal = fcmp oeq float %pick, %total
  %down = call float @lml_next_float_down(float %total)
  %sample = select i1 %equal, float %down, float %pick
  %inner = fcmp olt float %sample, %core
  br i1 %inner, label %center, label %edge
center:
  %section0 = fdiv float %core, %total
  %cone = call float @pbrt_uniform_cone_pdf(float %b)
  %pdf0 = fmul float %cone, %section0
  %w0 = call %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f %u1, float %b)
  store float %pdf0, ptr %pdf, align 4
  ret %struct.Vec3f %w0
edge:
  %section1 = fdiv float %tail, %total
  %ux = extractvalue %struct.Vec2f %u1, 0
  %uy = extractvalue %struct.Vec2f %u1, 1
  %ct = call float @spot_sample_smoothstep(float %ux, float %a, float %b)
  %smooth = call float @spot_smooth_pdf(float %ct, float %a, float %b)
  %weighted = fmul float %smooth, %section1
  %pdf1 = fdiv float %weighted, f0x40C90FDB
  %w1 = call %struct.Vec3f @pbrt_uniform_direction(float %ct, float %uy)
  store float %pdf1, ptr %pdf, align 4
  ret %struct.Vec3f %w1
}

define dso_local i32 @pbrt_light_sample_le(ptr %light, ptr %meshes, %struct.Vec2f %u1, %struct.Vec2f %u2, float %u_tri, <4 x float> %lams, ptr %out_s) nounwind {
entry:
  %out_err = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 8
  store %struct.Vec3f zeroinitializer, ptr %out_err, align 4
  %pt_a = alloca %struct.Vec3f, align 4
  %pn_a = alloca %struct.Vec3f, align 4
  %uv_a = alloca %struct.Vec2f, align 4
  %map_pdf = alloca float, align 4

  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 4
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f11 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %f14 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 14

  %kind = load i32, ptr %f0, align 4
  %rgb = load %struct.Vec3f, ptr %f2, align 4
  %scale = load float, ptr %f3, align 4

  switch i32 %kind, label %fail [
    i32 0, label %le_point
    i32 1, label %le_spot_sample
    i32 2, label %le_distant
    i32 3, label %le_area
    i32 4, label %le_unif_inf
    i32 5, label %le_img_inf
    i32 6, label %le_proj
    i32 7, label %le_gonio
    i32 8, label %le_portal
  ]

le_proj:
  %img_pr = load ptr, ptr %f11, align 8
  %pc_pr = load ptr, ptr %f12, align 8
  %thf_pr = load float, ptr %f6, align 4
  %asp_pr = load float, ptr %f7, align 4
  %has_img_pr = icmp ne ptr %img_pr, null
  %has_map_pr = icmp ne ptr %pc_pr, null
  %ready_pr = and i1 %has_img_pr, %has_map_pr
  %ta_pr = fcmp ogt float %thf_pr, 0.0
  %ap_pr = fcmp ogt float %asp_pr, 0.0
  %size_pr = and i1 %ta_pr, %ap_pr
  %ok_pr = and i1 %ready_pr, %size_pr
  br i1 %ok_pr, label %lpr_sample, label %fail
lpr_sample:
  %uv_pr = call %struct.Vec2f @pbrt_pc2d_sample(ptr %pc_pr, %struct.Vec2f %u1, ptr %map_pdf)
  %density_pr = load float, ptr %map_pdf, align 4
  %positive_pr = fcmp ogt float %density_pr, 0.0
  br i1 %positive_pr, label %lpr_fin, label %fail
lpr_fin:
  %ps_pr = call %struct.Vec2f @pbrt_projection_screen(%struct.Vec2f %uv_pr, float %asp_pr)
  %wl_pr = call %struct.Vec3f @pbrt_projection_ray(%struct.Vec2f %ps_pr, float %thf_pr)
  %ct_pr = extractvalue %struct.Vec3f %wl_pr, 2
  %pdir_pr = call float @pbrt_projection_pdf(float %density_pr, float %ct_pr, float %thf_pr, float %asp_pr)
  call void @pbrt_mat4_apply_ray_tmax(ptr %f1, %struct.Vec3f zeroinitializer, %struct.Vec3f %wl_pr, float f0x7F800000, ptr %pt_a, ptr %pn_a, ptr %map_pdf)
  %pos_pr = load %struct.Vec3f, ptr %pt_a, align 4
  %dir_pr = load %struct.Vec3f, ptr %pn_a, align 4
  %tex_pr = call %struct.Vec2f @pbrt_projection_offset(%struct.Vec2f %ps_pr, float %asp_pr)
  %L_pr = call <4 x float> @pbrt_image_le_uv(ptr %img_pr, ptr null, i1 false, float %scale, %struct.Vec2f %tex_pr, <4 x float> %lams)
  br label %store_out

le_gonio:
  %pc_gn = load ptr, ptr %f12, align 8
  %mapped_gn = icmp ne ptr %pc_gn, null
  br i1 %mapped_gn, label %lgn_map, label %lgn_uniform
lgn_uniform:
  %sphere_gn = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u1)
  br label %lgn_emit
lgn_map:
  %uv_gn = call %struct.Vec2f @pbrt_pc2d_sample(ptr %pc_gn, %struct.Vec2f %u1, ptr %map_pdf)
  %density_gn = load float, ptr %map_pdf, align 4
  %ok_gn = fcmp ogt float %density_gn, 0.0
  br i1 %ok_gn, label %lgn_dir, label %fail
lgn_dir:
  %local_gn = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_gn)
  %pdf_gn = fdiv float %density_gn, f0x41490FDB
  br label %lgn_emit
lgn_emit:
  %wl_gn = phi %struct.Vec3f [ %local_gn, %lgn_dir ], [ %sphere_gn, %lgn_uniform ]
  %pdir_gn = phi float [ %pdf_gn, %lgn_dir ], [ f0x3DA2F983, %lgn_uniform ]
  call void @pbrt_mat4_apply_ray_tmax(ptr %f1, %struct.Vec3f zeroinitializer, %struct.Vec3f %wl_gn, float f0x7F800000, ptr %pt_a, ptr %pn_a, ptr %map_pdf)
  %pos_gn = load %struct.Vec3f, ptr %pt_a, align 4
  %dir_gn = load %struct.Vec3f, ptr %pn_a, align 4
  %img_gn = load ptr, ptr %f11, align 8
  %gmult = call float @pbrt_gonio_value(ptr %img_gn, %struct.Vec3f %wl_gn)
  %spec_gn = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsc_gn = call <4 x float> @splat4(float %scale)
  %vg_gn = call <4 x float> @splat4(float %gmult)
  %base_gn = fmul <4 x float> %vsc_gn, %spec_gn
  %L_gn = fmul <4 x float> %base_gn, %vg_gn
  br label %store_out

le_point:
  %pos_p = load %struct.Vec3f, ptr %f4, align 4
  %dir_p = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u1)
  %spec_p = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsc_p = call <4 x float> @splat4(float %scale)
  %L_p = fmul <4 x float> %spec_p, %vsc_p
  br label %store_out

le_spot_sample:
  %ctot_s = load float, ptr %f6, align 4
  %cfall_s = load float, ptr %f7, align 4
  %wl_s = call %struct.Vec3f @spot_direction(%struct.Vec2f %u1, %struct.Vec2f %u2, float %ctot_s, float %cfall_s, ptr %map_pdf)
  %pdir_s = load float, ptr %map_pdf, align 4
  %valid_spot = fcmp ogt float %pdir_s, 0.0
  br i1 %valid_spot, label %le_spot, label %fail
le_spot:
  %ct_s = extractvalue %struct.Vec3f %wl_s, 2
  %fall_s = call float @pbrt_spot_falloff(float %ct_s, float %ctot_s, float %cfall_s)
  call void @pbrt_mat4_apply_ray_tmax(ptr %f1, %struct.Vec3f zeroinitializer, %struct.Vec3f %wl_s, float f0x7F800000, ptr %pt_a, ptr %pn_a, ptr %map_pdf)
  %pos_s = load %struct.Vec3f, ptr %pt_a, align 4
  %dir_s = load %struct.Vec3f, ptr %pn_a, align 4
  %spec_s = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %sf_s = fmul float %scale, %fall_s
  %vsf_s = call <4 x float> @splat4(float %sf_s)
  %L_s = fmul <4 x float> %spec_s, %vsf_s
  br label %store_out

le_distant:
  %wi_d = load %struct.Vec3f, ptr %f4, align 4 ; points toward distant light
  %rad_d0 = load float, ptr %f6, align 4
  %rad_d_ok = fcmp ogt float %rad_d0, 0.0
  %rad_d = select i1 %rad_d_ok, float %rad_d0, float 1.0
  %ctr_d = load %struct.Vec3f, ptr %f14, align 4
  %fr_d = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %wi_d)
  %cd_d = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u1)
  %cdx_d = extractvalue %struct.Vec2f %cd_d, 0
  %cdy_d = extractvalue %struct.Vec2f %cd_d, 1
  %dl_d = call %struct.Vec3f @pbrt_vec3_make(float %cdx_d, float %cdy_d, float 0.0)
  %dw_d = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr_d, %struct.Vec3f %dl_d)
  %off1_d = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dw_d, float %rad_d)
  %pdisk_d = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ctr_d, %struct.Vec3f %off1_d)
  %off2_d = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi_d, float %rad_d)
  %pos_d = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pdisk_d, %struct.Vec3f %off2_d)
  %dir_d = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_d)
  %r2_d = fmul float %rad_d, %rad_d
  %pr2_d = fmul float f0x40490FDB, %r2_d
  %ppos_d = fdiv float 1.0, %pr2_d
  %spec_d = call <4 x float> @pbrt_light_eval_illum4(ptr %light, %struct.Vec3f %rgb, <4 x float> %lams)
  %vsc_d = call <4 x float> @splat4(float %scale)
  %L_d = fmul <4 x float> %spec_d, %vsc_d
  br label %store_out

le_area:
  %ts_raw = load i32, ptr %f9, align 4
  %ts_a = and i32 %ts_raw, 1
  %ppos_a = call float @pbrt_sample_area_pdf(ptr %light, ptr %meshes, %struct.Vec2f %u1, float %u_tri, ptr %pt_a, ptr %pn_a, ptr %out_err, ptr %uv_a)
  %bad_a = fcmp ule float %ppos_a, 0.0
  br i1 %bad_a, label %fail, label %la_pick
la_pick:
  %pl_a = load %struct.Vec3f, ptr %pt_a, align 4
  %nl_a = load %struct.Vec3f, ptr %pn_a, align 4
  %is_ts = icmp ne i32 %ts_a, 0
  br i1 %is_ts, label %la_twoside, label %la_oneside
la_oneside:
  %wl_1 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u2)
  %wz_1 = extractvalue %struct.Vec3f %wl_1, 2
  %pd_1 = call float @pbrt_cosine_hemisphere_pdf(float %wz_1)
  br label %la_dir_done
la_twoside:
  %u2x = extractvalue %struct.Vec2f %u2, 0
  %u2y = extractvalue %struct.Vec2f %u2, 1
  %lt_h = fcmp olt float %u2x, 0.5
  %r_lo0 = fmul float %u2x, 2.0
  %u2_sub = fsub float %u2x, 0.5
  %r_hi0 = fmul float %u2_sub, 2.0
  %rx_raw = select i1 %lt_h, float %r_lo0, float %r_hi0
  %rx_lt = fcmp olt float %rx_raw, f0x3F7FFFFF
  %rx_cl = select i1 %rx_lt, float %rx_raw, float f0x3F7FFFFF
  %u2_r0 = insertvalue %struct.Vec2f poison, float %rx_cl, 0
  %u2_r = insertvalue %struct.Vec2f %u2_r0, float %u2y, 1
  %wl_20 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u2_r)
  %w2x = extractvalue %struct.Vec3f %wl_20, 0
  %w2y = extractvalue %struct.Vec3f %wl_20, 1
  %w2z = extractvalue %struct.Vec3f %wl_20, 2
  %nw2z = fneg float %w2z
  %w2zf = select i1 %lt_h, float %w2z, float %nw2z
  %wl_2 = call %struct.Vec3f @pbrt_vec3_make(float %w2x, float %w2y, float %w2zf)
  %pd_20 = call float @pbrt_cosine_hemisphere_pdf(float %w2z)
  %pd_2 = fmul float %pd_20, 0.5
  br label %la_dir_done
la_dir_done:
  %wl_a = phi %struct.Vec3f [ %wl_1, %la_oneside ], [ %wl_2, %la_twoside ]
  %pdir_a = phi float [ %pd_1, %la_oneside ], [ %pd_2, %la_twoside ]
  %zpd_a = fcmp ole float %pdir_a, 0.0
  br i1 %zpd_a, label %fail, label %la_fin
la_fin:
  %fr_a = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %nl_a)
  %dir_a = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr_a, %struct.Vec3f %wl_a)
  %uv_val = load %struct.Vec2f, ptr %uv_a, align 4
  %L_a = call <4 x float> @pbrt_light_area_l(ptr %light, %struct.Vec3f %nl_a, %struct.Vec2f %uv_val, %struct.Vec3f %dir_a, <4 x float> %lams)
  br label %store_out

le_portal:
  %ps = call %struct.LightLiSample @pbrt_portal_sample(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec2f %u1, <4 x float> %lams, i1 true)
  %pd_portal = extractvalue %struct.LightLiSample %ps, 2
  %sky = extractvalue %struct.LightLiSample %ps, 1
  %dir_ptl = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %sky)
  %l_ptl = extractvalue %struct.LightLiSample %ps, 0
  %pt_ok = fcmp ogt float %pd_portal, 0.0
  br i1 %pt_ok, label %sky_disk, label %fail
le_unif_inf:
  %dir_ui = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u1)
  %d_ui = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %dir_ui)
  %l_ui = call <4 x float> @pbrt_light_le(ptr %light, %struct.Vec3f %d_ui, <4 x float> %lams)
  br label %sky_disk
sky_disk:
  %dir_u = phi %struct.Vec3f [ %dir_ui, %le_unif_inf ], [ %dir_ptl, %le_portal ]
  %L_sky = phi <4 x float> [ %l_ui, %le_unif_inf ], [ %l_ptl, %le_portal ]
  %pdir_u = phi float [ f0x3DA2F983, %le_unif_inf ], [ %pd_portal, %le_portal ]
  %rad_u0 = load float, ptr %f6, align 4
  %rad_u_ok = fcmp ogt float %rad_u0, 0.0
  %rad_u = select i1 %rad_u_ok, float %rad_u0, float 1.0
  %ctr_u = load %struct.Vec3f, ptr %f14, align 4
  %ndir_u = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %dir_u)
  %fr_u = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %ndir_u)
  %cd_u = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u2)
  %cdx_u = extractvalue %struct.Vec2f %cd_u, 0
  %cdy_u = extractvalue %struct.Vec2f %cd_u, 1
  %dl_u = call %struct.Vec3f @pbrt_vec3_make(float %cdx_u, float %cdy_u, float 0.0)
  %dw_u = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr_u, %struct.Vec3f %dl_u)
  %off1_u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dw_u, float %rad_u)
  %pdisk_u = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ctr_u, %struct.Vec3f %off1_u)
  %off2_u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ndir_u, float %rad_u)
  %pos_u = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pdisk_u, %struct.Vec3f %off2_u)
  %r2_u = fmul float %rad_u, %rad_u
  %pr2_u = fmul float f0x40490FDB, %r2_u
  %ppos_u = fdiv float 1.0, %pr2_u
  ; Keep the full-disk proposal and both PDFs even for a blocked line.
  %is_portal = icmp eq i32 %kind, 8
  br i1 %is_portal, label %sky_check, label %sky_ready
sky_check:
  %passes = call i1 @pbrt_portal_contains_emission_line(ptr %light, %struct.Vec3f %pos_u, %struct.Vec3f %ndir_u)
  %L_window = select i1 %passes, <4 x float> %L_sky, <4 x float> zeroinitializer
  br label %sky_ready
sky_ready:
  %L_u = phi <4 x float> [ %L_sky, %sky_disk ], [ %L_window, %sky_check ]
  br label %store_out

le_img_inf:
  %pc2_i = load ptr, ptr %f12, align 8
  %no_pc2 = icmp eq ptr %pc2_i, null
  br i1 %no_pc2, label %fail, label %li_samp
li_samp:
  %uv_i = call %struct.Vec2f @pbrt_pc2d_sample(ptr %pc2_i, %struct.Vec2f %u1, ptr %map_pdf)
  %mp_i = load float, ptr %map_pdf, align 4
  %zmp = fcmp ole float %mp_i, 0.0
  br i1 %zmp, label %fail, label %li_ok
li_ok:
  %wl_i = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_i)
  %m_i = getelementptr %struct.Transform, ptr %f1, i64 0, i32 0
  %wi_i = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_i, %struct.Vec3f %wl_i)
  %dir_i = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_i) ; points into scene
  %rad_i0 = load float, ptr %f6, align 4
  %rad_i_ok = fcmp ogt float %rad_i0, 0.0
  %rad_i = select i1 %rad_i_ok, float %rad_i0, float 1.0
  %ctr_i = load %struct.Vec3f, ptr %f14, align 4
  %fr_i = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %wi_i)
  %cd_i = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u2)
  %cdx_i = extractvalue %struct.Vec2f %cd_i, 0
  %cdy_i = extractvalue %struct.Vec2f %cd_i, 1
  %dl_i = call %struct.Vec3f @pbrt_vec3_make(float %cdx_i, float %cdy_i, float 0.0)
  %dw_i = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr_i, %struct.Vec3f %dl_i)
  %off1_i = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dw_i, float %rad_i)
  %pdisk_i = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ctr_i, %struct.Vec3f %off1_i)
  %off2_i = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi_i, float %rad_i)
  %pos_i = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pdisk_i, %struct.Vec3f %off2_i)
  %r2_i = fmul float %rad_i, %rad_i
  %pr2_i = fmul float f0x40490FDB, %r2_i
  %ppos_i = fdiv float 1.0, %pr2_i
  %pdir_i = fdiv float %mp_i, f0x41490FDB ; mapPDF / (4*pi)
  %L_i = call <4 x float> @pbrt_image_infinite_le_uv(ptr %light, ptr %pc2_i, %struct.Vec2f %uv_i, <4 x float> %lams)
  br label %store_out

store_out:
  %out_L = phi <4 x float> [ %L_p, %le_point ], [ %L_s, %le_spot ], [ %L_d, %le_distant ], [ %L_a, %la_fin ], [ %L_u, %sky_ready ], [ %L_i, %li_ok ], [ %L_pr, %lpr_fin ], [ %L_gn, %lgn_emit ]
  %out_p = phi %struct.Vec3f [ %pos_p, %le_point ], [ %pos_s, %le_spot ], [ %pos_d, %le_distant ], [ %pl_a, %la_fin ], [ %pos_u, %sky_ready ], [ %pos_i, %li_ok ], [ %pos_pr, %lpr_fin ], [ %pos_gn, %lgn_emit ]
  %out_d = phi %struct.Vec3f [ %dir_p, %le_point ], [ %dir_s, %le_spot ], [ %dir_d, %le_distant ], [ %dir_a, %la_fin ], [ %dir_u, %sky_ready ], [ %dir_i, %li_ok ], [ %dir_pr, %lpr_fin ], [ %dir_gn, %lgn_emit ]
  %out_n = phi %struct.Vec3f [ zeroinitializer, %le_point ], [ zeroinitializer, %le_spot ], [ zeroinitializer, %le_distant ], [ %nl_a, %la_fin ], [ zeroinitializer, %sky_ready ], [ zeroinitializer, %li_ok ], [ zeroinitializer, %lpr_fin ], [ zeroinitializer, %lgn_emit ]
  %out_pp = phi float [ 1.0, %le_point ], [ 1.0, %le_spot ], [ %ppos_d, %le_distant ], [ %ppos_a, %la_fin ], [ %ppos_u, %sky_ready ], [ %ppos_i, %li_ok ], [ 1.0, %lpr_fin ], [ 1.0, %lgn_emit ]
  %out_pd = phi float [ f0x3DA2F983, %le_point ], [ %pdir_s, %le_spot ], [ 1.0, %le_distant ], [ %pdir_a, %la_fin ], [ %pdir_u, %sky_ready ], [ %pdir_i, %li_ok ], [ %pdir_pr, %lpr_fin ], [ %pdir_gn, %lgn_emit ]
  %out_hn = phi i32 [ 0, %le_point ], [ 0, %le_spot ], [ 0, %le_distant ], [ 1, %la_fin ], [ 0, %sky_ready ], [ 0, %li_ok ], [ 0, %lpr_fin ], [ 0, %lgn_emit ]
  %out_uv = phi %struct.Vec2f [ zeroinitializer, %le_point ], [ zeroinitializer, %le_spot ], [ zeroinitializer, %le_distant ], [ %uv_val, %la_fin ], [ zeroinitializer, %sky_ready ], [ zeroinitializer, %li_ok ], [ zeroinitializer, %lpr_fin ], [ zeroinitializer, %lgn_emit ]

  %o0 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 0
  %o1 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 1
  %o2 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 2
  %o3 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 3
  %o4 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 4
  %o5 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 5
  %o6 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 6
  %o7 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 7
  %o9 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 9
  store <4 x float> %out_L, ptr %o0, align 16
  store %struct.Vec3f %out_p, ptr %o1, align 4
  store %struct.Vec3f %out_d, ptr %o2, align 4
  store %struct.Vec3f %out_n, ptr %o3, align 4
  store float %out_pp, ptr %o4, align 4
  store float %out_pd, ptr %o5, align 4
  store i32 %out_hn, ptr %o6, align 4
  store i32 1, ptr %o7, align 4
  store %struct.Vec2f %out_uv, ptr %o9, align 4
  ret i32 1

fail:
  %of7 = getelementptr %struct.LightLeSample, ptr %out_s, i64 0, i32 7
  store i32 0, ptr %of7, align 4
  ret i32 0
}

define dso_local void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %d, i32 %has_n, ptr %out_pdf_pos, ptr %out_pdf_dir, %struct.Vec2f %hit_uv) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1
  %f6 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 7
  %f9 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %f12 = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12

  %kind = load i32, ptr %f0, align 4
  switch i32 %kind, label %ret0 [
    i32 0, label %p_point
    i32 1, label %p_spot
    i32 2, label %p_distant
    i32 3, label %p_area
    i32 4, label %p_infinite
    i32 5, label %p_infinite
    i32 6, label %p_proj
    i32 7, label %p_gonio
    i32 8, label %p_infinite
  ]

p_proj:
  %mi_pr = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %wl_p0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_pr, %struct.Vec3f %d)
  %wl_p = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wl_p0)
  %wlz_p = extractvalue %struct.Vec3f %wl_p, 2
  %thf_p = load float, ptr %f6, align 4
  %asp_p = load float, ptr %f7, align 4
  %uv_p = call %struct.Vec2f @pbrt_projection_uv(%struct.Vec3f %wl_p, float %thf_p, float %asp_p)
  %u_p = extractvalue %struct.Vec2f %uv_p, 0
  %inside_p = fcmp oge float %u_p, 0.0
  br i1 %inside_p, label %ppr_map, label %ret0
ppr_map:
  %map_p = load ptr, ptr %f12, align 8
  %density_p = call float @pbrt_pc2d_pdf(ptr %map_p, %struct.Vec2f %uv_p)
  %positive_p = fcmp ogt float %density_p, 0.0
  br i1 %positive_p, label %ppr_st, label %ret0
ppr_st:
  %pd_pr = call float @pbrt_projection_pdf(float %density_p, float %wlz_p, float %thf_p, float %asp_p)
  store float 0.0, ptr %out_pdf_pos, align 4
  store float %pd_pr, ptr %out_pdf_dir, align 4
  ret void

p_gonio:
  %map_gn = load ptr, ptr %f12, align 8
  %none_gn = icmp eq ptr %map_gn, null
  br i1 %none_gn, label %p_point, label %p_gonio_map
p_gonio_map:
  %mi_gn = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %w_gn = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi_gn, %struct.Vec3f %d)
  %wl_gn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %w_gn)
  %uv_gn = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f %wl_gn)
  %map_pdf_gn = call float @pbrt_pc2d_pdf(ptr %map_gn, %struct.Vec2f %uv_gn)
  %pd_gn = fdiv float %map_pdf_gn, f0x41490FDB
  store float 0.0, ptr %out_pdf_pos, align 4
  store float %pd_gn, ptr %out_pdf_dir, align 4
  ret void

p_point:
  store float 0.0, ptr %out_pdf_pos, align 4
  store float f0x3DA2F983, ptr %out_pdf_dir, align 4 ; 1/(4*pi)
  ret void

p_spot:
  %ctot_s = load float, ptr %f6, align 4
  %cfall_s = load float, ptr %f7, align 4
  %core_s = fsub float 1.0, %cfall_s
  %span_s = fsub float %cfall_s, %ctot_s
  %tail_s = fmul float 0.5, %span_s
  %mass_s = fadd float %core_s, %tail_s
  %empty_s = fcmp ule float %mass_s, 0.0
  br i1 %empty_s, label %ret0, label %p_spot_dir
p_spot_dir:
  %inv_s = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %local_s = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %inv_s, %struct.Vec3f %d)
  %ct_s = extractvalue %struct.Vec3f %local_s, 2
  %in_s = fcmp oge float %ct_s, %cfall_s
  br i1 %in_s, label %p_spot_core, label %p_spot_tail
p_spot_core:
  %cone_s = call float @pbrt_uniform_cone_pdf(float %cfall_s)
  %center_s = fmul float %cone_s, %core_s
  %p0_s = fdiv float %center_s, %mass_s
  br label %p_spot_done
p_spot_tail:
  %smooth_s = call float @spot_smooth_pdf(float %ct_s, float %ctot_s, float %cfall_s)
  %edge_s = fmul float %smooth_s, %tail_s
  %measure_s = fmul float %mass_s, f0x40C90FDB
  %p1_s = fdiv float %edge_s, %measure_s
  br label %p_spot_done
p_spot_done:
  %pd_s = phi float [ %p0_s, %p_spot_core ], [ %p1_s, %p_spot_tail ]
  store float 0.0, ptr %out_pdf_pos, align 4
  store float %pd_s, ptr %out_pdf_dir, align 4
  ret void

p_distant:
  %rad_d0 = load float, ptr %f6, align 4
  %rad_d_ok = fcmp ogt float %rad_d0, 0.0
  %rad_d = select i1 %rad_d_ok, float %rad_d0, float 1.0
  ; DistantLight::PDF_Le uses Pi * r * r, unlike SampleLe.
  %pr_d = fmul float f0x40490FDB, %rad_d
  %pr2_d = fmul float %pr_d, %rad_d
  %pp_d = fdiv float 1.0, %pr2_d
  store float %pp_d, ptr %out_pdf_pos, align 4
  store float 0.0, ptr %out_pdf_dir, align 4
  ret void

p_area:
  %pp_a = call float @pbrt_area_pdf(ptr %light, %struct.Vec2f %hit_uv)
  %ts_raw = load i32, ptr %f9, align 4
  %ts_a = and i32 %ts_raw, 1
  %za = fcmp ule float %pp_a, 0.0
  br i1 %za, label %ret0, label %pa_ok
pa_ok:
  %dn_a = call float @pbrt_dot_normal(%struct.Vec3f %d, %struct.Vec3f %n)
  %adn_a = call float @llvm.fabs.f32(float %dn_a)
  %is_ts = icmp ne i32 %ts_a, 0
  %cos_eff = select i1 %is_ts, float %adn_a, float %dn_a
  %pos_c = fcmp ogt float %cos_eff, 0.0
  %cp_a0 = call float @pbrt_cosine_hemisphere_pdf(float %cos_eff)
  %cp_ts = fmul float %cp_a0, 0.5
  %cp_a1 = select i1 %is_ts, float %cp_ts, float %cp_a0
  %pd_a = select i1 %pos_c, float %cp_a1, float 0.0
  store float %pp_a, ptr %out_pdf_pos, align 4
  store float %pd_a, ptr %out_pdf_dir, align 4
  ret void

p_infinite:
  %sky = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %d)
  %dir_pdf = call float @pbrt_light_infinite_origin_pdf(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec3f %sky)
  %portal = icmp eq i32 %kind, 8
  %empty = fcmp ule float %dir_pdf, 0.0
  %outside = and i1 %portal, %empty
  br i1 %outside, label %ret0, label %p_sky
p_sky:
  %rad_u0 = load float, ptr %f6, align 4
  %rad_u_ok = fcmp ogt float %rad_u0, 0.0
  %rad_u = select i1 %rad_u_ok, float %rad_u0, float 1.0
  %r2_u = fmul float %rad_u, %rad_u
  %pr2_u = fmul float f0x40490FDB, %r2_u
  %pp_u = fdiv float 1.0, %pr2_u
  store float %pp_u, ptr %out_pdf_pos, align 4
  store float %dir_pdf, ptr %out_pdf_dir, align 4
  ret void

ret0:
  store float 0.0, ptr %out_pdf_pos, align 4
  store float 0.0, ptr %out_pdf_dir, align 4
  ret void
}

; ============================================================================
; 4. BDPT Vertex Helpers & Visibility / Geometry Term
; ============================================================================

define internal float @infinite_light_density(ptr %sc, ptr %power_ls, %struct.Vec3f %w_into_scene) nounwind {
entry:
  %sky = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w_into_scene)
  %sum = call float @infinite_mixture(ptr %sc, ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f %sky, i1 true, i32 -1, float 0.0)
  ret float %sum
}

; Emission samples the whole image. Direct lighting conditions on the receiver.
; Reuse the selected SampleLi density to avoid a lossy UV round trip.
define internal float @infinite_mixture(ptr %sc, ptr %power_ls, %struct.Vec3f %ref, %struct.Vec3f %sky, i1 %emission, i32 %selected, float %sample_pdf) nounwind {
entry:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4
  %nl_b = icmp eq ptr %lights, null
  %ni_b = icmp eq ptr %inf_ids, null
  %bad_l = or i1 %nl_b, %ni_b
  br i1 %bad_l, label %ret0, label %loop
ret0:
  ret float 0.0
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %step_next ]
  %sum = phi float [ 0.0, %entry ], [ %sum1, %step_next ]
  %done = icmp sge i32 %i, %n_inf
  br i1 %done, label %ret_sum, label %step
step:
  %i64 = sext i32 %i to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %i64
  %lid = load i32, ptr %idp, align 4
  %lok0 = icmp sge i32 %lid, 0
  %lok1 = icmp slt i32 %lid, %n_lights
  %lok = and i1 %lok0, %lok1
  br i1 %lok, label %step_eval, label %step_next
step_eval:
  %lid64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %lid64
  br i1 %emission, label %emit, label %direct
emit:
  %e = call float @pbrt_light_infinite_origin_pdf(ptr %lt, %struct.Vec3f %ref, %struct.Vec3f %sky)
  br label %weigh
direct:
  %chosen = icmp eq i32 %lid, %selected
  br i1 %chosen, label %weigh, label %query
query:
  %d = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %sky, i32 0, %struct.Vec2f zeroinitializer)
  br label %weigh
weigh:
  %lpdf = phi float [ %e, %emit ], [ %sample_pdf, %direct ], [ %d, %query ]
  %pmf = call float @pbrt_light_sampler_pmf(ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 %lid)
  %term = fmul float %lpdf, %pmf
  %sum_a = fadd float %sum, %term
  br label %step_next
step_next:
  %sum1 = phi float [ %sum, %step ], [ %sum_a, %weigh ]
  %i1 = add i32 %i, 1
  br label %loop
ret_sum:
  ret float %sum
}

define internal float @parallel_camera_area(ptr %cam) nounwind memory(read) {
entry:
  %kind = load i32, ptr %cam, align 4
  %radius_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %radius = load float, ptr %radius_p, align 4
  %ortho = icmp eq i32 %kind, 1
  %closed = fcmp ole float %radius, 0.0
  %parallel = and i1 %ortho, %closed
  br i1 %parallel, label %screen, label %ordinary
screen:
  %x0p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %x1p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %y0p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %y1p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %x0 = load float, ptr %x0p, align 4
  %x1 = load float, ptr %x1p, align 4
  %y0 = load float, ptr %y0p, align 4
  %y1 = load float, ptr %y1p, align 4
  %dx = fsub float %x1, %x0
  %dy = fsub float %y1, %y0
  %product = fmul float %dx, %dy
  %area = call float @llvm.fabs.f32(float %product)
  ret float %area
ordinary:
  ret float 0.0
}

define dso_local float @pbrt_bdpt_vertex_convert_density(ptr %cur, float %pdf, ptr %next) nounwind memory(read) {
entry:
  %n_inf_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 17
  %n_inf = load i32, ptr %n_inf_p, align 4
  %is_inf = icmp ne i32 %n_inf, 0
  br i1 %is_inf, label %ret_solid, label %conv
ret_solid:
  ret float %pdf
conv:
  %cp_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 7
  %np_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  %nng_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 10
  %nos_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 16
  %cp = load %struct.Vec3f, ptr %cp_p, align 4
  %np = load %struct.Vec3f, ptr %np_p, align 4
  %w = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %np, %struct.Vec3f %cp)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %w)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %ret0, label %ok_d
ret0:
  ret float 0.0
ok_d:
  %inv_d2 = fdiv float 1.0, %d2
  %nos = load i32, ptr %nos_p, align 4
  %on_s = icmp ne i32 %nos, 0
  br i1 %on_s, label %mul_cos, label %fin
mul_cos:
  %inv_d = call float @llvm.sqrt.f32(float %inv_d2)
  %wn = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %w, float %inv_d)
  %nng = load %struct.Vec3f, ptr %nng_p, align 4
  %ac = call float @pbrt_abs_dot_normal(%struct.Vec3f %nng, %struct.Vec3f %wn)
  %pdf_c = fmul float %pdf, %ac
  br label %fin
fin:
  %pdf_f = phi float [ %pdf, %ok_d ], [ %pdf_c, %mul_cos ]
  ; Parallel camera rays project onto a fixed screen, without 1/r^2 falloff.
  %kind = load i32, ptr %cur, align 4
  %camera = icmp eq i32 %kind, 0
  br i1 %camera, label %check_area, label %ordinary
check_area:
  %area_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 3
  %area = load float, ptr %area_p, align 4
  %parallel = fcmp ogt float %area, 0.0
  br i1 %parallel, label %projected, label %ordinary
projected:
  %projected_pdf = fdiv float %pdf_f, %area
  ret float %projected_pdf
ordinary:
  %res = fmul float %pdf_f, %inv_d2
  ret float %res
}

define dso_local i1 @pbrt_bdpt_vertex_is_connectible(ptr %sc, ptr %v, <4 x float> %lams) nounwind {
entry:
  %tp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 0
  %t = load i32, ptr %tp, align 4
  switch i32 %t, label %ret_f [
    i32 0, label %ret_t
    i32 1, label %chk_light
    i32 2, label %chk_surf
    i32 3, label %ret_t
  ]
chk_light:
  %lp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 15
  %lid = load i32, ptr %lp, align 4
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %has_l0 = icmp sge i32 %lid, 0
  %has_l1 = icmp slt i32 %lid, %n_lights
  %has_l2 = icmp ne ptr %lights, null
  %has_l01 = and i1 %has_l0, %has_l1
  %has_l = and i1 %has_l01, %has_l2
  br i1 %has_l, label %cl_k, label %ret_f
cl_k:
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %kp = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 0
  %lk = load i32, ptr %kp, align 4
  %not_dist = icmp ne i32 %lk, 2
  ret i1 %not_dist
chk_surf:
  %mp = getelementptr inbounds %struct.BDPTVertex, ptr %v, i64 0, i32 14
  %mid = load i32, ptr %mp, align 4
  %mats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %vertex_reg_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 18
  %regularize = load i32, ptr %vertex_reg_p, align 4
  %tex_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %tex = load ptr, ptr %tex_p, align 8
  %pos_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 7
  %pos = load %struct.Vec3f, ptr %pos_p, align 4
  %ns_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 11
  %ns = load %struct.Vec3f, ptr %ns_p, align 4
  %uv_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 13
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %face_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 19
  %face = load i32, ptr %face_p, align 4
  %footprint = call %struct.TextureDiffs @vertex_texture_diffs(ptr %v)
  %known = icmp ult i32 %mid, %n_mats
  %present = icmp ne ptr %mats, null
  %valid = and i1 %known, %present
  br i1 %valid, label %override, label %ret_f
override:
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  br i1 %force, label %cached, label %classify
cached:
  %rho = extractvalue %struct.TextureDiffs %footprint, 0
  %black = call i32 @pbrt_spec_is_black(<4 x float> %rho)
  %scatter = icmp eq i32 %black, 0
  ret i1 %scatter
classify:
  ; A black diffuse BSDF has no scattering flags. It must not advance the
  ; sampler by attempting an impossible connection.
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %mid
  %kind = load i32, ptr %mat, align 4
  switch i32 %kind, label %delta [
    i32 0, label %diffuse
    i32 3, label %diffuse
  ]
diffuse:
  %wo_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 9
  %dp_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 12
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %dp = load %struct.Vec3f, ptr %dp_p, align 4
  %lobes = call i32 @pbrt_bsdf_refl_trans(ptr %mats, i32 %mid, ptr %tex, %struct.Vec3f %pos, i32 %face, %struct.Vec3f %ns, %struct.Vec3f %dp, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, %struct.Vec3f %wo, <4 x float> %lams)
  %active = icmp ne i32 %lobes, 0
  ret i1 %active
delta:
  %is_d = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %n_mats, i32 %mid, i32 %regularize, ptr %tex, %struct.Vec3f %pos, i32 %face, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, <4 x float> %lams)
  %not_d = icmp eq i32 %is_d, 0
  ret i1 %not_d
ret_t:
  ret i1 true
ret_f:
  ret i1 false
}

define internal i1 @vertex_is_light(ptr %v) nounwind memory(read) alwaysinline {
entry:
  %tp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 0
  %lp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 15
  %t = load i32, ptr %tp, align 4
  %lid = load i32, ptr %lp, align 4
  %is_lt = icmp eq i32 %t, 1
  %is_sf = icmp eq i32 %t, 2
  %has_a = icmp sge i32 %lid, 0
  %sf_l = and i1 %is_sf, %has_a
  %r = or i1 %is_lt, %sf_l
  ret i1 %r
}

define internal i1 @vertex_is_delta_light(ptr %sc, ptr %v) nounwind memory(read) {
entry:
  %tp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 0
  %lp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 15
  %t = load i32, ptr %tp, align 4
  %lid = load i32, ptr %lp, align 4
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %is_l = icmp eq i32 %t, 1
  %ok_id0 = icmp sge i32 %lid, 0
  %ok_id1 = icmp slt i32 %lid, %n_lights
  %ok_lp = icmp ne ptr %lights, null
  %ok0 = and i1 %is_l, %ok_id0
  %ok1 = and i1 %ok_id1, %ok_lp
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %chk, label %ret_f
chk:
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %dl = call i32 @pbrt_light_is_delta(ptr %lt)
  %r = icmp ne i32 %dl, 0
  ret i1 %r
ret_f:
  ret i1 false
}

; SampleLi may see an offset origin. Check emission toward the actual
; camera-path vertex before tracing a shadow segment or computing MIS.
define dso_local i1 @pbrt_bdpt_direct_sample_valid(ptr %light, ptr %pt, %struct.LightLiSample %sample, %struct.Vec3f %n) nounwind memory(read) alwaysinline {
entry:
  %valid = extractvalue %struct.LightLiSample %sample, 5
  %pdf = extractvalue %struct.LightLiSample %sample, 2
  %L = extractvalue %struct.LightLiSample %sample, 0
  %ok = icmp ne i32 %valid, 0
  %positive = fcmp ogt float %pdf, 0.0
  %black = call i32 @pbrt_spec_is_black(<4 x float> %L)
  %nonzero = icmp eq i32 %black, 0
  %sampled = and i1 %ok, %positive
  %usable = and i1 %sampled, %nonzero
  br i1 %usable, label %kind, label %done
kind:
  %k = load i32, ptr %light, align 4
  %area = icmp eq i32 %k, 3
  br i1 %area, label %sides, label %done
sides:
  %fp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %flags = load i32, ptr %fp, align 4
  %two = and i32 %flags, 1
  %one_sided = icmp eq i32 %two, 0
  br i1 %one_sided, label %check, label %done
check:
  %pp = getelementptr %struct.BDPTVertex, ptr %pt, i64 0, i32 7
  %receiver = load %struct.Vec3f, ptr %pp, align 4
  %emitter = extractvalue %struct.LightLiSample %sample, 3
  %w = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %receiver, %struct.Vec3f %emitter)
  %dot = call float @pbrt_dot_normal(%struct.Vec3f %w, %struct.Vec3f %n)
  %back = fcmp olt float %dot, 0.0
  %accept = xor i1 %back, true
  ret i1 %accept
done:
  ret i1 %usable
}

; CPU ConnectBDPT, s=1. Only SampleLi sees the offset. Vertex fields 5..8
; are the SurfaceInteraction prefix (p, error, wo, ng) read by the shared
; direct-light helper. The walk already resolved Mix and bump mapping.
define dso_local %struct.Vec3f @pbrt_bdpt_light_origin(ptr %sc, ptr %v, <4 x float> %lams) nounwind {
entry:
  %prep = alloca %struct.PbrtPreparedBSDF, align 32
  %pp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 7
  %p = load %struct.Vec3f, ptr %pp, align 4
  %type = load i32, ptr %v, align 4
  %surface = icmp eq i32 %type, 2
  br i1 %surface, label %material, label %unchanged
material:
  %mid_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 14
  %mid = load i32, ptr %mid_p, align 4
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %n = load i32, ptr %nm_p, align 4
  %has = icmp ne ptr %mats, null
  %valid = icmp ult i32 %mid, %n
  %ok = and i1 %has, %valid
  br i1 %ok, label %classify, label %unchanged
classify:
  %idx = zext i32 %mid to i64
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %idx
  %raw_kind = load i32, ptr %mat, align 4
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %kind = select i1 %force, i32 0, i32 %raw_kind
  ; Only dielectric and diffuse transmission need evaluated lobe data.
  switch i32 %kind, label %origin [
    i32 2, label %prepare
    i32 3, label %prepare
  ]
prepare:
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %texs_p, align 8
  %wo_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 9
  %ns_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 11
  %dp_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 12
  %uv_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 13
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %ns = load %struct.Vec3f, ptr %ns_p, align 4
  %dpdu = load %struct.Vec3f, ptr %dp_p, align 4
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %tri_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 19
  %tri = load i32, ptr %tri_p, align 4
  %uvd = call %struct.TextureDiffs @vertex_texture_diffs(ptr %v)
  %vertex_reg_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 18
  %regularize = load i32, ptr %vertex_reg_p, align 4
  %ready = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mid, ptr %texs, %struct.Vec3f %p, i32 %tri, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %uvd, %struct.Vec3f %wo, <4 x float> %lams, i32 %regularize, ptr %prep)
  %success = icmp ne i32 %ready, 0
  br i1 %success, label %origin, label %unchanged
origin:
  %bsdf = phi ptr [ null, %classify ], [ %prep, %prepare ]
  %ctx = call %struct.Vec3f @pbrt_direct_light_origin(ptr %pp, ptr %bsdf, i32 %kind)
  ret %struct.Vec3f %ctx
unchanged:
  ret %struct.Vec3f %p
}

define internal <4 x float> @vertex_f(ptr %sc, ptr %v, ptr %next, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %replacement = alloca %struct.PbrtMaterial, align 32
  %vp_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 7
  %np_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  %vp = load %struct.Vec3f, ptr %vp_p, align 4
  %np = load %struct.Vec3f, ptr %np_p, align 4
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %np, %struct.Vec3f %vp)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %ret0, label %eval
eval:
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv)
  %tp = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 0
  %t = load i32, ptr %tp, align 4
  switch i32 %t, label %ret0 [ i32 2, label %eval_sf
                               i32 3, label %eval_phase ]
eval_phase:
  %phase_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 23
  %phase_g = load float, ptr %phase_p, align 4
  %out_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 9
  %out = load %struct.Vec3f, ptr %out_p, align 4
  %cosine = call float @pbrt_vec3_dot(%struct.Vec3f %out, %struct.Vec3f %wi)
  %value = call float @pbrt_hg_p(float %cosine, float %phase_g)
  %phase = call <4 x float> @splat4(float %value)
  ret <4 x float> %phase
eval_sf:
  %wo_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 9
  %ns_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 11
  %dp_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 12
  %uv_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 13
  %mid_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 14
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %ns = load %struct.Vec3f, ptr %ns_p, align 4
  %dpdu = load %struct.Vec3f, ptr %dp_p, align 4
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %mid = load i32, ptr %mid_p, align 4
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %texs = load ptr, ptr %texs_p, align 8
  %mok0 = icmp sge i32 %mid, 0
  %mok1 = icmp slt i32 %mid, %n_mats
  %mok2 = icmp ne ptr %mats, null
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %eval_f_go, label %ret0
eval_f_go:
  %tri_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 19
  %tri = load i32, ptr %tri_p, align 4
  %uvd = call %struct.TextureDiffs @vertex_texture_diffs(ptr %v)
  %vertex_reg_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 18
  %regularize = load i32, ptr %vertex_reg_p, align 4
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  br i1 %force, label %cached, label %evaluate
cached:
  %rho = extractvalue %struct.TextureDiffs %uvd, 0
  call void @pbrt_bsdf_diffuse_spectrum(ptr %replacement, <4 x float> %rho)
  br label %evaluate
evaluate:
  %active_mats = phi ptr [ %replacement, %cached ], [ %mats, %eval_f_go ]
  %active_id = phi i32 [ 0, %cached ], [ %mid, %eval_f_go ]
  %f = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %active_mats, i32 %active_id, ptr %texs, %struct.Vec3f %vp, i32 %tri, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %uvd, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 %mode, i32 %regularize, ptr null)
  ret <4 x float> %f
ret0:
  ret <4 x float> zeroinitializer
}

define internal <4 x float> @vertex_le(ptr %sc, ptr %v, ptr %prev, <4 x float> %lams) nounwind {
entry:
  %isl = call i1 @vertex_is_light(ptr %v)
  br i1 %isl, label %go, label %ret0
go:
  %vp_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 7
  %pp_p = getelementptr %struct.BDPTVertex, ptr %prev, i64 0, i32 7
  %vp = load %struct.Vec3f, ptr %vp_p, align 4
  %pp = load %struct.Vec3f, ptr %pp_p, align 4
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pp, %struct.Vec3f %vp)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %ret0, label %eval
eval:
  %w = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv) ; points from light toward prev
  %inf_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 17
  %is_inf_i = load i32, ptr %inf_p, align 4
  %is_inf = icmp ne i32 %is_inf_i, 0
  br i1 %is_inf, label %do_inf, label %do_area
do_inf:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4
  %nl_b = icmp eq ptr %lights, null
  %ni_b = icmp eq ptr %inf_ids, null
  %inf_bad = or i1 %nl_b, %ni_b
  br i1 %inf_bad, label %ret0, label %inf_start
inf_start:
  %ray_d = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w) ; toward sky
  br label %inf_loop
inf_loop:
  %i = phi i32 [ 0, %inf_start ], [ %i1, %inf_next ]
  %sum = phi <4 x float> [ zeroinitializer, %inf_start ], [ %sum1, %inf_next ]
  %done = icmp sge i32 %i, %n_inf
  br i1 %done, label %ret_inf, label %inf_step
inf_step:
  %i64 = sext i32 %i to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %i64
  %lid = load i32, ptr %idp, align 4
  %lok0 = icmp sge i32 %lid, 0
  %lok1 = icmp slt i32 %lid, %n_lights
  %lok = and i1 %lok0, %lok1
  br i1 %lok, label %inf_eval, label %inf_next
inf_eval:
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  ; v4 Vertex::Le queries the portal at the escaped endpoint ray(1).
  %le_i = call <4 x float> @pbrt_light_le_ray(ptr %lt, %struct.Vec3f %vp, %struct.Vec3f %ray_d, <4 x float> %lams)
  %sum_a = fadd <4 x float> %sum, %le_i
  br label %inf_next
inf_next:
  %sum1 = phi <4 x float> [ %sum, %inf_step ], [ %sum_a, %inf_eval ]
  %i1 = add i32 %i, 1
  br label %inf_loop
ret_inf:
  ret <4 x float> %sum
do_area:
  %lid_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 15
  %lid_a = load i32, ptr %lid_p, align 4
  %lights_pa = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_pa = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights_a = load ptr, ptr %lights_pa, align 8
  %n_lights_a = load i32, ptr %nlights_pa, align 4
  %ok_a0 = icmp sge i32 %lid_a, 0
  %ok_a1 = icmp slt i32 %lid_a, %n_lights_a
  %ok_a2 = icmp ne ptr %lights_a, null
  %ok_a01 = and i1 %ok_a0, %ok_a1
  %ok_a = and i1 %ok_a01, %ok_a2
  br i1 %ok_a, label %eval_area, label %ret0
eval_area:
  %la64 = sext i32 %lid_a to i64
  %lt_a = getelementptr %struct.PbrtLight, ptr %lights_a, i64 %la64
  %ng_p = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 10
  %ng_a = load %struct.Vec3f, ptr %ng_p, align 4
  %uv_pa = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 13
  %uv_a = load %struct.Vec2f, ptr %uv_pa, align 4
  %hit_meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %hit_meshes = load ptr, ptr %hit_meshes_p, align 8
  %le_a = call <4 x float> @pbrt_light_area_hit(ptr %lt_a, ptr %hit_meshes, %struct.Vec3f %vp, %struct.Vec3f %ng_a, %struct.Vec2f %uv_a, %struct.Vec3f %w, <4 x float> %lams)
  ret <4 x float> %le_a
ret0:
  ret <4 x float> zeroinitializer
}

define internal float @vertex_pdf_light(ptr %sc, ptr %cur, ptr %next) nounwind {
entry:
  %pp = alloca float, align 4
  %pd = alloca float, align 4
  %cp_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 7
  %np_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  %cp = load %struct.Vec3f, ptr %cp_p, align 4
  %np = load %struct.Vec3f, ptr %np_p, align 4
  %w0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %np, %struct.Vec3f %cp)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %w0)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %ret0, label %ok_d
ret0:
  ret float 0.0
ok_d:
  %inv_d2 = fdiv float 1.0, %d2
  %inv_d = call float @llvm.sqrt.f32(float %inv_d2)
  %w = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %w0, float %inv_d)

  %inf_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 17
  %is_inf_i = load i32, ptr %inf_p, align 4
  %is_inf = icmp ne i32 %is_inf_i, 0
  br i1 %is_inf, label %do_inf, label %do_fin

do_inf:
  %bvh_b = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21, i32 6
  %wb = load %struct.Bounds3f, ptr %bvh_b, align 4
  %mn = extractvalue %struct.Bounds3f %wb, 0
  %mx = extractvalue %struct.Bounds3f %wb, 1
  %mnx = extractvalue %struct.Vec3f %mn, 0
  %mxx = extractvalue %struct.Vec3f %mx, 0
  %wb_empty = fcmp ugt float %mnx, %mxx
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mn, %struct.Vec3f %mx)
  %ctr = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %sum, float 0.5)
  %diag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx, %struct.Vec3f %ctr)
  %rad0 = call float @pbrt_vec3_len(%struct.Vec3f %diag)
  %rad_positive = fcmp ogt float %rad0, 0.0
  %rad1 = select i1 %rad_positive, float %rad0, float 1.0
  %frad = fsub float %rad1, %rad1
  %rad_bad = fcmp une float %frad, 0.0
  %def_rad = or i1 %wb_empty, %rad_bad
  %rad = select i1 %def_rad, float 1.0, float %rad1
  %r2 = fmul float %rad, %rad
  %pr2 = fmul float f0x40490FDB, %r2
  %pdf_inf = fdiv float 1.0, %pr2
  br label %mul_next

do_fin:
  %lid_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 15
  %lid = load i32, ptr %lid_p, align 4
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %ok_l0 = icmp sge i32 %lid, 0
  %ok_l1 = icmp slt i32 %lid, %n_lights
  %ok_l2 = icmp ne ptr %lights, null
  %ok_l01 = and i1 %ok_l0, %ok_l1
  %ok_l = and i1 %ok_l01, %ok_l2
  br i1 %ok_l, label %eval_fin, label %ret0
eval_fin:
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ng_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 10
  %os_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 16
  %ng = load %struct.Vec3f, ptr %ng_p, align 4
  %os = load i32, ptr %os_p, align 4
  %hit_uv_ptr = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 13
  %hit_uv = load %struct.Vec2f, ptr %hit_uv_ptr, align 4
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %cp, %struct.Vec3f %ng, %struct.Vec3f %w, i32 %os, ptr %pp, ptr %pd, %struct.Vec2f %hit_uv)
  %pdir = load float, ptr %pd, align 4
  %pdf_fin = fmul float %pdir, %inv_d2
  br label %mul_next

mul_next:
  %pdf0 = phi float [ %pdf_inf, %do_inf ], [ %pdf_fin, %eval_fin ]
  %nos_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 16
  %nos = load i32, ptr %nos_p, align 4
  %on_s = icmp ne i32 %nos, 0
  br i1 %on_s, label %do_cos, label %done
do_cos:
  %nng_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 10
  %nng = load %struct.Vec3f, ptr %nng_p, align 4
  %ac = call float @pbrt_abs_dot_normal(%struct.Vec3f %nng, %struct.Vec3f %w)
  %pdf1 = fmul float %pdf0, %ac
  ret float %pdf1
done:
  ret float %pdf0
}

define internal float @vertex_pdf_light_origin(ptr %sc, ptr %power_ls, ptr %cur, ptr %next) nounwind {
entry:
  %pp = alloca float, align 4
  %pd = alloca float, align 4
  %cp_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 7
  %np_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  %cp = load %struct.Vec3f, ptr %cp_p, align 4
  %np = load %struct.Vec3f, ptr %np_p, align 4
  %w0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %np, %struct.Vec3f %cp)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %w0)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %ret0, label %ok_d
ret0:
  ret float 0.0
ok_d:
  %w = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %w0)
  %inf_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 17
  %is_inf_i = load i32, ptr %inf_p, align 4
  %is_inf = icmp ne i32 %is_inf_i, 0
  br i1 %is_inf, label %do_inf, label %do_fin
do_inf:
  %r_inf = call float @infinite_light_density(ptr %sc, ptr %power_ls, %struct.Vec3f %w)
  ret float %r_inf
do_fin:
  %lid_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 15
  %lid = load i32, ptr %lid_p, align 4
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %ok_l0 = icmp sge i32 %lid, 0
  %ok_l1 = icmp slt i32 %lid, %n_lights
  %ok_l2 = icmp ne ptr %lights, null
  %ok_l01 = and i1 %ok_l0, %ok_l1
  %ok_l = and i1 %ok_l01, %ok_l2
  br i1 %ok_l, label %eval_fin, label %ret0
eval_fin:
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ng_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 10
  %os_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 16
  %ng = load %struct.Vec3f, ptr %ng_p, align 4
  %os = load i32, ptr %os_p, align 4
  %hit_uv_ptr = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 13
  %hit_uv = load %struct.Vec2f, ptr %hit_uv_ptr, align 4
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %cp, %struct.Vec3f %ng, %struct.Vec3f %w, i32 %os, ptr %pp, ptr %pd, %struct.Vec2f %hit_uv)
  %ppos = load float, ptr %pp, align 4
  %pmf = call float @pbrt_light_sampler_pmf(ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 %lid)
  %res = fmul float %ppos, %pmf
  ret float %res
}

define internal float @vertex_pdf(ptr %sc, ptr %cur, ptr %prev, ptr %next, <4 x float> %lams) nounwind {
entry:
  %replacement = alloca %struct.PbrtMaterial, align 32
  %cam_pp = alloca float, align 4
  %cam_pd = alloca float, align 4
  %tp = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 0
  %t = load i32, ptr %tp, align 4
  %is_l = icmp eq i32 %t, 1
  br i1 %is_l, label %do_light, label %not_light
do_light:
  %rl = call float @vertex_pdf_light(ptr %sc, ptr %cur, ptr %next)
  ret float %rl
not_light:
  %cp_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 7
  %np_p = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  %cp = load %struct.Vec3f, ptr %cp_p, align 4
  %np = load %struct.Vec3f, ptr %np_p, align 4
  %wn0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %np, %struct.Vec3f %cp)
  %dn2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %wn0)
  %zdn = fcmp ule float %dn2, 0.0
  br i1 %zdn, label %ret0, label %ok_wn
ret0:
  ret float 0.0
ok_wn:
  %wn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wn0)
  %is_cam = icmp eq i32 %t, 0
  br i1 %is_cam, label %do_cam, label %do_surf
do_cam:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %time_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 2
  %time = load float, ptr %time_p, align 4
  call void @pbrt_bdpt_camera_pdf_we_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %cp, %struct.Vec3f %wn, ptr %cam_pp, ptr %cam_pd)
  %cpd = load float, ptr %cam_pd, align 4
  %rc = call float @pbrt_bdpt_vertex_convert_density(ptr %cur, float %cpd, ptr %next)
  ret float %rc
do_surf:
  %has_p = icmp ne ptr %prev, null
  br i1 %has_p, label %ds_go, label %ret0
ds_go:
  %pp_p = getelementptr %struct.BDPTVertex, ptr %prev, i64 0, i32 7
  %pp = load %struct.Vec3f, ptr %pp_p, align 4
  %wp0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pp, %struct.Vec3f %cp)
  %dp2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %wp0)
  %zdp = fcmp ule float %dp2, 0.0
  br i1 %zdp, label %ret0, label %ds_eval
ds_eval:
  %wp = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wp0)
  %is_med = icmp eq i32 %t, 3
  br i1 %is_med, label %eval_phase, label %surface_pdf
eval_phase:
  %phase_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 23
  %phase_g = load float, ptr %phase_p, align 4
  %cosine = call float @pbrt_vec3_dot(%struct.Vec3f %wp, %struct.Vec3f %wn)
  %phase = call float @pbrt_hg_p(float %cosine, float %phase_g)
  %phase_pdf = call float @pbrt_bdpt_vertex_convert_density(ptr %cur, float %phase, ptr %next)
  ret float %phase_pdf
surface_pdf:
  %ns_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 11
  %dpdu_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 12
  %uv_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 13
  %mid_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 14
  %ns = load %struct.Vec3f, ptr %ns_p, align 4
  %dpdu = load %struct.Vec3f, ptr %dpdu_p, align 4
  %uv = load %struct.Vec2f, ptr %uv_p, align 4
  %mid = load i32, ptr %mid_p, align 4
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %texs = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %mok0 = icmp sge i32 %mid, 0
  %mok1 = icmp slt i32 %mid, %n_mats
  %mok2 = icmp ne ptr %mats, null
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %ds_pdf_go, label %ret0
ds_pdf_go:
  %tri_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 19
  %tri = load i32, ptr %tri_p, align 4
  %uvd = call %struct.TextureDiffs @vertex_texture_diffs(ptr %cur)
  %vertex_reg_p = getelementptr %struct.BDPTVertex, ptr %cur, i64 0, i32 18
  %regularize = load i32, ptr %vertex_reg_p, align 4
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  br i1 %force, label %cached, label %evaluate
cached:
  %rho = extractvalue %struct.TextureDiffs %uvd, 0
  call void @pbrt_bsdf_diffuse_spectrum(ptr %replacement, <4 x float> %rho)
  br label %evaluate
evaluate:
  %active_mats = phi ptr [ %replacement, %cached ], [ %mats, %ds_pdf_go ]
  %active_id = phi i32 [ 0, %cached ], [ %mid, %ds_pdf_go ]
  %bpdf = call float @pbrt_bsdf_pdf_diff_reg(ptr %active_mats, i32 %active_id, ptr %texs, %struct.Vec3f %cp, i32 %tri, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %uvd, %struct.Vec3f %wp, %struct.Vec3f %wn, <4 x float> %lams, i32 %regularize)
  %rs = call float @pbrt_bdpt_vertex_convert_density(ptr %cur, float %bpdf, ptr %next)
  ret float %rs
}

; Shared shadow-ray helper skipping Interface (kind == 6) null-scattering boundaries
define dso_local i32 @pbrt_scene_has_interface(ptr %sc) nounwind memory(read) {
entry:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  %empty0 = icmp sle i32 %nm, 0
  %empty1 = icmp eq ptr %mats, null
  %empty = or i1 %empty0, %empty1
  br i1 %empty, label %ret0, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i32 %i, %nm
  br i1 %done, label %ret0, label %chk
chk:
  %i64 = sext i32 %i to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %i64
  %k = load i32, ptr %mp, align 4
  %is_if = icmp eq i32 %k, 6
  br i1 %is_if, label %ret1, label %next
next:
  %i1 = add i32 %i, 1
  br label %loop
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define internal i32 @bdpt_shadow_occluded_slow(ptr readonly captures(none) %sc, %struct.Vec3f %ro0, %struct.Vec3f %rd, float %tmax0, float %ray_time) nounwind noinline cold {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %mats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  br label %loop
loop:
  %ro = phi %struct.Vec3f [ %ro0, %entry ], [ %nro, %pass ]
  %rem_t = phi float [ %tmax0, %entry ], [ %rem_next, %pass ]
  %zrem = fcmp ule float %rem_t, 0.0
  br i1 %zrem, label %ret_vis, label %trace
trace:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float %rem_t, ptr %si, float %ray_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %chk_mat, label %ret_vis
chk_mat:
  %mid_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %mid = load i32, ptr %mid_p, align 4
  %vm0 = icmp sge i32 %mid, 0
  %vm1 = icmp slt i32 %mid, %n_mats
  %vm2 = icmp ne ptr %mats, null
  %vm01 = and i1 %vm0, %vm1
  %valid_m = and i1 %vm01, %vm2
  br i1 %valid_m, label %load_mk, label %ret_occ
load_mk:
  %m64 = sext i32 %mid to i64
  %mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64
  %mk = load i32, ptr %mp, align 4
  %is_if = icmp eq i32 %mk, 6
  br i1 %is_if, label %pass, label %ret_occ
pass:
  %tp = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %thit = load float, ptr %tp, align 4
  %rem_next = fsub float %rem_t, %thit
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %nro = extractvalue %struct.Ray %nray, 0
  br label %loop
ret_occ:
  ret i32 1
ret_vis:
  ret i32 0
}

define dso_local i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %ro0, %struct.Vec3f %rd, float %tmax0, i32 %has_iface, float %ray_time) nounwind {
entry:
  %no_if0 = icmp eq i32 %has_iface, 0
  %no_if = call i1 @llvm.expect.i1(i1 %no_if0, i1 true)
  br i1 %no_if, label %fast, label %slow
fast:
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %occ_f = tail call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd, float %tmax0, float %ray_time)
  ret i32 %occ_f
slow:
  %occ_s = tail call i32 @bdpt_shadow_occluded_slow(ptr %sc, %struct.Vec3f %ro0, %struct.Vec3f %rd, float %tmax0, float %ray_time)
  ret i32 %occ_s
}

define dso_local i32 @pbrt_shadow_occluded(ptr %sc, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind {
entry:
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %r = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, i32 %hi, float 0.0)
  ret i32 %r
}

define internal void @bdpt_vertex_media(ptr %v, i32 %inside, i32 %outside) nounwind alwaysinline {
entry:
  %in = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 21
  %out = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 22
  store i32 %inside, ptr %in, align 4
  store i32 %outside, ptr %out, align 4
  ret void
}

define internal void @bdpt_seed_rng(ptr %rng, ptr %samp_ctx, ptr %fn_1d) nounwind alwaysinline {
entry:
  %seq = call float %fn_1d(ptr %samp_ctx)
  %offset = call float %fn_1d(ptr %samp_ctx)
  call void @pbrt_seed_medium_rng(ptr %rng, float %seq, float %offset)
  ret void
}

define internal <4 x float> @bdpt_attenuation(<4 x float> %sigma, float %distance) nounwind alwaysinline {
entry:
  %dt = call float @llvm.minnum.f32(float %distance, float f0x7F7FFFFF)
  %neg = fneg float %dt
  %s = call <4 x float> @splat4(float %neg)
  %exponent = fmul <4 x float> %sigma, %s
  %r = call <4 x float> @pbrt_fast_exp4(<4 x float> %exponent)
  ret <4 x float> %r
}

; SampleT_maj without emission. Return -1 for termination, 1 for a real
; scattering vertex, or 0 for escape. Shadows never sample a mode. Their
; spectral weights are divided only once after crossing all interfaces.
define internal i32 @bdpt_track_segment(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, <4 x float> %lams, ptr %rng, float %u0, ptr %weight, ptr %inv_weight, ptr %samp_ctx, ptr %fn_1d, ptr %point) nounwind {
entry:
  %iter = alloca %struct.MajorantIter, align 32
  %cache = alloca %struct.MedRayCache, align 32
  %acc_d = alloca %struct.PbrtNanoVDBAccessor, align 8
  %acc_t = alloca %struct.PbrtNanoVDBAccessor, align 8
  %ray = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f %rd, float %limit)
  %d = extractvalue { %struct.Vec3f, float } %ray, 0
  %tmax = extractvalue { %struct.Vec3f, float } %ray, 1
  call void @pbrt_medium_nvdb_accs_init(ptr %med, ptr %acc_d, ptr %acc_t)
  call void @pbrt_medium_iter_init_cached(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %d, float %tmax, <4 x float> %lams, ptr %iter, ptr %cache, i32 0)
  %one = call <4 x float> @splat4(float 1.0)
  %shadow = icmp ne ptr %inv_weight, null
  br label %segment

segment:
  %tm = phi <4 x float> [ %one, %entry ], [ %tail_tm, %tail ]
  %u = phi float [ %u0, %entry ], [ %tail_u, %tail ]
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %valid = extractvalue %struct.MajorantSeg %seg, 3
  %ok = icmp ne i32 %valid, 0
  br i1 %ok, label %begin, label %finish
begin:
  %lo = extractvalue %struct.MajorantSeg %seg, 0
  %hi = extractvalue %struct.MajorantSeg %seg, 1
  %maj = extractvalue %struct.MajorantSeg %seg, 2
  %rate = extractelement <4 x float> %maj, i32 0
  %positive = fcmp ogt float %rate, 0.0
  br i1 %positive, label %step, label %tail

step:
  %t = phi float [ %lo, %begin ], [ %next, %next_event ]
  %ustep = phi float [ %u, %begin ], [ %next_u, %next_event ]
  %tmstep = phi <4 x float> [ %tm, %begin ], [ %one, %next_event ]
  %travel = call float @pbrt_sample_exponential(float %ustep, float %rate)
  %next = fadd float %t, %travel
  %next_u = call float @pbrt_rng_uniform_f32(ptr %rng)
  %in = fcmp olt float %next, %hi
  br i1 %in, label %event, label %tail
tail:
  %tail_t = phi float [ %lo, %begin ], [ %t, %step ]
  %tail_u = phi float [ %u, %begin ], [ %next_u, %step ]
  %before = phi <4 x float> [ %tm, %begin ], [ %tmstep, %step ]
  %distance = fsub float %hi, %tail_t
  %attenuation = call <4 x float> @bdpt_attenuation(<4 x float> %maj, float %distance)
  %tail_tm = fmul <4 x float> %before, %attenuation
  br label %segment

event:
  %dt = fsub float %next, %t
  %atten = call <4 x float> @bdpt_attenuation(<4 x float> %maj, float %dt)
  %ev_tm = fmul <4 x float> %tmstep, %atten
  %mp = call %struct.MediumProps @pbrt_medium_sample_point_ray(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %d, float %next, <4 x float> %lams, ptr %acc_d, ptr %acc_t, ptr %cache)
  %sa = extractvalue %struct.MediumProps %mp, 0
  %ss = extractvalue %struct.MediumProps %mp, 1
  br i1 %shadow, label %null_event, label %choose
choose:
  %a0 = extractelement <4 x float> %sa, i32 0
  %s0 = extractelement <4 x float> %ss, i32 0
  %mode_u = call float %fn_1d(ptr %samp_ctx)
  %mode = call i32 @pbrt_medium_event_mode(float %a0, float %s0, float %rate, float %mode_u)
  switch i32 %mode, label %null_event [ i32 0, label %stop
                                       i32 1, label %apply ]
null_event:
  %tmp = fsub <4 x float> %maj, %sa
  %diff = fsub <4 x float> %tmp, %ss
  %null = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %diff)
  br label %apply
apply:
  %scatter = phi i1 [ true, %choose ], [ false, %null_event ]
  %sigma = phi <4 x float> [ %ss, %choose ], [ %null, %null_event ]
  %sigma0 = extractelement <4 x float> %sigma, i32 0
  %rate_pdf = select i1 %shadow, float %rate, float %sigma0
  %tm0 = extractelement <4 x float> %ev_tm, i32 0
  %pdf = fmul float %tm0, %rate_pdf
  %pdf_ok = fcmp ogt float %pdf, 0.0
  br i1 %pdf_ok, label %update, label %stop
update:
  %den = call <4 x float> @splat4(float %pdf)
  %beta = load <4 x float>, ptr %weight, align 16
  %ev_num = fmul <4 x float> %ev_tm, %sigma
  %ev_ratio = fdiv <4 x float> %ev_num, %den
  %ev_beta = fmul <4 x float> %beta, %ev_ratio
  store <4 x float> %ev_beta, ptr %weight, align 16
  br i1 %scatter, label %record, label %null_check
record:
  %p = call %struct.Vec3f @pbrt_ray_at(%struct.Vec3f %ro, %struct.Vec3f %d, float %next)
  store %struct.Vec3f %p, ptr %point, align 4
  ret i32 1
null_check:
  %empty = call i32 @pbrt_spec_is_black(<4 x float> %ev_beta)
  %black = icmp ne i32 %empty, 0
  br i1 %black, label %stop, label %check_shadow
check_shadow:
  br i1 %shadow, label %ratio, label %next_event
ratio:
  %inv = load <4 x float>, ptr %inv_weight, align 16
  %inv_num = fmul <4 x float> %ev_tm, %maj
  %inv_ratio = fdiv <4 x float> %inv_num, %den
  %new_inv = fmul <4 x float> %inv, %inv_ratio
  store <4 x float> %new_inv, ptr %inv_weight, align 16
  %inv_empty = call i32 @pbrt_spec_is_black(<4 x float> %new_inv)
  %inv_black = icmp ne i32 %inv_empty, 0
  br i1 %inv_black, label %stop, label %next_event
next_event:
  br label %step

finish:
  %hero = extractelement <4 x float> %tm, i32 0
  %hero_ok = fcmp ogt float %hero, 0.0
  br i1 %hero_ok, label %final, label %stop
final:
  %h = call <4 x float> @splat4(float %hero)
  %tail_ratio = fdiv <4 x float> %tm, %h
  %w = load <4 x float>, ptr %weight, align 16
  %last = fmul <4 x float> %w, %tail_ratio
  store <4 x float> %last, ptr %weight, align 16
  %empty_w = call i32 @pbrt_spec_is_black(<4 x float> %last)
  %zero_w = icmp ne i32 %empty_w, 0
  br i1 %zero_w, label %stop, label %final_shadow
final_shadow:
  br i1 %shadow, label %final_inv, label %traversed
final_inv:
  %iw = load <4 x float>, ptr %inv_weight, align 16
  %iw_next = fmul <4 x float> %iw, %tail_ratio
  store <4 x float> %iw_next, ptr %inv_weight, align 16
  %empty_iw = call i32 @pbrt_spec_is_black(<4 x float> %iw_next)
  %zero_iw = icmp ne i32 %empty_iw, 0
  br i1 %zero_iw, label %stop, label %traversed
traversed:
  ret i32 0
stop:
  ret i32 -1
}

; Tr for BDPT and MLT. A single lazily seeded tracking RNG covers every
; transparent boundary. The shade test and the medium see the same shortened
; ray even when the endpoint is an offset area-light interaction.
define dso_local <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %v0, ptr %v1, <4 x float> %lams, ptr %samp_ctx, ptr %fn_1d, i32 %has_iface) nounwind {
entry:
  %path_time_p = getelementptr %struct.BDPTVertex, ptr %v0, i64 0, i32 2
  %ray_time = load float, ptr %path_time_p, align 4
  %si = alloca %struct.SurfaceInteraction, align 32
  %rng = alloca %struct.PbrtRNG, align 8
  %tr = alloca <4 x float>, align 32
  %inv = alloca <4 x float>, align 32
  %bound = alloca float, align 4
  %p0_p = getelementptr inbounds %struct.BDPTVertex, ptr %v0, i64 0, i32 7
  %e0_p = getelementptr inbounds %struct.BDPTVertex, ptr %v0, i64 0, i32 8
  %n0_p = getelementptr inbounds %struct.BDPTVertex, ptr %v0, i64 0, i32 10
  %p1_p = getelementptr inbounds %struct.BDPTVertex, ptr %v1, i64 0, i32 7
  %e1_p = getelementptr inbounds %struct.BDPTVertex, ptr %v1, i64 0, i32 8
  %n1_p = getelementptr inbounds %struct.BDPTVertex, ptr %v1, i64 0, i32 10
  %p0 = load %struct.Vec3f, ptr %p0_p, align 4
  %e0 = load %struct.Vec3f, ptr %e0_p, align 4
  %n0 = load %struct.Vec3f, ptr %n0_p, align 4
  %p1 = load %struct.Vec3f, ptr %p1_p, align 4
  %e1 = load %struct.Vec3f, ptr %e1_p, align 4
  %n1 = load %struct.Vec3f, ptr %n1_p, align 4
  %d01 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p1, %struct.Vec3f %p0)
  %ro0 = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p0, %struct.Vec3f %e0, %struct.Vec3f %n0, %struct.Vec3f %d01)
  %rd0 = call %struct.Vec3f @pbrt_shadow_direction(%struct.Vec3f %ro0, %struct.Vec3f %p1, %struct.Vec3f %e1, %struct.Vec3f %n1)
  %one = call <4 x float> @splat4(float 1.0)
  %x = extractvalue %struct.Vec3f %rd0, 0
  %y = extractvalue %struct.Vec3f %rd0, 1
  %z = extractvalue %struct.Vec3f %rd0, 2
  %zx = fcmp oeq float %x, 0.0
  %zy = fcmp oeq float %y, 0.0
  %zz = fcmp oeq float %z, 0.0
  %zxy = and i1 %zx, %zy
  %zero = and i1 %zxy, %zz
  br i1 %zero, label %clear, label %setup
setup:
  %inside = getelementptr %struct.BDPTVertex, ptr %v0, i64 0, i32 21
  %outside = getelementptr %struct.BDPTVertex, ptr %v0, i64 0, i32 22
  %dn = call float @pbrt_dot_normal(%struct.Vec3f %rd0, %struct.Vec3f %n0)
  %outwards = fcmp ogt float %dn, 0.0
  %initial_p = select i1 %outwards, ptr %outside, ptr %inside
  %initial = load i32, ptr %initial_p, align 4
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %media_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nmedia_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %nmedia = load i32, ptr %nmedia_p, align 4
  %vacuum = icmp uge i32 %initial, %nmedia
  %no_iface = icmp eq i32 %has_iface, 0
  %fast = and i1 %vacuum, %no_iface
  br i1 %fast, label %occluded, label %slow
occluded:
  %blocked = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd0, float f0x3F7FF972, float %ray_time)
  %seen = icmp eq i32 %blocked, 0
  br i1 %seen, label %clear, label %black
clear:
  ret <4 x float> %one
slow:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  %media = load ptr, ptr %media_p, align 8
  store <4 x float> %one, ptr %tr, align 16
  store <4 x float> %one, ptr %inv, align 16
  br label %loop
loop:
  %ro = phi %struct.Vec3f [ %ro0, %slow ], [ %nro, %boundary ]
  %rd = phi %struct.Vec3f [ %rd0, %slow ], [ %nrd, %boundary ]
  %medium = phi i32 [ %initial, %slow ], [ %nmed, %boundary ]
  %seeded = phi i1 [ false, %slow ], [ %is_seeded, %boundary ]
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x3F7FF972, ptr %si, float %ray_time)
  %has_hit = icmp ne i32 %hit, 0
  br i1 %has_hit, label %material, label %begin
material:
  %mid_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %mid = load i32, ptr %mid_p, align 4
  %valid_id = icmp ult i32 %mid, %nm
  %has_mats = icmp ne ptr %mats, null
  %valid = and i1 %valid_id, %has_mats
  br i1 %valid, label %check, label %black
check:
  %material_p = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %mid
  %kind = load i32, ptr %material_p, align 4
  %pass = icmp eq i32 %kind, 6
  %t_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %t_p, align 4
  br i1 %pass, label %begin, label %black
begin:
  %end = phi float [ f0x3F7FF972, %loop ], [ %t, %check ]
  %participating = icmp ult i32 %medium, %nmedia
  br i1 %participating, label %need_seed, label %advance
need_seed:
  br i1 %seeded, label %sample, label %seed
seed:
  call void @bdpt_seed_rng(ptr %rng, ptr %samp_ctx, ptr %fn_1d)
  br label %sample
sample:
  %med = getelementptr %struct.PbrtMedium, ptr %media, i32 %medium
  %exit = call %struct.Vec3f @pbrt_ray_at(%struct.Vec3f %ro, %struct.Vec3f %rd, float %end)
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %exit, %struct.Vec3f %ro)
  %u = call float @pbrt_rng_uniform_f32(ptr %rng)
  %code = call i32 @bdpt_track_segment(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %delta, float 1.0, <4 x float> %lams, ptr %rng, float %u, ptr %tr, ptr %inv, ptr %samp_ctx, ptr %fn_1d, ptr null)
  %traversed = icmp eq i32 %code, 0
  br i1 %traversed, label %advance, label %black
advance:
  %is_seeded = phi i1 [ %seeded, %begin ], [ true, %sample ]
  br i1 %has_hit, label %boundary, label %finish
boundary:
  call void @pbrt_si_inherit_medium(ptr %si, i32 %medium)
  %ray = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f %p1, %struct.Vec3f %e1, %struct.Vec3f %n1, ptr %bound)
  %nro = extractvalue %struct.Ray %ray, 0
  %nrd = extractvalue %struct.Ray %ray, 1
  %nmed = extractvalue %struct.Ray %ray, 3
  br label %loop
finish:
  %through = load <4 x float>, ptr %tr, align 16
  %weight = load <4 x float>, ptr %inv, align 16
  %avg = call float @pbrt_spec_avg(<4 x float> %weight)
  %den = call <4 x float> @splat4(float %avg)
  %result = fdiv <4 x float> %through, %den
  ret <4 x float> %result
black:
  ret <4 x float> zeroinitializer
}

define internal float @bdpt_geometry(ptr %v0, ptr %v1) nounwind {
entry:
  %p0_p = getelementptr %struct.BDPTVertex, ptr %v0, i64 0, i32 7
  %p1_p = getelementptr %struct.BDPTVertex, ptr %v1, i64 0, i32 7
  %p0 = load %struct.Vec3f, ptr %p0_p, align 4
  %p1 = load %struct.Vec3f, ptr %p1_p, align 4
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p0, %struct.Vec3f %p1)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %ret0, label %comp
comp:
  %g0 = fdiv float 1.0, %d2
  %inv_d = call float @llvm.sqrt.f32(float %g0)
  %dn = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %d, float %inv_d)
  %s0_p = getelementptr %struct.BDPTVertex, ptr %v0, i64 0, i32 16
  %s0 = load i32, ptr %s0_p, align 4
  %on0 = icmp ne i32 %s0, 0
  br i1 %on0, label %c0, label %chk1
c0:
  %ns0_p = getelementptr %struct.BDPTVertex, ptr %v0, i64 0, i32 11
  %ns0 = load %struct.Vec3f, ptr %ns0_p, align 4
  %ac0 = call float @pbrt_abs_dot_normal(%struct.Vec3f %ns0, %struct.Vec3f %dn)
  %g1 = fmul float %g0, %ac0
  br label %chk1
chk1:
  %ga = phi float [ %g0, %comp ], [ %g1, %c0 ]
  %s1_p = getelementptr %struct.BDPTVertex, ptr %v1, i64 0, i32 16
  %s1 = load i32, ptr %s1_p, align 4
  %on1 = icmp ne i32 %s1, 0
  br i1 %on1, label %c1, label %chk_vis
c1:
  %ns1_p = getelementptr %struct.BDPTVertex, ptr %v1, i64 0, i32 11
  %ns1 = load %struct.Vec3f, ptr %ns1_p, align 4
  %ac1 = call float @pbrt_abs_dot_normal(%struct.Vec3f %ns1, %struct.Vec3f %dn)
  %g2 = fmul float %ga, %ac1
  br label %chk_vis
chk_vis:
  %gf = phi float [ %ga, %chk1 ], [ %g2, %c1 ]
  ret float %gf
ret0:
  ret float 0.0
}

; ============================================================================
; 5. BDPT Subpath Generation (Generic Sampler Callbacks for BDPT & MLT)
; ============================================================================

; Trace bounces starting at path[1..max_verts-1]; path[0] is already initialized.
; Returns total vertex count in path (1 + bounces).
; Alwaysinline core specialized for direct @pbrt_sampler_get_1d/2d (BDPT) and generic callbacks (MLT).
define internal i32 @bdpt_random_walk_core(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %packet, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr noalias captures(none) %samp_ctx, ptr %fn_1d, ptr %fn_2d, <4 x float> %beta0, float %pdf0, i32 %max_verts, i32 %mode, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, ptr readonly captures(none) %emitter) nounwind alwaysinline {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %med_weight = alloca <4 x float>, align 32
  %med_point = alloca %struct.Vec3f, align 4
  %phase_wi = alloca %struct.Vec3f, align 4
  %replacement = alloca %struct.PbrtMaterial, align 32
  %si = alloca %struct.SurfaceInteraction, align 16
  %projected_ray = alloca %struct.PbrtRayDiff, align 4
  %need_more = icmp sgt i32 %max_verts, 1
  br i1 %need_more, label %setup, label %ret1
ret1:
  ret i32 1
setup:
  %lams = load <4 x float>, ptr %packet, align 16
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %time_p = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 2
  %time = load float, ptr %time_p, align 4
  %med_start_p = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 21
  %med_start = load i32, ptr %med_start_p, align 4
  %media_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %nmedia_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %media = load ptr, ptr %media_p, align 8
  %nmedia = load i32, ptr %nmedia_p, align 4
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %texs = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %reg_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 49
  %walk_reg = load i32, ptr %reg_p, align 4
  %has_textures = icmp ne ptr %texs, null
  %starts_live = icmp ne ptr %ray_diff, null
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  br label %loop

loop:
  %medium = phi i32 [ %med_start, %setup ], [ %surface_med, %next_b ], [ %iface_med, %iface_pass ], [ %medium, %phase_next ]
  ; Separate history for each eye/light walk. Interfaces do not count.
  %live = phi i1 [ %starts_live, %setup ], [ %keep, %next_b ], [ %live, %iface_pass ], [ false, %phase_next ]
  %regularize = phi i32 [ 0, %setup ], [ %reg_next, %next_b ], [ %regularize, %iface_pass ], [ %walk_reg, %phase_next ]
  %idx = phi i32 [ 1, %setup ], [ %idx_next, %next_b ], [ %idx, %iface_pass ], [ %med_idx, %phase_next ]
  %ro = phi %struct.Vec3f [ %ro0, %setup ], [ %nro, %next_b ], [ %iro, %iface_pass ], [ %med_p, %phase_next ]
  %rd = phi %struct.Vec3f [ %rd0, %setup ], [ %nrd, %next_b ], [ %rd, %iface_pass ], [ %med_wi, %phase_next ]
  %beta_current = phi <4 x float> [ %beta0, %setup ], [ %beta_next, %next_b ], [ %beta, %iface_pass ], [ %med_beta, %phase_next ]
  %pdf_fwd = phi float [ %pdf0, %setup ], [ %pdf_fwd_next, %next_b ], [ %pdf_fwd, %iface_pass ], [ %phase_pdf, %phase_next ]

  %blk = call i32 @pbrt_spec_is_black(<4 x float> %beta_current)
  %is_blk = icmp ne i32 %blk, 0
  br i1 %is_blk, label %done_cur, label %trace

trace:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %time)
  %is_hit = icmp ne i32 %hit, 0
  %in_medium = icmp ult i32 %medium, %nmedia
  br i1 %in_medium, label %medium_limit, label %after_medium

medium_limit:
  br i1 %is_hit, label %medium_hit, label %medium_sample
medium_hit:
  %med_t_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %med_t = load float, ptr %med_t_p, align 4
  br label %medium_sample
medium_sample:
  %limit = phi float [ f0x7F800000, %medium_limit ], [ %med_t, %medium_hit ]
  %med = getelementptr %struct.PbrtMedium, ptr %media, i32 %medium
  call void @bdpt_seed_rng(ptr %rng, ptr %samp_ctx, ptr %fn_1d)
  %med_u = call float %fn_1d(ptr %samp_ctx)
  store <4 x float> %beta_current, ptr %med_weight, align 16
  %status = call i32 @bdpt_track_segment(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, <4 x float> %lams, ptr %rng, float %med_u, ptr %med_weight, ptr null, ptr %samp_ctx, ptr %fn_1d, ptr %med_point)
  %med_beta = load <4 x float>, ptr %med_weight, align 16
  switch i32 %status, label %done_cur [ i32 0, label %after_medium
                                        i32 1, label %scatter ]

scatter:
  %med_vertex = getelementptr %struct.BDPTVertex, ptr %path, i32 %idx
  %med_prev = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 -1
  %med_p = load %struct.Vec3f, ptr %med_point, align 4
  %med_light = icmp ne ptr %emitter, null
  %med_first = icmp eq i32 %idx, 1
  %med_gate = and i1 %med_light, %med_first
  br i1 %med_gate, label %check_medium, label %record_medium
check_medium:
  %med_passes = call i1 @pbrt_portal_accepts_first_scatter(ptr %emitter, %struct.Vec3f %med_p)
  br i1 %med_passes, label %record_medium, label %done_cur
record_medium:
  %med_wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %med_g_p = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %med_g = load float, ptr %med_g_p, align 4
  %med_size_p = getelementptr %struct.BDPTVertex, ptr null, i64 1
  %med_size = ptrtoint ptr %med_size_p to i64
  call void @llvm.memset.p0.i64(ptr %med_vertex, i8 0, i64 %med_size, i1 false)
  %mv_time = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 2
  %mv_beta = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 4
  %mv_fwd = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 5
  %mv_p = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 7
  %mv_wo = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 9
  %mv_mat = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 14
  %mv_light = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 15
  %mv_g = getelementptr %struct.BDPTVertex, ptr %med_vertex, i64 0, i32 23
  store i32 3, ptr %med_vertex, align 4
  store float %time, ptr %mv_time, align 4
  store <4 x float> %med_beta, ptr %mv_beta, align 16
  store %struct.Vec3f %med_p, ptr %mv_p, align 4
  store %struct.Vec3f %med_wo, ptr %mv_wo, align 4
  store i32 -1, ptr %mv_mat, align 4
  store i32 -1, ptr %mv_light, align 4
  store float %med_g, ptr %mv_g, align 4
  call void @bdpt_vertex_media(ptr %med_vertex, i32 %medium, i32 %medium)
  %med_pdf_fwd = call float @pbrt_bdpt_vertex_convert_density(ptr %med_prev, float %pdf_fwd, ptr %med_vertex)
  store float %med_pdf_fwd, ptr %mv_fwd, align 4
  %med_idx = add i32 %idx, 1
  %more = icmp slt i32 %med_idx, %max_verts
  br i1 %more, label %phase_sample, label %medium_done
phase_sample:
  %phase_u = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %phase_pdf = call float @pbrt_hg_sample(%struct.Vec3f %med_wo, float %med_g, %struct.Vec2f %phase_u, ptr %phase_wi)
  %phase_ok = fcmp ogt float %phase_pdf, 0.0
  br i1 %phase_ok, label %phase_next, label %medium_done
medium_done:
  ret i32 %med_idx
phase_next:
  ; HG value and sampling PDF coincide.
  %med_wi = load %struct.Vec3f, ptr %phase_wi, align 4
  %phase_rev = call float @pbrt_bdpt_vertex_convert_density(ptr %med_vertex, float %phase_pdf, ptr %med_prev)
  %phase_prev_rev = getelementptr %struct.BDPTVertex, ptr %med_prev, i64 0, i32 6
  store float %phase_rev, ptr %phase_prev_rev, align 4
  br label %loop

after_medium:
  %beta = phi <4 x float> [ %beta_current, %trace ], [ %med_beta, %medium_sample ]
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  ; Capture escaped rays only on camera subpath (mode == 0)
  %is_rad = icmp eq i32 %mode, 0
  br i1 %is_rad, label %add_esc, label %done_cur
add_esc:
  %i64_e = sext i32 %idx to i64
  %ve = getelementptr %struct.BDPTVertex, ptr %path, i64 %i64_e
  %sz_vp = getelementptr %struct.BDPTVertex, ptr null, i64 1
  %sz_v = ptrtoint ptr %sz_vp to i64
  call void @llvm.memset.p0.i64(ptr %ve, i8 0, i64 %sz_v, i1 false)
  call void @bdpt_vertex_media(ptr %ve, i32 %medium, i32 %medium)
  %ve_time = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 2
  store float %time, ptr %ve_time, align 4
  %e_pos = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %rd)
  %e_n = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %ve0 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 0
  %ve2 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 4
  %ve3 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 5
  %ve5 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 7
  %ve8 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 10
  %ve9 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 11
  %ve12 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 14
  %ve13 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 15
  %ve15 = getelementptr %struct.BDPTVertex, ptr %ve, i64 0, i32 17
  store i32 1, ptr %ve0, align 4
  store <4 x float> %beta, ptr %ve2, align 16
  store float %pdf_fwd, ptr %ve3, align 4
  store %struct.Vec3f %e_pos, ptr %ve5, align 4
  store %struct.Vec3f %e_n, ptr %ve8, align 4
  store %struct.Vec3f %e_n, ptr %ve9, align 4
  store i32 -1, ptr %ve12, align 4
  store i32 -2, ptr %ve13, align 4
  store i32 1, ptr %ve15, align 4
  %idx_esc = add i32 %idx, 1
  ret i32 %idx_esc

on_hit:
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  call void @pbrt_si_inherit_medium(ptr %si, i32 %medium)
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %m_ok0 = icmp sge i32 %mat_id0, 0
  %m_ok1 = icmp slt i32 %mat_id0, %n_mats
  %m_ok2 = icmp ne ptr %mats, null
  %m_ok01 = and i1 %m_ok0, %m_ok1
  %m_ok = and i1 %m_ok01, %m_ok2
  %need_uv = and i1 %m_ok, %has_textures
  br i1 %need_uv, label %footprint, label %material

footprint:
  br i1 %live, label %project, label %approximate
project:
  ; Keep the incoming origins intact until mix selection has ruled out
  ; a null interface, which advances them by t rather than projecting.
  %incoming = load %struct.PbrtRayDiff, ptr %ray_diff, align 4
  store %struct.PbrtRayDiff %incoming, ptr %projected_ray, align 4
  %proj = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %projected_ray)
  %uv_proj = extractvalue { %struct.TextureDiffs, i1 } %proj, 0
  %success = extractvalue { %struct.TextureDiffs, i1 } %proj, 1
  br i1 %success, label %material, label %approximate
approximate:
  %uv_approx = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %cam_md, float %diff_scale, ptr %si, float %time)
  br label %material
material:
  %uvd = phi %struct.TextureDiffs [ zeroinitializer, %on_hit ], [ %uv_proj, %project ], [ %uv_approx, %approximate ]
  %can_carry = phi i1 [ false, %on_hit ], [ true, %project ], [ false, %approximate ]
  br i1 %m_ok, label %chk_iface, label %record_surf

chk_iface:
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix = icmp eq i32 %mk0, 9
  %is_mix_e = call i1 @llvm.expect.i1(i1 %is_mix, i1 false)
  br i1 %is_mix_e, label %resolve_mix, label %after_mix
resolve_mix:
  %mat_id_rm = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %texs, ptr %si, %struct.TextureDiffs %uvd)
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %record_surf
resolve_mix_ok:
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mat_id_r = phi i32 [ %mat_id0, %chk_iface ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp = phi ptr [ %mp0, %chk_iface ], [ %mp_rm, %resolve_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_iface ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %boundary, label %apply_bump

boundary:
  br i1 %live, label %skip, label %iface_pass
skip:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %iface_med = extractvalue %struct.Ray %iray, 3
  br label %loop

apply_bump:
  ; GetBSDF selects the wavelength on the resolved material, including
  ; a terminal hit and a hit later rejected by the portal.
  call i1 @pbrt_path_prepare_surface(ptr %mp, ptr %packet, i1 false, i1 false)
  ; Inline bump-map guard: skip cross-module call when material has neither disp nor normal map
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %hb_m = and i32 %f17, -16
  %hb0 = icmp ne i32 %hb_m, 0
  %hb = call i1 @llvm.expect.i1(i1 %hb0, i1 false)
  br i1 %hb, label %do_bump, label %record_surf
do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %texs, ptr %si, %struct.TextureDiffs %uvd)
  br label %record_surf

record_surf:
  %mat_id = phi i32 [ %mat_id0, %material ], [ %mat_id_rm, %resolve_mix ], [ %mat_id_r, %apply_bump ], [ %mat_id_r, %do_bump ]
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_pe_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_pe = load %struct.Vec3f, ptr %si_pe_p, align 4
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %al_id = load i32, ptr %si_al_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %i64 = sext i32 %idx to i64
  %im1 = sub i64 %i64, 1
  %v = getelementptr %struct.BDPTVertex, ptr %path, i64 %i64
  %prev = getelementptr %struct.BDPTVertex, ptr %path, i64 %im1

  %v0 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 0
  %v1 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 1
  %v2 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 4
  %v3 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 5
  %v4 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 6
  %v5 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 7
  %v6 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 8
  %v7 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 9
  %v8 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 10
  %v9 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 11
  %v10 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 12
  %v11 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 13
  %v12 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 14
  %v13 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 15
  %v14 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 16
  %v15 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 17

  %v_time = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 2
  %v_area = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 3
  store float %time, ptr %v_time, align 4
  store float 0.0, ptr %v_area, align 4
  store i32 2, ptr %v0, align 4
  %si_in_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %si_out_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %si_in = load i32, ptr %si_in_p, align 4
  %si_out = load i32, ptr %si_out_p, align 4
  call void @bdpt_vertex_media(ptr %v, i32 %si_in, i32 %si_out)
  store i32 0, ptr %v1, align 4
  store <4 x float> %beta, ptr %v2, align 16
  store float 0.0, ptr %v4, align 4
  store %struct.Vec3f %si_p, ptr %v5, align 4
  store %struct.Vec3f %si_pe, ptr %v6, align 4
  store %struct.Vec3f %si_wo, ptr %v7, align 4
  store %struct.Vec3f %si_n, ptr %v8, align 4
  store %struct.Vec3f %si_ns, ptr %v9, align 4
  store %struct.Vec3f %si_dp, ptr %v10, align 4
  store %struct.Vec2f %si_uv, ptr %v11, align 4
  store i32 %mat_id, ptr %v12, align 4
  store i32 %al_id, ptr %v13, align 4
  store i32 1, ptr %v14, align 4
  ; Keep the same BSDF for connection tests, f and both MIS densities.
  %v16 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 18
  %v17 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 19
  %v18 = getelementptr %struct.BDPTVertex, ptr %v, i64 0, i32 20
  store i32 %regularize, ptr %v16, align 4
  store i32 %si_tri, ptr %v17, align 4
  %known = icmp ult i32 %mat_id, %n_mats
  %valid = and i1 %known, %m_ok
  %override = and i1 %force, %valid
  br i1 %override, label %force_matte, label %record_bsdf
force_matte:
  ; Sample once even at a terminal vertex. Connection and MIS replays
  ; use the cached, texture-independent spectrum in the four UV lanes.
  %rho_uc = call float %fn_1d(ptr %samp_ctx)
  %rho_u = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %rho = call <4 x float> @pbrt_bsdf_rho_sample(ptr %mats, i32 %mat_id, ptr %texs, ptr %si, %struct.TextureDiffs %uvd, <4 x float> %lams, float %rho_uc, %struct.Vec2f %rho_u)
  call void @pbrt_bsdf_diffuse_spectrum(ptr %replacement, <4 x float> %rho)
  %cached = insertvalue %struct.TextureDiffs zeroinitializer, <4 x float> %rho, 0
  br label %record_bsdf
record_bsdf:
  %active_mats = phi ptr [ %replacement, %force_matte ], [ %mats, %record_surf ]
  %active_id = phi i32 [ 0, %force_matte ], [ %mat_id, %record_surf ]
  %foot = phi %struct.TextureDiffs [ %cached, %force_matte ], [ %uvd, %record_surf ]
  ; Keep GetBSDF dimensions in sync even when the first surface is rejected.
  %surf_light = icmp ne ptr %emitter, null
  %surf_first = icmp eq i32 %idx, 1
  %surf_gate = and i1 %surf_light, %surf_first
  br i1 %surf_gate, label %check_surface, label %record_surface
check_surface:
  %surf_passes = call i1 @pbrt_portal_accepts_first_scatter(ptr %emitter, %struct.Vec3f %si_p)
  br i1 %surf_passes, label %record_surface, label %done_cur
record_surface:
  %saved_uv = extractvalue %struct.TextureDiffs %foot, 0
  %saved_dx = extractvalue %struct.TextureDiffs %foot, 1
  %saved_dy = extractvalue %struct.TextureDiffs %foot, 2
  %saved0 = insertvalue %struct.VertexDiffs poison, <4 x float> %saved_uv, 0
  %saved1 = insertvalue %struct.VertexDiffs %saved0, %struct.Vec3f %saved_dx, 1
  %saved = insertvalue %struct.VertexDiffs %saved1, %struct.Vec3f %saved_dy, 2
  store %struct.VertexDiffs %saved, ptr %v18, align 16
  store i32 0, ptr %v15, align 4

  %pf_conv = call float @pbrt_bdpt_vertex_convert_density(ptr %prev, float %pdf_fwd, ptr %v)
  store float %pf_conv, ptr %v3, align 4

  %idx_next = add i32 %idx, 1
  %reached = icmp sge i32 %idx_next, %max_verts
  %m_ok_not = xor i1 %valid, true
  %stop_s = or i1 %reached, %m_ok_not
  br i1 %stop_s, label %done_inc, label %sample_bsdf

sample_bsdf:
  %uc = call float %fn_1d(ptr %samp_ctx)
  %u2 = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %active_mats, i32 %active_id, ptr %texs, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u2, <4 x float> %lams, i32 %mode, i32 %regularize)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3

  %fl_ok = icmp ne i32 %bs_fl, 0
  %pdf_ok = fcmp ogt float %bs_pdf, 0.0
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nfblk = icmp eq i32 %fblk, 0
  %ok0 = and i1 %fl_ok, %pdf_ok
  %ok = and i1 %ok0, %nfblk
  br i1 %ok, label %update_walk, label %done_inc

update_walk:
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %csn = call float @bdpt_correct_shading_normal(%struct.Vec3f %si_n, %struct.Vec3f %si_ns, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, i32 %mode)
  %cos4_b = call <4 x float> @splat4(float %cos_b)
  %pdf4_b = call <4 x float> @splat4(float %bs_pdf)
  %fc_b = fmul <4 x float> %bs_f, %cos4_b
  %weight_b = fdiv <4 x float> %fc_b, %pdf4_b
  %correction = call <4 x float> @splat4(float %csn)
  %corrected_b = fmul <4 x float> %weight_b, %correction
  %beta_next = fmul <4 x float> %beta, %corrected_b

  %sp_b = and i32 %bs_fl, 4
  %is_sp = icmp ne i32 %sp_b, 0
  br i1 %is_sp, label %mark_delta, label %non_delta

non_delta:
  %prop_b = and i32 %bs_fl, 8
  %is_prop = icmp ne i32 %prop_b, 0
  br i1 %is_prop, label %recomp_pf, label %after_pf
recomp_pf:
  %pf_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %active_mats, i32 %active_id, ptr %texs, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %regularize)
  br label %after_pf
after_pf:
  %pf_raw = phi float [ %bs_pdf, %non_delta ], [ %pf_p, %recomp_pf ]
  %pr_raw = call float @pbrt_bsdf_pdf_diff_reg(ptr %active_mats, i32 %active_id, ptr %texs, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %bs_wi, %struct.Vec3f %si_wo, <4 x float> %lams, i32 %regularize)
  br label %next_b

mark_delta:
  store i32 1, ptr %v1, align 4
  br i1 %can_carry, label %specular, label %delta_done
specular:
  %eta = extractvalue %struct.BSDFSample %bs, 4
  %uv_for_spec = extractvalue %struct.TextureDiffs %uvd, 0
  %spawned = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %projected_ray, <4 x float> %uv_for_spec, %struct.Vec3f %bs_wi, i32 %bs_fl, float %eta)
  %continued = load %struct.PbrtRayDiff, ptr %projected_ray, align 4
  store %struct.PbrtRayDiff %continued, ptr %ray_diff, align 4
  br label %delta_done
delta_done:
  %carried = phi i1 [ false, %mark_delta ], [ %spawned, %specular ]
  br label %next_b

next_b:
  %keep = phi i1 [ false, %after_pf ], [ %carried, %delta_done ]
  %pdf_fwd_next = phi float [ %pf_raw, %after_pf ], [ 0.0, %delta_done ]
  %pdf_rev_use = phi float [ %pr_raw, %after_pf ], [ 0.0, %delta_done ]
  %reg_next = select i1 %is_sp, i32 %regularize, i32 %walk_reg
  %pr_conv = call float @pbrt_bdpt_vertex_convert_density(ptr %v, float %pdf_rev_use, ptr %prev)
  %prev_pr_p = getelementptr %struct.BDPTVertex, ptr %prev, i64 0, i32 6
  store float %pr_conv, ptr %prev_pr_p, align 4
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  %surface_med = extractvalue %struct.Ray %nray, 3
  br label %loop

done_cur:
  ret i32 %idx
done_inc:
  ret i32 %idx_next
}

define internal i32 @bdpt_random_walk_direct(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %packet, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr noalias captures(none) %samp_ctx, <4 x float> %beta0, float %pdf0, i32 %max_verts, i32 %mode, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, ptr readonly captures(none) %emitter) nounwind {
entry:
  %r = call i32 @bdpt_random_walk_core(ptr %sc, ptr %packet, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr %samp_ctx, ptr @pbrt_sampler_get_1d, ptr @pbrt_sampler_get_2d, <4 x float> %beta0, float %pdf0, i32 %max_verts, i32 %mode, ptr %path, ptr %cam_md, float %diff_scale, ptr %ray_diff, ptr %emitter)
  ret i32 %r
}

define internal i32 @bdpt_random_walk_generic(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %packet, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr noalias captures(none) %samp_ctx, ptr %fn_1d, ptr %fn_2d, <4 x float> %beta0, float %pdf0, i32 %max_verts, i32 %mode, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, ptr readonly captures(none) %emitter) nounwind {
entry:
  %r = call i32 @bdpt_random_walk_core(ptr %sc, ptr %packet, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, <4 x float> %beta0, float %pdf0, i32 %max_verts, i32 %mode, ptr %path, ptr %cam_md, float %diff_scale, ptr %ray_diff, ptr %emitter)
  ret i32 %r
}

; Camera differentials exist only on the eye walk. Raw-ray callers and
; light paths start with the camera-based approximation instead.
define dso_local ptr @pbrt_bdpt_camera_diffs(ptr captures(none) %sc, %struct.Ray %ray, %struct.Vec2f %pf, %struct.Vec2f %lens, float %time, float %scale, ptr captures(ret: address, provenance) %storage) nounwind {
entry:
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %texs_p, align 8
  %use = icmp ne ptr %texs, null
  br i1 %use, label %generate, label %none
generate:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %lens, float %time, float %scale, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %storage)
  ret ptr %storage
none:
  ret ptr null
}

define internal i32 @bdpt_gen_camera_subpath_core(ptr noalias readonly captures(none) %sc, %struct.Ray %ray, ptr noalias captures(none) %packet, ptr noalias captures(none) %samp_ctx, ptr %fn_1d, ptr %fn_2d, i1 %use_direct, i32 %max_verts, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, float %cached) nounwind alwaysinline {
entry:
  %pdf_pos = alloca float, align 4
  %pdf_dir = alloca float, align 4
  %le0 = icmp sle i32 %max_verts, 0
  br i1 %le0, label %ret0, label %chk_rd
chk_rd:
  %rd = extractvalue %struct.Ray %ray, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret0, label %init
ret0:
  ret i32 0
init:
  %sz_vp = getelementptr %struct.BDPTVertex, ptr null, i64 1
  %sz_v = ptrtoint ptr %sz_vp to i64
  call void @llvm.memset.p0.i64(ptr %path, i8 0, i64 %sz_v, i1 false)
  %ro = extractvalue %struct.Ray %ray, 0
  %one4 = call <4 x float> @splat4(float 1.0)
  %v0 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 0
  %v2 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 4
  %v5 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 7
  %v12 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 14
  %v13 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 15
  store i32 0, ptr %v0, align 4
  store <4 x float> %one4, ptr %v2, align 16
  %ray_medium = extractvalue %struct.Ray %ray, 3
  call void @bdpt_vertex_media(ptr %path, i32 %ray_medium, i32 %ray_medium)
  store %struct.Vec3f %ro, ptr %v5, align 4
  store i32 -1, ptr %v12, align 4
  store i32 -1, ptr %v13, align 4

  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %time_p = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 2
  %area_p = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 3
  %area = call float @parallel_camera_area(ptr %cam)
  %time = extractvalue %struct.Ray %ray, 2
  store float %time, ptr %time_p, align 4
  store float %area, ptr %area_p, align 4
  ; Reuse the accepted realistic primary sample's direction density.
  %replay = fcmp oeq float %cached, 0.0
  br i1 %replay, label %evaluate, label %density
evaluate:
  call void @pbrt_bdpt_camera_pdf_we_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %pdf_pos, ptr %pdf_dir)
  %evaluated = load float, ptr %pdf_dir, align 4
  br label %density
density:
  %pdir = phi float [ %evaluated, %evaluate ], [ %cached, %init ]
  br i1 %use_direct, label %walk_d, label %walk_g
walk_d:
  %nd = call i32 @bdpt_random_walk_direct(ptr %sc, ptr %packet, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %samp_ctx, <4 x float> %one4, float %pdir, i32 %max_verts, i32 0, ptr %path, ptr %cam_md, float %diff_scale, ptr %ray_diff, ptr null)
  br label %walk_done
walk_g:
  %ng = call i32 @bdpt_random_walk_generic(ptr %sc, ptr %packet, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, <4 x float> %one4, float %pdir, i32 %max_verts, i32 0, ptr %path, ptr %cam_md, float %diff_scale, ptr %ray_diff, ptr null)
  br label %walk_done
walk_done:
  %n = phi i32 [ %nd, %walk_d ], [ %ng, %walk_g ]
  ret i32 %n
}

define internal i32 @bdpt_gen_camera_subpath_direct(ptr noalias readonly captures(none) %sc, %struct.Ray %ray, ptr noalias captures(none) %packet, ptr noalias captures(none) %samp, i32 %max_verts, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, float %cached) nounwind {
entry:
  %r = call i32 @bdpt_gen_camera_subpath_core(ptr %sc, %struct.Ray %ray, ptr %packet, ptr %samp, ptr @pbrt_sampler_get_1d, ptr @pbrt_sampler_get_2d, i1 true, i32 %max_verts, ptr %path, ptr %cam_md, float %diff_scale, ptr %ray_diff, float %cached)
  ret i32 %r
}

define dso_local i32 @pbrt_bdpt_gen_camera_subpath(ptr %sc, %struct.Ray %ray, ptr noalias captures(none) %packet, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, i32 %max_verts, ptr %path, ptr captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, float %cached) nounwind {
entry:
  %r = call i32 @bdpt_gen_camera_subpath_core(ptr %sc, %struct.Ray %ray, ptr %packet, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, i1 false, i32 %max_verts, ptr %path, ptr %cam_md, float %diff_scale, ptr %ray_diff, float %cached)
  ret i32 %r
}

define internal i32 @bdpt_gen_light_subpath_core(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, ptr noalias captures(none) %packet, ptr noalias captures(none) %samp_ctx, ptr %fn_1d, ptr %fn_2d, i1 %use_direct, i32 %max_verts, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, float %path_time) nounwind alwaysinline {
entry:
  %p_l_a = alloca float, align 4
  %les = alloca %struct.LightLeSample, align 16
  %le0 = icmp sle i32 %max_verts, 0
  br i1 %le0, label %ret0, label %pick_light
ret0:
  ret i32 0
pick_light:
  %nlights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n_lights = load i32, ptr %nlights_p, align 4
  %nol = icmp sle i32 %n_lights, 0
  br i1 %nol, label %ret0, label %do_samp
do_samp:
  %u_ls = call float %fn_1d(ptr %samp_ctx)
  ; Reuse the conditional fraction inside the selected light. Like v4,
  ; consume only 1D + 2D + 2D even when the light contains multiple faces.
  %pick = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick, 0
  %p_l = load float, ptr %p_l_a, align 4
  %l_ok0 = icmp sge i32 %lid, 0
  %l_ok1 = icmp slt i32 %lid, %n_lights
  %l_ok2 = fcmp ogt float %p_l, 0.0
  %l_ok01 = and i1 %l_ok0, %l_ok1
  %l_ok = and i1 %l_ok01, %l_ok2
  br i1 %l_ok, label %sample_le, label %ret0
sample_le:
  %ul0 = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %ul1 = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %u_tri = extractvalue { i32, float } %pick, 1
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %meshes_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %lights_p, align 8
  %meshes = load ptr, ptr %meshes_p, align 8
  %l_null = icmp eq ptr %lights, null
  br i1 %l_null, label %ret0, label %sample_le_go
sample_le_go:
  %l64 = sext i32 %lid to i64
  %lt = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %l64
  %lams = load <4 x float>, ptr %packet, align 16
  %ok_le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f %ul0, %struct.Vec2f %ul1, float %u_tri, <4 x float> %lams, ptr %les)
  %is_ok = icmp ne i32 %ok_le, 0
  br i1 %is_ok, label %chk_le, label %ret0
chk_le:
  %le_L_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 0
  %le_p_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 1
  %le_d_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 2
  %le_n_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 3
  %le_pp_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 4
  %le_pd_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 5
  %le_hn_p = getelementptr inbounds %struct.LightLeSample, ptr %les, i64 0, i32 6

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
  %g0 = and i1 %pp_pos, %pd_pos
  %good = and i1 %g0, %nlblk
  br i1 %good, label %init_v0, label %ret0

init_v0:
  %sz_vp = getelementptr %struct.BDPTVertex, ptr null, i64 1
  %sz_v = ptrtoint ptr %sz_vp to i64
  call void @llvm.memset.p0.i64(ptr %path, i8 0, i64 %sz_v, i1 false)
  %is_inf_l = call i32 @pbrt_light_is_infinite(ptr %lt)
  %light_med_p = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 10
  %light_med = load i32, ptr %light_med_p, align 4
  %finite_light = icmp eq i32 %is_inf_l, 0
  %light_medium = select i1 %finite_light, i32 %light_med, i32 -1
  call void @bdpt_vertex_media(ptr %path, i32 %light_medium, i32 %light_medium)
  %pl_pos = fmul float %p_l, %le_pp
  %le_err_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 8
  %perr = load %struct.Vec3f, ptr %le_err_p, align 4
  %le_uv_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 9
  %le_uv = load %struct.Vec2f, ptr %le_uv_p, align 4

  %v0 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 0
  %v2 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 4
  %v3 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 5
  %v5 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 7
  %v6 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 8
  %v8 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 10
  %v9 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 11
  %v11 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 13
  %v12 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 14
  %v13 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 15
  %v14 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 16
  %v15 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 0, i32 17

  %time_p = getelementptr %struct.BDPTVertex, ptr %path, i64 0, i32 2
  store float %path_time, ptr %time_p, align 4
  store i32 1, ptr %v0, align 4
  store <4 x float> %le_L, ptr %v2, align 16
  store float %pl_pos, ptr %v3, align 4
  store %struct.Vec3f %le_p, ptr %v5, align 4
  store %struct.Vec3f %perr, ptr %v6, align 4
  store %struct.Vec3f %le_n, ptr %v8, align 4
  store %struct.Vec3f %le_n, ptr %v9, align 4
  store %struct.Vec2f %le_uv, ptr %v11, align 4
  store i32 -1, ptr %v12, align 4
  store i32 %lid, ptr %v13, align 4
  store i32 %le_hn, ptr %v14, align 4
  store i32 %is_inf_l, ptr %v15, align 4

  %has_n = icmp ne i32 %le_hn, 0
  br i1 %has_n, label %area_start, label %nonarea_start
area_start:
  %acos_a = call float @pbrt_abs_dot_normal(%struct.Vec3f %le_n, %struct.Vec3f %le_d)
  %ro_a = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %perr, %struct.Vec3f %le_n, %struct.Vec3f %le_d)
  br label %start_walk
nonarea_start:
  br label %start_walk
start_walk:
  %acos = phi float [ %acos_a, %area_start ], [ 1.0, %nonarea_start ]
  %ro_start = phi %struct.Vec3f [ %ro_a, %area_start ], [ %le_p, %nonarea_start ]
  %denom = fmul float %pl_pos, %le_pd
  %cosine = call <4 x float> @splat4(float %acos)
  %emitted = fmul <4 x float> %le_L, %cosine
  %density = call <4 x float> @splat4(float %denom)
  %beta0 = fdiv <4 x float> %emitted, %density

  br i1 %use_direct, label %walk_d, label %walk_g
walk_d:
  %nvd = call i32 @bdpt_random_walk_direct(ptr %sc, ptr %packet, %struct.Vec3f %ro_start, %struct.Vec3f %le_d, ptr %samp_ctx, <4 x float> %beta0, float %le_pd, i32 %max_verts, i32 1, ptr %path, ptr %cam_md, float %diff_scale, ptr null, ptr %lt)
  br label %walk_done
walk_g:
  %nvg = call i32 @bdpt_random_walk_generic(ptr %sc, ptr %packet, %struct.Vec3f %ro_start, %struct.Vec3f %le_d, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, <4 x float> %beta0, float %le_pd, i32 %max_verts, i32 1, ptr %path, ptr %cam_md, float %diff_scale, ptr null, ptr %lt)
  br label %walk_done
walk_done:
  %nv = phi i32 [ %nvd, %walk_d ], [ %nvg, %walk_g ]

  ; Correct infinite light subpath densities (exact pbrt-v4 lines 1948-1959)
  %is_inf_b = icmp ne i32 %is_inf_l, 0
  br i1 %is_inf_b, label %fix_inf, label %ret_nv
fix_inf:
  %has_v1 = icmp sgt i32 %nv, 1
  br i1 %has_v1, label %fix_v1, label %fix_v0
fix_v1:
  %p1 = getelementptr inbounds %struct.BDPTVertex, ptr %path, i64 1
  %p1_pf = getelementptr inbounds %struct.BDPTVertex, ptr %p1, i64 0, i32 5
  %p1_ng_p = getelementptr inbounds %struct.BDPTVertex, ptr %p1, i64 0, i32 10
  %p1_os_p = getelementptr inbounds %struct.BDPTVertex, ptr %p1, i64 0, i32 16
  %p1_os = load i32, ptr %p1_os_p, align 4
  %p1_ons = icmp ne i32 %p1_os, 0
  br i1 %p1_ons, label %fix_v1_cos, label %fix_v1_st
fix_v1_cos:
  %p1_ng = load %struct.Vec3f, ptr %p1_ng_p, align 4
  %ac_i1 = call float @pbrt_abs_dot_normal(%struct.Vec3f %le_d, %struct.Vec3f %p1_ng)
  %pf_i1 = fmul float %le_pp, %ac_i1
  br label %fix_v1_st
fix_v1_st:
  %pf_i1_f = phi float [ %le_pp, %fix_v1 ], [ %pf_i1, %fix_v1_cos ]
  store float %pf_i1_f, ptr %p1_pf, align 4
  br label %fix_v0
fix_v0:
  %inf_d = call float @infinite_light_density(ptr %sc, ptr %power_ls, %struct.Vec3f %le_d)
  store float %inf_d, ptr %v3, align 4
  br label %ret_nv
ret_nv:
  ret i32 %nv
}

define internal i32 @bdpt_gen_light_subpath_direct(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, ptr noalias captures(none) %packet, ptr noalias captures(none) %samp, i32 %max_verts, ptr noalias captures(none) %path, ptr readonly captures(none) %cam_md, float %diff_scale, float %path_time) nounwind {
entry:
  %r = call i32 @bdpt_gen_light_subpath_core(ptr %sc, ptr %power_ls, ptr %packet, ptr %samp, ptr @pbrt_sampler_get_1d, ptr @pbrt_sampler_get_2d, i1 true, i32 %max_verts, ptr %path, ptr %cam_md, float %diff_scale, float %path_time)
  ret i32 %r
}

define dso_local i32 @pbrt_bdpt_gen_light_subpath(ptr %sc, ptr %power_ls, ptr noalias captures(none) %packet, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, i32 %max_verts, ptr %path, ptr captures(none) %cam_md, float %diff_scale, float %path_time) nounwind {
entry:
  %r = call i32 @bdpt_gen_light_subpath_core(ptr %sc, ptr %power_ls, ptr %packet, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, i1 false, i32 %max_verts, ptr %path, ptr %cam_md, float %diff_scale, float %path_time)
  ret i32 %r
}

; ============================================================================
; 6. Exact Veach MISWeight & ConnectBDPT
; ============================================================================

define internal float @remap0(float %f) nounwind memory(none) alwaysinline {
entry:
  %nz = fcmp one float %f, 0.0
  %r = select i1 %nz, float %f, float 1.0
  ret float %r
}

; A distant light is marked infinite too, but has a delta direction.
define internal i1 @portal_endpoint(ptr %sc, ptr %endpoint) nounwind memory(read) {
entry:
  %flag = getelementptr %struct.BDPTVertex, ptr %endpoint, i64 0, i32 17
  %value = load i32, ptr %flag, align 4
  %infinite = icmp ne i32 %value, 0
  br i1 %infinite, label %check_delta, label %no
check_delta:
  %delta = call i1 @vertex_is_delta_light(ptr %sc, ptr %endpoint)
  br i1 %delta, label %no, label %setup
setup:
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40
  %lights = load ptr, ptr %lights_p, align 8
  %n = load i32, ptr %nlights_p, align 4
  %ids = load ptr, ptr %inf_ids_p, align 8
  %count = load i32, ptr %n_inf_p, align 4
  %has_lights = icmp ne ptr %lights, null
  %has_ids = icmp ne ptr %ids, null
  %ready = and i1 %has_lights, %has_ids
  br i1 %ready, label %loop, label %no
loop:
  %i = phi i32 [ 0, %setup ], [ %next, %advance ]
  %more = icmp slt i32 %i, %count
  br i1 %more, label %read, label %no
read:
  %idx = zext i32 %i to i64
  %idp = getelementptr i32, ptr %ids, i64 %idx
  %id = load i32, ptr %idp, align 4
  %valid = icmp ult i32 %id, %n
  br i1 %valid, label %kind, label %advance
kind:
  %lid = zext i32 %id to i64
  %light = getelementptr %struct.PbrtLight, ptr %lights, i64 %lid
  %k = load i32, ptr %light, align 4
  %portal = icmp eq i32 %k, 8
  br i1 %portal, label %yes, label %advance
advance:
  %next = add i32 %i, 1
  br label %loop
yes:
  ret i1 true
no:
  ret i1 false
}

; Only the s=1 technique uses D. Keep E in the chain of probability ratios.
define internal { i1, float } @portal_ratio(ptr %sc, ptr %power_ls, ptr %light_verts, ptr %pt, ptr %ptm, ptr %sampled, i32 %s, <4 x float> %lams, float %direct_pdf) nounwind {
entry:
  %temp = alloca %struct.BDPTVertex, align 32
  %s1 = icmp eq i32 %s, 1
  br i1 %s1, label %current, label %alternative
current:
  %inactive = fcmp olt float %direct_pdf, 0.0
  br i1 %inactive, label %none, label %check_pdf
check_pdf:
  %valid = fcmp ogt float %direct_pdf, 0.0
  br i1 %valid, label %selected, label %zero
selected:
  %pfp = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 5
  %pf = load float, ptr %pfp, align 4
  %pdf = call float @remap0(float %pf)
  %inverse = fdiv float %pdf, %direct_pdf
  %selected_ratio = insertvalue { i1, float } { i1 true, float 0.0 }, float %inverse, 1
  ret { i1, float } %selected_ratio
alternative:
  %s0 = icmp eq i32 %s, 0
  %endpoint = select i1 %s0, ptr %pt, ptr %light_verts
  %needed = call i1 @portal_endpoint(ptr %sc, ptr %endpoint)
  br i1 %needed, label %choose, label %none
choose:
  br i1 %s0, label %escape, label %emit
escape:
  %ngp = getelementptr %struct.BDPTVertex, ptr %pt, i64 0, i32 10
  %ng = load %struct.Vec3f, ptr %ngp, align 4
  %sky = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %ng)
  %reverse = getelementptr %struct.BDPTVertex, ptr %pt, i64 0, i32 6
  br label %evaluate
emit:
  %first = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 1
  %second = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 2
  %s2 = icmp eq i32 %s, 2
  %next = select i1 %s2, ptr %pt, ptr %second
  %wop = getelementptr %struct.BDPTVertex, ptr %first, i64 0, i32 9
  %wo = load %struct.Vec3f, ptr %wop, align 4
  %forward = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 0, i32 5
  ; Reconstruct the camera-facing side for the receiver offset. Preserve
  ; the light subpath and its original direction to the sampled sky.
  %pp = getelementptr %struct.BDPTVertex, ptr %first, i64 0, i32 7
  %qp = getelementptr %struct.BDPTVertex, ptr %next, i64 0, i32 7
  %p = load %struct.Vec3f, ptr %pp, align 4
  %q = load %struct.Vec3f, ptr %qp, align 4
  %toward = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %q, %struct.Vec3f %p)
  %size = ptrtoint ptr getelementptr (%struct.BDPTVertex, ptr null, i64 1) to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %temp, ptr %first, i64 %size, i1 false)
  %temp_wo = getelementptr %struct.BDPTVertex, ptr %temp, i64 0, i32 9
  store %struct.Vec3f %toward, ptr %temp_wo, align 4
  br label %evaluate
evaluate:
  %receiver = phi ptr [ %ptm, %escape ], [ %temp, %emit ]
  %wi = phi %struct.Vec3f [ %sky, %escape ], [ %wo, %emit ]
  %address = phi ptr [ %reverse, %escape ], [ %forward, %emit ]
  %raw = load float, ptr %address, align 4
  %e = call float @remap0(float %raw)
  %ref = call %struct.Vec3f @pbrt_bdpt_light_origin(ptr %sc, ptr %receiver, <4 x float> %lams)
  %d = call float @infinite_mixture(ptr %sc, ptr %power_ls, %struct.Vec3f %ref, %struct.Vec3f %wi, i1 false, i32 -1, float 0.0)
  %positive = fcmp ogt float %d, 0.0
  br i1 %positive, label %divide, label %zero
divide:
  %ratio = fdiv float %d, %e
  %other_ratio = insertvalue { i1, float } { i1 true, float 0.0 }, float %ratio, 1
  ret { i1, float } %other_ratio
none:
  ret { i1, float } { i1 true, float 1.0 }
zero:
  ; D=0 removes the strategy. Keep a neutral factor even for infinite ri.
  ret { i1, float } { i1 false, float 1.0 }
}

define hidden float @pbrt_bdpt_mis_weight(ptr readonly captures(none) %sc, ptr readonly captures(none) %power_ls, ptr captures(none) %light_verts, ptr captures(none) %cam_verts, ptr captures(none) %sampled, i32 %s, i32 %t, <4 x float> %lams, float %camera_pdf, float %splat_sc, float %direct_pdf) nounwind {
entry:
  %st = add nsw i32 %s, %t
  %is2 = icmp eq i32 %st, 2
  br i1 %is2, label %ret1, label %setup
ret1:
  ret float 1.0

setup:
  %has_qs = icmp sgt i32 %s, 0
  %has_pt = icmp sgt i32 %t, 0
  %has_qsm = icmp sgt i32 %s, 1
  %has_ptm = icmp sgt i32 %t, 1
  %sm1 = sub nsw i32 %s, 1
  %tm1 = sub nsw i32 %t, 1
  %sm2 = sub nsw i32 %s, 2
  %tm2 = sub nsw i32 %t, 2
  %sm1_64 = sext i32 %sm1 to i64
  %tm1_64 = sext i32 %tm1 to i64
  %sm2_64 = sext i32 %sm2 to i64
  %tm2_64 = sext i32 %tm2 to i64
  %qs0 = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 %sm1_64
  %pt0 = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm1_64
  %qsm0 = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 %sm2_64
  %ptm0 = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm2_64
  %qs_arr = select i1 %has_qs, ptr %qs0, ptr null
  %pt_arr = select i1 %has_pt, ptr %pt0, ptr null
  %qsm = select i1 %has_qsm, ptr %qsm0, ptr null
  %ptm = select i1 %has_ptm, ptr %ptm0, ptr null

  ; Select the sampled endpoint directly instead of copying the path vertex.
  %is_s1 = icmp eq i32 %s, 1
  %is_t1 = icmp eq i32 %t, 1
  %qs = select i1 %is_s1, ptr %sampled, ptr %qs_arr
  %pt = select i1 %is_t1, ptr %sampled, ptr %pt_arr

  ; Backup & clear delta on pt and qs
  br i1 %has_pt, label %clr_pt_d, label %after_pt_d
clr_pt_d:
  %pt_dp = getelementptr inbounds %struct.BDPTVertex, ptr %pt, i64 0, i32 1
  %bak_pt_d = load i32, ptr %pt_dp, align 4
  store i32 0, ptr %pt_dp, align 4
  br label %after_pt_d
after_pt_d:
  %saved_pt_d = phi i32 [ 0, %setup ], [ %bak_pt_d, %clr_pt_d ]
  br i1 %has_qs, label %clr_qs_d, label %after_qs_d
clr_qs_d:
  %qs_dp = getelementptr inbounds %struct.BDPTVertex, ptr %qs, i64 0, i32 1
  %bak_qs_d = load i32, ptr %qs_dp, align 4
  store i32 0, ptr %qs_dp, align 4
  br label %after_qs_d
after_qs_d:
  %saved_qs_d = phi i32 [ 0, %after_pt_d ], [ %bak_qs_d, %clr_qs_d ]

  ; Update pt->pdf_rev
  br i1 %has_pt, label %upd_pt_pr, label %after_pt_pr
upd_pt_pr:
  %pt_prp = getelementptr inbounds %struct.BDPTVertex, ptr %pt, i64 0, i32 6
  %bak_pt_pr = load float, ptr %pt_prp, align 4
  br i1 %has_qs, label %pt_pr_s, label %pt_pr_0
pt_pr_s:
  %np_pt_se = call float @vertex_pdf(ptr %sc, ptr %qs, ptr %qsm, ptr %pt, <4 x float> %lams)
  br label %pt_pr_st
pt_pr_0:
  %np_pt_0 = call float @vertex_pdf_light_origin(ptr %sc, ptr %power_ls, ptr %pt, ptr %ptm)
  br label %pt_pr_st
pt_pr_st:
  %np_pt = phi float [ %np_pt_se, %pt_pr_s ], [ %np_pt_0, %pt_pr_0 ]
  store float %np_pt, ptr %pt_prp, align 4
  br label %after_pt_pr
after_pt_pr:
  %saved_pt_pr = phi float [ 0.0, %after_qs_d ], [ %bak_pt_pr, %pt_pr_st ]

  ; Update ptm->pdf_rev
  br i1 %has_ptm, label %upd_ptm_pr, label %after_ptm_pr
upd_ptm_pr:
  %ptm_prp = getelementptr inbounds %struct.BDPTVertex, ptr %ptm, i64 0, i32 6
  %bak_ptm_pr = load float, ptr %ptm_prp, align 4
  br i1 %has_qs, label %ptm_pr_s, label %ptm_pr_0
ptm_pr_s:
  %np_ptm_s = call float @vertex_pdf(ptr %sc, ptr %pt, ptr %qs, ptr %ptm, <4 x float> %lams)
  br label %ptm_pr_st
ptm_pr_0:
  %np_ptm_0 = call float @vertex_pdf_light(ptr %sc, ptr %pt, ptr %ptm)
  br label %ptm_pr_st
ptm_pr_st:
  %np_ptm = phi float [ %np_ptm_s, %ptm_pr_s ], [ %np_ptm_0, %ptm_pr_0 ]
  store float %np_ptm, ptr %ptm_prp, align 4
  br label %after_ptm_pr
after_ptm_pr:
  %saved_ptm_pr = phi float [ 0.0, %after_pt_pr ], [ %bak_ptm_pr, %ptm_pr_st ]

  ; Update qs->pdf_rev
  br i1 %has_qs, label %upd_qs_pr, label %after_qs_pr
upd_qs_pr:
  %qs_prp = getelementptr inbounds %struct.BDPTVertex, ptr %qs, i64 0, i32 6
  %bak_qs_pr = load float, ptr %qs_prp, align 4
  br i1 %is_t1, label %qs_pr_cached, label %qs_pr_eval
qs_pr_cached:
  %np_qs_c = call float @pbrt_bdpt_vertex_convert_density(ptr %pt, float %camera_pdf, ptr %qs)
  br label %qs_pr_st
qs_pr_eval:
  %np_qs_e = call float @vertex_pdf(ptr %sc, ptr %pt, ptr %ptm, ptr %qs, <4 x float> %lams)
  br label %qs_pr_st
qs_pr_st:
  %np_qs = phi float [ %np_qs_c, %qs_pr_cached ], [ %np_qs_e, %qs_pr_eval ]
  store float %np_qs, ptr %qs_prp, align 4
  br label %after_qs_pr
after_qs_pr:
  %saved_qs_pr = phi float [ 0.0, %after_ptm_pr ], [ %bak_qs_pr, %qs_pr_st ]

  ; Update qsm->pdf_rev
  br i1 %has_qsm, label %upd_qsm_pr, label %after_qsm_pr
upd_qsm_pr:
  %qsm_prp = getelementptr inbounds %struct.BDPTVertex, ptr %qsm, i64 0, i32 6
  %bak_qsm_pr = load float, ptr %qsm_prp, align 4
  %np_qsm = call float @vertex_pdf(ptr %sc, ptr %qs, ptr %pt, ptr %qsm, <4 x float> %lams)
  store float %np_qsm, ptr %qsm_prp, align 4
  br label %after_qsm_pr
after_qsm_pr:
  %saved_qsm_pr = phi float [ 0.0, %after_qs_pr ], [ %bak_qsm_pr, %upd_qsm_pr ]

  %correction = call { i1, float } @portal_ratio(ptr %sc, ptr %power_ls, ptr %light_verts, ptr %pt, ptr %ptm, ptr %sampled, i32 %s, <4 x float> %lams, float %direct_pdf)
  ; E/D may underflow to zero even for a valid direct sample.
  %direct_possible = extractvalue { i1, float } %correction, 0
  %ratio = extractvalue { i1, float } %correction, 1
  %s0 = icmp eq i32 %s, 0

  ; Camera subpath loop: for i = t-1 down to 1 (only runs when t >= 2, so is_t1 is always false)
  br label %cam_loop
cam_loop:
  %ci = phi i32 [ %tm1, %after_qsm_pr ], [ %ci_next, %cam_step ]
  %ri_c = phi float [ 1.0, %after_qsm_pr ], [ %ri_c2, %cam_step ]
  %sum_c = phi float [ 0.0, %after_qsm_pr ], [ %sum_c1, %cam_step ]
  %cdone = icmp sle i32 %ci, 0
  br i1 %cdone, label %light_loop, label %cam_step
cam_step:
  %ci64 = sext i32 %ci to i64
  %cim1 = sub nsw i64 %ci64, 1
  %cv = getelementptr inbounds %struct.BDPTVertex, ptr %cam_verts, i64 %ci64
  %cvm = getelementptr inbounds %struct.BDPTVertex, ptr %cam_verts, i64 %cim1
  %cv_pfp = getelementptr inbounds %struct.BDPTVertex, ptr %cv, i64 0, i32 5
  %cv_prp = getelementptr inbounds %struct.BDPTVertex, ptr %cv, i64 0, i32 6
  %cv_dp = getelementptr inbounds %struct.BDPTVertex, ptr %cv, i64 0, i32 1
  %cvm_dp = getelementptr inbounds %struct.BDPTVertex, ptr %cvm, i64 0, i32 1
  %cv_pf = load float, ptr %cv_pfp, align 4
  %cv_pr = load float, ptr %cv_prp, align 4
  %cv_d = load i32, ptr %cv_dp, align 4
  %cvm_d = load i32, ptr %cvm_dp, align 4
  %r_num = call float @remap0(float %cv_pr)
  %r_den = call float @remap0(float %cv_pf)
  %r_rat = fdiv float %r_num, %r_den
  %ri_c1 = fmul float %ri_c, %r_rat
  %is_i1 = icmp eq i32 %ci, 1
  %scaled_c = fdiv float %ri_c1, %splat_sc
  %ri_c2 = select i1 %is_i1, float %scaled_c, float %ri_c1
  %nd0 = icmp eq i32 %cv_d, 0
  %nd1 = icmp eq i32 %cvm_d, 0
  %both_nd = and i1 %nd0, %nd1
  %at_end = icmp eq i32 %ci, %tm1
  %direct_c = and i1 %s0, %at_end
  %weighted_c = fmul float %ri_c2, %ratio
  %term_c = select i1 %direct_c, float %weighted_c, float %ri_c2
  %valid_c = select i1 %direct_c, i1 %direct_possible, i1 true
  %add_c = and i1 %both_nd, %valid_c
  %sum_ca = fadd float %sum_c, %term_c
  %sum_c1 = select i1 %add_c, float %sum_ca, float %sum_c
  %ci_next = sub nsw i32 %ci, 1
  br label %cam_loop

  ; Light subpath loop: for i = s-1 down to 0 (if s==1, only iteration is li==0 -> use %sampled)
light_loop:
  %li = phi i32 [ %sm1, %cam_loop ], [ %li_next, %dl_join ]
  %ri_l = phi float [ 1.0, %cam_loop ], [ %ri_l1, %dl_join ]
  %sum_l = phi float [ %sum_c, %cam_loop ], [ %sum_l1, %dl_join ]
  %ldone = icmp slt i32 %li, 0
  br i1 %ldone, label %finish_sum, label %light_step
light_step:
  %li64 = sext i32 %li to i64
  %lv_arr = getelementptr inbounds %struct.BDPTVertex, ptr %light_verts, i64 %li64
  %lv = select i1 %is_s1, ptr %sampled, ptr %lv_arr
  %lv_pfp = getelementptr inbounds %struct.BDPTVertex, ptr %lv, i64 0, i32 5
  %lv_prp = getelementptr inbounds %struct.BDPTVertex, ptr %lv, i64 0, i32 6
  %lv_dp = getelementptr inbounds %struct.BDPTVertex, ptr %lv, i64 0, i32 1
  %lv_pf = load float, ptr %lv_pfp, align 4
  %lv_pr = load float, ptr %lv_prp, align 4
  %lv_d = load i32, ptr %lv_dp, align 4
  %lr_num = call float @remap0(float %lv_pr)
  %lr_den = call float @remap0(float %lv_pf)
  %lr_rat = fdiv float %lr_num, %lr_den
  %ri_l1 = fmul float %ri_l, %lr_rat
  %gt0 = icmp sgt i32 %li, 0
  br i1 %gt0, label %dl_prev, label %dl_v0
dl_prev:
  %lim1 = sub nsw i64 %li64, 1
  %lvm = getelementptr inbounds %struct.BDPTVertex, ptr %light_verts, i64 %lim1
  %lvm_dp = getelementptr inbounds %struct.BDPTVertex, ptr %lvm, i64 0, i32 1
  %lvm_d = load i32, ptr %lvm_dp, align 4
  %dlp_b = icmp ne i32 %lvm_d, 0
  br label %dl_join
dl_v0:
  %dl0_b = call i1 @vertex_is_delta_light(ptr %sc, ptr %lv)
  br label %dl_join
dl_join:
  %dl_prev_b = phi i1 [ %dlp_b, %dl_prev ], [ %dl0_b, %dl_v0 ]
  %lnd0 = icmp eq i32 %lv_d, 0
  %lnd1 = xor i1 %dl_prev_b, true
  %lboth = and i1 %lnd0, %lnd1
  %direct_l = icmp eq i32 %li, 1
  %weighted_l = fmul float %ri_l1, %ratio
  %term_l = select i1 %direct_l, float %weighted_l, float %ri_l1
  %valid_l = select i1 %direct_l, i1 %direct_possible, i1 true
  %add_l = and i1 %lboth, %valid_l
  %sum_la = fadd float %sum_l, %term_l
  %sum_l1 = select i1 %add_l, float %sum_la, float %sum_l
  %li_next = sub nsw i32 %li, 1
  br label %light_loop

finish_sum:
  %weighted_s1 = fmul float %sum_l, %ratio
  %corrected = select i1 %is_s1, float %weighted_s1, float %sum_l
  %sum_t1 = fmul float %corrected, %splat_sc
  %sum_fin = select i1 %is_t1, float %sum_t1, float %corrected
  %one_p = fadd float 1.0, %sum_fin
  %w_raw = fdiv float 1.0, %one_p
  ; Guard NaN/Inf -> 0
  %sw = fsub float %w_raw, %w_raw
  %finite = fcmp oeq float %sw, 0.0
  %possible = select i1 %is_s1, i1 %direct_possible, i1 true
  %w_ok = and i1 %finite, %possible
  %w_fin = select i1 %w_ok, float %w_raw, float 0.0

  ; Restore mutated pdf_rev/delta fields in reverse order
  br i1 %has_qsm, label %res_qsm, label %r_chk_qs
res_qsm:
  %rqsm_p = getelementptr inbounds %struct.BDPTVertex, ptr %qsm, i64 0, i32 6
  store float %saved_qsm_pr, ptr %rqsm_p, align 4
  br label %r_chk_qs
r_chk_qs:
  br i1 %has_qs, label %res_qs, label %r_chk_ptm
res_qs:
  %rqs_p = getelementptr inbounds %struct.BDPTVertex, ptr %qs, i64 0, i32 6
  store float %saved_qs_pr, ptr %rqs_p, align 4
  br label %r_chk_ptm
r_chk_ptm:
  br i1 %has_ptm, label %res_ptm, label %r_chk_pt
res_ptm:
  %rptm_p = getelementptr inbounds %struct.BDPTVertex, ptr %ptm, i64 0, i32 6
  store float %saved_ptm_pr, ptr %rptm_p, align 4
  br label %r_chk_pt
r_chk_pt:
  br i1 %has_pt, label %res_pt, label %r_chk_d
res_pt:
  %rpt_p = getelementptr inbounds %struct.BDPTVertex, ptr %pt, i64 0, i32 6
  store float %saved_pt_pr, ptr %rpt_p, align 4
  br label %r_chk_d
r_chk_d:
  br i1 %has_qs, label %res_qsd, label %r_chk_ptd
res_qsd:
  %rqsd_p = getelementptr inbounds %struct.BDPTVertex, ptr %qs, i64 0, i32 1
  store i32 %saved_qs_d, ptr %rqsd_p, align 4
  br label %r_chk_ptd
r_chk_ptd:
  br i1 %has_pt, label %res_ptd, label %ret_w
res_ptd:
  %rptd_p = getelementptr inbounds %struct.BDPTVertex, ptr %pt, i64 0, i32 1
  store i32 %saved_pt_d, ptr %rptd_p, align 4
  br label %ret_w
ret_w:
  ret float %w_fin
}

define internal <4 x float> @bdpt_connect_core(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, <4 x float> %lams, ptr noalias captures(none) %light_verts, ptr noalias captures(none) %cam_verts, i32 %s, i32 %t, ptr noalias captures(none) %samp_ctx, ptr %fn_1d, ptr %fn_2d, ptr noalias writeonly captures(none) %out_praster, ptr noalias writeonly captures(none) %out_has_praster, i32 %has_iface, float %splat_sc, ptr %out_mis) nounwind alwaysinline {
entry:
  %sampled = alloca %struct.BDPTVertex, align 16
  %cs = alloca %struct.BDPTCameraWiSample, align 8
  %p_l_a = alloca float, align 4
  %err_a = alloca %struct.Vec3f, align 4
  %nl_a = alloca %struct.Vec3f, align 4

  store i32 0, ptr %out_has_praster, align 4
  ; D3-L3: Guard invalid (s, t) strategy indices (including s == 0 && t == 1, s < 0, t < 1, s == 1 && t == 1)
  %s_neg = icmp slt i32 %s, 0
  %t_lt1 = icmp slt i32 %t, 1
  %s0_t1_a = icmp eq i32 %s, 0
  %s0_t1_b = icmp slt i32 %t, 2
  %s0_bad = and i1 %s0_t1_a, %s0_t1_b
  %s1_t1_a = icmp eq i32 %s, 1
  %s1_t1_b = icmp eq i32 %t, 1
  %s11_bad = and i1 %s1_t1_a, %s1_t1_b
  %st_b0 = or i1 %s_neg, %t_lt1
  %st_b1 = or i1 %s0_bad, %s11_bad
  %st_bad = or i1 %st_b0, %st_b1
  br i1 %st_bad, label %ret_zero, label %init_sampled

init_sampled:
  ; Ignore invalid connections when camera endpoint is already an escaped/light vertex
  %t_gt1 = icmp sgt i32 %t, 1
  %s_ne0 = icmp ne i32 %s, 0
  %chk_inv = and i1 %t_gt1, %s_ne0
  br i1 %chk_inv, label %do_chk_inv, label %dispatch
do_chk_inv:
  %tm1_i = sub i32 %t, 1
  %tm1_i64 = sext i32 %tm1_i to i64
  %ct_i = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm1_i64
  %ct_tp = getelementptr %struct.BDPTVertex, ptr %ct_i, i64 0, i32 0
  %ct_t = load i32, ptr %ct_tp, align 4
  %bad_inf = icmp eq i32 %ct_t, 1
  br i1 %bad_inf, label %ret_zero, label %dispatch

dispatch:
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %is_s0 = icmp eq i32 %s, 0
  br i1 %is_s0, label %case_s0, label %chk_t1
chk_t1:
  %is_t1 = icmp eq i32 %t, 1
  br i1 %is_t1, label %case_t1, label %chk_s1
chk_s1:
  %is_s1 = icmp eq i32 %s, 1
  br i1 %is_s1, label %case_s1, label %case_general

; --- Strategy s == 0: complete camera subpath hit light ---
case_s0:
  %tm1_0 = sub i32 %t, 1
  %tm2_0 = sub i32 %t, 2
  %tm1_064 = sext i32 %tm1_0 to i64
  %tm2_064 = sext i32 %tm2_0 to i64
  %pt_0 = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm1_064
  %ptm_0 = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm2_064
  %pt0_isl = call i1 @vertex_is_light(ptr %pt_0)
  br i1 %pt0_isl, label %s0_eval, label %ret_zero
s0_eval:
  %le_0 = call <4 x float> @vertex_le(ptr %sc, ptr %pt_0, ptr %ptm_0, <4 x float> %lams)
  %b_0p = getelementptr %struct.BDPTVertex, ptr %pt_0, i64 0, i32 4
  %b_0 = load <4 x float>, ptr %b_0p, align 16
  %L_s0 = fmul <4 x float> %le_0, %b_0
  br label %do_mis

; --- Strategy t == 1: connect light vertex qs to camera ---
case_t1:
  %sm1_1 = sub i32 %s, 1
  %sm1_164 = sext i32 %sm1_1 to i64
  %qs_1 = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 %sm1_164
  %qs1_c = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %sc, ptr %qs_1, <4 x float> %lams)
  br i1 %qs1_c, label %t1_samp, label %ret_zero
t1_samp:
  %u_c1 = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %qs1_pp = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 7
  %qs1_p = load %struct.Vec3f, ptr %qs1_pp, align 4
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %time_p = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 2
  %time = load float, ptr %time_p, align 4
  %ok_c1 = call i32 @pbrt_bdpt_camera_sample_wi_time(ptr %cam, ptr %film, float %time, %struct.Vec3f %qs1_p, %struct.Vec2f %u_c1, ptr %cs)
  %c1_b = icmp ne i32 %ok_c1, 0
  br i1 %c1_b, label %t1_eval, label %ret_zero
t1_eval:
  %cs_wi_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 0
  %cs_dir_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 1
  %cs_pdf_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 2
  %cs_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 3
  %cs_pl_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 4
  %cs_nl_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 5
  %cs_Wi = load float, ptr %cs_wi_p, align 4
  %cs_dir = load %struct.Vec3f, ptr %cs_dir_p, align 4
  %cs_pdf = load float, ptr %cs_pdf_p, align 4
  %cs_pr = load %struct.Vec2f, ptr %cs_pr_p, align 4
  %cs_pl = load %struct.Vec3f, ptr %cs_pl_p, align 4
  %cs_nl = load %struct.Vec3f, ptr %cs_nl_p, align 4
  %cpdf_bad = fcmp ule float %cs_pdf, 0.0
  br i1 %cpdf_bad, label %ret_zero, label %t1_eval_ok
t1_eval_ok:
  %sz_vp_t1 = getelementptr %struct.BDPTVertex, ptr null, i64 1
  %sz_v_t1 = ptrtoint ptr %sz_vp_t1 to i64
  call void @llvm.memset.p0.i64(ptr align 16 %sampled, i8 0, i64 %sz_v_t1, i1 false)
  %cam_medium_p = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 14
  %cam_medium = load i32, ptr %cam_medium_p, align 4
  call void @bdpt_vertex_media(ptr %sampled, i32 %cam_medium, i32 %cam_medium)
  store %struct.Vec2f %cs_pr, ptr %out_praster, align 4
  store i32 1, ptr %out_has_praster, align 4

  %pdf_dir_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 6
  %pdf_dir = load float, ptr %pdf_dir_p, align 4
  %area = call float @parallel_camera_area(ptr %cam)
  %sv_time = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 2
  %sv_area = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 3
  store float %time, ptr %sv_time, align 4
  store float %area, ptr %sv_area, align 4

  %c_beta_s = fdiv float %cs_Wi, %cs_pdf
  %c_beta = call <4 x float> @splat4(float %c_beta_s)
  %sv_t1_0 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 0
  %sv_t1_2 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 4
  %sv_t1_5 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 7
  %sv_t1_8 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 10
  %sv_t1_9 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 11
  %sv_t1_12 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 14
  %sv_t1_13 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 15
  %sv_t1_14 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 16
  store i32 0, ptr %sv_t1_0, align 4
  store <4 x float> %c_beta, ptr %sv_t1_2, align 16
  store %struct.Vec3f %cs_pl, ptr %sv_t1_5, align 4
  store %struct.Vec3f %cs_nl, ptr %sv_t1_8, align 4
  store %struct.Vec3f %cs_nl, ptr %sv_t1_9, align 4
  store i32 -1, ptr %sv_t1_12, align 4
  store i32 -1, ptr %sv_t1_13, align 4
  store i32 1, ptr %sv_t1_14, align 4

  %qs1_bp = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 4
  %qs1_b = load <4 x float>, ptr %qs1_bp, align 16
  %qs1_f = call <4 x float> @vertex_f(ptr %sc, ptr %qs_1, ptr %sampled, <4 x float> %lams, i32 1)
  %lt1_0 = fmul <4 x float> %qs1_b, %qs1_f
  %lt1_1 = fmul <4 x float> %lt1_0, %c_beta

  %qs1_osp = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 16
  %qs1_os = load i32, ptr %qs1_osp, align 4
  %qs1_ons = icmp ne i32 %qs1_os, 0
  br i1 %qs1_ons, label %t1_cos, label %t1_vis_chk
t1_cos:
  %qs1_wop = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 9
  %qs1_ngp = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 10
  %qs1_nsp = getelementptr %struct.BDPTVertex, ptr %qs_1, i64 0, i32 11
  %qs1_wo = load %struct.Vec3f, ptr %qs1_wop, align 4
  %qs1_ng = load %struct.Vec3f, ptr %qs1_ngp, align 4
  %qs1_ns = load %struct.Vec3f, ptr %qs1_nsp, align 4
  %ac_t1 = call float @pbrt_abs_dot_normal(%struct.Vec3f %cs_dir, %struct.Vec3f %qs1_ns)
  %csn_t1 = call float @bdpt_correct_shading_normal(%struct.Vec3f %qs1_ng, %struct.Vec3f %qs1_ns, %struct.Vec3f %qs1_wo, %struct.Vec3f %cs_dir, i32 1)
  %vac_t1 = call <4 x float> @splat4(float %ac_t1)
  %vcsn_t1 = call <4 x float> @splat4(float %csn_t1)
  %projected_t1 = fmul <4 x float> %lt1_1, %vac_t1
  %lt1_c = fmul <4 x float> %projected_t1, %vcsn_t1
  br label %t1_vis_chk
t1_vis_chk:
  %lt1_2 = phi <4 x float> [ %lt1_1, %t1_eval_ok ], [ %lt1_c, %t1_cos ]
  %t1_blk = call i32 @pbrt_spec_is_black(<4 x float> %lt1_2)
  %t1_nb = icmp eq i32 %t1_blk, 0
  br i1 %t1_nb, label %t1_vis, label %ret_zero
t1_vis:
  %tr_t1 = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %qs_1, ptr %sampled, <4 x float> %lams, ptr %samp_ctx, ptr %fn_1d, i32 %has_iface)
  %attenuated_t1 = fmul <4 x float> %lt1_2, %tr_t1
  br label %t1_crop
t1_crop:
  ; Precomputed crop splatScale correction matching pbrt-v4 issue #347
  %vcsc = call <4 x float> @splat4(float %splat_sc)
  %L_t1 = fmul <4 x float> %attenuated_t1, %vcsc
  br label %do_mis

; --- Strategy s == 1: connect camera vertex pt to sampled light ---
case_s1:
  %tm1_s = sub i32 %t, 1
  %tm1_s64 = sext i32 %tm1_s to i64
  %pt_1 = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm1_s64
  %pt1_c = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %sc, ptr %pt_1, <4 x float> %lams)
  br i1 %pt1_c, label %s1_pick, label %ret_zero
s1_pick:
  ; The connection stream similarly consumes only 1D + 2D for SampleLi.
  %u_ls1 = call float %fn_1d(ptr %samp_ctx)
  %pick1 = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %u_ls1, ptr %p_l_a)
  %lid1 = extractvalue { i32, float } %pick1, 0
  %p_l1 = load float, ptr %p_l_a, align 4
  %nlights_p1 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n_lights1 = load i32, ptr %nlights_p1, align 4
  %ok_l10 = icmp sge i32 %lid1, 0
  %ok_l10b = icmp slt i32 %lid1, %n_lights1
  %ok_l11 = fcmp ogt float %p_l1, 0.0
  %ok_l1a = and i1 %ok_l10, %ok_l10b
  %ok_l1 = and i1 %ok_l1a, %ok_l11
  br i1 %ok_l1, label %s1_samp, label %ret_zero
s1_samp:
  %u_l2 = call %struct.Vec2f %fn_2d(ptr %samp_ctx)
  %u_lt1 = extractvalue { i32, float } %pick1, 1
  %lights_p1 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %meshes_p1 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights1 = load ptr, ptr %lights_p1, align 8
  %meshes1 = load ptr, ptr %meshes_p1, align 8
  %l1_null = icmp eq ptr %lights1, null
  br i1 %l1_null, label %ret_zero, label %s1_samp_go
s1_samp_go:
  %l1_64 = sext i32 %lid1 to i64
  %lt1 = getelementptr %struct.PbrtLight, ptr %lights1, i64 %l1_64
  %pt1_nsp = getelementptr %struct.BDPTVertex, ptr %pt_1, i64 0, i32 11
  %pt1_p = call %struct.Vec3f @pbrt_bdpt_light_origin(ptr %sc, ptr %pt_1, <4 x float> %lams)
  %pt1_ns = load %struct.Vec3f, ptr %pt1_nsp, align 4
  %sz_vp_s1 = getelementptr %struct.BDPTVertex, ptr null, i64 1
  %sz_v_s1 = ptrtoint ptr %sz_vp_s1 to i64
  call void @llvm.memset.p0.i64(ptr align 16 %sampled, i8 0, i64 %sz_v_s1, i1 false)
  %sv_s1_uv = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 13
  %ls1 = call %struct.LightLiSample @pbrt_bdpt_sample_li_uv(ptr %lt1, ptr %meshes1, %struct.Vec3f %pt1_p, %struct.Vec3f %pt1_ns, %struct.Vec2f %u_l2, float %u_lt1, <4 x float> %lams, ptr %nl_a, ptr %err_a, ptr %sv_s1_uv)
  %ls1_L = extractvalue %struct.LightLiSample %ls1, 0
  %ls1_wi = extractvalue %struct.LightLiSample %ls1, 1
  %ls1_pdf = extractvalue %struct.LightLiSample %ls1, 2
  %ls1_pl = extractvalue %struct.LightLiSample %ls1, 3
  %nl1 = load %struct.Vec3f, ptr %nl_a, align 4
  %s1_g = call i1 @pbrt_bdpt_direct_sample_valid(ptr %lt1, ptr %pt_1, %struct.LightLiSample %ls1, %struct.Vec3f %nl1)
  br i1 %s1_g, label %s1_eval, label %ret_zero
s1_eval:
  %kind1 = load i32, ptr %lt1, align 4
  %area1 = icmp eq i32 %kind1, 3
  %hn1 = zext i1 %area1 to i32
  %is_inf1 = call i32 @pbrt_light_is_infinite(ptr %lt1)
  %light_med_p = getelementptr %struct.PbrtLight, ptr %lt1, i64 0, i32 10
  %light_med = load i32, ptr %light_med_p, align 4
  %finite_light = icmp eq i32 %is_inf1, 0
  %light_medium = select i1 %finite_light, i32 %light_med, i32 -1
  call void @bdpt_vertex_media(ptr %sampled, i32 %light_medium, i32 %light_medium)
  %perr1 = load %struct.Vec3f, ptr %err_a, align 4
  %den1 = fmul float %ls1_pdf, %p_l1
  %density1 = call <4 x float> @splat4(float %den1)
  %l_beta1 = fdiv <4 x float> %ls1_L, %density1

  %sv_s1_0 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 0
  %sv_s1_2 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 4
  %sv_s1_3 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 5
  %sv_s1_5 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 7
  %sv_s1_6 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 8
  %sv_s1_8 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 10
  %sv_s1_9 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 11
  %sv_s1_12 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 14
  %sv_s1_13 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 15
  %sv_s1_14 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 16
  %sv_s1_15 = getelementptr %struct.BDPTVertex, ptr %sampled, i64 0, i32 17
  store i32 1, ptr %sv_s1_0, align 4
  store <4 x float> %l_beta1, ptr %sv_s1_2, align 16
  store %struct.Vec3f %ls1_pl, ptr %sv_s1_5, align 4
  store %struct.Vec3f %perr1, ptr %sv_s1_6, align 4
  store %struct.Vec3f %nl1, ptr %sv_s1_8, align 4
  store %struct.Vec3f %nl1, ptr %sv_s1_9, align 4
  store i32 -1, ptr %sv_s1_12, align 4
  store i32 %lid1, ptr %sv_s1_13, align 4
  store i32 %hn1, ptr %sv_s1_14, align 4
  store i32 %is_inf1, ptr %sv_s1_15, align 4

  %pf_s1 = call float @vertex_pdf_light_origin(ptr %sc, ptr %power_ls, ptr %sampled, ptr %pt_1)
  store float %pf_s1, ptr %sv_s1_3, align 4

  %pt1_bp = getelementptr %struct.BDPTVertex, ptr %pt_1, i64 0, i32 4
  %pt1_b = load <4 x float>, ptr %pt1_bp, align 16
  %pt1_f = call <4 x float> @vertex_f(ptr %sc, ptr %pt_1, ptr %sampled, <4 x float> %lams, i32 0)
  %ls1_0 = fmul <4 x float> %pt1_b, %pt1_f
  %ls1_1 = fmul <4 x float> %ls1_0, %l_beta1

  %pt1_osp = getelementptr %struct.BDPTVertex, ptr %pt_1, i64 0, i32 16
  %pt1_os = load i32, ptr %pt1_osp, align 4
  %pt1_ons = icmp ne i32 %pt1_os, 0
  br i1 %pt1_ons, label %s1_cos, label %s1_vis_chk
s1_cos:
  %ac_s1 = call float @pbrt_abs_dot_normal(%struct.Vec3f %ls1_wi, %struct.Vec3f %pt1_ns)
  %vac_s1 = call <4 x float> @splat4(float %ac_s1)
  %ls1_c = fmul <4 x float> %ls1_1, %vac_s1
  br label %s1_vis_chk
s1_vis_chk:
  %L_s1 = phi <4 x float> [ %ls1_1, %s1_eval ], [ %ls1_c, %s1_cos ]
  %s1_blk = call i32 @pbrt_spec_is_black(<4 x float> %L_s1)
  %s1_nb = icmp eq i32 %s1_blk, 0
  br i1 %s1_nb, label %s1_vis, label %ret_zero
s1_vis:
  %tr_s1 = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %pt_1, ptr %sampled, <4 x float> %lams, ptr %samp_ctx, ptr %fn_1d, i32 %has_iface)
  %attenuated_s1 = fmul <4 x float> %L_s1, %tr_s1
  %has_portal = call i1 @portal_endpoint(ptr %sc, ptr %sampled)
  br i1 %has_portal, label %s1_pdf, label %s1_finish
s1_pdf:
  %sample_mixture = call float @infinite_mixture(ptr %sc, ptr %power_ls, %struct.Vec3f %pt1_p, %struct.Vec3f %ls1_wi, i1 false, i32 %lid1, float %ls1_pdf)
  br label %s1_finish
s1_finish:
  ; Negative means the sampled strategy needs no portal correction.
  %direct = phi float [ %sample_mixture, %s1_pdf ], [ -1.0, %s1_vis ]
  br label %do_mis

; --- General case: s >= 2 and t >= 2 ---
case_general:
  %sm1_g = sub i32 %s, 1
  %tm1_g = sub i32 %t, 1
  %sm1_g64 = sext i32 %sm1_g to i64
  %tm1_g64 = sext i32 %tm1_g to i64
  %qs_g = getelementptr %struct.BDPTVertex, ptr %light_verts, i64 %sm1_g64
  %pt_g = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 %tm1_g64
  %qsg_c = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %sc, ptr %qs_g, <4 x float> %lams)
  %ptg_c = call i1 @pbrt_bdpt_vertex_is_connectible(ptr %sc, ptr %pt_g, <4 x float> %lams)
  %both_c = and i1 %qsg_c, %ptg_c
  br i1 %both_c, label %gen_eval, label %ret_zero
gen_eval:
  %qsg_bp = getelementptr %struct.BDPTVertex, ptr %qs_g, i64 0, i32 4
  %ptg_bp = getelementptr %struct.BDPTVertex, ptr %pt_g, i64 0, i32 4
  %qsg_b = load <4 x float>, ptr %qsg_bp, align 16
  %ptg_b = load <4 x float>, ptr %ptg_bp, align 16
  %fq = call <4 x float> @vertex_f(ptr %sc, ptr %qs_g, ptr %pt_g, <4 x float> %lams, i32 1)
  %fq_blk = call i32 @pbrt_spec_is_black(<4 x float> %fq)
  %fq_nb = icmp eq i32 %fq_blk, 0
  br i1 %fq_nb, label %gen_eval_fp, label %ret_zero
gen_eval_fp:
  %fp = call <4 x float> @vertex_f(ptr %sc, ptr %pt_g, ptr %qs_g, <4 x float> %lams, i32 0)
  %lg0 = fmul <4 x float> %qsg_b, %fq
  %lg1 = fmul <4 x float> %lg0, %fp
  %lg2 = fmul <4 x float> %lg1, %ptg_b
  %g_blk = call i32 @pbrt_spec_is_black(<4 x float> %lg2)
  %g_nb = icmp eq i32 %g_blk, 0
  br i1 %g_nb, label %gen_g, label %ret_zero
gen_g:
  %gv = call float @bdpt_geometry(ptr %qs_g, ptr %pt_g)
  %gv_pos = fcmp ogt float %gv, 0.0
  br i1 %gv_pos, label %gen_csn, label %ret_zero
gen_csn:
  %qsg_osp = getelementptr %struct.BDPTVertex, ptr %qs_g, i64 0, i32 16
  %qsg_os = load i32, ptr %qsg_osp, align 4
  %qsg_ons = icmp ne i32 %qsg_os, 0
  br i1 %qsg_ons, label %gen_csn_do, label %gen_mul
gen_csn_do:
  %qsg_pp = getelementptr %struct.BDPTVertex, ptr %qs_g, i64 0, i32 7
  %ptg_pp = getelementptr %struct.BDPTVertex, ptr %pt_g, i64 0, i32 7
  %qsg_wop = getelementptr %struct.BDPTVertex, ptr %qs_g, i64 0, i32 9
  %qsg_ngp = getelementptr %struct.BDPTVertex, ptr %qs_g, i64 0, i32 10
  %qsg_nsp = getelementptr %struct.BDPTVertex, ptr %qs_g, i64 0, i32 11
  %qsg_p = load %struct.Vec3f, ptr %qsg_pp, align 4
  %ptg_p = load %struct.Vec3f, ptr %ptg_pp, align 4
  %qsg_wo = load %struct.Vec3f, ptr %qsg_wop, align 4
  %qsg_ng = load %struct.Vec3f, ptr %qsg_ngp, align 4
  %qsg_ns = load %struct.Vec3f, ptr %qsg_nsp, align 4
  %dq2p = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ptg_p, %struct.Vec3f %qsg_p)
  %wq2p = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dq2p)
  %csn_g = call float @bdpt_correct_shading_normal(%struct.Vec3f %qsg_ng, %struct.Vec3f %qsg_ns, %struct.Vec3f %qsg_wo, %struct.Vec3f %wq2p, i32 1)
  %vcsn = call <4 x float> @splat4(float %csn_g)
  %corrected = fmul <4 x float> %lg2, %vcsn
  %corr_black = call i32 @pbrt_spec_is_black(<4 x float> %corrected)
  %corr_valid = icmp eq i32 %corr_black, 0
  br i1 %corr_valid, label %gen_mul, label %ret_zero
gen_mul:
  %corrected_l = phi <4 x float> [ %lg2, %gen_csn ], [ %corrected, %gen_csn_do ]
  %vg = call <4 x float> @splat4(float %gv)
  %tr_g = call <4 x float> @pbrt_bdpt_transmittance(ptr %sc, ptr %qs_g, ptr %pt_g, <4 x float> %lams, ptr %samp_ctx, ptr %fn_1d, i32 %has_iface)
  %vgv = fmul <4 x float> %vg, %tr_g
  %L_gen = fmul <4 x float> %corrected_l, %vgv
  br label %do_mis

; --- Apply MISWeight ---
do_mis:
  %L_raw = phi <4 x float> [ %L_s0, %s0_eval ], [ %L_t1, %t1_crop ], [ %attenuated_s1, %s1_finish ], [ %L_gen, %gen_mul ]
  %camera_pdf = phi float [ 0.0, %s0_eval ], [ %pdf_dir, %t1_crop ], [ 0.0, %s1_finish ], [ 0.0, %gen_mul ]
  %direct_pdf = phi float [ -1.0, %s0_eval ], [ -1.0, %t1_crop ], [ %direct, %s1_finish ], [ -1.0, %gen_mul ]
  %r_blk = call i32 @pbrt_spec_is_black(<4 x float> %L_raw)
  %r_nb = icmp eq i32 %r_blk, 0
  br i1 %r_nb, label %eval_mis, label %ret_zero
eval_mis:
  %mw = call float @pbrt_bdpt_mis_weight(ptr %sc, ptr %power_ls, ptr %light_verts, ptr %cam_verts, ptr %sampled, i32 %s, i32 %t, <4 x float> %lams, float %camera_pdf, float %splat_sc, float %direct_pdf)
  %save_weight = icmp ne ptr %out_mis, null
  br i1 %save_weight, label %save_mis, label %apply_mis
save_mis:
  store float %mw, ptr %out_mis, align 4
  br label %apply_mis
apply_mis:
  %vmw = call <4 x float> @splat4(float %mw)
  %L_out = fmul <4 x float> %L_raw, %vmw
  ret <4 x float> %L_out

ret_zero:
  ret <4 x float> zeroinitializer
}

define internal <4 x float> @bdpt_connect_direct(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, <4 x float> %lams, ptr noalias captures(none) %light_verts, ptr noalias captures(none) %cam_verts, i32 %s, i32 %t, ptr noalias captures(none) %samp, ptr noalias writeonly captures(none) %out_praster, ptr noalias writeonly captures(none) %out_has_praster, i32 %has_iface, float %splat_sc, ptr %out_mis) nounwind {
entry:
  %r = call <4 x float> @bdpt_connect_core(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %samp, ptr @pbrt_sampler_get_1d, ptr @pbrt_sampler_get_2d, ptr %out_praster, ptr %out_has_praster, i32 %has_iface, float %splat_sc, ptr %out_mis)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, ptr %out_praster, ptr %out_has_praster, i32 %has_iface) nounwind {
entry:
  %kind_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %kind = load i32, ptr %kind_p, align 4
  %mlt = icmp eq i32 %kind, 8
  %splat_sc = call float @bdpt_compute_splat_scale(ptr %sc, i1 %mlt)
  %r = call <4 x float> @bdpt_connect_core(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, ptr %out_praster, ptr %out_has_praster, i32 %has_iface, float %splat_sc, ptr null)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bdpt_connect(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, ptr %out_praster, ptr %out_has_praster) nounwind {
entry:
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %r = call <4 x float> @pbrt_bdpt_connect_ex(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %samp_ctx, ptr %fn_1d, ptr %fn_2d, ptr %out_praster, ptr %out_has_praster, i32 %hi)
  ret <4 x float> %r
}

; ============================================================================
; 7. BDPTIntegrator Li & Parallel Tile Render Loop
; ============================================================================

@bdpt_size_error = private unnamed_addr constant [45 x i8] c"BDPT path storage exceeds the available size\00"
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)
declare void @pbrt_error_exit(ptr) noreturn

; Return {camera, light, allocation}. The two disjoint paths each have room
; for maxDepth + 2 vertices. Stack space is only an optimization, not a limit.
define dso_local { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local, i32 %depth) nounwind {
entry:
  %negative = icmp slt i32 %depth, 0
  %md = select i1 %negative, i32 0, i32 %depth
  ; Vertex counts and the loop sentinel (maxDepth + 3) must fit an i32.
  %invalid = icmp sgt i32 %md, 2147483644
  br i1 %invalid, label %fail, label %size
size:
  %wide = zext i32 %md to i64
  %count = add nuw i64 %wide, 2
  %fits = icmp ule i64 %count, 64
  br i1 %fits, label %paths, label %allocate
allocate:
  %both = shl nuw i64 %count, 1
  %end = getelementptr %struct.BDPTVertex, ptr null, i64 %both
  %bytes = ptrtoint ptr %end to i64
  %mem = call ptr @lml_alloc(i64 %bytes)
  %oom = icmp eq ptr %mem, null
  br i1 %oom, label %fail, label %paths
fail:
  call void @pbrt_error_exit(ptr @bdpt_size_error)
  unreachable
paths:
  %cam = phi ptr [ %local, %size ], [ %mem, %allocate ]
  %heap = phi ptr [ null, %size ], [ %mem, %allocate ]
  %light = getelementptr %struct.BDPTVertex, ptr %cam, i64 %count
  %a = insertvalue { ptr, ptr, ptr } poison, ptr %cam, 0
  %b = insertvalue { ptr, ptr, ptr } %a, ptr %light, 1
  %result = insertvalue { ptr, ptr, ptr } %b, ptr %heap, 2
  ret { ptr, ptr, ptr } %result
}

; Depth is capped at five for strategy images. Each RGB film borrows the
; main film's calibration, crop, pixel filter, colour space and save precision.
@.bdpt_strategy_name = private unnamed_addr constant [21 x i8] c"bdpt_d00_s00_t00.exr\00"
@.bdpt_slots = private unnamed_addr constant [39 x i8] c"could not allocate BDPT strategy films\00"
@.bdpt_pixels = private unnamed_addr constant [40 x i8] c"could not allocate BDPT strategy pixels\00"
@.bdpt_splats = private unnamed_addr constant [40 x i8] c"could not allocate BDPT strategy splats\00"
@.bdpt_size = private unnamed_addr constant [32 x i8] c"invalid BDPT strategy film size\00"
declare void @pbrt_report_image_error(ptr, ptr)
declare ptr @lml_alloc_zero(i64)
declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @pbrt_warn(ptr)
declare void @pbrt_film_free(ptr)
declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)

define internal ptr @strategy_film(ptr %films, i32 %s, i32 %depth) nounwind memory(none) alwaysinline {
entry:
  %n = add i32 %depth, 5
  %twice = mul i32 %n, %depth
  %start = lshr i32 %twice, 1
  %index = add i32 %start, %s
  %film = getelementptr %struct.PbrtFilm, ptr %films, i32 %index
  ret ptr %film
}

define internal void @strategy_name(ptr captures(none) %name, i32 %depth, i32 %s, i32 %t) nounwind {
entry:
  call void @llvm.memcpy.p0.p0.i64(ptr %name, ptr @.bdpt_strategy_name, i64 21, i1 false)
  %digit_d = getelementptr i8, ptr %name, i64 7
  %digit_s = getelementptr i8, ptr %name, i64 11
  %digit_t = getelementptr i8, ptr %name, i64 15
  %d8 = trunc i32 %depth to i8
  %s8 = trunc i32 %s to i8
  %t8 = trunc i32 %t to i8
  %cd = add i8 %d8, 48
  %cs = add i8 %s8, 48
  %ct = add i8 %t8, 48
  store i8 %cd, ptr %digit_d, align 1
  store i8 %cs, ptr %digit_s, align 1
  store i8 %ct, ptr %digit_t, align 1
  ret void
}

; A null output is valid only when visualization is disabled. Publish the
; array after all requested films have their own accumulation buffers.
define dso_local i1 @pbrt_bdpt_strategy_films(ptr %sc, ptr captures(none) %out) nounwind {
entry:
  %name = alloca [21 x i8], align 8
  store ptr null, ptr %out, align 8
  %flags_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %depth_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %flags = load i32, ptr %flags_p, align 4
  %max_depth = load i32, ptr %depth_p, align 4
  %bits = and i32 %flags, 3
  %enabled = icmp ne i32 %bits, 0
  %bounded = icmp ule i32 %max_depth, 5
  %visualize = and i1 %enabled, %bounded
  br i1 %visualize, label %allocate, label %disabled
disabled:
  ret i1 true
allocate:
  %levels = add i32 %max_depth, 1
  %end = call ptr @strategy_film(ptr null, i32 0, i32 %levels)
  %bytes = ptrtoint ptr %end to i64
  %films = call ptr @lml_alloc_zero(i64 %bytes)
  %allocated = icmp ne ptr %films, null
  br i1 %allocated, label %init, label %fail
init:
  %source = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %h_p = getelementptr %struct.PbrtFilm, ptr %source, i64 0, i32 1
  %options_p = getelementptr %struct.PbrtFilm, ptr %source, i64 0, i32 8
  %w = load i32, ptr %source, align 4
  %h = load i32, ptr %h_p, align 4
  %options = load i32, ptr %options_p, align 4
  %rgb = and i32 %options, -2056
  %width = zext i32 %w to i64
  %height = zext i32 %h to i64
  %count = mul i64 %width, %height
  %size = shl i64 %count, 5
  %one = getelementptr %struct.PbrtFilm, ptr null, i64 1
  %film_size = ptrtoint ptr %one to i64
  ; Use the same pixel limit as film_init before scaling to byte counts.
  %positive = icmp ne i64 %count, 0
  %fits = icmp ule i64 %count, 268435456
  %valid_size = and i1 %positive, %fits
  br i1 %valid_size, label %level, label %fail
level:
  %depth = phi i32 [ 0, %init ], [ %d1, %next_level ]
  %total = add i32 %depth, 2
  br label %strategy
strategy:
  %s = phi i32 [ 0, %level ], [ %s1, %next ]
  %t = sub i32 %total, %s
  %s1p = icmp eq i32 %s, 1
  %t1p = icmp eq i32 %t, 1
  %skip = and i1 %s1p, %t1p
  br i1 %skip, label %next, label %buffer
buffer:
  %pixels = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %size)
  %ok = icmp ne ptr %pixels, null
  br i1 %ok, label %copy, label %fail
copy:
  %film = call ptr @strategy_film(ptr %films, i32 %s, i32 %depth)
  call void @llvm.memcpy.p0.p0.i64(ptr %film, ptr %source, i64 %film_size, i1 false)
  %dst_options = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %dst_pixels = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %dst_splats = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %dst_aux = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  store i32 %rgb, ptr %dst_options, align 4
  store ptr %pixels, ptr %dst_pixels, align 8
  store ptr null, ptr %dst_splats, align 8
  store ptr null, ptr %dst_aux, align 8
  br i1 %t1p, label %splats, label %next
splats:
  call void @pbrt_film_alloc_splats(ptr %film)
  %splat_buf = load ptr, ptr %dst_splats, align 8
  %splat_ok = icmp ne ptr %splat_buf, null
  br i1 %splat_ok, label %next, label %fail
next:
  %s1 = add i32 %s, 1
  %more = icmp slt i32 %s1, %total
  br i1 %more, label %strategy, label %next_level
next_level:
  %d1 = add i32 %depth, 1
  %deeper = icmp slt i32 %d1, %levels
  br i1 %deeper, label %level, label %done
done:
  store ptr %films, ptr %out, align 8
  ret i1 true
fail:
  %d_fail = phi i32 [ 0, %allocate ], [ 0, %init ], [ %depth, %buffer ], [ %depth, %splats ]
  %s_fail = phi i32 [ 0, %allocate ], [ 0, %init ], [ %s, %buffer ], [ %s, %splats ]
  %t_fail = phi i32 [ 2, %allocate ], [ 2, %init ], [ %t, %buffer ], [ %t, %splats ]
  %reason = phi ptr [ @.bdpt_slots, %allocate ], [ @.bdpt_size, %init ], [ @.bdpt_pixels, %buffer ], [ @.bdpt_splats, %splats ]
  call void @strategy_name(ptr %name, i32 %d_fail, i32 %s_fail, i32 %t_fail)
  call void @pbrt_report_image_error(ptr %name, ptr %reason)
  call i1 @pbrt_bdpt_finish_strategies(ptr %sc, ptr %films, float 1.0, i1 false)
  ret i1 false
}

define dso_local i1 @pbrt_bdpt_finish_strategies(ptr %sc, ptr %films, float %scale, i1 %write) nounwind {
entry:
  %temp = alloca %struct.PbrtScene, align 32
  %name = alloca [21 x i8], align 8
  %saved = alloca i1, align 1
  store i1 true, ptr %saved, align 1
  %allocated = icmp ne ptr %films, null
  br i1 %allocated, label %init, label %done
init:
  %depth_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %max_depth = load i32, ptr %depth_p, align 4
  %one = getelementptr %struct.PbrtFilm, ptr null, i64 1
  %film_size = ptrtoint ptr %one to i64
  %scene_end = getelementptr %struct.PbrtScene, ptr null, i64 1
  %scene_size = ptrtoint ptr %scene_end to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %temp, ptr %sc, i64 %scene_size, i1 false)
  %dst = getelementptr %struct.PbrtScene, ptr %temp, i64 0, i32 1
  br label %level
level:
  %depth = phi i32 [ 0, %init ], [ %d1, %next_level ]
  %total = add i32 %depth, 2
  br label %strategy
strategy:
  %s = phi i32 [ 0, %level ], [ %s1, %next ]
  %film = call ptr @strategy_film(ptr %films, i32 %s, i32 %depth)
  %pixels_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %pixels = load ptr, ptr %pixels_p, align 8
  %present = icmp ne ptr %pixels, null
  br i1 %present, label %check, label %next
check:
  ; Once a write fails, release all remaining films without overwriting files.
  %valid = load i1, ptr %saved, align 1
  %attempt = and i1 %write, %valid
  br i1 %attempt, label %output, label %release
output:
  %t = sub i32 %total, %s
  call void @strategy_name(ptr %name, i32 %depth, i32 %s, i32 %t)
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %film, i64 %film_size, i1 false)
  %result = call i32 @pbrt_scene_write_film(ptr %temp, ptr %name, float %scale)
  %ok = icmp ne i32 %result, 0
  store i1 %ok, ptr %saved, align 1
  br label %release
release:
  call void @pbrt_film_free(ptr %film)
  br label %next
next:
  %s1 = add i32 %s, 1
  %more = icmp slt i32 %s1, %total
  br i1 %more, label %strategy, label %next_level
next_level:
  %d1 = add i32 %depth, 1
  %deeper = icmp sle i32 %d1, %max_depth
  br i1 %deeper, label %level, label %cleanup
cleanup:
  call void @lml_free(ptr %films)
  br label %done
done:
  %status = load i1, ptr %saved, align 1
  ret i1 %status
}

; Reject NaN and infinite spectra before they reach the film.
define internal i1 @finite_spectrum(<4 x float> %v) nounwind memory(none) alwaysinline {
entry:
  %diff = fsub <4 x float> %v, %v
  %finite = fcmp oeq <4 x float> %diff, zeroinitializer
  %all = bitcast <4 x i1> %finite to i4
  %ok = icmp eq i4 %all, -1
  ret i1 %ok
}

define internal <4 x float> @bdpt_li_ex(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %power_ls, %struct.Ray %ray, ptr noalias captures(none) %packet, ptr noalias captures(none) %samp, i32 %has_iface, float %splat_sc, ptr noalias captures(none) %cam_verts, ptr noalias captures(none) %light_verts, ptr readonly captures(none) %cam_md, float %diff_scale, ptr captures(none) %ray_diff, float %cached, float %camera_weight, ptr %strategies, i32 %px, i32 %py, float %filter_weight) nounwind {
entry:
  %pr_new = alloca %struct.Vec2f, align 4
  %has_pr = alloca i32, align 4
  %mis = alloca float, align 4
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %md_raw = load i32, ptr %md_p, align 4
  %md_lt = icmp slt i32 %md_raw, 0
  %max_depth = select i1 %md_lt, i32 0, i32 %md_raw
  %max_cam = add nuw nsw i32 %max_depth, 2
  %max_light = add nuw nsw i32 %max_depth, 1
  %path_time = extractvalue %struct.Ray %ray, 2
  %accepted = fcmp ogt float %camera_weight, 0.0
  br i1 %accepted, label %primary, label %rejected
primary:
  %generated = call i32 @bdpt_gen_camera_subpath_direct(ptr %sc, %struct.Ray %ray, ptr %packet, ptr %samp, i32 %max_cam, ptr %cam_verts, ptr %cam_md, float %diff_scale, ptr %ray_diff, float %cached)
  br label %emit
rejected:
  ; A vignetted primary ray still allows independent t=1 connections.
  store %struct.BDPTVertex zeroinitializer, ptr %cam_verts, align 16
  %time_p = getelementptr %struct.BDPTVertex, ptr %cam_verts, i64 0, i32 2
  store float %path_time, ptr %time_p, align 4
  br label %emit
emit:
  %n_cam = phi i32 [ %generated, %primary ], [ 1, %rejected ]
  %emitted = call i32 @bdpt_gen_light_subpath_direct(ptr %sc, ptr %power_ls, ptr %packet, ptr %samp, i32 %max_light, ptr %light_verts, ptr %cam_md, float %diff_scale, float %path_time)
  ; Both walks share the wavelength PDF. All strategies, including the
  ; independent s=1 draw, use the packet after the light walk.
  %swl = load %struct.SampledWavelengths, ptr %packet, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  ; A direct lighting connection samples its own light when s=1.
  %empty = icmp slt i32 %emitted, 1
  %n_light = select i1 %empty, i32 1, i32 %emitted
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flags_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %flags = load i32, ptr %flags_p, align 4
  %bit = and i32 %flags, 2
  %weighted = icmp ne i32 %bit, 0
  %visualize = icmp ne ptr %strategies, null
  %last_cam = select i1 %visualize, i32 %max_cam, i32 %n_cam
  %camera4 = call <4 x float> @splat4(float %camera_weight)
  br label %t_loop
t_loop:
  %t = phi i32 [ 1, %emit ], [ %t1, %t_next ]
  %total = phi <4 x float> [ zeroinitializer, %emit ], [ %partial, %t_next ]
  %tdone = icmp ugt i32 %t, %last_cam
  %is_t1 = icmp eq i32 %t, 1
  %sensor = icmp ne i32 %t, 1
  %padded = and i1 %visualize, %sensor
  %light_limit = sub i32 %max_cam, %t
  %last_light = select i1 %padded, i32 %light_limit, i32 %n_light
  %camera_path = icmp ule i32 %t, %n_cam
  br i1 %tdone, label %done, label %s_loop
s_loop:
  %s = phi i32 [ 0, %t_loop ], [ %s1, %s_next ]
  %partial = phi <4 x float> [ %total, %t_loop ], [ %result, %s_next ]
  %sdone = icmp ugt i32 %s, %last_light
  br i1 %sdone, label %t_next, label %check
check:
  ; Unsigned depth rejects s+t=1 and avoids overflow on long paths.
  %st = add i32 %s, %t
  %depth = sub i32 %st, 2
  %is_s1 = icmp eq i32 %s, 1
  %both1 = and i1 %is_s1, %is_t1
  %too_long = icmp ugt i32 %depth, %max_depth
  %skip = or i1 %both1, %too_long
  br i1 %skip, label %s_next, label %available
available:
  %light_path = icmp ule i32 %s, %n_light
  %valid = and i1 %camera_path, %light_path
  store i32 0, ptr %has_pr, align 4
  store float 0.0, ptr %mis, align 4
  br i1 %valid, label %connect, label %evaluate
connect:
  %path = call <4 x float> @bdpt_connect_direct(ptr %sc, ptr %power_ls, <4 x float> %lams, ptr %light_verts, ptr %cam_verts, i32 %s, i32 %t, ptr %samp, ptr %pr_new, ptr %has_pr, i32 %has_iface, float %splat_sc, ptr %mis)
  br label %evaluate
evaluate:
  %L = phi <4 x float> [ %path, %connect ], [ zeroinitializer, %available ]
  %written = load i32, ptr %has_pr, align 4
  %raster = icmp ne i32 %written, 0
  %finite = call i1 @finite_spectrum(<4 x float> %L)
  %black = call i32 @pbrt_spec_is_black(<4 x float> %L)
  %nonzero = icmp eq i32 %black, 0
  %visible = and i1 %finite, %nonzero
  %splat = and i1 %visible, %raster
  br i1 %visualize, label %strategy, label %main
strategy:
  %output = call ptr @strategy_film(ptr %strategies, i32 %s, i32 %depth)
  %pixels_p = getelementptr %struct.PbrtFilm, ptr %output, i64 0, i32 9
  %pixels = load ptr, ptr %pixels_p, align 8
  %present = icmp ne ptr %pixels, null
  br i1 %present, label %value, label %main
value:
  %weight = load float, ptr %mis, align 4
  %zero = fcmp oeq float %weight, 0.0
  %keep = or i1 %weighted, %zero
  %den = select i1 %keep, float 1.0, float %weight
  %den4 = call <4 x float> @splat4(float %den)
  %diagnostic = fdiv <4 x float> %L, %den4
  br i1 %is_t1, label %strategy_splat, label %strategy_sample
strategy_splat:
  %safe = call i1 @finite_spectrum(<4 x float> %diagnostic)
  %record = and i1 %splat, %safe
  br i1 %record, label %add_splat, label %main
add_splat:
  %diagnostic_raster = load %struct.Vec2f, ptr %pr_new, align 4
  call void @pbrt_film_add_splat_f(ptr %output, %struct.Vec2f %diagnostic_raster, <4 x float> %diagnostic, %struct.SampledWavelengths %swl)
  br label %main
strategy_sample:
  ; Include zero-valued samples in the filter denominator.
  %sensor_value = fmul <4 x float> %diagnostic, %camera4
  call void @pbrt_film_add_sample(ptr %output, i32 %px, i32 %py, <4 x float> %sensor_value, %struct.SampledWavelengths %swl, float %filter_weight)
  br label %main
main:
  br i1 %is_t1, label %splat_main, label %sample_main
sample_main:
  %acc = fadd <4 x float> %partial, %L
  br label %s_next
splat_main:
  br i1 %splat, label %write_main, label %s_next
write_main:
  %pr = load %struct.Vec2f, ptr %pr_new, align 4
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %pr, <4 x float> %L, %struct.SampledWavelengths %swl)
  br label %s_next
s_next:
  %result = phi <4 x float> [ %partial, %check ], [ %acc, %sample_main ], [ %partial, %splat_main ], [ %partial, %write_main ]
  %s1 = add i32 %s, 1
  br label %s_loop
t_next:
  %t1 = add i32 %t, 1
  br label %t_loop
done:
  %scaled = fmul <4 x float> %total, %camera4
  %ok = call i1 @finite_spectrum(<4 x float> %scaled)
  %radiance = select i1 %ok, <4 x float> %scaled, <4 x float> zeroinitializer
  ret <4 x float> %radiance
}

define dso_local <4 x float> @pbrt_bdpt_li(ptr %sc, ptr %power_ls, %struct.Ray %ray, ptr %packet, ptr %samp) nounwind {
entry:
  %local_paths = alloca [128 x %struct.BDPTVertex], align 16
  %min_diffs = alloca %struct.PbrtCamMinDiff, align 4
  %camera = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  call void @pbrt_camera_find_min_diffs(ptr %camera, ptr %min_diffs)
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %count = load i32, ptr %sp, align 4
  %scale = call float @pbrt_camera_diff_scale(i32 %count)
  %fixed = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %ds = select i1 %fixed, float 1.0, float %scale
  %limitp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %max_depth = load i32, ptr %limitp, align 4
  %paths = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local_paths, i32 %max_depth)
  %cam_verts = extractvalue { ptr, ptr, ptr } %paths, 0
  %light_verts = extractvalue { ptr, ptr, ptr } %paths, 1
  %heap = extractvalue { ptr, ptr, ptr } %paths, 2
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %splat_sc = call float @bdpt_compute_splat_scale(ptr %sc, i1 false)
  %r = call <4 x float> @bdpt_li_ex(ptr %sc, ptr %power_ls, %struct.Ray %ray, ptr %packet, ptr %samp, i32 %hi, float %splat_sc, ptr %cam_verts, ptr %light_verts, ptr %min_diffs, float %ds, ptr null, float 0.0, float 1.0, ptr null, i32 0, i32 0, float 1.0)
  call void @lml_free(ptr %heap)
  ret <4 x float> %r
}

define internal void @bdpt_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %packet = alloca %struct.SampledWavelengths, align 16
  %rd_storage = alloca %struct.PbrtRayDiff, align 4
  %local_paths = alloca [128 x %struct.BDPTVertex], align 16
  %samp = alloca %struct.PbrtSampler, align 8
  %cached_p = alloca float, align 4
  %w_cam_a = alloca float, align 4
  %sc_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 0
  %pls_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 1
  %hi_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 2
  %ssc_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 3
  %strategies_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 4
  %ds_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 5
  %cmd_p = getelementptr inbounds %struct.BDPTRenderCtx, ptr %vctx, i64 0, i32 6
  %sc = load ptr, ptr %sc_p, align 8
  %limitp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %max_depth = load i32, ptr %limitp, align 4
  %paths = call { ptr, ptr, ptr } @pbrt_bdpt_paths(ptr %local_paths, i32 %max_depth)
  %cam_verts = extractvalue { ptr, ptr, ptr } %paths, 0
  %light_verts = extractvalue { ptr, ptr, ptr } %paths, 1
  %heap = extractvalue { ptr, ptr, ptr } %paths, 2
  %power_ls = load ptr, ptr %pls_p, align 8
  %has_iface = load i32, ptr %hi_p, align 4
  %splat_sc = load float, ptr %ssc_p, align 4
  %strategies = load ptr, ptr %strategies_p, align 8
  %diff_scale = load float, ptr %ds_p, align 4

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
  %ir0 = load float, ptr %ir_p, align 4
  %ir_pos = fcmp ogt float %ir0, 0.0
  %ir = select i1 %ir_pos, float %ir0, float 1.0
  %mc = load float, ptr %mc_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8
  %sensor_lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %fpix_ok = icmp ne ptr %film_pix, null
  %fw64 = sext i32 %fw_sr to i64

  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %fw_sr, i32 %fh_sr)
  br label %y_loop

y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  %py_ge0 = icmp sge i32 %py, 0
  %py_lt = icmp slt i32 %py, %fh_sr
  %py_ok0 = and i1 %py_ge0, %py_lt
  %py_ok = and i1 %py_ok0, %fpix_ok
  %py64 = sext i32 %py to i64
  %frow = mul nsw i64 %py64, %fw64
  br label %x_loop

x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_prep

x_prep:
  %pxf = sitofp i32 %px to float
  br label %s_loop

s_loop:
  %s = phi i32 [ 0, %x_prep ], [ %s1, %s_acc ]
  %acc_rgbw = phi <4 x double> [ zeroinitializer, %x_prep ], [ %acc_next, %s_acc ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %pix_store_chk, label %s_step

s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  %sampled_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %initial = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  store %struct.SampledWavelengths %initial, ptr %packet, align 16
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  %fw = extractvalue %struct.CameraSample %cs_sample, 1
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %p_film0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %p_film = insertvalue %struct.Vec2f %p_film0, float %fy, 1

  %u_time = extractvalue %struct.CameraSample %cs_sample, 2
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray = call %struct.Ray @pbrt_camera_generate_ray_pdf(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, ptr %w_cam_a, ptr %cached_p)
  %cached = load float, ptr %cached_p, align 4
  %w_cam = load float, ptr %w_cam_a, align 4
  %w_cam_ok = fcmp ogt float %w_cam, 0.0
  br i1 %w_cam_ok, label %s_trace, label %s_acc

s_trace:
  %detected_diff = call ptr @pbrt_bdpt_camera_diffs(ptr %sc, %struct.Ray %ray, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, float %diff_scale, ptr %rd_storage)
  br label %s_acc
s_acc:
  %ray_diff = phi ptr [ null, %s_step ], [ %detected_diff, %s_trace ]
  %L = call <4 x float> @bdpt_li_ex(ptr %sc, ptr %power_ls, %struct.Ray %ray, ptr %packet, ptr %samp, i32 %has_iface, float %splat_sc, ptr %cam_verts, ptr %light_verts, ptr %cmd_p, float %diff_scale, ptr %ray_diff, float %cached, float %w_cam, ptr %strategies, i32 %px, i32 %py, float %fw)
  %swl = load %struct.SampledWavelengths, ptr %packet, align 16
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw)
  %acc_next = call <4 x double> @pbrt_film_accum_sample(<4 x double> %acc_rgbw, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
  %s1 = add nuw nsw i32 %s, 1
  br label %s_loop

pix_store_chk:
  %px_ge0 = icmp sge i32 %px, 0
  %px_lt = icmp slt i32 %px, %fw_sr
  %px_ok = and i1 %px_ge0, %px_lt
  %can_st = and i1 %px_ok, %py_ok
  br i1 %can_st, label %pix_store, label %x_next

pix_store:
  %px64 = sext i32 %px to i64
  %fidx = add nsw i64 %frow, %px64
  %fp = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %fidx
  %cur4 = load <4 x double>, ptr %fp, align 8
  %sum4 = fadd <4 x double> %cur4, %acc_rgbw
  store <4 x double> %sum4, ptr %fp, align 8
  br label %x_next

x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop

y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop

done:
  call void @lml_free(ptr %heap)
  ret void
}

; Apply the integrator scale without narrowing the accumulated splats.
define dso_local void @pbrt_film_scale_splats(ptr %film, float %scale) nounwind {
entry:
  %f0 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %f10 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %spl = load ptr, ptr %f10, align 8
  %no_s = icmp eq ptr %spl, null
  br i1 %no_s, label %done, label %prep
prep:
  %w = load i32, ptr %f0, align 4
  %h = load i32, ptr %f1, align 4
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %np = mul nsw i64 %w64, %h64
  %n3 = mul nsw i64 %np, 3
  %factor = fpext float %scale to double
  call void @pbrt_spectral_scale(ptr %film, i64 %np, double %factor)
  br label %loop
loop:
  %i = phi i64 [ 0, %prep ], [ %next, %step ]
  %finished = icmp sge i64 %i, %n3
  br i1 %finished, label %done, label %step
step:
  %p = getelementptr inbounds double, ptr %spl, i64 %i
  %v = load double, ptr %p, align 8
  %scaled = fmul double %v, %factor
  store double %scaled, ptr %p, align 8
  %next = add nuw nsw i64 %i, 1
  br label %loop
done:
  ret void
}

define internal { float, i1 } @render_bdpt_images(ptr %sc) nounwind {
entry:
  %power_ls = alloca %struct.PbrtLightSampler, align 8
  %ctx = alloca %struct.BDPTRenderCtx, align 8
  %c4 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 4
  %ready = call i1 @pbrt_bdpt_strategy_films(ptr %sc, ptr %c4)
  br i1 %ready, label %render, label %failed
failed:
  ret { float, i1 } zeroinitializer
render:
  %strategies = load ptr, ptr %c4, align 8
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_film_alloc_splats(ptr %film)

  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %meshes_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %power_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_light_sampler_init(ptr %power_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)

  %has_iface = call i32 @pbrt_scene_has_interface(ptr %sc)
  %splat_sc = call float @bdpt_compute_splat_scale(ptr %sc, i1 false)
  %c0 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 3
  %c5 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.BDPTRenderCtx, ptr %ctx, i64 0, i32 6
  store ptr %sc, ptr %c0, align 8
  store ptr %power_ls, ptr %c1, align 8
  store i32 %has_iface, ptr %c2, align 4
  store float %splat_sc, ptr %c3, align 4
  %spp_d_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_d = load i32, ptr %spp_d_p, align 4
  %ds_sampled = call float @pbrt_camera_diff_scale(i32 %spp_d)
  %fixed_pixel = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %ds_init = select i1 %fixed_pixel, float 1.0, float %ds_sampled
  store float %ds_init, ptr %c5, align 4
  %cam_init = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  call void @pbrt_camera_find_min_diffs(ptr %cam_init, ptr %c6)

  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4

  %t0 = call i64 @lml_time_monotonic_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @bdpt_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_monotonic_ns()

  call void @pbrt_light_sampler_free(ptr %power_ls)

  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %spp_ok = icmp sgt i32 %spp, 0
  %spp_eff = select i1 %spp_ok, i32 %spp, i32 1
  %sppf = sitofp i32 %spp_eff to float
  %inv_spp = fdiv float 1.0, %sppf
  call void @pbrt_film_scale_splats(ptr %film, float %inv_spp)
  %saved = call i1 @pbrt_bdpt_finish_strategies(ptr %sc, ptr %strategies, float %inv_spp, i1 true)

  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  %elapsed = insertvalue { float, i1 } poison, float %sec, 0
  %result = insertvalue { float, i1 } %elapsed, i1 %saved, 1
  ret { float, i1 } %result
}

define dso_local float @pbrt_render_bdpt_film(ptr %sc) nounwind {
entry:
  %result = call { float, i1 } @render_bdpt_images(ptr %sc)
  %seconds = extractvalue { float, i1 } %result, 0
  ret float %seconds
}

define dso_local i32 @pbrt_render_bdpt(ptr %sc, ptr %out_override) nounwind {
entry:
  %result = call { float, i1 } @render_bdpt_images(ptr %sc)
  %saved = extractvalue { float, i1 } %result, 1
  br i1 %saved, label %write, label %fail
fail:
  ret i32 0
write:
  %wok = call i32 @pbrt_scene_write_film(ptr %sc, ptr %out_override, float 1.0)
  ret i32 %wok
}
