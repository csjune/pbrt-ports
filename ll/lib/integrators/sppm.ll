; lib/integrators/sppm.ll -- Stochastic Progressive Photon Mapping (SPPM) Integrator
; CPU SPPMIntegrator based on pbrt-v4:
;   - Iterative camera visible-point pass with MIS direct lighting (SampleLd)
;   - Lock-free 3D spatial hash grid (per-thread bump arenas + atomic linked lists)
;   - Parallel Halton photon shooting pass with Importance-mode BSDF & Russian Roulette
;   - Progressive search radius shrinkage (gamma = 2/3) & flux (tau) accumulation

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtArena = type { ptr, ptr, i64, i64 }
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
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }

; SPPMPixel (read-only during Pass 3 photon shooting; accumulation split to SPPMPhotonAcc):
; 0:radius, 1:Ld, 2:tau, 3:n,
; 4:vp_valid, 5:vp_p, 6:vp_wo, 7:vp_ns, 8:vp_dpdu, 9:vp_uv, 10:vp_mat_id, 11:vp_beta,
; 12:vp_tri_idx, 13:hero wavelength only, 14:sampled diffuse reflectance
%struct.SPPMPixel = type {
  float, %struct.Vec3f, %struct.Vec3f, float,
  i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32, <4 x float>,
  i32, i32, <4 x float>
}

; Replay each hit (including zero flux) in photon order, not a per-task
; subtotal. This preserves single-thread FP32 rounding and integer M.
%struct.SPPMPhotonAcc = type { [3 x float], i64 }
%struct.SPPMDeposit = type { i32, %struct.Vec3f }
%struct.SPPMBlock = type { i32, [4096 x %struct.SPPMDeposit] }
%struct.SPPMBatch = type { ptr, ptr, i64 }

; One cache line per partial bounds reduction.
%struct.SPPMBoundsRed = type { %struct.Bounds3f, float, i32, [32 x i8] }

; 0: next, 1: pixel index, 2..4: full cell key for collision resolution.
%struct.SPPMGridNode = type { ptr, i32, i32, i32, i32 }

; Shared iteration context passed to workers:
; 0:sc, 1:pixels, 2:shoot_ls, 3:grid, 4:arenas, 5:n_arenas,
; 6:x0, 7:y0, 8:cw, 9:ch, 10:iter, 11:max_depth, 12:photons_per_iter,
; 13:hash_size, 14:grid_bounds, 15:grid_res[3], 16:pass_swl, 17:seed,
; 18:accs, 19:b_red, 20:npix, 21:b_chunks, 22:output matrix (nine packed Floats),
; 23:x1, 24:full_w, 25:full_h, 26:fallback scale, 27:film_pix,
; 28:optional visible-point footprints, 29:camera minimum differentials, 30:ray scale
%struct.SPPMCtx = type {
  ptr, ptr, ptr, ptr, ptr, i32,
  i32, i32, i32, i32, i32, i32, i64,
  i32, %struct.Bounds3f, [3 x i32], %struct.SampledWavelengths, i32,
  ptr, ptr, i64, i64, [3 x <4 x float>],
  i32, i32, i32, float, ptr, ptr, %struct.PbrtCamMinDiff, float
}

declare i1 @pbrt_portal_accepts_first_scatter(ptr, %struct.Vec3f) nounwind memory(read)
declare ptr @lml_alloc_zero(i64)
declare ptr @lml_alloc(i64)
declare i64 @llvm.umin.i64(i64, i64)
declare void @lml_free(ptr)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare double @llvm.sqrt.f64(double)
declare float @llvm.trunc.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare i64 @lml_murmur_hash64a(ptr captures(none), i64, i64) nounwind memory(read)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.prefetch.p0(ptr captures(none), i32 immarg, i32 immarg, i32 immarg)

declare i64 @lml_time_monotonic_ns()
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_default_render_time_sec(float)
declare void @lml_arena_init(ptr, i64)
declare ptr @lml_arena_alloc(ptr, i64, i64)
declare void @lml_arena_reset(ptr)
declare void @lml_arena_free(ptr)
declare void @pbrt_halton_lut_init() nounwind
declare float @pbrt_halton_scrambled_radical_inverse_preinitialized(i32, i64, i32) nounwind
declare float @pbrt_radical_inverse_indexed(i32, i64) memory(read)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare %struct.Bounds3f @pbrt_bounds3_empty() memory(none)
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f) memory(none)

declare %struct.SampledWavelengths @pbrt_film_wavelengths(ptr, float) memory(read)
declare i32 @pbrt_spec_is_black(<4 x float>)

declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare float @pbrt_camera_sample_time(ptr, float)
declare i32 @pbrt_bvh_intersect_at(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, float)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)

declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare i32 @pbrt_resolve_mix_material_diff(ptr, i32, i32, ptr, ptr, %struct.TextureDiffs)
declare i32 @pbrt_bsdf_refl_trans(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_bsdf_f_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)
declare i32 @pbrt_coating_class(ptr, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float) memory(read)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(read, argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_hit(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_volpath_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr captures(none), ptr captures(none))
declare float @pbrt_path_area_pdf(ptr captures(none), ptr captures(none), i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f) nounwind memory(read)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare %struct.Vec3f @pbrt_light_context_normal(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: read)
declare { i32, float } @pbrt_light_sampler_sample_remapped(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)

%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare %struct.CameraSample @pbrt_scene_camera_sample(ptr, ptr, ptr)
declare i1 @pbrt_scene_jitter_disabled(ptr captures(none), i32) memory(argmem: read)
declare %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_scene_write_sppm(ptr, ptr)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare %struct.Ray @pbrt_camera_generate_ray_weighted(ptr, %struct.Vec2f, %struct.Vec2f, float, ptr)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_scene_init_sampler(ptr, ptr, i32, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)

; Shared helpers from lib/integrators/bdpt.ll
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal float @spec4_max(<4 x float> %s) nounwind memory(none) alwaysinline {
entry:
  %s0 = extractelement <4 x float> %s, i32 0
  %s1 = extractelement <4 x float> %s, i32 1
  %s2 = extractelement <4 x float> %s, i32 2
  %s3 = extractelement <4 x float> %s, i32 3
  %c01 = fcmp ogt float %s0, %s1
  %m01 = select i1 %c01, float %s0, float %s1
  %c22 = fcmp ogt float %s2, %s3
  %m23 = select i1 %c22, float %s2, float %s3
  %c = fcmp ogt float %m01, %m23
  %m = select i1 %c, float %m01, float %m23
  ret float %m
}

declare i1 @pbrt_force_diffuse_enabled(ptr) nounwind memory(argmem: read)
declare void @pbrt_prepare_diffuse(ptr, ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, ptr) nounwind
declare void @pbrt_bsdf_diffuse_spectrum(ptr, <4 x float>) nounwind
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths) nounwind memory(none)

; The camera and light subpaths share a wavelength packet, but either path
; may have encountered a dispersive surface before the current deposit.
define internal void @sppm_update_wavelengths(ptr captures(none) %swl, ptr captures(none) %mat) nounwind memory(argmem: readwrite) alwaysinline {
entry:
  %flag_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %flag = load i32, ptr %flag_p, align 4
  %tag = and i32 %flag, 65280
  %disp = icmp ne i32 %tag, 0
  br i1 %disp, label %terminate, label %done
terminate:
  %packet = load %struct.SampledWavelengths, ptr %swl, align 16
  %hero = call %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths %packet)
  store %struct.SampledWavelengths %hero, ptr %swl, align 16
  br label %done
done:
  ret void
}

declare void @pbrt_film_output_matrix(ptr, ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) nounwind memory(none)

; Evaluate the sensor at the contribution, then apply exposure and the
; output transform before accumulating. A precombined 3x4 matrix rounds
; differently, particularly for contributions with only one wavelength.
define internal %struct.Vec3f @sppm_output_rgb(<4 x float> %L, ptr %ctx, %struct.SampledWavelengths %swl) nounwind alwaysinline {
entry:
  %scene = load ptr, ptr %ctx, align 8
  %film = getelementptr inbounds %struct.PbrtScene, ptr %scene, i64 0, i32 1
  %matrix = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 22
  %ir_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %ir = load float, ptr %ir_p, align 4
  %raw = call %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> %L, %struct.SampledWavelengths %swl)
  %sensor = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %raw, float %ir)
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %matrix, %struct.Vec3f %sensor)
  ret %struct.Vec3f %rgb
}

declare <4 x float> @pbrt_mis_direct(float, <4 x float>, <4 x float>, float) nounwind memory(none)
declare <4 x float> @pbrt_mis_emission(<4 x float>, float, <4 x float>) nounwind memory(none)
declare float @pbrt_power_heuristic(i32, float, i32, float) nounwind memory(none)

define internal void @sppm_deposit(ptr captures(none) %accs, i32 %pixel, %struct.Vec3f %delta) nounwind memory(argmem: readwrite) alwaysinline {
entry:
  %index = zext i32 %pixel to i64
  %acc = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %accs, i64 %index
  %count = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %acc, i64 0, i32 1
  %prev = load %struct.Vec3f, ptr %acc, align 4
  %sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %prev, %struct.Vec3f %delta)
  store %struct.Vec3f %sum, ptr %acc, align 4
  %m = load i64, ptr %count, align 8
  %next = add i64 %m, 1
  store i64 %next, ptr %count, align 8
  ret void
}

; NaN/Inf-safe clamped fptosi into [lo, hi] (D3-H17)
define internal i32 @sppm_safe_clamp_i32(float %v, i32 %lo, i32 %hi) nounwind memory(none) alwaysinline {
entry:
  %sv = fsub float %v, %v
  %fin = fcmp oeq float %sv, 0.0
  br i1 %fin, label %chk_lo, label %ret_lo
chk_lo:
  %lof = sitofp i32 %lo to float
  %lt_lo = fcmp ole float %v, %lof
  br i1 %lt_lo, label %ret_lo, label %chk_hi
chk_hi:
  %hif = sitofp i32 %hi to float
  %ge_hi = fcmp oge float %v, %hif
  br i1 %ge_hi, label %ret_hi, label %conv
conv:
  %iv = fptosi float %v to i32
  %c0 = icmp slt i32 %iv, %lo
  %iv1 = select i1 %c0, i32 %lo, i32 %iv
  %c1 = icmp sgt i32 %iv1, %hi
  %iv2 = select i1 %c1, i32 %hi, i32 %iv1
  ret i32 %iv2
ret_hi:
  ret i32 %hi
ret_lo:
  ret i32 %lo
}

; A zero diffuse spectrum has no scattering flags, so a black patch must not
; alter the photon grid. A glossy patch is visible only at the last bounce.
define dso_local i1 @pbrt_sppm_visible(ptr %mats, i32 %count, i32 %id, ptr %textures, %struct.Vec3f %p, i32 %face, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, %struct.Vec3f %wo, <4 x float> %lams, i1 %last) nounwind {
entry:
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %id
  %kind = load i32, ptr %mp, align 4
  switch i32 %kind, label %glossy [
    i32 0, label %diffuse
    i32 3, label %diffuse
    i32 4, label %coating
    i32 5, label %coating
  ]
diffuse:
  %sides = call i32 @pbrt_bsdf_refl_trans(ptr %mats, i32 %id, ptr %textures, %struct.Vec3f %p, i32 %face, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, %struct.Vec3f %wo, <4 x float> %lams)
  %scatters = icmp ne i32 %sides, 0
  ret i1 %scatters
coating:
  %class = call i32 @pbrt_coating_class(ptr %mp, i32 %kind, i32 0, ptr %textures, %struct.Vec3f %p, i32 %face, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, <4 x float> %lams)
  %diff = icmp eq i32 %class, 2
  %rough = icmp eq i32 %class, 1
  %end = and i1 %rough, %last
  %visible = or i1 %diff, %end
  ret i1 %visible
glossy:
  br i1 %last, label %check_delta, label %skip
check_delta:
  %delta = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %count, i32 %id, i32 0, ptr %textures, %struct.Vec3f %p, i32 %face, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, <4 x float> %lams)
  %non_delta = icmp eq i32 %delta, 0
  ret i1 %non_delta
skip:
  ret i1 false
}

; The camera roulette floor originates from the binary32 literal .05f.
define dso_local float @pbrt_sppm_roulette_probability(float %max_rr) nounwind alwaysinline memory(none) {
entry:
  %q0 = fsub float 1.0, %max_rr
  %q_gt = fcmp ogt float %q0, f0x3D4CCCCD
  %q = select i1 %q_gt, float %q0, float f0x3D4CCCCD
  ret float %q
}

; Scale actual ray differentials by 1/sqrt(iterations), evaluated in double
; for the integer argument. Only the camera approximation has a 1/8 floor.
define dso_local float @pbrt_sppm_ray_scale(i32 %iterations, i1 %disabled) nounwind alwaysinline memory(none) {
entry:
  %n = sitofp i32 %iterations to double
  %root = call double @llvm.sqrt.f64(double %n)
  %scale = fdiv double 1.0, %root
  %f = fptrunc double %scale to float
  %actual = select i1 %disabled, float 1.0, float %f
  ret float %actual
}

define internal void @sppm_add_ld(ptr captures(none) %dst_rgb, <4 x float> %L, ptr %vctx, %struct.SampledWavelengths %pass_swl) nounwind alwaysinline {
entry:
  %blk = call i32 @pbrt_spec_is_black(<4 x float> %L)
  %is_blk = icmp ne i32 %blk, 0
  br i1 %is_blk, label %done, label %conv
conv:
  %rgb0 = call %struct.Vec3f @sppm_output_rgb(<4 x float> %L, ptr %vctx, %struct.SampledWavelengths %pass_swl)
  %r = extractvalue %struct.Vec3f %rgb0, 0
  %g = extractvalue %struct.Vec3f %rgb0, 1
  %b = extractvalue %struct.Vec3f %rgb0, 2
  %sr = fsub float %r, %r
  %sg = fsub float %g, %g
  %sb = fsub float %b, %b
  %o0 = fcmp oeq float %sr, 0.0
  %o1 = fcmp oeq float %sg, 0.0
  %o2 = fcmp oeq float %sb, 0.0
  %o01 = and i1 %o0, %o1
  %ok = and i1 %o01, %o2
  br i1 %ok, label %accum, label %done
accum:
  %cur = load %struct.Vec3f, ptr %dst_rgb, align 4
  %nr = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %cur, %struct.Vec3f %rgb0)
  store %struct.Vec3f %nr, ptr %dst_rgb, align 4
  br label %done
done:
  ret void
}

; Clamp on both sides. The exact radius test decides whether a photon
; belongs to a visible point, including the last face and flat dimensions.
define internal i32 @sppm_safe_grid_coord(float %rel, float %diag, i32 %res) nounwind memory(none) alwaysinline {
entry:
  %flat = icmp sle i32 %res, 1
  br i1 %flat, label %first, label %scale
first:
  ret i32 0
scale:
  %rf = sitofp i32 %res to float
  %frac = fdiv float %rel, %diag
  %c = fmul float %frac, %rf
  %last = sub nuw nsw i32 %res, 1
  %index = call i32 @sppm_safe_clamp_i32(float %c, i32 0, i32 %last)
  ret i32 %index
}

define internal void @sppm_to_grid(%struct.Vec3f %p, %struct.Bounds3f %bounds, ptr readonly captures(none) %grid_res, ptr writeonly captures(none) %out_ix, ptr writeonly captures(none) %out_iy, ptr writeonly captures(none) %out_iz) nounwind alwaysinline {
entry:
  %mn = extractvalue %struct.Bounds3f %bounds, 0
  %mx = extractvalue %struct.Bounds3f %bounds, 1
  %diag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mx, %struct.Vec3f %mn)
  %rel = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p, %struct.Vec3f %mn)

  %rx = extractvalue %struct.Vec3f %rel, 0
  %ry = extractvalue %struct.Vec3f %rel, 1
  %rz = extractvalue %struct.Vec3f %rel, 2
  %dx = extractvalue %struct.Vec3f %diag, 0
  %dy = extractvalue %struct.Vec3f %diag, 1
  %dz = extractvalue %struct.Vec3f %diag, 2

  %gr0 = load i32, ptr %grid_res, align 4
  %gr1p = getelementptr inbounds i32, ptr %grid_res, i64 1
  %gr2p = getelementptr inbounds i32, ptr %grid_res, i64 2
  %gr1 = load i32, ptr %gr1p, align 4
  %gr2 = load i32, ptr %gr2p, align 4

  %ix = call i32 @sppm_safe_grid_coord(float %rx, float %dx, i32 %gr0)
  %iy = call i32 @sppm_safe_grid_coord(float %ry, float %dy, i32 %gr1)
  %iz = call i32 @sppm_safe_grid_coord(float %rz, float %dz, i32 %gr2)

  store i32 %ix, ptr %out_ix, align 4
  store i32 %iy, ptr %out_iy, align 4
  store i32 %iz, ptr %out_iz, align 4
  ret void
}

define internal i1 @sppm_same_cell(ptr captures(none) %node, i32 %gx, i32 %gy, i32 %gz) nounwind memory(argmem: read) alwaysinline {
entry:
  %px = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 2
  %vx = load i32, ptr %px, align 4
  %eqx = icmp eq i32 %vx, %gx
  %py = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 3
  %vy = load i32, ptr %py, align 4
  %eqy = icmp eq i32 %vy, %gy
  %pz = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 4
  %vz = load i32, ptr %pz, align 4
  %eqz = icmp eq i32 %vz, %gz
  %xy = and i1 %eqx, %eqy
  %xyz = and i1 %xy, %eqz
  ret i1 %xyz
}

declare float @llvm.maxnum.f32(float, float)
declare i1 @llvm.is.fpclass.f32(float, i32 immarg)

; Squaring either extreme of the supported radius range can lose every
; useful bit. Preserve the ordinary path and rescale only at those limits.
define internal i1 @sppm_in_radius(%struct.Vec3f %diff, float %r) nounwind memory(none) {
entry:
  %r2 = fmul float %r, %r
  %normal = call i1 @llvm.is.fpclass.f32(float %r2, i32 256)
  br i1 %normal, label %ordinary, label %scaled
ordinary:
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %diff)
  %ok = fcmp ole float %d2, %r2
  ret i1 %ok
scaled:
  %x = extractvalue %struct.Vec3f %diff, 0
  %y = extractvalue %struct.Vec3f %diff, 1
  %z = extractvalue %struct.Vec3f %diff, 2
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %xy = call float @llvm.maxnum.f32(float %ax, float %ay)
  %scale = call float @llvm.maxnum.f32(float %xy, float %az)
  %same = fcmp oeq float %scale, 0.0
  br i1 %same, label %center, label %norm
center:
  ret i1 true
norm:
  %nx = fdiv float %ax, %scale
  %ny = fdiv float %ay, %scale
  %nz = fdiv float %az, %scale
  %n = call %struct.Vec3f @pbrt_vec3_make(float %nx, float %ny, float %nz)
  %len = call float @pbrt_vec3_len(%struct.Vec3f %n)
  %dist = fmul float %len, %scale
  %inside = fcmp ole float %dist, %r
  ret i1 %inside
}

define internal float @sppm_shrink_flux(float %flux, float %new, float %old, float %factor) nounwind memory(none) alwaysinline {
entry:
  %prod = fmul float %flux, %new
  %normal = call i1 @llvm.is.fpclass.f32(float %prod, i32 264)
  %new_ok = call i1 @llvm.is.fpclass.f32(float %new, i32 256)
  %old_ok = call i1 @llvm.is.fpclass.f32(float %old, i32 504)
  %squares = and i1 %new_ok, %old_ok
  %ok = and i1 %normal, %squares
  %a = fdiv float %prod, %old
  %b = fmul float %flux, %factor
  %result = select i1 %ok, float %a, float %b
  ret float %result
}

define internal float @sppm_indirect(float %tau, float %np_pi, float %r) nounwind memory(none) alwaysinline {
entry:
  %r2 = fmul float %r, %r
  %area = fmul float %np_pi, %r2
  %normal = call i1 @llvm.is.fpclass.f32(float %r2, i32 256)
  %finite = call i1 @llvm.is.fpclass.f32(float %area, i32 504)
  %ok = and i1 %normal, %finite
  br i1 %ok, label %ordinary, label %scaled
ordinary:
  %value = fdiv float %tau, %area
  ret float %value
scaled:
  %den = fmul float %np_pi, %r
  %d = fdiv float %tau, %den
  %e = fdiv float %d, %r
  ret float %e
}

define internal float @sppm_axis_resolution(float %res, float %d, float %max) nounwind memory(none) alwaysinline {
entry:
  %scaled = fmul float %res, %d
  %ok = call i1 @llvm.is.fpclass.f32(float %scaled, i32 504)
  %a = fdiv float %scaled, %max
  %frac = fdiv float %d, %max
  %b = fmul float %res, %frac
  %axis = select i1 %ok, float %a, float %b
  ret float %axis
}

declare float @lml_next_float_up(float) nounwind memory(none)

define internal i32 @sppm_grid_hash(i32 %ix, i32 %iy, i32 %iz, i32 %hash_size) nounwind memory(none) alwaysinline {
entry:
  ; Hash(Point3i) reads exactly 12 bytes, including all 32 bits of z.
  %coords = alloca [3 x i32], align 8
  %y = getelementptr [3 x i32], ptr %coords, i64 0, i64 1
  %z = getelementptr [3 x i32], ptr %coords, i64 0, i64 2
  store i32 %ix, ptr %coords, align 8
  store i32 %iy, ptr %y, align 4
  store i32 %iz, ptr %z, align 8
  %h = call i64 @lml_murmur_hash64a(ptr %coords, i64 12, i64 0)
  %size = zext i32 %hash_size to i64
  %bucket = urem i64 %h, %size
  %id = trunc i64 %bucket to i32
  ret i32 %id
}

; Same result as NextPrime(nPixels), including 1 -> 1 and 2 -> 3.
define internal i32 @sppm_hash_table_size(i32 %pixels) nounwind memory(none) {
entry:
  %odd = or i32 %pixels, 1
  br label %candidate
candidate:
  %n = phi i32 [ %odd, %entry ], [ %next, %composite ]
  %n64 = zext i32 %n to i64
  br label %loop
loop:
  %d = phi i64 [ 3, %candidate ], [ %d2, %divide ]
  %sq = mul nuw i64 %d, %d
  %done = icmp ugt i64 %sq, %n64
  br i1 %done, label %prime, label %divide
divide:
  %rem = urem i64 %n64, %d
  %divisible = icmp eq i64 %rem, 0
  %d2 = add nuw i64 %d, 2
  br i1 %divisible, label %composite, label %loop
composite:
  %next = add nuw nsw i32 %n, 2
  br label %candidate
prime:
  ret i32 %n
}

; ComputeRadicalInversePermutations(seed) is shared by all photon blocks.
define internal float @sppm_halton_sample(i32 %dim, i64 %idx, i32 %seed) nounwind alwaysinline {
entry:
  %b = urem i32 %dim, 1000
  %u = call float @pbrt_halton_scrambled_radical_inverse_preinitialized(i32 %b, i64 %idx, i32 %seed)
  ret float %u
}

; ============================================================================
; 1. SPPM Camera Pass: Direct Lighting (SampleLd) + Visible Point Generation
; ============================================================================

define dso_local <4 x float> @pbrt_sppm_sample_ld(ptr noalias readonly captures(none) %sc, ptr noalias readonly captures(none) %si, ptr %mats, i32 %mat_id, <4 x float> %lams, ptr noalias captures(none) %samp, %struct.TextureDiffs %uvd, float %ray_time) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %stmax_a = alloca float, align 4
  %light_n = alloca %struct.Vec3f, align 4
  %light_err = alloca %struct.Vec3f, align 4
  ; SampleLd consumes three dimensions even at a specular interface.
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22

  %n_lights = load i32, ptr %nlights_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %nol0 = icmp sle i32 %n_lights, 0
  %nol1 = icmp eq ptr %lights, null
  %nol = or i1 %nol0, %nol1
  br i1 %nol, label %ret0, label %samp_l
ret0:
  ret <4 x float> zeroinitializer

samp_l:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %ls_ng_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_n = load %struct.Vec3f, ptr %ls_ng_p, align 4
  %ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %lsamp, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %n_mats = load i32, ptr %nm_p, align 4
  %mok0 = icmp sge i32 %mat_id, 0
  %mok1 = icmp slt i32 %mat_id, %n_mats
  %mok2 = icmp ne ptr %mats, null
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %samp_l_go, label %ret0

samp_l_go:
  %textures = load ptr, ptr %texs_p, align 8
  ; The light sampler uses the active side of the BSDF, while visibility
  ; offsets both endpoints from the original interaction.
  %sides = call i32 @pbrt_bsdf_refl_trans(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, <4 x float> %lams)
  %reflect = icmp eq i32 %sides, 1
  %transmit = icmp eq i32 %sides, 2
  %single = or i1 %reflect, %transmit
  br i1 %single, label %offset_context, label %sample_context
offset_context:
  %back = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %si_wo)
  %direction = select i1 %reflect, %struct.Vec3f %si_wo, %struct.Vec3f %back
  %error_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %error = load %struct.Vec3f, ptr %error_p, align 4
  %shifted = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %si_p, %struct.Vec3f %error, %struct.Vec3f %si_n, %struct.Vec3f %direction)
  br label %sample_context
sample_context:
  %ctx_p = phi %struct.Vec3f [ %si_p, %samp_l_go ], [ %shifted, %offset_context ]
  %pick = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %lsamp, %struct.Vec3f %ctx_p, %struct.Vec3f %ls_n, float %u_ls, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick, 0
  %p_l = load float, ptr %p_l_a, align 4
  %ok0 = icmp sge i32 %lid, 0
  %ok0b = icmp slt i32 %lid, %n_lights
  %ok1 = fcmp ogt float %p_l, 0.0
  %ok0a = and i1 %ok0, %ok0b
  %ok_ls = and i1 %ok0a, %ok1
  br i1 %ok_ls, label %eval_li, label %ret0

eval_li:
  %meshes = load ptr, ptr %meshes_p, align 8
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %u_lt = extractvalue { i32, float } %pick, 1
  %ls = call %struct.LightLiSample @pbrt_volpath_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %ctx_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, ptr %light_n, ptr %light_err)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_delta = extractvalue %struct.LightLiSample %ls, 4
  %ls_v = extractvalue %struct.LightLiSample %ls, 5
  %v_ok = icmp ne i32 %ls_v, 0
  %p_ok = fcmp ogt float %ls_pdf, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %nlblk = icmp eq i32 %lblk, 0
  %g0 = and i1 %v_ok, %p_ok
  %good = and i1 %g0, %nlblk
  br i1 %good, label %eval_f, label %ret0

eval_f:
  %f = call <4 x float> @pbrt_bsdf_f_diff(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0)
  %cos_n = call float @pbrt_abs_dot_normal(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcos = call <4 x float> @splat4(float %cos_n)
  %fcos = fmul <4 x float> %f, %vcos
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %nfblk = icmp eq i32 %fblk, 0
  br i1 %nfblk, label %chk_vis, label %ret0

chk_vis:
  ; A point-only target changes the direction bits used by the alpha hash.
  %ls_normal = load %struct.Vec3f, ptr %light_n, align 4
  %ls_err = load %struct.Vec3f, ptr %light_err, align 4
  %sray = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f %ls_pl, %struct.Vec3f %ls_err, %struct.Vec3f %ls_normal, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %occ = call i32 @pbrt_bvh_intersect_p_at(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, float %ray_time)
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %accum, label %ret0

accum:
  %p_light = fmul float %p_l, %ls_pdf
  %is_dl = icmp ne i32 %ls_delta, 0
  br i1 %is_dl, label %fin, label %mis
mis:
  %bpdf = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0)
  %w_m = call float @pbrt_power_heuristic(i32 1, float %p_light, i32 1, float %bpdf)
  br label %fin
fin:
  %w = phi float [ 1.0, %accum ], [ %w_m, %mis ]
  %res = call <4 x float> @pbrt_mis_direct(float %w, <4 x float> %ls_L, <4 x float> %fcos, float %p_light)
  ret <4 x float> %res
}

define internal void @sppm_camera_worker(i32 %tx0, i32 %ty0, i32 %tx1, i32 %ty1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %camera_swl = alloca %struct.SampledWavelengths, align 32
  %forced = alloca %struct.PbrtMaterial, align 32
  %samp = alloca %struct.PbrtSampler, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %w_cam_a = alloca float, align 4
  %ray_diff = alloca %struct.PbrtRayDiff, align 4
  %projected = alloca %struct.PbrtRayDiff, align 4

  %sc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 0
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %bx0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 6
  %by0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 7
  %cw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 8
  %it_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 10
  %md_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 11
  %swl_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 16

  %sc = load ptr, ptr %sc_p, align 8
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %pixels = load ptr, ptr %pix_p, align 8
  %bx0 = load i32, ptr %bx0_p, align 4
  %by0 = load i32, ptr %by0_p, align 4
  %cw = load i32, ptr %cw_p, align 4
  %iter = load i32, ptr %it_p, align 4
  %iter_time = zext i32 %iter to i64
  %time = call float @pbrt_radical_inverse_indexed(i32 2, i64 %iter_time)
  %max_depth = load i32, ptr %md_p, align 4
  %pass_swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %pass_swl, 0

  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %sk_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %texs_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %inf_ids_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %textures = load ptr, ptr %texs_p, align 8
  %textured = icmp ne ptr %textures, null
  %vp_diffs_p = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 28
  %vp_diffs = load ptr, ptr %vp_diffs_p, align 8
  %save_uv = icmp ne ptr %vp_diffs, null
  %cam_md = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 29
  %approx_p = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 26
  %scale_p = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 30
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4

  call void @pbrt_scene_init_sampler(ptr %sc, ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  %res_xp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 0
  %res_yp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 1
  %res_x = load i32, ptr %res_xp, align 4
  %res_y = load i32, ptr %res_yp, align 4
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %res_x, i32 %res_y)
  %cw64 = sext i32 %cw to i64
  br label %y_loop

y_loop:
  %py = phi i32 [ %ty0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %ty1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  %ly = sub nsw i32 %py, %by0
  %ly64 = sext i32 %ly to i64
  %row = mul nsw i64 %ly64, %cw64
  br label %x_loop

x_loop:
  %px = phi i32 [ %tx0, %y_prep ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %tx1
  br i1 %xdone, label %y_next, label %pix_start

pix_start:
  store %struct.SampledWavelengths %pass_swl, ptr %camera_swl, align 16
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %iter, i32 0)
  %cs_sample = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %samp, ptr %flt)
  %foff = extractvalue %struct.CameraSample %cs_sample, 0
  ; SPPM discards filter weight and uses the pass time.
  %pxf = sitofp i32 %px to float
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx0 = fadd float %pxf, %ox
  %fx = fadd float %fx0, 0.5
  %fy0 = fadd float %pyf, %oy
  %fy = fadd float %fy0, 0.5
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_lens = extractvalue %struct.CameraSample %cs_sample, 3
  %ray0 = call %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %time, ptr %w_cam_a)
  %ray_time = extractvalue %struct.Ray %ray0, 2
  %w_cam = load float, ptr %w_cam_a, align 4
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %beta0 = call <4 x float> @splat4(float %w_cam)

  %lx = sub nsw i32 %px, %bx0
  %lx64 = sext i32 %lx to i64
  %pidx = add nsw i64 %row, %lx64
  %pix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %pidx
  %pix_ld = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 1
  %rd0_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd0_z = fcmp ule float %rd0_lsq, 0.0
  %w_cam_z = fcmp ule float %w_cam, 0.0
  %skip_cam = or i1 %rd0_z, %w_cam_z
  br i1 %skip_cam, label %x_next, label %prepare_ray

prepare_ray:
  br i1 %textured, label %primary, label %start_ray
primary:
  %scale = load float, ptr %scale_p, align 4
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %time, float %scale, %struct.Vec3f %ro0, %struct.Vec3f %rd0, ptr %ray_diff)
  br label %start_ray
start_ray:
  br label %bounce

bounce:
  %live = phi i1 [ %textured, %start_ray ], [ %live_next, %next_b ], [ %live, %iface_pass ]
  %depth = phi i32 [ 0, %start_ray ], [ %depth_next, %next_b ], [ %depth, %iface_pass ]
  %beta = phi <4 x float> [ %beta0, %start_ray ], [ %beta_next, %next_b ], [ %beta, %iface_pass ]
  %eta_sc = phi float [ 1.0, %start_ray ], [ %eta_sc_next, %next_b ], [ %eta_sc, %iface_pass ]
  %spec_b = phi i32 [ 1, %start_ray ], [ %spec_b_next, %next_b ], [ %spec_b, %iface_pass ]
  %have_vp = phi i32 [ 0, %start_ray ], [ %have_vp_next, %next_b ], [ %have_vp, %iface_pass ]
  %prev_pdf = phi float [ 0.0, %start_ray ], [ %prev_pdf_next, %next_b ], [ %prev_pdf, %iface_pass ]
  %prev_p = phi %struct.Vec3f [ %ro0, %start_ray ], [ %si_p, %next_b ], [ %prev_p, %iface_pass ]
  ; The spherical triangle warp always uses the shading normal, even when
  ; the distribution over lights uses the geometric normal.
  %prev_n = phi %struct.Vec3f [ zeroinitializer, %start_ray ], [ %ls_n, %next_b ], [ %prev_n, %iface_pass ]
  %prev_ns = phi %struct.Vec3f [ zeroinitializer, %start_ray ], [ %si_ns, %next_b ], [ %prev_ns, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %start_ray ], [ %nro, %next_b ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %start_ray ], [ %nrd, %next_b ], [ %rd, %iface_pass ]

  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %ray_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %hi0 = icmp sgt i32 %n_inf, 0
  %hi1 = icmp ne ptr %inf_ids, null
  %hi2 = icmp ne ptr %lights, null
  %hi01 = and i1 %hi0, %hi1
  %has_inf = and i1 %hi01, %hi2
  br i1 %has_inf, label %inf_loop, label %x_next
inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ zeroinitializer, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %inf_done, label %inf_step
inf_step:
  %ii64 = sext i32 %ii to i64
  %idp = getelementptr i32, ptr %inf_ids, i64 %ii64
  %ilid = load i32, ptr %idp, align 4
  %il_ok0 = icmp sge i32 %ilid, 0
  %il_ok1 = icmp slt i32 %ilid, %n_lights
  %il_ok = and i1 %il_ok0, %il_ok1
  br i1 %il_ok, label %inf_eval, label %inf_next
inf_eval:
  %il64 = sext i32 %ilid to i64
  %ilt = getelementptr %struct.PbrtLight, ptr %lights, i64 %il64
  %Le_i = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %iblk = call i32 @pbrt_spec_is_black(<4 x float> %Le_i)
  %is_iblk = icmp ne i32 %iblk, 0
  br i1 %is_iblk, label %inf_next, label %inf_w
inf_w:
  %d0_i = icmp eq i32 %depth, 0
  %sp_i = icmp ne i32 %spec_b, 0
  %no_mis_i = or i1 %d0_i, %sp_i
  br i1 %no_mis_i, label %inf_add, label %inf_mis
inf_mis:
  %pl_i = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %ilid)
  %lpdf_i = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1, %struct.Vec2f zeroinitializer)
  %pdfl_i = fmul float %pl_i, %lpdf_i
  %w_i = call float @pbrt_power_heuristic(i32 1, float %prev_pdf, i32 1, float %pdfl_i)
  br label %inf_add
inf_add:
  %wi_f = phi float [ 1.0, %inf_w ], [ %w_i, %inf_mis ]
  %ci = call <4 x float> @pbrt_mis_emission(<4 x float> %beta, float %wi_f, <4 x float> %Le_i)
  %L_ia = fadd <4 x float> %L_inf, %ci
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf, %inf_eval ], [ %L_ia, %inf_add ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop
inf_done:
  %wl_L_inf = load %struct.SampledWavelengths, ptr %camera_swl, align 16
  call void @sppm_add_ld(ptr %pix_ld, <4 x float> %L_inf, ptr %vctx, %struct.SampledWavelengths %wl_L_inf)
  br label %x_next

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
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
  br i1 %textured, label %footprint, label %material_context

footprint:
  br i1 %live, label %project, label %approximate
project:
  ; A null interface advances the original rays by t. Preserve them until
  ; the filtered mix has selected a concrete material.
  %incoming = load %struct.PbrtRayDiff, ptr %ray_diff, align 4
  store %struct.PbrtRayDiff %incoming, ptr %projected, align 4
  %projection = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %projected)
  %uv_actual = extractvalue { %struct.TextureDiffs, i1 } %projection, 0
  %success = extractvalue { %struct.TextureDiffs, i1 } %projection, 1
  br i1 %success, label %material_context, label %approximate
approximate:
  %approx = load float, ptr %approx_p, align 4
  %uv_approx = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %cam_md, float %approx, ptr %si, float %ray_time)
  br label %material_context
material_context:
  %uvd = phi %struct.TextureDiffs [ zeroinitializer, %on_hit ], [ %uv_actual, %project ], [ %uv_approx, %approximate ]
  %can_carry = phi i1 [ false, %on_hit ], [ true, %project ], [ false, %approximate ]

  ; D3-H8: Bounds-check mat_id before indexing mats
  %cm_ok0 = icmp sge i32 %mat_id0, 0
  %cm_ok1 = icmp slt i32 %mat_id0, %n_mats
  %cm_ok2 = icmp ne ptr %mats, null
  %cm_ok01 = and i1 %cm_ok0, %cm_ok1
  %cm_ok_init = and i1 %cm_ok01, %cm_ok2
  br i1 %cm_ok_init, label %chk_iface, label %eval_emit

chk_iface:
  ; Resolve MixMaterial (kind == 9) & skip Interface material
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix_c = icmp eq i32 %mk0, 9
  br i1 %is_mix_c, label %cam_res_mix, label %cam_after_mix
cam_res_mix:
  %mid_crm = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  %crm_ok0 = icmp sge i32 %mid_crm, 0
  %crm_ok1 = icmp slt i32 %mid_crm, %n_mats
  %crm_ok = and i1 %crm_ok0, %crm_ok1
  br i1 %crm_ok, label %cam_res_mix_ok, label %eval_emit
cam_res_mix_ok:
  %m64_crm = sext i32 %mid_crm to i64
  %mp_crm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_crm
  %mk_crm = load i32, ptr %mp_crm, align 4
  br label %cam_after_mix
cam_after_mix:
  %mat_id_c = phi i32 [ %mat_id0, %chk_iface ], [ %mid_crm, %cam_res_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_iface ], [ %mk_crm, %cam_res_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %iface, label %eval_emit
iface:
  br i1 %live, label %skip_diffs, label %iface_pass
skip_diffs:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  br label %bounce

eval_emit:
  %mat_id = phi i32 [ %mat_id0, %material_context ], [ %mid_crm, %cam_res_mix ], [ %mat_id_c, %cam_after_mix ]
  %cm_ok = phi i1 [ false, %material_context ], [ false, %cam_res_mix ], [ true, %cam_after_mix ]
  br i1 %cm_ok, label %camera_lambda, label %check_emission
camera_lambda:
  %material = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i32 %mat_id
  call void @sppm_update_wavelengths(ptr %camera_swl, ptr %material)
  store i32 %mat_id, ptr %si_mat_p, align 4
  br label %check_emission
check_emission:
  %hal0 = icmp sge i32 %al_id, 0
  %hal1 = icmp slt i32 %al_id, %n_lights
  %hal2 = icmp ne ptr %lights, null
  %hal01 = and i1 %hal0, %hal1
  %has_al = and i1 %hal01, %hal2
  br i1 %has_al, label %emit_al, label %chk_term
emit_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %hit_meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %hit_meshes = load ptr, ptr %hit_meshes_p, align 8
  %Le_a = call <4 x float> @pbrt_light_area_hit(ptr %alt, ptr %hit_meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ablk = call i32 @pbrt_spec_is_black(<4 x float> %Le_a)
  %is_ablk = icmp ne i32 %ablk, 0
  br i1 %is_ablk, label %chk_term, label %al_w
al_w:
  %d0_a = icmp eq i32 %depth, 0
  %sp_a = icmp ne i32 %spec_b, 0
  %no_mis_a = or i1 %d0_a, %sp_a
  br i1 %no_mis_a, label %al_add, label %al_mis
al_mis:
  %pl_a = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, i32 %al_id)
  %meshes_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %meshes = load ptr, ptr %meshes_p, align 8
  %lpdf_a = call float @pbrt_path_area_pdf(ptr %alt, ptr %meshes, i32 %si_tri, %struct.Vec3f %prev_p, %struct.Vec3f %prev_ns, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, %struct.Vec2f %si_uv)
  %pdfl_a = fmul float %pl_a, %lpdf_a
  %w_a = call float @pbrt_power_heuristic(i32 1, float %prev_pdf, i32 1, float %pdfl_a)
  br label %al_add
al_add:
  %wa_f = phi float [ 1.0, %al_w ], [ %w_a, %al_mis ]
  %ca = call <4 x float> @pbrt_mis_emission(<4 x float> %beta, float %wa_f, <4 x float> %Le_a)
  %wl_ca = load %struct.SampledWavelengths, ptr %camera_swl, align 16
  call void @sppm_add_ld(ptr %pix_ld, <4 x float> %ca, ptr %vctx, %struct.SampledWavelengths %wl_ca)
  br label %chk_term

chk_term:
  %hit_max = icmp sge i32 %depth, %max_depth
  %got_vp = icmp ne i32 %have_vp, 0
  %cm_bad = xor i1 %cm_ok, true
  %stop0 = or i1 %hit_max, %got_vp
  ; GetBSDF still consumes forced-diffuse samples at the last hit.
  %early_stop = select i1 %force, i1 false, i1 %stop0
  %stop = or i1 %early_stop, %cm_bad
  br i1 %stop, label %x_next, label %do_direct

do_direct:
  ; Resolve bump mapping before sampling at this footprint.
  %m64_d = sext i32 %mat_id to i64
  %mp_d = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64_d
  %f17_dp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_d, i64 0, i32 17
  %f17_d = load i32, ptr %f17_dp, align 4
  %hb_dm = and i32 %f17_d, -16
  %hb_d0 = icmp ne i32 %hb_dm, 0
  %hb_d = call i1 @llvm.expect.i1(i1 %hb_d0, i1 false)
  br i1 %hb_d, label %do_cam_bump, label %after_cam_bump
do_cam_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  br label %after_cam_bump
after_cam_bump:
  br i1 %force, label %cam_replace, label %cam_shade
cam_replace:
  call void @pbrt_prepare_diffuse(ptr %forced, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uvd, <4 x float> %lams, ptr %samp)
  %reflectance_p = getelementptr inbounds %struct.PbrtMaterial, ptr %forced, i64 0, i32 13
  %reflectance = load <4 x float>, ptr %reflectance_p, align 4
  br i1 %stop0, label %x_next, label %cam_shade
cam_shade:
  %cam_mats = phi ptr [ %mats, %after_cam_bump ], [ %forced, %cam_replace ]
  %cam_id = phi i32 [ %mat_id, %after_cam_bump ], [ 0, %cam_replace ]
  %rho = phi <4 x float> [ zeroinitializer, %after_cam_bump ], [ %reflectance, %cam_replace ]
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %ls_n = call %struct.Vec3f @pbrt_light_context_normal(ptr %lsamp, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %depth_next = add nsw i32 %depth, 1
  %at_max = icmp eq i32 %depth_next, %max_depth
  br i1 %force, label %forced_visible, label %actual_visible
forced_visible:
  %black = call i32 @pbrt_spec_is_black(<4 x float> %rho)
  %nonblack = icmp eq i32 %black, 0
  br label %eval_ld
actual_visible:
  %eligible = call i1 @pbrt_sppm_visible(ptr %mats, i32 %n_mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, <4 x float> %lams, i1 %at_max)
  br label %eval_ld
eval_ld:
  %make_vp = phi i1 [ %nonblack, %forced_visible ], [ %eligible, %actual_visible ]
  %Ld = call <4 x float> @pbrt_sppm_sample_ld(ptr %sc, ptr %si, ptr %cam_mats, i32 %cam_id, <4 x float> %lams, ptr %samp, %struct.TextureDiffs %uvd, float %ray_time)
  %bLd = fmul <4 x float> %beta, %Ld
  %wl_bLd = load %struct.SampledWavelengths, ptr %camera_swl, align 16
  call void @sppm_add_ld(ptr %pix_ld, <4 x float> %bLd, ptr %vctx, %struct.SampledWavelengths %wl_bLd)
  br i1 %make_vp, label %set_vp, label %sample_bsdf

set_vp:
  %vp4 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 4
  %vp5 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 5
  %vp6 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 6
  %vp7 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 7
  %vp8 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 8
  %vp9 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 9
  %vp10 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 10
  %vp11 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 11
  %vp12 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 12
  store i32 1, ptr %vp4, align 4
  store %struct.Vec3f %si_p, ptr %vp5, align 4
  store %struct.Vec3f %si_wo, ptr %vp6, align 4
  store %struct.Vec3f %si_ns, ptr %vp7, align 4
  store %struct.Vec3f %si_dp, ptr %vp8, align 4
  store %struct.Vec2f %si_uv, ptr %vp9, align 4
  store i32 %cam_id, ptr %vp10, align 4
  %vp13 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 13
  %vp14 = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 14
  %packet = load %struct.SampledWavelengths, ptr %camera_swl, align 16
  %pdfs = extractvalue %struct.SampledWavelengths %packet, 1
  %pdf1 = extractelement <4 x float> %pdfs, i32 1
  %hero_only = fcmp oeq float %pdf1, 0.0
  %hero_flag = zext i1 %hero_only to i32
  store i32 %hero_flag, ptr %vp13, align 4
  store <4 x float> %rho, ptr %vp14, align 16
  store i32 %si_tri, ptr %vp12, align 4
  store <4 x float> %beta, ptr %vp11, align 16
  br i1 %save_uv, label %store_diffs, label %sample_bsdf
store_diffs:
  %vp_uvd = getelementptr %struct.TextureDiffs, ptr %vp_diffs, i64 %pidx
  store %struct.TextureDiffs %uvd, ptr %vp_uvd, align 8
  br label %sample_bsdf

sample_bsdf:
  %have_vp_next = phi i32 [ %have_vp, %eval_ld ], [ 1, %set_vp ], [ 1, %store_diffs ]
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr %cam_mats, i32 %cam_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %bs_eta = extractvalue %struct.BSDFSample %bs, 4
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf
  br i1 %bs_g, label %upd_cam, label %x_next

upd_cam:
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  ; Camera vertices: beta *= (f * absCos) / pdf, then roulette.
  %cos4_b = call <4 x float> @splat4(float %cos_b)
  %pdf4_b = call <4 x float> @splat4(float %bs_pdf)
  %fc_b = fmul <4 x float> %bs_f, %cos4_b
  %weight = fdiv <4 x float> %fc_b, %pdf4_b
  %beta_up = fmul <4 x float> %beta, %weight

  %sp_bit = and i32 %bs_fl, 4
  %is_sp = icmp ne i32 %sp_bit, 0
  %spec_b_next = zext i1 %is_sp to i32

  %tr_bit = and i32 %bs_fl, 2
  %is_tr = icmp ne i32 %tr_bit, 0
  %e2 = fmul float %bs_eta, %bs_eta
  %es_tr = fmul float %eta_sc, %e2
  %eta_sc_next = select i1 %is_tr, float %es_tr, float %eta_sc

  %prop_bit = and i32 %bs_fl, 8
  %is_prop = icmp ne i32 %prop_bit, 0
  br i1 %is_prop, label %recomp_p, label %after_p
recomp_p:
  %pp_c = call float @pbrt_bsdf_pdf_diff_reg(ptr %cam_mats, i32 %cam_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 0)
  br label %after_p
after_p:
  %prev_pdf_next = phi float [ %bs_pdf, %upd_cam ], [ %pp_c, %recomp_p ]

  ; Russian Roulette
  %ves = call <4 x float> @splat4(float %eta_sc_next)
  %rrb = fmul <4 x float> %beta_up, %ves
  %mrr = call float @spec4_max(<4 x float> %rrb)
  %do_rr = fcmp olt float %mrr, 1.0
  br i1 %do_rr, label %rr_step, label %maybe_carry
rr_step:
  %q = call float @pbrt_sppm_roulette_probability(float %mrr)
  %urr = call float @pbrt_sampler_get_1d(ptr %samp)
  %kill = fcmp ult float %urr, %q
  br i1 %kill, label %x_next, label %rr_surv
rr_surv:
  %omq = fsub float 1.0, %q
  %omq_b = fcmp ule float %omq, 0.0
  br i1 %omq_b, label %x_next, label %rr_surv_ok
rr_surv_ok:
  %survival = call <4 x float> @splat4(float %omq)
  %beta_rr = fdiv <4 x float> %beta_up, %survival
  br label %maybe_carry

maybe_carry:
  %beta_next = phi <4 x float> [ %beta_up, %after_p ], [ %beta_rr, %rr_surv_ok ]
  %carry = and i1 %can_carry, %is_sp
  br i1 %carry, label %spawn_diffs, label %next_b
spawn_diffs:
  %uv_for_spec = extractvalue %struct.TextureDiffs %uvd, 0
  %spawned = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %projected, <4 x float> %uv_for_spec, %struct.Vec3f %bs_wi, i32 %bs_fl, float %bs_eta)
  %new_diffs = load %struct.PbrtRayDiff, ptr %projected, align 4
  store %struct.PbrtRayDiff %new_diffs, ptr %ray_diff, align 4
  br label %next_b
next_b:
  %live_next = phi i1 [ false, %maybe_carry ], [ %spawned, %spawn_diffs ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  br label %bounce

x_next:
  %px1 = add i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add i32 %py, 1
  br label %y_loop
done:
  ret void
}

; ============================================================================
; 2. Spatial Hash Grid Insertion Worker (Lock-free Atomic Lists + Thread Arenas)
; ============================================================================

define internal void @sppm_grid_insert_worker(i32 %tx0, i32 %ty0, i32 %tx1, i32 %ty1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %min_x = alloca i32, align 4
  %min_y = alloca i32, align 4
  %min_z = alloca i32, align 4
  %max_x = alloca i32, align 4
  %max_y = alloca i32, align 4
  %max_z = alloca i32, align 4

  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %grid_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 3
  %ar_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 4
  %na_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 5
  %bx0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 6
  %by0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 7
  %cw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 8
  %hm_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 13
  %gb_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 14
  %gr_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 15

  %pixels = load ptr, ptr %pix_p, align 8
  %grid = load ptr, ptr %grid_p, align 8
  %arenas = load ptr, ptr %ar_p, align 8
  %n_ar = load i32, ptr %na_p, align 4
  %bx0 = load i32, ptr %bx0_p, align 4
  %by0 = load i32, ptr %by0_p, align 4
  %cw = load i32, ptr %cw_p, align 4
  %hash_size = load i32, ptr %hm_p, align 4
  %gbounds = load %struct.Bounds3f, ptr %gb_p, align 4

  %tid_ok = icmp sge i32 %tid, 0
  %tid_lt = icmp slt i32 %tid, %n_ar
  %t_in = and i1 %tid_ok, %tid_lt
  %t_eff = select i1 %t_in, i32 %tid, i32 0
  %t64 = sext i32 %t_eff to i64
  %my_arena = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %t64
  %cw64 = sext i32 %cw to i64
  br label %y_loop

y_loop:
  %py = phi i32 [ %ty0, %entry ], [ %py1, %y_next ]
  %yd = icmp sge i32 %py, %ty1
  br i1 %yd, label %done, label %y_prep

y_prep:
  %ly = sub nsw i32 %py, %by0
  %ly64 = sext i32 %ly to i64
  %row = mul nsw i64 %ly64, %cw64
  br label %x_loop

x_loop:
  %px = phi i32 [ %tx0, %y_prep ], [ %px1, %x_next ]
  %xd = icmp sge i32 %px, %tx1
  br i1 %xd, label %y_next, label %p_chk

p_chk:
  %lx = sub nsw i32 %px, %bx0
  %lx64 = sext i32 %lx to i64
  %pidx = add nsw i64 %row, %lx64
  %pidx32 = trunc i64 %pidx to i32
  %pix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %pidx
  %vp_vp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 4
  %vp_v = load i32, ptr %vp_vp, align 4
  %has_vp = icmp ne i32 %vp_v, 0
  br i1 %has_vp, label %insert_vp, label %x_next

insert_vp:
  %rp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 0
  %pp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 5
  %r = load float, ptr %rp, align 4
  %vp_p = load %struct.Vec3f, ptr %pp, align 4
  %r_up = call float @lml_next_float_up(float %r)
  %rv = call %struct.Vec3f @pbrt_vec3_make(float %r_up, float %r_up, float %r_up)
  %pmin_w = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %vp_p, %struct.Vec3f %rv)
  %pmax_w = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %vp_p, %struct.Vec3f %rv)
  call void @sppm_to_grid(%struct.Vec3f %pmin_w, %struct.Bounds3f %gbounds, ptr %gr_p, ptr %min_x, ptr %min_y, ptr %min_z)
  call void @sppm_to_grid(%struct.Vec3f %pmax_w, %struct.Bounds3f %gbounds, ptr %gr_p, ptr %max_x, ptr %max_y, ptr %max_z)
  %xlo = load i32, ptr %min_x, align 4
  %ylo = load i32, ptr %min_y, align 4
  %zlo = load i32, ptr %min_z, align 4
  %xhi = load i32, ptr %max_x, align 4
  %yhi = load i32, ptr %max_y, align 4
  %zhi = load i32, ptr %max_z, align 4
  br label %gz_loop

gz_loop:
  %gz = phi i32 [ %zlo, %insert_vp ], [ %gz1, %gz_next ]
  %gzd = icmp sgt i32 %gz, %zhi
  br i1 %gzd, label %x_next, label %gy_loop
gy_loop:
  %gy = phi i32 [ %ylo, %gz_loop ], [ %gy1, %gy_next ]
  %gyd = icmp sgt i32 %gy, %yhi
  br i1 %gyd, label %gz_next, label %gx_loop
gx_loop:
  %gx = phi i32 [ %xlo, %gy_loop ], [ %gx1, %gx_step_done ]
  %gxd = icmp sgt i32 %gx, %xhi
  br i1 %gxd, label %gy_next, label %gx_step
gx_step:
  %h = call i32 @sppm_grid_hash(i32 %gx, i32 %gy, i32 %gz, i32 %hash_size)
  %h64 = zext i32 %h to i64
  %head_p = getelementptr inbounds ptr, ptr %grid, i64 %h64
  %node = call ptr @lml_arena_alloc(ptr %my_arena, i64 ptrtoint (ptr getelementptr (%struct.SPPMGridNode, ptr null, i64 1) to i64), i64 8)
  %n_null = icmp eq ptr %node, null
  br i1 %n_null, label %gx_step_done, label %gx_link
gx_link:
  %n0 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 0
  %n1 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 1
  store i32 %pidx32, ptr %n1, align 4
  %n2 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 2
  store i32 %gx, ptr %n2, align 4
  %n3 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 3
  store i32 %gy, ptr %n3, align 4
  %n4 = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 4
  store i32 %gz, ptr %n4, align 4
  %old0 = load atomic ptr, ptr %head_p monotonic, align 8
  br label %cas_loop
cas_loop:
  %old = phi ptr [ %old0, %gx_link ], [ %cur, %cas_loop ]
  store ptr %old, ptr %n0, align 8
  %cr = cmpxchg ptr %head_p, ptr %old, ptr %node release monotonic, align 8
  %cur = extractvalue { ptr, i1 } %cr, 0
  %ok_c = extractvalue { ptr, i1 } %cr, 1
  br i1 %ok_c, label %gx_step_done, label %cas_loop
gx_step_done:
  %gx1 = add nsw i32 %gx, 1
  br label %gx_loop
gy_next:
  %gy1 = add nsw i32 %gy, 1
  br label %gy_loop
gz_next:
  %gz1 = add nsw i32 %gz, 1
  br label %gz_loop

x_next:
  %px1 = add nsw i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop
done:
  ret void
}

; ============================================================================
; 3. SPPM Parallel Photon Shooting Pass
; ============================================================================

define internal void @sppm_trace_block(i64 %start, i64 %end, ptr captures(none) %log, ptr readonly captures(none) %vctx) nounwind {
entry:
  %material_sampler = alloca %struct.PbrtSampler, align 16
  %replacement = alloca %struct.PbrtMaterial, align 32
  %photon_swl = alloca %struct.SampledWavelengths, align 32
  %p_l_a = alloca float, align 4
  %les = alloca %struct.LightLeSample, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  %gx_a = alloca i32, align 4
  %gy_a = alloca i32, align 4
  %gz_a = alloca i32, align 4

  %sc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 0
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %sls_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 2
  %grid_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 3
  %it_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 10
  %md_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 11
  %ppi_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 12
  %hm_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 13
  %gb_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 14
  %gr_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 15
  %swl_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 16
  %sd_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 17
  %acc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 18

  %sc = load ptr, ptr %sc_p, align 8
  %pixels = load ptr, ptr %pix_p, align 8
  %shoot_ls = load ptr, ptr %sls_p, align 8
  %grid = load ptr, ptr %grid_p, align 8
  %iter = load i32, ptr %it_p, align 4
  %iter_time = zext i32 %iter to i64
  %u_time = call float @pbrt_radical_inverse_indexed(i32 2, i64 %iter_time)
  %ray_time = call float @pbrt_camera_sample_time(ptr %sc, float %u_time)
  %max_depth = load i32, ptr %md_p, align 4
  %ppi = load i64, ptr %ppi_p, align 8
  %hash_size = load i32, ptr %hm_p, align 4
  %gbounds = load %struct.Bounds3f, ptr %gb_p, align 4
  %pass_swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %seed = load i32, ptr %sd_p, align 4
  %accs = load ptr, ptr %acc_p, align 8
  %lams = extractvalue %struct.SampledWavelengths %pass_swl, 0

  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %textured = icmp ne ptr %textures, null
  %vp_diffs_p = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 28
  %vp_diffs = load ptr, ptr %vp_diffs_p, align 8
  %has_diffs = icmp ne ptr %vp_diffs, null
  %cam_md = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 29
  %approx_p = getelementptr %struct.SPPMCtx, ptr %vctx, i64 0, i32 26
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nm_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nl_p, align 4
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %hero_swl = call %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths %pass_swl)
  %it64 = sext i32 %iter to i64
  %hbase = mul i64 %it64, %ppi
  %l_null = icmp eq ptr %lights, null
  br i1 %force, label %init_materials, label %begin_photons
init_materials:
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  call void @pbrt_sampler_init(ptr %material_sampler, i32 1, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %material_sampler, i32 1, i32 1)
  br label %begin_photons
begin_photons:
  br i1 %l_null, label %done, label %ph_loop

ph_loop:
  %pi = phi i64 [ %start, %begin_photons ], [ %pi1, %ph_next ]
  %pdone = icmp sge i64 %pi, %end
  br i1 %pdone, label %done, label %ph_start

ph_start:
  store %struct.SampledWavelengths %pass_swl, ptr %photon_swl, align 16
  br i1 %force, label %seed_materials, label %choose_light
seed_materials:
  ; No dependence on previous camera tiles, log replay or worker assignment.
  %pi32 = trunc i64 %pi to i32
  %stream = xor i32 %iter, -1
  call void @pbrt_sampler_start_pixel(ptr %material_sampler, i32 %pi32, i32 %stream, i32 0, i32 0)
  br label %choose_light
choose_light:
  %hidx = add i64 %hbase, %pi
  %ul = call float @sppm_halton_sample(i32 0, i64 %hidx, i32 %seed)
  %pick = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %shoot_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %ul, ptr %p_l_a)
  %lid = extractvalue { i32, float } %pick, 0
  %p_l = load float, ptr %p_l_a, align 4
  %lok0 = icmp sge i32 %lid, 0
  %lok0b = icmp slt i32 %lid, %n_lights
  %lok1 = fcmp ogt float %p_l, 0.0
  %lok0a = and i1 %lok0, %lok0b
  %lok = and i1 %lok0a, %lok1
  br i1 %lok, label %ph_le, label %ph_next

ph_le:
  %u0x = call float @sppm_halton_sample(i32 1, i64 %hidx, i32 %seed)
  %u0y = call float @sppm_halton_sample(i32 2, i64 %hidx, i32 %seed)
  %u1x = call float @sppm_halton_sample(i32 3, i64 %hidx, i32 %seed)
  %u1y = call float @sppm_halton_sample(i32 4, i64 %hidx, i32 %seed)
  %utri = extractvalue { i32, float } %pick, 1
  %ul0_0 = insertvalue %struct.Vec2f poison, float %u0x, 0
  %ul0 = insertvalue %struct.Vec2f %ul0_0, float %u0y, 1
  %ul1_0 = insertvalue %struct.Vec2f poison, float %u1x, 0
  %ul1 = insertvalue %struct.Vec2f %ul1_0, float %u1y, 1

  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ok_le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f %ul0, %struct.Vec2f %ul1, float %utri, <4 x float> %lams, ptr %les)
  %leb = icmp ne i32 %ok_le, 0
  br i1 %leb, label %ph_init_ray, label %ph_next

ph_init_ray:
  %le_L = load <4 x float>, ptr %les, align 16
  %le_p_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 1
  %le_d_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 2
  %le_n_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 3
  %le_pp_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  %le_pd_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 5
  %le_hn_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 6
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
  br i1 %good, label %ph_prep, label %ph_next

ph_prep:
  %has_n = icmp ne i32 %le_hn, 0
  br i1 %has_n, label %ph_area_o, label %ph_std_o
ph_area_o:
  %acos_a = call float @pbrt_abs_dot_normal(%struct.Vec3f %le_n, %struct.Vec3f %le_d)
  %le_err_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 8
  %pe = load %struct.Vec3f, ptr %le_err_p, align 4
  %ro_a = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %pe, %struct.Vec3f %le_n, %struct.Vec3f %le_d)
  br label %ph_beta
ph_std_o:
  br label %ph_beta
ph_beta:
  %acos = phi float [ %acos_a, %ph_area_o ], [ 1.0, %ph_std_o ]
  %ro0 = phi %struct.Vec3f [ %ro_a, %ph_area_o ], [ %le_p, %ph_std_o ]
  %den0 = fmul float %p_l, %le_pp
  %den = fmul float %den0, %le_pd
  %cosines = call <4 x float> @splat4(float %acos)
  %dens = call <4 x float> @splat4(float %den)
  %numerator = fmul <4 x float> %le_L, %cosines
  %beta0 = fdiv <4 x float> %numerator, %dens
  %den_ok = fcmp ogt float %den, 0.0
  br i1 %den_ok, label %b_loop, label %ph_next

b_loop:
  %depth = phi i32 [ 0, %ph_beta ], [ %depth1, %b_step ], [ %depth, %iface_pass ]
  %hdim = phi i32 [ 5, %ph_beta ], [ %hdim_next, %b_step ], [ %hdim, %iface_pass ]
  %beta = phi <4 x float> [ %beta0, %ph_beta ], [ %beta_next, %b_step ], [ %beta, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %ph_beta ], [ %nro, %b_step ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %le_d, %ph_beta ], [ %nrd, %b_step ], [ %rd, %iface_pass ]

  %bdone = icmp sge i32 %depth, %max_depth
  br i1 %bdone, label %ph_next, label %b_trace

b_trace:
  %hit = call i32 @pbrt_bvh_intersect_at(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float f0x7F800000, ptr %si, float %ray_time)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %b_hit, label %ph_next

b_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  ; Deposit at the intersection before resolving a mix or a null interface.
  %gt0 = icmp sgt i32 %depth, 0
  br i1 %gt0, label %lookup_grid, label %check_material

lookup_grid:
  call void @sppm_to_grid(%struct.Vec3f %si_p, %struct.Bounds3f %gbounds, ptr %gr_p, ptr %gx_a, ptr %gy_a, ptr %gz_a)
  %gx = load i32, ptr %gx_a, align 4
  %gy = load i32, ptr %gy_a, align 4
  %gz = load i32, ptr %gz_a, align 4
  %h = call i32 @sppm_grid_hash(i32 %gx, i32 %gy, i32 %gz, i32 %hash_size)
  %h64 = zext i32 %h to i64
  %head_p = getelementptr inbounds ptr, ptr %grid, i64 %h64
  ; Grid is immutable during Pass 3 (synchronized by Pass 2 barrier) -> plain load
  %head = load ptr, ptr %head_p, align 8
  %wi_ph = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  br label %node_loop

node_loop:
  %node = phi ptr [ %head, %lookup_grid ], [ %next_node, %node_next ]
  %is_null = icmp eq ptr %node, null
  br i1 %is_null, label %check_material, label %node_chk

node_chk:
  %n_nxt_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 0
  %n_pid_p = getelementptr inbounds %struct.SPPMGridNode, ptr %node, i64 0, i32 1
  %next_node = load ptr, ptr %n_nxt_p, align 8
  call void @llvm.prefetch.p0(ptr %next_node, i32 0, i32 3, i32 1)
  ; A visible point has one entry per overlapped cell, not per bucket.
  %match = call i1 @sppm_same_cell(ptr %node, i32 %gx, i32 %gy, i32 %gz)
  br i1 %match, label %check_radius, label %node_next
check_radius:
  %pidx32 = load i32, ptr %n_pid_p, align 4
  %pidx64 = zext i32 %pidx32 to i64
  %pix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %pidx64
  %rp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 0
  %vp_pp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 5
  %rad = load float, ptr %rp, align 4
  %vp_p = load %struct.Vec3f, ptr %vp_pp, align 4
  %diff = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %vp_p, %struct.Vec3f %si_p)
  %in_r = call i1 @sppm_in_radius(%struct.Vec3f %diff, float %rad)
  br i1 %in_r, label %node_accum, label %node_next

node_accum:
  %vp_wop = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 6
  %vp_nsp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 7
  %vp_dpp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 8
  %vp_uvp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 9
  %vp_mp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 10
  %vp_bp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 11
  %vp_tp = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 12
  %vp_wo = load %struct.Vec3f, ptr %vp_wop, align 4
  %vp_ns = load %struct.Vec3f, ptr %vp_nsp, align 4
  %vp_dp = load %struct.Vec3f, ptr %vp_dpp, align 4
  %vp_uv = load %struct.Vec2f, ptr %vp_uvp, align 4
  %vp_mid = load i32, ptr %vp_mp, align 4
  %vp_beta = load <4 x float>, ptr %vp_bp, align 16
  %vp_tri = load i32, ptr %vp_tp, align 4

  %vpm_ok0 = icmp sge i32 %vp_mid, 0
  %vpm_ok1 = icmp slt i32 %vp_mid, %n_mats
  %vpm_ok = and i1 %vpm_ok0, %vpm_ok1
  br i1 %vpm_ok, label %vp_material, label %node_inc_m
vp_material:
  br i1 %force, label %restore_rho, label %node_eval_f
restore_rho:
  %rho_p = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 14
  %rho = load <4 x float>, ptr %rho_p, align 16
  call void @pbrt_bsdf_diffuse_spectrum(ptr %replacement, <4 x float> %rho)
  br label %node_eval_f

node_eval_f:
  %vp_mats = phi ptr [ %mats, %vp_material ], [ %replacement, %restore_rho ]
  br i1 %has_diffs, label %load_vp_diffs, label %scatter
load_vp_diffs:
  %vp_diff_p = getelementptr %struct.TextureDiffs, ptr %vp_diffs, i64 %pidx64
  %filtered = load %struct.TextureDiffs, ptr %vp_diff_p, align 8
  br label %scatter
scatter:
  %vp_uvd = phi %struct.TextureDiffs [ zeroinitializer, %node_eval_f ], [ %filtered, %load_vp_diffs ]
  ; The visible point uses the default BSDF::f mode (Radiance), not the photon transport mode.
  %f_vp = call <4 x float> @pbrt_bsdf_f_diff(ptr %vp_mats, i32 %vp_mid, ptr %textures, %struct.Vec3f %vp_p, i32 %vp_tri, %struct.Vec3f %vp_ns, %struct.Vec3f %vp_dp, %struct.Vec2f %vp_uv, %struct.TextureDiffs %vp_uvd, %struct.Vec3f %vp_wo, %struct.Vec3f %wi_ph, <4 x float> %lams, i32 0)
  %phi0 = fmul <4 x float> %beta, %f_vp
  %pblk = call i32 @pbrt_spec_is_black(<4 x float> %phi0)
  %p_nb = icmp eq i32 %pblk, 0
  br i1 %p_nb, label %node_splat, label %node_inc_m

node_splat:
  %phi = fmul <4 x float> %vp_beta, %phi0
  %hero_p = getelementptr inbounds %struct.SPPMPixel, ptr %pix, i64 0, i32 13
  %hero_flag = load i32, ptr %hero_p, align 4
  %vp_hero = icmp ne i32 %hero_flag, 0
  %light_swl = load %struct.SampledWavelengths, ptr %photon_swl, align 16
  %wl = select i1 %vp_hero, %struct.SampledWavelengths %hero_swl, %struct.SampledWavelengths %light_swl
  %rgb = call %struct.Vec3f @sppm_output_rgb(<4 x float> %phi, ptr %vctx, %struct.SampledWavelengths %wl)
  %cr = extractvalue %struct.Vec3f %rgb, 0
  %cg = extractvalue %struct.Vec3f %rgb, 1
  %cb = extractvalue %struct.Vec3f %rgb, 2
  %sr = fsub float %cr, %cr
  %sg = fsub float %cg, %cg
  %sb = fsub float %cb, %cb
  %o0 = fcmp oeq float %sr, 0.0
  %o1 = fcmp oeq float %sg, 0.0
  %o2 = fcmp oeq float %sb, 0.0
  %o01 = and i1 %o0, %o1
  %ok_rgb = and i1 %o01, %o2
  %finite = select i1 %ok_rgb, %struct.Vec3f %rgb, %struct.Vec3f zeroinitializer
  br label %node_inc_m

node_inc_m:
  %hit_rgb = phi %struct.Vec3f [ %finite, %node_splat ], [ zeroinitializer, %scatter ], [ zeroinitializer, %node_accum ]
  %direct = icmp eq ptr %log, null
  br i1 %direct, label %deposit, label %record

deposit:
  call void @sppm_deposit(ptr %accs, i32 %pidx32, %struct.Vec3f %hit_rgb)
  br label %node_next

record:
  %used = load i32, ptr %log, align 4
  %pending = add i32 %used, 1
  store i32 %pending, ptr %log, align 4
  ; Count 4097 marks overflow. No partial deposit reached the shared array.
  %fits = icmp ult i32 %used, 4096
  br i1 %fits, label %append, label %done
append:
  %entry_ptr = getelementptr inbounds %struct.SPPMBlock, ptr %log, i64 0, i32 1, i32 %used
  %event0 = insertvalue %struct.SPPMDeposit poison, i32 %pidx32, 0
  %event = insertvalue %struct.SPPMDeposit %event0, %struct.Vec3f %hit_rgb, 1
  store %struct.SPPMDeposit %event, ptr %entry_ptr, align 4
  br label %node_next

node_next:
  br label %node_loop

check_material:
  ; D3-H8: Bounds-check mat_id before indexing mats
  %pm_ok0 = icmp sge i32 %mat_id0, 0
  %pm_ok1 = icmp slt i32 %mat_id0, %n_mats
  %pm_ok2 = icmp ne ptr %mats, null
  %pm_ok01 = and i1 %pm_ok0, %pm_ok1
  %pm_ok = and i1 %pm_ok01, %pm_ok2
  br i1 %pm_ok, label %ph_footprint, label %ph_next
ph_footprint:
  br i1 %textured, label %estimate, label %ph_chk_iface
estimate:
  %scale = load float, ptr %approx_p, align 4
  %approx = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %sc, ptr %cam_md, float %scale, ptr %si, float %ray_time)
  br label %ph_chk_iface

ph_chk_iface:
  %uvd = phi %struct.TextureDiffs [ zeroinitializer, %ph_footprint ], [ %approx, %estimate ]
  ; Resolve MixMaterial (kind == 9) & skip Interface material
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix_p = icmp eq i32 %mk0, 9
  br i1 %is_mix_p, label %ph_res_mix, label %ph_after_mix
ph_res_mix:
  %mid_prm = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  %prm_ok0 = icmp sge i32 %mid_prm, 0
  %prm_ok1 = icmp slt i32 %mid_prm, %n_mats
  %prm_ok = and i1 %prm_ok0, %prm_ok1
  br i1 %prm_ok, label %ph_res_mix_ok, label %ph_next
ph_res_mix_ok:
  %m64_prm = sext i32 %mid_prm to i64
  %mp_prm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_prm
  %mk_prm = load i32, ptr %mp_prm, align 4
  br label %ph_after_mix
ph_after_mix:
  %mat_id = phi i32 [ %mat_id0, %ph_chk_iface ], [ %mid_prm, %ph_res_mix_ok ]
  %mp = phi ptr [ %mp0, %ph_chk_iface ], [ %mp_prm, %ph_res_mix_ok ]
  %mk = phi i32 [ %mk0, %ph_chk_iface ], [ %mk_prm, %ph_res_mix_ok ]
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %iface_pass, label %bounce_photon

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  br label %b_loop

; Continue the photon after depositing at this vertex.
bounce_photon:
  call void @sppm_update_wavelengths(ptr %photon_swl, ptr %mp)
  store i32 %mat_id, ptr %si_mat_p, align 4
  ; Inline bump-map guard (mp from ph_chk_iface dominates bounce_photon)
  %f17_pp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17_p = load i32, ptr %f17_pp, align 4
  %hb_pm = and i32 %f17_p, -16
  %hb_p0 = icmp ne i32 %hb_pm, 0
  %hb_p = call i1 @llvm.expect.i1(i1 %hb_p0, i1 false)
  br i1 %hb_p, label %do_ph_bump, label %after_ph_bump
do_ph_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, %struct.TextureDiffs %uvd)
  br label %after_ph_bump
after_ph_bump:
  br i1 %force, label %ph_replace, label %ph_sample
ph_replace:
  call void @pbrt_prepare_diffuse(ptr %replacement, ptr %mats, i32 %mat_id, ptr %textures, ptr %si, %struct.TextureDiffs %uvd, <4 x float> %lams, ptr %material_sampler)
  br label %ph_sample
ph_sample:
  %ph_mats = phi ptr [ %mats, %after_ph_bump ], [ %replacement, %ph_replace ]
  %ph_id = phi i32 [ %mat_id, %after_ph_bump ], [ 0, %ph_replace ]
  %first_scatter = icmp eq i32 %depth, 0
  br i1 %first_scatter, label %check_portal, label %sample_photon
check_portal:
  %passes = call i1 @pbrt_portal_accepts_first_scatter(ptr %lt, %struct.Vec3f %si_p)
  br i1 %passes, label %sample_photon, label %ph_next
sample_photon:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %hd1 = add nuw nsw i32 %hdim, 1
  %hd2 = add nuw nsw i32 %hdim, 2
  %hd3 = add nuw nsw i32 %hdim, 3
  %hdim_next = add nuw nsw i32 %hdim, 4
  ; Sequence Sample1D before Sample2D explicitly (left-to-right):
  ; use dimension d for lobe, (d+1, d+2) for direction.
  %uc = call float @sppm_halton_sample(i32 %hdim, i64 %hidx, i32 %seed)
  %ux = call float @sppm_halton_sample(i32 %hd1, i64 %hidx, i32 %seed)
  %uy = call float @sppm_halton_sample(i32 %hd2, i64 %hidx, i32 %seed)
  %ub0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %ub = insertvalue %struct.Vec2f %ub0, float %uy, 1

  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr %ph_mats, i32 %ph_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.TextureDiffs %uvd, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %ub, <4 x float> %lams, i32 1)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf
  br i1 %bs_g, label %ph_rr, label %ph_next

ph_rr:
  %cos_b = call float @pbrt_abs_dot_normal(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  ; Photon vertices: v4 multiplies beta first and, unlike BDPT, does
  ; not apply an adjoint shading-normal correction here.
  %cos4_b = call <4 x float> @splat4(float %cos_b)
  %pdf4_b = call <4 x float> @splat4(float %bs_pdf)
  %b0 = fmul <4 x float> %beta, %bs_f
  %b1 = fmul <4 x float> %b0, %cos4_b
  %bnew = fdiv <4 x float> %b1, %pdf4_b
  %mb_old = call float @spec4_max(<4 x float> %beta)
  %mb_new = call float @spec4_max(<4 x float> %bnew)
  %old_pos = fcmp ogt float %mb_old, 0.0
  %new_pos = fcmp ogt float %mb_new, 0.0
  %rr_ok = and i1 %old_pos, %new_pos
  br i1 %rr_ok, label %ph_rr_eval, label %ph_next
ph_rr_eval:
  %rat = fdiv float %mb_new, %mb_old
  %need_rr = fcmp olt float %rat, 1.0
  br i1 %need_rr, label %ph_rr_draw, label %b_step
ph_rr_draw:
  ; Deferred Halton draw: skipped whenever BSDF failed or q == 0 (stateless Halton -> bit-exact)
  %q = fsub float 1.0, %rat
  %urr = call float @sppm_halton_sample(i32 %hd3, i64 %hidx, i32 %seed)
  %kill = fcmp ult float %urr, %q
  br i1 %kill, label %ph_next, label %b_step_chk
b_step_chk:
  %omq = fsub float 1.0, %q
  %omq_b = fcmp ule float %omq, 0.0
  br i1 %omq_b, label %ph_next, label %b_step_sc
b_step_sc:
  %survival = call <4 x float> @splat4(float %omq)
  %bnew_rr = fdiv <4 x float> %bnew, %survival
  br label %b_step

b_step:
  %beta_next = phi <4 x float> [ %bnew, %ph_rr_eval ], [ %bnew_rr, %b_step_sc ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  %depth1 = add nuw nsw i32 %depth, 1
  br label %b_loop

ph_next:
  %pi1 = add i64 %pi, 1
  br label %ph_loop

done:
  ret void
}

; Each task owns a contiguous interval of 64 Halton indices. The batch is
; bounded to 128 blocks (8192 photons); only the last block may be short.
define internal i64 @sppm_block_count(i64 %photons) nounwind memory(none) alwaysinline {
entry:
  %last = sub i64 %photons, 1
  %index = lshr i64 %last, 6
  %blocks = add i64 %index, 1
  %count = call i64 @llvm.umin.i64(i64 %blocks, i64 128)
  ret i64 %count
}

define internal void @sppm_photon_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %batch) nounwind {
entry:
  %basep = getelementptr inbounds %struct.SPPMBatch, ptr %batch, i64 0, i32 2
  %logsp = getelementptr inbounds %struct.SPPMBatch, ptr %batch, i64 0, i32 1
  %first = load i64, ptr %basep, align 8
  %logs = load ptr, ptr %logsp, align 8
  %ctx = load ptr, ptr %batch, align 8
  %ppip = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 12
  %ppi = load i64, ptr %ppip, align 8
  br label %blocks
blocks:
  %i = phi i64 [ %start, %entry ], [ %next, %trace ]
  %more = icmp ult i64 %i, %end
  br i1 %more, label %trace, label %done
trace:
  %log = getelementptr inbounds %struct.SPPMBlock, ptr %logs, i64 %i
  store i32 0, ptr %log, align 4
  %offset = shl i64 %i, 6
  %lo = add i64 %first, %offset
  %limit = add i64 %lo, 64
  %hi = call i64 @llvm.umin.i64(i64 %limit, i64 %ppi)
  call void @sppm_trace_block(i64 %lo, i64 %hi, ptr %log, ptr %ctx)
  %next = add i64 %i, 1
  br label %blocks
done:
  ret void
}

define internal void @sppm_shoot_photons(ptr %ctx, ptr %logs, ptr %accs, i64 %ppi) nounwind {
entry:
  %batch = alloca %struct.SPPMBatch, align 8
  %serial = icmp eq ptr %logs, null
  br i1 %serial, label %direct, label %init
direct:
  call void @sppm_trace_block(i64 0, i64 %ppi, ptr null, ptr %ctx)
  ret void
init:
  %logsp = getelementptr inbounds %struct.SPPMBatch, ptr %batch, i64 0, i32 1
  %basep = getelementptr inbounds %struct.SPPMBatch, ptr %batch, i64 0, i32 2
  store ptr %ctx, ptr %batch, align 8
  store ptr %logs, ptr %logsp, align 8
  br label %shoot
shoot:
  %first = phi i64 [ 0, %init ], [ %nextbatch, %advance ]
  store i64 %first, ptr %basep, align 8
  %remaining = sub i64 %ppi, %first
  %count = call i64 @sppm_block_count(i64 %remaining)
  call void @lml_parallel_for(i64 0, i64 %count, i64 1, ptr @sppm_photon_worker, ptr %batch)
  br label %merge
merge:
  %i = phi i64 [ 0, %shoot ], [ %next, %advance_block ]
  %log = getelementptr inbounds %struct.SPPMBlock, ptr %logs, i64 %i
  %n = load i32, ptr %log, align 4
  %overflow = icmp ugt i32 %n, 4096
  br i1 %overflow, label %retry, label %records
retry:
  ; Discard the incomplete log. Tracing the exact block directly is lossless.
  %offset = shl i64 %i, 6
  %lo = add i64 %first, %offset
  %limit = add i64 %lo, 64
  %hi = call i64 @llvm.umin.i64(i64 %limit, i64 %ppi)
  call void @sppm_trace_block(i64 %lo, i64 %hi, ptr null, ptr %ctx)
  br label %advance_block
records:
  %j = phi i32 [ 0, %merge ], [ %j1, %apply ]
  %more = icmp ult i32 %j, %n
  br i1 %more, label %apply, label %advance_block
apply:
  %ptr = getelementptr inbounds %struct.SPPMBlock, ptr %log, i64 0, i32 1, i32 %j
  %hit = load %struct.SPPMDeposit, ptr %ptr, align 4
  %pixel = extractvalue %struct.SPPMDeposit %hit, 0
  %value = extractvalue %struct.SPPMDeposit %hit, 1
  call void @sppm_deposit(ptr %accs, i32 %pixel, %struct.Vec3f %value)
  %j1 = add i32 %j, 1
  br label %records
advance_block:
  %next = add i64 %i, 1
  %another = icmp ult i64 %next, %count
  br i1 %another, label %merge, label %advance
advance:
  %nextbatch = add i64 %first, 8192
  %again = icmp ult i64 %nextbatch, %ppi
  br i1 %again, label %shoot, label %done
done:
  ret void
}

; ============================================================================
; 4. Parallel Reduction, Pixel Update & Film Write Workers
; ============================================================================

define internal void @sppm_bounds_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %br_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 19
  %np_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 20
  %bc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 21
  %pixels = load ptr, ptr %pix_p, align 8
  %b_red = load ptr, ptr %br_p, align 8
  %npix = load i64, ptr %np_p, align 8
  %b_chunks = load i64, ptr %bc_p, align 8
  %empty_b = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %c_loop

c_loop:
  %ci = phi i64 [ %start, %entry ], [ %ci1, %c_store ]
  %cdone = icmp sge i64 %ci, %end
  br i1 %cdone, label %done, label %c_start

c_start:
  %ci1 = add nuw nsw i64 %ci, 1
  %lo_num = mul nsw i64 %ci, %npix
  %lo = sdiv i64 %lo_num, %b_chunks
  %hi_num = mul nsw i64 %ci1, %npix
  %hi = sdiv i64 %hi_num, %b_chunks
  br label %b_scan

b_scan:
  %bi = phi i64 [ %lo, %c_start ], [ %bi1, %b_next ]
  %gbox = phi %struct.Bounds3f [ %empty_b, %c_start ], [ %gbox_n, %b_next ]
  %max_r = phi float [ 0.0, %c_start ], [ %max_r_n, %b_next ]
  %any_vp = phi i32 [ 0, %c_start ], [ %any_vp_n, %b_next ]
  %bdone = icmp sge i64 %bi, %hi
  br i1 %bdone, label %c_store, label %b_step

b_step:
  %bp = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %bi
  %bvp_p = getelementptr inbounds %struct.SPPMPixel, ptr %bp, i64 0, i32 4
  %bvp = load i32, ptr %bvp_p, align 4
  %has_b = icmp ne i32 %bvp, 0
  br i1 %has_b, label %b_add, label %b_next

b_add:
  %rad_p = getelementptr inbounds %struct.SPPMPixel, ptr %bp, i64 0, i32 0
  %bpp_p = getelementptr inbounds %struct.SPPMPixel, ptr %bp, i64 0, i32 5
  %br = load float, ptr %rad_p, align 4
  %bpp = load %struct.Vec3f, ptr %bpp_p, align 4
  %br_up = call float @lml_next_float_up(float %br)
  %brv = call %struct.Vec3f @pbrt_vec3_make(float %br_up, float %br_up, float %br_up)
  %bmn = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %bpp, %struct.Vec3f %brv)
  %bmx = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %bpp, %struct.Vec3f %brv)
  %gb1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gbox, %struct.Vec3f %bmn)
  %gb2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gb1, %struct.Vec3f %bmx)
  %mr_gt = fcmp ogt float %br, %max_r
  %mr1 = select i1 %mr_gt, float %br, float %max_r
  br label %b_next

b_next:
  %gbox_n = phi %struct.Bounds3f [ %gbox, %b_step ], [ %gb2, %b_add ]
  %max_r_n = phi float [ %max_r, %b_step ], [ %mr1, %b_add ]
  %any_vp_n = phi i32 [ %any_vp, %b_step ], [ 1, %b_add ]
  %bi1 = add nuw nsw i64 %bi, 1
  br label %b_scan

c_store:
  %slot = getelementptr inbounds %struct.SPPMBoundsRed, ptr %b_red, i64 %ci
  %s0 = getelementptr inbounds %struct.SPPMBoundsRed, ptr %slot, i64 0, i32 0
  %s1 = getelementptr inbounds %struct.SPPMBoundsRed, ptr %slot, i64 0, i32 1
  %s2 = getelementptr inbounds %struct.SPPMBoundsRed, ptr %slot, i64 0, i32 2
  store %struct.Bounds3f %gbox, ptr %s0, align 4
  store float %max_r, ptr %s1, align 4
  store i32 %any_vp, ptr %s2, align 4
  br label %c_loop

done:
  ret void
}

define internal void @sppm_upd_pixels_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %acc_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 18
  %pixels = load ptr, ptr %pix_p, align 8
  %accs = load ptr, ptr %acc_p, align 8
  br label %up_loop

up_loop:
  %ui = phi i64 [ %start, %entry ], [ %ui1, %up_next ]
  %udone = icmp sge i64 %ui, %end
  br i1 %udone, label %done, label %up_step

up_step:
  %up = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %ui
  %ua = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %accs, i64 %ui
  %um_p = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 1
  %uvp_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 4
  %m = load i64, ptr %um_p, align 8
  %has_m = icmp ne i64 %m, 0
  br i1 %has_m, label %up_shrink, label %up_clear_vp

up_shrink:
  %ur_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 0
  %ut_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 2
  %un_p = getelementptr inbounds %struct.SPPMPixel, ptr %up, i64 0, i32 3
  %up0 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 0, i64 0
  %up1 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 0, i64 1
  %up2 = getelementptr inbounds %struct.SPPMPhotonAcc, ptr %ua, i64 0, i32 0, i64 2

  %r_old = load float, ptr %ur_p, align 4
  %n_old = load float, ptr %un_p, align 4
  %tau_old = load %struct.Vec3f, ptr %ut_p, align 4
  %p0 = load float, ptr %up0, align 4
  %p1 = load float, ptr %up1, align 4
  %p2 = load float, ptr %up2, align 4
  %phi_v = call %struct.Vec3f @pbrt_vec3_make(float %p0, float %p1, float %p2)

  %mf = uitofp i64 %m to float
  %gm = fmul float f0x3F2AAAAB, %mf ; gamma = 2/3
  %n_new = fadd float %n_old, %gm
  %nm = fadd float %n_old, %mf
  %ratio = fdiv float %n_new, %nm
  %sq_rat = call float @llvm.sqrt.f32(float %ratio)
  %r_new = fmul float %r_old, %sq_rat

  %tau_sum = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %tau_old, %struct.Vec3f %phi_v)
  %tx0 = extractvalue %struct.Vec3f %tau_sum, 0
  %ty0 = extractvalue %struct.Vec3f %tau_sum, 1
  %tz0 = extractvalue %struct.Vec3f %tau_sum, 2
  ; Keep v4's rounded rNew^2 and rOld^2 instead of reusing the count ratio.
  %r2_new = fmul float %r_new, %r_new
  %r2_old = fmul float %r_old, %r_old
  %shrink = fdiv float %r_new, %r_old
  %factor = fmul float %shrink, %shrink
  %tx1 = call float @sppm_shrink_flux(float %tx0, float %r2_new, float %r2_old, float %factor)
  %ty1 = call float @sppm_shrink_flux(float %ty0, float %r2_new, float %r2_old, float %factor)
  %tz1 = call float @sppm_shrink_flux(float %tz0, float %r2_new, float %r2_old, float %factor)
  %tau_new = call %struct.Vec3f @pbrt_vec3_make(float %tx1, float %ty1, float %tz1)

  store float %r_new, ptr %ur_p, align 4
  store float %n_new, ptr %un_p, align 4
  store %struct.Vec3f %tau_new, ptr %ut_p, align 4
  store i64 0, ptr %um_p, align 8
  store float 0.0, ptr %up0, align 4
  store float 0.0, ptr %up1, align 4
  store float 0.0, ptr %up2, align 4
  br label %up_clear_vp

up_clear_vp:
  store i32 0, ptr %uvp_p, align 4
  br label %up_next

up_next:
  %ui1 = add nuw nsw i64 %ui, 1
  br label %up_loop

done:
  ret void
}

define internal void @sppm_write_film_worker(i64 %start, i64 %end, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %pix_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 1
  %x0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 6
  %y0_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 7
  %cw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 8
  %ppi_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 12
  %x1_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 23
  %fw_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 24
  %fh_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 25
  %fp_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 27

  %pixels = load ptr, ptr %pix_p, align 8
  %x0 = load i32, ptr %x0_p, align 4
  %y0 = load i32, ptr %y0_p, align 4
  %cw = load i32, ptr %cw_p, align 4
  %ppi = load i64, ptr %ppi_p, align 8
  %x1 = load i32, ptr %x1_p, align 4
  %full_w = load i32, ptr %fw_p, align 4
  %full_h = load i32, ptr %fh_p, align 4
  %film_pix = load ptr, ptr %fp_p, align 8
  ; Reconstruct Ld / nIterations + tau / (totalPhotons * Pi * r^2).
  %iter_p = getelementptr inbounds %struct.SPPMCtx, ptr %vctx, i64 0, i32 10
  %iterations = load i32, ptr %iter_p, align 4
  %iterations64 = zext i32 %iterations to i64
  %total = mul i64 %iterations64, %ppi
  %photons = uitofp i64 %total to float
  %nf = uitofp i32 %iterations to float
  %np_pi = fmul float %photons, f0x40490FDB
  %cw64 = sext i32 %cw to i64
  %fw64 = sext i32 %full_w to i64
  %y_start = trunc i64 %start to i32
  %y_end = trunc i64 %end to i32
  %p_ok = icmp ne ptr %film_pix, null
  br label %wy_loop

wy_loop:
  %wy = phi i32 [ %y_start, %entry ], [ %wy1, %wy_next ]
  %wyd = icmp sge i32 %wy, %y_end
  br i1 %wyd, label %done, label %wy_prep

wy_prep:
  %wly = sub nsw i32 %wy, %y0
  %wly64 = sext i32 %wly to i64
  %wrow = mul nsw i64 %wly64, %cw64
  %wy64 = sext i32 %wy to i64
  %frow = mul nsw i64 %wy64, %fw64
  %h_ok0 = icmp sge i32 %wy, 0
  %h_ok1 = icmp slt i32 %wy, %full_h
  %hy_ok = and i1 %h_ok0, %h_ok1
  %hp_ok = and i1 %hy_ok, %p_ok
  br label %wx_loop

wx_loop:
  %wx = phi i32 [ %x0, %wy_prep ], [ %wx1, %wx_next ]
  %wxd = icmp sge i32 %wx, %x1
  br i1 %wxd, label %wy_next, label %wx_step

wx_step:
  %wlx = sub nsw i32 %wx, %x0
  %wlx64 = sext i32 %wlx to i64
  %wpidx = add nsw i64 %wrow, %wlx64
  %wpix = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %wpidx
  %wr_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 0
  %wld_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 1
  %wtau_p = getelementptr inbounds %struct.SPPMPixel, ptr %wpix, i64 0, i32 2
  %wrad = load float, ptr %wr_p, align 4
  %wld = load %struct.Vec3f, ptr %wld_p, align 4
  %wtau = load %struct.Vec3f, ptr %wtau_p, align 4
  %ldr = extractvalue %struct.Vec3f %wld, 0
  %tr = extractvalue %struct.Vec3f %wtau, 0
  %r_dir = fdiv float %ldr, %nf
  %r_ind = call float @sppm_indirect(float %tr, float %np_pi, float %wrad)
  %rf = fadd float %r_dir, %r_ind
  %ldg = extractvalue %struct.Vec3f %wld, 1
  %tg = extractvalue %struct.Vec3f %wtau, 1
  %g_dir = fdiv float %ldg, %nf
  %g_ind = call float @sppm_indirect(float %tg, float %np_pi, float %wrad)
  %gf = fadd float %g_dir, %g_ind
  %ldb = extractvalue %struct.Vec3f %wld, 2
  %tb = extractvalue %struct.Vec3f %wtau, 2
  %b_dir = fdiv float %ldb, %nf
  %b_ind = call float @sppm_indirect(float %tb, float %np_pi, float %wrad)
  %bf = fadd float %b_dir, %b_ind

  %w_ok0 = icmp sge i32 %wx, 0
  %w_ok1 = icmp slt i32 %wx, %full_w
  %wx_ok = and i1 %w_ok0, %w_ok1
  %wf_ok = and i1 %wx_ok, %hp_ok
  br i1 %wf_ok, label %wx_store, label %wx_next

wx_store:
  %wx64 = sext i32 %wx to i64
  %fidx = add nsw i64 %frow, %wx64
  %fp0 = getelementptr inbounds <4 x double>, ptr %film_pix, i64 %fidx
  %v0 = insertelement <4 x float> poison, float %rf, i32 0
  %v1 = insertelement <4 x float> %v0, float %gf, i32 1
  %v2 = insertelement <4 x float> %v1, float %bf, i32 2
  %v3 = insertelement <4 x float> %v2, float 1.0, i32 3
  %rgbw = fpext <4 x float> %v3 to <4 x double>
  store <4 x double> %rgbw, ptr %fp0, align 8
  br label %wx_next

wx_next:
  %wx1 = add nsw i32 %wx, 1
  br label %wx_loop

wy_next:
  %wy1 = add nsw i32 %wy, 1
  br label %wy_loop

done:
  ret void
}

; ============================================================================
; 5. SPPM Render Entrypoints
; ============================================================================

define dso_local float @pbrt_render_sppm_film(ptr %sc) nounwind {
entry:
  %shoot_ls = alloca %struct.PbrtLightSampler, align 8
  %ctx = alloca %struct.SPPMCtx, align 16

  %t0 = call i64 @lml_time_monotonic_ns()
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fw_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %fh_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %x0_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %fpix_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9

  %full_w = load i32, ptr %fw_p, align 4
  %full_h = load i32, ptr %fh_p, align 4
  %x0_r = load i32, ptr %x0_p, align 4
  %y0_r = load i32, ptr %y0_p, align 4
  %x1_r = load i32, ptr %x1_p, align 4
  %y1_r = load i32, ptr %y1_p, align 4
  %film_pix = load ptr, ptr %fpix_p, align 8

  ; D3-C4: Validate full_w, full_h, film_pix != null, and clamp crop bounds inside [0,full_w]x[0,full_h]
  %fwb = icmp sle i32 %full_w, 0
  %fhb = icmp sle i32 %full_h, 0
  %fpn = icmp eq ptr %film_pix, null
  %fb0 = or i1 %fwb, %fhb
  %fbad = or i1 %fb0, %fpn
  br i1 %fbad, label %done_empty, label %clamp_film

clamp_film:
  %x0_l = icmp slt i32 %x0_r, 0
  %x0_a = select i1 %x0_l, i32 0, i32 %x0_r
  %x0_g = icmp sgt i32 %x0_a, %full_w
  %x0 = select i1 %x0_g, i32 %full_w, i32 %x0_a
  %x1_l = icmp slt i32 %x1_r, 0
  %x1_a = select i1 %x1_l, i32 0, i32 %x1_r
  %x1_g = icmp sgt i32 %x1_a, %full_w
  %x1 = select i1 %x1_g, i32 %full_w, i32 %x1_a
  %y0_l = icmp slt i32 %y0_r, 0
  %y0_a = select i1 %y0_l, i32 0, i32 %y0_r
  %y0_g = icmp sgt i32 %y0_a, %full_h
  %y0 = select i1 %y0_g, i32 %full_h, i32 %y0_a
  %y1_l = icmp slt i32 %y1_r, 0
  %y1_a = select i1 %y1_l, i32 0, i32 %y1_r
  %y1_g = icmp sgt i32 %y1_a, %full_h
  %y1 = select i1 %y1_g, i32 %full_h, i32 %y1_a

  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %cw_b = icmp sle i32 %cw, 0
  %ch_b = icmp sle i32 %ch, 0
  %c_bad = or i1 %cw_b, %ch_b
  br i1 %c_bad, label %done_empty, label %chk_npix

chk_npix:
  %cw64 = sext i32 %cw to i64
  %ch64 = sext i32 %ch to i64
  %npix = mul i64 %cw64, %ch64
  %np_b0 = icmp sle i64 %npix, 0
  %np_b1 = icmp sgt i64 %npix, 2147483647
  %empty_f = or i1 %np_b0, %np_b1
  br i1 %empty_f, label %done_empty, label %setup

done_empty:
  %te = call i64 @lml_time_monotonic_ns()
  %dte = sub i64 %te, %t0
  %dte_d = sitofp i64 %dte to double
  %sece_d = fdiv double %dte_d, 1.0e9
  %sece = fptrunc double %sece_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sece)
  ret float %sece

setup:
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh_bp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21, i32 6
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35

  %spp_r = load i32, ptr %spp_p, align 4
  %md_r = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %wb = load %struct.Bounds3f, ptr %bvh_bp, align 4
  ; Programmatic callers can render another integrator's scene as SPPM.
  ; Only a parsed SPPM scene has a photon seed in field 43.
  %kind_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %kind = load i32, ptr %kind_p, align 4
  %is_sppm = icmp eq i32 %kind, 9
  %photon_seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %permutation_p = select i1 %is_sppm, ptr %photon_seed_p, ptr %seed_p
  %seed = load i32, ptr %permutation_p, align 4
  %ei = load i32, ptr %ei_p, align 4
  %ef = load float, ptr %ef_p, align 4

  %spp_ok = icmp sgt i32 %spp_r, 0
  %n_iters = select i1 %spp_ok, i32 %spp_r, i32 1
  %md_ok = icmp sgt i32 %md_r, 0
  %max_depth = select i1 %md_ok, i32 %md_r, i32 0

  ; Initial search radius: extra_float if > 0, else 0.025 * max(world_diag, 0.1) (NaN/empty safe)
  %wmn = extractvalue %struct.Bounds3f %wb, 0
  %wmx = extractvalue %struct.Bounds3f %wb, 1
  %wmnx = extractvalue %struct.Vec3f %wmn, 0
  %wmxx = extractvalue %struct.Vec3f %wmx, 0
  %wb_emp = fcmp ugt float %wmnx, %wmxx
  %wdiag = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %wmx, %struct.Vec3f %wmn)
  %wdlen0 = call float @pbrt_vec3_len(%struct.Vec3f %wdiag)
  %swd = fsub float %wdlen0, %wdlen0
  %wd_bad = fcmp une float %swd, 0.0
  %wd_def = or i1 %wb_emp, %wd_bad
  %wdlen1 = select i1 %wd_def, float 1.0, float %wdlen0
  %wd_gt = fcmp ogt float %wdlen1, f0x3DCCCCCD ; 0.1
  %wdlen = select i1 %wd_gt, float %wdlen1, float f0x3DCCCCCD
  %r_auto = fmul float %wdlen, f0x3CCCCCCD ; 0.025
  %has_r = fcmp ogt float %ef, 0.0
  %init_rad = select i1 %has_r, float %ef, float %r_auto

  ; Default to the cropped pixel count, even for small renders.
  %has_ppi = icmp sgt i32 %ei, 0
  %ei64 = sext i32 %ei to i64
  %ppi = select i1 %has_ppi, i64 %ei64, i64 %npix

  ; Allocate SPPMPixel array & separate SPPMPhotonAcc array (eliminates false sharing!)
  %psz_p = getelementptr %struct.SPPMPixel, ptr null, i64 1
  %psz = ptrtoint ptr %psz_p to i64
  %pbytes = mul i64 %npix, %psz
  ; Save the actual footprint for evaluating the visible-point BSDF at
  ; photon hits. Forced diffuse already stores its sampled spectrum.
  %textures_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %textures_p, align 8
  %textured = icmp ne ptr %textures, null
  %force = call i1 @pbrt_force_diffuse_enabled(ptr %sc)
  %need_diffs = select i1 %force, i1 false, i1 %textured
  %diff_count = select i1 %need_diffs, i64 %npix, i64 0
  %dbytes = mul i64 %diff_count, ptrtoint (ptr getelementptr (%struct.TextureDiffs, ptr null, i32 1) to i64)
  %storage_bytes = add i64 %pbytes, %dbytes
  %pixels = call ptr @lml_alloc_zero(i64 %storage_bytes)
  %pix_null = icmp eq ptr %pixels, null
  br i1 %pix_null, label %done_empty, label %alloc_accs

alloc_accs:
  %accsz_p = getelementptr %struct.SPPMPhotonAcc, ptr null, i64 1
  %accsz = ptrtoint ptr %accsz_p to i64
  %accbytes = mul i64 %npix, %accsz
  %accs = call ptr @lml_alloc_zero(i64 %accbytes)
  %acc_null = icmp eq ptr %accs, null
  br i1 %acc_null, label %fail_accs, label %init_pix

fail_accs:
  call void @lml_free(ptr %pixels)
  br label %done_empty

init_pix:
  %ip = phi i64 [ 0, %alloc_accs ], [ %ip1, %init_pix ]
  %pp_i = getelementptr inbounds %struct.SPPMPixel, ptr %pixels, i64 %ip, i32 0
  store float %init_rad, ptr %pp_i, align 4
  %ip1 = add nuw nsw i64 %ip, 1
  %imore = icmp slt i64 %ip1, %npix
  br i1 %imore, label %init_pix, label %alloc_grid

alloc_grid:
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %shoot_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_halton_lut_init()
  call void @pbrt_light_sampler_init(ptr %shoot_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)
  %npix32 = trunc i64 %npix to i32
  %hash_size = call i32 @sppm_hash_table_size(i32 %npix32)
  %hs64 = zext i32 %hash_size to i64
  %gbytes = shl i64 %hs64, 3
  %grid = call ptr @lml_alloc_zero(i64 %gbytes)
  %grid_null = icmp eq ptr %grid, null
  br i1 %grid_null, label %fail_grid, label %alloc_arenas

fail_grid:
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)
  br label %done_empty

alloc_arenas:
  %nt0 = call i32 @lml_parallel_num_threads()
  %nt_ok = icmp sgt i32 %nt0, 0
  %nt = select i1 %nt_ok, i32 %nt0, i32 1
  %nt64 = sext i32 %nt to i64
  %asz_p = getelementptr %struct.PbrtArena, ptr null, i64 1
  %asz = ptrtoint ptr %asz_p to i64
  %abytes = mul i64 %nt64, %asz
  %arenas = call ptr @lml_alloc_zero(i64 %abytes)
  %ar_null = icmp eq ptr %arenas, null
  br i1 %ar_null, label %fail_arenas, label %alloc_bred

fail_arenas:
  call void @lml_free(ptr %grid)
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)
  br label %done_empty

alloc_bred:
  %brsz_p = getelementptr %struct.SPPMBoundsRed, ptr null, i64 1
  %brsz = ptrtoint ptr %brsz_p to i64
  %brbytes = mul i64 %nt64, %brsz
  %b_red = call ptr @lml_alloc_zero(i64 %brbytes)
  %br_null = icmp eq ptr %b_red, null
  br i1 %br_null, label %fail_bred, label %init_ar

fail_bred:
  call void @lml_free(ptr %arenas)
  call void @lml_free(ptr %grid)
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)
  br label %done_empty

init_ar:
  %ia = phi i32 [ 0, %alloc_bred ], [ %ia1, %init_ar ]
  %ia64 = sext i32 %ia to i64
  %ap = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %ia64
  call void @lml_arena_init(ptr %ap, i64 65536)
  %ia1 = add nuw nsw i32 %ia, 1
  %amore = icmp slt i32 %ia1, %nt
  br i1 %amore, label %init_ar, label %check_logs

check_logs:
  %blocks = call i64 @sppm_block_count(i64 %ppi)
  %many = icmp ugt i64 %blocks, 1
  %workers = icmp ugt i32 %nt, 1
  %use_logs = and i1 %workers, %many
  br i1 %use_logs, label %alloc_logs, label %fill_ctx
alloc_logs:
  %log_end = getelementptr %struct.SPPMBlock, ptr null, i64 %blocks
  %log_bytes = ptrtoint ptr %log_end to i64
  %buffer = call ptr @lml_alloc(i64 %log_bytes)
  br label %fill_ctx
fill_ctx:
  ; Log storage is optional: on allocation failure trace in photon order.
  %logs = phi ptr [ null, %check_logs ], [ %buffer, %alloc_logs ]
  %np_div = sdiv i64 %npix, 4096
  %bc0_pos = icmp sgt i64 %np_div, 0
  %bc0 = select i1 %bc0_pos, i64 %np_div, i64 1
  %bc_lt = icmp slt i64 %bc0, %nt64
  %b_chunks = select i1 %bc_lt, i64 %bc0, i64 %nt64

  %c0 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 9
  %c10 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 10
  %c11 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 11
  %c12 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 12
  %c13 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 13
  %c14 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 14
  %c15_0 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 15, i64 0
  %c15_1 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 15, i64 1
  %c15_2 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 15, i64 2
  %c16 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 16
  %c17 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 17
  %c18 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 18
  %c19 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 19
  %c20 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 20
  %c21 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 21
  %c22_0 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 22, i64 0
  %c23 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 23
  %c24 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 24
  %c25 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 25
  %c27 = getelementptr inbounds %struct.SPPMCtx, ptr %ctx, i64 0, i32 27

  store ptr %sc, ptr %c0, align 8
  store ptr %pixels, ptr %c1, align 8
  store ptr %shoot_ls, ptr %c2, align 8
  store ptr %grid, ptr %c3, align 8
  store ptr %arenas, ptr %c4, align 8
  store i32 %nt, ptr %c5, align 4
  store i32 %x0, ptr %c6, align 4
  store i32 %y0, ptr %c7, align 4
  store i32 %cw, ptr %c8, align 4
  store i32 %ch, ptr %c9, align 4
  store i32 %max_depth, ptr %c11, align 4
  store i64 %ppi, ptr %c12, align 8
  store i32 %hash_size, ptr %c13, align 4
  store i32 %seed, ptr %c17, align 4
  store ptr %accs, ptr %c18, align 8
  store ptr %b_red, ptr %c19, align 8
  store i64 %npix, ptr %c20, align 8
  store i64 %b_chunks, ptr %c21, align 8
  store i32 %x1, ptr %c23, align 4
  store i32 %full_w, ptr %c24, align 4
  store i32 %full_h, ptr %c25, align 4
  store ptr %film_pix, ptr %c27, align 8
  call void @pbrt_film_output_matrix(ptr %film, ptr %c22_0)
  %diff_end = getelementptr %struct.SPPMPixel, ptr %pixels, i64 %npix
  %diffs = select i1 %need_diffs, ptr %diff_end, ptr null
  %c28 = getelementptr %struct.SPPMCtx, ptr %ctx, i64 0, i32 28
  store ptr %diffs, ptr %c28, align 8
  br i1 %textured, label %init_projection, label %projection_done

init_projection:
  %c26 = getelementptr %struct.SPPMCtx, ptr %ctx, i64 0, i32 26
  %c29 = getelementptr %struct.SPPMCtx, ptr %ctx, i64 0, i32 29
  %c30 = getelementptr %struct.SPPMCtx, ptr %ctx, i64 0, i32 30
  %disabled = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 1)
  %fallback = call float @pbrt_camera_diff_scale(i32 %n_iters)
  %approx = select i1 %disabled, float 1.0, float %fallback
  %ray_scale = call float @pbrt_sppm_ray_scale(i32 %n_iters, i1 %disabled)
  store float %approx, ptr %c26, align 4
  store float %ray_scale, ptr %c30, align 4
  call void @pbrt_camera_find_min_diffs(ptr %sc, ptr %c29)
  br label %projection_done
projection_done:
  br label %iter_loop

; --- Main Progressive Iterations Loop ---
iter_loop:
  %iter = phi i32 [ 0, %projection_done ], [ %iter1, %iter_next ]
  %idone = icmp sge i32 %iter, %n_iters
  br i1 %idone, label %write_film, label %iter_cam

iter_cam:
  store i32 %iter, ptr %c10, align 4
  %it64_l = zext i32 %iter to i64
  ; Pass-wide base-3 wavelength; independent of the total iteration count.
  %sampled_lam = call float @pbrt_radical_inverse_indexed(i32 1, i64 %it64_l)
  %fixed_wave = call i1 @pbrt_scene_jitter_disabled(ptr %sc, i32 2)
  %u_lam = select i1 %fixed_wave, float 0.5, float %sampled_lam
  %pass_swl = call %struct.SampledWavelengths @pbrt_film_wavelengths(ptr %film, float %u_lam)
  store %struct.SampledWavelengths %pass_swl, ptr %c16, align 16

  ; Pass 1: Camera visible points + direct lighting
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @sppm_camera_worker, ptr %ctx)

  ; Parallel visible-point bounding box & max radius reduction
  call void @lml_parallel_for(i64 0, i64 %b_chunks, i64 1, ptr @sppm_bounds_worker, ptr %ctx)
  %empty_b = call %struct.Bounds3f @pbrt_bounds3_empty()
  br label %b_red_loop
b_red_loop:
  %ci = phi i64 [ 0, %iter_cam ], [ %ci1, %b_red_next ]
  %gbox = phi %struct.Bounds3f [ %empty_b, %iter_cam ], [ %gbox_n, %b_red_next ]
  %max_r = phi float [ 0.0, %iter_cam ], [ %max_r_n, %b_red_next ]
  %any_vp = phi i32 [ 0, %iter_cam ], [ %any_vp_n, %b_red_next ]
  %bdone = icmp sge i64 %ci, %b_chunks
  br i1 %bdone, label %b_done, label %b_red_step
b_red_step:
  %rslot = getelementptr inbounds %struct.SPPMBoundsRed, ptr %b_red, i64 %ci
  %rany_p = getelementptr inbounds %struct.SPPMBoundsRed, ptr %rslot, i64 0, i32 2
  %rany = load i32, ptr %rany_p, align 4
  %rhas = icmp ne i32 %rany, 0
  br i1 %rhas, label %b_red_merge, label %b_red_next
b_red_merge:
  %rbox_p = getelementptr inbounds %struct.SPPMBoundsRed, ptr %rslot, i64 0, i32 0
  %rmr_p = getelementptr inbounds %struct.SPPMBoundsRed, ptr %rslot, i64 0, i32 1
  %rbox = load %struct.Bounds3f, ptr %rbox_p, align 4
  %rmr = load float, ptr %rmr_p, align 4
  %rmn = extractvalue %struct.Bounds3f %rbox, 0
  %rmx = extractvalue %struct.Bounds3f %rbox, 1
  %gb1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gbox, %struct.Vec3f %rmn)
  %gb2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %gb1, %struct.Vec3f %rmx)
  %mr_gt = fcmp ogt float %rmr, %max_r
  %mr1 = select i1 %mr_gt, float %rmr, float %max_r
  br label %b_red_next
b_red_next:
  %gbox_n = phi %struct.Bounds3f [ %gbox, %b_red_step ], [ %gb2, %b_red_merge ]
  %max_r_n = phi float [ %max_r, %b_red_step ], [ %mr1, %b_red_merge ]
  %any_vp_n = phi i32 [ %any_vp, %b_red_step ], [ 1, %b_red_merge ]
  %ci1 = add nuw nsw i64 %ci, 1
  br label %b_red_loop

b_done:
  %has_any = icmp ne i32 %any_vp, 0
  %has_lt = icmp sgt i32 %n_lights, 0
  %mr_pos = fcmp ogt float %max_r, 0.0
  %do_ph0 = and i1 %has_any, %has_lt
  %do_ph = and i1 %do_ph0, %mr_pos
  br i1 %do_ph, label %build_grid, label %upd_pixels

build_grid:
  call void @llvm.memset.p0.i64(ptr %grid, i8 0, i64 %gbytes, i1 false)
  store %struct.Bounds3f %gbox, ptr %c14, align 4
  %gmn = extractvalue %struct.Bounds3f %gbox, 0
  %gmx = extractvalue %struct.Bounds3f %gbox, 1
  %gdi = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %gmx, %struct.Vec3f %gmn)
  %gx_d = extractvalue %struct.Vec3f %gdi, 0
  %gy_d = extractvalue %struct.Vec3f %gdi, 1
  %gz_d = extractvalue %struct.Vec3f %gdi, 2
  %md01_c = fcmp ogt float %gx_d, %gy_d
  %md01 = select i1 %md01_c, float %gx_d, float %gy_d
  %md_c = fcmp ogt float %md01, %gz_d
  %max_d = select i1 %md_c, float %md01, float %gz_d
  %maxd_ok = fcmp ogt float %max_d, 0.0
  br i1 %maxd_ok, label %bg_res, label %bg_def
bg_res:
  %bgr0 = fdiv float %max_d, %max_r
  %bgr = call i32 @sppm_safe_clamp_i32(float %bgr0, i32 1, i32 2147483647)
  %bgrf = sitofp i32 %bgr to float
  %rx1 = call float @sppm_axis_resolution(float %bgrf, float %gx_d, float %max_d)
  %ry1 = call float @sppm_axis_resolution(float %bgrf, float %gy_d, float %max_d)
  %rz1 = call float @sppm_axis_resolution(float %bgrf, float %gz_d, float %max_d)
  %rxi_c = call i32 @sppm_safe_clamp_i32(float %rx1, i32 1, i32 2147483647)
  %ryi_c = call i32 @sppm_safe_clamp_i32(float %ry1, i32 1, i32 2147483647)
  %rzi_c = call i32 @sppm_safe_clamp_i32(float %rz1, i32 1, i32 2147483647)
  br label %bg_store
bg_def:
  br label %bg_store
bg_store:
  %rxi = phi i32 [ %rxi_c, %bg_res ], [ 1, %bg_def ]
  %ryi = phi i32 [ %ryi_c, %bg_res ], [ 1, %bg_def ]
  %rzi = phi i32 [ %rzi_c, %bg_res ], [ 1, %bg_def ]

  store i32 %rxi, ptr %c15_0, align 4
  store i32 %ryi, ptr %c15_1, align 4
  store i32 %rzi, ptr %c15_2, align 4

  ; Pass 2: Insert visible points into spatial hash grid
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @sppm_grid_insert_worker, ptr %ctx)

  ; Pass 3: Trace photons in parallel
  call void @sppm_shoot_photons(ptr %ctx, ptr %logs, ptr %accs, i64 %ppi)

  ; Reset per-thread arenas for next iteration
  br label %rst_ar
rst_ar:
  %ra = phi i32 [ 0, %bg_store ], [ %ra1, %rst_ar ]
  %ra64 = sext i32 %ra to i64
  %rap = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %ra64
  call void @lml_arena_reset(ptr %rap)
  %ra1 = add nuw nsw i32 %ra, 1
  %ramore = icmp slt i32 %ra1, %nt
  br i1 %ramore, label %rst_ar, label %upd_pixels

; Pass 4: Parallel progressive radius shrinkage & tau update
upd_pixels:
  call void @lml_parallel_for(i64 0, i64 %npix, i64 4096, ptr @sppm_upd_pixels_worker, ptr %ctx)
  br label %iter_next

iter_next:
  %iter1 = add nuw nsw i32 %iter, 1
  br label %iter_loop

; --- Parallel Final Radiance Write into Film ---
write_film:
  store i32 %n_iters, ptr %c10, align 4
  %y0_64 = sext i32 %y0 to i64
  %y1_64 = sext i32 %y1 to i64
  call void @lml_parallel_for(i64 %y0_64, i64 %y1_64, i64 16, ptr @sppm_write_film_worker, ptr %ctx)
  %flags_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %flags = load i32, ptr %flags_p, align 4
  %out_flags = or i32 %flags, 2048
  store i32 %out_flags, ptr %flags_p, align 4
  br label %cleanup

cleanup:
  br label %free_ar
free_ar:
  %fa = phi i32 [ 0, %cleanup ], [ %fa1, %free_ar ]
  %fa64 = sext i32 %fa to i64
  %fap = getelementptr inbounds %struct.PbrtArena, ptr %arenas, i64 %fa64
  call void @lml_arena_free(ptr %fap)
  %fa1 = add nuw nsw i32 %fa, 1
  %famore = icmp slt i32 %fa1, %nt
  br i1 %famore, label %free_ar, label %free_all

free_all:
  call void @lml_free(ptr %logs)
  call void @lml_free(ptr %b_red)
  call void @lml_free(ptr %arenas)
  call void @lml_free(ptr %grid)
  call void @lml_free(ptr %accs)
  call void @lml_free(ptr %pixels)
  call void @pbrt_light_sampler_free(ptr %shoot_ls)

  %t1 = call i64 @lml_time_monotonic_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_default_render_time_sec(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_sppm(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_sppm_film(ptr %sc)
  %wok = call i32 @pbrt_scene_write_sppm(ptr %sc, ptr %out_override)
  ret i32 %wok
}
